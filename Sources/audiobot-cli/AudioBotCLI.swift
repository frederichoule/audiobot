import ArgumentParser
import AudioBotCore
import Foundation

@main
struct AudioBotCLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "audiobot-cli",
        abstract: "Record meetings, transcribe them, and name the speakers (Phase 0 tools).",
        subcommands: [
            Record.self, Process_.self, ImportAnarlog.self, Transcribe.self, Merge.self, NameSpeakers.self,
            ResolveSpeakers.self, Participants.self, AnalyzeFrame.self, Processes.self, Windows.self, CutReport.self, Keys.self,
            SettingsCommand.self, PruneFrames.self, Summarize.self, Export.self,
        ]
    )
}

// MARK: - Shared

struct MeetingArgument: ParsableArguments {
    @Argument(help: "Meeting folder (from `record`).")
    var folder: String

    var meeting: MeetingFolder {
        get throws {
            let url = URL(fileURLWithPath: (folder as NSString).expandingTildeInPath, isDirectory: true)
            guard FileManager.default.fileExists(atPath: url.path) else {
                throw AudioBotError("No folder at \(url.path)")
            }
            return MeetingFolder(url: url)
        }
    }
}

struct ProviderOption: ParsableArguments {
    @Option(help: "Speech-to-text provider: elevenlabs (Phase 0), assemblyai or gladia.")
    var provider = Pipeline.defaultProvider
}

func elapsed(since start: Date) -> String {
    String(format: "%.1fs", Date().timeIntervalSince(start))
}

// MARK: - record

struct Record: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Record mic, meeting audio and screenshots until Ctrl-C.")

    @Option(help: "Only record audio from apps whose bundle ID starts with this (e.g. com.google.Chrome). Default: all system audio.")
    var app: String?

    @Option(help: "Only capture this display ID (see `windows`). Default: every display.")
    var display: UInt32?

    @Option(help: "A title for the folder name.")
    var title: String?

    @Option(help: "Stop after this many seconds.")
    var duration: Double?

    @Option(help: "Where meeting folders go.")
    var root: String?

    @Flag(help: "Turn on mic echo cancellation (also turns down the meeting audio you hear).")
    var voiceProcessing = false

    @Flag(help: "Audio only, no screenshots.")
    var noScreen = false

    @Option(help: "Who else is in the meeting, comma-separated (names or saved nicknames).")
    var participants: String?

    mutating func run() async throws {
        var options = RecordingOptions()
        if let app { options.audioSource = .app(bundlePrefix: app) }
        options.displayID = display
        options.voiceProcessing = voiceProcessing
        options.captureScreen = !noScreen
        options.title = title
        if let participants {
            let settings = AppSettings.load()
            for name in participants.split(separator: ",") {
                _ = ParticipantList.add(String(name), to: &options.participants, settings: settings)
            }
        }
        let rootURL = root.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? MeetingFolder.defaultRoot

        let session = try RecordingSession(root: rootURL, options: options)
        try await session.start()
        print("Recording into \(session.folder.url.path)")
        print(duration.map { "Stopping after \(Int($0)) s (or Ctrl-C)." } ?? "Press Ctrl-C to stop.")

        let ticker = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { print(session.status()) }
            }
        }
        await waitForStop(after: duration)
        ticker.cancel()

        print("Stopping…")
        let meta = try await session.stop()
        print("Saved \(session.folder.url.path)")
        for track in meta.tracks {
            print(String(format: "  %@: %@, %.0f s, peak %.2f, padded %.1f s, first buffer at %.2f s",
                         track.name, track.file, track.durationSeconds, track.peak, track.paddedSeconds,
                         track.firstBufferOffset ?? -1))
        }
        let screens = (meta.displays ?? meta.display.map { [$0] } ?? [])
            .map { "\($0.frameWidth)x\($0.frameHeight), display \($0.displayID)" }
        print("  screenshots: \(meta.frameCount)\(screens.isEmpty ? "" : " (\(screens.joined(separator: "; ")))")")
        print("  audio source: \(meta.audioSource)\(meta.tappedProcesses.isEmpty ? "" : " → " + meta.tappedProcesses.joined(separator: ", "))")
    }

    /// Waits for Ctrl-C or the duration, whichever comes first.
    private func waitForStop(after duration: Double?) async {
        signal(SIGINT, SIG_IGN)
        let queue = DispatchQueue(label: "audiobot.signals")
        let source = DispatchSource.makeSignalSource(signal: SIGINT, queue: queue)
        let once = OnceFlag()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            source.setEventHandler { if once.set() { continuation.resume() } }
            source.resume()
            if let duration {
                queue.asyncAfter(deadline: .now() + duration) { if once.set() { continuation.resume() } }
            }
        }
        source.cancel()
        signal(SIGINT, SIG_DFL)
    }
}

