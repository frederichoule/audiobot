import Foundation

/// How loud each room voice is on the mic track, when the mic was split by voice. The user usually
/// sits closest to the Mac, so their voice is usually the loudest: a hint for the speaker resolver,
/// not a rule (someone may sit closer, or the user may have turned away).
public enum RoomLoudness {
    /// Each room voice's median frame peak (dBFS) over its words. Reads the lossless .caf when
    /// there is one. Empty when the mic wasn't split.
    public static func measure(_ folder: MeetingFolder, merged: MergedTranscript) throws -> [String: Double] {
        guard merged.hasRoomVoices else { return [:] }
        let levels = try SilenceCut.peaks(of: folder.audioForCut(.mic))
        return measure(peaks: levels.peaks, frameSeconds: levels.frameSeconds, merged: merged)
    }

    /// The same, from the peak of each frame. Voices without any frame inside their words are left
    /// out.
    static func measure(peaks: [Float], frameSeconds: Double, merged: MergedTranscript) -> [String: Double] {
        var result: [String: Double] = [:]
        for label in merged.roomVoices ?? [] {
            var values: [Float] = []
            for u in merged.utterances where u.speaker == label {
                let spans = u.words.isEmpty ? [(u.start, u.end)] : u.words.map { ($0.start, $0.end) }
                for (start, end) in spans {
                    let first = max(0, Int(start / frameSeconds))
                    let last = min(peaks.count, Int((end / frameSeconds).rounded(.up)))
                    if first < last { values += peaks[first..<last] }
                }
            }
            guard !values.isEmpty else { continue }
            values.sort()
            result[label] = 20 * log10(Double(max(values[values.count / 2], 1e-6)))
        }
        return result
    }
}
