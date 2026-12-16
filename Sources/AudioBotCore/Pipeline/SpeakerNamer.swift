import Foundation

/// Picks moments for each speaker label, asks Claude about the screenshot of each one (cached per
/// frame), and votes.
///
/// With several screens, each moment is first looked at on the screen with the most screenshots
/// (the meeting changes its screen while others talk, which is when screenshots are taken), and on
/// the next screen only when Claude sees no meeting there.
public struct SpeakerNamer: Sendable {
    public var analyzer: FrameAnalyzer
    public var picker = FramePicker()
    public var concurrency = 4
    public var minShare = 0.6
    public var minVotes = 3

    public init(analyzer: FrameAnalyzer) {
        self.analyzer = analyzer
    }

    private typealias Result = (analysis: FrameAnalysis?, error: String?)

    public func run(folder: MeetingFolder, merged: MergedTranscript,
                    progress: @escaping @Sendable (String) -> Void = { _ in }) async throws -> SpeakerReport {
        let frames = try folder.frameIndex()
        guard !frames.isEmpty else { throw AudioBotError("No screenshots in \(folder.frames.path)") }
        let screens = Self.screens(frames)
        let moments = picker.moments(utterances: merged.utterances, skipping: Set(merged.roomVoices ?? []))
        progress("\(moments.count) moments picked for \(Set(moments.map(\.speaker)).count) speakers"
                 + (screens.count > 1 ? ", on \(screens.count) screens" : ""))

        var results: [String: Result] = [:]
        // By moment: what the screenshot that shows the meeting says (or the error), else what the
        // first screenshot without the meeting says.
        var seen: [Int: FrameObservation] = [:]
        var notShown: [Int: FrameObservation] = [:]
        var open = Array(moments.indices)
        var counted = (done: 0, total: 0)
        for screen in screens where !open.isEmpty {
            let tries = open.compactMap { i in picker.pick(moments[i], frames: screen).map { (i, $0) } }
            let byFile = Dictionary(screen.map { ($0.url.lastPathComponent, $0) }, uniquingKeysWith: { a, _ in a })
            let needed = Set(tries.map(\.1.frameFile)).subtracting(results.keys).sorted().compactMap { byFile[$0] }
            counted.total += needed.count
            progress("\(needed.count) screenshots to read" + (screens.count > 1 ? " on screen \(screen[0].screen)" : ""))
            results.merge(try await analyze(needed, in: folder, counted: &counted, progress: progress)) { a, _ in a }

            let tried = Set(tries.map(\.0))
            var stillOpen = open.filter { !tried.contains($0) }
            for (i, pick) in tries {
                let result = results[pick.frameFile]
                let observation = FrameObservation(pick: pick, analysis: result?.analysis, error: result?.error)
                if let analysis = result?.analysis, !analysis.showsMeeting {
                    if notShown[i] == nil { notShown[i] = observation }
                    stillOpen.append(i)
                } else {
                    seen[i] = observation
                }
            }
            open = stillOpen.sorted()
        }

        // A screenshot counts once per speaker.
        var used = Set<String>()
        let observations = moments.indices.compactMap { seen[$0] ?? notShown[$0] }
            .filter { used.insert($0.pick.speaker + "/" + $0.pick.frameFile).inserted }
        return SpeakerReport(
            provider: merged.provider,
            assignments: SpeakerVoting.assign(observations: observations, minShare: minShare, minVotes: minVotes),
            participantsSeen: SpeakerVoting.participantsSeen(observations),
            observations: observations)
    }

    /// The screenshots of each screen, oldest first, the screen with the most screenshots first.
    static func screens(_ frames: [FrameRef]) -> [[FrameRef]] {
        Dictionary(grouping: frames, by: \.screen)
            .sorted { a, b in (a.value.count, b.key) > (b.value.count, a.key) }
            .map { $0.value.sorted { $0.offset < $1.offset } }
    }

    /// Asks Claude about each frame, `concurrency` at a time, reading and saving the cache. Keyed by file name.
    private func analyze(_ frames: [FrameRef], in folder: MeetingFolder, counted: inout (done: Int, total: Int),
                         progress: @escaping @Sendable (String) -> Void) async throws -> [String: Result] {
        var results: [String: Result] = [:]
        let analyzer = self.analyzer
        var done = counted.done
        let total = counted.total
        try await withThrowingTaskGroup(of: (String, FrameAnalysis?, String?).self) { group in
            var queue = frames[...]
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
            while let (file, analysis, error) = try await group.next() {
                results[file] = (analysis, error)
                done += 1
                let who = analysis.map { $0.showsMeeting ? $0.activeSpeaker ?? "nobody" : "no meeting" } ?? "error"
                progress("  [\(done)/\(total)] \(file): \(who)\(error.map { " — \($0)" } ?? "")")
                addNext()
            }
        }
        counted.done = done
        return results
    }
}
