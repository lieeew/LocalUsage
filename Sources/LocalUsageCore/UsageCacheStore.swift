import Foundation
import SQLite3

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public final class UsageCacheStore: @unchecked Sendable {
    public static let schemaVersion: Int32 = 1

    public struct CacheStats: Hashable, Sendable {
        public let indexedFileCount: Int
        public let archivedFileCount: Int
        public let databaseBytes: Int64

        public init(indexedFileCount: Int = 0, archivedFileCount: Int = 0, databaseBytes: Int64 = 0) {
            self.indexedFileCount = indexedFileCount
            self.archivedFileCount = archivedFileCount
            self.databaseBytes = databaseBytes
        }
    }

    public struct IndexedFileStamp: Hashable, Sendable {
        public let id: Int64
        public let filePath: String
        public let fileSize: UInt64
        public let mtimeUs: Int64
        public let walSize: UInt64
        public let walMtimeUs: Int64
        public let inode: UInt64
        public let parsedOffset: UInt64
        public let tailHash: UInt64
        public let isMissing: Bool
    }

    public struct CachedLogEntry: Sendable {
        public let timestampMs: Int64
        public let tokens: TokenUsage
        public let messageId: String?
        public let requestId: String?
        public let isSidechain: Bool
        public let hasSpeed: Bool
        public let costUSD: Double?
        public let model: String?

        public init(
            timestampMs: Int64,
            tokens: TokenUsage,
            messageId: String?,
            requestId: String?,
            isSidechain: Bool,
            hasSpeed: Bool,
            costUSD: Double?,
            model: String?
        ) {
            self.timestampMs = timestampMs
            self.tokens = tokens
            self.messageId = messageId
            self.requestId = requestId
            self.isSidechain = isSidechain
            self.hasSpeed = hasSpeed
            self.costUSD = costUSD
            self.model = model
        }
    }

    public struct LogFileReplacement: Sendable {
        public let filePath: String
        public let fileSize: UInt64
        public let mtimeUs: Int64
        public let inode: UInt64
        public let parsedOffset: UInt64
        public let tailHash: UInt64
        public let entries: [CachedLogEntry]

        public init(
            filePath: String,
            fileSize: UInt64,
            mtimeUs: Int64,
            inode: UInt64 = 0,
            parsedOffset: UInt64 = 0,
            tailHash: UInt64 = 0,
            entries: [CachedLogEntry]
        ) {
            self.filePath = filePath
            self.fileSize = fileSize
            self.mtimeUs = mtimeUs
            self.inode = inode
            self.parsedOffset = parsedOffset
            self.tailHash = tailHash
            self.entries = entries
        }
    }

    public struct LogFileTailAppend: Sendable {
        public let fileId: Int64
        public let filePath: String
        public let fileSize: UInt64
        public let mtimeUs: Int64
        public let inode: UInt64
        public let parsedOffset: UInt64
        public let tailHash: UInt64
        public let newEntries: [CachedLogEntry]

        public init(
            fileId: Int64,
            filePath: String,
            fileSize: UInt64,
            mtimeUs: Int64,
            inode: UInt64,
            parsedOffset: UInt64,
            tailHash: UInt64,
            newEntries: [CachedLogEntry]
        ) {
            self.fileId = fileId
            self.filePath = filePath
            self.fileSize = fileSize
            self.mtimeUs = mtimeUs
            self.inode = inode
            self.parsedOffset = parsedOffset
            self.tailHash = tailHash
            self.newEntries = newEntries
        }
    }

    public struct CachedAGYEvent: Sendable {
        public let timestampMs: Int64
        public let model: String
        public let inputTokens: Int64
        public let outputTokens: Int64
        public let cacheReadTokens: Int64

        public init(
            timestampMs: Int64,
            model: String,
            inputTokens: Int64,
            outputTokens: Int64,
            cacheReadTokens: Int64
        ) {
            self.timestampMs = timestampMs
            self.model = model
            self.inputTokens = inputTokens
            self.outputTokens = outputTokens
            self.cacheReadTokens = cacheReadTokens
        }
    }

    public struct AGYFileReplacement: Sendable {
        public let filePath: String
        public let dbSize: UInt64
        public let dbMtimeUs: Int64
        public let walSize: UInt64
        public let walMtimeUs: Int64
        public let events: [CachedAGYEvent]

        public init(
            filePath: String,
            dbSize: UInt64,
            dbMtimeUs: Int64,
            walSize: UInt64,
            walMtimeUs: Int64,
            events: [CachedAGYEvent]
        ) {
            self.filePath = filePath
            self.dbSize = dbSize
            self.dbMtimeUs = dbMtimeUs
            self.walSize = walSize
            self.walMtimeUs = walMtimeUs
            self.events = events
        }
    }

    public struct CachedCursorTranscript: Sendable {
        public let filePath: String
        public let conversationId: String
        public let mtimeUs: Int64
        public let inputTokensEst: Int64
        public let outputTokensEst: Int64
    }

    public struct CursorTranscriptReplacement: Sendable {
        public let filePath: String
        public let fileSize: UInt64
        public let mtimeUs: Int64
        public let conversationId: String
        public let inputTokensEst: Int64
        public let outputTokensEst: Int64

        public init(
            filePath: String,
            fileSize: UInt64,
            mtimeUs: Int64,
            conversationId: String,
            inputTokensEst: Int64,
            outputTokensEst: Int64
        ) {
            self.filePath = filePath
            self.fileSize = fileSize
            self.mtimeUs = mtimeUs
            self.conversationId = conversationId
            self.inputTokensEst = inputTokensEst
            self.outputTokensEst = outputTokensEst
        }
    }

    public let databaseURL: URL
    private let lock = NSLock()
    private var db: OpaquePointer?

    public init(databaseURL: URL = AccountConfigManager.usageCacheDBURL()) {
        self.databaseURL = databaseURL
        self.lock.lock()
        defer { self.lock.unlock() }
        self.openOrRecreateLocked()
    }

    deinit {
        lock.lock()
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
        lock.unlock()
    }

    public var isAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return db != nil
    }

    // MARK: - Helpers

    public static func timestampUs(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000_000.0).rounded())
    }

    public static func timestampMs(from date: Date) -> Int64 {
        Int64((date.timeIntervalSince1970 * 1_000.0).rounded())
    }

    public static func fnv1a64(_ data: Data) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211
        data.withUnsafeBytes { buf in
            for b in buf {
                hash ^= UInt64(b)
                hash &*= prime
            }
        }
        return hash
    }

    // MARK: - Open & Schema Management

    private func openOrRecreateLocked() {
        let dir = databaseURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        if openAndMigrateLocked() {
            return
        }

        // Database file was corrupt, unreadable, or had an incompatible schema: rebuild cleanly.
        closeLocked()
        removeDatabaseFiles()
        _ = openAndMigrateLocked()
    }

    private func openAndMigrateLocked() -> Bool {
        var conn: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(databaseURL.path, &conn, flags, nil) == SQLITE_OK, let conn else {
            if let conn { sqlite3_close(conn) }
            return false
        }
        self.db = conn
        sqlite3_busy_timeout(conn, 5000)

        // Probe readability & schema version immediately to detect non-DB / corrupt files.
        guard let version = queryInt32Locked("PRAGMA user_version;") else {
            return false
        }
        if version != 0 && version != Self.schemaVersion {
            return false
        }

        guard execLocked("""
            PRAGMA journal_mode = WAL;
            PRAGMA synchronous = NORMAL;
            PRAGMA foreign_keys = ON;
            PRAGMA temp_store = MEMORY;
            """) else {
            return false
        }

        guard execLocked(Self.schemaDDL) else {
            return false
        }

        if version == 0 {
            guard execLocked("PRAGMA user_version = \(Self.schemaVersion);") else {
                return false
            }
        }
        return true
    }

    private func closeLocked() {
        if let db {
            sqlite3_close(db)
            self.db = nil
        }
    }

    private func removeDatabaseFiles() {
        let fm = FileManager.default
        let paths = [
            databaseURL.path,
            databaseURL.path + "-wal",
            databaseURL.path + "-shm"
        ]
        for p in paths {
            try? fm.removeItem(atPath: p)
        }
    }

    private static let schemaDDL = """
    CREATE TABLE IF NOT EXISTS indexed_files (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        source_id       TEXT    NOT NULL,
        provider        TEXT    NOT NULL,
        file_path       TEXT    NOT NULL,
        file_size       INTEGER NOT NULL,
        mtime_us        INTEGER NOT NULL,
        wal_size        INTEGER NOT NULL DEFAULT 0,
        wal_mtime_us    INTEGER NOT NULL DEFAULT 0,
        inode           INTEGER NOT NULL DEFAULT 0,
        parsed_offset   INTEGER NOT NULL DEFAULT 0,
        tail_hash       INTEGER NOT NULL DEFAULT 0,
        last_seen_us    INTEGER NOT NULL,
        is_missing      INTEGER NOT NULL DEFAULT 0,
        UNIQUE(source_id, file_path)
    );
    CREATE INDEX IF NOT EXISTS idx_indexed_files_source ON indexed_files(source_id, provider);

    CREATE TABLE IF NOT EXISTS claude_entries (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        file_id         INTEGER NOT NULL REFERENCES indexed_files(id) ON DELETE CASCADE,
        source_id       TEXT    NOT NULL,
        timestamp_ms    INTEGER NOT NULL,
        model           TEXT,
        input_tokens    INTEGER NOT NULL,
        output_tokens   INTEGER NOT NULL,
        cache_write_5m  INTEGER NOT NULL,
        cache_write_1h  INTEGER NOT NULL,
        cache_read      INTEGER NOT NULL,
        is_fast         INTEGER NOT NULL,
        message_id      TEXT,
        request_id      TEXT,
        is_sidechain    INTEGER NOT NULL,
        has_speed       INTEGER NOT NULL,
        cost_usd        REAL
    );
    CREATE INDEX IF NOT EXISTS idx_claude_entries_source_ts ON claude_entries(source_id, timestamp_ms);
    CREATE INDEX IF NOT EXISTS idx_claude_entries_file ON claude_entries(file_id);

    CREATE TABLE IF NOT EXISTS agy_events (
        id              INTEGER PRIMARY KEY AUTOINCREMENT,
        file_id         INTEGER NOT NULL REFERENCES indexed_files(id) ON DELETE CASCADE,
        source_id       TEXT    NOT NULL,
        timestamp_ms    INTEGER NOT NULL,
        model           TEXT    NOT NULL,
        input_tokens    INTEGER NOT NULL,
        output_tokens   INTEGER NOT NULL,
        cache_read      INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_agy_events_source_ts ON agy_events(source_id, timestamp_ms);
    CREATE INDEX IF NOT EXISTS idx_agy_events_file ON agy_events(file_id);

    CREATE TABLE IF NOT EXISTS cursor_transcripts (
        file_id           INTEGER PRIMARY KEY REFERENCES indexed_files(id) ON DELETE CASCADE,
        source_id         TEXT    NOT NULL,
        conversation_id   TEXT    NOT NULL,
        mtime_us          INTEGER NOT NULL,
        input_tokens_est  INTEGER NOT NULL,
        output_tokens_est INTEGER NOT NULL
    );
    CREATE INDEX IF NOT EXISTS idx_cursor_tx_source_mtime ON cursor_transcripts(source_id, mtime_us);

    CREATE TABLE IF NOT EXISTS source_aux_cache (
        source_id       TEXT    NOT NULL,
        kind            TEXT    NOT NULL,
        stamp_hash      TEXT    NOT NULL,
        payload_json    BLOB    NOT NULL,
        updated_at_ms   INTEGER NOT NULL,
        PRIMARY KEY (source_id, kind)
    );

    CREATE TABLE IF NOT EXISTS source_snapshots (
        source_id           TEXT    PRIMARY KEY,
        provider            TEXT    NOT NULL,
        days_back           INTEGER NOT NULL,
        pricing_fingerprint TEXT    NOT NULL,
        timezone_id         TEXT    NOT NULL,
        day_key             TEXT    NOT NULL,
        snapshot_json       BLOB    NOT NULL,
        updated_at_ms       INTEGER NOT NULL
    );

    DROP TABLE IF EXISTS claude_credentials;
    """

    // MARK: - Stats & Lifecycle

    public func stats() -> CacheStats {
        lock.lock()
        defer { lock.unlock() }

        var totalFiles = 0
        var archivedFiles = 0
        if let db {
            var stmt: OpaquePointer?
            let sql = "SELECT COUNT(*), COALESCE(SUM(CASE WHEN is_missing = 1 THEN 1 ELSE 0 END), 0) FROM indexed_files;"
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt {
                defer { sqlite3_finalize(stmt) }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    totalFiles = Int(sqlite3_column_int64(stmt, 0))
                    archivedFiles = Int(sqlite3_column_int64(stmt, 1))
                }
            }
        }

        let fm = FileManager.default
        var bytes: Int64 = 0
        for p in [databaseURL.path, databaseURL.path + "-wal", databaseURL.path + "-shm"] {
            if let attrs = try? fm.attributesOfItem(atPath: p),
               let sz = attrs[.size] as? NSNumber {
                bytes += sz.int64Value
            }
        }
        return CacheStats(
            indexedFileCount: totalFiles,
            archivedFileCount: archivedFiles,
            databaseBytes: bytes
        )
    }

    public func deleteSource(sourceId: String) {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil else { return }

        withTransactionLocked {
            deleteBySourceLocked(table: "indexed_files", sourceId: sourceId)
            deleteBySourceLocked(table: "source_aux_cache", sourceId: sourceId)
            deleteBySourceLocked(table: "source_snapshots", sourceId: sourceId)
        }
    }

    public func clearAll() {
        lock.lock()
        defer { lock.unlock() }
        guard db != nil else { return }

        withTransactionLocked {
            _ = execLocked("""
                DELETE FROM claude_entries;
                DELETE FROM agy_events;
                DELETE FROM cursor_transcripts;
                DELETE FROM indexed_files;
                DELETE FROM source_aux_cache;
                DELETE FROM source_snapshots;
                """)
        }
        _ = execLocked("PRAGMA wal_checkpoint(TRUNCATE);")
        _ = execLocked("VACUUM;")
    }

    // MARK: - Indexed File Stamps

    public func loadIndexedFiles(sourceId: String, provider: String) -> [String: IndexedFileStamp] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [:] }

        let sql = """
        SELECT id, file_path, file_size, mtime_us, wal_size, wal_mtime_us, inode, parsed_offset, tail_hash, is_missing
        FROM indexed_files
        WHERE source_id = ?1 AND provider = ?2;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return [:]
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        bindText(stmt, 2, provider)

        var map: [String: IndexedFileStamp] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let path = columnText(stmt, 1) else { continue }
            let stamp = IndexedFileStamp(
                id: sqlite3_column_int64(stmt, 0),
                filePath: path,
                fileSize: UInt64(bitPattern: sqlite3_column_int64(stmt, 2)),
                mtimeUs: sqlite3_column_int64(stmt, 3),
                walSize: UInt64(bitPattern: sqlite3_column_int64(stmt, 4)),
                walMtimeUs: sqlite3_column_int64(stmt, 5),
                inode: UInt64(bitPattern: sqlite3_column_int64(stmt, 6)),
                parsedOffset: UInt64(bitPattern: sqlite3_column_int64(stmt, 7)),
                tailHash: UInt64(bitPattern: sqlite3_column_int64(stmt, 8)),
                isMissing: sqlite3_column_int(stmt, 9) != 0
            )
            map[path] = stamp
        }
        return map
    }

    public func hasAnyIndexedFiles(sourceId: String, provider: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return false }

        let sql = "SELECT 1 FROM indexed_files WHERE source_id = ?1 AND provider = ?2 LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return false
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        bindText(stmt, 2, provider)
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    // MARK: - Log Persistence (Claude, Codex & opencode)

    // These providers share `claude_entries`: it keeps its original name because changing the schema
    // version rebuilds the database and would drop usage archived from deleted logs.

    public func upsertLogUpdates(
        sourceId: String,
        provider: ProviderKind,
        fullReplacements: [LogFileReplacement],
        tailAppends: [LogFileTailAppend],
        missingPaths: [String]
    ) {
        guard !fullReplacements.isEmpty || !tailAppends.isEmpty || !missingPaths.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let nowUs = Self.timestampUs(from: Date())

        withTransactionLocked {
            var upsertFileStmt: OpaquePointer?
            var selectIdStmt: OpaquePointer?
            var deleteEntriesStmt: OpaquePointer?
            var updateTailStmt: OpaquePointer?
            var insertEntryStmt: OpaquePointer?
            var markMissingStmt: OpaquePointer?

            defer {
                if let s = upsertFileStmt { sqlite3_finalize(s) }
                if let s = selectIdStmt { sqlite3_finalize(s) }
                if let s = deleteEntriesStmt { sqlite3_finalize(s) }
                if let s = updateTailStmt { sqlite3_finalize(s) }
                if let s = insertEntryStmt { sqlite3_finalize(s) }
                if let s = markMissingStmt { sqlite3_finalize(s) }
            }

            let upsertSQL = """
            INSERT INTO indexed_files
                (source_id, provider, file_path, file_size, mtime_us, wal_size, wal_mtime_us, inode, parsed_offset, tail_hash, last_seen_us, is_missing)
            VALUES (?1, ?9, ?2, ?3, ?4, 0, 0, ?5, ?6, ?7, ?8, 0)
            ON CONFLICT(source_id, file_path) DO UPDATE SET
                file_size = excluded.file_size,
                mtime_us = excluded.mtime_us,
                inode = excluded.inode,
                parsed_offset = excluded.parsed_offset,
                tail_hash = excluded.tail_hash,
                last_seen_us = excluded.last_seen_us,
                is_missing = 0;
            """
            let selectIdSQL = "SELECT id FROM indexed_files WHERE source_id = ?1 AND file_path = ?2;"
            let deleteEntriesSQL = "DELETE FROM claude_entries WHERE file_id = ?1;"
            let updateTailSQL = """
            UPDATE indexed_files
            SET file_size = ?1, mtime_us = ?2, inode = ?3, parsed_offset = ?4, tail_hash = ?5, last_seen_us = ?6, is_missing = 0
            WHERE id = ?7;
            """
            let insertEntrySQL = """
            INSERT INTO claude_entries
                (file_id, source_id, timestamp_ms, model, input_tokens, output_tokens, cache_write_5m, cache_write_1h, cache_read, is_fast, message_id, request_id, is_sidechain, has_speed, cost_usd)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?15);
            """
            let markMissingSQL = "UPDATE indexed_files SET is_missing = 1 WHERE source_id = ?1 AND file_path = ?2 AND is_missing = 0;"

            guard sqlite3_prepare_v2(db, upsertSQL, -1, &upsertFileStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, selectIdSQL, -1, &selectIdStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, deleteEntriesSQL, -1, &deleteEntriesStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, updateTailSQL, -1, &updateTailStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, insertEntrySQL, -1, &insertEntryStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, markMissingSQL, -1, &markMissingStmt, nil) == SQLITE_OK,
                  let upsertFileStmt, let selectIdStmt, let deleteEntriesStmt,
                  let updateTailStmt, let insertEntryStmt, let markMissingStmt
            else { return }

            func insertEntries(_ entries: [CachedLogEntry], fileId: Int64) {
                for entry in entries {
                    sqlite3_reset(insertEntryStmt)
                    sqlite3_bind_int64(insertEntryStmt, 1, fileId)
                    bindText(insertEntryStmt, 2, sourceId)
                    sqlite3_bind_int64(insertEntryStmt, 3, entry.timestampMs)
                    bindOptionalText(insertEntryStmt, 4, entry.model)
                    sqlite3_bind_int64(insertEntryStmt, 5, entry.tokens.input)
                    sqlite3_bind_int64(insertEntryStmt, 6, entry.tokens.output)
                    sqlite3_bind_int64(insertEntryStmt, 7, entry.tokens.cacheWrite5m)
                    sqlite3_bind_int64(insertEntryStmt, 8, entry.tokens.cacheWrite1h)
                    sqlite3_bind_int64(insertEntryStmt, 9, entry.tokens.cacheRead)
                    sqlite3_bind_int(insertEntryStmt, 10, entry.tokens.isFast ? 1 : 0)
                    bindOptionalText(insertEntryStmt, 11, entry.messageId)
                    bindOptionalText(insertEntryStmt, 12, entry.requestId)
                    sqlite3_bind_int(insertEntryStmt, 13, entry.isSidechain ? 1 : 0)
                    sqlite3_bind_int(insertEntryStmt, 14, entry.hasSpeed ? 1 : 0)
                    if let cost = entry.costUSD {
                        sqlite3_bind_double(insertEntryStmt, 15, cost)
                    } else {
                        sqlite3_bind_null(insertEntryStmt, 15)
                    }
                    _ = sqlite3_step(insertEntryStmt)
                }
            }

            for rep in fullReplacements {
                sqlite3_reset(upsertFileStmt)
                bindText(upsertFileStmt, 1, sourceId)
                bindText(upsertFileStmt, 2, rep.filePath)
                sqlite3_bind_int64(upsertFileStmt, 3, Int64(bitPattern: rep.fileSize))
                sqlite3_bind_int64(upsertFileStmt, 4, rep.mtimeUs)
                sqlite3_bind_int64(upsertFileStmt, 5, Int64(bitPattern: rep.inode))
                sqlite3_bind_int64(upsertFileStmt, 6, Int64(bitPattern: rep.parsedOffset))
                sqlite3_bind_int64(upsertFileStmt, 7, Int64(bitPattern: rep.tailHash))
                sqlite3_bind_int64(upsertFileStmt, 8, nowUs)
                bindText(upsertFileStmt, 9, provider.rawValue)
                _ = sqlite3_step(upsertFileStmt)

                sqlite3_reset(selectIdStmt)
                bindText(selectIdStmt, 1, sourceId)
                bindText(selectIdStmt, 2, rep.filePath)
                guard sqlite3_step(selectIdStmt) == SQLITE_ROW else { continue }
                let fileId = sqlite3_column_int64(selectIdStmt, 0)

                sqlite3_reset(deleteEntriesStmt)
                sqlite3_bind_int64(deleteEntriesStmt, 1, fileId)
                _ = sqlite3_step(deleteEntriesStmt)

                insertEntries(rep.entries, fileId: fileId)
            }

            for appendItem in tailAppends {
                sqlite3_reset(updateTailStmt)
                sqlite3_bind_int64(updateTailStmt, 1, Int64(bitPattern: appendItem.fileSize))
                sqlite3_bind_int64(updateTailStmt, 2, appendItem.mtimeUs)
                sqlite3_bind_int64(updateTailStmt, 3, Int64(bitPattern: appendItem.inode))
                sqlite3_bind_int64(updateTailStmt, 4, Int64(bitPattern: appendItem.parsedOffset))
                sqlite3_bind_int64(updateTailStmt, 5, Int64(bitPattern: appendItem.tailHash))
                sqlite3_bind_int64(updateTailStmt, 6, nowUs)
                sqlite3_bind_int64(updateTailStmt, 7, appendItem.fileId)
                _ = sqlite3_step(updateTailStmt)

                insertEntries(appendItem.newEntries, fileId: appendItem.fileId)
            }

            for path in missingPaths {
                sqlite3_reset(markMissingStmt)
                bindText(markMissingStmt, 1, sourceId)
                bindText(markMissingStmt, 2, path)
                _ = sqlite3_step(markMissingStmt)
            }
        }
    }

    public func loadLogEntries(sourceId: String, sinceMs: Int64) -> [CachedLogEntry] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
        SELECT e.timestamp_ms, e.model, e.input_tokens, e.output_tokens,
               e.cache_write_5m, e.cache_write_1h, e.cache_read, e.is_fast,
               e.message_id, e.request_id, e.is_sidechain, e.has_speed, e.cost_usd
        FROM claude_entries e
        JOIN indexed_files f ON f.id = e.file_id
        WHERE e.source_id = ?1 AND e.timestamp_ms >= ?2
        ORDER BY f.file_path ASC, e.id ASC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        sqlite3_bind_int64(stmt, 2, sinceMs)

        var entries: [CachedLogEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let tsMs = sqlite3_column_int64(stmt, 0)
            let model = columnText(stmt, 1)
            let tokens = TokenUsage(
                input: sqlite3_column_int64(stmt, 2),
                output: sqlite3_column_int64(stmt, 3),
                cacheWrite5m: sqlite3_column_int64(stmt, 4),
                cacheWrite1h: sqlite3_column_int64(stmt, 5),
                cacheRead: sqlite3_column_int64(stmt, 6),
                isFast: sqlite3_column_int(stmt, 7) != 0
            )
            let msgId = columnText(stmt, 8)
            let reqId = columnText(stmt, 9)
            let isSidechain = sqlite3_column_int(stmt, 10) != 0
            let hasSpeed = sqlite3_column_int(stmt, 11) != 0
            let costUSD: Double? = sqlite3_column_type(stmt, 12) == SQLITE_NULL ? nil : sqlite3_column_double(stmt, 12)

            entries.append(CachedLogEntry(
                timestampMs: tsMs,
                tokens: tokens,
                messageId: msgId,
                requestId: reqId,
                isSidechain: isSidechain,
                hasSpeed: hasSpeed,
                costUSD: costUSD,
                model: model
            ))
        }
        return entries
    }

    // MARK: - Antigravity Persistence

    public func upsertAntigravityUpdates(
        sourceId: String,
        replacements: [AGYFileReplacement],
        missingPaths: [String]
    ) {
        guard !replacements.isEmpty || !missingPaths.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let nowUs = Self.timestampUs(from: Date())

        withTransactionLocked {
            var upsertFileStmt: OpaquePointer?
            var selectIdStmt: OpaquePointer?
            var deleteEventsStmt: OpaquePointer?
            var insertEventStmt: OpaquePointer?
            var markMissingStmt: OpaquePointer?

            defer {
                if let s = upsertFileStmt { sqlite3_finalize(s) }
                if let s = selectIdStmt { sqlite3_finalize(s) }
                if let s = deleteEventsStmt { sqlite3_finalize(s) }
                if let s = insertEventStmt { sqlite3_finalize(s) }
                if let s = markMissingStmt { sqlite3_finalize(s) }
            }

            let upsertSQL = """
            INSERT INTO indexed_files
                (source_id, provider, file_path, file_size, mtime_us, wal_size, wal_mtime_us, inode, parsed_offset, tail_hash, last_seen_us, is_missing)
            VALUES (?1, 'antigravity', ?2, ?3, ?4, ?5, ?6, 0, 0, 0, ?7, 0)
            ON CONFLICT(source_id, file_path) DO UPDATE SET
                file_size = excluded.file_size,
                mtime_us = excluded.mtime_us,
                wal_size = excluded.wal_size,
                wal_mtime_us = excluded.wal_mtime_us,
                last_seen_us = excluded.last_seen_us,
                is_missing = 0;
            """
            let selectIdSQL = "SELECT id FROM indexed_files WHERE source_id = ?1 AND file_path = ?2;"
            let deleteEventsSQL = "DELETE FROM agy_events WHERE file_id = ?1;"
            let insertEventSQL = """
            INSERT INTO agy_events (file_id, source_id, timestamp_ms, model, input_tokens, output_tokens, cache_read)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7);
            """
            let markMissingSQL = "UPDATE indexed_files SET is_missing = 1 WHERE source_id = ?1 AND file_path = ?2 AND is_missing = 0;"

            guard sqlite3_prepare_v2(db, upsertSQL, -1, &upsertFileStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, selectIdSQL, -1, &selectIdStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, deleteEventsSQL, -1, &deleteEventsStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, insertEventSQL, -1, &insertEventStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, markMissingSQL, -1, &markMissingStmt, nil) == SQLITE_OK,
                  let upsertFileStmt, let selectIdStmt, let deleteEventsStmt,
                  let insertEventStmt, let markMissingStmt
            else { return }

            for rep in replacements {
                sqlite3_reset(upsertFileStmt)
                bindText(upsertFileStmt, 1, sourceId)
                bindText(upsertFileStmt, 2, rep.filePath)
                sqlite3_bind_int64(upsertFileStmt, 3, Int64(bitPattern: rep.dbSize))
                sqlite3_bind_int64(upsertFileStmt, 4, rep.dbMtimeUs)
                sqlite3_bind_int64(upsertFileStmt, 5, Int64(bitPattern: rep.walSize))
                sqlite3_bind_int64(upsertFileStmt, 6, rep.walMtimeUs)
                sqlite3_bind_int64(upsertFileStmt, 7, nowUs)
                _ = sqlite3_step(upsertFileStmt)

                sqlite3_reset(selectIdStmt)
                bindText(selectIdStmt, 1, sourceId)
                bindText(selectIdStmt, 2, rep.filePath)
                guard sqlite3_step(selectIdStmt) == SQLITE_ROW else { continue }
                let fileId = sqlite3_column_int64(selectIdStmt, 0)

                sqlite3_reset(deleteEventsStmt)
                sqlite3_bind_int64(deleteEventsStmt, 1, fileId)
                _ = sqlite3_step(deleteEventsStmt)

                for ev in rep.events {
                    sqlite3_reset(insertEventStmt)
                    sqlite3_bind_int64(insertEventStmt, 1, fileId)
                    bindText(insertEventStmt, 2, sourceId)
                    sqlite3_bind_int64(insertEventStmt, 3, ev.timestampMs)
                    bindText(insertEventStmt, 4, ev.model)
                    sqlite3_bind_int64(insertEventStmt, 5, ev.inputTokens)
                    sqlite3_bind_int64(insertEventStmt, 6, ev.outputTokens)
                    sqlite3_bind_int64(insertEventStmt, 7, ev.cacheReadTokens)
                    _ = sqlite3_step(insertEventStmt)
                }
            }

            for path in missingPaths {
                sqlite3_reset(markMissingStmt)
                bindText(markMissingStmt, 1, sourceId)
                bindText(markMissingStmt, 2, path)
                _ = sqlite3_step(markMissingStmt)
            }
        }
    }

    public func loadAntigravityEvents(sourceId: String, sinceMs: Int64) -> [CachedAGYEvent] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
        SELECT timestamp_ms, model, input_tokens, output_tokens, cache_read
        FROM agy_events
        WHERE source_id = ?1 AND timestamp_ms >= ?2;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        sqlite3_bind_int64(stmt, 2, sinceMs)

        var events: [CachedAGYEvent] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let model = columnText(stmt, 1) else { continue }
            events.append(CachedAGYEvent(
                timestampMs: sqlite3_column_int64(stmt, 0),
                model: model,
                inputTokens: sqlite3_column_int64(stmt, 2),
                outputTokens: sqlite3_column_int64(stmt, 3),
                cacheReadTokens: sqlite3_column_int64(stmt, 4)
            ))
        }
        return events
    }

    // MARK: - Cursor Persistence

    public func upsertCursorTranscripts(
        sourceId: String,
        replacements: [CursorTranscriptReplacement],
        missingPaths: [String]
    ) {
        guard !replacements.isEmpty || !missingPaths.isEmpty else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let nowUs = Self.timestampUs(from: Date())

        withTransactionLocked {
            var upsertFileStmt: OpaquePointer?
            var selectIdStmt: OpaquePointer?
            var upsertTxStmt: OpaquePointer?
            var markMissingStmt: OpaquePointer?

            defer {
                if let s = upsertFileStmt { sqlite3_finalize(s) }
                if let s = selectIdStmt { sqlite3_finalize(s) }
                if let s = upsertTxStmt { sqlite3_finalize(s) }
                if let s = markMissingStmt { sqlite3_finalize(s) }
            }

            let upsertFileSQL = """
            INSERT INTO indexed_files
                (source_id, provider, file_path, file_size, mtime_us, wal_size, wal_mtime_us, inode, parsed_offset, tail_hash, last_seen_us, is_missing)
            VALUES (?1, 'cursor_transcript', ?2, ?3, ?4, 0, 0, 0, 0, 0, ?5, 0)
            ON CONFLICT(source_id, file_path) DO UPDATE SET
                file_size = excluded.file_size,
                mtime_us = excluded.mtime_us,
                last_seen_us = excluded.last_seen_us,
                is_missing = 0;
            """
            let selectIdSQL = "SELECT id FROM indexed_files WHERE source_id = ?1 AND file_path = ?2;"
            let upsertTxSQL = """
            INSERT INTO cursor_transcripts (file_id, source_id, conversation_id, mtime_us, input_tokens_est, output_tokens_est)
            VALUES (?1, ?2, ?3, ?4, ?5, ?6)
            ON CONFLICT(file_id) DO UPDATE SET
                conversation_id = excluded.conversation_id,
                mtime_us = excluded.mtime_us,
                input_tokens_est = excluded.input_tokens_est,
                output_tokens_est = excluded.output_tokens_est;
            """
            let markMissingSQL = "UPDATE indexed_files SET is_missing = 1 WHERE source_id = ?1 AND file_path = ?2 AND is_missing = 0;"

            guard sqlite3_prepare_v2(db, upsertFileSQL, -1, &upsertFileStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, selectIdSQL, -1, &selectIdStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, upsertTxSQL, -1, &upsertTxStmt, nil) == SQLITE_OK,
                  sqlite3_prepare_v2(db, markMissingSQL, -1, &markMissingStmt, nil) == SQLITE_OK,
                  let upsertFileStmt, let selectIdStmt, let upsertTxStmt, let markMissingStmt
            else { return }

            for rep in replacements {
                sqlite3_reset(upsertFileStmt)
                bindText(upsertFileStmt, 1, sourceId)
                bindText(upsertFileStmt, 2, rep.filePath)
                sqlite3_bind_int64(upsertFileStmt, 3, Int64(bitPattern: rep.fileSize))
                sqlite3_bind_int64(upsertFileStmt, 4, rep.mtimeUs)
                sqlite3_bind_int64(upsertFileStmt, 5, nowUs)
                _ = sqlite3_step(upsertFileStmt)

                sqlite3_reset(selectIdStmt)
                bindText(selectIdStmt, 1, sourceId)
                bindText(selectIdStmt, 2, rep.filePath)
                guard sqlite3_step(selectIdStmt) == SQLITE_ROW else { continue }
                let fileId = sqlite3_column_int64(selectIdStmt, 0)

                sqlite3_reset(upsertTxStmt)
                sqlite3_bind_int64(upsertTxStmt, 1, fileId)
                bindText(upsertTxStmt, 2, sourceId)
                bindText(upsertTxStmt, 3, rep.conversationId)
                sqlite3_bind_int64(upsertTxStmt, 4, rep.mtimeUs)
                sqlite3_bind_int64(upsertTxStmt, 5, rep.inputTokensEst)
                sqlite3_bind_int64(upsertTxStmt, 6, rep.outputTokensEst)
                _ = sqlite3_step(upsertTxStmt)
            }

            for path in missingPaths {
                sqlite3_reset(markMissingStmt)
                bindText(markMissingStmt, 1, sourceId)
                bindText(markMissingStmt, 2, path)
                _ = sqlite3_step(markMissingStmt)
            }
        }
    }

    public func loadCursorTranscripts(sourceId: String, sinceUs: Int64) -> [CachedCursorTranscript] {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = """
        SELECT f.file_path, t.conversation_id, t.mtime_us, t.input_tokens_est, t.output_tokens_est
        FROM cursor_transcripts t
        JOIN indexed_files f ON f.id = t.file_id
        WHERE t.source_id = ?1 AND t.mtime_us >= ?2;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        sqlite3_bind_int64(stmt, 2, sinceUs)

        var rows: [CachedCursorTranscript] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let path = columnText(stmt, 0),
                  let convId = columnText(stmt, 1)
            else { continue }
            rows.append(CachedCursorTranscript(
                filePath: path,
                conversationId: convId,
                mtimeUs: sqlite3_column_int64(stmt, 2),
                inputTokensEst: sqlite3_column_int64(stmt, 3),
                outputTokensEst: sqlite3_column_int64(stmt, 4)
            ))
        }
        return rows
    }

    // MARK: - Auxiliary Payload Cache (Cursor DBs / CSV)

    public func loadAuxPayload<T: Decodable>(
        sourceId: String,
        kind: String,
        expectedStamp: String,
        as type: T.Type
    ) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }

        let sql = """
        SELECT payload_json FROM source_aux_cache
        WHERE source_id = ?1 AND kind = ?2 AND stamp_hash = ?3;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        bindText(stmt, 2, kind)
        bindText(stmt, 3, expectedStamp)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let data = columnBlob(stmt, 0)
        else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public func saveAuxPayload<T: Encodable>(
        sourceId: String,
        kind: String,
        stamp: String,
        value: T
    ) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT INTO source_aux_cache (source_id, kind, stamp_hash, payload_json, updated_at_ms)
        VALUES (?1, ?2, ?3, ?4, ?5)
        ON CONFLICT(source_id, kind) DO UPDATE SET
            stamp_hash = excluded.stamp_hash,
            payload_json = excluded.payload_json,
            updated_at_ms = excluded.updated_at_ms;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, 1, sourceId)
        bindText(stmt, 2, kind)
        bindText(stmt, 3, stamp)
        bindBlob(stmt, 4, data)
        sqlite3_bind_int64(stmt, 5, Self.timestampMs(from: Date()))
        _ = sqlite3_step(stmt)
    }

    // MARK: - Materialized Snapshot Cache

    public func loadCachedSnapshot(
        sourceId: String,
        daysBack: Int,
        pricingFingerprint: String,
        timezoneId: String,
        dayKey: String
    ) -> SourceUsageSnapshot? {
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return nil }

        let sql = """
        SELECT snapshot_json FROM source_snapshots
        WHERE source_id = ?1
          AND days_back = ?2
          AND pricing_fingerprint = ?3
          AND timezone_id = ?4
          AND day_key = ?5;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        sqlite3_bind_int64(stmt, 2, Int64(daysBack))
        bindText(stmt, 3, pricingFingerprint)
        bindText(stmt, 4, timezoneId)
        bindText(stmt, 5, dayKey)

        guard sqlite3_step(stmt) == SQLITE_ROW,
              let data = columnBlob(stmt, 0)
        else { return nil }
        return try? JSONDecoder().decode(SourceUsageSnapshot.self, from: data)
    }

    public func loadAnyCachedSnapshots(for sources: [TrackedSource]) -> [SourceUsageSnapshot] {
        guard !sources.isEmpty else { return [] }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return [] }

        let sql = "SELECT snapshot_json FROM source_snapshots WHERE source_id = ?1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        let decoder = JSONDecoder()
        var results: [SourceUsageSnapshot] = []
        results.reserveCapacity(sources.count)

        for source in sources {
            sqlite3_reset(stmt)
            bindText(stmt, 1, source.id)
            if sqlite3_step(stmt) == SQLITE_ROW,
               let data = columnBlob(stmt, 0),
               var snap = try? decoder.decode(SourceUsageSnapshot.self, from: data) {
                // Keep latest displayName / path / enabled flags from live config.
                snap.source = source
                results.append(snap)
            }
        }
        return results
    }

    public func saveSnapshot(
        _ snapshot: SourceUsageSnapshot,
        daysBack: Int,
        pricingFingerprint: String,
        timezoneId: String,
        dayKey: String
    ) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        lock.lock()
        defer { lock.unlock() }
        guard let db else { return }

        let sql = """
        INSERT INTO source_snapshots
            (source_id, provider, days_back, pricing_fingerprint, timezone_id, day_key, snapshot_json, updated_at_ms)
        VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8)
        ON CONFLICT(source_id) DO UPDATE SET
            provider = excluded.provider,
            days_back = excluded.days_back,
            pricing_fingerprint = excluded.pricing_fingerprint,
            timezone_id = excluded.timezone_id,
            day_key = excluded.day_key,
            snapshot_json = excluded.snapshot_json,
            updated_at_ms = excluded.updated_at_ms;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }

        bindText(stmt, 1, snapshot.source.id)
        bindText(stmt, 2, snapshot.source.provider.rawValue)
        sqlite3_bind_int64(stmt, 3, Int64(daysBack))
        bindText(stmt, 4, pricingFingerprint)
        bindText(stmt, 5, timezoneId)
        bindText(stmt, 6, dayKey)
        bindBlob(stmt, 7, data)
        sqlite3_bind_int64(stmt, 8, Self.timestampMs(from: Date()))
        _ = sqlite3_step(stmt)
    }

    // MARK: - Low-level SQLite Helpers

    private func execLocked(_ sql: String) -> Bool {
        guard let db else { return false }
        return sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK
    }

    private func queryInt32Locked(_ sql: String) -> Int32? {
        guard let db else { return nil }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
        return sqlite3_column_int(stmt, 0)
    }

    private func withTransactionLocked(_ body: () -> Void) {
        guard execLocked("BEGIN IMMEDIATE;") else {
            body()
            return
        }
        body()
        if !execLocked("COMMIT;") {
            _ = execLocked("ROLLBACK;")
        }
    }

    private func deleteBySourceLocked(table: String, sourceId: String) {
        guard let db else { return }
        let sql = "DELETE FROM \(table) WHERE source_id = ?1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return }
        defer { sqlite3_finalize(stmt) }
        bindText(stmt, 1, sourceId)
        _ = sqlite3_step(stmt)
    }

    private func bindText(_ stmt: OpaquePointer, _ index: Int32, _ value: String) {
        sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
    }

    private func bindOptionalText(_ stmt: OpaquePointer, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(stmt, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindBlob(_ stmt: OpaquePointer, _ index: Int32, _ data: Data) {
        data.withUnsafeBytes { raw in
            _ = sqlite3_bind_blob(stmt, index, raw.baseAddress, Int32(data.count), sqliteTransient)
        }
    }

    private func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL,
              let cstr = sqlite3_column_text(stmt, index)
        else { return nil }
        return String(cString: cstr)
    }

    private func columnBlob(_ stmt: OpaquePointer, _ index: Int32) -> Data? {
        guard sqlite3_column_type(stmt, index) == SQLITE_BLOB,
              let bytes = sqlite3_column_blob(stmt, index)
        else { return nil }
        let len = Int(sqlite3_column_bytes(stmt, index))
        guard len > 0 else { return Data() }
        return Data(bytes: bytes, count: len)
    }
}
