import Foundation

/// A screenshot chosen to show who is talking during one utterance.
public struct FramePick: Codable, Sendable, Equatable {
    public var speaker: String
    public var utteranceStart: Double
    public var utteranceEnd: Double
    public var text: String
    /// The moment we wanted to see.
    public var target: Double
    public var frameOffset: Double
    public var frameFile: String
}

/// A moment where one meeting voice talks alone, to be seen on a screenshot.
public struct Moment: Sendable, Equatable {
    public var speaker: String
    public var utterance: Utterance
    /// The moment we want to see: the middle of the utterance, plus the indicator lag.
    public var target: Double
}

/// For each meeting speaker label, picks a few moments where that person talks alone, spread over
/// the meeting, and the screenshot that best shows each moment.
public struct FramePicker: Sendable {
    public var maxPerSpeaker = 6
    public var minDuration = 2.5
    /// Used when a speaker has fewer than `minClean` utterances of `minDuration`.
    public var relaxedMinDuration = 1.2
    public var minClean = 3
    /// Speaking indicators appear a little after the voice starts.
    public var indicatorLag = 0.5
    /// Overlap with someone else above this (seconds) disqualifies an utterance.
    public var maxOverlap = 0.15

    public init() {}

    /// The moments and their screenshot, with the frames of one screen. A screenshot is used once per
    /// speaker: a moment whose screenshot is already used for the same speaker is left out.
    public func pick(utterances: [Utterance], frames: [FrameRef]) -> [FramePick] {
        guard !frames.isEmpty else { return [] }
        var used = Set<String>()
        return moments(utterances: utterances).compactMap { m in
            guard let pick = pick(m, frames: frames),
                  used.insert(pick.speaker + "/" + pick.frameFile).inserted else { return nil }
            return pick
        }
    }

    /// The moment with the screenshot that best shows it among `frames` (one screen's), if any.
    public func pick(_ m: Moment, frames: [FrameRef]) -> FramePick? {
        guard let frame = Self.frame(for: m.utterance, target: m.target, lag: indicatorLag, in: frames) else { return nil }
        return FramePick(speaker: m.speaker, utteranceStart: m.utterance.start, utteranceEnd: m.utterance.end,
                         text: m.utterance.text, target: m.target, frameOffset: frame.offset,
                         frameFile: frame.url.lastPathComponent)
    }

    /// Up to `maxPerSpeaker` moments for each speaker label other than "Me" and `skipping` (room
    /// voices, never on screen), by label then time.
    public func moments(utterances: [Utterance], skipping: Set<String> = []) -> [Moment] {
        let labels = Array(Set(utterances.map(\.speaker)))
            .filter { $0 != SpeakerLabel.me && !skipping.contains($0) }.sorted()
        var moments: [Moment] = []
        for label in labels {
            let own = utterances.filter { $0.speaker == label }
            let others = utterances.filter { $0.speaker != label }
            func clean(_ min: Double) -> [Utterance] {
                own.filter { u in
                    u.duration >= min && !others.contains { $0.overlap(with: u) > maxOverlap }
                }
            }
            var candidates = clean(minDuration)
            if candidates.count < minClean {
                candidates = clean(relaxedMinDuration)
            }
            if candidates.isEmpty {
                // Last resort: the longest utterances, overlap or not.
                candidates = Array(own.sorted { $0.duration > $1.duration }.prefix(maxPerSpeaker))
                candidates.sort { $0.start < $1.start }
            }
            for u in Self.spread(candidates, count: maxPerSpeaker) {
                moments.append(Moment(speaker: label, utterance: u, target: min(u.start + u.duration / 2 + indicatorLag, u.end)))
            }
        }
        return moments
    }

    /// `count` items spread evenly across `items` (all of them if there are fewer).
    static func spread<T>(_ items: [T], count: Int) -> [T] {
        guard items.count > count, count > 0 else { return items }
        if count == 1 { return [items[items.count / 2]] }
        return (0..<count).map { i in
            items[Int((Double(i) * Double(items.count - 1) / Double(count - 1)).rounded())]
        }
    }

    /// The frame inside the utterance (after the indicator lag) closest to `target`; otherwise the
    /// newest frame before `target`, which is still what the screen showed.
    static func frame(for u: Utterance, target: Double, lag: Double, in frames: [FrameRef]) -> FrameRef? {
        let inside = frames.filter { $0.offset >= u.start + lag && $0.offset <= u.end + lag }
        if let best = inside.min(by: { abs($0.offset - target) < abs($1.offset - target) }) {
            return best
        }
        return frames.last { $0.offset <= target }
    }
}
