import AVFoundation
import Foundation
import Testing
@testable import AudioBotCore

/// Peaks for 20 ms frames: each part is (seconds, loud).
private func peaks(_ parts: [(Double, Bool)]) -> [Float] {
    parts.flatMap { seconds, loud in
        Array(repeating: loud ? Float(0.1) : Float(0.0001), count: Int((seconds / 0.02).rounded()))
    }
}

private func near(_ a: Double, _ b: Double, _ tolerance: Double = 1e-6) -> Bool {
    abs(a - b) <= tolerance
}

private func ranges(_ kept: [Range<Double>]) -> [[Double]] {
    kept.map { [($0.lowerBound * 1000).rounded() / 1000, ($0.upperBound * 1000).rounded() / 1000] }
}

/// A cut at -45 dBFS, for tests that don't depend on the mic's level.
private let testCut = SilenceCut(threshold: SilenceCut.amplitude(decibels: -45))

@Suite struct SilenceCutTests {
    let cut = testCut

    @Test func keepsShortPauses() {
        let kept = cut.keptRanges(peaks: peaks([(2, true), (1, false), (2, true)]), duration: 5)
        #expect(ranges(kept) == [[0, 5]])
    }

    @Test func cutsLongPausesButKeepsTheirEdges() {
        let kept = cut.keptRanges(peaks: peaks([(2, true), (3, false), (2, true)]), duration: 7)
        #expect(ranges(kept) == [[0, 2.4], [4.6, 7]])
    }

    @Test func cutsAllOfTheSilenceAtTheStartAndEnd() {
        let kept = cut.keptRanges(peaks: peaks([(2, false), (1, true), (2, false)]), duration: 5)
        #expect(ranges(kept) == [[1.6, 3.4]])
    }

    @Test func silenceOnlyKeepsNothing() {
        #expect(cut.keptRanges(peaks: peaks([(10, false)]), duration: 10).isEmpty)
    }

    @Test func soundOnlyKeepsEverything() {
        #expect(ranges(cut.keptRanges(peaks: peaks([(10, true)]), duration: 10)) == [[0, 10]])
    }

    @Test func onlyTheMicIsCut() throws {
        // -42 dBFS is room noise on the mic; -38 dBFS is sound.
        let mic = try #require(SilenceCut.forTrack(.mic))
        #expect(mic.keptRanges(peaks: Array(repeating: SilenceCut.amplitude(decibels: -42), count: 250), duration: 5).isEmpty)
        #expect(ranges(mic.keptRanges(peaks: Array(repeating: SilenceCut.amplitude(decibels: -38), count: 250), duration: 5)) == [[0, 5]])
        #expect(SilenceCut.forTrack(.sys) == nil)
    }
}

@Suite struct TimeMapTests {
    // Kept 1.6–3.4 and 5.0–6.0 of a 10 s track, with 0.3 s between them when sent.
    let map = TimeMap(kept: [1.6..<3.4, 5.0..<6.0], gap: 0.3, sampleRate: 16_000, originalDuration: 10)

    @Test func piecesAndDurations() {
        #expect(map.pieces.count == 2)
        #expect(near(map.pieces[1].sent, 2.1))
        #expect(near(map.sentDuration, 3.1))
        #expect(map.originalDuration == 10)
    }

    @Test func mapsTimesInsidePieces() {
        #expect(near(map.original(0), 1.6))
        #expect(near(map.original(0.5), 2.1))
        #expect(near(map.original(2.6), 5.5))
    }

    @Test func snapsTimesInAGap() {
        #expect(near(map.original(1.9, snap: .earlier), 3.4))
        #expect(near(map.original(1.9, snap: .later), 5.0))
        #expect(near(map.original(99), 6.0))
    }

    @Test func noCutIsTheSameClock() {
        let identity = TimeMap(kept: [0..<10], gap: 0.3, sampleRate: 16_000, originalDuration: 10)
        #expect(near(identity.original(4.321), 4.321))
        #expect(identity.sentDuration == 10)
    }

