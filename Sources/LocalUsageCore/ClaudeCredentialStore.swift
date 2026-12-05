import Foundation
import SQLite3

private let claudeCredentialTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Claude keychain payload saved in the app's SQLite database so a later launch does not ask again.
final class ClaudeCredentialStore: @unchecked Sendable {
    private let lock = NSLock()
    private var db: OpaquePointer?

    init(databaseURL: URL = AccountConfigManager.usageCacheDBURL()) {
        let directory = databaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var connection: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &connection, flags, nil) == SQLITE_OK, let connection else {
            if let connection { sqlite3_close(connection) }
            return
        }
        sqlite3_busy_timeout(connection, 5000)
        db = connection
        _ = exec("""
            CREATE TABLE IF NOT EXISTS claude_credentials (
                service TEXT PRIMARY KEY,
                payload TEXT NOT NULL
            );
            """)
    }

    deinit {
        lock.lock()
        if let db { sqlite3_close(db) }
        self.db = nil
        lock.unlock()
    }

    func read(service: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }
        let sql = "SELECT payload FROM claude_credentials WHERE service = ?1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, service)
        guard sqlite3_step(statement) == SQLITE_ROW,
              sqlite3_column_type(statement, 0) != SQLITE_NULL,
              let bytes = sqlite3_column_text(statement, 0)
        else { return nil }
        let text = String(cString: bytes)
        return text.isEmpty ? nil : text
    }

    @discardableResult
    func write(service: String, value: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let db, !value.isEmpty else { return false }
        let sql = """
            INSERT INTO claude_credentials(service, payload) VALUES (?1, ?2)
            ON CONFLICT(service) DO UPDATE SET payload = excluded.payload;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return false }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, service)
        bind(statement, 2, value)
        return sqlite3_step(statement) == SQLITE_DONE
    }

    func delete(service: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }
        let sql = "DELETE FROM claude_credentials WHERE service = ?1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, service)
        _ = sqlite3_step(statement)
    }

    private func exec(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func bind(_ statement: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(statement, index, value, -1, claudeCredentialTransient)
    }
}
