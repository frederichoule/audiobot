import AVFoundation
import Foundation

/// Imports recordings made by Anarlog (formerly Hyprnote), to run them through the pipeline.
///
/// Anarlog keeps each session's audio in ~/Library/Application Support/hyprnote/sessions/<id>/audio.mp3:
/// stereo, the mic on the left channel and the meeting audio on the right (checked on a real meeting,
/// 2026-12-03). Meeting details come from Anarlog's own read-only CLI, as its AGENTS.md asks,
/// not from its database.
public enum AnarlogImport {
    public static var sessionsRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/hyprnote/sessions", isDirectory: true)
    }

    public static let cli = URL(fileURLWithPath: "/Applications/Anarlog.app/Contents/MacOS/anarlog-cli")

    public struct MeetingSummary: Decodable, Sendable {
        public let id: String
        public let title: String?
        public let createdAt: String
    }

    public struct Meeting: Decodable, Sendable {
        public let id: String
        public let title: String?
        public let createdAt: String
        public let participants: [Participant]

        public struct Participant: Decodable, Sendable {
            public let displayName: String
        }
    }

    /// Meetings created at or after `since`, oldest first.
    public static func meetings(since: Date) throws -> [MeetingSummary] {
        return try run([MeetingSummary].self, ["meetings", "list", "--limit", "200"])
            .filter { (parseDate($0.createdAt) ?? .distantPast) >= since }
            .sorted { $0.createdAt < $1.createdAt }
    }

    public static func meeting(id: String) throws -> Meeting {
        try run(Meeting.self, ["meetings", "get", id])
    }

    public static func audioURL(id: String) -> URL {
        sessionsRoot.appendingPathComponent(id).appendingPathComponent("audio.mp3")
    }

    /// Creates a meeting folder for an Anarlog session, or returns the one made by an earlier import.
    public static func importSession(id: String, root: URL = MeetingFolder.defaultRoot) throws -> (folder: MeetingFolder, isNew: Bool) {
        let source = "anarlog:\(id)"
        if let existing = try existingImport(source: source, root: root) { return (existing, false) }

        let audio = audioURL(id: id)
        guard FileManager.default.fileExists(atPath: audio.path) else {
            throw AudioBotError("Anarlog session \(id) has no audio.mp3")
        }
        let info = try meeting(id: id)
        let started = parseDate(info.createdAt) ?? Date()
        let title = info.title.flatMap { $0 == "Untitled note" || $0.isEmpty ? nil : $0 }
        let folder = try MeetingFolder.create(root: root, startedAt: started, title: title)
        do {
            let duration = try splitStereo(input: audio, left: folder.m4a(.mic), right: folder.m4a(.sys))
            let tracks = Track.allCases.map { track in
                TrackInfo(name: track.rawValue, file: folder.m4a(track).lastPathComponent, sampleRate: 16_000,
                          firstBufferOffset: 0, paddedSeconds: 0, durationSeconds: duration, peak: 0)
            }
            let meta = MeetingMeta(id: folder.id, title: title ?? info.title, startedAt: started,
                                   endedAt: started.addingTimeInterval(duration), audioSource: "Anarlog recording",
                                   tappedProcesses: [], voiceProcessing: false, tracks: tracks, display: nil,
                                   frameCount: 0, participants: info.participants.map(\.displayName),
                                   importedFrom: source, uid: UUID().uuidString)
            try JSONFiles.write(meta, to: folder.meta)
        } catch {
            try? FileManager.default.removeItem(at: folder.url)
            throw error
        }
        return (folder, true)
    }

    /// Writes the left channel to `left` and the right channel to `right`, as mono AAC.
    /// Returns the duration in seconds.
    @discardableResult
    public static func splitStereo(input: URL, left: URL, right: URL) throws -> Double {
        let source = try AVAudioFile(forReading: input)
        let format = source.processingFormat
        guard format.channelCount == 2 else {
            throw AudioBotError("\(input.lastPathComponent) has \(format.channelCount) channel(s); expected 2 (mic left, meeting right)")
        }
        guard let mono = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: format.sampleRate, channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 65_536),
              let out = AVAudioPCMBuffer(pcmFormat: mono, frameCapacity: 65_536) else {
            throw AudioBotError("Could not allocate audio buffers")
        }
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32_000,
        ]
        let files = try [left, right].map { url -> AVAudioFile in
            try? FileManager.default.removeItem(at: url)
            return try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        }
        while source.framePosition < source.length {
            try source.read(into: buffer)
            if buffer.frameLength == 0 { break }
            guard let channels = buffer.floatChannelData, let dst = out.floatChannelData?[0] else { break }
            out.frameLength = buffer.frameLength
            for (channel, file) in files.enumerated() {
                dst.update(from: channels[channel], count: Int(buffer.frameLength))
                try file.write(from: out)
            }
        }
        files.forEach { $0.close() }
        return Double(source.length) / format.sampleRate
    }

    // MARK: - Private

    private static func existingImport(source: String, root: URL) throws -> MeetingFolder? {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return nil }
        for url in entries {
            let folder = MeetingFolder(url: url)
            if let meta = try? JSONFiles.read(MeetingMeta.self, from: folder.meta), meta.importedFrom == source {
                return folder
            }
        }
        return nil
    }

    private static func run<T: Decodable>(_: T.Type, _ arguments: [String]) throws -> T {
        guard FileManager.default.isExecutableFile(atPath: cli.path) else {
            throw AudioBotError("Anarlog's CLI not found at \(cli.path)")
        }
        let process = Process()
        process.executableURL = cli
        process.arguments = ["--json"] + arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let data = stdout.fileHandleForReading.readDataToEndOfFile()
        let errors = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw AudioBotError("anarlog-cli \(arguments.joined(separator: " ")) failed: \(String(decoding: errors, as: UTF8.self).prefix(300))")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Envelope<T>.self, from: data).data
    }

    private struct Envelope<D: Decodable>: Decodable { let data: D }

    static func parseDate(_ string: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: string) ?? ISO8601DateFormatter().date(from: string)
    }
}
