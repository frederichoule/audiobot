import Foundation
import Testing
@testable import AudioBotCore

private func utt(_ speaker: String, _ start: Double, _ end: Double, _ text: String) -> Utterance {
    Utterance(speaker: speaker, start: start, end: end, text: text)
}

private func frames(every step: Double, until end: Double) -> [FrameRef] {
    stride(from: 0.0, through: end, by: step).map {
        FrameRef(offset: $0, url: URL(fileURLWithPath: "/tmp/frames/" + FrameRef.fileName(offset: $0)))
    }
}

@Suite struct TrackMergerTests {
    @Test func interleavesByStartTime() {
        let mic = Transcript(provider: "t", track: "mic", languages: [], audioDuration: nil, utterances: [
            utt("X", 5, 7, "bonjour tout le monde"),
            utt("X", 20, 22, "okay let's start"),
        ])
        let sys = Transcript(provider: "t", track: "sys", languages: [], audioDuration: nil, utterances: [
            utt("A", 0, 4, "hello hello"),
            utt("B", 10, 15, "salut ça va"),
        ])
        let merged = TrackMerger.merge(mic: mic, system: sys, provider: "t")
        #expect(merged.utterances.map(\.speaker) == ["A", "ME", "B", "ME"])
        #expect(merged.droppedEchoes.isEmpty)
    }

    @Test func dropsMicEchoOfMeetingAudio() {
        let mic = Transcript(provider: "t", track: "mic", languages: [], audioDuration: nil, utterances: [
            utt("ME", 10.2, 14.8, "on livre le projet vendredi"),   // echo of B
            utt("ME", 16, 18, "parfait merci"),                     // real
        ])
        let sys = Transcript(provider: "t", track: "sys", languages: [], audioDuration: nil, utterances: [
            utt("B", 10, 15, "On livre le projet vendredi, normalement."),
        ])
        let merged = TrackMerger.merge(mic: mic, system: sys, provider: "t")
        #expect(merged.droppedEchoes.map(\.text) == ["on livre le projet vendredi"])
        #expect(merged.utterances.map(\.text) == ["On livre le projet vendredi, normalement.", "parfait merci"])
    }

    @Test func keepsMicSpeechThatOverlapsDifferentWords() {
        let mic = Transcript(provider: "t", track: "mic", languages: [], audioDuration: nil, utterances: [
            utt("ME", 10, 13, "wait can I add something"),
        ])
        let sys = Transcript(provider: "t", track: "sys", languages: [], audioDuration: nil, utterances: [
            utt("A", 9, 14, "so the budget for next quarter is fixed"),
        ])
        #expect(TrackMerger.merge(mic: mic, system: sys, provider: "t").droppedEchoes.isEmpty)
    }

    @Test func rendersNamesAndUnknownLabels() {
        let merged = MergedTranscript(provider: "t", utterances: [utt("A", 61, 63, "Hi"), utt("ME", 64, 65, "Hey"),
                                                                  utt("B", 3700, 3702, "Bye")], droppedEchoes: [])
        let text = merged.render(names: ["A": "Alice"], meName: "Sam")
        #expect(text == "[00:01:01] Alice: Hi\n[00:01:04] Sam: Hey\n[01:01:40] Speaker B: Bye")
    }
}

@Suite struct FramePickerTests {
    @Test func picksCleanUtterancesAndSkipsMe() {
        let utterances = [
            utt("A", 0, 5, "long clean A"),
            utt("B", 4, 9, "overlaps A"),         // overlaps A by 1 s: not clean
            utt("B", 20, 26, "clean B"),
            utt("ME", 30, 40, "me talking"),
            utt("A", 50, 52, "too short"),
        ]
        var picker = FramePicker()
        picker.minClean = 1
        let picks = picker.pick(utterances: utterances, frames: frames(every: 1, until: 60))
        #expect(Set(picks.map(\.speaker)) == ["A", "B"])
        #expect(picks.first { $0.speaker == "B" }?.text == "clean B")
        // Target is the middle plus the indicator lag: 23.5 for B.
        #expect(picks.first { $0.speaker == "B" }?.frameOffset == 23)
    }

    @Test func spreadsPicksAcrossTheMeeting() {
        let utterances = (0..<20).map { utt("A", Double($0) * 10, Double($0) * 10 + 4, "u\($0)") }
        var picker = FramePicker()
        picker.maxPerSpeaker = 4
        let picks = picker.pick(utterances: utterances, frames: frames(every: 1, until: 200))
        #expect(picks.map(\.text) == ["u0", "u6", "u13", "u19"])
    }

    @Test func usesLastFrameBeforeWhenScreenDidNotChange() {
        let only = [FrameRef(offset: 2, url: URL(fileURLWithPath: "/tmp/000002000.jpg"))]
        let picks = FramePicker().pick(utterances: [utt("A", 100, 104, "x")], frames: only)
        #expect(picks.first?.frameOffset == 2)
    }

    @Test func relaxesDurationWhenTooFewCleanUtterances() {
        let utterances = [utt("A", 0, 1.5, "short one"), utt("A", 10, 11.6, "short two")]
        let picks = FramePicker().pick(utterances: utterances, frames: frames(every: 1, until: 20))
        #expect(picks.count == 2)
    }
}

@Suite struct SpeakerNamerTests {
    final class Lines: @unchecked Sendable {
        private let lock = NSLock()
        private var all: [String] = []
        func add(_ line: String) { lock.lock(); all.append(line); lock.unlock() }
        var lines: [String] { lock.lock(); defer { lock.unlock() }; return all }
    }

