import AVFoundation
import Foundation
import Testing
@testable import AudioBotCore

@Suite struct PersonTests {
    let me = Person(name: "Frédéric Gagnon", aliases: ["Freddy"])

    @Test func matchesFullNameFirstNameShortFormsAndAliases() {
        for name in ["Frederic Gagnon", "Frédéric", "fred", "Fred.", "Freddy", "FRÉDÉRIC GAGNON"] {
            #expect(me.matches(name), "\(name)")
        }
    }

    @Test func doesNotMatchOtherPeople() {
        for name in ["Joe", "Gagnon", "Fr", "Fredo", "Alexandre", "Marc Gagnon", ""] {
            #expect(!me.matches(name), "\(name)")
        }
    }
}

@Suite struct SpeakerResolverTests {
    let me = Person(name: "Frederic Gagnon", aliases: ["Fred"])
    let participants = ["Frederic Gagnon", "Alexandre Ouellet", "Jonathan Pelletier"]

    private func speaker(_ label: String, _ name: String?, _ confidence: String = "high") -> SpeakerResolution.Speaker {
        .init(label: label, name: name, confidence: confidence, evidence: "")
    }

    @Test func dropsTheRecordersNameFromServiceGuesses() {
        let (kept, dropped) = SpeakerResolver.filterGuesses(["A": "Fred", "B": "Joe"], me: me)
        #expect(kept == ["B": "Joe"])
        #expect(dropped.keys.sorted() == ["A"])
    }

    @Test func validationEnforcesTheRules() {
        let resolution = SpeakerResolution(speakers: [
            speaker("A", "alexandre ouellet"),               // participant spelling restored
            speaker("B", "Fred"),                     // the recorder: dropped
            speaker("C", "Jonathan Pelletier", "medium"),
            speaker("D", "Jonathan Pelletier", "high"), // same name, not merged: D wins (higher confidence)
            speaker("Z", "Someone"),                  // not in the transcript
            speaker("E", nil),
        ], merges: [])
        let (names, warnings) = SpeakerResolver.validate(resolution, labels: ["A", "B", "C", "D", "E", "ME"],
                                                         me: me, participants: participants)
        #expect(names == ["A": "Alexandre Ouellet", "D": "Jonathan Pelletier", "ME": "Frederic Gagnon"])
        #expect(warnings.count == 3)
    }

    @Test func mergedLabelsMayShareAName() {
        let resolution = SpeakerResolution(speakers: [speaker("A", "Alexandre Ouellet"), speaker("C", "Alexandre Ouellet")],
                                           merges: [.init(labels: ["A", "C"], reason: "split voice")])
        let (names, warnings) = SpeakerResolver.validate(resolution, labels: ["A", "C", "ME"], me: me, participants: participants)
        #expect(names["A"] == "Alexandre Ouellet" && names["C"] == "Alexandre Ouellet")
        #expect(warnings.isEmpty)
    }

    @Test func promptGivesEveryHintAndBothTracks() {
        let merged = MergedTranscript(provider: "t", utterances: [
            Utterance(speaker: "A", start: 259, end: 262, text: "quand est-ce qu'on va checker, Fred ?"),
            Utterance(speaker: "ME", start: 264, end: 266, text: "Cette semaine."),
            Utterance(speaker: "B", start: 3700, end: 3702, text: "Bye gang."),
        ], droppedEchoes: [])
        let input = SpeakerResolver.Input(merged: merged, me: me, participants: participants,
                                          serviceGuesses: ["A": "Fred", "B": "Joe"])
        let prompt = SpeakerResolver.prompt(input, guesses: ["B": "Joe"])
        #expect(prompt.contains("Recorder (every \"Me\" line): Frederic Gagnon (also called Fred)"))
        #expect(prompt.contains("Frederic Gagnon; Alexandre Ouellet; Jonathan Pelletier"))
        #expect(prompt.contains("guesses (weak hints, often wrong): B: Joe"))
        #expect(!prompt.contains("A: Fred"))
        #expect(prompt.contains("[04:24] Me: Cette semaine."))
        #expect(prompt.contains("[1:01:40] B: Bye gang."))
        #expect(prompt.contains("B: 1 lines, 2 words, first at 1:01:40"))
    }
}

@Suite struct AnarlogImportTests {
    @Test func splitsLeftAndRightChannels() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("anarlog-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let input = dir.appendingPathComponent("audio.caf")
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 2, interleaved: false)!
        let file = try AVAudioFile(forWriting: input, settings: format.settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000)!
        buffer.frameLength = 32_000
        for i in 0..<32_000 {
            let tone = Float(sin(Double(i) * 2 * .pi * 440 / 16_000))
            buffer.floatChannelData![0][i] = 0.5 * tone     // "mic": loud
            buffer.floatChannelData![1][i] = 0.05 * tone    // "meeting": quiet
        }
        try file.write(from: buffer)
        file.close()

        let left = dir.appendingPathComponent("mic.m4a")
        let right = dir.appendingPathComponent("sys.m4a")
        let duration = try AnarlogImport.splitStereo(input: input, left: left, right: right)
        #expect(abs(duration - 2) < 0.01)

        func peak(_ url: URL) throws -> Float {
            let f = try AVAudioFile(forReading: url)
            let b = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: AVAudioFrameCount(f.length))!
            try f.read(into: b)
            #expect(f.fileFormat.channelCount == 1)
            return AlignedAudioWriter.peakLevel(b)
        }
        #expect(abs(try peak(left) - 0.5) < 0.1)
        #expect(abs(try peak(right) - 0.05) < 0.02)
    }
}

@Suite struct ResolverGapTests {
    @Test func findsMissingVoicesAndMissingEvidence() {
        let answer = SpeakerResolution(speakers: [.init(label: "A", name: "Alexandre Ouellet", confidence: "high", evidence: " ")], merges: [])
        #expect(SpeakerResolver.gaps(in: answer, labels: ["A", "B", "ME"]) == ["no answer for B", "no evidence for A"])
        let complete = SpeakerResolution(speakers: [
            .init(label: "A", name: "Alexandre Ouellet", confidence: "high", evidence: "21:16"),
            .init(label: "B", name: nil, confidence: "low", evidence: ""),
        ], merges: [])
        #expect(SpeakerResolver.gaps(in: complete, labels: ["A", "B", "ME"]).isEmpty)
    }
}