// MARK: - transcribe

struct Transcribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Send the recorded tracks to a speech-to-text provider.")

    @OptionGroup var meeting: MeetingArgument
    @OptionGroup var provider: ProviderOption

    @Option(help: "Which track: mic, sys or both.")
    var track = "both"

    @Option(help: "Language hints, main language first, e.g. fr,en, or auto. Default: the settings' languages, else auto-detect (ElevenLabs) or fr,en (Gladia).")
    var languages: String?

    @Option(help: "AssemblyAI speech_models value(s), comma-separated. Default: AssemblyAI's own default.")
    var assemblyaiModel: String?

    @Option(help: "ElevenLabs model_id.")
    var elevenlabsModel = "scribe_v3"

    @Flag(help: "ElevenLabs: don't guess speaker names from the conversation.")
    var noInferNames = false

    @Flag(help: "Send the whole mic track, without cutting the long pauses out.")
    var noCut = false

    @Flag(inversion: .prefixedNo, help: "Others spoke in the room: split the mic track by voice. Saved with the meeting. Default: the meeting's choice, else on when its meeting audio is silent.")
    var inPerson: Bool?

    mutating func run() async throws {
        let folder = try meeting.meeting
        let splitMic = try inPersonChoice(inPerson, folder: folder)
        let tracks: [Track] = switch track {
        case "mic": [.mic]
        case "sys": [.sys]
        default: [.mic, .sys]
        }
        var settings = AppSettings.load().providerSettings
        if let languages {
            settings.languages = languages == "auto" ? nil : languages.split(separator: ",").map(String.init)
        }
        settings.assemblyAIModels = assemblyaiModel?.split(separator: ",").map(String.init)
        settings.elevenLabsModel = elevenlabsModel
        settings.inferSpeakerNames = !noInferNames
        let stt = try TranscriptionProviders.make(provider.provider, settings: settings)
        let cut = !noCut

        try await withThrowingTaskGroup(of: Void.self) { group in
            for t in tracks {
                group.addTask {
                    let started = Date()
                    let shortened = cut && SilenceCut.forTrack(t) != nil
                    let audio = shortened ? folder.audioForCut(t) : folder.audioForUpload(t)
                    print("[\(t.rawValue)] uploading \(audio.lastPathComponent) to \(stt.name)\(shortened ? ", without the long pauses" : "")…")
                    let transcript = try await TrackTranscription.run(stt: stt, folder: folder, track: t, cut: cut,
                                                                      splitMic: splitMic, log: { print($0) })
                    try JSONFiles.write(transcript, to: folder.transcript(provider: stt.name, track: t))
                    let words = transcript.utterances.reduce(0) { $0 + $1.words.count }
                    let langs = Dictionary(grouping: transcript.utterances.compactMap(\.language), by: { $0 })
                        .mapValues(\.count).sorted { $0.value > $1.value }.map { "\($0.key)×\($0.value)" }
                    print("[\(t.rawValue)] done in \(elapsed(since: started)): \(transcript.utterances.count) utterances, \(words) words, speakers \(transcript.speakers.joined(separator: " ")), languages \(langs.isEmpty ? transcript.languages.joined(separator: ",") : langs.joined(separator: " "))")
                    if let names = transcript.inferredNames, !names.isEmpty {
                        print("[\(t.rawValue)] names guessed from the conversation: \(names.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", "))")
                    }
                }
            }
            try await group.waitForAll()
        }
    }
}

