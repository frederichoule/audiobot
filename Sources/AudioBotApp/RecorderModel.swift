import AppKit
import AudioBotCore
import Foundation

/// Recording: start, stop, the timer and the live level. The meeting's title, people and notes are
/// edited through `LibraryModel.open`, which sends them to the session while it records.
@MainActor
@Observable
final class RecorderModel {
    enum State: Equatable {
        case idle
        case starting
        case recording(since: Date)
        case stopping
    }

    private(set) var state: State = .idle
    /// Time since the recording started.
    private(set) var elapsed: TimeInterval = 0
    private(set) var lastMeeting: URL?
    private(set) var lastError: String?
    /// The live audio level for the graph.
    let levels = LevelHistory()
    /// The meeting being recorded, from Record until Stop has saved it.
    private(set) var session: RecordingSession?

    /// Whether the window stays above other windows while recording.
    var windowFloats = UserDefaults.standard.object(forKey: "meetingWindowFloats") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(windowFloats, forKey: "meetingWindowFloats")
            AppController.shared.applyWindowLevel()
        }
    }

    /// Shared with the command-line tool. Saved on every change.
    var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            do { try settings.save() } catch { lastError = "Could not save settings: \(error.localizedDescription)" }
        }
    }

    @ObservationIgnored private var ticker: Task<Void, Never>?

    init() {
        settings = AppSettings.load()
        recordOnLaunchIfAsked()
    }

    var isRecording: Bool {
        if case .recording = state { return true }
        return false
    }

    /// The uid of the meeting being recorded.
    var liveUID: String? { session?.uid }

    /// You: the settings' name, else this Mac account's full name.
    var me: Person? { settings.resolvedMe }

    // MARK: - Recording

    /// Starts a new meeting and shows it in the window, compact, with the list hidden.
    func start() {
        guard state == .idle else { return }
        lastError = nil
        let session: RecordingSession
        do {
            session = try RecordingSession(options: RecordingOptions())
        } catch {
            lastError = error.localizedDescription
            return
        }
        self.session = session
        state = .starting
        elapsed = 0
        levels.reset()
        let app = AppController.shared
        app.showWindow(selecting: session.uid, list: false)
        app.applyWindowLevel()
        Task {
            do {
                try await session.start()
                let since = Date()
                state = .recording(since: since)
                startTicker(since: since)
                app.library.open?.flush()  // anything typed while it was starting
                await app.library.reload()
            } catch {
                lastError = error.localizedDescription
                self.session = nil
                state = .idle
                app.applyWindowLevel()
                app.library.liveEnded(uid: session.uid, folder: nil)
            }
        }
    }

    /// Saves the recording and renames its folder after the title. The window stays on the meeting.
    func stop() async {
        guard isRecording, let session else { return }
        state = .stopping
        ticker?.cancel()
        ticker = nil
        let app = AppController.shared
        app.library.open?.flush()
        var folder = session.folder
        do {
            try await session.stop()
            folder = try session.folder.retitled(session.currentTitle, startedAt: session.startedAt)
        } catch {
            lastError = error.localizedDescription
        }
        lastMeeting = folder.url
        self.session = nil
        state = .idle
        levels.reset()
        app.applyWindowLevel()
        app.library.liveEnded(uid: session.uid, folder: folder)
    }

    /// For the app delegate.
    func stopBeforeQuit() async {
        while state == .starting { try? await Task.sleep(for: .milliseconds(100)) }
        await stop()
    }

    /// Updates the elapsed time and the audio level, 30 times a second.
    private func startTicker(since: Date) {
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard let self, let session = self.session else { return }
                let now = Date().timeIntervalSince(since)
                // Whole seconds only, so the menu bar timer isn't redrawn 30 times a second.
                if Int(now) != Int(self.elapsed) { self.elapsed = now }
                let level = session.takeLevels()
                self.levels.push(mic: level.mic, meeting: level.meeting)
            }
        }
    }

    // MARK: - People

    /// Remembers a new name in your people, for suggestions.
    func remember(_ name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, settings.person(named: trimmed) == nil, !(me?.isNamed(trimmed) ?? false) else { return }
        settings.remember(Person(name: trimmed))
    }

    func suggestions(for text: String, excluding list: [String]) -> [Person] {
        ParticipantList.suggestions(for: text, excluding: list, settings: settings)
    }

    // MARK: - Testing

    /// `open build/AudioBot.app --args --record-for 10` records for 10 seconds at launch, then stops.
    /// For checking the app without clicking.
    private func recordOnLaunchIfAsked() {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--record-for"), i + 1 < args.count,
              let seconds = Double(args[i + 1]), seconds > 0 else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            self?.start()
            var waited = 0
            while self?.state == .starting, waited < 150 {
                try? await Task.sleep(for: .milliseconds(100))
                waited += 1
            }
            guard self?.isRecording == true else { return }
            try? await Task.sleep(for: .seconds(seconds))
            await self?.stop()
        }
    }
}

/// The last five seconds of audio level, newest last, as meter positions (0...1). One sample per
/// tick of the recording timer.
@MainActor
@Observable
final class LevelHistory {
    static let count = 150

    private(set) var samples = [Float](repeating: 0, count: LevelHistory.count)
    @ObservationIgnored private var mic: Float = 0
    @ObservationIgnored private var meeting: Float = 0

    /// Adds the louder of the two tracks. A track with no new audio since the last tick (the mic
    /// delivers about 12 buffers a second) keeps its level, fading slowly.
    func push(mic newMic: Float?, meeting newMeeting: Float?) {
        mic = newMic.map(AudioLevel.meter) ?? mic * 0.92
        meeting = newMeeting.map(AudioLevel.meter) ?? meeting * 0.92
        samples.removeFirst()
        samples.append(max(mic, meeting))
    }

    func reset() {
        samples = [Float](repeating: 0, count: Self.count)
        mic = 0
        meeting = 0
    }
}
