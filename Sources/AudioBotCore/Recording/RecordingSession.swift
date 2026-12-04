import CoreGraphics
import Foundation

public struct RecordingOptions: Sendable {
    public enum AudioSource: Sendable {
        /// Everything the Mac plays.
        case global
        /// Only processes whose bundle ID starts with this prefix (e.g. com.google.Chrome).
        case app(bundlePrefix: String)
    }

    public var audioSource: AudioSource = .global
    public var displayID: CGDirectDisplayID?
    /// Mic echo cancellation. Off by default: it also turns down the meeting audio you hear (about
    /// -8 dB in tests), and the transcript merge drops echoed lines anyway.
    public var voiceProcessing = false
    public var captureScreen = true
    /// The least time between screenshots. On a real meeting, 2 s still had a screenshot inside
    /// every moment the speaker-naming step could pick, with half the screenshots of 1 s.
    public var screenshotInterval: Double = 2
    /// Screenshots only while the meeting audio has sound, and 1 s after: they are only used to see
    /// who in the meeting is talking.
    public var screenshotsOnlyWhileOthersTalk = true
    public var sampleRate: Double = 16_000
    /// Can be changed while recording with `setTitle`.
    public var title: String?
    /// Who else is in the meeting (not you). Can be changed while recording with `setParticipants`.
    public var participants: [String] = []

    public init() {}
}

/// Records one meeting: mic, meeting audio and screenshots, on one clock, into a meeting folder.
public final class RecordingSession: @unchecked Sendable {
    public let folder: MeetingFolder
    public let options: RecordingOptions
    public let startedAt: Date
    /// The meeting's stable id (`MeetingMeta.uid`).
    public let uid = UUID().uuidString

    private var sessionStart: Double = 0
    private var micWriter: AlignedAudioWriter?
    private var sysWriter: AlignedAudioWriter?
    private var mic: MicRecorder?
    private var tap: SystemAudioTap?
    private var screen: ScreenSampler?
    private var display: DisplayInfo?
    private var audioSourceDescription = "global"
    private var tappedProcesses: [String] = []
    private let metaLock = NSLock()
    private var participants: [String]
    private var title: String?
    private var endedAt: Date?

    public init(root: URL = MeetingFolder.defaultRoot, options: RecordingOptions) throws {
        self.options = options
        self.participants = options.participants
        self.title = Self.clean(options.title)
        self.startedAt = Date()
        self.folder = try MeetingFolder.create(root: root, startedAt: startedAt, title: options.title)
    }

    public func start() async throws {
        do {
            try await startCaptures()
        } catch {
            mic?.stop()
            tap?.stop()
            await screen?.stop()
            try? FileManager.default.removeItem(at: folder.url)
            throw error
        }
    }

    private func startCaptures() async throws {
        sessionStart = HostClock.nowSeconds()
        let micWriter = try AlignedAudioWriter(url: folder.caf(.mic), sampleRate: options.sampleRate,
                                               sessionStartSeconds: sessionStart)
        let sysWriter = try AlignedAudioWriter(url: folder.caf(.sys), sampleRate: options.sampleRate,
                                               sessionStartSeconds: sessionStart)
        self.micWriter = micWriter
        self.sysWriter = sysWriter

        // Mic first: echo cancellation reconfigures the audio devices, which would stop a tap
        // created before it.
        let mic = MicRecorder(writer: micWriter, voiceProcessing: options.voiceProcessing)
        self.mic = mic
        try mic.start()

        let target = try resolveTapTarget()
        let tap = SystemAudioTap(target: target, writer: sysWriter)
        self.tap = tap
        try tap.start()

        if options.captureScreen {
            let othersTalking: (@Sendable (Double) -> Bool)? = options.screenshotsOnlyWhileOthersTalk
                ? { @Sendable [sysWriter] shownAt in sysWriter.hadSound(since: shownAt - 1) }
                : nil
            let screen = ScreenSampler(framesDir: folder.frames, sessionStartSeconds: sessionStart,
                                       interval: options.screenshotInterval, shouldSave: othersTalking)
            var prefix: String?
            if case .app(let p) = options.audioSource { prefix = p }
            do {
                display = try await screen.start(displayID: options.displayID, preferBundlePrefix: prefix)
                self.screen = screen
            } catch {
                Log.warn("Screen capture unavailable (\(error.localizedDescription)). Recording audio only.")
            }
        }
        try writeMeta(endedAt: nil)
    }

    /// The loudest level of each track since the last call (RMS, 0...1), nil when no audio arrived.
    /// For a live meter.
    public func takeLevels() -> (mic: Float?, meeting: Float?) {
        (micWriter?.takeLevel(), sysWriter?.takeLevel())
    }