// MARK: - cut-report

struct CutReport: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "cut-report",
        abstract: "Show how much of the mic track the silence cut would send. Nothing is sent.")

    @Argument(help: "Meeting folders.")
    var folders: [String]

    @OptionGroup var provider: ProviderOption

    @Option(help: "Save the shortened mic audio in this folder, to listen to.")
    var keep: String?

    mutating func run() async throws {
        let keepFolder = keep.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
        if let keepFolder { try FileManager.default.createDirectory(at: keepFolder, withIntermediateDirectories: true) }
        guard let cut = SilenceCut.forTrack(.mic) else { return }
        var original = 0.0, sent = 0.0, wholeTracks = 0.0, words = 0, lost = 0
        for path in folders {
            let folder = MeetingFolder(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
            let audio = folder.audioForCut(.mic)
            guard FileManager.default.fileExists(atPath: audio.path) else { continue }
            let output = keepFolder?.appendingPathComponent("\(folder.id)-mic.m4a")
            let map = try cut.condense(input: audio, output: output)
            // Words of the existing transcript that fall entirely inside a cut.
            var meetingWords = 0, meetingLost = 0
            if let transcript = try? JSONFiles.read(Transcript.self, from: folder.transcript(provider: provider.provider, track: .mic)) {
                for word in transcript.utterances.flatMap(\.words) {
                    meetingWords += 1
                    if !map.keepsAny(of: word.start..<max(word.end, word.start + 0.001)) { meetingLost += 1 }
                }
            }
            original += map.originalDuration
            sent += map.sentDuration
            wholeTracks += 2 * map.originalDuration  // the meeting track is sent whole
            words += meetingWords
            lost += meetingLost
            print(String(format: "%@ mic: %@ -> %@ (%.0f%% cut), %d pieces", folder.id,
                         TimeFormat.hms(map.originalDuration), TimeFormat.hms(map.sentDuration),
                         100 * (1 - map.sentDuration / max(map.originalDuration, 1)), map.pieces.count)
                  + (meetingWords > 0 ? ", words inside a cut: \(meetingLost) of \(meetingWords)" : ""))
        }
        guard original > 0 else { return }
        print("")
        print(String(format: "mic: %.1f h -> %.1f h (%.0f%% cut), words inside a cut: %d of %d",
                     original / 3600, sent / 3600, 100 * (1 - sent / original), lost, words))
        print(String(format: "with the meeting track: %.1f h -> %.1f h sent (%.0f%% less)", wholeTracks / 3600,
                     (wholeTracks - original + sent) / 3600, 100 * (original - sent) / wholeTracks))
    }
}

// MARK: - merge

struct Merge: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Interleave the mic (\"Me\") and meeting tracks and print the transcript.")

    @OptionGroup var meeting: MeetingArgument
    @OptionGroup var provider: ProviderOption

    @Option(help: "Print at most this many lines (0 = all).")
    var limit = 0

    mutating func run() async throws {
        let folder = try meeting.meeting
        let merged = try mergeTracks(folder: folder, provider: provider.provider)
        let lines = merged.render().split(separator: "\n")
        print((limit > 0 ? lines.prefix(limit) : lines[...]).joined(separator: "\n"))
        print("\n\(merged.utterances.count) utterances, speakers \(merged.speakers.joined(separator: " ")), \(merged.droppedEchoes.count) echo lines dropped from the mic track.")
    }
}

