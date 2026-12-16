import Foundation

public struct MergedTranscript: Codable, Sendable {
    public var provider: String
    public var utterances: [Utterance]
    /// Mic utterances dropped because they repeat meeting audio heard at the same moment (echo).
    public var droppedEchoes: [Utterance]
    /// The voices of the mic track when it was split (others spoke in the room), in label order.
    /// One of them is the user. Nil or empty: the mic is the user's alone ("ME").
    public var roomVoices: [String]?

    public var speakers: [String] { Array(Set(utterances.map(\.speaker))).sorted() }

    /// The mic track was split by voice: an in-person or hybrid meeting.
    public var hasRoomVoices: Bool { !(roomVoices ?? []).isEmpty }

    public func isRoomVoice(_ label: String) -> Bool { roomVoices?.contains(label) ?? false }

    /// "[00:12:31] Name: text" lines. Labels without a name are shown as "Speaker A".
    public func render(names: [String: String] = [:], meName: String = "Me") -> String {
        utterances.map { u in
            let who = u.speaker == SpeakerLabel.me ? (names[u.speaker] ?? meName) : (names[u.speaker] ?? "Speaker \(u.speaker)")
            return "[\(TimeFormat.hms(u.start))] \(who): \(u.text)"
        }.joined(separator: "\n")
    }
}

/// Interleaves your mic track ("ME") with the meeting track ("A", "B", ...). When the mic track was
/// split by voice (others spoke in the room), its voices keep their own letters, after the meeting
/// track's: meeting A and B, room C, D and E.
public enum TrackMerger {
    /// - Parameters:
    ///   - echoOverlap: share of a mic utterance's time that must overlap meeting speech to count as echo.
    ///   - echoSimilarity: share of the mic utterance's words that must also appear in that meeting speech.
    public static func merge(mic: Transcript?, system: Transcript?, provider: String,
                             echoOverlap: Double = 0.5, echoSimilarity: Double = 0.6) -> MergedTranscript {
        let sys = system?.utterances ?? []
        let room = roomLabels(mic: mic, system: system)
        var kept: [Utterance] = sys
        var dropped: [Utterance] = []

        for var u in mic?.utterances ?? [] {
            u.speaker = room[u.speaker] ?? SpeakerLabel.me
            if isEcho(u, of: sys, minOverlap: echoOverlap, minSimilarity: echoSimilarity) {
                dropped.append(u)
            } else {
                kept.append(u)
            }
        }
        kept.sort { ($0.start, $0.end) < ($1.start, $1.end) }
        let heard = Set(kept.map(\.speaker))
        let voices = SpeakerLabel.sorted(Set(room.values).filter(heard.contains))
        return MergedTranscript(provider: provider, utterances: kept, droppedEchoes: dropped,
                                roomVoices: voices.isEmpty ? nil : voices)
    }

    /// The merged label of each mic voice (mic transcript label -> merged label), when the mic track
    /// was split: the letters that follow the meeting track's. Empty when it wasn't.
    public static func roomLabels(mic: Transcript?, system: Transcript?) -> [String: String] {
        guard let mic, mic.isSplitByVoice else { return [:] }
        let taken = (system?.utterances ?? []).compactMap { SpeakerLabel.index($0.speaker) }
        let next = (taken.max() ?? -1) + 1
        let own = SpeakerLabel.sorted(Set(mic.utterances.map(\.speaker)))
        return Dictionary(uniqueKeysWithValues: own.enumerated().map { ($1, SpeakerLabel.letter(next + $0)) })
    }

    static func isEcho(_ mic: Utterance, of system: [Utterance], minOverlap: Double, minSimilarity: Double) -> Bool {
        let micTokens = TextFold.tokens(mic.text)
        guard micTokens.count >= 2, mic.duration > 0 else { return false }
        let overlapping = system.filter { $0.overlap(with: mic) > 0 }
        guard !overlapping.isEmpty else { return false }
        let overlapTime = overlapping.reduce(0) { $0 + $1.overlap(with: mic) }
        guard overlapTime / mic.duration >= minOverlap else { return false }
        let heard = Set(overlapping.flatMap { TextFold.tokens($0.text) })
        let shared = micTokens.filter { heard.contains($0) }.count
        return Double(shared) / Double(micTokens.count) >= minSimilarity
    }
}
