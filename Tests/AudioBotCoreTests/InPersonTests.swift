import AVFoundation
import Foundation
import Testing
@testable import AudioBotCore

private func utt(_ speaker: String, _ start: Double, _ end: Double, _ text: String) -> Utterance {
    Utterance(speaker: speaker, start: start, end: end, text: text)
}

private func transcript(_ track: Track, split: Bool?, _ utterances: [Utterance]) -> Transcript {
    Transcript(provider: "t", track: track.rawValue, languages: [], audioDuration: nil, utterances: utterances,
               splitByVoice: split)
}

private func makeFolder() throws -> MeetingFolder {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-tests-\(UUID().uuidString)")
    return try MeetingFolder.create(root: root, startedAt: Date(timeIntervalSince1970: 1_800_000_000), title: nil)
}

private func meta(sysPeak: Float, inPerson: Bool? = nil, importedFrom: String? = nil) -> MeetingMeta {
    let tracks = [("mic", Float(0.8)), ("sys", sysPeak)].map { name, peak in
        TrackInfo(name: name, file: "\(name).caf", sampleRate: 16_000, firstBufferOffset: 0, paddedSeconds: 0,
                  durationSeconds: 60, peak: peak)
    }
    var meta = MeetingMeta(id: "m", title: nil, startedAt: Date(timeIntervalSince1970: 1_800_000_000), endedAt: nil,
                           audioSource: "global", tappedProcesses: [], voiceProcessing: false, tracks: tracks,
                           display: nil, frameCount: 0)
    meta.inPerson = inPerson
    meta.importedFrom = importedFrom
    return meta
}

@Suite struct InPersonMergeTests {
    @Test func roomVoicesTakeTheLettersAfterTheMeetingTrack() {
        let mic = transcript(.mic, split: true, [
            utt("A", 5, 7, "bonjour tout le monde"),
            utt("B", 8, 10, "salut Fred"),
            utt("A", 20, 22, "on commence"),
        ])
        let sys = transcript(.sys, split: true, [utt("A", 0, 4, "hello hello"), utt("B", 12, 15, "can you hear me")])
        let merged = TrackMerger.merge(mic: mic, system: sys, provider: "t")
        #expect(merged.utterances.map(\.speaker) == ["A", "C", "D", "B", "C"])
        #expect(merged.roomVoices == ["C", "D"])
        #expect(merged.hasRoomVoices && merged.isRoomVoice("D") && !merged.isRoomVoice("A"))
    }

    @Test func withoutMeetingAudioTheRoomStartsAtA() {
        let mic = transcript(.mic, split: true, [utt("B", 1, 2, "allo"), utt("A", 3, 4, "salut")])
        let merged = TrackMerger.merge(mic: mic, system: nil, provider: "t")
        #expect(merged.utterances.map(\.speaker) == ["B", "A"])
        #expect(merged.roomVoices == ["A", "B"])
    }

    @Test func roomLettersFollowTheHighestMeetingLetter() {
        let mic = transcript(.mic, split: true, [utt("A", 1, 2, "oui")])
        let sys = transcript(.sys, split: true, [utt("A", 0, 1, "hi"), utt("C", 3, 4, "hey")])
        #expect(TrackMerger.roomLabels(mic: mic, system: sys) == ["A": "D"])
    }

    @Test func anUnsplitMicIsStillMe() {
        for split in [false, nil] as [Bool?] {
            let mic = transcript(.mic, split: split, [utt("ME", 5, 7, "bonjour tout le monde")])
            let merged = TrackMerger.merge(mic: mic, system: nil, provider: "t")
            #expect(merged.utterances.map(\.speaker) == ["ME"])
            #expect(merged.roomVoices == nil && !merged.hasRoomVoices)
        }
    }

    @Test func echoesOfTheMeetingAudioAreStillDropped() {
        let mic = transcript(.mic, split: true, [
            utt("A", 10.2, 14.8, "on livre le projet vendredi"),
            utt("B", 16, 18, "parfait merci"),
        ])
        let sys = transcript(.sys, split: true, [utt("A", 10, 15, "On livre le projet vendredi, normalement.")])
        let merged = TrackMerger.merge(mic: mic, system: sys, provider: "t")
        #expect(merged.droppedEchoes.map(\.text) == ["on livre le projet vendredi"])
        #expect(merged.utterances.map(\.speaker) == ["A", "C"])
        #expect(merged.roomVoices == ["C"])  // B (now C) still speaks; the echo's voice (now B) is gone
    }

    @Test func labelsSortInLetterOrder() {
        #expect(SpeakerLabel.index("A") == 0 && SpeakerLabel.index("Z") == 25 && SpeakerLabel.index("S26") == 26)
        #expect(SpeakerLabel.index("ME") == nil && SpeakerLabel.index("S3") == nil)
        #expect(SpeakerLabel.sorted(["S27", "C", "ME", "A", "S26"]) == ["A", "C", "S26", "S27", "ME"])
    }
}

@Suite struct InPersonChoiceTests {
    @Test func splitsTheMicWhenTheMeetingAudioIsSilent() {
        #expect(meta(sysPeak: 0).splitsMic)
        #expect(!meta(sysPeak: 0.4).splitsMic)
    }