func mergeTracks(folder: MeetingFolder, provider: String) throws -> MergedTranscript {
    let mic = try? JSONFiles.read(Transcript.self, from: folder.transcript(provider: provider, track: .mic))
    let sys = try? JSONFiles.read(Transcript.self, from: folder.transcript(provider: provider, track: .sys))
    guard mic != nil || sys != nil else {
        throw AudioBotError("No \(provider) transcripts in \(folder.url.path). Run `transcribe` first.")
    }
    let merged = TrackMerger.merge(mic: mic, system: sys, provider: provider)
    try JSONFiles.write(merged, to: folder.merged(provider: provider))
    return merged
}

// MARK: - name-speakers

struct NameSpeakers: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Name meeting speakers from screenshots (Claude vision + voting).")

    @OptionGroup var meeting: MeetingArgument
    @OptionGroup var provider: ProviderOption

    @Option(help: "Your name as shown in the meeting, so your own tile is ignored.")
    var me: String?

    @Option(help: "Claude model.")
    var model = AnthropicClient.defaultModel

    @Option(help: "Screenshots per speaker.")
    var perSpeaker = 6

    @Option(help: "Transcript lines to print (0 = none).")
    var show = 40

    mutating func run() async throws {
        let folder = try meeting.meeting
        let merged = try mergeTracks(folder: folder, provider: provider.provider)
        let client = AnthropicClient(apiKey: try Secrets.require(.anthropic), model: model)
        let me = self.me ?? AppSettings.load().resolvedMe?.name
        var namer = SpeakerNamer(analyzer: FrameAnalyzer(client: client, selfName: me))
        namer.picker.maxPerSpeaker = perSpeaker

        let started = Date()
        let report = try await namer.run(folder: folder, merged: merged) { print($0) }
        try JSONFiles.write(report, to: folder.speakers(provider: provider.provider))
        print("\nRead screenshots in \(elapsed(since: started)).")

        print("\nSpeakers:")
        for a in report.assignments {
            let tally = a.tally.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
            let verdict = a.name.map { "→ \($0)" } ?? "→ unresolved"
            let same = a.sameNameAs.isEmpty ? "" : "  (same name as \(a.sameNameAs.joined(separator: ", ")))"
            print(String(format: "  %@ %@  share %.0f%%, %d/%d frames  [%@]%@",
                         a.label, verdict, a.share * 100, a.votes, a.frames, tally, same))
        }
        print("Seen on screen: \(report.participantsSeen.joined(separator: ", "))")

        if show > 0 {
            print("\nTranscript:")
            print(merged.render(names: report.names, meName: me ?? "Me").split(separator: "\n").prefix(show).joined(separator: "\n"))
        }
    }
}

// MARK: - analyze-frame

struct AnalyzeFrame: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Ask Claude who is speaking in one or more screenshots.")

    @Argument(help: "JPEG screenshots.")
    var files: [String]

    @Option(help: "Your name as shown in the meeting.")
    var me: String?

    @Option(help: "Claude model.")
    var model = AnthropicClient.defaultModel

    mutating func run() async throws {
        let client = AnthropicClient(apiKey: try Secrets.require(.anthropic), model: model)
        let analyzer = FrameAnalyzer(client: client, selfName: me)
        for file in files {
            let url = URL(fileURLWithPath: (file as NSString).expandingTildeInPath)
            let started = Date()
            let ms = Int(url.deletingPathExtension().lastPathComponent) ?? 0
            let analysis = try await analyzer.analyze(jpeg: try Data(contentsOf: url), offset: Double(ms) / 1000)
            let json = String(decoding: try JSONFiles.encoder().encode(analysis), as: UTF8.self)
            print("\(url.lastPathComponent) (\(elapsed(since: started))):\n\(json)")
        }
    }
}

// MARK: - processes / windows

