import Foundation

public enum Pipeline {
    /// The speech-to-text service used unless another is asked for.
    public static let defaultProvider = "elevenlabs"
}

/// Runs a meeting folder through every step: transcribe, merge, read screenshots (when there are
/// any), and name the speakers. Each step saves its result in the folder and is skipped when that
/// result already exists, so a run can be repeated after an error without paying twice.
public struct MeetingPipeline: Sendable {
    public var stt: any TranscriptionProvider
    public var claude: AnthropicClient
    public var me: Person?
    /// Known people, for their aliases.
    public var people: [Person]
    public var log: @Sendable (String) -> Void
    /// After the screenshots are read, delete the ones the speaker-naming step didn't use.
    public var pruneFrames = true
    /// Take the long pauses out of each track before sending it (`SilenceCut`): the service bills
    /// by the length sent.
    public var cutSilence = true

    public init(stt: any TranscriptionProvider, claude: AnthropicClient, me: Person?, people: [Person] = [],
                log: @escaping @Sendable (String) -> Void = { _ in }) {
        self.stt = stt
        self.claude = claude
        self.me = me
        self.people = people
        self.log = log
    }

    @discardableResult
    public func run(_ folder: MeetingFolder, force: Bool = false) async throws -> ResolverReport {
        try await transcribe(folder, force: force)
        let merged = try merge(folder)
        let votes = try await readScreenshots(folder, merged: merged, force: force)
        if pruneFrames, let votes { try pruneUnusedFrames(folder, report: votes) }
        return try await resolve(folder, merged: merged, screenshotVotes: votes?.assignments ?? [], force: force)
    }

    /// Deletes the screenshots that `report` didn't look at. The ones it used stay, as evidence of
    /// who is who. Does nothing when the report looked at none.
    public func pruneUnusedFrames(_ folder: MeetingFolder, report: SpeakerReport) throws {
        let used = Set(report.observations.map(\.pick.frameFile))
        guard !used.isEmpty else { return }
        let removed = try folder.pruneFrames(keeping: used)
        if removed.count > 0 {
            log(String(format: "deleted %d unused screenshots (%.0f MB), kept the %d used ones",
                       removed.count, Double(removed.bytes) / 1_000_000, used.count))
        }
    }

    /// Sends each track that has audio and no transcript yet, and the mic again when it was split
    /// by voice and the meeting's `splitsMic` now says otherwise (or the reverse). Both tracks go in
    /// parallel. A new transcript makes the speaker names out of date: they are deleted, so
    /// `resolve` runs again.
    public func transcribe(_ folder: MeetingFolder, force: Bool = false) async throws {
        let stt = self.stt
        let log = self.log
        let cut = self.cutSilence
        let splitMic = (try? JSONFiles.read(MeetingMeta.self, from: folder.meta))?.splitsMic ?? false
        let micIsStale = folder.micTranscriptIsStale(provider: stt.name, splitsMic: splitMic)
        try await withThrowingTaskGroup(of: Void.self) { group in
            for track in Track.allCases {
                let output = folder.transcript(provider: stt.name, track: track)
                let audio = folder.audioForUpload(track)
                guard FileManager.default.fileExists(atPath: audio.path) else { continue }
                let stale = track == .mic && micIsStale
                if !force && !stale && FileManager.default.fileExists(atPath: output.path) { continue }
                if stale { log("[mic] transcribing again, " + (splitMic ? "split by voice" : "as one voice")) }
                group.addTask {
                    let started = Date()
                    let transcript = try await TrackTranscription.run(stt: stt, folder: folder, track: track,
                                                                      cut: cut, splitMic: splitMic, log: log)
                    try JSONFiles.write(transcript, to: output)
                    try? FileManager.default.removeItem(at: folder.resolved(provider: stt.name))
                    log(String(format: "[%@] transcribed in %.0fs: %d lines, speakers %@", track.rawValue,
                               Date().timeIntervalSince(started), transcript.utterances.count,
                               transcript.speakers.joined(separator: " ")))
                }
            }
            try await group.waitForAll()
        }
    }

    public func merge(_ folder: MeetingFolder) throws -> MergedTranscript {
        let mic = try? JSONFiles.read(Transcript.self, from: folder.transcript(provider: stt.name, track: .mic))
        let sys = try? JSONFiles.read(Transcript.self, from: folder.transcript(provider: stt.name, track: .sys))
        guard mic != nil || sys != nil else {
            throw AudioBotError("No \(stt.name) transcripts in \(folder.url.path)")
        }
        let merged = TrackMerger.merge(mic: mic, system: sys, provider: stt.name)
        try JSONFiles.write(merged, to: folder.merged(provider: stt.name))
        return merged
    }

