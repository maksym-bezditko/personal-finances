import Foundation
import Security

/// Minimal Keychain wrapper for secrets such as the Monobank token.
enum KeychainStore {
    enum Key: String {
        case monobankToken = "monobank.token"
        case anthropicKey = "anthropic.apiKey"
    }

    private static let service = Bundle.main.bundleIdentifier ?? "PersonalFinances"

    private static func query(_ key: Key) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
    }

    @discardableResult
    static func set(_ value: String, for key: Key) -> Bool {
        delete(key)
        var attributes = query(key)
        attributes[kSecValueData as String] = Data(value.utf8)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let saved = SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
        secretsChanged()
        return saved
    }

    /// Secrets are synced to the account's private cloud area, like the rest of the data.
    private static func secretsChanged() {
        Task { @MainActor in SyncService.shared.pushSoon() }
    }

    static func get(_ key: Key) -> String? {
        var q = query(key)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(_ key: Key) {
        if SecItemDelete(query(key) as CFDictionary) == errSecSuccess { secretsChanged() }
    }
}