    /// Elapsed time, peak levels and frame count, for progress output.
    public func status() -> String {
        let elapsed = HostClock.nowSeconds() - sessionStart
        let micPeak = micWriter?.peak ?? 0
        let sysPeak = sysWriter?.peak ?? 0
        return String(format: "%@  mic peak %.2f  meeting peak %.2f  frames %d",
                      TimeFormat.hms(elapsed), micPeak, sysPeak, screen?.frameCount ?? 0)
    }

    @discardableResult
    public func stop() async throws -> MeetingMeta {
        mic?.stop()
        tap?.stop()
        await screen?.stop()
        let duration = HostClock.nowSeconds() - sessionStart
        micWriter?.finish(totalDuration: duration)
        sysWriter?.finish(totalDuration: duration)

        for track in Track.allCases {
            do {
                try AudioEncoder.encodeAAC(input: folder.caf(track), output: folder.m4a(track))
            } catch {
                Log.warn("Could not compress \(track.rawValue) audio: \(error.localizedDescription). The .caf file is kept.")
            }
        }
        let meta = try writeMeta(endedAt: Date())
        for track in meta.tracks where track.peak == 0 {
            Log.warn("The \(track.name) track is silent. Check the permission for this terminal in System Settings → Privacy & Security.")
        }
        return meta
    }

    private func resolveTapTarget() throws -> SystemAudioTap.Target {
        guard case .app(let prefix) = options.audioSource else {
            audioSourceDescription = "global"
            return .global
        }
        let processes = try AudioProcesses.matching(bundlePrefix: prefix)
        guard !processes.isEmpty else {
            Log.warn("No audio process matches \(prefix) yet. Recording all system audio instead.")
            audioSourceDescription = "global (no \(prefix) process found)"
            return .global
        }
        audioSourceDescription = "app \(prefix)"
        tappedProcesses = processes.map { "\($0.bundleID ?? "?") (pid \($0.pid))" }
        return .processes(processes.map(\.objectID))
    }

    /// Who else is in the meeting.
    public var currentParticipants: [String] {
        metaLock.lock()
        defer { metaLock.unlock() }
        return participants
    }

    /// Replaces the list of who else is in the meeting, and saves it to meta.json right away, so a
    /// crash doesn't lose it. Works before, during and after the recording.
    public func setParticipants(_ names: [String]) {
        metaLock.lock()
        participants = names
        metaLock.unlock()
        do {
            try writeMeta(endedAt: nil)
        } catch {
            Log.warn("Could not save the participants: \(error.localizedDescription)")
        }
    }

    public var currentTitle: String? {
        metaLock.lock()
        defer { metaLock.unlock() }
        return title
    }

    /// Sets the meeting's title (nil or blank: none) and saves it to meta.json right away. The
    /// folder keeps its name: `MeetingFolder.retitled` renames it once the recording is over.
    public func setTitle(_ newTitle: String?) {
        metaLock.lock()
        title = Self.clean(newTitle)
        metaLock.unlock()
        do {
            try writeMeta(endedAt: nil)
        } catch {
            Log.warn("Could not save the title: \(error.localizedDescription)")
        }
    }

    private static func clean(_ title: String?) -> String? {
        guard let t = title?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        return t
    }

    @discardableResult
    private func writeMeta(endedAt newEnd: Date?) throws -> MeetingMeta {
        metaLock.lock()
        defer { metaLock.unlock() }
        if let newEnd { endedAt = newEnd }
        let tracks: [TrackInfo] = [(Track.mic, micWriter), (Track.sys, sysWriter)].compactMap { track, writer in
            guard let writer else { return nil }
            let file = FileManager.default.fileExists(atPath: folder.m4a(track).path) ? folder.m4a(track) : folder.caf(track)
            return TrackInfo(name: track.rawValue, file: file.lastPathComponent, sampleRate: writer.sampleRate,
                             firstBufferOffset: writer.firstBufferOffset,
                             paddedSeconds: Double(writer.paddedFrames) / writer.sampleRate,
                             durationSeconds: writer.durationSeconds, peak: writer.peak)
        }
        let meta = MeetingMeta(id: folder.id, title: title, startedAt: startedAt, endedAt: self.endedAt,
                               audioSource: audioSourceDescription, tappedProcesses: tappedProcesses,
                               voiceProcessing: mic?.voiceProcessingActive ?? false, tracks: tracks, display: display,
                               frameCount: screen?.frameCount ?? 0,
                               participants: participants.isEmpty ? nil : participants, uid: uid)
        try JSONFiles.write(meta, to: folder.meta)
        return meta
    }
}
