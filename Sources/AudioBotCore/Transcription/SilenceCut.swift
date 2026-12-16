import Accelerate
import AVFoundation
import Foundation

/// Cuts the long pauses out of the mic track before it's uploaded: speech-to-text services bill by
/// the length of the audio sent, and the mic is mostly silence while the others talk. Each cut
/// leaves a short pause, so the service still hears one. `TimeMap` turns times in the sent file
/// back into recording times.
///
/// Checked on 24 real meetings: the mic tracks went from 11.8 h to 4.8 h, and 3 of the 30,500
/// words Scribe had heard fell inside a cut. The meeting track is not cut: it has less silence
/// (16% saved), and on a test meeting the cut made Scribe garble names and English terms it got
/// right on the whole track.
public struct SilenceCut: Sendable, Equatable {
    /// A frame whose peak (0...1) is below this is quiet.
    public var threshold: Float
    /// Quiet stretches shorter than this (seconds) are kept.
    public var minSilence: Double = 1.5
    /// Kept on each side of a cut, so word edges stay.
    public var pad: Double = 0.4
    /// Silence put in place of each cut.
    public var gap: Double = 0.3
    /// With less sound than this left (seconds), nothing is worth sending.
    public var minSound: Double = 1.0
    /// AAC bit rate of the file sent: the most AAC takes at 16 kHz mono (56 kbps and up fail), above
    /// the recordings' 32 kbps, because when only the .m4a is left the cut file is a second
    /// generation of compression.
    public var bitRate = 48_000

    public static let frameSeconds = 0.02

    public init(threshold: Float) {
        self.threshold = threshold
    }

    /// The cut for a track: on the mic, frames under -40 dBFS are quiet (above the room's noise).
    /// Nil for the meeting audio, which is sent whole.
    public static func forTrack(_ track: Track) -> SilenceCut? {
        switch track {
        case .mic: SilenceCut(threshold: amplitude(decibels: -40))
        case .sys: nil
        }
    }

    static func amplitude(decibels: Float) -> Float {
        pow(10, decibels / 20)
    }

    /// The parts of the track to keep (seconds), from the peak of each frame. A quiet stretch of at
    /// least `minSilence` is cut, except `pad` on each side; at the very start and end, all of it.
    public func keptRanges(peaks: [Float], frameSeconds: Double = SilenceCut.frameSeconds,
                           duration: Double) -> [Range<Double>] {
        var cuts: [Range<Double>] = []
        var runStart: Int?
        func closeRun(at end: Int) {
            guard let start = runStart else { return }
            runStart = nil
            let from = Double(start) * frameSeconds
            let to = min(Double(end) * frameSeconds, duration)
            guard to - from >= minSilence else { return }
            let lower = start == 0 ? 0 : from + pad
            let upper = to >= duration ? duration : to - pad
            // A cut in the middle is replaced by `gap`: only worth it when it removes more.
            let atEdge = lower == 0 || upper == duration
            if upper - lower > (atEdge ? 0 : gap) { cuts.append(lower..<upper) }
        }
        for (i, peak) in peaks.enumerated() {
            if peak < threshold {
                if runStart == nil { runStart = i }
            } else {
                closeRun(at: i)
            }
        }
        closeRun(at: peaks.count)

        var kept: [Range<Double>] = []
        var position = 0.0
        for cut in cuts {
            if cut.lowerBound > position { kept.append(position..<cut.lowerBound) }
            position = cut.upperBound
        }
        if position < duration { kept.append(position..<duration) }
        return kept
    }

