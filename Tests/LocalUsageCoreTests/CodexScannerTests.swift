import Foundation
import Testing
@testable import LocalUsageCore

@Suite("CodexScanner")
struct CodexScannerTests {
    /// A temporary Codex home with its own usage cache.
    private struct Fixture {
        let root: URL
        let store: UsageCacheStore
        let scanner: CodexScanner
        let source: TrackedSource

        init() throws {
            root = FileManager.default.temporaryDirectory
                .appendingPathComponent("LocalUsage-CodexTests-\(UUID().uuidString)", isDirectory: true)
            for folder in ["sessions/2026/12/29", "archived_sessions"] {
                try FileManager.default.createDirectory(
                    at: root.appendingPathComponent(folder), withIntermediateDirectories: true
                )
            }
            store = UsageCacheStore(databaseURL: root.appendingPathComponent("usage_cache.sqlite"))
            scanner = CodexScanner(cacheStore: store)
            source = TrackedSource(id: "codex:test", provider: .codex, displayName: "Codex Test", path: root.path)
        }

        var sessionFile: URL { root.appendingPathComponent("sessions/2026/12/29/rollout-a.jsonl") }
        var archivedFile: URL { root.appendingPathComponent("archived_sessions/rollout-a.jsonl") }

        func write(_ lines: [String], to url: URL? = nil) throws {
            try (lines.joined(separator: "\n") + "\n").write(to: url ?? sessionFile, atomically: true, encoding: .utf8)
        }

        func summary() -> UsageSummaryMetrics {
            UsageAggregator.summarize(dailyByDate: scanner.scan(source: source).dailyByDate, windowDays: 30)
        }

        func cleanUp() { try? FileManager.default.removeItem(at: root) }
    }

    private static func iso(_ offset: TimeInterval = 0) -> String {
        ISO8601DateFormatter().string(from: Date().addingTimeInterval(offset))
    }

    private func turn(_ model: String) -> String {
        #"{"timestamp":"\#(Self.iso())","ordinal":1,"type":"turn_context","payload":{"turn_id":"t","model":"\#(model)"}}"#
    }

    private func tier(_ tier: String) -> String {
        #"{"timestamp":"\#(Self.iso())","ordinal":1,"type":"event_msg","payload":{"type":"thread_settings_applied","thread_settings":{"service_tier":"\#(tier)"}}}"#
    }

    private func counts(input: Int, cached: Int, output: Int) -> String {
        #"{"input_tokens":\#(input),"cached_input_tokens":\#(cached),"cache_write_input_tokens":0,"output_tokens":\#(output),"reasoning_output_tokens":0,"total_tokens":\#(input + output)}"#
    }

    private func record(_ id: String, input: Int, cached: Int = 0, output: Int) -> String {
        #"{"timestamp":"\#(Self.iso())","ordinal":2,"type":"token_usage_record","payload":{"response_id":"\#(id)","usage":\#(counts(input: input, cached: cached, output: output))}}"#
    }

    private func tokenCount(
        total: String, last: String, at timestamp: String = iso(), limits: String = "null"
    ) -> String {
        #"{"timestamp":"\#(timestamp)","ordinal":3,"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":\#(total),"last_token_usage":\#(last)},"rate_limits":\#(limits)}}"#
    }

    private func limits(id: String = "codex", used: Double, resetsIn: TimeInterval) -> String {
        let reset = Int(Date().addingTimeInterval(resetsIn).timeIntervalSince1970)
        return #"{"limit_id":"\#(id)","primary":{"used_percent":\#(used),"window_minutes":300,"resets_at":\#(reset)},"secondary":null}"#
    }

    @Test("Usage records win over the token_count event for the same response")
    func usageRecordsAreNotDoubleCounted() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = counts(input: 1_000, cached: 800, output: 50)
        try fixture.write([
            turn("gpt-6.1-sol"),
            record("r1", input: 1_000, cached: 800, output: 50),
            tokenCount(total: first, last: first),
            turn("gpt-6-luna"),
            record("r2", input: 200, output: 10),
            tokenCount(total: counts(input: 1_200, cached: 800, output: 60), last: counts(input: 200, cached: 0, output: 10))
        ])

