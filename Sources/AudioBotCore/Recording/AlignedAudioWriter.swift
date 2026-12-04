import Accelerate
import AVFoundation

public enum ChannelMode: Sendable {
    /// Keep channel 0 only (voice-processed mic input puts the clean signal there).
    case first
    /// Average all channels (stereo meeting audio).
    case average
}

/// Writes mono 16-bit PCM to a CAF file and keeps it in step with the session clock.
///
/// Every buffer arrives with the host time of its first sample. When the stream falls behind the
/// clock (late start, dropped buffers, a device that stopped), the writer inserts silence, so that
/// frame N of the file is always at N / sampleRate seconds after the session started. Both tracks
/// and the screenshots then share one timeline.
public final class AlignedAudioWriter: @unchecked Sendable {
    public let url: URL
    public let sampleRate: Double

    private let sessionStart: Double
    private let lock = NSLock()
    private var file: AVAudioFile?
    private let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var converterSourceRate: Double = 0
    private let gapTolerance: AVAudioFramePosition

    public private(set) var framesWritten: AVAudioFramePosition = 0
    public private(set) var paddedFrames: AVAudioFramePosition = 0
    public private(set) var firstBufferOffset: Double?
    public private(set) var peak: Float = 0
    private var recentLevel: Float = 0
    private var hasRecentLevel = false
    /// Host time (seconds) at which the last buffer louder than `soundThreshold` ended.
    private var lastSoundEnd: Double?

    /// An RMS level above this counts as sound (about -50 dBFS): speech or music, not the near
    /// silence a meeting app plays while nobody talks.
    public static let soundThreshold: Float = 0.003

