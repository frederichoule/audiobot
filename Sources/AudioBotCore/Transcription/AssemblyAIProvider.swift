import Foundation

/// AssemblyAI pre-recorded transcription: upload, create a job, poll until done.
/// Docs: https://www.assemblyai.com/docs (times in the answer are milliseconds).
public struct AssemblyAIProvider: TranscriptionProvider {
    public let name = "assemblyai"
    let apiKey: String
    /// Value for `speech_models`. Nil lets AssemblyAI pick its default model.
    let speechModels: [String]?
    let base = URL(string: "https://api.assemblyai.com")!
    var pollInterval: Duration = .seconds(3)

    public init(apiKey: String, speechModels: [String]? = nil) {
        self.apiKey = apiKey
        self.speechModels = speechModels
    }

    public func transcribe(audio: URL, track: Track, diarize: Bool, rawOutput: URL?) async throws -> Transcript {
        let uploadURL = try await upload(audio)

        var body: [String: Any] = [
            "audio_url": uploadURL,
            "language_detection": true,
        ]
        if let speechModels { body["speech_models"] = speechModels }
        if diarize {
            body["speaker_labels"] = true
            body["speaker_options"] = ["max_speakers_expected": 12]
        }
        let create = try HTTP.jsonRequest(base.appendingPathComponent("v2/transcript"),
                                          headers: ["authorization": apiKey], body: body)
        let created = try HTTP.jsonObject(try await HTTP.data(create))
        guard let id = created["id"] as? String else {
            throw AudioBotError("AssemblyAI did not return a transcript id: \(created)")
        }

        let poll = try HTTP.jsonRequest(base.appendingPathComponent("v2/transcript/\(id)"), method: "GET",
                                        headers: ["authorization": apiKey], body: nil)
        while true {
            let data = try await HTTP.data(poll)
            let status = (try HTTP.jsonObject(data))["status"] as? String ?? "?"
            switch status {
            case "completed":
                if let rawOutput { try data.write(to: rawOutput, options: .atomic) }
                return try Self.parse(data, track: track, diarize: diarize)
            case "error":
                let message = (try? HTTP.jsonObject(data))?["error"] as? String ?? "unknown error"
                throw AudioBotError("AssemblyAI transcript \(id) failed: \(message)")
            default:
                try await Task.sleep(for: pollInterval)
            }
        }
    }

    private func upload(_ file: URL) async throws -> String {
        var request = URLRequest(url: base.appendingPathComponent("v2/upload"))
        request.httpMethod = "POST"
        request.setValue(apiKey, forHTTPHeaderField: "authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "content-type")
        request.httpBody = try Data(contentsOf: file)
        let answer = try HTTP.jsonObject(try await HTTP.data(request))
        guard let url = answer["upload_url"] as? String else {
            throw AudioBotError("AssemblyAI upload returned no upload_url: \(answer)")
        }
        return url
    }

    // MARK: - Parsing

    struct Response: Decodable {
        let languageCode: String?
        let audioDuration: Double?
        let words: [RWord]?
        let utterances: [RUtterance]?
    }

    struct RWord: Decodable {
        let text: String
        let start: Double
        let end: Double
        let confidence: Double?
        let speaker: String?
        let languageCode: String?
    }

    struct RUtterance: Decodable {
        let speaker: String
        let text: String
        let start: Double
        let end: Double
        let confidence: Double?
        let languageCode: String?
        let words: [RWord]
    }

    static func parse(_ data: Data, track: Track, diarize: Bool) throws -> Transcript {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let response = try decoder.decode(Response.self, from: data)
        func word(_ w: RWord) -> Word {
            Word(text: w.text, start: w.start / 1000, end: w.end / 1000, confidence: w.confidence,
                 language: w.languageCode)
        }
        let utterances: [Utterance]
        if diarize, let raw = response.utterances {
            utterances = raw.map { u in
                Utterance(speaker: u.speaker, start: u.start / 1000, end: u.end / 1000, text: u.text,
                          language: u.languageCode, confidence: u.confidence, words: u.words.map(word))
            }
        } else {
            utterances = UtteranceBuilder.fromWords((response.words ?? []).map(word), speaker: SpeakerLabel.me)
        }
        return Transcript(provider: "assemblyai", track: track.rawValue,
                          languages: response.languageCode.map { [$0] } ?? [],
                          audioDuration: response.audioDuration, utterances: utterances)
    }
}