struct Processes: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List processes Core Audio knows about, and which use the mic or speakers now.")

    mutating func run() async throws {
        let all = try AudioProcesses.all().sorted { ($0.bundleID ?? "") < ($1.bundleID ?? "") }
        for p in all {
            let flags = (p.isRunningInput ? "MIC " : "    ") + (p.isRunningOutput ? "OUT" : "   ")
            print("\(flags)  pid \(String(p.pid).padding(toLength: 6, withPad: " ", startingAt: 0)) \(p.bundleID ?? "?")")
        }
    }
}

struct Windows: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "List displays and on-screen windows (to check meeting window titles).")

    mutating func run() async throws {
        let content = try await ScreenContent.load()
        print("Displays:")
        for d in content.displays { print("  \(d)") }
        print("Windows:")
        for w in content.windows { print("  \(w)") }
    }
}

// MARK: - keys

struct Keys: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Store API keys in the Keychain.",
        subcommands: [Set.self, Status.self])

    struct Set: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Save a key. Reads it from stdin, e.g. `pbpaste | audiobot-cli keys set anthropic`.")

        @Argument(help: "anthropic, assemblyai or gladia.")
        var name: String

        mutating func run() async throws {
            guard let secret = SecretName(rawValue: name) else {
                throw AudioBotError("Unknown key \(name). Use: \(SecretName.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let value: String
            if isatty(STDIN_FILENO) != 0 {
                var buffer = [CChar](repeating: 0, count: 1024)
                guard let line = readpassphrase("\(name) API key: ", &buffer, buffer.count, 0) else {
                    throw AudioBotError("No key entered")
                }
                value = String(cString: line)
            } else {
                value = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            }
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { throw AudioBotError("Empty key") }
            try Secrets.set(secret, value: trimmed)
            print("Saved the \(name) key in the Keychain.")
        }
    }

    struct Status: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Show where each key comes from.")

        mutating func run() async throws {
            for name in SecretName.allCases {
                print("\(name.rawValue): \(Secrets.source(name))")
            }
        }
    }
}


// MARK: - process

/// Saves `--in-person` / `--no-in-person` with the meeting, when given, and returns whether its mic
/// track is split by voice.
func inPersonChoice(_ inPerson: Bool?, folder: MeetingFolder) throws -> Bool {
    if let inPerson {
        return try folder.updateMeta { $0.inPerson = inPerson }.splitsMic
    }
    return (try? JSONFiles.read(MeetingMeta.self, from: folder.meta))?.splitsMic ?? false
}

func makePipeline(provider: String, model: String) throws -> MeetingPipeline {
    let settings = AppSettings.load()
    if settings.me == nil {
        Log.warn("Your name isn't set; using this Mac's account name (\(settings.resolvedMe?.name ?? "none")). Set it with `audiobot-cli settings me \"Your Name\" --alias Nickname`.")
    }
    return try MeetingPipeline.standard(settings: settings, provider: provider, model: model, log: { print("  " + $0) })
}

struct Process_: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "process",
        abstract: "Run every step on meeting folders: transcribe, merge, read screenshots, name the speakers.")

    @Argument(help: "Meeting folders.")
    var folders: [String]

    @OptionGroup var provider: ProviderOption

    @Option(help: "Claude model.")
    var model = AnthropicClient.defaultModel

    @Flag(help: "Redo steps that already have results.")
    var force = false

    @Option(help: "Transcript lines to print per meeting (0 = none).")
    var show = 0

    @Flag(help: "Keep every screenshot (by default the ones the naming step didn't use are deleted).")
    var keepFrames = false

    @Flag(help: "Send the whole mic track, without cutting the long pauses out.")
    var noCut = false

    @Flag(inversion: .prefixedNo, help: "Others spoke in the room: split the mic track by voice (transcribing it again if it wasn't). Saved with each meeting. Default: the meeting's choice, else on when its meeting audio is silent.")
    var inPerson: Bool?

    mutating func run() async throws {
        var pipeline = try makePipeline(provider: provider.provider, model: model)
        pipeline.pruneFrames = !keepFrames
        pipeline.cutSilence = !noCut
        var failures = 0
        for path in folders {
            let folder = MeetingFolder(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
            print("\n== \(folder.id)")
            do {
                if try inPersonChoice(inPerson, folder: folder) { print("  in person: the mic track is split by voice") }
                let report = try await pipeline.run(folder, force: force)
                print(report.describe())
                if show > 0 {
                    let merged = try JSONFiles.read(MergedTranscript.self, from: folder.merged(provider: provider.provider))
                    print(merged.render(names: report.names).split(separator: "\n").prefix(show).joined(separator: "\n"))
                }
            } catch {
                failures += 1
                print("  failed: \(error)")
            }
        }
        if failures > 0 { throw ExitCode(1) }
    }
}

