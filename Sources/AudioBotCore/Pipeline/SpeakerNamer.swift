import Foundation

/// Picks screenshots for each speaker label, asks Claude about each one (cached per frame), and votes.
public struct SpeakerNamer: Sendable {
    public var analyzer: FrameAnalyzer
    public var picker = FramePicker()
    public var concurrency = 4
    public var minShare = 0.6
    public var minVotes = 3

    public init(analyzer: FrameAnalyzer) {
        self.analyzer = analyzer
    }

    public func run(folder: MeetingFolder, merged: MergedTranscript,
                    progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> SpeakerReport {
        let frames = try folder.frameIndex()
        guard !frames.isEmpty else { throw AudioBotError("No screenshots in \(folder.frames.path)") }
        let picks = picker.pick(utterances: merged.utterances, frames: frames)
        let byFile = Dictionary(frames.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
        let needed = Array(Set(picks.map(\.frameFile))).sorted().compactMap { byFile[$0] }
        progress("\(picks.count) moments picked for \(Set(picks.map(\.speaker)).count) speakers, \(needed.count) screenshots to read")

        var results: [String: (FrameAnalysis?, String?)] = [:]
        let analyzer = self.analyzer
        try await withThrowingTaskGroup(of: (String, FrameAnalysis?, String?).self) { group in
            var queue = needed[...]
            func addNext() {
                guard let frame = queue.popFirst() else { return }
                group.addTask {
                    let cache = folder.frameAnalysis(for: frame)
                    if let cached = try? JSONFiles.read(FrameAnalysis.self, from: cache) {
                        return (frame.url.lastPathComponent, cached, nil)
                    }
                    do {
                        let analysis = try await analyzer.analyze(jpeg: try Data(contentsOf: frame.url), offset: frame.offset)
                        try? JSONFiles.write(analysis, to: cache)
                        return (frame.url.lastPathComponent, analysis, nil)
                    } catch {
                        return (frame.url.lastPathComponent, nil, "\(error)")
                    }
                }
            }
            for _ in 0..<concurrency { addNext() }
            var done = 0
            while let (file, analysis, error) = try await group.next() {
                results[file] = (analysis, error)
                done += 1
                let who = analysis.map { $0.activeSpeaker ?? "nobody" } ?? "error"
                progress("  [\(done)/\(needed.count)] \(file): \(who)\(error.map { " — \($0)" } ?? "")")
                addNext()
            }
        }

        let observations = picks.map { pick in
            FrameObservation(pick: pick, analysis: results[pick.frameFile]?.0, error: results[pick.frameFile]?.1)
        }
        return SpeakerReport(
            provider: merged.provider,
            assignments: SpeakerVoting.assign(observations: observations, minShare: minShare, minVotes: minVotes),
            participantsSeen: SpeakerVoting.participantsSeen(observations),
            observations: observations)
    }
}
