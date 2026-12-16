import Foundation

public struct TrackInfo: Codable, Sendable {
    public var name: String
    public var file: String
    public var sampleRate: Double
    /// When the first audio buffer arrived, in seconds after the recording started.
    public var firstBufferOffset: Double?
    /// Silence added to keep the track in step with the clock (gaps, late start).
    public var paddedSeconds: Double
    public var durationSeconds: Double
    /// Highest sample level seen (0...1). Zero means the track is silent: check permissions.
    public var peak: Float
}

public struct DisplayInfo: Codable, Sendable {
    public var displayID: UInt32
    public var widthPoints: Int
    public var heightPoints: Int
    public var frameWidth: Int
    public var frameHeight: Int
}

public struct MeetingMeta: Codable, Sendable {
    public var id: String
    public var title: String?
    public var startedAt: Date
    public var endedAt: Date?
    public var audioSource: String
    public var tappedProcesses: [String]
    public var voiceProcessing: Bool
    public var tracks: [TrackInfo]
    /// The one screen captured by recordings made before every screen was.
    public var display: DisplayInfo?
    public var frameCount: Int
    /// People expected in the meeting (calendar invite, or the app it was imported from). May be
    /// incomplete, and may include you.
    public var participants: [String]?
    /// Where the recording came from when it was not recorded by AudioBot, e.g. "anarlog:<id>".
    public var importedFrom: String?
    /// Stays the same when the folder is renamed (`id` is the folder name). Older folders get one
    /// the first time the library reads them.
    public var uid: String?
    /// The screens captured, screen 1 first (see `FrameRef.screen`).
    public var displays: [DisplayInfo]?
    /// The user's answer to "others spoke in the room": true splits the mic track by voice, false
    /// keeps it as the user's alone. Nil: decided by `meetingAudioWasSilent`.
    public var inPerson: Bool?

    /// The meeting track recorded nothing at all: an in-person meeting (or a missing permission).
    /// Never true for an imported recording.
    public var meetingAudioWasSilent: Bool {
        guard importedFrom == nil, let sys = tracks.first(where: { $0.name == Track.sys.rawValue }) else { return false }
        return sys.peak == 0
    }

    /// Whether the mic track is split by voice when transcribed: other people spoke into it.
    public var splitsMic: Bool { inPerson ?? meetingAudioWasSilent }

    /// Length of the recording: the longest track, else start to end.
    public var duration: Double? {
        if let longest = tracks.map(\.durationSeconds).max(), longest > 0 { return longest }
        return endedAt.map { $0.timeIntervalSince(startedAt) }
    }
}

/// A screenshot on disk. `offset` is seconds after the recording started.
public struct FrameRef: Sendable, Equatable {
    public var offset: Double
    public var url: URL
    /// Which screen it shows: 1 is the main screen (and the only one in older recordings).
    public var screen: Int

    public init(offset: Double, url: URL, screen: Int = 1) {
        self.offset = offset
        self.url = url
        self.screen = screen
    }

    /// Frames are named by their offset in milliseconds, plus the screen after a dash for screens
    /// other than the main one: 000123456.jpg = 123.456 s on screen 1, 000123456-2.jpg on screen 2.
    public static func fileName(offset: Double, screen: Int = 1) -> String {
        let ms = String(format: "%09d", Int((max(0, offset) * 1000).rounded()))
        return screen == 1 ? "\(ms).jpg" : "\(ms)-\(screen).jpg"
    }

    /// Reads a name made by `fileName`.
    public static func parse(_ url: URL) -> FrameRef? {
        guard url.pathExtension == "jpg" else { return nil }
        let parts = url.deletingPathExtension().lastPathComponent.split(separator: "-", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), let ms = Int(parts[0]) else { return nil }
        let screen = parts.count == 2 ? Int(parts[1]) : 1
        guard let screen, screen >= 1 else { return nil }
        return FrameRef(offset: Double(ms) / 1000, url: url, screen: screen)
    }
}

