// Keychain storage for the server's bearer token: AfterFirstUnlockThisDeviceOnly. Besides the
// pairing, only the app's appearance (light, dark or the system's) is shared, so the share
// sheet can wear it.

import Foundation
import Security

enum Keychain {
    private static let service = "\(Brand.appID).brain"
    /// The group the Share extension can read (keychain-access-groups in both targets).
    static let sharedGroup = Brand.keychainGroup
    static let hostAccount = "brain.host"

    /// Copies the pairing into the shared group, leaving the app's own entry as it was.
    /// Idempotent; run at pairing and at launch.
    static func shareWithExtensions(token: String, host: String) {
        for (account, value) in [("brain.token", token), (hostAccount, host)]
        where load(account: account, group: sharedGroup) != value {
            store(value, account: account, group: sharedGroup)
        }
    }

    static let appearanceAccount = "look.appearance"

    /// The appearance for the share sheet, which can't read the app's settings.
    static func shareLook(appearance: String) {
        guard load(account: appearanceAccount, group: sharedGroup) != appearance else { return }
        store(appearance, account: appearanceAccount, group: sharedGroup)
    }

    static func store(_ value: String, account: String, group: String? = nil) {
        let data = Data(value.utf8)
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] =
            kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func load(account: String, group: String? = nil) -> String? {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        if let group { query[kSecAttrAccessGroup as String] = group }
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data
        else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func delete(account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
