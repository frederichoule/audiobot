import Foundation

/// `export.json` in the meeting folder: the Markdown file last exported for the meeting.
public struct ExportRecord: Codable, Sendable, Equatable {
    public var path: String
    /// Hash of the text written. Rendering the meeting again and comparing tells whether the
    /// meeting changed since; hashing the file tells whether someone edited it since.
    public var sha: String
    public var exportedAt: Date

    public init(path: String, sha: String, exportedAt: Date) {
        self.path = path
        self.sha = sha
        self.exportedAt = exportedAt
    }

    public var url: URL { URL(fileURLWithPath: path) }

    /// Whether the exported file is still there.
    public var fileExists: Bool { FileManager.default.fileExists(atPath: path) }

    public static func load(_ folder: MeetingFolder) -> ExportRecord? {
        try? JSONFiles.read(ExportRecord.self, from: folder.exportRecord)
    }
}

/// Whether a meeting is exported, and whether what was exported still matches it. The URL is where
/// the file was written; it may be gone since (another tool may pick it up from the export folder).
public enum ExportState: Sendable, Equatable {
    case notExported
    /// What was exported matches the meeting as it is now.
    case current(URL)
    /// The meeting changed since (title, people, notes, names, summary): export again to update it.
    case changed(URL)
}

/// A meeting as one Markdown file. Always the same shape, whatever is done yet:
///
///     ---
///     title, date, duration_minutes, people, audiobot_id, source, tags
///     ---
///     # <title>
///     ## Summary      (### TL;DR, Key points, Decisions, Action items, Open questions)
///     ## Notes
///     ## Transcript   (**[hh:mm:ss] Name:** text)
///
/// A section with nothing in it yet says so in italics ("_No summary._").
public enum MarkdownExporter {
    /// "2026-12-03 1305 Budget review.md". Characters that can't be in a file name are replaced.
    public static func fileName(title: String?, startedAt: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HHmm"
        var name = formatter.string(from: startedAt)
        let clean = (title ?? "")
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|\n\r\t"))
            .joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        if !clean.isEmpty { name += " " + String(clean.prefix(80)) }
        return name + ".md"
    }

    public static func render(_ content: MeetingContent) -> String {
        let meta = content.meta
        let title = fileTitle(content) ?? "Untitled meeting"
        var people: [String] = []
        if let me = content.me { people.append(me.name) }
        people += content.participants

        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        iso.formatOptions = [.withInternetDateTime]

        var out: [String] = ["---"]
        out.append("title: \(yaml(title))")
        out.append("date: \(iso.string(from: meta.startedAt))")
        out.append("duration_minutes: \(meta.duration.map { String(Int(($0 / 60).rounded())) } ?? "null")")
        if people.isEmpty {
            out.append("people: []")
        } else {
            out.append("people:")
            out += people.map { "  - \(yaml($0))" }
        }
        out.append("audiobot_id: \(yaml(meta.uid ?? meta.id))")
        out.append("source: AudioBot")
        out.append("tags: [meeting]")
        out.append("---")
        out.append("")
        out.append("# \(title)")

        out.append("")
        out.append("## Summary")
        if let summary = content.summary?.summary {
            section("TL;DR", [summary.tldr], level: 3, into: &out)
            let topics = summary.topics.map { topic in
                (["#### \(topic.title)", ""] + topic.points.map { "- \($0)" }).joined(separator: "\n")
            }
            section("Key points", list([topics.joined(separator: "\n\n")].filter { !$0.isEmpty }), level: 3, into: &out)
            section("Decisions", list(summary.decisions.map { "- \($0)" }), level: 3, into: &out)
            section("Action items", list(summary.actionItems.map(actionLine)), level: 3, into: &out)
            section("Open questions", list(summary.openQuestions.map { "- \($0)" }), level: 3, into: &out)
        } else {
            out += ["", "_No summary._"]
        }

        let notes = content.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        section("Notes", [notes.isEmpty ? "_No notes._" : notes], level: 2, into: &out)

        if let transcript = content.transcript, !transcript.blocks.isEmpty {
            section("Transcript", transcript.blocks.map { b in
                "**[\(TimeFormat.hms(b.start))] \(b.displayName):** \(b.text)\n"
            }, level: 2, into: &out)
        } else {
            section("Transcript", ["_Not transcribed._"], level: 2, into: &out)
        }
        return out.joined(separator: "\n").trimmingCharacters(in: .newlines) + "\n"
    }

