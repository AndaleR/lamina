import Foundation
import Security

/// Speichert den Drucker-Zugangscode im Schlüsselbund (nicht in den Einstellungen).
enum Keychain {
    private static let service = "com.andreasrinnerer.lamina.printer"
    /// Früherer Dienstname (Projekt hieß intern anders); wird beim Laden einmalig übernommen.
    private static let legacyService = "de.generation-i.schichtwerk.printer"

    static func load(_ account: String) -> String? {
        if let v = read(account, service: service) { return v }
        if let old = read(account, service: legacyService) {
            save(old, for: account)
            return old
        }
        return nil
    }

    private static func read(_ account: String, service: String) -> String? {
        let q: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func save(_ value: String, for account: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}
