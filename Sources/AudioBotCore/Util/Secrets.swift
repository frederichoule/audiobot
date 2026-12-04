import Foundation
import Security

public enum SecretName: String, CaseIterable, Sendable {
    case anthropic
    case assemblyai
    case gladia
    case elevenlabs

    public var environmentVariable: String {
        switch self {
        case .anthropic: "ANTHROPIC_API_KEY"
        case .assemblyai: "ASSEMBLYAI_API_KEY"
        case .gladia: "GLADIA_API_KEY"
        case .elevenlabs: "ELEVENLABS_API_KEY"
        }
    }
}

/// API keys: an environment variable wins, otherwise the login Keychain.
public enum Secrets {
    static let service = "com.audiobot.api-keys"

    public static func get(_ name: SecretName) -> String? {
        if let value = ProcessInfo.processInfo.environment[name.environmentVariable], !value.isEmpty {
            return value
        }
        return keychainValue(name)
    }

    public static func require(_ name: SecretName) throws -> String {
        guard let value = get(name) else {
            throw AudioBotError("No \(name.rawValue) API key. Run `audiobot-cli keys set \(name.rawValue)` or set \(name.environmentVariable).")
        }
        return value
    }

    /// Where a key comes from, without revealing it.
    public static func source(_ name: SecretName) -> String {
        if let value = ProcessInfo.processInfo.environment[name.environmentVariable], !value.isEmpty {
            return "environment (\(name.environmentVariable))"
        }
        return keychainValue(name) == nil ? "missing" : "Keychain"
    }

    public static func set(_ name: SecretName, value: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name.rawValue,
        ]
        let data = Data(value.utf8)
        let status = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if status == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            try checkOSStatus(SecItemAdd(add as CFDictionary, nil), "Save key to Keychain")
        } else {
            try checkOSStatus(status, "Update key in Keychain")
        }
    }

    public static func delete(_ name: SecretName) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name.rawValue,
        ]
        let status = SecItemDelete(query as CFDictionary)
        if status != errSecItemNotFound { try checkOSStatus(status, "Delete key from Keychain") }
    }

    /// Whether a key is available, without reading it: unlike `get`, this never makes macOS ask for
    /// access to the Keychain.
    public static func isSet(_ name: SecretName) -> Bool {
        if let value = ProcessInfo.processInfo.environment[name.environmentVariable], !value.isEmpty { return true }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name.rawValue,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    private static func keychainValue(_ name: SecretName) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: name.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
