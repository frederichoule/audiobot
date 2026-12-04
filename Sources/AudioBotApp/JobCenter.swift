import AudioBotCore
import Foundation

/// Long work on a meeting (transcribing, naming the speakers, summarizing), one job at a time per
/// meeting, off the main thread. Finished steps are saved in the folder, so a failed job can be
/// started again without paying twice.
@MainActor
@Observable
final class JobCenter {
    enum Kind: Sendable {
        case transcribe
        case identify
        case summarize
    }

    struct Job {
        var kind: Kind
        var step: String
    }

    struct Failure {
        var kind: Kind
        var message: String
    }

    private(set) var running: [String: Job] = [:]
    private(set) var failures: [String: Failure] = [:]
    @ObservationIgnored private var tasks: [String: Task<Void, Never>] = [:]

    func isRunning(_ uid: String) -> Bool { running[uid] != nil }

    func start(_ kind: Kind, uid: String, folder: MeetingFolder) {
        guard running[uid] == nil else { return }
        failures[uid] = nil
        running[uid] = Job(kind: kind, step: "Starting…")
        let settings = AppController.shared.recorder.settings
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        tasks[uid] = Task {
            let progress = Task {
                for await step in stream { self.running[uid]?.step = step }
            }
            do {
                try await Self.perform(kind, folder: folder, settings: settings) { continuation.yield($0) }
            } catch is CancellationError {
            } catch {
                if !Task.isCancelled { failures[uid] = Failure(kind: kind, message: Self.describe(error)) }
            }
            continuation.finish()
            await progress.value
            running[uid] = nil
            tasks[uid] = nil
            let library = AppController.shared.library
            await library.refresh(uid: uid)
            // A title typed while the job worked in the folder: rename now.
            if library.open?.uid == uid { library.open?.commitTitle() }
        }
    }

    /// Stops a meeting's job and waits for it to end.
    func cancel(_ uid: String) async {
        guard let task = tasks[uid] else { return }
        task.cancel()
        await task.value
    }

    /// The work itself. Nonisolated, so it runs off the main thread: reading the Keychain can show a
    /// macOS prompt that blocks the thread asking.
    nonisolated static func perform(_ kind: Kind, folder: MeetingFolder, settings: AppSettings,
                                    report: @escaping @Sendable (String) -> Void) async throws {
        switch kind {
        case .transcribe:
            report("Transcribing both sides of the call…")
            let pipeline = try MeetingPipeline.standard(settings: settings, log: { line in
                // "[3/18] 000123.jpg: Julie": screenshot progress.
                if let range = line.range(of: #"\[\d+/\d+\]"#, options: .regularExpression) {
                    report("Reading screenshots \(line[range].dropFirst().dropLast())…")
                }
            })
            try await pipeline.transcribe(folder)
            try Task.checkCancellation()
            report("Putting both sides together…")
            let merged = try pipeline.merge(folder)
            report("Reading screenshots…")
            let votes = try await pipeline.readScreenshots(folder, merged: merged)
            if let votes { try pipeline.pruneUnusedFrames(folder, report: votes) }
            try Task.checkCancellation()
            report("Naming the speakers…")
            _ = try await pipeline.resolve(folder, merged: merged, screenshotVotes: votes?.assignments ?? [])
        case .identify:
            report("Naming the speakers…")
            let pipeline = try MeetingPipeline.standard(settings: settings)
            let merged = try JSONFiles.read(MergedTranscript.self, from: folder.merged(provider: pipeline.stt.name))
            let votes = try? JSONFiles.read(SpeakerReport.self, from: folder.speakers(provider: pipeline.stt.name))
            _ = try await pipeline.resolve(folder, merged: merged, screenshotVotes: votes?.assignments ?? [], force: true)
        case .summarize:
            report("Writing the summary…")
            let client = AnthropicClient(apiKey: try Secrets.require(.anthropic))
            try await Summarizer(client: client).generate(folder, settings: settings)
        }
    }

    nonisolated static func describe(_ error: Error) -> String {
        let text = (error as? AudioBotError)?.description ?? error.localizedDescription
        for name in [SecretName.anthropic, .elevenlabs] where text.contains("No \(name.rawValue) API key") {
            let label = name == .anthropic ? "Anthropic" : "ElevenLabs"
            return "No \(label) API key. Add it in Settings → API Keys."
        }
        return text
    }
}