    /// "- [ ] Send the contract — **Julie Fortin** (Friday)"
    public static func actionLine(_ item: MeetingSummary.ActionItem) -> String {
        var line = "- [ ] \(item.task)"
        if let owner = item.owner, !owner.isEmpty { line += " — **\(owner)**" }
        if let due = item.due, !due.isEmpty { line += " (\(due))" }
        return line
    }

    // MARK: - Files

    /// Where the meeting's file goes in `directory`.
    public static func target(_ content: MeetingContent, in directory: URL) -> URL {
        directory.appendingPathComponent(fileName(title: fileTitle(content), startedAt: content.meta.startedAt))
    }

    /// The user's title, else the summary's suggestion. Nil when there's neither.
    private static func fileTitle(_ content: MeetingContent) -> String? {
        content.displayTitle.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
    }

    /// A file already at the target that exporting would replace and that holds something else
    /// than AudioBot wrote: edited since the last export, or not ours. Nil when there's none.
    public static func editedFile(_ content: MeetingContent, in directory: URL) -> URL? {
        let target = target(content, in: directory)
        guard let data = FileManager.default.contents(atPath: target.path) else { return nil }
        let sha = Hashing.sha256(data)
        return sha == content.export?.sha || sha == Hashing.sha256(render(content)) ? nil : target
    }

    /// Writes the meeting's file into `directory` and saves `export.json`. The file from the last
    /// export is removed when the title changed (so the name did) in the same folder, unless
    /// someone edited it since. A file in another folder (the export folder changed) stays.
    @discardableResult
    public static func export(_ content: MeetingContent, to directory: URL) throws -> ExportRecord {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let text = render(content)
        let target = target(content, in: directory)
        try Data(text.utf8).write(to: target, options: .atomic)

        if let old = content.export, old.path != target.path,
           old.url.deletingLastPathComponent().standardizedFileURL.path == directory.standardizedFileURL.path,
           let data = fm.contents(atPath: old.path), Hashing.sha256(data) == old.sha {
            try? fm.removeItem(at: old.url)
        }
        let record = ExportRecord(path: target.path, sha: Hashing.sha256(text), exportedAt: Date())
        try JSONFiles.write(record, to: content.folder.exportRecord)
        return record
    }

    /// Exports the meeting as saved in its folder.
    @discardableResult
    public static func exportSaved(_ folder: MeetingFolder, settings: AppSettings, to directory: URL) throws -> ExportRecord {
        try export(MeetingContent.load(folder, settings: settings), to: directory)
    }

    // MARK: - Helpers

    private static func list(_ lines: [String]) -> [String] {
        lines.isEmpty ? ["_None._"] : lines
    }

    private static func section(_ title: String, _ lines: [String], level: Int, into out: inout [String]) {
        out.append("")
        out.append(String(repeating: "#", count: level) + " " + title)
        out.append("")
        out += lines
    }

    /// A YAML double-quoted string.
    static func yaml(_ text: String) -> String {
        let escaped = text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
        return "\"\(escaped)\""
    }
}

extension MeetingContent {
    /// Whether the meeting is exported, and whether what was exported still matches it as it is now.
    /// Compares with the hash saved at export, so it holds when the file was moved or deleted since.
    public var exportState: ExportState {
        guard let record = export else { return .notExported }
        return Hashing.sha256(MarkdownExporter.render(self)) == record.sha ? .current(record.url) : .changed(record.url)
    }
}
