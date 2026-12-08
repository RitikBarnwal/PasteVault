import AppKit

final class HistoryManager {
    static let didChangeNotification = Notification.Name("PasteVaultHistoryDidChange")

    private let database: ClipboardDatabase
    private let settingsStore: SettingsStore

    init(database: ClipboardDatabase, settingsStore: SettingsStore) {
        self.database = database
        self.settingsStore = settingsStore
    }

    /// Returns the newly stored item, or nil if nothing new was stored
    /// (empty content, a duplicate that was moved to the top, or a failure).
    @discardableResult
    func capture(content: String, appSource: String) -> ClipboardItem? {
        let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let now = Date()

        // If the same content is already stored, move it to the top instead of
        // adding a duplicate (handles X → Y → X). Its pinned/favorite flags are kept.
        if (try? database.touchExisting(content: content, timestamp: now, appSource: appSource)) == true {
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
            return nil
        }

        let item = ClipboardItem(
            id: UUID().uuidString,
            content: content,
            timestamp: now,
            appSource: appSource,
            isPinned: false,
            isFavorite: false,
            isSensitive: false
        )
        do {
            try database.insert(item)
        } catch {
            // Encryption or Keychain failure: the item is dropped rather than
            // written to disk unencrypted.
            NSLog("PasteVault: not saving clipboard item: \(error.localizedDescription)")
            return nil
        }
        NotificationCenter.default.post(name: Self.didChangeNotification, object: item)
        return item
    }

    func recent(limit: Int? = nil, query: String? = nil) -> [ClipboardItem] {
        let itemLimit = limit ?? settingsStore.settings.maxItems
        return (try? database.recent(limit: itemLimit, query: query)) ?? []
    }

    func pinned(limit: Int = 10) -> [ClipboardItem] {
        (try? database.pinned(limit: limit)) ?? []
    }

    func favorites() -> [ClipboardItem] {
        (try? database.favorites()) ?? []
    }

    func togglePinned(_ item: ClipboardItem) {
        try? database.setFlag(id: item.id, column: "is_pinned", value: !item.isPinned)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    func toggleFavorite(_ item: ClipboardItem) {
        try? database.setFlag(id: item.id, column: "is_favorite", value: !item.isFavorite)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    func clearHistory() {
        try? database.clearUnprotected()
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    func cleanup() {
        let settings = settingsStore.settings
        let cutoff = Calendar.current.date(byAdding: .day, value: -settings.autoCleanupDays, to: Date()) ?? Date()
        try? database.cleanup(olderThan: cutoff, maxItems: settings.maxItems)
        NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
    }

    func paste(_ item: ClipboardItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.content, forType: .string)

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            let source = CGEventSource(stateID: .hidSystemState)
            let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
            let keyUp   = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
            keyDown?.flags = .maskCommand
            keyUp?.flags   = .maskCommand
            keyDown?.post(tap: .cghidEventTap)
            keyUp?.post(tap: .cghidEventTap)
        }
    }

    /// Just copies to clipboard — no Cmd+V simulation (used by menu bar)
    func copyToPasteboard(_ item: ClipboardItem) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(item.content, forType: .string)
    }
}
