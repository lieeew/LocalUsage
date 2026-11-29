import Foundation
import Testing
@testable import LocalUsageCore

@Suite("ClaudeScanner")
struct ClaudeScannerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-ClaudeTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    @Test("Streaming dedup and advisor_message iterations")
    func streamingDedupAndAdvisorIterations() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let projDir = root.appendingPathComponent("projects/demo", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)

        let nowISO = ISO8601DateFormatter().string(from: Date())
        let jsonl = """
        {"timestamp":"\(nowISO)","requestId":"req_1","isSidechain":false,"message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":50,"cache_read_input_tokens":2000}}}
        {"timestamp":"\(nowISO)","requestId":"req_1","isSidechain":false,"message":{"id":"msg_1","model":"claude-opus-5-5","usage":{"input_tokens":1000,"output_tokens":400,"cache_read_input_tokens":2000,"iterations":[{"type":"advisor_message","model":"claude-opus-5","input_tokens":500,"output_tokens":100}]}}}
        """
        try jsonl.write(to: projDir.appendingPathComponent("session.jsonl"), atomically: true, encoding: .utf8)

        let scanner = ClaudeScanner()
        let source = TrackedSource(id: "claude:test", provider: .claude, displayName: "Claude Test", path: root.path)
        let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled)
        let summary = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31)

        // Parent deduped to output=400 (total=3400) + advisor (total=600) = 4000 tokens
        #expect(summary.windowTokens == 4000)
        #expect(summary.hasWindowCost)
        #expect(summary.windowCostUSD > 0)
        #expect(summary.modelBreakdown.count == 2)
    }

    @Test("Multi-account isolation and unpriced model retention")
    func multiAccountIsolationAndUnpricedRetention() throws {
        let rootA = try makeTempDir()
        let rootB = try makeTempDir()
        defer {
            try? FileManager.default.removeItem(at: rootA)
            try? FileManager.default.removeItem(at: rootB)
        }

        let projA = rootA.appendingPathComponent("projects/p1", isDirectory: true)
        let projB = rootB.appendingPathComponent("projects/p2", isDirectory: true)
        try FileManager.default.createDirectory(at: projA, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projB, withIntermediateDirectories: true)

        let nowISO = ISO8601DateFormatter().string(from: Date())
        let lineA = #"{"timestamp":"\#(nowISO)","requestId":"rA","message":{"id":"mA","model":"claude-opus-5-5","usage":{"input_tokens":2000,"output_tokens":500}}}"#
        let lineB = #"{"timestamp":"\#(nowISO)","requestId":"rB","message":{"id":"mB","model":"claude-future-unpriced-9","usage":{"input_tokens":7000,"output_tokens":1000}}}"#
        try lineA.write(to: projA.appendingPathComponent("a.jsonl"), atomically: true, encoding: .utf8)
        try lineB.write(to: projB.appendingPathComponent("b.jsonl"), atomically: true, encoding: .utf8)

        let scanner = ClaudeScanner()
        let snapA = scanner.scan(source: TrackedSource(id: "cA", provider: .claude, displayName: "A", path: rootA.path))
        let snapB = scanner.scan(source: TrackedSource(id: "cB", provider: .claude, displayName: "B", path: rootB.path))

        let sumA = UsageAggregator.summarize(dailyByDate: snapA.dailyByDate, windowDays: 31)
        let sumB = UsageAggregator.summarize(dailyByDate: snapB.dailyByDate, windowDays: 31)

        #expect(sumA.windowTokens == 2500)
        #expect(sumB.windowTokens == 8000)
        #expect(sumB.hasUnpricedModels)
        #expect(!sumB.hasWindowCost)
    }
}
