import Foundation
import SQLite3
import Testing
@testable import LocalUsageCore

@Suite("AntigravityScanner")
struct AntigravityScannerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-AGYTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func buildGenBlob(
        uuid: String? = nil,
        model: String,
        sysPrompt: UInt64 = 0,
        input: UInt64,
        output: UInt64,
        cacheRead: UInt64,
        embeddedTimestamp: UInt64? = nil
    ) -> Data {
        var usage = Data()
        if sysPrompt > 0 { usage.append(AntigravityProto.encodeVarintField(1, value: sysPrompt)) }
        if input > 0 { usage.append(AntigravityProto.encodeVarintField(2, value: input)) }
        if output > 0 { usage.append(AntigravityProto.encodeVarintField(3, value: output)) }
        if cacheRead > 0 { usage.append(AntigravityProto.encodeVarintField(5, value: cacheRead)) }

        var wrapped = Data()
        wrapped.append(AntigravityProto.encodeBytesField(4, payload: usage))
        wrapped.append(AntigravityProto.encodeBytesField(19, payload: Data(model.utf8)))
        if let ts = embeddedTimestamp {
            let wallClock = AntigravityProto.encodeVarintField(1, value: ts)
            let timing = AntigravityProto.encodeBytesField(4, payload: wallClock)
            wrapped.append(AntigravityProto.encodeBytesField(9, payload: timing))
        }

        var outer = Data()
        if let uuid {
            outer.append(AntigravityProto.encodeBytesField(4, payload: Data(uuid.utf8)))
        }
        outer.append(AntigravityProto.encodeBytesField(1, payload: wrapped))
        return outer
    }

    private func buildStepMeta(timestampSeconds: UInt64, linkedUUID: String) -> Data {
        let tsMsg = AntigravityProto.encodeVarintField(1, value: timestampSeconds)
        var meta = AntigravityProto.encodeBytesField(1, payload: tsMsg)
        meta.append(AntigravityProto.encodeBytesField(26, payload: Data(linkedUUID.utf8)))
        return meta
    }

    @Test("Legacy embedded timestamp and new steps.metadata UUID timestamp linkage")
    func legacyAndNewStepLinkedTimestampDecoding() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let convDir = root.appendingPathComponent("conversations", isDirectory: true)
        try FileManager.default.createDirectory(at: convDir, withIntermediateDirectories: true)

        let dbURL = convDir.appendingPathComponent("conv1.db")
        var db: OpaquePointer?
        #expect(sqlite3_open(dbURL.path, &db) == SQLITE_OK)

        let schema = """
        PRAGMA journal_mode=WAL;
        CREATE TABLE gen_metadata (idx INTEGER PRIMARY KEY, data BLOB);
        CREATE TABLE steps (idx INTEGER PRIMARY KEY, metadata BLOB);
        """
        #expect(sqlite3_exec(db, schema, nil, nil, nil) == SQLITE_OK)

        let nowSec = UInt64(Date().timeIntervalSince1970)
        let yesterdaySec = nowSec - 86_400

        let blobLegacy = buildGenBlob(
            model: "gemini-3.8-flash",
            sysPrompt: 200,
            input: 800,
            output: 500,
            cacheRead: 1000,
            embeddedTimestamp: yesterdaySec
        )
        let genUUID = "487d523a-4433-401b-87ea-4bb7485b8cae"
        let blobNew = buildGenBlob(
            uuid: genUUID,
            model: "synthetic-unpriced-model-v99",
            input: 10_000,
            output: 2_000,
            cacheRead: 50_000,
            embeddedTimestamp: nil
        )
        let stepMeta = buildStepMeta(timestampSeconds: nowSec, linkedUUID: genUUID)

        func insertBlob(table: String, col: String, idx: Int64, data: Data) {
            var stmt: OpaquePointer?
            sqlite3_prepare_v2(db, "INSERT INTO \(table) (idx, \(col)) VALUES (?1, ?2)", -1, &stmt, nil)
            sqlite3_bind_int64(stmt, 1, idx)
            _ = data.withUnsafeBytes { raw in
                sqlite3_bind_blob(stmt, 2, raw.baseAddress, Int32(data.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            #expect(sqlite3_step(stmt) == SQLITE_DONE)
            sqlite3_finalize(stmt)
        }

        insertBlob(table: "gen_metadata", col: "data", idx: 0, data: blobLegacy)
        insertBlob(table: "gen_metadata", col: "data", idx: 1, data: blobNew)
        insertBlob(table: "steps", col: "metadata", idx: 0, data: stepMeta)
        // Close DB so WAL -shm is cleaned up, reproducing closed Antigravity conversation DBs.
        sqlite3_close(db)
        db = nil

        let scanner = AntigravityScanner()
        let source = TrackedSource(id: "agy:test", provider: .antigravity, displayName: "AGY Test", path: root.path)
        let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
        let summary = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31)

        #expect(summary.windowTokens == 64_500)
        #expect(summary.todayTokens == 62_000)
        #expect(summary.hasUnpricedModels)
        #expect(summary.hasWindowCost)

        let customPricing = PricingCatalog(customRates: [
            CustomModelRate(model: "synthetic-unpriced-model-v99", inputPerMillion: 2.0, outputPerMillion: 12.0, cacheReadPerMillion: 0.2)
        ])
        let snapCustom = scanner.scan(source: source, daysBack: 31, pricing: customPricing)
        let sumCustom = UsageAggregator.summarize(dailyByDate: snapCustom.dailyByDate, windowDays: 31)
        #expect(sumCustom.hasTodayCost)
        #expect(sumCustom.todayCostUSD > 0.05)
    }
}
