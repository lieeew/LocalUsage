import Foundation
import SQLite3
import Testing
@testable import LocalUsageCore

@Suite("CursorLocalScanner")
struct CursorScannerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-CursorTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Offline transcripts, ai-code-tracking, state.vscdb dailyStats, and CSV merge")
    func offlineTranscriptsTrackingAndCSVMerge() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let convId = "conv-1234"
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
        let scanner = CursorLocalScanner()
        let source = TrackedSource(id: "cursor:test", provider: .cursor, displayName: "Cursor", path: root.path)
        let snapOffline = scanner.scan(source: source, stateDBPathOverride: stateDB.path, csvCacheURL: csvCache)

        #expect(snapOffline.accuracy == .estimatedOffline)
        let sumOffline = UsageAggregator.summarize(dailyByDate: snapOffline.dailyByDate, windowDays: 31)
        #expect(sumOffline.todayTokens == 300)
        #expect(snapOffline.cursorExtras?.dailyLines.first?.totalAcceptedLines == 105)
        #expect(snapOffline.cursorExtras?.commitSummary.scoredCommitCount == 1)
        #expect(abs((snapOffline.cursorExtras?.commitSummary.aiSharePercent ?? 0) - 90.0) < 0.1)

        let csvFile = root.appendingPathComponent("usage.csv")
        let csvText = """
        Date,Kind,Model,Max Mode,Input (w/ Cache Write),Input (w/o Cache Write),Cache Read,Output Tokens,Total Tokens,Cost
        "\(todayKey)T10:00:00.000Z","Included","grok-4.7","No","5000","1000","20000","2000","28000","$1.42"
        """
        try csvText.write(to: csvFile, atomically: true, encoding: .utf8)
        let imported1 = try CursorCSVImporter.importAndMerge(csvURL: csvFile, cacheURL: csvCache)
        let imported2 = try CursorCSVImporter.importAndMerge(csvURL: csvFile, cacheURL: csvCache)
        #expect(imported1.count == 1)
        #expect(imported2.count == 1)

        let snapHybrid = scanner.scan(source: source, stateDBPathOverride: stateDB.path, csvCacheURL: csvCache)
        let sumHybrid = UsageAggregator.summarize(dailyByDate: snapHybrid.dailyByDate, windowDays: 31)
        #expect(sumHybrid.todayTokens == 28_000)
        #expect(abs(sumHybrid.todayCostUSD - 1.42) < 0.001)
    }
}
