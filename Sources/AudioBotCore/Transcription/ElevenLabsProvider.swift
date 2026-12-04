import Foundation

/// ElevenLabs Scribe speech-to-text. One synchronous multipart request; the answer is a flat list
/// of words (times in seconds) with a speaker_id on each.
/// Docs: https://elevenlabs.io/docs/api-reference/speech-to-text/convert
public struct ElevenLabsProvider: TranscriptionProvider {
    public let name = "elevenlabs"
    let apiKey: String
    /// scribe_v3 is the newest batch model and the only one that takes secondary_language_codes.
    let model: String
    /// Empty: auto-detect (the default). Otherwise the first is the main language and the rest are
    /// the other languages expected, e.g. ["fr", "en"].
    let languages: [String]
    /// Ask Scribe to guess speaker names from the conversation ("Thanks, Marie").
    let inferSpeakerNames: Bool
    let endpoint = URL(string: "https://api.elevenlabs.io/v1/speech-to-text")!

    public init(apiKey: String, model: String = "scribe_v3", languages: [String] = [],
                inferSpeakerNames: Bool = true) {
        self.apiKey = apiKey
        self.model = model
        self.languages = languages
        self.inferSpeakerNames = inferSpeakerNames
    }

    public func transcribe(audio: URL, track: Track, diarize: Bool, rawOutput: URL?) async throws -> Transcript {
        let fields = Self.formFields(model: model, languages: languages, diarize: diarize,
                                     inferSpeakerNames: inferSpeakerNames)
        let (body, boundary) = try HTTP.multipart(fileURL: audio, field: "file",
                                                  contentType: HTTP.audioContentType(audio), fields: fields)
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "content-type")
        request.httpBody = body
        let data = try await HTTP.data(request)
        if let rawOutput { try data.write(to: rawOutput, options: .atomic) }
        return try Self.parse(data, track: track, diarize: diarize)
    }

    /// The multipart text fields of the request.
    ///
    /// Language hints follow ElevenLabs' guide (batch/number-and-language-options): `language_code` is
    /// the main language, and `secondary_language_codes` is repeated once per other language. Two
    /// traps, both checked against the API on 2026-12-03:
    /// - `secondary_language_codes` without `language_code` makes the API answer 500
    ///   (service_unavailable), every time. So secondary codes are only sent with a main language.
    /// - A JSON array in one field (`["fr","en"]`) answers 200 but is ignored: the guide says it isn't
    ///   accepted, and unknown codes are skipped without an error.
    /// On a synthetic bilingual meeting, the hints made no difference beyond run-to-run noise
    /// (11.5-13.5% word errors either way), so the default is auto-detect.
    static func formFields(model: String, languages: [String], diarize: Bool,
                           inferSpeakerNames: Bool) -> [(String, String)] {
        var fields: [(String, String)] = [
            ("model_id", model),
            ("timestamps_granularity", "word"),
            ("tag_audio_events", "false"),
            ("diarize", diarize ? "true" : "false"),
        ]
        if let main = languages.first {
            fields.append(("language_code", main))
            if model == "scribe_v3" {
                fields += languages.dropFirst().map { ("secondary_language_codes", $0) }
            }
        }
        if diarize && inferSpeakerNames {
            fields.append(("infer_speaker_names", "true"))
        }
        return fields
    }

    // MARK: - Parsing

    struct Response: Decodable {
        let languageCode: String?
        let audioDurationSecs: Double?
        let words: [RWord]
        let speakerNames: [String: String]?
    }

    struct RWord: Decodable {
        let text: String
        let type: String
        let start: Double?
        let end: Double?
        let speakerId: String?
        let logprob: Double?
    }

    static func parse(_ data: Data, track: Track, diarize: Bool) throws -> Transcript {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(Response.self, from: data)
        let language = response.languageCode.map(isoTwoLetter)

        // speaker_0 -> A, speaker_1 -> B, ... (order of first appearance if the id has no number).
        var labels: [String: String] = [:]
        func label(_ id: String?) -> String {
            guard diarize, let id else { return SpeakerLabel.me }
            if let existing = labels[id] { return existing }
            let number = Int(id.split(separator: "_").last ?? "") ?? labels.count
            let new = SpeakerLabel.letter(number)
            labels[id] = new
            return new
        }

        // Group words into utterances: a new one on a speaker change or a pause over 0.9 s.
        var utterances: [Utterance] = []
        var current: [Word] = []
        var currentSpeaker = ""
        func flush() {
            guard !current.isEmpty else { return }
            var u = UtteranceBuilder.fromWords(current, speaker: currentSpeaker, maxGap: .infinity)[0]
            u.language = language
            utterances.append(u)
            current = []
        }
        for w in response.words where w.type == "word" {
            guard let start = w.start, let end = w.end else { continue }
            let speaker = label(w.speakerId)
            if speaker != currentSpeaker || (current.last.map { start - $0.end > 0.9 } ?? false) {
                flush()
                currentSpeaker = speaker
            }
            current.append(Word(text: w.text.trimmingCharacters(in: .whitespaces), start: start, end: end,
                                confidence: w.logprob.map { exp($0) }, language: language))
        }
        flush()

        var names: [String: String]?
        if let raw = response.speakerNames, !raw.isEmpty {
            names = Dictionary(raw.compactMap { id, name in
                name.isEmpty ? nil : (label(id), name)
            }, uniquingKeysWith: { a, _ in a })
        }
        return Transcript(provider: "elevenlabs", track: track.rawValue, languages: language.map { [$0] } ?? [],
                          audioDuration: response.audioDurationSecs, utterances: utterances, inferredNames: names)
    }

    /// "fra" -> "fr", "eng" -> "en"; other codes pass through.
    static func isoTwoLetter(_ code: String) -> String {
        ["fra": "fr", "eng": "en", "spa": "es", "deu": "de", "ita": "it", "por": "pt"][code] ?? code
    }
}
