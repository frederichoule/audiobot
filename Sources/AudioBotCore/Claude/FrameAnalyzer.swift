import Foundation

/// Asks Claude who the meeting app shows as speaking in one screenshot.
public struct FrameAnalyzer: Sendable {
    public let client: AnthropicClient
    /// The name of the person recording. Their own tile is never the speaker in the meeting track.
    public var selfName: String?
    public var effort = "low"

    public init(client: AnthropicClient, selfName: String? = nil) {
        self.client = client
        self.selfName = selfName
    }

    public func analyze(jpeg: Data, offset: Double) async throws -> FrameAnalysis {
        var note = "This screenshot was taken \(TimeFormat.hms(offset)) into the meeting, while one remote participant was talking."
        if let selfName {
            note += " The person recording is \(selfName); their own tile (it may also be labelled \"You\") is not the speaker."
        } else {
            note += " The tile of the person recording (often labelled \"You\") is not the speaker."
        }
        let content = [AnthropicClient.imageBlock(jpeg: jpeg), AnthropicClient.textBlock(note)]
        let (analysis, _) = try await client.structured(FrameAnalysis.self, system: Self.systemPrompt, content: content,
                                                        schema: Self.schema, effort: effort, maxTokens: 8_000)
        return analysis
    }

    static let systemPrompt = """
    You look at a full-screen screenshot of a computer during an online meeting and report which \
    participant the meeting app shows as speaking right now.

    The meeting runs in a web browser (Google Meet, Microsoft Teams, Zoom web client) or in Gather. \
    The meeting may not fill the screen, and other windows may be visible; only the meeting matters. \
    The computer may have several screens and this is one of them: when no meeting is visible on it, \
    use the layout no_meeting_visible and no active_speaker.

    How each app shows who is speaking:
    - Google Meet: a coloured (usually blue) outline or ring around the speaker's tile or avatar, and \
    animated sound bars in the corner of the tile. Muted participants show a crossed-out mic.
    - Microsoft Teams: a coloured (often purple) outline around the speaker's tile, or a pulsing ring around \
    their avatar.
    - Zoom (web client): a green or yellow border around the speaker's tile; in speaker view the large tile \
    is the speaker.
    - Gather: a green ring or glow around the speaker's video bubble or avatar, or a speaker icon on it.

    Rules:
    - Report active_speaker only when you see a speaking indicator on one participant, or a speaker view \
    whose main tile is clearly the current speaker. Otherwise use null. Do not guess from layout alone.
    - Copy names exactly as displayed on the tile, without suffixes like "(Presenting)" or "(Host)".
    - If someone is sharing their screen and the tiles are tiny or hidden, say so in layout and only \
    name a speaker if an indicator is still visible.
    - confidence: high = clear indicator on one named tile; medium = indicator visible but the name is \
    hard to read, or speaker view without an explicit indicator; low = weak or ambiguous signal.
    - indicator: one short sentence on the visual cue you used, or why there is none.
    - visible_participants: every participant name you can read on screen.
    """

    static var schema: [String: Any] { [
        "type": "object",
        "properties": [
            "platform": ["type": "string",
                         "enum": ["google_meet", "microsoft_teams", "zoom", "gather", "other", "unknown"]],
            "layout": ["type": "string",
                       "enum": ["gallery", "speaker_view", "screen_share", "sidebar", "no_meeting_visible", "other"]],
            "visible_participants": ["type": "array", "items": ["type": "string"]],
            "active_speaker": ["anyOf": [["type": "string"], ["type": "null"]]],
            "indicator": ["type": "string"],
            "confidence": ["type": "string", "enum": ["high", "medium", "low"]],
        ],
        "required": ["platform", "layout", "visible_participants", "active_speaker", "indicator", "confidence"],
        "additionalProperties": false,
    ] }
}
