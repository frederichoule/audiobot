import Foundation

/// Sends one track of a meeting to a speech-to-text service: the one path the pipeline and the
/// CLI share. With `cut`, a track that has a `SilenceCut` (the mic) loses its long pauses first,
/// and the transcript's times are moved back to the recording's.
public enum TrackTranscription {
    public static func run(stt: any TranscriptionProvider, folder: MeetingFolder, track: Track, cut: Bool = true,
                           log: @Sendable (String) -> Void = { _ in }) async throws -> Transcript {
        let raw = folder.rawSTT(provider: stt.name, track: track)
        let cutFile = folder.uploadCut(provider: stt.name, track: track)
        let diarize = track == .sys
        guard cut, let settings = SilenceCut.forTrack(track) else {
            try? FileManager.default.removeItem(at: cutFile)
            return try await stt.transcribe(audio: folder.audioForUpload(track), track: track, diarize: diarize,
                                            rawOutput: raw)
        }

        let temp = FileManager.default.temporaryDirectory
            .appendingPathComponent("audiobot-upload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let condensed = temp.appendingPathComponent("\(track.rawValue).m4a")
        let map = try settings.condense(input: folder.audioForCut(track), output: condensed)
        log("[\(track.rawValue)] sending \(TimeFormat.hms(map.sentDuration)) of \(TimeFormat.hms(map.originalDuration))"
            + String(format: " (%.0f%% cut)", 100 * (1 - map.sentDuration / max(map.originalDuration, 1))))

        guard map.sentDuration >= settings.minSound else {
            log("[\(track.rawValue)] no sound left to send")
            try? FileManager.default.removeItem(at: raw)
            try? FileManager.default.removeItem(at: cutFile)
            return Transcript(provider: stt.name, track: track.rawValue, languages: [], audioDuration: map.originalDuration,
                              utterances: [], sentDuration: 0)
        }
        let transcript = try await stt.transcribe(audio: condensed, track: track, diarize: diarize, rawOutput: raw)
        try JSONFiles.write(map, to: cutFile)
        return transcript.remapped(map)
    }
}
