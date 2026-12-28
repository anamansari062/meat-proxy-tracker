import Foundation
import Security

/// Stores the user's own Anthropic API key locally on this Mac. Never written to history.json or sent to Meatcheck.
public protocol APIKeyStore: Sendable {
    func load() -> String?
    func save(_ key: String) throws
    func delete() throws
}

public enum APIKeyError: LocalizedError, Equatable {
    case empty
    case invalidFormat
    case storageFailure(Int32)

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "Paste your Anthropic API key first."
        case .invalidFormat:
            return "That doesn't look like a Claude API key (expected a key starting with sk-ant-)."
        case .storageFailure(let status):
            return "Couldn't access macOS Keychain (error \(status))."
        }
    }
}

public enum AnthropicAPIKey {
    public static func normalize(_ raw: String) throws -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw APIKeyError.empty }
        guard trimmed.hasPrefix("sk-ant-"),
              trimmed.count >= 20,
              trimmed.count <= 256,
              trimmed.unicodeScalars.allSatisfy({ $0.value > 0x20 && $0.value < 0x7F }) else {
            throw APIKeyError.invalidFormat
        }
        return trimmed
    }

    /// Masked hint for display in Settings (never exposes the full key).
    public static func mask(_ key: String) -> String {
        let suffix = key.suffix(4)
        return "sk-ant-…\(suffix)"
    }
}

/// Encrypted local storage in the macOS login Keychain, restricted to this Mac.
public struct KeychainAPIKeyStore: APIKeyStore {
    private let service: String
    private let account: String

    public init(service: String = "local.meatcheck.widget", account: String = "anthropic-api-key") {
        self.service = service
        self.account = account
    }

    private var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    public func load() -> String? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8), !key.isEmpty else {
            return nil
        }
        return key
    }

    public func save(_ key: String) throws {
        let normalized = try AnthropicAPIKey.normalize(key)
        let data = Data(normalized.utf8)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            addQuery[kSecAttrLabel as String] = "Meatcheck Claude API Key"
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw APIKeyError.storageFailure(addStatus) }
            return
        }
        throw APIKeyError.storageFailure(updateStatus)
    }

    public func delete() throws {
        let status = SecItemDelete(baseQuery as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw APIKeyError.storageFailure(status)
        }
    }
}

/// In-memory key store for unit tests and isolated fixture runs (never touches the user's Keychain).
public final class MemoryAPIKeyStore: APIKeyStore, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: String?

    public init(initialKey: String? = nil) {
        self.stored = initialKey
    }

    public func load() -> String? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    public func save(_ key: String) throws {
        let normalized = try AnthropicAPIKey.normalize(key)
        lock.lock(); defer { lock.unlock() }
        stored = normalized
    }

    public func delete() throws {
        lock.lock(); defer { lock.unlock() }
        stored = nil
    }
}