/// The folder that holds everything about one meeting.
public struct MeetingFolder: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public static var defaultRoot: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/AudioBot/meetings", isDirectory: true)
    }

    /// Creates `<root>/<yyyy-MM-dd-HHmm>[-slug]`, adding a number if it already exists.
    public static func create(root: URL, startedAt: Date, title: String?) throws -> MeetingFolder {
        let folder = MeetingFolder(url: freeURL(root: root, base: baseName(startedAt: startedAt, title: title)))
        let fm = FileManager.default
        try fm.createDirectory(at: folder.frames, withIntermediateDirectories: true)
        try fm.createDirectory(at: folder.analysis, withIntermediateDirectories: true)
        return folder
    }

    /// Renames the folder after the title: `<yyyy-MM-dd-HHmm>-<slug>`, or the date alone without a
    /// title. Also sets the id and the title in meta.json. Returns the folder at its new place (the
    /// same one when the name already fits). Only for a meeting that is no longer recording.
    public func retitled(_ title: String?, startedAt: Date) throws -> MeetingFolder {
        let clean = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let newTitle = (clean?.isEmpty ?? true) ? nil : clean
        let target = Self.freeURL(root: url.deletingLastPathComponent(),
                                  base: Self.baseName(startedAt: startedAt, title: newTitle), keeping: self)
        var folder = self
        if target.lastPathComponent != id {
            try FileManager.default.moveItem(at: url, to: target)
            folder = MeetingFolder(url: target)
        }
        if var meta = try? JSONFiles.read(MeetingMeta.self, from: folder.meta),
           meta.id != folder.id || meta.title != newTitle {
            meta.id = folder.id
            meta.title = newTitle
            try JSONFiles.write(meta, to: folder.meta)
        }
        return folder
    }

    /// `yyyy-MM-dd-HHmm`, plus `-slug` of the title when there is one.
    static func baseName(startedAt: Date, title: String?) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmm"
        var base = formatter.string(from: startedAt)
        if let title, !TextFold.slug(title).isEmpty {
            base += "-" + TextFold.slug(title)
        }
        return base
    }

    /// The first of `base`, `base-2`, `base-3`… in `root` that doesn't exist yet, or is `keeping`.
    static func freeURL(root: URL, base: String, keeping: MeetingFolder? = nil) -> URL {
        let fm = FileManager.default
        var candidate = root.appendingPathComponent(base, isDirectory: true)
        var n = 2
        while fm.fileExists(atPath: candidate.path), candidate.lastPathComponent != keeping?.id {
            candidate = root.appendingPathComponent("\(base)-\(n)", isDirectory: true)
            n += 1
        }
        return candidate
    }

    public var id: String { url.lastPathComponent }
    public var meta: URL { url.appendingPathComponent("meta.json") }
    /// The summary and what it was made from (`SummaryFile`).
    public var summary: URL { url.appendingPathComponent("summary.json") }
    /// The Markdown file last exported for the meeting (`ExportRecord`).
    public var exportRecord: URL { url.appendingPathComponent("export.json") }
    /// What you typed in the meeting window during the meeting.
    public var notes: URL { url.appendingPathComponent("notes.md") }
    public var frames: URL { url.appendingPathComponent("frames", isDirectory: true) }
    public var analysis: URL { url.appendingPathComponent("analysis", isDirectory: true) }

    public func caf(_ track: Track) -> URL { url.appendingPathComponent("\(track.rawValue).caf") }
    public func m4a(_ track: Track) -> URL { url.appendingPathComponent("\(track.rawValue).m4a") }

    /// Saves the notes. Blank notes remove the file.
    public func writeNotes(_ text: String) throws {
        let fm = FileManager.default
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if fm.fileExists(atPath: notes.path) { try fm.removeItem(at: notes) }
        } else {
            try Data(text.utf8).write(to: notes, options: .atomic)
        }
    }

    /// The compressed file if it exists, else the raw recording.
    public func audioForUpload(_ track: Track) -> URL {
        let compressed = m4a(track)
        return FileManager.default.fileExists(atPath: compressed.path) ? compressed : caf(track)
    }

    /// The audio the silence cut reads: the lossless .caf when there is one, so the shortened file
    /// is compressed only once (re-encoding the .m4a made Scribe drift into English more often).
    public func audioForCut(_ track: Track) -> URL {
        let original = caf(track)
        return FileManager.default.fileExists(atPath: original.path) ? original : m4a(track)
    }

    public func rawSTT(provider: String, track: Track) -> URL {
        url.appendingPathComponent("stt-\(provider)-\(track.rawValue).raw.json")
    }

    /// The silence cut's `TimeMap` for an upload: the raw answer's times are in the file that was
    /// sent, and this maps them back to the recording.
    public func uploadCut(provider: String, track: Track) -> URL {
        url.appendingPathComponent("stt-\(provider)-\(track.rawValue).cut.json")
    }

    public func transcript(provider: String, track: Track) -> URL {
        url.appendingPathComponent("transcript-\(provider)-\(track.rawValue).json")
    }

    public func merged(provider: String) -> URL {
        url.appendingPathComponent("merged-\(provider).json")
    }

    public func speakers(provider: String) -> URL {
        url.appendingPathComponent("speakers-\(provider).json")
    }

    public func resolved(provider: String) -> URL {
        url.appendingPathComponent("resolved-\(provider).json")
    }

    /// The mic transcript was made with the other answer to "others spoke in the room" than
    /// `splitsMic`: it has to be made again. False when there is none yet.
    public func micTranscriptIsStale(provider: String, splitsMic: Bool) -> Bool {
        guard let split = Transcript.isSplitByVoice(at: transcript(provider: provider, track: .mic)) else { return false }
        return split != splitsMic
    }

    /// Speaker names chosen by the user (`SpeakerEdits`). The pipeline never writes this file.
    public func speakerEdits(provider: String) -> URL {
        url.appendingPathComponent("speaker-edits-\(provider).json")
    }

    /// The speech service whose transcript is in the folder (the newest `merged-*.json`), else the
    /// default one.
    public var provider: String {
        let fm = FileManager.default
        let merged = ((try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .filter { $0.lastPathComponent.hasPrefix("merged-") && $0.pathExtension == "json" }
        let newest = merged.max { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da < db
        }
        guard let name = newest?.deletingPathExtension().lastPathComponent else { return Pipeline.defaultProvider }
        return String(name.dropFirst("merged-".count))
    }

    /// Reads meta.json, lets `change` edit it, and saves it. Not for a meeting being recorded: its
    /// `RecordingSession` rewrites meta.json from memory.
    @discardableResult
    public func updateMeta(_ change: (inout MeetingMeta) -> Void) throws -> MeetingMeta {
        var meta = try JSONFiles.read(MeetingMeta.self, from: self.meta)
        change(&meta)
        try JSONFiles.write(meta, to: self.meta)
        return meta
    }

    /// The notes typed during the meeting, or "" when there are none.
    public func readNotes() -> String {
        (try? String(contentsOf: notes, encoding: .utf8)) ?? ""
    }

    public func frameAnalysis(for frame: FrameRef) -> URL {
        analysis.appendingPathComponent(frame.url.deletingPathExtension().lastPathComponent + ".json")
    }

    /// Deletes the screenshots whose file name is not in `keeping`, and their cached analysis.
    /// Returns how many were deleted and their size in bytes.
    @discardableResult
    public func pruneFrames(keeping: Set<String>) throws -> (count: Int, bytes: Int64) {
        let fm = FileManager.default
        var count = 0
        var bytes: Int64 = 0
        for frame in try frameIndex() where !keeping.contains(frame.url.lastPathComponent) {
            bytes += Int64((try? fm.attributesOfItem(atPath: frame.url.path)[.size] as? NSNumber)?.int64Value ?? 0)
            try fm.removeItem(at: frame.url)
            try? fm.removeItem(at: frameAnalysis(for: frame))
            count += 1
        }
        return (count, bytes)
    }

    /// All screenshots of every screen, oldest first.
    public func frameIndex() throws -> [FrameRef] {
        let fm = FileManager.default
        guard fm.fileExists(atPath: frames.path) else { return [] }
        return try fm.contentsOfDirectory(at: frames, includingPropertiesForKeys: nil)
            .compactMap(FrameRef.parse)
            .sorted { ($0.offset, $0.screen) < ($1.offset, $1.screen) }
    }
}