// MARK: - resolve-speakers

struct ResolveSpeakers: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Name the speakers from the whole transcript and every hint (Claude).")

    @OptionGroup var meeting: MeetingArgument
    @OptionGroup var provider: ProviderOption

    @Option(help: "Participants, comma-separated. Default: the list saved with the meeting.")
    var participants: String?

    @Option(help: "Claude model.")
    var model = AnthropicClient.defaultModel

    @Option(help: "Transcript lines to print (0 = none).")
    var show = 30

    mutating func run() async throws {
        let folder = try meeting.meeting
        let pipeline = try makePipeline(provider: provider.provider, model: model)
        let merged = try pipeline.merge(folder)
        let votes = (try? JSONFiles.read(SpeakerReport.self, from: folder.speakers(provider: provider.provider)))?.assignments ?? []
        let list = participants?.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let report = try await pipeline.resolve(folder, merged: merged, screenshotVotes: votes, participants: list, force: true)
        print(report.describe())
        if show > 0 {
            print("")
            print(merged.render(names: report.names).split(separator: "\n").prefix(show).joined(separator: "\n"))
        }
    }
}

// MARK: - import-anarlog

struct ImportAnarlog: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Import Anarlog recordings (mic left, meeting right) as meeting folders.")

    @Argument(help: "Anarlog meeting IDs.")
    var ids: [String] = []

    @Option(help: "Import every Anarlog meeting created on or after this local date (YYYY-MM-DD).")
    var since: String?

    @Option(help: "Where meeting folders go.")
    var root: String?

    mutating func run() async throws {
        var ids = self.ids
        if let since {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = "yyyy-MM-dd"
            guard let date = formatter.date(from: since) else { throw AudioBotError("Use YYYY-MM-DD for --since") }
            ids += try AnarlogImport.meetings(since: date).map(\.id)
        }
        guard !ids.isEmpty else { throw AudioBotError("Give meeting IDs or --since") }
        let rootURL = root.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
            ?? MeetingFolder.defaultRoot
        try FileManager.default.createDirectory(at: rootURL, withIntermediateDirectories: true)
        for id in ids {
            do {
                let (folder, isNew) = try AnarlogImport.importSession(id: id, root: rootURL)
                print("\(isNew ? "imported" : "already imported")  \(folder.url.path)")
            } catch {
                print("skipped  \(id): \(error)")
            }
        }
    }
}

// MARK: - settings