    /// Screenshot voting, when the folder has screenshots. Nil otherwise. Room voices are never on
    /// screen: only the meeting audio's voices are looked for. Their letters don't change when the
    /// mic is transcribed again, so a saved report stays good.
    public func readScreenshots(_ folder: MeetingFolder, merged: MergedTranscript, force: Bool = false) async throws -> SpeakerReport? {
        let output = folder.speakers(provider: stt.name)
        if !force, let saved = try? JSONFiles.read(SpeakerReport.self, from: output) { return saved }
        guard !(try folder.frameIndex()).isEmpty else { return nil }
        let namer = SpeakerNamer(analyzer: FrameAnalyzer(client: claude, selfName: me?.name))
        let report = try await namer.run(folder: folder, merged: merged, progress: log)
        try JSONFiles.write(report, to: output)
        return report
    }

    public func resolve(_ folder: MeetingFolder, merged: MergedTranscript, screenshotVotes: [SpeakerAssignment] = [],
                        participants: [String]? = nil, force: Bool = false) async throws -> ResolverReport {
        let output = folder.resolved(provider: stt.name)
        if !force, let saved = try? JSONFiles.read(ResolverReport.self, from: output) { return saved }
        let meta = try? JSONFiles.read(MeetingMeta.self, from: folder.meta)
        let sys = try? JSONFiles.read(Transcript.self, from: folder.transcript(provider: stt.name, track: .sys))
        let names = participants ?? meta?.participants ?? []
        let confirmed = SpeakerEdits.load(folder, provider: stt.name).confirmedVoices
        // The speech service's name guesses for both tracks; the mic's only when it was split.
        var guesses = sys?.inferredNames ?? [:]
        var loudness: [String: Double] = [:]
        if merged.hasRoomVoices {
            let mic = try? JSONFiles.read(Transcript.self, from: folder.transcript(provider: stt.name, track: .mic))
            let room = TrackMerger.roomLabels(mic: mic, system: sys)
            for (label, name) in mic?.inferredNames ?? [:] {
                if let merged = room[label] { guesses[merged] = name }
            }
            do {
                loudness = try RoomLoudness.measure(folder, merged: merged)
            } catch {
                log("could not measure the room voices: \(error)")
            }
        }
        let input = SpeakerResolver.Input(merged: merged, me: me, participants: names,
                                          serviceGuesses: guesses,
                                          screenshotVotes: screenshotVotes,
                                          participantAliases: AppSettings(people: people).aliases(for: names),
                                          confirmedNames: confirmed, roomLoudness: loudness)
        let started = Date()
        let report = try await SpeakerResolver(client: claude).resolve(input)
        try JSONFiles.write(report, to: output)
        log(String(format: "named the speakers in %.0fs", Date().timeIntervalSince(started)))
        return report
    }
}

extension MeetingPipeline {
    /// The pipeline with the user's settings, and the API keys from the environment or the Keychain.
    /// Reading the Keychain can show a macOS prompt that blocks the thread: don't call this on the
    /// main thread.
    public static func standard(settings: AppSettings = .load(), provider: String = Pipeline.defaultProvider,
                                model: String = AnthropicClient.defaultModel,
                                log: @escaping @Sendable (String) -> Void = { _ in }) throws -> MeetingPipeline {
        MeetingPipeline(stt: try TranscriptionProviders.make(provider, settings: settings.providerSettings),
                        claude: AnthropicClient(apiKey: try Secrets.require(.anthropic), model: model),
                        me: settings.resolvedMe, people: settings.people, log: log)
    }
}

extension Summarizer {
    /// Summarizes the meeting and saves summary.json. Needs the transcript. Exporting is separate
    /// (`MarkdownExporter.exportSaved`).
    @discardableResult
    public func generate(_ folder: MeetingFolder, settings: AppSettings) async throws -> SummaryFile {
        let file = try await summarize(MeetingContent.load(folder, settings: settings))
        try JSONFiles.write(file, to: folder.summary)
        return file
    }
}

extension ResolverReport {
    /// A short text table: label, name, confidence, evidence.
    public func describe() -> String {
        var lines: [String] = []
        let room = Set(roomVoices ?? [])
        if let me, room.isEmpty { lines.append("  Me → \(me.name)") }
        for s in resolution.speakers.sorted(by: { $0.label < $1.label }) {
            let name = names[s.label] ?? "unresolved"
            let place = !room.contains(s.label) ? ""
                : roomLoudness?[s.label].map { String(format: " (room, %.0f dBFS)", $0) } ?? " (room)"
            lines.append("  \(s.label)\(place) → \(name) [\(s.confidence)] \(s.evidence)")
        }
        for m in resolution.merges { lines.append("  same person: \(m.labels.joined(separator: " + ")) — \(m.reason)") }
        if !serviceGuesses.isEmpty {
            lines.append("  speech service guessed: " + serviceGuesses.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: ", ")
                         + (droppedGuesses.isEmpty ? "" : " (dropped: " + droppedGuesses.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ") + ")"))
        }
        for w in warnings { lines.append("  warning: \(w)") }
        return lines.joined(separator: "\n")
    }
}
