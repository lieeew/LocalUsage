import Foundation
import SQLite3
import Testing
@testable import LocalUsageCore

@Suite("OpenCodeScanner")
struct OpenCodeScannerTests {
    /// A temporary opencode data directory with its own usage cache.
    private struct Fixture {
        let root: URL
        let scanner: OpenCodeScanner
        let source: TrackedSource

        init(tables: [String] = ["session_message", "message"]) throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalUsage-OpenCodeTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            scanner = OpenCodeScanner(
                cacheStore: UsageCacheStore(databaseURL: root.appendingPathComponent("usage_cache.sqlite"))
            )
            source = TrackedSource(id: "opencode:test", provider: .opencode, displayName: "Test", path: root.path)
            for table in tables {
                let type = table == "session_message" ? "type TEXT NOT NULL," : ""
                try execute("""
                CREATE TABLE \(table) (id TEXT PRIMARY KEY, session_id TEXT NOT NULL, \(type)
                    time_created INTEGER NOT NULL, time_updated INTEGER NOT NULL, data TEXT NOT NULL)
                """)
            }
        }

        var database: URL { root.appendingPathComponent("opencode.db") }

        func execute(_ sql: String) throws {
            var db: OpaquePointer?
            defer { sqlite3_close(db) }
            try #require(sqlite3_open(database.path, &db) == SQLITE_OK)
            try #require(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        }

        /// Inserts or updates an opencode 2 response. `tokens` is nil while it is still streaming.
        func write(
            _ id: String, session: String = "s1", at created: Int64 = now, updated: Int64? = nil,
            provider: String = "openai", model: String = "gpt-test", tokens: String?, cost: Double = 0,
            tier: String = "default"
        ) throws {
            let usage = tokens.map { #","cost":\#(cost),"tokens":\#($0),"native":{"serviceTier":"\#(tier)"}"# } ?? ""
            let data = #"{"time":{"created":\#(created)},"model":{"id":"\#(model)","providerID":"\#(provider)"}\#(usage)}"#
            try execute("""
            INSERT OR REPLACE INTO session_message (id, session_id, type, time_created, time_updated, data)
            VALUES ('\(id)', '\(session)', 'assistant', \(created), \(updated ?? created), '\(data)')
            """)
        }

        func writeLegacy(_ id: String, at created: Int64 = now, tokens: String) throws {
            let data = #"{"role":"assistant","time":{"created":\#(created)},"modelID":"gpt-test","providerID":"openai","cost":0,"tokens":\#(tokens)}"#
            try execute("""
            INSERT INTO message (id, session_id, time_created, time_updated, data)
            VALUES ('\(id)', 's1', \(created), \(created), '\(data)')
            """)
        }

        func summary() -> UsageSummaryMetrics {
            let snapshot = scanner.scan(source: source, pricing: OpenCodeScannerTests.pricing)
            return UsageAggregator.summarize(dailyByDate: snapshot.dailyByDate, windowDays: 30)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    private static let now = UsageCacheStore.timestampMs(from: Date())

    /// $1 per million tokens of any kind for `gpt-test`, twice that for its fast tier.
    private static let pricing = PricingCatalog(customRates: ["gpt-test": 1.0, "gpt-test-fast": 2.0].map {
        CustomModelRate(
            model: $0.key, inputPerMillion: $0.value, outputPerMillion: $0.value,
            cacheWritePerMillion: $0.value, cacheReadPerMillion: $0.value
        )
    })

    private static func tokens(_ input: Int, _ output: Int, reasoning: Int = 0, read: Int = 0, write: Int = 0) -> String {
        #"{"input":\#(input),"output":\#(output),"reasoning":\#(reasoning),"cache":{"read":\#(read),"write":\#(write)}}"#
    }

    @Test("Counts reasoning as output and keeps cache reads and writes apart")
    func tokenMapping() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("m1", tokens: Self.tokens(100, 20, reasoning: 30, read: 400, write: 5))

        let usage = fixture.summary().windowTokenBreakdown
        #expect(usage == TokenUsage(input: 100, output: 50, cacheWrite5m: 5, cacheRead: 400))
    }

    @Test("Copies in the legacy table and in forked sessions count once")
    func deduplication() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("m1", tokens: Self.tokens(100, 20))
        try fixture.writeLegacy("m1", tokens: Self.tokens(100, 20))
        try fixture.write("m1-fork", session: "s2", tokens: Self.tokens(100, 20))
        try fixture.writeLegacy("m0", at: Self.now - 1, tokens: Self.tokens(7, 3))

        let summary = fixture.summary()
        #expect(summary.windowRequestCount == 2)
        #expect(summary.windowTokens == 130)
    }

    @Test("Reads databases that only have one of the tables", arguments: ["session_message", "message"])
    func singleTable(table: String) throws {
        let fixture = try Fixture(tables: [table])
        defer { fixture.cleanUp() }
        if table == "message" {
            try fixture.writeLegacy("m1", tokens: Self.tokens(100, 20))
        } else {
            try fixture.write("m1", tokens: Self.tokens(100, 20))
        }
        #expect(fixture.summary().windowTokens == 120)
    }

    @Test("Prefers recorded costs, estimates subscriptions, and keeps free models free")
    func costs() throws {
        let million = Self.tokens(1_000_000, 0)
        let cases: [(model: String, recorded: Double, tier: String, expected: Double)] = [
            ("gpt-test", 0.25, "default", 0.25),
            ("gpt-test", 0, "default", 1),
            ("gpt-test", 0, "priority", 2),
            ("gpt-test-free", 0, "default", 0)
        ]
        for item in cases {
            let fixture = try Fixture()
            defer { fixture.cleanUp() }
            try fixture.write("m1", model: item.model, tokens: million, cost: item.recorded, tier: item.tier)
            let summary = fixture.summary()
            #expect(abs(summary.windowCostUSD - item.expected) < 0.000_001)
            #expect(summary.hasWindowCost && !summary.hasUnpricedModels)
        }
    }

    @Test("Skips claude-agent responses, which Claude's own logs already contain")
    func claudeAgent() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("m1", provider: "claude-agent", model: "opus", tokens: Self.tokens(100, 20))
        #expect(fixture.summary().windowRequestCount == 0)
    }

