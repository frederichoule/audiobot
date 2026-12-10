import AVFoundation
import Foundation
import Testing
@testable import AudioBotCore

private func tempDir() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

/// A stereo, interleaved float buffer at 48 kHz holding a constant value.
private func stereoBuffer(seconds: Double, value: Float) -> AVAudioPCMBuffer {
    let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: true)!
    let frames = AVAudioFrameCount(seconds * 48_000)
    let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
    buffer.frameLength = frames
    let p = buffer.floatChannelData![0]
    for i in 0..<Int(frames) * 2 { p[i] = value }
    return buffer
}

private func hostTime(atSeconds s: Double) -> UInt64 {
    AVAudioTime.hostTime(forSeconds: s)
}

@Suite struct AlignedAudioWriterTests {
    @Test func padsGapsSoTheFileFollowsTheClock() throws {
        let dir = try tempDir()
        let url = dir.appendingPathComponent("t.caf")
        let start = 1000.0
        let writer = try AlignedAudioWriter(url: url, sampleRate: 16_000, sessionStartSeconds: start)
        // First buffer arrives 1 s late, then a 2 s hole.
        writer.write(stereoBuffer(seconds: 1, value: 0.5), hostTime: hostTime(atSeconds: start + 1), channelMode: .average)
        writer.write(stereoBuffer(seconds: 1, value: 0.5), hostTime: hostTime(atSeconds: start + 4), channelMode: .average)
        writer.finish(totalDuration: 6)

        let file = try AVAudioFile(forReading: url)
        #expect(file.fileFormat.sampleRate == 16_000)
        #expect(file.fileFormat.channelCount == 1)
        #expect(abs(Double(file.length) - 6 * 16_000) < 400)
        #expect(abs(Double(writer.paddedFrames) / 16_000 - 4) < 0.05)
        #expect(abs((writer.firstBufferOffset ?? 0) - 1) < 0.001)
        #expect(abs(writer.peak - 0.5) < 0.01)

        // Audio sits at 1-2 s and 4-5 s; silence elsewhere.
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        let p = buffer.floatChannelData![0]
        #expect(abs(p[Int(0.5 * 16_000)]) < 0.001)
        #expect(abs(p[Int(1.5 * 16_000)] - 0.5) < 0.02)
        #expect(abs(p[Int(3.0 * 16_000)]) < 0.001)
        #expect(abs(p[Int(4.5 * 16_000)] - 0.5) < 0.02)
    }

    @Test func downmixesFirstChannelOnly() throws {
        // More than two channels needs an explicit layout (voice-processed mic input can have several).
        let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | 3)!
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, interleaved: false, channelLayout: layout)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 10)!
        buffer.frameLength = 10
        for c in 0..<3 { for i in 0..<10 { buffer.floatChannelData![c][i] = Float(c + 1) } }
        let first = AlignedAudioWriter.downmix(buffer, mode: .first)!
        let average = AlignedAudioWriter.downmix(buffer, mode: .average)!
        #expect(first.floatChannelData![0][5] == 1)
        #expect(average.floatChannelData![0][5] == 2)
    }

    @Test func encodesToAAC() throws {
        let dir = try tempDir()
        let caf = dir.appendingPathComponent("t.caf")
        let writer = try AlignedAudioWriter(url: caf, sampleRate: 16_000, sessionStartSeconds: 0)
        writer.write(stereoBuffer(seconds: 2, value: 0.2), hostTime: hostTime(atSeconds: 0), channelMode: .average)
        writer.finish(totalDuration: nil)
        let m4a = dir.appendingPathComponent("t.m4a")
        try AudioEncoder.encodeAAC(input: caf, output: m4a)
        let file = try AVAudioFile(forReading: m4a)
        #expect(abs(Double(file.length) / file.fileFormat.sampleRate - 2) < 0.1)
    }
}