    public init(url: URL, sampleRate: Double = 16_000, sessionStartSeconds: Double) throws {
        self.url = url
        self.sampleRate = sampleRate
        self.sessionStart = sessionStartSeconds
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
        ]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        self.file = file
        self.targetFormat = file.processingFormat
        self.gapTolerance = AVAudioFramePosition(sampleRate * 0.25)
    }

    public var durationSeconds: Double {
        lock.lock()
        defer { lock.unlock() }
        return Double(framesWritten) / sampleRate
    }

    /// The loudest RMS level (0...1) of the buffers written since the last call, or nil when none
    /// arrived. For a live meter: `AudioLevel.meter` turns it into a display value.
    public func takeLevel() -> Float? {
        lock.lock()
        defer { lock.unlock() }
        guard hasRecentLevel else { return nil }
        let level = recentLevel
        recentLevel = 0
        hasRecentLevel = false
        return level
    }

    /// True when the track had sound at or after `hostSeconds` (host clock).
    public func hadSound(since hostSeconds: Double) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let lastSoundEnd else { return false }
        return lastSoundEnd >= hostSeconds
    }

    /// Writes a buffer whose first sample was captured at `hostTime` (nil: now).
    public func write(_ buffer: AVAudioPCMBuffer, hostTime: UInt64?, channelMode: ChannelMode) {
        guard buffer.frameLength > 0, let mono = Self.downmix(buffer, mode: channelMode) else { return }
        let captured = hostTime.map(HostClock.seconds) ?? HostClock.nowSeconds()
        let rms = Self.rmsLevel(mono)
        lock.lock()
        defer { lock.unlock() }
        guard file != nil else { return }
        let offset = captured - sessionStart
        if firstBufferOffset == nil { firstBufferOffset = offset }
        let expected = AVAudioFramePosition(max(0, offset) * sampleRate)
        let gap = expected - framesWritten
        if gap > gapTolerance {
            appendSilence(gap)
        }
        peak = max(peak, Self.peakLevel(mono))
        recentLevel = max(recentLevel, rms)
        hasRecentLevel = true
        if rms > Self.soundThreshold {
            let end = captured + Double(buffer.frameLength) / buffer.format.sampleRate
            lastSoundEnd = max(lastSoundEnd ?? end, end)
        }
        resampleAndAppend(mono)
    }

    /// Pads the end with silence up to `totalDuration` (if given) and closes the file.
    public func finish(totalDuration: Double?) {
        lock.lock()
        defer { lock.unlock() }
        guard let file else { return }
        if let totalDuration {
            let expected = AVAudioFramePosition(totalDuration * sampleRate)
            if expected > framesWritten { appendSilence(expected - framesWritten) }
        }
        file.close()
        self.file = nil
    }

    // MARK: - Private (call with the lock held)

    private func appendSilence(_ frames: AVAudioFramePosition) {
        var remaining = frames
        let chunk = AVAudioFrameCount(sampleRate)
        while remaining > 0 {
            let n = AVAudioFrameCount(min(AVAudioFramePosition(chunk), remaining))
            guard let buf = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: n),
                  let dst = buf.floatChannelData?[0] else { return }
            dst.update(repeating: 0, count: Int(n))
            buf.frameLength = n
            append(buf)
            paddedFrames += AVAudioFramePosition(n)
            remaining -= AVAudioFramePosition(n)
        }
    }

    private func resampleAndAppend(_ mono: AVAudioPCMBuffer) {
        if mono.format.sampleRate == sampleRate {
            append(mono)
            return
        }
        if converter == nil || converterSourceRate != mono.format.sampleRate {
            converter = AVAudioConverter(from: mono.format, to: targetFormat)
            converterSourceRate = mono.format.sampleRate
        }
        guard let converter else { return }
        let ratio = sampleRate / mono.format.sampleRate
        let capacity = AVAudioFrameCount(Double(mono.frameLength) * ratio) + 64
        var provided = false
        while true {
            guard let out = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
            var error: NSError?
            let status = converter.convert(to: out, error: &error) { _, inputStatus in
                if provided {
                    inputStatus.pointee = .noDataNow
                    return nil
                }
                provided = true
                inputStatus.pointee = .haveData
                return mono
            }
            if out.frameLength > 0 { append(out) }
            if status != .haveData {
                if status == .error { Log.warn("resample failed: \(error?.localizedDescription ?? "unknown")") }
                return
            }
        }
    }

    private func append(_ buffer: AVAudioPCMBuffer) {
        guard let file else { return }
        do {
            try file.write(from: buffer)
            framesWritten += AVAudioFramePosition(buffer.frameLength)
        } catch {
            Log.warn("write to \(url.lastPathComponent) failed: \(error.localizedDescription)")
        }
    }

    // MARK: - Helpers

    /// Converts any float32 or int16 buffer, interleaved or not, to mono float32 at the same rate.
    static func downmix(_ buffer: AVAudioPCMBuffer, mode: ChannelMode) -> AVAudioPCMBuffer? {
        let format = buffer.format
        let n = Int(buffer.frameLength)
        let channels = Int(format.channelCount)
        guard channels > 0,
              let monoFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate,
                                             channels: 1, interleaved: false),
              let out = AVAudioPCMBuffer(pcmFormat: monoFormat, frameCapacity: buffer.frameLength),
              let dst = out.floatChannelData?[0] else { return nil }
        out.frameLength = buffer.frameLength
        let useAll = mode == .average && channels > 1

        func sample(_ read: (Int, Int) -> Float) {
            for i in 0..<n {
                if useAll {
                    var sum: Float = 0
                    for c in 0..<channels { sum += read(i, c) }
                    dst[i] = sum / Float(channels)
                } else {
                    dst[i] = read(i, 0)
                }
            }
        }

        switch format.commonFormat {
        case .pcmFormatFloat32:
            guard let src = buffer.floatChannelData else { return nil }
            if format.isInterleaved {
                let p = src[0]
                sample { i, c in p[i * channels + c] }
            } else if !useAll {
                dst.update(from: src[0], count: n)
            } else {
                sample { i, c in src[c][i] }
            }
        case .pcmFormatInt16:
            guard let src = buffer.int16ChannelData else { return nil }
            let scale: Float = 1.0 / 32768.0
            if format.isInterleaved {
                let p = src[0]
                sample { i, c in Float(p[i * channels + c]) * scale }
            } else {
                sample { i, c in Float(src[c][i]) * scale }
            }
        default:
            return nil
        }
        return out
    }

    static func rmsLevel(_ mono: AVAudioPCMBuffer) -> Float {
        guard let p = mono.floatChannelData?[0], mono.frameLength > 0 else { return 0 }
        var value: Float = 0
        vDSP_rmsqv(p, 1, &value, vDSP_Length(mono.frameLength))
        return value
    }

    static func peakLevel(_ mono: AVAudioPCMBuffer) -> Float {
        guard let p = mono.floatChannelData?[0], mono.frameLength > 0 else { return 0 }
        var value: Float = 0
        vDSP_maxmgv(p, 1, &value, vDSP_Length(mono.frameLength))
        return value
    }
}

/// Display scale for audio levels.
public enum AudioLevel {
    /// An RMS level (0...1) as a meter position (0...1), on a decibel scale from -60 dB (0) to
    /// -6 dB (1). Speech lands around the middle; room noise barely moves it.
    public static func meter(_ rms: Float) -> Float {
        guard rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        return min(1, max(0, (db + 60) / 54))
    }
}
