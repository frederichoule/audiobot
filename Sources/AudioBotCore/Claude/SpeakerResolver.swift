import Foundation

/// Claude's answer: who each meeting voice is.
public struct SpeakerResolution: Codable, Sendable {
    public struct Speaker: Codable, Sendable {
        public var label: String
        public var name: String?
        public var confidence: String
        public var evidence: String
    }

    public struct Merge: Codable, Sendable {
        public var labels: [String]
        public var reason: String
    }

    public var speakers: [Speaker]
    public var merges: [Merge]
}

/// Everything known about who spoke, and the final names.
public struct ResolverReport: Codable, Sendable {
    public var provider: String
    public var me: Person?
    public var participants: [String]
    /// The speech service's own name guesses, as returned.
    public var serviceGuesses: [String: String]
    /// Guesses dropped before asking Claude, with the reason.
    public var droppedGuesses: [String: String]
    /// Names from screenshot voting, when there were screenshots.
    public var screenshotVotes: [String: String]
    public var resolution: SpeakerResolution
    /// Final label -> name, after the checks in `SpeakerResolver.validate`. "ME" is the recorder.
    public var names: [String: String]
    public var warnings: [String]
    /// The voices of the split mic track, when it was split (the recorder is one of them).
    public var roomVoices: [String]?
    /// Their loudness on the mic, in dBFS (`RoomLoudness`).
    public var roomLoudness: [String: Double]?
}

/// Names the meeting voices (A, B, ...) from the whole merged transcript plus every hint we have.
///
/// The speech service only hears the meeting track, so when someone says the recorder's name to
/// them, it pins that name on a remote voice. Here the recorder's name is removed from its guesses,
/// and Claude reads both tracks together, so "Joe, can you check?" followed by B's answer names B.
///
/// When the mic track was split by voice (others spoke in the room), the recorder is one of the
/// room voices: their name may go to a room voice, never to a meeting-audio one. Claude gets
/// another system prompt then, and each room voice's loudness (the recorder is usually closest).
public struct SpeakerResolver: Sendable {
    public let client: AnthropicClient
    public var effort = "high"

    public init(client: AnthropicClient) {
        self.client = client
    }

    public struct Input: Sendable {
        public var merged: MergedTranscript
        public var me: Person?
        public var participants: [String]
        public var serviceGuesses: [String: String]
        public var screenshotVotes: [SpeakerAssignment]
        /// Other names people use for some participants, e.g. "Jonathan Pelletier": ["Jo"].
        public var participantAliases: [String: [String]]
        /// Voices the recorder named themselves (label -> name). Facts: kept as they are, and their
        /// names aren't given to other voices.
        public var confirmedNames: [String: String]
        /// Each room voice's loudness on the mic (dBFS, `RoomLoudness`), when the mic was split.
        public var roomLoudness: [String: Double]

        public init(merged: MergedTranscript, me: Person?, participants: [String] = [],
                    serviceGuesses: [String: String] = [:], screenshotVotes: [SpeakerAssignment] = [],
                    participantAliases: [String: [String]] = [:], confirmedNames: [String: String] = [:],
                    roomLoudness: [String: Double] = [:]) {
            self.merged = merged
            self.me = me
            self.participants = participants
            self.serviceGuesses = serviceGuesses
            self.screenshotVotes = screenshotVotes
            self.participantAliases = participantAliases
            self.confirmedNames = confirmedNames
            self.roomLoudness = roomLoudness
        }

        /// The voices of the split mic track: the recorder is one of them.
        var room: Set<String> { Set(merged.roomVoices ?? []) }
    }

    public func resolve(_ input: Input) async throws -> ResolverReport {
        let (kept, dropped) = Self.filterGuesses(input.serviceGuesses, me: input.me, room: input.room)
        let prompt = Self.prompt(input, guesses: kept)
        let system = Self.systemPrompt(for: input.merged)
        let labels = Set(input.merged.speakers)
        // An answer occasionally covers only some voices, with empty evidence (seen once in testing):
        // ask again once, and keep the more complete answer.
        var resolution: SpeakerResolution?
        var attemptWarnings: [String] = []
        for attempt in 1...2 {
            let (answer, _) = try await client.structured(
                SpeakerResolution.self, system: system, content: [AnthropicClient.textBlock(prompt)],
                schema: Self.schema, effort: effort, maxTokens: 16_000)
            let gaps = Self.gaps(in: answer, labels: labels)
            if resolution == nil || gaps.count < Self.gaps(in: resolution!, labels: labels).count {
                resolution = answer
            }
            if gaps.isEmpty { break }
            attemptWarnings.append("Answer \(attempt) was incomplete: \(gaps.joined(separator: "; "))")
        }
        guard let resolution else { throw AudioBotError("No answer from Claude") }
        var (names, warnings) = Self.validate(resolution, labels: labels, me: input.me,
                                              participants: input.participants, room: input.room)
        if !Self.gaps(in: resolution, labels: labels).isEmpty { warnings += attemptWarnings }
        Self.applyConfirmed(input.confirmedNames, labels: labels, to: &names, warnings: &warnings)
        var votes: [String: String] = [:]
        for v in input.screenshotVotes { if let n = v.name { votes[v.label] = n } }
        return ResolverReport(provider: input.merged.provider, me: input.me, participants: input.participants,
                              serviceGuesses: input.serviceGuesses, droppedGuesses: dropped,
                              screenshotVotes: votes, resolution: resolution, names: names, warnings: warnings,
                              roomVoices: input.merged.roomVoices,
                              roomLoudness: input.roomLoudness.isEmpty ? nil : input.roomLoudness)
    }