struct SettingsCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "settings",
        abstract: "Show or change settings shared with the app.",
        subcommands: [Show.self, Me.self, PersonCommand.self, Forget.self, SpokenLanguages.self, SummaryLanguage.self],
        defaultSubcommand: Show.self)

    struct Show: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Print the settings.")

        mutating func run() async throws {
            print(AppSettings.url.path)
            print(String(decoding: try JSONFiles.encoder().encode(AppSettings.load()), as: UTF8.self))
        }
    }

    struct Me: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            abstract: "Set your name, as in meeting invites, and the other names people call you.")

        @Argument(help: "Your full name, e.g. \"Marie Tremblay\".")
        var name: String

        @Option(name: .customLong("alias"), help: "Another name people use for you (repeat for several).")
        var aliases: [String] = []

        mutating func run() async throws {
            var settings = AppSettings.load()
            settings.me = Person(name: name, aliases: aliases)
            try settings.save()
            print("Saved: \(name)\(aliases.isEmpty ? "" : " (also \(aliases.joined(separator: ", ")))")")
        }
    }

    struct PersonCommand: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "person",
            abstract: "Add someone you meet, or more names for them.")

        @Argument(help: "Full name, e.g. \"Jonathan Pelletier\".")
        var name: String

        @Option(name: .customLong("alias"), help: "Another name people use (repeat for several).")
        var aliases: [String] = []

        mutating func run() async throws {
            var settings = AppSettings.load()
            settings.remember(Person(name: name, aliases: aliases))
            try settings.save()
            let p = settings.person(named: name)!
            print("Saved: \(p.name)\(p.aliases.isEmpty ? "" : " (also \(p.aliases.joined(separator: ", ")))")")
        }
    }

    struct Forget: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Remove someone from your people.")

        @Argument(help: "Full name.")
        var name: String

        mutating func run() async throws {
            var settings = AppSettings.load()
            settings.forget(name)
            try settings.save()
            print("Removed \(name).")
        }
    }

    struct SpokenLanguages: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "languages",
            abstract: "Set the languages spoken in your meetings, for the transcription.")

        @Argument(help: "Codes, main language first, e.g. fr,en. Or auto: the speech service detects them.")
        var languages: String

        mutating func run() async throws {
            let codes = languages == "auto" ? [] : languages.split(separator: ",").map {
                $0.trimmingCharacters(in: .whitespaces).lowercased()
            }
            try checkLanguages(codes, known: Languages.spoken)
            var settings = AppSettings.load()
            settings.spokenLanguages = codes
            try settings.save()
            print(codes.isEmpty ? "Saved: detect the language" : "Saved: " + codes.map(Languages.name).joined(separator: ", "))
        }
    }

    struct SummaryLanguage: AsyncParsableCommand {
        static let configuration = CommandConfiguration(
            commandName: "summary-language",
            abstract: "Set the language summaries are written in.")

        @Argument(help: "A code, e.g. en (the default), fr, fr-CA.")
        var language: String

        mutating func run() async throws {
            try checkLanguages([language], known: Languages.written)
            var settings = AppSettings.load()
            settings.summaryLanguage = language == Languages.english ? nil : language
            try settings.save()
            print("Saved: summaries in \(Languages.name(language))")
        }
    }
}

/// Fails with the known codes when one isn't among them.
func checkLanguages(_ codes: [String], known: [String]) throws {
    let unknown = codes.filter { !known.contains($0) }
    guard unknown.isEmpty else {
        let list = Languages.byName(known).map { "\($0) (\(Languages.name($0)))" }.joined(separator: ", ")
        throw ValidationError("Unknown language: \(unknown.joined(separator: ", ")). Use one of: \(list)")
    }
}

// MARK: - participants

struct Participants: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Show or change who was in a saved meeting (used to name the speakers).")

    @OptionGroup var meeting: MeetingArgument

    @Option(help: "Replace the list, comma-separated.")
    var set: String?

    @Option(help: "Add someone (a name or nickname you saved); repeat for several.")
    var add: [String] = []

    mutating func run() async throws {
        let folder = try meeting.meeting
        var meta = try JSONFiles.read(MeetingMeta.self, from: folder.meta)
        let settings = AppSettings.load()
        var list = meta.participants ?? []
        if let set {
            list = []
            for name in set.split(separator: ",") { _ = ParticipantList.add(String(name), to: &list, settings: settings) }
        }
        for name in add { _ = ParticipantList.add(name, to: &list, settings: settings) }
        if set != nil || !add.isEmpty {
            meta.participants = list
            try JSONFiles.write(meta, to: folder.meta)
            print("Saved. Run `resolve-speakers` again to use the new list.")
        }
        print(list.isEmpty ? "No participants listed." : list.joined(separator: "\n"))
    }
}