    /// Writes the kept parts of `input`, with `gap` of silence between them, to `output` (AAC
    /// .m4a), and returns the map from the new file's times to the recording's. Nothing is written
    /// when `output` is nil or less than `minSound` of sound is left: check `sentDuration`.
    /// Reads the file twice in chunks, so a long recording is never all in memory.
    public func condense(input: URL, output: URL?) throws -> TimeMap {
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        let sampleRate = format.sampleRate
        let total = source.length
        let chunk = AVAudioFrameCount(max(1, (Self.frameSeconds * sampleRate).rounded())) * 500
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else {
            throw AudioBotError("Could not allocate audio buffer")
        }

        // Pass 1: the peak of each frame.
        let levels = try Self.peaks(of: source)
        let duration = Double(total) / sampleRate
        let kept = keptRanges(peaks: levels.peaks, frameSeconds: levels.frameSeconds, duration: duration)
        let map = TimeMap(kept: kept, gap: gap, sampleRate: sampleRate, originalDuration: duration)
        guard let output, map.sentDuration >= minSound else { return map }

        // Pass 2: the kept pieces, with silence between them, to a PCM file, then to AAC.
        let pcm = output.deletingPathExtension().appendingPathExtension("cut.caf")
        defer { try? FileManager.default.removeItem(at: pcm) }
        try? FileManager.default.removeItem(at: pcm)
        let pcmSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: format.channelCount,
            AVLinearPCMBitDepthKey: 32,
            AVLinearPCMIsFloatKey: true,
            AVLinearPCMIsNonInterleaved: false,
        ]
        let destination = try AVAudioFile(forWriting: pcm, settings: pcmSettings,
                                          commonFormat: .pcmFormatFloat32, interleaved: false)
        let gapFrames = AVAudioFrameCount((gap * sampleRate).rounded())
        for (index, piece) in map.pieces.enumerated() {
            if index > 0 && gapFrames > 0 {
                guard let silence = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: gapFrames),
                      let data = silence.floatChannelData else {
                    throw AudioBotError("Could not allocate audio buffer")
                }
                silence.frameLength = gapFrames
                for channel in 0..<Int(format.channelCount) {
                    vDSP_vclr(data[channel], 1, vDSP_Length(gapFrames))
                }
                try destination.write(from: silence)
            }
            var position = AVAudioFramePosition((piece.original * sampleRate).rounded())
            let end = min(total, position + AVAudioFramePosition((piece.length * sampleRate).rounded()))
            source.framePosition = position
            while position < end {
                let want = AVAudioFrameCount(min(AVAudioFramePosition(chunk), end - position))
                try source.read(into: buffer, frameCount: want)
                if buffer.frameLength == 0 { break }
                try destination.write(from: buffer)
                position += AVAudioFramePosition(buffer.frameLength)
            }
        }
        destination.close()
        try AudioEncoder.encodeAAC(input: pcm, output: output, bitRate: bitRate)
        return map
    }
}

/// Where each kept piece of a track sits in the recording and in the file that was sent. Times
/// are seconds, on the sample grid of the track.
public struct TimeMap: Codable, Sendable, Equatable {
    public struct Piece: Codable, Sendable, Equatable {
        /// Start in the recording.
        public var original: Double
        /// Start in the file sent.
        public var sent: Double
        public var length: Double
    }

    public var pieces: [Piece]
    public var originalDuration: Double
    public var sentDuration: Double

    /// Which way a time that falls in a gap between two pieces goes: to the end of the piece
    /// before (for the end of a word), or to the start of the piece after (for its start).
    public enum Snap: Sendable {
        case earlier, later
    }

    /// Pieces from kept ranges, rounded to whole samples, with `gap` seconds between them.
    public init(kept: [Range<Double>], gap: Double, sampleRate: Double, originalDuration: Double) {
        let gapFrames = (gap * sampleRate).rounded()
        var sentFrames = 0.0
        var pieces: [Piece] = []
        for range in kept {
            let start = (range.lowerBound * sampleRate).rounded()
            let end = (range.upperBound * sampleRate).rounded()
            guard end > start else { continue }
            if !pieces.isEmpty { sentFrames += gapFrames }
            pieces.append(Piece(original: start / sampleRate, sent: sentFrames / sampleRate,
                                length: (end - start) / sampleRate))
            sentFrames += end - start
        }
        self.pieces = pieces
        self.originalDuration = originalDuration
        self.sentDuration = sentFrames / sampleRate
    }

