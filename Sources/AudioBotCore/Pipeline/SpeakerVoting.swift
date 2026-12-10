import Foundation

/// What Claude saw in one screenshot.
public struct FrameAnalysis: Codable, Sendable, Equatable {
    public var platform: String
    public var layout: String
    public var visibleParticipants: [String]
    public var activeSpeaker: String?
    public var indicator: String
    public var confidence: String

    enum CodingKeys: String, CodingKey {
        case platform, layout, indicator, confidence
        case visibleParticipants = "visible_participants"
        case activeSpeaker = "active_speaker"
    }

    public init(platform: String, layout: String, visibleParticipants: [String], activeSpeaker: String?,
                indicator: String, confidence: String) {
        self.platform = platform
        self.layout = layout
        self.visibleParticipants = visibleParticipants
        self.activeSpeaker = activeSpeaker
        self.indicator = indicator
        self.confidence = confidence
    }

    /// False when the screenshot shows no meeting: another screen may.
    public var showsMeeting: Bool { layout != "no_meeting_visible" }
}

public struct FrameObservation: Codable, Sendable {
    public var pick: FramePick
    public var analysis: FrameAnalysis?
    public var error: String?

    public init(pick: FramePick, analysis: FrameAnalysis?, error: String? = nil) {
        self.pick = pick
        self.analysis = analysis
        self.error = error
    }
}

public struct SpeakerAssignment: Codable, Sendable {
    public var label: String
    /// The chosen name, or nil when the evidence is not strong enough.
    public var name: String?
    /// Weighted share of the votes that went to the top name (0...1).
    public var share: Double
    /// Frames that named the top name.
    public var votes: Int
    /// Frames looked at for this label.
    public var frames: Int
    public var tally: [String: Double]
    /// Other labels that got the same name (the speech service may have split one voice in two).
    public var sameNameAs: [String]
}

public struct SpeakerReport: Codable, Sendable {
    public var provider: String
    public var assignments: [SpeakerAssignment]
    public var participantsSeen: [String]
    public var observations: [FrameObservation]

    public var names: [String: String] {
        Dictionary(uniqueKeysWithValues: assignments.compactMap { a in a.name.map { (a.label, $0) } })
    }
}

/// Turns per-frame answers into one name per speaker label.
public enum SpeakerVoting {
    static let weights: [String: Double] = ["high": 1.0, "medium": 0.7, "low": 0.3]

    /// "Marie Tremblay (Presenting)" -> "Marie Tremblay".
    public static func clean(_ name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
        while let open = s.lastIndex(of: "("), s.hasSuffix(")") {
            s = String(s[..<open]).trimmingCharacters(in: .whitespaces)
        }
        return s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    public static func assign(observations: [FrameObservation], minShare: Double = 0.6, minVotes: Int = 3)
        -> [SpeakerAssignment] {
        let byLabel = Dictionary(grouping: observations, by: { $0.pick.speaker })
        var result: [SpeakerAssignment] = byLabel.keys.sorted().map { label in
            let obs = byLabel[label] ?? []
            var tally: [String: Double] = [:]
            var counts: [String: Int] = [:]
            var spelling: [String: [String: Int]] = [:]
            for o in obs {
                guard let a = o.analysis, let raw = a.activeSpeaker else { continue }
                let name = clean(raw)
                let key = TextFold.key(name)
                guard !key.isEmpty, key != "you" else { continue }
                tally[key, default: 0] += weights[a.confidence] ?? 0.3
                counts[key, default: 0] += 1
                spelling[key, default: [:]][name, default: 0] += 1
            }
            let total = tally.values.reduce(0, +)
            let top = tally.max { $0.value < $1.value }
            let share = total > 0 ? (top?.value ?? 0) / total : 0
            let votes = top.map { counts[$0.key] ?? 0 } ?? 0
            let accepted = top != nil && share >= minShare && votes >= minVotes
            let display = top.flatMap { spelling[$0.key]?.max { $0.value < $1.value }?.key }
            var shownTally: [String: Double] = [:]
            for (key, value) in tally {
                let shown = spelling[key]?.max { $0.value < $1.value }?.key ?? key
                shownTally[shown] = (value * 100).rounded() / 100
            }
            return SpeakerAssignment(label: label, name: accepted ? display : nil, share: share, votes: votes,
                                     frames: obs.count, tally: shownTally, sameNameAs: [])
        }
        for i in result.indices {
            guard let name = result[i].name else { continue }
            result[i].sameNameAs = result.filter { $0.label != result[i].label && $0.name.map(TextFold.key) == TextFold.key(name) }
                .map(\.label)
        }
        return result
    }

    /// Every name seen on screen, most frequent first.
    public static func participantsSeen(_ observations: [FrameObservation]) -> [String] {
        var counts: [String: Int] = [:]
        var spelling: [String: String] = [:]
        for o in observations {
            for raw in o.analysis?.visibleParticipants ?? [] {
                let name = clean(raw)
                let key = TextFold.key(name)
                guard !key.isEmpty, key != "you" else { continue }
                counts[key, default: 0] += 1
                spelling[key] = spelling[key] ?? name
            }
        }
        return counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.compactMap { spelling[$0.key] }
    }
}
