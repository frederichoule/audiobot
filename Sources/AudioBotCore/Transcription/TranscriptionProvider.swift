import Foundation

public protocol TranscriptionProvider: Sendable {
    /// Short name used in file names: "elevenlabs", "assemblyai", "gladia".
    var name: String { get }

    /// Transcribes one audio file. `diarize` splits it by voice (meeting audio, or a mic shared with
    /// the room); otherwise every utterance gets the label "ME" (mic). The provider's raw answer is
    /// saved to `rawOutput`.
    func transcribe(audio: URL, track: Track, diarize: Bool, rawOutput: URL?) async throws -> Transcript
}

public struct ProviderSettings: Sendable {
    /// Language hints, main language first. Nil: each provider's default (ElevenLabs auto-detects;
    /// Gladia needs a list and uses fr, en).
    public var languages: [String]?
    /// AssemblyAI `speech_models`. Nil lets AssemblyAI pick its default model.
    public var assemblyAIModels: [String]?
    public var elevenLabsModel = "scribe_v3"
    /// ElevenLabs: guess speaker names from what people say.
    public var inferSpeakerNames = true

    public init() {}
}

public enum TranscriptionProviders {
    public static let names = ["elevenlabs", "assemblyai", "gladia"]

    public static func make(_ name: String, settings: ProviderSettings = ProviderSettings()) throws -> any TranscriptionProvider {
        switch name {
        case "assemblyai":
            return AssemblyAIProvider(apiKey: try Secrets.require(.assemblyai), speechModels: settings.assemblyAIModels)
        case "gladia":
            return GladiaProvider(apiKey: try Secrets.require(.gladia), languages: settings.languages ?? ["fr", "en"])
        case "elevenlabs":
            return ElevenLabsProvider(apiKey: try Secrets.require(.elevenlabs), model: settings.elevenLabsModel,
                                      languages: settings.languages ?? [], inferSpeakerNames: settings.inferSpeakerNames)
        default:
            throw AudioBotError("Unknown provider \(name). Use one of: \(names.joined(separator: ", "))")
        }
    }
}

enum UtteranceBuilder {
    /// Groups words into utterances, splitting at pauses longer than `maxGap` seconds.
    static func fromWords(_ words: [Word], speaker: String, maxGap: Double = 0.9) -> [Utterance] {
        var result: [Utterance] = []
        var current: [Word] = []
        func flush() {
            guard let first = current.first, let last = current.last else { return }
            let languages = current.compactMap(\.language)
            let mainLanguage = Dictionary(grouping: languages, by: { $0 }).max(by: { $0.value.count < $1.value.count })?.key
            let confidences = current.compactMap(\.confidence)
            result.append(Utterance(
                speaker: speaker, start: first.start, end: last.end,
                text: current.map(\.text).joined(separator: " "),
                language: mainLanguage,
                confidence: confidences.isEmpty ? nil : confidences.reduce(0, +) / Double(confidences.count),
                words: current))
            current = []
        }
        for word in words {
            if let last = current.last, word.start - last.end > maxGap { flush() }
            current.append(word)
        }
        flush()
        return result
    }
}
