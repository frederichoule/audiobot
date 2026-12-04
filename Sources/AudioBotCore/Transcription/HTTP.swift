import Foundation

public struct HTTPError: Error, CustomStringConvertible, LocalizedError {
    public let status: Int
    public let url: String
    public let body: String
    public var description: String { "HTTP \(status) from \(url): \(body.prefix(800))" }
    public var errorDescription: String? { description }

    var isRetryable: Bool { status == 408 || status == 409 || status == 429 || status >= 500 }
}

enum HTTP {
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 600
        config.timeoutIntervalForResource = 3600
        return URLSession(configuration: config)
    }()

    /// Sends a request and returns the body. Non-2xx answers throw HTTPError.
    /// 408/409/429/5xx and network errors are retried with backoff.
    static func data(_ request: URLRequest, retries: Int = 3) async throws -> Data {
        var attempt = 0
        while true {
            do {
                let (data, response) = try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                guard (200..<300).contains(status) else {
                    throw HTTPError(status: status, url: request.url?.absoluteString ?? "?",
                                    body: String(decoding: data, as: UTF8.self))
                }
                return data
            } catch let error as HTTPError where error.isRetryable && attempt < retries {
                attempt += 1
                try await Task.sleep(for: .seconds(pow(2, Double(attempt))))
            } catch let error as URLError where attempt < retries && error.code != .cancelled {
                attempt += 1
                try await Task.sleep(for: .seconds(pow(2, Double(attempt))))
            }
        }
    }

    static func jsonRequest(_ url: URL, method: String = "POST", headers: [String: String], body: Any?) throws -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "content-type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    static func jsonObject(_ data: Data) throws -> [String: Any] {
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw AudioBotError("Expected a JSON object, got: \(String(decoding: data.prefix(300), as: UTF8.self))")
        }
        return object
    }

    /// A multipart/form-data body with one file field and optional text fields (a name may repeat).
    static func multipart(fileURL: URL, field: String, contentType: String,
                          fields: [(String, String)] = []) throws -> (body: Data, boundary: String) {
        let boundary = "audiobot-\(UUID().uuidString)"
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\n".utf8))
            body.append(Data("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n".utf8))
            body.append(Data("\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(field)\"; filename=\"\(fileURL.lastPathComponent)\"\r\n".utf8))
        body.append(Data("Content-Type: \(contentType)\r\n\r\n".utf8))
        body.append(try Data(contentsOf: fileURL))
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return (body, boundary)
    }

    static func audioContentType(_ url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "m4a", "mp4": "audio/mp4"
        case "caf": "audio/x-caf"
        case "wav": "audio/wav"
        case "mp3": "audio/mpeg"
        default: "application/octet-stream"
        }
    }
}