    @Test func theUsersChoiceWins() {
        #expect(!meta(sysPeak: 0, inPerson: false).splitsMic)
        #expect(meta(sysPeak: 0.4, inPerson: true).splitsMic)
    }

    @Test func neverAutomaticForAnImport() {
        #expect(!meta(sysPeak: 0, importedFrom: "anarlog:1").splitsMic)
    }

    @Test func aMicTranscriptMadeTheOtherWayIsStale() throws {
        let folder = try makeFolder()
        #expect(!folder.micTranscriptIsStale(provider: "t", splitsMic: true))  // none yet
        try JSONFiles.write(transcript(.mic, split: nil, [utt("ME", 1, 2, "salut")]),
                            to: folder.transcript(provider: "t", track: .mic))
        #expect(folder.micTranscriptIsStale(provider: "t", splitsMic: true))
        #expect(!folder.micTranscriptIsStale(provider: "t", splitsMic: false))
        try JSONFiles.write(transcript(.mic, split: true, [utt("A", 1, 2, "salut")]),
                            to: folder.transcript(provider: "t", track: .mic))
        #expect(!folder.micTranscriptIsStale(provider: "t", splitsMic: true))
        #expect(Transcript.isSplitByVoice(at: folder.transcript(provider: "t", track: .sys)) == nil)
    }

    @Test func theMeetingContentSaysWhenTheMicIsStale() throws {
        let folder = try makeFolder()
        try JSONFiles.write(meta(sysPeak: 0), to: folder.meta)
        try JSONFiles.write(transcript(.mic, split: false, [utt("ME", 1, 2, "salut")]),
                            to: folder.transcript(provider: Pipeline.defaultProvider, track: .mic))
        var content = try MeetingContent.load(folder, settings: AppSettings())
        #expect(content.micSplitByVoice == false && content.micSplitIsStale)
        content.meta.inPerson = false
        #expect(!content.micSplitIsStale)
    }
}

@Suite struct RoomLoudnessTests {
    /// A mic track with a loud voice (peak 0.5) from 1 to 3 s and a quiet one (0.05) from 4 to 6 s.
    func writeMic(to url: URL) throws {
        let rate = 16_000.0
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let count = AVAudioFrameCount(7 * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
        buffer.frameLength = count
        let data = try #require(buffer.floatChannelData?[0])
        for i in 0..<Int(count) {
            let t = Double(i) / rate
            let level = (1..<3).contains(t) ? 0.5 : (4..<6).contains(t) ? 0.05 : 0.001
            data[i] = Float(level * sin(2 * .pi * 220 * t))
        }
        try file.write(from: buffer)
    }

    @Test func measuresEachRoomVoiceOverItsWords() throws {
        let folder = try makeFolder()
        try writeMic(to: folder.caf(.mic))
        let words = { (start: Double, end: Double) in [Word(text: "mot", start: start, end: end)] }
        let merged = MergedTranscript(provider: "t", utterances: [
            Utterance(speaker: "A", start: 0, end: 7, text: "remote"),  // not a room voice
            Utterance(speaker: "B", start: 1, end: 3, text: "mot", words: words(1.2, 2.8)),
            Utterance(speaker: "C", start: 4, end: 6, text: "mot", words: words(4.2, 5.8)),
        ], droppedEchoes: [], roomVoices: ["B", "C"])
        let loudness = try RoomLoudness.measure(folder, merged: merged)
        #expect(Set(loudness.keys) == ["B", "C"])
        #expect(abs((loudness["B"] ?? 0) - -6) < 1)
        #expect(abs((loudness["C"] ?? 0) - -26) < 1)
    }

    @Test func nothingToMeasureWithoutRoomVoices() throws {
        let folder = try makeFolder()
        let merged = MergedTranscript(provider: "t", utterances: [utt("ME", 1, 2, "salut")], droppedEchoes: [])
        #expect(try RoomLoudness.measure(folder, merged: merged).isEmpty)  // doesn't even read the audio
    }
}

@Suite struct InPersonResolverTests {
    let me = Person(name: "Frederic Gagnon", aliases: ["Fred"])
    let participants = ["Julie Fortin", "Richard Saint-Pierre", "Alexandre Ouellet"]

    private func speaker(_ label: String, _ name: String?, _ confidence: String = "high") -> SpeakerResolution.Speaker {
        .init(label: label, name: name, confidence: confidence, evidence: "")
    }

    private var hybrid: MergedTranscript {
        MergedTranscript(provider: "t", utterances: [
            utt("A", 2, 5, "Hi everyone, Alexandre here, can you hear me?"),
            utt("B", 6, 8, "Oui, on t'entend bien."),
            utt("C", 9, 11, "Fred, tu partages ton écran?"),
            utt("B", 12, 13, "Oui, deux secondes."),
        ], droppedEchoes: [], roomVoices: ["B", "C"])
    }

