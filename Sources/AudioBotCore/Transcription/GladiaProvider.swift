import Foundation

/// Gladia pre-recorded transcription (v2): upload, create a job, poll until done.
/// Docs: https://docs.gladia.io (times in the answer are seconds).
public struct GladiaProvider: TranscriptionProvider {
    public let name = "gladia"
    let apiKey: String
    let languages: [String]
    /// solaria-1 supports code switching; solaria-3 takes one language only.
    let model = "solaria-1"
    let base = URL(string: "https://api.gladia.io")!
    var pollInterval: Duration = .seconds(3)

    public init(apiKey: String, languages: [String] = ["fr", "en"]) {
        self.apiKey = apiKey
        self.languages = languages
    }

    public func transcribe(audio: URL, track: Track, diarize: Bool, rawOutput: URL?) async throws -> Transcript {
        let audioURL = try await upload(audio)

        var body: [String: Any] = [
            "audio_url": audioURL,
            "model": model,
            "language_config": ["languages": languages, "code_switching": languages.count > 1],
        ]
        if diarize {
            body["diarization"] = true
            body["diarization_config"] = ["max_speakers": 12]
        }
        let create = try HTTP.jsonRequest(base.appendingPathComponent("v2/pre-recorded"),
                                          headers: ["x-gladia-key": apiKey], body: body)
        let created = try HTTP.jsonObject(try await HTTP.data(create))
        guard let id = created["id"] as? String else {
            throw AudioBotError("Gladia did not return a job id: \(created)")
        }

        let poll = try HTTP.jsonRequest(base.appendingPathComponent("v2/pre-recorded/\(id)"), method: "GET",
                                        headers: ["x-gladia-key": apiKey], body: nil)
        while true {
            let data = try await HTTP.data(poll)
            let object = try HTTP.jsonObject(data)
            switch object["status"] as? String ?? "?" {
            case "done":
                if let rawOutput { try data.write(to: rawOutput, options: .atomic) }
                return try Self.parse(data, track: track, diarize: diarize)
            case "error":
                throw AudioBotError("Gladia job \(id) failed: code \(object["error_code"] ?? "?")")
            default:
                try await Task.sleep(for: pollInterval)
            }
        }
    }

    private func upload(_ file: URL) async throws -> String {
        let (body, boundary) = try HTTP.multipart(fileURL: file, field: "audio",
                                                  contentType: HTTP.audioContentType(file))
        var request = URLRequest(url: base.appendingPathComponent("v2/upload"))
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "x-gladia-key")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "content-type")
        request.httpBody = body
        let answer = try HTTP.jsonObject(try await HTTP.data(request))
        guard let url = answer["audio_url"] as? String else {
            throw AudioBotError("Gladia upload returned no audio_url: \(answer)")
        }
        return url
    }

    // MARK: - Parsing

    struct Response: Decodable {
        let file: File?
        let result: Result?

        struct File: Decodable { let audioDuration: Double? }
        struct Result: Decodable { let transcription: Transcription? }
        struct Transcription: Decodable {
            let languages: [String]?
            let utterances: [RUtterance]?
        }
    }

    struct RUtterance: Decodable {
        let start: Double
        let end: Double
        let text: String
        let language: String?
        let speaker: Int?
        let confidence: Double?
        let words: [RWord]?
    }

    struct RWord: Decodable {
        let word: String
        let start: Double
        let end: Double
        let confidence: Double?
    }

    static func parse(_ data: Data, track: Track, diarize: Bool) throws -> Transcript {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(Response.self, from: data)
        let raw = response.result?.transcription?.utterances ?? []
        let utterances = raw.map { u in
            let speaker = diarize ? SpeakerLabel.letter(u.speaker ?? 0) : SpeakerLabel.me
            let words = (u.words ?? []).map {
                Word(text: $0.word.trimmingCharacters(in: .whitespaces), start: $0.start, end: $0.end,
                     confidence: $0.confidence, language: u.language)
            }
            return Utterance(speaker: speaker, start: u.start, end: u.end,
                             text: u.text.trimmingCharacters(in: .whitespacesAndNewlines),
                             language: u.language, confidence: u.confidence, words: words)
        }
        return Transcript(provider: "gladia", track: track.rawValue,
                          languages: response.result?.transcription?.languages ?? [],
                          audioDuration: response.file?.audioDuration, utterances: utterances)
    }
}