@Suite struct MeetingFolderTests {
    @Test func createsUniqueFoldersAndIndexesFrames() throws {
        let root = try tempDir()
        let date = Date(timeIntervalSince1970: 1_800_000_000)
        let a = try MeetingFolder.create(root: root, startedAt: date, title: "Réunion d'équipe")
        let b = try MeetingFolder.create(root: root, startedAt: date, title: "Réunion d'équipe")
        #expect(a.id.hasSuffix("-reunion-d-equipe"))
        #expect(b.id == a.id + "-2")

        for offset in [12.5, 1.25, 300.0] {
            try Data().write(to: a.frames.appendingPathComponent(FrameRef.fileName(offset: offset)))
        }
        #expect(try a.frameIndex().map(\.offset) == [1.25, 12.5, 300])
    }

    @Test func indexesFramesOfEveryScreen() throws {
        let folder = try MeetingFolder.create(root: try tempDir(), startedAt: Date(timeIntervalSince1970: 1_800_000_000),
                                              title: nil)
        #expect(FrameRef.fileName(offset: 1.25) == "000001250.jpg")
        #expect(FrameRef.fileName(offset: 1.25, screen: 2) == "000001250-2.jpg")
        for name in ["000001250.jpg", "000001250-2.jpg", "000000500-3.jpg", "cover.jpg", "000001250-x.jpg", "000001250-0.jpg"] {
            try Data().write(to: folder.frames.appendingPathComponent(name))
        }
        let frames = try folder.frameIndex()
        #expect(frames.map(\.url.lastPathComponent) == ["000000500-3.jpg", "000001250.jpg", "000001250-2.jpg"])
        #expect(frames.map(\.screen) == [3, 1, 2])
        #expect(frames.map(\.offset) == [0.5, 1.25, 1.25])
    }
}

@Suite struct ProviderParsingTests {
    @Test func parsesAssemblyAIDiarizedTranscript() throws {
        let json = """
        {"id":"x","status":"completed","language_code":"fr","audio_duration":12,
         "utterances":[
           {"speaker":"A","text":"Bonjour à tous","start":1000,"end":2500,"confidence":0.9,
            "words":[{"text":"Bonjour","start":1000,"end":1500,"confidence":0.9,"speaker":"A"},
                     {"text":"à","start":1500,"end":1700,"confidence":0.9,"speaker":"A"},
                     {"text":"tous","start":1700,"end":2500,"confidence":0.9,"speaker":"A"}]},
           {"speaker":"B","text":"Hi everyone","start":3000,"end":4000,"confidence":0.8,"words":[]}
         ]}
        """
        let t = try AssemblyAIProvider.parse(Data(json.utf8), track: .sys, diarize: true)
        #expect(t.utterances.count == 2)
        #expect(t.utterances[0].speaker == "A")
        #expect(t.utterances[0].start == 1.0)
        #expect(t.utterances[0].words.count == 3)
        #expect(t.utterances[1].speaker == "B")
        #expect(t.languages == ["fr"])
    }

    @Test func buildsMicUtterancesFromAssemblyAIWords() throws {
        let json = """
        {"id":"x","status":"completed","words":[
          {"text":"Yes","start":0,"end":400},{"text":"exactly","start":450,"end":900},
          {"text":"Donc","start":3000,"end":3300},{"text":"voilà","start":3350,"end":3800}]}
        """
        let t = try AssemblyAIProvider.parse(Data(json.utf8), track: .mic, diarize: false)
        #expect(t.utterances.map(\.text) == ["Yes exactly", "Donc voilà"])
        #expect(t.utterances.allSatisfy { $0.speaker == SpeakerLabel.me })
    }

    @Test func parsesGladiaUtterances() throws {
        let json = """
        {"id":"x","status":"done","file":{"audio_duration":30},
         "result":{"transcription":{"languages":["fr","en"],"full_transcript":"",
           "utterances":[
             {"start":0.5,"end":2.0,"text":" Salut ","language":"fr","speaker":0,"channel":0,"confidence":0.9,
              "words":[{"word":" Salut","start":0.5,"end":2.0,"confidence":0.9}]},
             {"start":3.0,"end":5.0,"text":"Let's go","language":"en","speaker":1,"channel":0,"confidence":0.8,"words":[]}
           ]}}}
        """
        let t = try GladiaProvider.parse(Data(json.utf8), track: .sys, diarize: true)
        #expect(t.utterances.map(\.speaker) == ["A", "B"])
        #expect(t.utterances[0].text == "Salut")
        #expect(t.utterances[0].words.first?.text == "Salut")
        #expect(t.utterances.map(\.language) == ["fr", "en"])
        #expect(t.audioDuration == 30)
    }
}

