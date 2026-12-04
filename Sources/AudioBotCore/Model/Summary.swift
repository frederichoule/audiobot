import Foundation

/// A meeting summary, in the language picked in the settings (`SummaryInputs.language`).
public struct MeetingSummary: Codable, Sendable, Equatable {
    public struct Topic: Codable, Sendable, Equatable {
        public var title: String
        public var points: [String]
    }

    public struct ActionItem: Codable, Sendable, Equatable {
        public var task: String
        /// Who will do it, as named in the transcript. Nil when unclear.
        public var owner: String?
        /// When, as said ("Friday (2026-12-05)"). Nil when no date was said.
        public var due: String?
    }

    /// A short title, for meetings that have none.
    public var suggestedTitle: String
    public var tldr: String
    public var topics: [Topic]
    public var decisions: [String]
    public var actionItems: [ActionItem]
    public var openQuestions: [String]
}

/// What a summary was made from, to tell when it is out of date.
public struct SummaryInputs: Codable, Sendable, Equatable {
    public var promptVersion: Int
    public var model: String
    /// Hash of the named transcript: changes with the words and with any speaker name.
    public var transcript: String
    public var title: String?
    /// Who else was in the meeting (not the recorder).
    public var participants: [String]
    /// Hash of the notes ("" when there are none).
    public var notes: String
    /// The language the summary is written in. Nil in summaries made before it could be picked:
    /// those are in English.
    public var language: String?

    public init(promptVersion: Int, model: String, transcript: String, title: String?, participants: [String],
                notes: String, language: String? = nil) {
        self.promptVersion = promptVersion
        self.model = model
        self.transcript = transcript
        self.title = title
        self.participants = participants
        self.notes = notes
        self.language = language
    }

    public var languageCode: String { language ?? Languages.english }

    /// Why a summary made from `self` doesn't match `current`, in words for the user. Empty: up to date.
    /// The title doesn't count: renaming a meeting (or using the suggested title) doesn't change
    /// what was said. Nor does the language: picking another one applies to the next summaries,
    /// without flagging every meeting already summarized.
    public func changes(to current: SummaryInputs) -> [String] {
        var reasons: [String] = []
        if transcript != current.transcript { reasons.append("The transcript or speaker names changed") }
        if participants.map(TextFold.key).sorted() != current.participants.map(TextFold.key).sorted() {
            reasons.append("The people changed")
        }
        if notes != current.notes { reasons.append("The notes changed") }
        if promptVersion != current.promptVersion || model != current.model {
            reasons.append("AudioBot's summary instructions changed")
        }
        return reasons
    }
}

/// `summary.json` in the meeting folder.
public struct SummaryFile: Codable, Sendable {
    public var generatedAt: Date
    public var inputs: SummaryInputs
    public var summary: MeetingSummary

    public init(generatedAt: Date, inputs: SummaryInputs, summary: MeetingSummary) {
        self.generatedAt = generatedAt
        self.inputs = inputs
        self.summary = summary
    }

    public static func load(_ folder: MeetingFolder) -> SummaryFile? {
        try? JSONFiles.read(SummaryFile.self, from: folder.summary)
    }
}
