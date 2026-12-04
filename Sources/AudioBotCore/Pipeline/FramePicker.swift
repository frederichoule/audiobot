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

    public func pick(utterances: [Utterance], frames: [FrameRef]) -> [FramePick] {
        guard !frames.isEmpty else { return [] }
        let labels = Array(Set(utterances.map(\.speaker))).filter { $0 != SpeakerLabel.me }.sorted()
        var picks: [FramePick] = []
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
            var usedFrames = Set<String>()
            for u in Self.spread(candidates, count: maxPerSpeaker) {
                let target = min(u.start + u.duration / 2 + indicatorLag, u.end)
                guard let frame = Self.frame(for: u, target: target, lag: indicatorLag, in: frames),
                      usedFrames.insert(frame.url.lastPathComponent).inserted else { continue }
                picks.append(FramePick(speaker: label, utteranceStart: u.start, utteranceEnd: u.end, text: u.text,
                                       target: target, frameOffset: frame.offset, frameFile: frame.url.lastPathComponent))
            }
        }
        return picks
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
