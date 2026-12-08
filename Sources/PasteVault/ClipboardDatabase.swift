import Foundation
import SQLite3

enum PasteVaultError: LocalizedError {
    case databaseOpenFailed(String)
    case databasePrepareFailed(String)
    case databaseStepFailed(String)

    var errorDescription: String? {
        switch self {
        case .databaseOpenFailed(let message): "Database open failed: \(message)"
        case .databasePrepareFailed(let message): "Database prepare failed: \(message)"
        case .databaseStepFailed(let message): "Database step failed: \(message)"
        }
    }
}

final class ClipboardDatabase {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "pastevault.database")
    /// AES-256-GCM encryption layer — key lives in Keychain.
    let encryption = DatabaseEncryption()

    var databaseURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return appSupport.appendingPathComponent("PasteVault", isDirectory: true).appendingPathComponent("pastevault.sqlite3")
    }

    func open() throws {
        try FileManager.default.createDirectory(
            at: databaseURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if sqlite3_open(databaseURL.path, &db) != SQLITE_OK {
            throw PasteVaultError.databaseOpenFailed(lastError)
        }
        try execute("PRAGMA journal_mode=WAL;")
        try execute("PRAGMA foreign_keys=ON;")
    }

    func close() {
        if db != nil {
            sqlite3_close(db)
            db = nil
        }
    }

    func resetCorruptStore() throws {
        close()
        let directory = databaseURL.deletingLastPathComponent()
        let timestamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let backupDirectory = directory.appendingPathComponent("Corrupt Backup \(timestamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)

        let sidecars = [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal"),
            URL(fileURLWithPath: databaseURL.path + "-shm")
        ]
        for url in sidecars where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.moveItem(at: url, to: backupDirectory.appendingPathComponent(url.lastPathComponent))
        }

        try open()
        try migrate()
    }

    func migrate() throws {
        try execute("""
        CREATE TABLE IF NOT EXISTS clipboard_items (
            id TEXT PRIMARY KEY,
            content TEXT NOT NULL,
            timestamp REAL NOT NULL,
            app_source TEXT NOT NULL,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            is_sensitive INTEGER NOT NULL DEFAULT 0,
            sync_status TEXT NOT NULL DEFAULT 'pending'  -- unused (sync was removed); kept so existing databases still open
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS settings (
            key TEXT PRIMARY KEY,
            value TEXT NOT NULL
        );
        """)
        try execute("CREATE INDEX IF NOT EXISTS idx_clipboard_items_timestamp ON clipboard_items(timestamp DESC);")
        try execute("CREATE INDEX IF NOT EXISTS idx_clipboard_items_flags ON clipboard_items(is_pinned, is_favorite);")
        // Content is stored encrypted, so an FTS index over it can never match
        // a search. Remove the index and its triggers from older databases;
        // search now runs over decrypted rows in memory (see `search`).
        try execute("""
        DROP TRIGGER IF EXISTS clipboard_items_ai;
        DROP TRIGGER IF EXISTS clipboard_items_ad;
        DROP TRIGGER IF EXISTS clipboard_items_au;
        DROP TABLE IF EXISTS clipboard_items_fts;
        """)

        // Keyed hash of the plaintext, for finding duplicates without decrypting.
        if try !columnExists(table: "clipboard_items", column: "content_hash") {
            try execute("ALTER TABLE clipboard_items ADD COLUMN content_hash TEXT;")
        }
        try execute("CREATE INDEX IF NOT EXISTS idx_clipboard_items_content_hash ON clipboard_items(content_hash);")
        try backfillContentHashes()
    }

    private func columnExists(table: String, column: String) throws -> Bool {
        try queue.sync {
            let statement = try prepare("PRAGMA table_info(\(table));")
            defer { sqlite3_finalize(statement) }
            while sqlite3_step(statement) == SQLITE_ROW {
                if columnText(statement, 1) == column { return true }
            }
            return false
        }
    }

    /// Computes `content_hash` for rows written before the column existed, and
    /// encrypts any legacy rows that were stored as plaintext.
    private func backfillContentHashes() throws {
        try queue.sync {
            let select = try prepare("SELECT id, content FROM clipboard_items WHERE content_hash IS NULL;")
            defer { sqlite3_finalize(select) }
            var rows: [(id: String, content: String, hash: String)] = []
            while sqlite3_step(select) == SQLITE_ROW {
                let raw = columnText(select, 1)
                let plaintext = encryption.decrypt(raw)
                // Rows that cannot be decrypted are left untouched.
                guard !plaintext.hasPrefix("enc:"),
                      let hash = try? encryption.contentHash(plaintext) else { continue }
                let stored: String
                if raw.hasPrefix("enc:") {
                    stored = raw
                } else if let encrypted = try? encryption.encrypt(plaintext) {
                    stored = encrypted
                } else {
                    continue
                }
                rows.append((columnText(select, 0), stored, hash))
            }
            guard !rows.isEmpty else { return }

            let update = try prepare("UPDATE clipboard_items SET content = ?, content_hash = ? WHERE id = ?;")
            defer { sqlite3_finalize(update) }
            for row in rows {
                sqlite3_reset(update)
                bindText(update, 1, row.content)
                bindText(update, 2, row.hash)
                bindText(update, 3, row.id)
                try stepDone(update)
            }
        }
    }

    func execute(_ sql: String) throws {
        try queue.sync {
            var error: UnsafeMutablePointer<CChar>?
            if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
                let message = error.map { String(cString: $0) } ?? lastError
                sqlite3_free(error)
                throw PasteVaultError.databaseStepFailed(message)
            }
        }
    }

    func insert(_ item: ClipboardItem) throws {
        try queue.sync {
            let sql = """
            INSERT OR REPLACE INTO clipboard_items
            (id, content, timestamp, app_source, is_pinned, is_favorite, is_sensitive, content_hash)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?);
            """
            // Encrypt content before persisting to disk. If encryption fails the
            // item is not stored at all, rather than stored as plaintext.
            let encryptedContent = try encryption.encrypt(item.content)
            let contentHash = try encryption.contentHash(item.content)
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, item.id)
            bindText(statement, 2, encryptedContent)
            sqlite3_bind_double(statement, 3, item.timestamp.timeIntervalSince1970)
            bindText(statement, 4, item.appSource)
            sqlite3_bind_int(statement, 5, item.isPinned ? 1 : 0)
            sqlite3_bind_int(statement, 6, item.isFavorite ? 1 : 0)
            sqlite3_bind_int(statement, 7, item.isSensitive ? 1 : 0)
            bindText(statement, 8, contentHash)
            try stepDone(statement)
        }
    }

    /// If an item with the same content already exists, moves it to the top
    /// (new timestamp and source app) while keeping its pinned/favorite flags.
    /// Returns false when no such item exists.
    func touchExisting(content: String, timestamp: Date, appSource: String) throws -> Bool {
        let contentHash = try encryption.contentHash(content)
        return try queue.sync {
            let statement = try prepare("UPDATE clipboard_items SET timestamp = ?, app_source = ? WHERE content_hash = ?;")
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_double(statement, 1, timestamp.timeIntervalSince1970)
            bindText(statement, 2, appSource)
            bindText(statement, 3, contentHash)
            try stepDone(statement)
            return sqlite3_changes(db) > 0
        }
    }

    func recent(limit: Int = 500, query: String? = nil) throws -> [ClipboardItem] {
        if let query, !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return try search(query, limit: limit)
        }
        return try queue.sync {
            let statement = try prepare("""
            SELECT id, content, timestamp, app_source, is_pinned, is_favorite, is_sensitive
            FROM clipboard_items
            ORDER BY is_pinned DESC, timestamp DESC
            LIMIT ?;
            """)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int(statement, 1, Int32(limit))
            return try readItems(statement)
        }
    }

    /// Case-insensitive search over decrypted content and source app name.
    /// Every whitespace-separated term must match. The history is capped by
    /// cleanup (500 items by default), so scanning it in memory is cheap.
    func search(_ query: String, limit: Int = 500) throws -> [ClipboardItem] {
        let terms = query.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        let all = try queue.sync {
            let statement = try prepare("""
            SELECT id, content, timestamp, app_source, is_pinned, is_favorite, is_sensitive
            FROM clipboard_items
            ORDER BY is_pinned DESC, timestamp DESC;
            """)
            defer { sqlite3_finalize(statement) }
            return try readItems(statement)
        }
        let matches = all.lazy.filter { item in
            terms.allSatisfy { term in
                item.content.localizedCaseInsensitiveContains(term)
                    || item.appSource.localizedCaseInsensitiveContains(term)
            }
        }
        return Array(matches.prefix(limit))
    }

    func pinned(limit: Int = 50) throws -> [ClipboardItem] {
        try queue.sync {
            let statement = try prepare("""
            SELECT id, content, timestamp, app_source, is_pinned, is_favorite, is_sensitive
            FROM clipboard_items
            WHERE is_pinned = 1
            ORDER BY timestamp DESC
            LIMIT ?;
            """)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int(statement, 1, Int32(limit))
            return try readItems(statement)
        }
    }

    func favorites() throws -> [ClipboardItem] {
        try queue.sync {
            let statement = try prepare("""
            SELECT id, content, timestamp, app_source, is_pinned, is_favorite, is_sensitive
            FROM clipboard_items
            WHERE is_favorite = 1
            ORDER BY timestamp DESC;
            """)
            defer { sqlite3_finalize(statement) }
            return try readItems(statement)
        }
    }

    func setFlag(id: String, column: String, value: Bool) throws {
        precondition(["is_pinned", "is_favorite"].contains(column))
        try queue.sync {
            let sql = column == "is_pinned"
                ? "UPDATE clipboard_items SET is_pinned = ? WHERE id = ?;"
                : "UPDATE clipboard_items SET is_favorite = ? WHERE id = ?;"
            let statement = try prepare(sql)
            defer { sqlite3_finalize(statement) }
            sqlite3_bind_int(statement, 1, value ? 1 : 0)
            bindText(statement, 2, id)
            try stepDone(statement)
        }
    }

    func delete(id: String) throws {
        try queue.sync {
            let statement = try prepare("DELETE FROM clipboard_items WHERE id = ?;")
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, id)
            try stepDone(statement)
        }
    }

    func clearUnprotected() throws {
        try execute("DELETE FROM clipboard_items WHERE is_pinned = 0 AND is_favorite = 0;")
    }

    func cleanup(olderThan cutoff: Date, maxItems: Int) throws {
        try queue.sync {
            let byAge = try prepare("DELETE FROM clipboard_items WHERE is_pinned = 0 AND is_favorite = 0 AND timestamp < ?;")
            defer { sqlite3_finalize(byAge) }
            sqlite3_bind_double(byAge, 1, cutoff.timeIntervalSince1970)
            try stepDone(byAge)

            let byCount = try prepare("""
            DELETE FROM clipboard_items
            WHERE id IN (
                SELECT id FROM clipboard_items
                WHERE is_pinned = 0 AND is_favorite = 0
                ORDER BY timestamp DESC
                LIMIT -1 OFFSET ?
            );
            """)
            defer { sqlite3_finalize(byCount) }
            sqlite3_bind_int(byCount, 1, Int32(maxItems))
            try stepDone(byCount)
        }
    }

    func setting(key: String) throws -> String? {
        try queue.sync {
            let statement = try prepare("SELECT value FROM settings WHERE key = ?;")
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, key)
            if sqlite3_step(statement) == SQLITE_ROW {
                return columnText(statement, 0)
            }
            return nil
        }
    }

    func setSetting(key: String, value: String) throws {
        try queue.sync {
            let statement = try prepare("INSERT OR REPLACE INTO settings (key, value) VALUES (?, ?);")
            defer { sqlite3_finalize(statement) }
            bindText(statement, 1, key)
            bindText(statement, 2, value)
            try stepDone(statement)
        }
    }

    private var lastError: String {
        db.flatMap { sqlite3_errmsg($0) }.map { String(cString: $0) } ?? "Unknown SQLite error"
    }

    private func prepare(_ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &statement, nil) != SQLITE_OK {
            throw PasteVaultError.databasePrepareFailed(lastError)
        }
        return statement
    }

    private func stepDone(_ statement: OpaquePointer?) throws {
        if sqlite3_step(statement) != SQLITE_DONE {
            throw PasteVaultError.databaseStepFailed(lastError)
        }
    }

    private func readItems(_ statement: OpaquePointer?) throws -> [ClipboardItem] {
        var items: [ClipboardItem] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            // Decrypt content transparently; non-encrypted legacy rows pass through.
            let rawContent = columnText(statement, 1)
            let content    = encryption.decrypt(rawContent)
            items.append(ClipboardItem(
                id: columnText(statement, 0),
                content: content,
                timestamp: Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                appSource: columnText(statement, 3),
                isPinned: sqlite3_column_int(statement, 4) == 1,
                isFavorite: sqlite3_column_int(statement, 5) == 1,
                isSensitive: sqlite3_column_int(statement, 6) == 1
            ))
        }
        return items
    }

    private func bindText(_ statement: OpaquePointer?, _ index: Int32, _ text: String) {
        sqlite3_bind_text(statement, index, text, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
    }

    private func columnText(_ statement: OpaquePointer?, _ index: Int32) -> String {
        sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }
}