    @Test func keepsTheRecordersNameOnARoomVoiceOnly() {
        let (kept, dropped) = SpeakerResolver.filterGuesses(["A": "Fred", "B": "Fred", "C": "Julie"], me: me,
                                                            room: ["B", "C"])
        #expect(kept == ["B": "Fred", "C": "Julie"])
        #expect(dropped.keys.sorted() == ["A"])
    }

    @Test func validationGivesTheRecorderOneRoomVoice() {
        let resolution = SpeakerResolution(speakers: [
            speaker("A", "Fred"),                       // meeting audio: dropped
            speaker("B", "fred"),                       // room: the recorder, spelled from the settings
            speaker("C", "Frederic Gagnon", "low"),     // same name, not merged: B wins
            speaker("D", "Julie Fortin"),
        ], merges: [])
        let (names, warnings) = SpeakerResolver.validate(resolution, labels: ["A", "B", "C", "D"], me: me,
                                                         participants: participants, room: ["B", "C", "D"])
        #expect(names == ["B": "Frederic Gagnon", "D": "Julie Fortin", "ME": "Frederic Gagnon"])
        #expect(warnings.count == 2)
    }

    @Test func theRecorderMaySpanTwoMergedRoomVoices() {
        let resolution = SpeakerResolution(speakers: [speaker("A", "Frederic Gagnon"), speaker("B", "Fred", "medium")],
                                           merges: [.init(labels: ["A", "B"], reason: "split voice")])
        let (names, warnings) = SpeakerResolver.validate(resolution, labels: ["A", "B"], me: me,
                                                         participants: participants, room: ["A", "B"])
        #expect(names["A"] == "Frederic Gagnon" && names["B"] == "Frederic Gagnon")
        #expect(warnings.isEmpty)
    }

    @Test func choosingYourOwnVoiceTakesYourNameOffTheOthers() {
        var names = ["B": "Frederic Gagnon", "C": "Julie Fortin"]
        var warnings: [String] = []
        SpeakerResolver.applyConfirmed(["C": "Frederic Gagnon"], labels: ["A", "B", "C"], to: &names, warnings: &warnings)
        #expect(names == ["C": "Frederic Gagnon"])
        #expect(warnings.count == 2)
    }

    @Test func theInPersonPromptListsTheRoomAndItsLoudness() {
        let input = SpeakerResolver.Input(merged: hybrid, me: me, participants: participants,
                                          roomLoudness: ["B": -14.2, "C": -27.6])
        let prompt = SpeakerResolver.prompt(input, guesses: [:])
        #expect(prompt.contains("Recorder (one of the room voices): Frederic Gagnon (also called Fred)"))
        #expect(prompt.contains("Room voices (the recorder's microphone): B, C"))
        #expect(prompt.contains("Meeting audio voices (remote participants): A"))
        #expect(prompt.contains("B: 2 lines, 7 words, first at 00:06, last at 00:13 (room, -14 dBFS)"))
        #expect(prompt.contains("C: 1 lines, 5 words, first at 00:09, last at 00:11 (room, -28 dBFS)"))
        #expect(prompt.contains("A: 1 lines, 8 words, first at 00:02, last at 00:05 (meeting audio)"))
        #expect(prompt.contains("[00:09] C: Fred, tu partages ton écran?"))
        #expect(!prompt.contains("\"Me\""))
        #expect(SpeakerResolver.systemPrompt(for: hybrid) == SpeakerResolver.inPersonSystemPrompt)
    }

    @Test func anOrdinaryMeetingKeepsTheSamePrompt() {
        let merged = MergedTranscript(provider: "t", utterances: [utt("A", 2, 5, "Salut Fred"), utt("ME", 6, 7, "Salut")],
                                      droppedEchoes: [])
        let prompt = SpeakerResolver.prompt(SpeakerResolver.Input(merged: merged, me: me), guesses: [:])
        #expect(prompt.contains("Recorder (every \"Me\" line): Frederic Gagnon (also called Fred)"))
        #expect(prompt.contains("  A: 1 lines, 2 words, first at 00:02, last at 00:05\n"))
        #expect(!prompt.contains("Room voices") && !prompt.contains("dBFS") && !prompt.contains("meeting audio)"))
        #expect(SpeakerResolver.systemPrompt(for: merged) == SpeakerResolver.systemPrompt)
    }
}

@Suite struct SilentMeetingTrackTests {
    /// Fails the test if anything is sent.
    struct NoUpload: TranscriptionProvider {
        let name = "t"
        func transcribe(audio: URL, track: Track, diarize: Bool, rawOutput: URL?) async throws -> Transcript {
            Issue.record("sent \(track.rawValue)")
            return Transcript(provider: name, track: track.rawValue, languages: [], audioDuration: nil, utterances: [])
        }
    }

    @Test func aSilentMeetingTrackIsNotSent() async throws {
        let folder = try makeFolder()
        try JSONFiles.write(meta(sysPeak: 0), to: folder.meta)
        let transcript = try await TrackTranscription.run(stt: NoUpload(), folder: folder, track: .sys)
        #expect(transcript.utterances.isEmpty && transcript.sentDuration == 0 && transcript.audioDuration == 60)
        #expect(transcript.isSplitByVoice)
    }
}