        let summary = fixture.summary()
        #expect(summary.windowTokens == 1_260)
        #expect(summary.windowRequestCount == 2)
        #expect(Set(summary.modelBreakdown.map(\.model)) == ["gpt-6.1-sol", "gpt-6-luna"])
        let sol = try #require(summary.modelBreakdown.first { $0.model == "gpt-6.1-sol" })
        #expect(sol.tokens.input == 200)
        #expect(sol.tokens.cacheRead == 800)
        #expect(sol.isPriced)
    }

    @Test("Older logs fall back to token_count and skip repeated totals")
    func tokenCountFallback() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let first = counts(input: 100, cached: 0, output: 10)
        try fixture.write([
            turn("gpt-6.1-sol"),
            tokenCount(total: first, last: first, at: Self.iso(-20)),
            tokenCount(total: first, last: first, at: Self.iso(-10)),
            tokenCount(total: counts(input: 300, cached: 0, output: 30), last: counts(input: 200, cached: 0, output: 20))
        ])

        let summary = fixture.summary()
        #expect(summary.windowTokens == 330)
        #expect(summary.windowRequestCount == 2)
    }

    @Test("Appended, archived and deleted sessions count each response once")
    func sessionLifecycle() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let lines = [turn("gpt-6.1-sol"), record("r1", input: 100, output: 10)]
        try fixture.write(lines)
        #expect(fixture.summary().windowTokens == 110)

        // The model announced before the already indexed part still applies to appended lines.
        try fixture.write(lines + [record("r2", input: 200, output: 20)])
        let appended = fixture.summary()
        #expect(appended.windowTokens == 330)
        #expect(appended.modelBreakdown.map(\.model) == ["gpt-6.1-sol"])

        try FileManager.default.moveItem(at: fixture.sessionFile, to: fixture.archivedFile)
        #expect(fixture.summary().windowTokens == 330)

        try FileManager.default.removeItem(at: fixture.archivedFile)
        #expect(fixture.summary().windowTokens == 330)
    }

    @Test("Priority-tier requests use the fast price")
    func priorityTierPricing() throws {
        let standard = try Fixture()
        let priority = try Fixture()
        defer { standard.cleanUp(); priority.cleanUp() }
        let usage = [turn("gpt-6.1-sol"), record("r1", input: 100_000, output: 1_000)]
        try standard.write([tier("default")] + usage)
        try priority.write([tier("priority")] + usage)

        let base = standard.summary().windowCostUSD
        #expect(base > 0)
        #expect(abs(priority.summary().windowCostUSD - base * 2) < 1e-9)
    }

    @Test("Limits come from the newest codex event and survive rescans")
    func recordedLimits() throws {
        let fixture = try Fixture()
        defer { fixture.cleanUp() }
        let usage = counts(input: 1, cached: 0, output: 1)
        try fixture.write([
            tokenCount(total: usage, last: usage, at: Self.iso(-60), limits: limits(used: 10, resetsIn: 3_600)),
            tokenCount(total: usage, last: usage, at: Self.iso(-30), limits: limits(used: 25, resetsIn: 3_600)),
            tokenCount(total: usage, last: usage, limits: limits(id: "other", used: 90, resetsIn: 3_600))
        ])
        for _ in 0..<2 {
            let recorded = try #require(fixture.scanner.scan(source: fixture.source).recordedLimits)
            #expect(recorded.windows.map(\.id) == ["five_hour"])
            #expect(recorded.windows.first?.usedFraction == 0.25)
        }

        // A newer session without limits, then one with older limits, leave the newest in place.
        try fixture.write(
            [tokenCount(total: usage, last: usage, at: Self.iso(-90), limits: limits(used: 80, resetsIn: 60))],
            to: fixture.archivedFile
        )
        #expect(fixture.scanner.scan(source: fixture.source).recordedLimits?.windows.first?.usedFraction == 0.25)
    }

    @Test("A window is empty again once its reset time has passed")
    func limitsReset() {
        let now = Date()
        let limits = RecordedAccountLimits(
            windows: [
                QuotaWindow(id: "five_hour", usedFraction: 0.9, resetsAt: now.addingTimeInterval(-1)),
                QuotaWindow(id: "seven_day", usedFraction: 0.4, resetsAt: now.addingTimeInterval(60))
            ],
            recordedAt: now.addingTimeInterval(-600)
        )
        #expect(limits.windows(at: now).map(\.usedFraction) == [0, 0.4])
        #expect(QuotaWindow(minutes: 299, usedPercent: 0, resetsAtSeconds: nil).id == "five_hour")
        #expect(QuotaWindow(minutes: 43_200, usedPercent: 0, resetsAtSeconds: nil).rollingHours == 720)
    }

    @Test("Discovers Claude and Codex homes, and warns when a source has no logs")
    func discovery() throws {
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-Home-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        for folder in [".claude/projects", ".claude-work/projects", ".codex/sessions", ".codex-work/sessions", ".codex-empty"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent(folder), withIntermediateDirectories: true
            )
        }
        let sources = AccountConfigManager.discoverDefaultSources(homeDirectory: home)
        #expect(sources.map(\.id) == ["claude:default", "claude:work", "codex:default", "codex:work"])
        #expect(sources.map(\.displayName) == ["Claude (Default)", "Claude (Work)", "Codex (Default)", "Codex (Work)"])

        let store = UsageCacheStore(databaseURL: home.appendingPathComponent("usage_cache.sqlite"))
        let empty = TrackedSource(
            id: "codex:empty", provider: .codex, displayName: "Empty", path: home.appendingPathComponent(".codex-empty").path
        )
        #expect(CodexScanner(cacheStore: store).scan(source: empty).warning == .missingSessionsDirectory)
    }
}