    /// Two screens with cached answers, so Claude is never called: screen 1 has a screenshot every
    /// 2 s, screen 2 every second. Only `meetingOn` shows the meeting, with Alice Martin speaking.
    private func folder(meetingOn: Int) throws -> MeetingFolder {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-tests-\(UUID().uuidString)")
        let folder = try MeetingFolder.create(root: root, startedAt: Date(timeIntervalSince1970: 1_800_000_000), title: nil)
        for (screen, step) in [(1, 2.0), (2, 1.0)] {
            for offset in stride(from: 0.0, through: 40, by: step) {
                let frame = FrameRef(offset: offset, url: folder.frames.appendingPathComponent(
                    FrameRef.fileName(offset: offset, screen: screen)), screen: screen)
                try Data().write(to: frame.url)
                let analysis = screen == meetingOn
                    ? FrameAnalysis(platform: "google_meet", layout: "gallery", visibleParticipants: ["Alice Martin", "You"],
                                    activeSpeaker: "Alice Martin", indicator: "blue ring", confidence: "high")
                    : FrameAnalysis(platform: "unknown", layout: "no_meeting_visible", visibleParticipants: [],
                                    activeSpeaker: nil, indicator: "no meeting", confidence: "high")
                try JSONFiles.write(analysis, to: folder.frameAnalysis(for: frame))
            }
        }
        return folder
    }

    private func run(_ folder: MeetingFolder, lines: Lines) async throws -> SpeakerReport {
        let merged = MergedTranscript(provider: "t", utterances: [
            utt("A", 0, 5, "one"), utt("ME", 6, 8, "me"), utt("A", 10, 15, "two"), utt("A", 20, 25, "three"),
        ], droppedEchoes: [])
        let namer = SpeakerNamer(analyzer: FrameAnalyzer(client: AnthropicClient(apiKey: "unused")))
        return try await namer.run(folder: folder, merged: merged, progress: { lines.add($0) })
    }

    @Test func readsTheOtherScreenWhenTheFirstShowsNoMeeting() async throws {
        let lines = Lines()
        let report = try await run(try folder(meetingOn: 1), lines: lines)
        #expect(report.names["A"] == "Alice Martin")
        #expect(report.observations.count == 3)
        #expect(report.observations.allSatisfy { !$0.pick.frameFile.contains("-") })
        // The screen with more screenshots is read first.
        #expect(lines.lines.contains("3 screenshots to read on screen 2"))
        #expect(lines.lines.contains("3 screenshots to read on screen 1"))
    }

    @Test func readsOneScreenWhenItShowsTheMeeting() async throws {
        let lines = Lines()
        let report = try await run(try folder(meetingOn: 2), lines: lines)
        #expect(report.names["A"] == "Alice Martin")
        #expect(report.observations.map(\.pick.frameFile) == ["000003000-2.jpg", "000013000-2.jpg", "000023000-2.jpg"])
        #expect(!lines.lines.contains { $0.contains("on screen 1") })
    }
}

@Suite struct SpeakerVotingTests {
    private func obs(_ label: String, _ speaker: String?, _ confidence: String = "high", at t: Double = 0) -> FrameObservation {
        let pick = FramePick(speaker: label, utteranceStart: t, utteranceEnd: t + 3, text: "", target: t + 1.5,
                             frameOffset: t + 1, frameFile: FrameRef.fileName(offset: t + 1))
        let analysis = FrameAnalysis(platform: "google_meet", layout: "gallery", visibleParticipants: ["Alice Martin", "Bob Roy", "You"],
                                     activeSpeaker: speaker, indicator: "", confidence: confidence)
        return FrameObservation(pick: pick, analysis: analysis)
    }

    @Test func cleansSuffixes() {
        #expect(SpeakerVoting.clean("  Alice Martin (Presenting) ") == "Alice Martin")
        #expect(SpeakerVoting.clean("Bob  Roy (Host) (Guest)") == "Bob Roy")
    }

    @Test func assignsMajorityName() {
        let observations = [obs("A", "Alice Martin"), obs("A", "alice martin"), obs("A", "Alice Martin (Presenting)"),
                            obs("A", "Bob Roy", "low"), obs("A", nil)]
        let a = SpeakerVoting.assign(observations: observations).first!
        #expect(a.name == "Alice Martin")
        #expect(a.votes == 3)
        #expect(a.frames == 5)
        #expect(a.share > 0.9)
    }

    @Test func leavesWeakEvidenceUnresolved() {
        let observations = [obs("B", "Bob Roy"), obs("B", "Alice Martin"), obs("B", nil), obs("B", "Bob Roy", "low")]
        #expect(SpeakerVoting.assign(observations: observations).first?.name == nil)
    }

    @Test func ignoresYouTile() {
        let observations = [obs("A", "You"), obs("A", "You"), obs("A", "You")]
        #expect(SpeakerVoting.assign(observations: observations).first?.name == nil)
    }

    @Test func flagsTwoLabelsWithTheSameName() {
        let observations = (0..<3).map { obs("A", "Alice Martin", at: Double($0)) } + (0..<3).map { obs("C", "Alice Martin", at: Double($0) + 10) }
        let result = SpeakerVoting.assign(observations: observations)
        #expect(result.first { $0.label == "A" }?.sameNameAs == ["C"])
        #expect(result.first { $0.label == "C" }?.sameNameAs == ["A"])
    }

    @Test func listsParticipantsSeen() {
        // Equal counts: alphabetical, so the order is stable from run to run.
        #expect(SpeakerVoting.participantsSeen([obs("A", nil), obs("B", nil)]) == ["Alice Martin", "Bob Roy"])
    }
}
