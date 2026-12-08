import Foundation

struct ClipboardItem: Identifiable, Hashable {
    let id: String
    var content: String
    var timestamp: Date
    var appSource: String
    var isPinned: Bool
    var isFavorite: Bool
    var isSensitive: Bool
}

struct AppSettings {
    var autoCleanupDays: Int
    var maxItems: Int
    var hotkey: String
    var theme: String
    var excludedApps: [String]

    static let defaults = AppSettings(
        autoCleanupDays: 30,
        maxItems: 500,
        hotkey: "option+command+v",
        theme: "system",
        excludedApps: ["1Password", "Bitwarden", "Keychain Access", "Passwords"]
    )
}
