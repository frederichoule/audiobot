import Foundation

/// Minimal Claude Messages API client over URLSession (there is no official Swift SDK).
public struct AnthropicClient: Sendable {
    public static let defaultModel = "claude-opus-5-5"

    public var apiKey: String
    public var model: String
    /// On a policy refusal, let the API retry on a fallback model inside the same call.
    public var useFallbacks = true
    let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!

    public init(apiKey: String, model: String = AnthropicClient.defaultModel) {
        self.apiKey = apiKey
        self.model = model
    }

    public struct Response: Decodable, Sendable {
        public let id: String
        public let model: String
        public let stopReason: String?
        public let content: [Block]
        public let usage: Usage?

        public struct Block: Decodable, Sendable {
            public let type: String
            public let text: String?
        }

        public struct Usage: Decodable, Sendable {
            public let inputTokens: Int?
            public let outputTokens: Int?
        }

        /// The text blocks joined (thinking and fallback blocks are skipped).
        public var text: String {
            content.filter { $0.type == "text" }.compactMap(\.text).joined()
        }
    }

    /// Sends a request whose answer must match `schema`, and decodes it as `T`.
    public func structured<T: Decodable>(_: T.Type, system: String, content: [[String: Any]],
                                         schema: [String: Any], effort: String,
                                         maxTokens: Int = 16_000) async throws -> (T, Response) {
        var body: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": [["role": "user", "content": content]],
            "output_config": [
                "effort": effort,
                "format": ["type": "json_schema", "schema": schema],
            ],
        ]
        if useFallbacks { body["fallbacks"] = "default" }
        let response = try await send(body)
        switch response.stopReason {
        case "refusal":
            throw AudioBotError("Claude declined this request (refusal).")
        case "max_tokens":
            throw AudioBotError("Claude's answer was cut off (max_tokens \(maxTokens)).")
        default:
            break
        }
        do {
            return (try JSONDecoder().decode(T.self, from: Data(response.text.utf8)), response)
        } catch {
            throw AudioBotError("Claude's answer did not match the schema: \(error). Answer: \(response.text.prefix(500))")
        }
    }

    public func send(_ body: [String: Any]) async throws -> Response {
        var headers = [
            "x-api-key": apiKey,
            "anthropic-version": "2026-10-21",
        ]
        if useFallbacks { headers["anthropic-beta"] = "server-side-fallback-2026-07-01" }
        let request = try HTTP.jsonRequest(endpoint, headers: headers, body: body)
        let data = try await HTTP.data(request)
        // Set AUDIOBOT_DEBUG_CLAUDE_DIR to a folder to keep every raw answer (for debugging prompts).
        if let dir = ProcessInfo.processInfo.environment["AUDIOBOT_DEBUG_CLAUDE_DIR"] {
            let stamp = Int(Date().timeIntervalSince1970 * 1000)
            try? data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("response-\(stamp).json"))
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Response.self, from: data)
    }

    public static func imageBlock(jpeg data: Data) -> [String: Any] {
        [
            "type": "image",
            "source": ["type": "base64", "media_type": "image/jpeg", "data": data.base64EncodedString()],
        ]
    }

    public static func textBlock(_ text: String) -> [String: Any] {
        ["type": "text", "text": text]
    }
}
