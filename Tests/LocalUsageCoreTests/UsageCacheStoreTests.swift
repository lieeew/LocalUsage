import Foundation
import SQLite3
import Testing
@testable import LocalUsageCore

@Suite("UsageCacheStore")
struct UsageCacheStoreTests {
    private func makeTempDir(_ label: String = "CacheTests") throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-\(label)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func buildGenBlob(
        model: String,
        input: UInt64,
        output: UInt64,
        cacheRead: UInt64,
        embeddedTimestamp: UInt64
    ) -> Data {
        var usage = Data()
        if input > 0 { usage.append(AntigravityProto.encodeVarintField(2, value: input)) }
        if output > 0 { usage.append(AntigravityProto.encodeVarintField(3, value: output)) }
        if cacheRead > 0 { usage.append(AntigravityProto.encodeVarintField(5, value: cacheRead)) }

        var wrapped = Data()
        wrapped.append(AntigravityProto.encodeBytesField(4, payload: usage))
        wrapped.append(AntigravityProto.encodeBytesField(19, payload: Data(model.utf8)))
        let wallClock = AntigravityProto.encodeVarintField(1, value: embeddedTimestamp)
        let timing = AntigravityProto.encodeBytesField(4, payload: wallClock)
        wrapped.append(AntigravityProto.encodeBytesField(9, payload: timing))

        return AntigravityProto.encodeBytesField(1, payload: wrapped)
    }

    @Test("Claude cold-restart persistence, instant snapshot hydration, and archive retention")
    func claudeColdRestartAndArchiveRetention() throws {
        let root = try makeTempDir("ClaudePersist")
        defer { try? FileManager.default.removeItem(at: root) }

        let projDir = root.appendingPathComponent("projects/demo", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        let logFile = projDir.appendingPathComponent("session.jsonl")

        let nowISO = ISO8601DateFormatter().string(from: Date())
        let line1 = #"{"timestamp":"\#(nowISO)","requestId":"r1","isSidechain":false,"message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":200,"cache_read_input_tokens":500}}}"# + "\n"
        try line1.write(to: logFile, atomically: true, encoding: .utf8)

        let dbURL = root.appendingPathComponent("usage_cache.sqlite")
        let source = TrackedSource(id: "claude:persist", provider: .claude, displayName: "Claude Persist", path: root.path)

        // First launch: cold scan populates DB.
        do {
            let store = UsageCacheStore(databaseURL: dbURL)
            let scanner = ClaudeScanner(cacheStore: store)
            let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
            let sum = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31)
            #expect(sum.windowTokens == 1700)
            #expect(store.stats().indexedFileCount == 1)
            #expect(store.stats().archivedFileCount == 0)
        }

        // Second launch (fresh UsageCacheStore + ClaudeScanner): instant snapshot load + no-op fast path.
        do {
            let store = UsageCacheStore(databaseURL: dbURL)
            let hydrated = store.loadAnyCachedSnapshots(for: [source])
            #expect(hydrated.count == 1)
            let hydratedSum = UsageAggregator.summarize(dailyByDate: hydrated[0].dailyByDate, windowDays: 31)
            #expect(hydratedSum.windowTokens == 1700)

            let scanner = ClaudeScanner(cacheStore: store)
            let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
            let sum = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31)
            #expect(sum.windowTokens == 1700)
        }

        // Simulate upstream log cleanup (delete source .jsonl file): archive retention keeps usage.
        try FileManager.default.removeItem(at: logFile)
        do {
            let store = UsageCacheStore(databaseURL: dbURL)
            let scanner = ClaudeScanner(cacheStore: store)
            let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
            let sum = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31)
            #expect(sum.windowTokens == 1700)
            #expect(store.stats().archivedFileCount == 1)

