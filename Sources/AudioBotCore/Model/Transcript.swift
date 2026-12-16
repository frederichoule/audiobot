import Foundation

/// One transcribed word. Times are seconds from the start of the recording.
public struct Word: Codable, Sendable, Equatable {
    public var text: String
    public var start: Double
    public var end: Double
    public var confidence: Double?
    public var language: String?

    public init(text: String, start: Double, end: Double, confidence: Double? = nil, language: String? = nil) {
        self.text = text
        self.start = start
        self.end = end
        self.confidence = confidence
        self.language = language
    }
}

/// A run of speech by one speaker label. Labels are "ME" for the mic track and "A", "B", ... for the meeting audio
/// (and for the mic track's voices when it was split by voice).
public struct Utterance: Codable, Sendable, Equatable {
    public var speaker: String
    public var start: Double
    public var end: Double
    public var text: String
    public var language: String?
    public var confidence: Double?
    public var words: [Word]

    public init(speaker: String, start: Double, end: Double, text: String, language: String? = nil,
                confidence: Double? = nil, words: [Word] = []) {
        self.speaker = speaker
        self.start = start
        self.end = end
        self.text = text
        self.language = language
        self.confidence = confidence
        self.words = words
    }

    public var duration: Double { end - start }

    public func overlap(with other: Utterance) -> Double {
        max(0, min(end, other.end) - max(start, other.start))
    }
}

/// A provider's transcript of one track, in the app's own shape.
public struct Transcript: Codable, Sendable {
    public var provider: String
    public var track: String
    public var languages: [String]
    public var audioDuration: Double?
    public var utterances: [Utterance]
    /// Names the provider guessed from the conversation itself, by speaker label (ElevenLabs only).
    public var inferredNames: [String: String]?
    /// Seconds of audio actually sent (and billed) after the silence cut. Nil: the whole track.
    public var sentDuration: Double?
    /// Whether the track was split by voice (A, B, ...) or kept as one ("ME"). Nil in older files:
    /// see `isSplitByVoice`.
    public var splitByVoice: Bool?

    public init(provider: String, track: String, languages: [String], audioDuration: Double?, utterances: [Utterance],
                inferredNames: [String: String]? = nil, sentDuration: Double? = nil, splitByVoice: Bool? = nil) {
        self.provider = provider
        self.track = track
        self.languages = languages
        self.audioDuration = audioDuration
        self.utterances = utterances
        self.inferredNames = inferredNames
        self.sentDuration = sentDuration
        self.splitByVoice = splitByVoice
    }

    public var speakers: [String] {
        Array(Set(utterances.map(\.speaker))).sorted()
    }

    /// Whether the track was split by voice. Older files didn't say: only the meeting track was.
    public var isSplitByVoice: Bool {
        splitByVoice ?? (track == Track.sys.rawValue)
    }

    /// `isSplitByVoice` of the transcript saved at `url`, without building its words. Nil when
    /// there is none.
    public static func isSplitByVoice(at url: URL) -> Bool? {
        struct Header: Decodable {
            var track: String
            var splitByVoice: Bool?
        }
        guard let header = try? JSONFiles.read(Header.self, from: url) else { return nil }
        return header.splitByVoice ?? (header.track == Track.sys.rawValue)
    }
}

public enum SpeakerLabel {
    public static let me = "ME"

    /// 0 -> "A", 1 -> "B", ... 25 -> "Z", 26 -> "S26".
    public static func letter(_ index: Int) -> String {
        guard (0..<26).contains(index) else { return "S\(index)" }
        return String(UnicodeScalar(UInt8(65 + index)))
    }

    /// The reverse of `letter`: "A" -> 0, "S26" -> 26. Nil for "ME" and anything else.
    public static func index(_ label: String) -> Int? {
        if label.count == 1, let scalar = label.unicodeScalars.first, ("A"..."Z").contains(scalar) {
            return Int(scalar.value) - 65
        }
        guard label.hasPrefix("S"), let n = Int(label.dropFirst()), n >= 26 else { return nil }
        return n
    }

    /// Labels in letter order ("B" before "S26"); others last, by name.
    public static func sorted<S: Sequence>(_ labels: S) -> [String] where S.Element == String {
        labels.sorted { (index($0) ?? .max, $0) < (index($1) ?? .max, $1) }
    }
}

public enum Track: String, Codable, Sendable, CaseIterable {
    case mic
    case sys
}
