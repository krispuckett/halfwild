// The app's name and ids, read from Info.plist, which Brand.xcconfig fills in at build time.
// Change them in Brand.xcconfig, never here. Every target that shows the name or reads the
// shared Keychain compiles this file.

import Foundation

enum Brand {
    /// The agent's name, as it appears on the Home Screen and in the app.
    nonisolated static let name = value("BrandName", or: "Agent")
    /// The pairing link's scheme: <scheme>://pair?host=...&code=...
    nonisolated static let scheme = value("BrandScheme", or: "agent")
    /// The app's bundle id. Widget kinds, logs and queues start with it.
    nonisolated static let appID = value("BrandAppID", or: "com.example.agent")
    /// The Keychain group the app shares with its extensions.
    nonisolated static let keychainGroup = value("BrandKeychainGroup", or: appID + ".shared")
    /// The App Group the app shares with its widgets and share sheet, used only for the world's
    /// stills in the island (WorldStill). Without it the island shows a plain sky.
    nonisolated static let appGroup = value("BrandAppGroup", or: "group." + appID)
    /// Built with push (BRAND_PUSH): off, the app never asks for notifications or registers
    /// with APNs, and the turn's Live Activity updates only while the app is open.
    nonisolated static let push = value("BrandPush", or: "YES").uppercased() != "NO"
    /// The app's own Keychain group: the shared one without its ".shared".
    nonisolated static let appKeychainGroup = keychainGroup.hasSuffix(".shared")
        ? String(keychainGroup.dropLast(".shared".count)) : keychainGroup

    private nonisolated static func value(_ key: String, or fallback: String) -> String {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !raw.isEmpty, !raw.contains("$(") else { return fallback }
        return raw
    }
}