            // Rebuild cache clears DB and resets to current empty disk state.
            store.clearAll()
            let rebuilt = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
            let rebuiltSum = UsageAggregator.summarize(dailyByDate: rebuilt.dailyByDate, windowDays: 31)
            #expect(rebuiltSum.windowTokens == 0)
            #expect(store.stats().indexedFileCount == 0)
        }
    }

    @Test("Claude incremental tail-append and rewrite fallback match uncached scan")
    func claudeTailAppendAndRewriteFallback() throws {
        let root = try makeTempDir("ClaudeTail")
        defer { try? FileManager.default.removeItem(at: root) }

        let projDir = root.appendingPathComponent("projects/demo", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        let logFile = projDir.appendingPathComponent("active.jsonl")

        let nowISO = ISO8601DateFormatter().string(from: Date())
        let initial = #"{"timestamp":"\#(nowISO)","requestId":"r1","isSidechain":false,"message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":50}}}"# + "\n"
        try initial.write(to: logFile, atomically: true, encoding: .utf8)

        let dbURL = root.appendingPathComponent("usage_cache.sqlite")
        let store = UsageCacheStore(databaseURL: dbURL)
        let cachedScanner = ClaudeScanner(cacheStore: store)
        let source = TrackedSource(id: "claude:tail", provider: .claude, displayName: "Tail", path: root.path)

        let snap1 = cachedScanner.scan(source: source, daysBack: 31, pricing: .bundled)
        #expect(UsageAggregator.summarize(dailyByDate: snap1.dailyByDate, windowDays: 31).windowTokens == 1050)

        // Append in-place (preserving inode): streaming update to m1 (output 50 -> 400) + brand new m2 (input 600, output 150).
        let appended = """
        {"timestamp":"\(nowISO)","requestId":"r1","isSidechain":false,"message":{"id":"m1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":400}}}
        {"timestamp":"\(nowISO)","requestId":"r2","isSidechain":false,"message":{"id":"m2","model":"claude-opus-5-5","usage":{"input_tokens":600,"output_tokens":150}}}
        """ + "\n"
        let handle = try FileHandle(forWritingTo: logFile)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(appended.utf8))
        try handle.close()

        let snapAfterAppend = cachedScanner.scan(source: source, daysBack: 31, pricing: .bundled)
        let uncachedSnap = ClaudeScanner().scan(source: source, daysBack: 31, pricing: .bundled)
        let sumAppend = UsageAggregator.summarize(dailyByDate: snapAfterAppend.dailyByDate, windowDays: 31)
        let sumUncached = UsageAggregator.summarize(dailyByDate: uncachedSnap.dailyByDate, windowDays: 31)
        #expect(sumAppend.windowTokens == 2150)
        #expect(sumAppend.windowTokens == sumUncached.windowTokens)
        #expect(sumAppend.windowRequestCount == sumUncached.windowRequestCount)

        // Rewrite/truncate file completely (new smaller content): should fall back to full replacement.
        let rewritten = #"{"timestamp":"\#(nowISO)","requestId":"r9","isSidechain":false,"message":{"id":"m9","model":"claude-opus-5-5","usage":{"input_tokens":300,"output_tokens":100}}}"# + "\n"
        try rewritten.write(to: logFile, atomically: true, encoding: .utf8)

        let snapAfterRewrite = cachedScanner.scan(source: source, daysBack: 31, pricing: .bundled)
        let sumRewrite = UsageAggregator.summarize(dailyByDate: snapAfterRewrite.dailyByDate, windowDays: 31)
        #expect(sumRewrite.windowTokens == 400)
        #expect(sumRewrite.windowRequestCount == 1)
    }

    @Test("Dynamic re-pricing from SQLite preserves per-request >200k long-context tier without disk rescan")
    func dynamicRepricingPreservesPerRequestLongContextTier() throws {
        let root = try makeTempDir("Reprice")
        defer { try? FileManager.default.removeItem(at: root) }

        let projDir = root.appendingPathComponent("projects/demo", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        let logFile = projDir.appendingPathComponent("longctx.jsonl")

        let nowISO = ISO8601DateFormatter().string(from: Date())
        // Two 120k-input requests (each <= 200k, sum = 240k > 200k) + one unpriced custom model request.
        let jsonl = """
        {"timestamp":"\(nowISO)","requestId":"r1","message":{"id":"m1","model":"custom-tier-model","usage":{"input_tokens":120000,"output_tokens":1000}}}
        {"timestamp":"\(nowISO)","requestId":"r2","message":{"id":"m2","model":"custom-tier-model","usage":{"input_tokens":120000,"output_tokens":1000}}}
        """ + "\n"
        try jsonl.write(to: logFile, atomically: true, encoding: .utf8)

        let dbURL = root.appendingPathComponent("usage_cache.sqlite")
        let store = UsageCacheStore(databaseURL: dbURL)
        let scanner = ClaudeScanner(cacheStore: store)
        let source = TrackedSource(id: "claude:reprice", provider: .claude, displayName: "Reprice", path: root.path)

        let snapUnpriced = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
        let sumUnpriced = UsageAggregator.summarize(dailyByDate: snapUnpriced.dailyByDate, windowDays: 31)
        #expect(!sumUnpriced.hasWindowCost)
        #expect(sumUnpriced.hasUnpricedModels)

        // Delete log file so any cost recalculation MUST come from SQLite events.
        try FileManager.default.removeItem(at: logFile)

        // Build snapshot override with a >200k tier rate (ia: 20.0 vs base i: 2.0).
        let overrideJSON = """
        {
          "updated_at": "2026-11-29",
          "sources": ["Test"],
          "models": {
            "custom-tier-model": { "i": 2.0, "o": 10.0, "cw": 2.0, "cr": 0.2, "ia": 20.0, "oa": 40.0 }
          }
        }
        """
        let tieredPricing = PricingCatalog(snapshotDataOverride: Data(overrideJSON.utf8))
        #expect(tieredPricing.fingerprint != PricingCatalog.bundled.fingerprint)

        let snapPriced = scanner.scan(source: source, daysBack: 31, pricing: tieredPricing)
        let sumPriced = UsageAggregator.summarize(dailyByDate: snapPriced.dailyByDate, windowDays: 31)
        // Each request has 120k input (<=200k), so base rate applies: 2 * (0.12*2 + 0.001*10) = 0.50 USD (NOT long-context 4.88 USD).
        #expect(sumPriced.hasWindowCost)
        #expect(abs(sumPriced.windowCostUSD - 0.50) < 0.0001)
    }

    @Test("Antigravity persistence across restarts, incremental DB update, and archive retention")
    func antigravityPersistenceAndUpdate() throws {
        let root = try makeTempDir("AGYPersist")
        defer { try? FileManager.default.removeItem(at: root) }
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)

        let convDB = convDir.appendingPathComponent("convA.db")
        let nowSec = UInt64(Date().timeIntervalSince1970)

        func writeConvDB(rows: [(Int64, Data)]) {
            var db: OpaquePointer?
            #expect(sqlite3_open(convDB.path, &db) == SQLITE_OK)
            let schema = """
            CREATE TABLE IF NOT EXISTS gen_metadata (idx INTEGER PRIMARY KEY, data BLOB);
            CREATE TABLE IF NOT EXISTS steps (idx INTEGER PRIMARY KEY, metadata BLOB);
            """
            #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)
            for (idx, blob) in rows {
                var stmt: OpaquePointer?
                sqlite3_prepare_v2(db, "INSERT OR REPLACE INTO gen_metadata (idx, data) VALUES (?1, ?2)", -1, &stmt, nil)
                sqlite3_bind_int64(stmt, 1, idx)
                _ = blob.withUnsafeBytes { raw in
                    sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(blob.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
                }
                #expect(sqlite3_step(stmt) == SQLITE_DONE)
                sqlite3_finalize(stmt)
            }
            sqlite3_close(db)
        }

        writeConvDB(rows: [
            (0, buildGenBlob(model: "gemini-3.8-flash", input: 1000, output: 500, cacheRead: 2000, embeddedTimestamp: nowSec))
        ])

        let cacheURL = root.appendingPathComponent("usage_cache.sqlite")
        let source = TrackedSource(id: "agy:persist", provider: .antigravity, displayName: "AGY Persist", path: root.path)

        do {
            let store = UsageCacheStore(databaseURL: cacheURL)
            let scanner = AntigravityScanner(cacheStore: store)
            let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
            #expect(UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31).windowTokens == 3500)
        }

        // Add a second generation row to convA.db and scan with a fresh scanner instance.
        writeConvDB(rows: [
            (1, buildGenBlob(model: "gemini-3.8-flash", input: 4000, output: 1000, cacheRead: 0, embeddedTimestamp: nowSec))
        ])

        do {
            let store = UsageCacheStore(databaseURL: cacheURL)
            let scanner = AntigravityScanner(cacheStore: store)
            let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
            #expect(UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31).windowTokens == 8500)
        }

        // Delete conversation DB on disk -> archived events remain preserved.
        try FileManager.default.removeItem(at: convDB)
        do {
            let store = UsageCacheStore(databaseURL: cacheURL)
            let scanner = AntigravityScanner(cacheStore: store)
            let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
            #expect(UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31).windowTokens == 8500)
            #expect(store.stats().archivedFileCount == 1)
        }
    }

    @Test("Cursor persistence across restarts and auxiliary DB cache invalidation")
    func cursorPersistenceAndAuxInvalidation() throws {
        let root = try makeTempDir("CursorPersist")
        defer { try? FileManager.default.removeItem(at: root) }

        let convId = "conv-cache-1"
        let txDir = root.appendingPathComponent("projects/demo/agent-transcripts/\(convId)", isDirectory: true)
        try FileManager.default.createDirectory(at: txDir, withIntermediateDirectories: true)
        let text400 = String(repeating: "a", count: 400)
        let txContent = """
        {"role":"user","message":{"content":[{"type":"text","text":"\(text400)"}]}}
        {"role":"assistant","message":{"content":[{"type":"text","text":"\(text400)\(text400)"}]}}
        """
        try txContent.write(to: txDir.appendingPathComponent("\(convId).jsonl"), atomically: true, encoding: .utf8)

        let trackDir = root.appendingPathComponent("ai-tracking", isDirectory: true)
        try FileManager.default.createDirectory(at: trackDir, withIntermediateDirectories: true)
        let trackDB = trackDir.appendingPathComponent("ai-code-tracking.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(trackDB.path, &db) == SQLITE_OK)
        let nowMs = Int64(Date().timeIntervalSince1970 * 1000)
        let sql = """
        CREATE TABLE ai_code_hashes (hash TEXT PRIMARY KEY, source TEXT, requestId TEXT, conversationId TEXT, timestamp INTEGER, model TEXT, createdAt INTEGER);
        INSERT INTO ai_code_hashes VALUES ('h1','composer','req1','\(convId)',\(nowMs),'grok-4.7',\(nowMs));
        CREATE TABLE scored_commits (commitHash TEXT, branchName TEXT, scoredAt INTEGER, linesAdded INTEGER, composerLinesAdded INTEGER, tabLinesAdded INTEGER, humanLinesAdded INTEGER);
        INSERT INTO scored_commits VALUES ('c1','main',\(nowMs),100,80,10,10);
        """
        #expect(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(db)

        let stateDB = root.appendingPathComponent("state.vscdb")
        var sdb: OpaquePointer?
        #expect(sqlite3_open(stateDB.path, &sdb) == SQLITE_OK)
        let todayKey = DateUtils.localDayKey(from: Date())
        let statsJSON = #"{"date":"\#(todayKey)","tabSuggestedLines":20,"tabAcceptedLines":15,"composerSuggestedLines":120,"composerAcceptedLines":90}"#
        let stateSQL = """
        CREATE TABLE ItemTable (key TEXT PRIMARY KEY, value TEXT);
        INSERT INTO ItemTable VALUES ('aiCodeTracking.dailyStats.v1.5.\(todayKey)', '\(statsJSON)');
        """
        #expect(sqlite3_exec(sdb, stateSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(sdb)

        let csvCache = root.appendingPathComponent("csv_cache.json")
        let cacheURL = root.appendingPathComponent("usage_cache.sqlite")
        let source = TrackedSource(id: "cursor:persist", provider: .cursor, displayName: "Cursor", path: root.path)

        do {
            let store = UsageCacheStore(databaseURL: cacheURL)
            let scanner = CursorLocalScanner(cacheStore: store)
            let snap = scanner.scan(source: source, stateDBPathOverride: stateDB.path, csvCacheURL: csvCache)
            #expect(UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31).todayTokens == 300)
            #expect(snap.cursorExtras?.dailyLines.first?.totalAcceptedLines == 105)
        }

        // Second fresh instance hits cached snapshot + aux cache cleanly.
        do {
            let store = UsageCacheStore(databaseURL: cacheURL)
            let scanner = CursorLocalScanner(cacheStore: store)
            let snap = scanner.scan(source: source, stateDBPathOverride: stateDB.path, csvCacheURL: csvCache)
            #expect(UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31).todayTokens == 300)
            #expect(snap.cursorExtras?.dailyLines.first?.totalAcceptedLines == 105)

            // Import CSV -> CSV stamp changes -> cache invalidates automatically and switches to hybrid CSV totals.
            let csvFile = root.appendingPathComponent("usage.csv")
            let csvText = """
            Date,Kind,Model,Max Mode,Input (w/ Cache Write),Input (w/o Cache Write),Cache Read,Output Tokens,Total Tokens,Cost
            "\(todayKey)T10:00:00.000Z","Included","grok-4.7","No","5000","1000","20000","2000","28000","$1.42"
            """
            try csvText.write(to: csvFile, atomically: true, encoding: .utf8)
            _ = try CursorCSVImporter.importAndMerge(csvURL: csvFile, cacheURL: csvCache)

            let snapHybrid = scanner.scan(source: source, stateDBPathOverride: stateDB.path, csvCacheURL: csvCache)
            #expect(snapHybrid.accuracy == .hybridOfflineAndCSV)
            #expect(UsageAggregator.summarize(dailyByDate: snapHybrid.dailyByDate, windowDays: 31).todayTokens == 28_000)
        }
    }

    @Test("Corrupt SQLite cache file self-heals cleanly")
    func corruptDBSelfHeals() throws {
        let root = try makeTempDir("CorruptDB")
        defer { try? FileManager.default.removeItem(at: root) }

        let dbURL = root.appendingPathComponent("usage_cache.sqlite")
        try Data("not a valid sqlite database file!".utf8).write(to: dbURL)

        let store = UsageCacheStore(databaseURL: dbURL)
        #expect(store.isAvailable)
        #expect(store.stats().indexedFileCount == 0)

        let source = TrackedSource(id: "claude:heal", provider: .claude, displayName: "Heal", path: root.path)
        let snap = SourceUsageSnapshot(source: source, accuracy: .exactLocalLog, dailyByDate: [:])
        store.saveSnapshot(snap, daysBack: 31, pricingFingerprint: "fp1", timezoneId: "UTC", dayKey: "2026-11-29")
        let loaded = store.loadCachedSnapshot(sourceId: source.id, daysBack: 31, pricingFingerprint: "fp1", timezoneId: "UTC", dayKey: "2026-11-29")
        #expect(loaded != nil)
    }
}
