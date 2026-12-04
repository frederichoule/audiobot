import Foundation

/// Writes the summary of a meeting from its named transcript and the recorder's notes, in the
/// language picked in the settings (English unless another was picked).
public struct Summarizer: Sendable {
    /// Raise when the prompt or schema changes, so saved summaries show as out of date.
    public static let promptVersion = 1

    public let client: AnthropicClient
    public var effort = "high"

    public init(client: AnthropicClient) {
        self.client = client
    }

    public func summarize(_ content: MeetingContent) async throws -> SummaryFile {
        guard let transcript = content.transcript, let inputs = content.summaryInputs(model: client.model) else {
            throw AudioBotError("This meeting isn't transcribed yet")
        }
        let prompt = Self.prompt(content, transcript: transcript)
        let (summary, _) = try await client.structured(
            MeetingSummary.self, system: Self.systemPrompt(language: content.summaryLanguage),
            content: [AnthropicClient.textBlock(prompt)],
            schema: Self.schema, effort: effort, maxTokens: 16_000)
        return SummaryFile(generatedAt: Date(), inputs: inputs, summary: summary)
    }

    static func prompt(_ content: MeetingContent, transcript: NamedTranscript) -> String {
        let meta = content.meta
        let date = DateFormatter.localizedString(from: meta.startedAt, dateStyle: .full, timeStyle: .short)
        var lines: [String] = []
        lines.append("Title: \(meta.title ?? "none")")
        lines.append("Date: \(date) (ISO \(ISO8601DateFormatter().string(from: meta.startedAt)))")
        if let duration = meta.duration { lines.append("Length: \(Int((duration / 60).rounded())) minutes") }
        if let me = content.me {
            let also = me.aliases.isEmpty ? "" : " (also called \(me.aliases.joined(separator: ", ")))"
            lines.append("Recorder: \(me.name)\(also)")
        }
        let people = content.participants.map { name -> String in
            let aliases = content.people.first { TextFold.key($0.name) == TextFold.key(name) }?.aliases ?? []
            return aliases.isEmpty ? name : "\(name) (also called \(aliases.joined(separator: ", ")))"
        }
        lines.append("Other people: " + (people.isEmpty ? "unknown" : people.joined(separator: "; ")))
        lines.append("")
        let notes = content.notes.trimmingCharacters(in: .whitespacesAndNewlines)
        lines.append("Recorder's notes, typed during the meeting:")
        lines.append(notes.isEmpty ? "(none)" : notes)
        lines.append("")
        lines.append("Transcript:")
        lines.append(transcript.render())
        return lines.joined(separator: "\n")
    }

    /// The instructions, for summaries written in `language` (a code: "en", "fr-CA"). In English
    /// they are word for word what they were before the language could be picked, so summaries made
    /// then aren't out of date.
    static func systemPrompt(language: String) -> String {
        """
    You summarize a meeting for the person who recorded it, from the transcript and their notes.

    The meeting may be in French, English, or both mixed within a sentence. Always write in \
    \(Languages.name(language)). Keep people's names exactly as given.

    Sources:
    - The transcript. Names come from automatic speaker identification and are usually right; \
    "Speaker A" means the person is unknown. Speech recognition makes mistakes: read through them.
    - The recorder's notes, typed during the meeting. Trust them for decisions and to-dos, and \
    include what they add.

    Write:
    - suggestedTitle: 3 to 7 words naming the subject (project, client, topic). No date.
    - tldr: 2 to 4 sentences: what the meeting was about and what came out of it.
    - topics: the main subjects, in the order discussed. Each has a short title and 2 to 6 points: \
    short sentences with the facts, figures, names and reasons that matter. No filler.
    - decisions: what was agreed or decided, one per item. Empty if nothing was decided.
    - actionItems: concrete next steps someone committed to or was asked to do. owner: the person's \
    name as given (the recorder's name for the recorder), or null when unclear. due: as said \
    ("Friday", "next week"), followed by the date in parentheses when it can be worked out from the \
    meeting date, or null when no time was said.
    - openQuestions: questions raised and not answered, and points left to decide. Empty if none.

    Use only what was said or written in the notes. Don't invent owners, dates or decisions.
    """
    }

    static var schema: [String: Any] {
        let strings: [String: Any] = ["type": "array", "items": ["type": "string"]]
        return [
            "type": "object",
            "properties": [
                "suggestedTitle": ["type": "string"],
                "tldr": ["type": "string"],
                "topics": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": ["title": ["type": "string"], "points": strings],
                        "required": ["title", "points"],
                        "additionalProperties": false,
                    ],
                ],
                "decisions": strings,
                "actionItems": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "task": ["type": "string"],
                            "owner": ["anyOf": [["type": "string"], ["type": "null"]]],
                            "due": ["anyOf": [["type": "string"], ["type": "null"]]],
                        ],
                        "required": ["task", "owner", "due"],
                        "additionalProperties": false,
                    ],
                ],
                "openQuestions": strings,
            ],
            "required": ["suggestedTitle", "tldr", "topics", "decisions", "actionItems", "openQuestions"],
            "additionalProperties": false,
        ]
    }
}
