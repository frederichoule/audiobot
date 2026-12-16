import Foundation

/// Everything about one meeting, read from its folder: the details, the transcript with names,
/// the notes and the summary. Used by the app, the summary and the Markdown export.
public struct MeetingContent: Sendable {
    public var folder: MeetingFolder
    public var meta: MeetingMeta
    public var provider: String
    public var merged: MergedTranscript?
    public var resolver: ResolverReport?
    public var edits: SpeakerEdits
    public var notes: String
    public var summary: SummaryFile?
    /// The Markdown file last exported, if any.
    public var export: ExportRecord?
    public var me: Person?
    public var people: [Person]
    /// The language a summary made now is written in.
    public var summaryLanguage = Languages.english
    /// Whether the mic transcript was split by voice. Nil until the mic is transcribed.
    public var micSplitByVoice: Bool?

    public static func load(_ folder: MeetingFolder, settings: AppSettings = .load()) throws -> MeetingContent {
        let meta = try JSONFiles.read(MeetingMeta.self, from: folder.meta)
        let provider = folder.provider
        return MeetingContent(
            folder: folder, meta: meta, provider: provider,
            merged: try? JSONFiles.read(MergedTranscript.self, from: folder.merged(provider: provider)),
            resolver: try? JSONFiles.read(ResolverReport.self, from: folder.resolved(provider: provider)),
            edits: SpeakerEdits.load(folder, provider: provider),
            notes: folder.readNotes(),
            summary: SummaryFile.load(folder),
            export: ExportRecord.load(folder),
            me: settings.resolvedMe, people: settings.people, summaryLanguage: settings.summaryLanguageCode,
            micSplitByVoice: Transcript.isSplitByVoice(at: folder.transcript(provider: provider, track: .mic)))
    }

    /// The mic was transcribed with the other answer to "others spoke in the room" than the
    /// meeting's now (`MeetingMeta.splitsMic`): transcribing again would change it.
    public var micSplitIsStale: Bool {
        micSplitByVoice.map { $0 != meta.splitsMic } ?? false
    }

    public var naming: SpeakerNaming {
        SpeakerNaming(me: me, resolved: resolver?.names ?? [:], edits: edits)
    }

    /// Nil until the meeting is transcribed.
    public var transcript: NamedTranscript? {
        merged.map { NamedTranscript(merged: $0, naming: naming) }
    }

    /// Who else was in the meeting: the list typed or imported, then anyone else named in the
    /// transcript. The recorder is left out.
    public var participants: [String] {
        var names: [String] = []
        var seen = Set<String>()
        for name in (meta.participants ?? []) + (transcript?.speakers ?? []) {
            let key = TextFold.key(name)
            guard !key.isEmpty, !(me?.isNamed(name) ?? false), seen.insert(key).inserted else { continue }
            names.append(name)
        }
        return names
    }

    /// What a summary made now would be made from. Nil until the meeting is transcribed.
    public func summaryInputs(model: String) -> SummaryInputs? {
        guard let transcript else { return nil }
        return SummaryInputs(promptVersion: Summarizer.promptVersion, model: model,
                             transcript: Hashing.sha256(transcript.render()), title: meta.title,
                             participants: participants,
                             notes: notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : Hashing.sha256(notes),
                             language: summaryLanguage)
    }

    /// Why the saved summary is out of date (empty when it isn't, or when there is none).
    public func summaryChanges(model: String = AnthropicClient.defaultModel) -> [String] {
        guard let summary, let current = summaryInputs(model: model) else { return [] }
        return summary.inputs.changes(to: current)
    }

    /// The title to show: the user's, else the one the summary suggested.
    public var displayTitle: String? {
        if let title = meta.title, !title.trimmingCharacters(in: .whitespaces).isEmpty { return title }
        return summary?.summary.suggestedTitle
    }
}
