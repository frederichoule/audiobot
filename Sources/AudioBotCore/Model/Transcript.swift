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

/// A run of speech by one speaker label. Labels are "ME" for the mic track and "A", "B", ... for the meeting audio.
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

    public init(provider: String, track: String, languages: [String], audioDuration: Double?, utterances: [Utterance],
                inferredNames: [String: String]? = nil, sentDuration: Double? = nil) {
        self.provider = provider
        self.track = track
        self.languages = languages
        self.audioDuration = audioDuration
        self.utterances = utterances
        self.inferredNames = inferredNames
        self.sentDuration = sentDuration
    }

    public var speakers: [String] {
        Array(Set(utterances.map(\.speaker))).sorted()
    }
}

public enum SpeakerLabel {
    public static let me = "ME"

    /// 0 -> "A", 1 -> "B", ... 25 -> "Z", 26 -> "S26".
    public static func letter(_ index: Int) -> String {
        guard (0..<26).contains(index) else { return "S\(index)" }
        return String(UnicodeScalar(UInt8(65 + index)))
    }
}

public enum Track: String, Codable, Sendable, CaseIterable {
    case mic
    case sys
}
