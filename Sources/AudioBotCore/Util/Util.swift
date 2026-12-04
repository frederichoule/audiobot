import AVFoundation
import Darwin
import Foundation

/// One clock for every capture: mach host time, as used by Core Audio, AVAudioEngine and ScreenCaptureKit.
public enum HostClock {
    public static func now() -> UInt64 { mach_absolute_time() }
    public static func seconds(_ hostTime: UInt64) -> Double { AVAudioTime.seconds(forHostTime: hostTime) }
    public static func nowSeconds() -> Double { seconds(now()) }
}

public struct AudioBotError: Error, CustomStringConvertible, LocalizedError {
    public let description: String
    public init(_ description: String) { self.description = description }
    public var errorDescription: String? { description }
}

func checkOSStatus(_ status: OSStatus, _ what: String) throws {
    guard status == noErr else {
        throw AudioBotError("\(what) failed (OSStatus \(status)\(fourCC(status)))")
    }
}

private func fourCC(_ status: OSStatus) -> String {
    let n = UInt32(bitPattern: status)
    let bytes = [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
    guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return "" }
    return " '" + String(decoding: bytes, as: UTF8.self) + "'"
}

public enum Log {
    public static func info(_ message: String) {
        FileHandle.standardError.write(Data((message + "\n").utf8))
    }

    public static func warn(_ message: String) {
        info("warning: " + message)
    }
}

public enum JSONFiles {
    public static func encoder() -> JSONEncoder {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .iso8601
        return e
    }

    public static func decoder() -> JSONDecoder {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .iso8601
        return d
    }

    public static func write<T: Encodable>(_ value: T, to url: URL) throws {
        try encoder().encode(value).write(to: url, options: .atomic)
    }

    public static func read<T: Decodable>(_ type: T.Type, from url: URL) throws -> T {
        try decoder().decode(T.self, from: Data(contentsOf: url))
    }
}

/// A flag that can be set only once, from any thread.
public final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    public init() {}

    /// Returns true the first time it is called, false afterwards.
    public func set() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}

public enum TimeFormat {
    /// 754.2 -> "00:12:34"
    public static func hms(_ seconds: Double) -> String {
        let s = max(0, Int(seconds.rounded(.down)))
        return String(format: "%02d:%02d:%02d", s / 3600, (s / 60) % 60, s % 60)
    }
}

public enum TextFold {
    /// Lowercased, accents removed, only letters and digits kept as tokens.
    public static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        return folded
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    public static func key(_ text: String) -> String {
        tokens(text).joined(separator: " ")
    }

    public static func slug(_ text: String) -> String {
        tokens(text).joined(separator: "-")
    }
}