@Suite struct ElevenLabsParsingTests {
    @Test func groupsWordsBySpeakerAndPause() throws {
        let json = """
        {"language_code":"fra","language_probability":0.97,"text":"...","audio_duration_secs":20,
         "speaker_names":{"speaker_0":"Marc","speaker_1":""},
         "words":[
           {"text":"Bonjour","type":"word","start":0.1,"end":0.5,"speaker_id":"speaker_0","logprob":-0.1},
           {"text":" ","type":"spacing","start":0.5,"end":0.55,"speaker_id":"speaker_0","logprob":0},
           {"text":"everyone.","type":"word","start":0.55,"end":1.0,"speaker_id":"speaker_0","logprob":-0.2},
           {"text":"(laughter)","type":"audio_event","start":1.0,"end":1.5,"speaker_id":"speaker_0","logprob":0},
           {"text":"Merci","type":"word","start":1.6,"end":2.0,"speaker_id":"speaker_1","logprob":-0.05},
           {"text":"Marc.","type":"word","start":2.05,"end":2.4,"speaker_id":"speaker_1","logprob":-0.05},
           {"text":"So","type":"word","start":5.0,"end":5.2,"speaker_id":"speaker_1","logprob":-0.3}
         ]}
        """
        let t = try ElevenLabsProvider.parse(Data(json.utf8), track: .sys, diarize: true)
        #expect(t.utterances.map(\.speaker) == ["A", "B", "B"])
        #expect(t.utterances.map(\.text) == ["Bonjour everyone.", "Merci Marc.", "So"])
        #expect(t.utterances[0].start == 0.1 && t.utterances[0].end == 1.0)
        #expect(t.languages == ["fr"])
        #expect(t.inferredNames == ["A": "Marc"])
        #expect(t.audioDuration == 20)
    }

    @Test func micTrackIsAllMe() throws {
        let json = """
        {"language_code":"eng","language_probability":0.9,"text":"ok","words":[
          {"text":"Okay","type":"word","start":0.0,"end":0.3,"logprob":-0.1},
          {"text":"great","type":"word","start":0.35,"end":0.7,"logprob":-0.1}]}
        """
        let t = try ElevenLabsProvider.parse(Data(json.utf8), track: .mic, diarize: false)
        #expect(t.utterances.map(\.speaker) == [SpeakerLabel.me])
        #expect(t.utterances.first?.text == "Okay great")
    }
}

@Suite struct ElevenLabsRequestTests {
    private func values(_ fields: [(String, String)], _ name: String) -> [String] {
        fields.filter { $0.0 == name }.map(\.1)
    }

    @Test func autoDetectSendsNoLanguageFields() {
        let f = ElevenLabsProvider.formFields(model: "scribe_v3", languages: [], diarize: true, inferSpeakerNames: true)
        #expect(values(f, "language_code").isEmpty)
        #expect(values(f, "secondary_language_codes").isEmpty)
        #expect(values(f, "infer_speaker_names") == ["true"])
    }

    @Test func mainLanguagePlusRepeatedSecondaryCodes() {
        let f = ElevenLabsProvider.formFields(model: "scribe_v3", languages: ["fr", "en", "es"], diarize: false, inferSpeakerNames: true)
        #expect(values(f, "language_code") == ["fr"])
        #expect(values(f, "secondary_language_codes") == ["en", "es"])
        #expect(values(f, "infer_speaker_names").isEmpty)  // only with diarization
    }

    @Test func neverSendsSecondaryCodesWithoutAMainLanguageOrOnOlderModels() {
        let v2 = ElevenLabsProvider.formFields(model: "scribe_v2", languages: ["fr", "en"], diarize: true, inferSpeakerNames: false)
        #expect(values(v2, "language_code") == ["fr"])
        #expect(values(v2, "secondary_language_codes").isEmpty)
        for languages in [[], ["fr"]] {
            let f = ElevenLabsProvider.formFields(model: "scribe_v3", languages: languages, diarize: true, inferSpeakerNames: false)
            #expect(values(f, "secondary_language_codes").isEmpty)
        }
    }
}