    /// The recorder's own names win, and their names are taken off any other voice.
    static func applyConfirmed(_ confirmed: [String: String], labels: Set<String>,
                               to names: inout [String: String], warnings: inout [String]) {
        for (label, name) in confirmed where labels.contains(label) && label != SpeakerLabel.me {
            if let other = names[label], TextFold.key(other) != TextFold.key(name) {
                warnings.append("\(label): kept the recorder's \(name) over \(other)")
            }
            names[label] = name
            for (otherLabel, otherName) in names where otherLabel != label && confirmed[otherLabel] == nil
                && otherLabel != SpeakerLabel.me && TextFold.key(otherName) == TextFold.key(name) {
                warnings.append("\(otherLabel): \(otherName) is the recorder's name for \(label); removed")
                names[otherLabel] = nil
            }
        }
    }

    /// What's missing from an answer: voices it doesn't cover, and names given without evidence.
    static func gaps(in resolution: SpeakerResolution, labels: Set<String>) -> [String] {
        let covered = Set(resolution.speakers.map(\.label))
        var gaps = labels.subtracting(covered).subtracting([SpeakerLabel.me]).sorted().map { "no answer for \($0)" }
        for s in resolution.speakers where s.name != nil
            && s.evidence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            gaps.append("no evidence for \(s.label)")
        }
        return gaps
    }

    /// Drops guesses that name the recorder: their voice is never on the meeting track. On a room
    /// voice (`room`), the recorder's name is a fair guess and stays.
    static func filterGuesses(_ guesses: [String: String], me: Person?,
                              room: Set<String> = []) -> (kept: [String: String], dropped: [String: String]) {
        guard let me else { return (guesses, [:]) }
        var kept: [String: String] = [:]
        var dropped: [String: String] = [:]
        for (label, name) in guesses {
            if label != SpeakerLabel.me && !room.contains(label) && me.matches(name) {
                dropped[label] = "\(name): that is the recorder's name"
            } else {
                kept[label] = name
            }
        }
        return (kept, dropped)
    }

    /// Applies the rules Claude was given, in code, so a bad answer can't break them. The recorder's
    /// name is only kept on a room voice (`room`), spelled as in their settings.
    static func validate(_ resolution: SpeakerResolution, labels: Set<String>, me: Person?,
                         participants: [String], room: Set<String> = []) -> (names: [String: String], warnings: [String]) {
        var warnings: [String] = []
        let rank = ["high": 3, "medium": 2, "low": 1]
        var mergedWith: [String: Set<String>] = [:]
        for merge in resolution.merges {
            let group = Set(merge.labels)
            for label in group { mergedWith[label, default: []].formUnion(group) }
        }

        var chosen: [String: SpeakerResolution.Speaker] = [:]
        for speaker in resolution.speakers {
            guard labels.contains(speaker.label), speaker.label != SpeakerLabel.me else {
                if speaker.label != SpeakerLabel.me { warnings.append("Ignored unknown label \(speaker.label)") }
                continue
            }
            guard var name = speaker.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { continue }
            if let me, me.matches(name) {
                guard room.contains(speaker.label) else {
                    warnings.append("\(speaker.label): dropped \(name), the recorder's name")
                    continue
                }
                name = me.name
            }
            // Use the participant list's spelling when it is the same person.
            if let exact = participants.first(where: { TextFold.key($0) == TextFold.key(name) }) { name = exact }
            var s = speaker
            s.name = name
            chosen[speaker.label] = s
        }

        // One name, one voice, unless the voices were merged.
        let byName = Dictionary(grouping: chosen.values, by: { TextFold.key($0.name ?? "") })
        for (_, group) in byName where group.count > 1 {
            let best = group.max { (rank[$0.confidence] ?? 0, $1.label) < (rank[$1.confidence] ?? 0, $0.label) }!
            for s in group where s.label != best.label && !(mergedWith[best.label]?.contains(s.label) ?? false) {
                warnings.append("\(s.label): \(s.name ?? "") was also given to \(best.label); kept it on \(best.label) only")
                chosen[s.label] = nil
            }
        }

        var names = chosen.compactMapValues(\.name)
        if let me { names[SpeakerLabel.me] = me.name }
        return (names, warnings)
    }

    static func prompt(_ input: Input, guesses: [String: String]) -> String {
        var lines: [String] = []
        let inPerson = input.merged.hasRoomVoices
        let recorder = inPerson ? "Recorder (one of the room voices)" : "Recorder (every \"Me\" line)"
        if let me = input.me {
            let also = me.aliases.isEmpty ? "" : " (also called \(me.aliases.joined(separator: ", ")))"
            lines.append("\(recorder): \(me.name)\(also)")
        } else {
            lines.append("\(recorder): name unknown")
        }
        if inPerson {
            let room = SpeakerLabel.sorted(input.room)
            let remote = SpeakerLabel.sorted(Set(input.merged.speakers).subtracting(input.room))
            lines.append("Room voices (the recorder's microphone): " + room.joined(separator: ", "))
            lines.append("Meeting audio voices (remote participants): "
                         + (remote.isEmpty ? "none" : remote.joined(separator: ", ")))
        }
        let listed = input.participants.map { name in
            let aliases = input.participantAliases[name] ?? []
            return aliases.isEmpty ? name : "\(name) (also called \(aliases.joined(separator: ", ")))"
        }
        lines.append("Participants (from the invite, the meeting app, or typed by the recorder; may be incomplete): "
                     + (listed.isEmpty ? "unknown" : listed.joined(separator: "; ")))
        let votes = input.screenshotVotes.filter { $0.frames > 0 }
        if votes.isEmpty {
            lines.append("Screenshot votes: none")
        } else {
            lines.append("Screenshot votes (meeting app's speaking indicator while this voice talked):")
            for v in votes {
                let tally = v.tally.sorted { $0.value > $1.value }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
                lines.append("  \(v.label): \(tally.isEmpty ? "no indicator seen" : tally) (\(v.frames) screenshots)")
            }
        }
        if !input.confirmedNames.isEmpty {
            lines.append("Confirmed by the recorder (facts, keep them): "
                         + input.confirmedNames.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(separator: ", "))
        }
        lines.append("Speech service name guesses (weak hints, often wrong): "
                     + (guesses.isEmpty ? "none" : guesses.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: ", ")))

        lines.append("")
        lines.append("Voices:")
        let byLabel = Dictionary(grouping: input.merged.utterances, by: \.speaker)
        for label in byLabel.keys.sorted() {
            let us = byLabel[label] ?? []
            let words = us.reduce(0) { $0 + $1.text.split(separator: " ").count }
            let name = label == SpeakerLabel.me ? "Me" : label
            var place = ""
            if inPerson {
                if input.room.contains(label) {
                    place = input.roomLoudness[label].map { String(format: " (room, %.0f dBFS)", $0) } ?? " (room)"
                } else {
                    place = " (meeting audio)"
                }
            }
            lines.append("  \(name): \(us.count) lines, \(words) words, first at \(clock(us.first?.start ?? 0)), last at \(clock(us.last?.end ?? 0))\(place)")
        }

        lines.append("")
        lines.append("Transcript:")
        for u in input.merged.utterances {
            lines.append("[\(clock(u.start))] \(u.speaker == SpeakerLabel.me ? "Me" : u.speaker): \(u.text)")
        }
        return lines.joined(separator: "\n")
    }

    static func clock(_ seconds: Double) -> String {
        let s = Int(seconds)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
                         : String(format: "%02d:%02d", s / 60, s % 60)
    }

    static let systemPrompt = """
    You identify the speakers in a meeting transcript.

    The transcript merges two recordings of the same meeting:
    - "Me" is the microphone of the person who recorded the meeting. Every "Me" line is them.
    - A, B, C, ... are voices on the meeting audio (the other participants), separated automatically \
    by a speech-to-text service. Each letter should be one person, but the service sometimes splits one \
    person into two letters.

    For each letter, decide who it is. Evidence, strongest first:
    1. Screenshot votes, when given: the meeting app showed that person speaking while the letter talked.
    2. Being addressed by name and answering: "Joe, can you check?" followed by B answering means B is Joe. \
    A name said to "Me" refers to the recorder, never to a letter.
    3. Introductions and first-person statements ("c'est Marc", "I'm Julie").
    4. Arrivals and departures: someone says goodbye to a name and that letter stops talking.
    5. Third-person mentions: a person talked about in the third person is usually not the one speaking, \
    and may not be in the meeting.
    6. Elimination with the participant list, once the other participants are accounted for. The list \
    may be incomplete, or include people who did not speak.
    The speech service's name guesses are weak hints and often wrong.

    Rules:
    - Never give the recorder's name to a letter.
    - Voices confirmed by the recorder are facts: give them exactly those names, with high confidence, \
    and use them to work out the other voices.
    - Use the participant list's spelling when the person is on it; otherwise the name as said in the \
    meeting.
    - Give a name only when the evidence supports it; otherwise null. Do not guess from topics or roles alone.
    - A name goes to one letter only, unless you list those letters together in merges.
    - confidence: high = direct evidence (answers to their name, introduces themselves, screenshot \
    votes); medium = elimination, or several indirect clues that agree; low = one weak clue.
    - evidence: one or two sentences in English, citing timestamps.
    - Include every letter in speakers, and do not include "Me".
    """

    /// The system prompt for this transcript: the in-person one when the mic track was split.
    static func systemPrompt(for merged: MergedTranscript) -> String {
        merged.hasRoomVoices ? inPersonSystemPrompt : systemPrompt
    }

    /// For a meeting whose mic track was split by voice: people in the room with the recorder.
    static let inPersonSystemPrompt = """
    You identify the speakers in a meeting transcript.

    The person who recorded the meeting (the recorder) was in a room with other people. The transcript \
    merges two recordings of the same meeting:
    - The room voices: the recorder's microphone heard everyone in the room, and a speech-to-text \
    service separated it into voices. One of them is the recorder.
    - The meeting audio voices, when people also joined remotely: the computer's sound, separated the \
    same way. Nobody in the room is on it.
    Each letter should be one person, but the service sometimes splits one person into two letters, or \
    puts two people in the room under one.

    For each letter, decide who it is. Evidence, strongest first:
    1. Screenshot votes, when given (meeting audio voices only): the meeting app showed that person \
    speaking while the letter talked.
    2. Being addressed by name and answering: "Joe, can you check?" followed by B answering means B is Joe.
    3. Introductions and first-person statements ("c'est Marc", "I'm Julie").
    4. Loudness, for the room voices: the recorder usually sits closest to the microphone, so their voice \
    is usually the loudest, by several dB. On its own it is a weak clue: someone else may sit closer.
    5. Arrivals and departures: someone says goodbye to a name and that letter stops talking.
    6. Third-person mentions: a person talked about in the third person is usually not the one speaking, \
    and may not be in the meeting.
    7. Elimination with the participant list, once the other participants are accounted for. The list \
    may be incomplete, or include people who did not speak.
    The speech service's name guesses are weak hints and often wrong.

    Rules:
    - One room voice is the recorder: give it the recorder's name, even when loudness is the only clue \
    (then with low confidence). If the service split the recorder into several room voices, name them \
    all and list them together in merges. Never give the recorder's name to a meeting audio voice.
    - Voices confirmed by the recorder are facts: give them exactly those names, with high confidence, \
    and use them to work out the other voices.
    - Use the participant list's spelling when the person is on it; otherwise the name as said in the \
    meeting.
    - Give a name only when the evidence supports it; otherwise null. Do not guess from topics or roles alone.
    - A name goes to one letter only, unless you list those letters together in merges.
    - confidence: high = direct evidence (answers to their name, introduces themselves, screenshot \
    votes); medium = elimination, or several indirect clues that agree; low = one weak clue.
    - evidence: one or two sentences in English, citing timestamps.
    - Include every letter in speakers.
    """

    static var schema: [String: Any] {
        [
            "type": "object",
            "properties": [
                "speakers": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "label": ["type": "string"],
                            "name": ["anyOf": [["type": "string"], ["type": "null"]]],
                            "confidence": ["type": "string", "enum": ["high", "medium", "low"]],
                            "evidence": ["type": "string"],
                        ],
                        "required": ["label", "name", "confidence", "evidence"],
                        "additionalProperties": false,
                    ],
                ],
                "merges": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "labels": ["type": "array", "items": ["type": "string"]],
                            "reason": ["type": "string"],
                        ],
                        "required": ["labels", "reason"],
                        "additionalProperties": false,
                    ],
                ],
            ],
            "required": ["speakers", "merges"],
            "additionalProperties": false,
        ]
    }
}
