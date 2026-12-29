import Foundation
import SQLite3

/// Token usage read from one opencode database (`opencode.db`, or `opencode-<channel>.db`).
final class OpenCodeDatabase {
    /// Where a table keeps the fields that differ between opencode versions, as SQL expressions.
    struct MessageTable {
        let name: String
        fileprivate let isAssistant: String
        fileprivate let model: String
        fileprivate let provider: String

        /// opencode 2 writes `session_message` and leaves the older `message` table behind, with its
        /// rows copied over. Either one can be missing, depending on the installed version.
        fileprivate static let all = [
            MessageTable(
                name: "session_message",
                isAssistant: "type = 'assistant'",
                model: "json_extract(data, '$.model.id')",
                provider: "json_extract(data, '$.model.providerID')"
            ),
            MessageTable(
                name: "message",
                isAssistant: "json_extract(data, '$.role') = 'assistant'",
                model: "json_extract(data, '$.modelID')",
                provider: "json_extract(data, '$.providerID')"
            )
        ]
    }

    /// One session's responses in one table, with the stamps used to detect changes.
    struct Session {
        let table: MessageTable
        let id: String
        let responseCount: Int64
        let updatedMs: Int64
    }

    /// Runs on the Claude Agent SDK, which logs the same requests to `~/.claude`, where the Claude
    /// source already counts them.
    private static let claudeAgentProvider = "claude-agent"

    private let db: OpaquePointer

    init?(url: URL) {
        guard let db = ReadOnlySQLite.open(at: url) else { return nil }
        self.db = db
    }

    deinit {
        sqlite3_close(db)
    }

    /// Every session with responses, or `nil` when the database cannot be read right now.
    func sessions() -> [Session]? {
        guard let names = rows("SELECT name FROM sqlite_master WHERE type = 'table'", map: { Self.text($0, 0) }) else {
            return nil
        }
        var sessions: [Session] = []
        for table in MessageTable.all where names.contains(table.name) {
            let sql = """
            SELECT session_id, COUNT(*), MAX(time_updated)
            FROM \(table.name)
            WHERE \(table.isAssistant)
            GROUP BY session_id
            """
            guard let found = rows(sql, map: { row in
                Self.text(row, 0).map {
                    Session(
                        table: table,
                        id: $0,
                        responseCount: sqlite3_column_int64(row, 1),
                        updatedMs: sqlite3_column_int64(row, 2)
                    )
                }
            }) else { return nil }
            sessions += found
        }
        return sessions
    }

    /// The finished responses of a session, or `nil` when they cannot be read right now.
    func entries(of session: Session) -> [UsageCacheStore.CachedLogEntry]? {
        let table = session.table
        let sql = """
        SELECT json_extract(data, '$.time.created'),
               \(table.model),
               json_extract(data, '$.tokens.input'),
               json_extract(data, '$.tokens.output'),
               json_extract(data, '$.tokens.reasoning'),
               json_extract(data, '$.tokens.cache.read'),
               json_extract(data, '$.tokens.cache.write'),
               json_extract(data, '$.cost'),
               json_extract(data, '$.native.serviceTier')
        FROM \(table.name)
        WHERE session_id = ?1
          AND \(table.isAssistant)
          AND json_extract(data, '$.tokens') IS NOT NULL
          AND \(table.provider) IS NOT '\(Self.claudeAgentProvider)'
        ORDER BY time_created, id
        """
        return rows(sql, binding: session.id, map: Self.entry)
    }

    // MARK: - Rows

    private static func entry(from row: OpaquePointer) -> UsageCacheStore.CachedLogEntry {
        let createdMs = sqlite3_column_int64(row, 0)
        let model = text(row, 1)
        let tokens = TokenUsage(
            input: sqlite3_column_int64(row, 2),
            // Reasoning is reported next to the visible output, not inside it, and billed the same.
            output: sqlite3_column_int64(row, 3) + sqlite3_column_int64(row, 4),
            cacheWrite5m: sqlite3_column_int64(row, 6),
            cacheRead: sqlite3_column_int64(row, 5),
            isFast: text(row, 8) == "priority"
        )
        return UsageCacheStore.CachedLogEntry(
            timestampMs: createdMs,
            tokens: tokens,
            // Copies of a response (forked sessions, both tables) may get a new row id but keep these.
            messageId: "\(createdMs)|\(model ?? "")|\(tokens.input)|\(tokens.output)|\(tokens.cacheRead)|\(tokens.cacheWrite)",
            requestId: nil,
            isSidechain: false,
            hasSpeed: false,
            costUSD: knownCost(recorded: sqlite3_column_double(row, 7), model: model),
            model: model
        )
    }

    /// opencode records 0 both for free models and for subscriptions. Subscription usage is left to
    /// the pricing catalog, as for Claude and Codex.
    private static func knownCost(recorded: Double, model: String?) -> Double? {
        if recorded > 0 { return recorded }
        let isFree = model.map { $0.hasSuffix("-free") || $0.hasSuffix(":free") } ?? false
        return isFree ? 0 : nil
    }

    private static func text(_ row: OpaquePointer, _ column: Int32) -> String? {
        sqlite3_column_text(row, column).map { String(cString: $0) }
    }

    /// All mapped rows, or `nil` if the query did not run to completion.
    private func rows<Value>(
        _ sql: String,
        binding parameter: String? = nil,
        map: (OpaquePointer) -> Value?
    ) -> [Value]? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else { return nil }
        defer { sqlite3_finalize(statement) }
        if let parameter {
            let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
            sqlite3_bind_text(statement, 1, parameter, -1, transient)
        }

        var values: [Value] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                if let value = map(statement) { values.append(value) }
            case SQLITE_DONE:
                return values
            default:
                return nil
            }
        }
    }
}
