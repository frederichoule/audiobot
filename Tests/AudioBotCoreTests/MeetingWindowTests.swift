import AVFoundation
import Foundation
import Testing
@testable import AudioBotCore

/// What the meeting window relies on: the title renames the folder, notes are saved, and the live
/// audio level.
@Suite struct MeetingFolderTitleTests {
    private let startedAt = Date(timeIntervalSince1970: 1_796_000_000)

    private func makeRoot() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func meta(for folder: MeetingFolder, title: String? = nil) -> MeetingMeta {
        MeetingMeta(id: folder.id, title: title, startedAt: startedAt, endedAt: startedAt.addingTimeInterval(60),
                    audioSource: "global", tappedProcesses: [], voiceProcessing: false, tracks: [],
                    display: nil, frameCount: 0)
    }

    @Test func renamesTheFolderAfterTheTitle() throws {
        let root = try makeRoot()
        let folder = try MeetingFolder.create(root: root, startedAt: startedAt, title: nil)
        let date = folder.id
        try JSONFiles.write(meta(for: folder), to: folder.meta)
        try folder.writeNotes("Ship on Friday")

        let renamed = try folder.retitled("  Weekly Sync ", startedAt: startedAt)
        #expect(renamed.id == "\(date)-weekly-sync")
        #expect(!FileManager.default.fileExists(atPath: folder.url.path))
        let saved = try JSONFiles.read(MeetingMeta.self, from: renamed.meta)
        #expect(saved.id == renamed.id)
        #expect(saved.title == "Weekly Sync")
        #expect(try String(contentsOf: renamed.notes, encoding: .utf8) == "Ship on Friday")

        // Same title: nothing moves. No title: back to the date alone.
        #expect(try renamed.retitled("Weekly Sync", startedAt: startedAt).url == renamed.url)
        let untitled = try renamed.retitled("", startedAt: startedAt)
        #expect(untitled.id == date)
        #expect(try JSONFiles.read(MeetingMeta.self, from: untitled.meta).title == nil)
    }

    @Test func addsANumberWhenTheNameIsTaken() throws {
        let root = try makeRoot()
        let first = try MeetingFolder.create(root: root, startedAt: startedAt, title: "Standup")
        let second = try MeetingFolder.create(root: root, startedAt: startedAt, title: nil)
        #expect(second.id == MeetingFolder.baseName(startedAt: startedAt, title: nil))

        let renamed = try second.retitled("Standup", startedAt: startedAt)
        #expect(renamed.id == "\(first.id)-2")
        // A folder that already carries the number keeps it.
        #expect(try renamed.retitled("Standup", startedAt: startedAt).url == renamed.url)
    }

    @Test func pruneKeepsOnlyTheUsedScreenshots() throws {
        let root = try makeRoot()
        let folder = try MeetingFolder.create(root: root, startedAt: startedAt, title: nil)
        for offset in [1.0, 3.0, 5.0] {
            let name = FrameRef.fileName(offset: offset)
            try Data(repeating: 1, count: 100).write(to: folder.frames.appendingPathComponent(name))
            let frame = FrameRef(offset: offset, url: folder.frames.appendingPathComponent(name))
            try Data("{}".utf8).write(to: folder.frameAnalysis(for: frame))
        }
        let kept = FrameRef.fileName(offset: 3)
        let removed = try folder.pruneFrames(keeping: [kept])
        #expect(removed.count == 2)
        #expect(removed.bytes == 200)
        #expect(try folder.frameIndex().map(\.url.lastPathComponent) == [kept])
        let analyses = try FileManager.default.contentsOfDirectory(atPath: folder.analysis.path)
        #expect(analyses == [kept.replacingOccurrences(of: ".jpg", with: ".json")])
    }

    @Test func blankNotesRemoveTheFile() throws {
        let root = try makeRoot()
        let folder = try MeetingFolder.create(root: root, startedAt: startedAt, title: nil)
        try folder.writeNotes("  \n")
        #expect(!FileManager.default.fileExists(atPath: folder.notes.path))
        try folder.writeNotes("Call Jo back")
        #expect(FileManager.default.fileExists(atPath: folder.notes.path))
        try folder.writeNotes("")
        #expect(!FileManager.default.fileExists(atPath: folder.notes.path))
    }
}

@Suite struct LiveLevelTests {
    @Test func takeLevelReportsTheLoudestBufferOnce() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let writer = try AlignedAudioWriter(url: dir.appendingPathComponent("t.caf"), sampleRate: 16_000,
                                            sessionStartSeconds: HostClock.nowSeconds())
        #expect(writer.takeLevel() == nil)

        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        func buffer(_ value: Float) -> AVAudioPCMBuffer {
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            b.frameLength = 1600
            b.floatChannelData![0].update(repeating: value, count: 1600)
            return b
        }
        writer.write(buffer(0.1), hostTime: nil, channelMode: .first)
        writer.write(buffer(0.4), hostTime: nil, channelMode: .first)
        writer.write(buffer(0.2), hostTime: nil, channelMode: .first)
        let level = try #require(writer.takeLevel())
        #expect(abs(level - 0.4) < 0.001)
        #expect(writer.takeLevel() == nil)
        writer.finish(totalDuration: nil)
    }

    @Test func remembersWhenTheTrackLastHadSound() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("audiobot-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let start = 1000.0
        let writer = try AlignedAudioWriter(url: dir.appendingPathComponent("t.caf"), sampleRate: 16_000,
                                            sessionStartSeconds: start)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        func buffer(_ value: Float) -> AVAudioPCMBuffer {  // 0.1 s
            let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1600)!
            b.frameLength = 1600
            b.floatChannelData![0].update(repeating: value, count: 1600)
            return b
        }
        #expect(!writer.hadSound(since: start - 10))
        // Near silence (-66 dB) doesn't count.
        writer.write(buffer(0.0005), hostTime: AVAudioTime.hostTime(forSeconds: start + 1), channelMode: .first)
        #expect(!writer.hadSound(since: start))
        // Speech from 2.0 s to 2.1 s.
        writer.write(buffer(0.1), hostTime: AVAudioTime.hostTime(forSeconds: start + 2), channelMode: .first)
        #expect(writer.hadSound(since: start + 2.05))
        #expect(!writer.hadSound(since: start + 2.2))
        writer.finish(totalDuration: nil)
    }

    @Test func meterUsesADecibelScale() {
        #expect(AudioLevel.meter(0) == 0)
        #expect(AudioLevel.meter(0.0001) == 0)  // -80 dB
        #expect(AudioLevel.meter(1) == 1)
        #expect(abs(AudioLevel.meter(0.01) - 20.0 / 54) < 0.001)  // -40 dB
        #expect(abs(AudioLevel.meter(0.1) - 40.0 / 54) < 0.001)  // -20 dB
        #expect(AudioLevel.meter(0.6) == 1)  // -4.4 dB, above the top
    }
}