// MARK: - prune-frames

struct PruneFrames: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "prune-frames",
        abstract: "Delete the screenshots the speaker-naming step didn't use (keeps the used ones).")

    @Argument(help: "Meeting folders whose screenshots were already read.")
    var folders: [String]

    @OptionGroup var provider: ProviderOption

    mutating func run() async throws {
        for path in folders {
            let folder = MeetingFolder(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
            guard let report = try? JSONFiles.read(SpeakerReport.self, from: folder.speakers(provider: provider.provider)) else {
                print("\(folder.id): screenshots not read yet; nothing deleted")
                continue
            }
            let used = Set(report.observations.map(\.pick.frameFile))
            guard !used.isEmpty else {
                print("\(folder.id): the naming step used no screenshot; nothing deleted")
                continue
            }
            let removed = try folder.pruneFrames(keeping: used)
            print(String(format: "%@: deleted %d screenshots (%.0f MB), kept %d", folder.id, removed.count,
                         Double(removed.bytes) / 1_000_000, used.count))
        }
    }
}

// MARK: - summarize, export

func exportDirectory(_ option: String?, settings: AppSettings) -> URL? {
    if let option { return URL(fileURLWithPath: (option as NSString).expandingTildeInPath, isDirectory: true) }
    return settings.exportFolderURL
}

struct Summarize: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Write the summary of transcribed meetings (summary.json), and their Markdown file.")

    @Argument(help: "Meeting folders, already transcribed (`process`).")
    var folders: [String]

    @Option(help: "Folder for the Markdown file. Default: the export folder in the settings, if any.")
    var to: String?

    @Option(help: "Claude model.")
    var model = AnthropicClient.defaultModel

    @Option(help: "Write in this language this time, e.g. fr. Default: the settings' summary language (English unless set).")
    var language: String?

    @Flag(help: "Summarize again even when the saved summary is up to date.")
    var force = false

    mutating func run() async throws {
        var settings = AppSettings.load()
        if let language {
            try checkLanguages([language], known: Languages.written)
            settings.summaryLanguage = language
        }
        let summarizer = Summarizer(client: AnthropicClient(apiKey: try Secrets.require(.anthropic), model: model))
        let directory = exportDirectory(to, settings: settings)
        for path in folders {
            let folder = MeetingFolder(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
            print("\n== \(folder.id)")
            let content = try MeetingContent.load(folder, settings: settings)
            if !force, let saved = content.summary, content.summaryChanges(model: model).isEmpty,
               saved.inputs.languageCode == content.summaryLanguage {
                print("  summary is up to date (--force to redo it)")
                continue
            }
            let started = Date()
            let file = try await summarizer.generate(folder, settings: settings)
            print("  summarized in \(elapsed(since: started))")
            if let directory {
                print("  wrote \(try MarkdownExporter.exportSaved(folder, settings: settings, to: directory).path)")
            }
            print("")
            print("TL;DR: \(file.summary.tldr)")
            for item in file.summary.actionItems { print(MarkdownExporter.actionLine(item)) }
        }
    }
}

struct Export: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Export meetings as one Markdown file each: details, summary, notes and transcript.")

    @Argument(help: "Meeting folders.")
    var folders: [String]

    @Option(help: "Folder for the Markdown file. Default: the export folder in the settings.")
    var to: String?

    mutating func run() async throws {
        let settings = AppSettings.load()
        guard let directory = exportDirectory(to, settings: settings) else {
            throw AudioBotError("No export folder: pass --to, or set one in the app's Settings")
        }
        for path in folders {
            let folder = MeetingFolder(url: URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true))
            let record = try MarkdownExporter.exportSaved(folder, settings: settings, to: directory)
            print("\(folder.id): wrote \(record.path)")
        }
    }
}