    @Test("Picks up responses as they finish and keeps the usage of deleted sessions")
    func incrementalSync() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        try fixture.write("m1", tokens: Self.tokens(100, 20))
        try fixture.write("m2", at: Self.now + 1, tokens: nil)
        #expect(fixture.summary().windowTokens == 120)

        try fixture.write("m2", at: Self.now + 1, updated: Self.now + 2, tokens: Self.tokens(10, 5))
        #expect(fixture.summary().windowTokens == 135)

        try fixture.execute("DELETE FROM session_message")
        try fixture.write("m3", session: "s2", at: Self.now + 3, tokens: Self.tokens(1, 1))
        #expect(fixture.summary().windowTokens == 137)
    }

    @Test("Discovers the default data directory, and warns when a source has no database")
    func discovery() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-Home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let data = home.appendingPathComponent(".local/share/opencode")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        #expect(AccountConfigManager.discoverDefaultSources(homeDirectory: home).isEmpty)

        let source = TrackedSource(id: "opencode:empty", provider: .opencode, displayName: "Empty", path: data.path)
        let store = UsageCacheStore(databaseURL: home.appendingPathComponent("usage_cache.sqlite"))
        #expect(OpenCodeScanner(cacheStore: store).scan(source: source).warning == .missingOpenCodeDatabase)

        try Data().write(to: data.appendingPathComponent("opencode.db"))
        #expect(AccountConfigManager.discoverDefaultSources(homeDirectory: home).map(\.id) == ["opencode:default"])
    }
}