    @Test func knowsWhichStretchesWereKept() {
        #expect(map.keepsAny(of: 3.0..<3.2))
        #expect(!map.keepsAny(of: 4.0..<4.5))
    }

    @Test func transcriptTimesGoBackToTheRecording() {
        // One block in the sent file, with a word on each side of the cut.
        let words = [Word(text: "bonjour", start: 1.0, end: 1.5, language: "fr"),
                     Word(text: "Julie.", start: 2.2, end: 2.6, language: "fr")]
        let sent = Transcript(provider: "t", track: "sys", languages: ["fr"], audioDuration: 3.1, utterances: [
            Utterance(speaker: "A", start: 1.0, end: 2.6, text: "bonjour Julie.", language: "fr", words: words),
        ])
        let back = sent.remapped(map)
        #expect(back.audioDuration == 10)
        #expect(back.sentDuration.map { near($0, 3.1) } == true)
        #expect(back.utterances.map(\.text) == ["bonjour", "Julie."])
        #expect(near(back.utterances[0].start, 2.6) && near(back.utterances[0].end, 3.1))
        #expect(near(back.utterances[1].start, 5.1) && near(back.utterances[1].end, 5.5))
        #expect(back.utterances.allSatisfy { $0.speaker == "A" && $0.language == "fr" })
    }
}

@Suite struct CondenseTests {
    /// 1 s tones at -20 dBFS at 0, 4 and 8 s of a 9 s track, silence between them.
    func writeTrack(to url: URL) throws {
        let rate = 16_000.0
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let count = AVAudioFrameCount(9 * rate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: count))
        buffer.frameLength = count
        let data = try #require(buffer.floatChannelData?[0])
        for i in 0..<Int(count) {
            let t = Double(i) / rate
            let loud = t < 1 || (t >= 4 && t < 5) || t >= 8
            data[i] = loud ? Float(0.1 * sin(2 * .pi * 440 * t)) : 0
        }
        try file.write(from: buffer)
    }

    /// The first time after `from` where the decoded file gets loud.
    func onset(in url: URL, after from: Double) throws -> Double {
        let file = try AVAudioFile(forReading: url)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let data = try #require(buffer.floatChannelData?[0])
        let rate = file.processingFormat.sampleRate
        for i in Int(from * rate)..<Int(buffer.frameLength) where abs(data[i]) > 0.05 {
            return Double(i) / rate
        }
        return -1
    }

    @Test func condensesAndMapsBack() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("silencecut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("track.caf")
        let output = folder.appendingPathComponent("sent.m4a")
        try writeTrack(to: input)

        let map = try testCut.condense(input: input, output: output)
        // Kept 0–1.4, 3.6–5.4 and 7.6–9, with two 0.3 s gaps.
        #expect(map.pieces.count == 3)
        #expect(near(map.sentDuration, 5.2, 0.001))
        let sent = try AVAudioFile(forReading: output)
        #expect(near(Double(sent.length) / sent.processingFormat.sampleRate, 5.2, 0.05))

        // Each later tone, found in the sent file, maps back to where it was recorded.
        let second = try onset(in: output, after: 1.2)
        let third = try onset(in: output, after: second + 1.2)
        #expect(near(map.original(second, snap: .later), 4.0, 0.03))
        #expect(near(map.original(third, snap: .later), 8.0, 0.03))
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("sent.cut.caf").path))
    }

    @Test func writesNothingWhenNoSoundIsLeft() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("silencecut-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let input = folder.appendingPathComponent("mic.caf")
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000.0,
                                       AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false]
        let file = try AVAudioFile(forWriting: input, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 48_000))
        buffer.frameLength = 48_000
        vDSPClear(buffer)
        try file.write(from: buffer)

        let output = folder.appendingPathComponent("sent.m4a")
        let map = try #require(SilenceCut.forTrack(.mic)).condense(input: input, output: output)
        #expect(map.sentDuration == 0)
        #expect(!FileManager.default.fileExists(atPath: output.path))
    }

    private func vDSPClear(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0] else { return }
        for i in 0..<Int(buffer.frameLength) { data[i] = 0 }
    }
}
