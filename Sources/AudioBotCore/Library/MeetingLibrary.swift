import Foundation

/// One meeting in the list.
public struct MeetingRow: Sendable, Equatable, Identifiable {
    /// Stable across folder renames.
    public var uid: String
    public var url: URL
    public var title: String?
    public var startedAt: Date
    public var duration: Double?
    public var participants: [String]
    /// False while recording, or when a recording was cut off (the app crashed or was killed).
    public var ended: Bool
    public var importedFrom: String?
    public var transcribed: Bool
    public var named: Bool
    public var summarized: Bool
    /// Exported as a Markdown file at least once (`export.json`). Stays true when the file is moved
    /// or deleted since: another tool may pick it up from the export folder.
    public var exported: Bool
    /// The exported file, while it is still where AudioBot wrote it.
    public var exportFile: URL?

    public var id: String { uid }
    public var folder: MeetingFolder { MeetingFolder(url: url) }

    public init(uid: String, url: URL, title: String?, startedAt: Date, duration: Double?, participants: [String],
                ended: Bool, importedFrom: String?, transcribed: Bool, named: Bool, summarized: Bool,
                exported: Bool = false, exportFile: URL? = nil) {
        self.uid = uid
        self.url = url
        self.title = title
        self.startedAt = startedAt
        self.duration = duration
        self.participants = participants
        self.ended = ended
        self.importedFrom = importedFrom
        self.transcribed = transcribed
        self.named = named
        self.summarized = summarized
        self.exported = exported
        self.exportFile = exportFile
    }
}

/// The meetings on disk. The folders are the source of truth: the list is read from their
/// meta.json files each time, so the command-line tool and the app always agree.
public enum MeetingLibrary {
    /// Every meeting folder in `root`, newest first. A finished meeting without a uid gets one,
    /// saved to its meta.json.
    public static func scan(root: URL = MeetingFolder.defaultRoot) -> [MeetingRow] {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return folders
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .compactMap { row(MeetingFolder(url: $0)) }
            .sorted { $0.startedAt > $1.startedAt }
    }

    public static func row(_ folder: MeetingFolder) -> MeetingRow? {
        guard var meta = try? JSONFiles.read(MeetingMeta.self, from: folder.meta) else { return nil }
        if meta.uid == nil, meta.endedAt != nil {
            // A meeting still being recorded is left alone: its session rewrites meta.json.
            meta.uid = UUID().uuidString
            try? JSONFiles.write(meta, to: folder.meta)
        }
        let fm = FileManager.default
        let provider = folder.provider
        let export = ExportRecord.load(folder)
        return MeetingRow(
            uid: meta.uid ?? folder.id, url: folder.url,
            title: meta.title.flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 },
            startedAt: meta.startedAt, duration: meta.duration, participants: meta.participants ?? [],
            ended: meta.endedAt != nil, importedFrom: meta.importedFrom,
            transcribed: fm.fileExists(atPath: folder.merged(provider: provider).path),
            named: fm.fileExists(atPath: folder.resolved(provider: provider).path),
            summarized: fm.fileExists(atPath: folder.summary.path),
            exported: export != nil, exportFile: export.flatMap { $0.fileExists ? $0.url : nil })
    }

    /// The folder of the meeting with this uid, wherever it is now.
    public static func folder(uid: String, root: URL = MeetingFolder.defaultRoot) -> MeetingFolder? {
        scan(root: root).first { $0.uid == uid }?.folder
    }
}