    /// The recording time of a time in the sent file.
    public func original(_ t: Double, snap: Snap = .earlier) -> Double {
        guard let first = pieces.first else { return t }
        // The last piece that starts at or before t.
        var low = 0, high = pieces.count - 1
        guard t >= first.sent else { return first.original }
        while low < high {
            let mid = (low + high + 1) / 2
            if pieces[mid].sent <= t { low = mid } else { high = mid - 1 }
        }
        let piece = pieces[low]
        let offset = t - piece.sent
        if offset <= piece.length { return piece.original + offset }
        // In the gap after this piece, or past the end.
        let next = low + 1 < pieces.count ? pieces[low + 1] : nil
        if snap == .later, let next { return next.original }
        return piece.original + piece.length
    }

    /// Whether any kept piece overlaps this stretch of the recording.
    public func keepsAny(of range: Range<Double>) -> Bool {
        pieces.contains { $0.original < range.upperBound && range.lowerBound < $0.original + $0.length }
    }
}

extension SilenceCut {
    /// The peak (0...1, over every channel) of each `frameSeconds` frame of an audio file, read in
    /// chunks, so a long recording is never all in memory. `frameSeconds` is the exact frame length.
    public static func peaks(of url: URL) throws -> (peaks: [Float], frameSeconds: Double) {
        try peaks(of: AVAudioFile(forReading: url))
    }

    static func peaks(of source: AVAudioFile) throws -> (peaks: [Float], frameSeconds: Double) {
        let format = source.processingFormat
        let total = source.length
        let frameLength = max(1, AVAudioFrameCount((frameSeconds * format.sampleRate).rounded()))
        let chunk = frameLength * 500
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk),
              let channels = buffer.floatChannelData else {
            throw AudioBotError("Could not allocate audio buffer")
        }
        source.framePosition = 0
        var peaks: [Float] = []
        peaks.reserveCapacity(Int(total / AVAudioFramePosition(frameLength)) + 1)
        while source.framePosition < total {
            try source.read(into: buffer, frameCount: chunk)
            let count = Int(buffer.frameLength)
            if count == 0 { break }
            for start in stride(from: 0, to: count, by: Int(frameLength)) {
                let length = vDSP_Length(min(Int(frameLength), count - start))
                var peak: Float = 0
                for channel in 0..<Int(format.channelCount) {
                    var value: Float = 0
                    vDSP_maxmgv(channels[channel] + start, 1, &value, length)
                    peak = max(peak, value)
                }
                peaks.append(peak)
            }
        }
        return (peaks, Double(frameLength) / format.sampleRate)
    }
}

extension Transcript {
    /// The transcript of a condensed file, with its times moved back to the recording's. A block
    /// that now has a pause over `maxGap` between two words (a cut fell inside it) is split there.
    public func remapped(_ map: TimeMap, maxGap: Double = 0.9) -> Transcript {
        var out = self
        out.utterances = utterances.flatMap { source -> [Utterance] in
            var u = source
            u.words = u.words.map { w in
                var w = w
                w.start = map.original(w.start, snap: .later)
                w.end = max(w.start, map.original(w.end, snap: .earlier))
                return w
            }
            guard let first = u.words.first, let last = u.words.last else {
                u.start = map.original(u.start, snap: .later)
                u.end = max(u.start, map.original(u.end, snap: .earlier))
                return [u]
            }
            let split = zip(u.words, u.words.dropFirst()).contains { $1.start - $0.end > maxGap }
            guard split else {
                u.start = first.start
                u.end = last.end
                return [u]
            }
            return UtteranceBuilder.fromWords(u.words, speaker: u.speaker, maxGap: maxGap).map { part in
                var part = part
                if part.language == nil { part.language = source.language }
                return part
            }
        }
        out.audioDuration = map.originalDuration
        out.sentDuration = map.sentDuration
        return out
    }
}
