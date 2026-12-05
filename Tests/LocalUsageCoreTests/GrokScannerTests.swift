import Foundation
import Testing
@testable import LocalUsageCore

@Suite("GrokScanner")
struct GrokScannerTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-GrokTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.string(from: date)
    }

    @Test("Splits turns by model and day without double-counting cache or session totals")
    func splitsTurnsByModelAndDay() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let sessionDir = root.appendingPathComponent("agent-host/sessions/sess-1", isDirectory: true)
        try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

        let now = Date()
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: now) ?? now.addingTimeInterval(-86_400)
        let todayKey = DateUtils.localDayKey(from: now)
        let yesterdayKey = DateUtils.localDayKey(from: yesterday)
        let json = """
        {
          "session": {"inputTokens": 999999, "outputTokens": 999999, "totalTokens": 1999998},
          "turns": [
            {
              "endedAt": "\(iso(now))",
              "inputTokens": 1200,
              "outputTokens": 70,
              "cachedReadTokens": 450,
              "cacheCreationTokens": 100,
              "modelCalls": 4,
              "primaryModelId": "grok-4.7",
              "modelUsage": {
                "grok-4.7": {
                  "inputTokens": 1000,
                  "outputTokens": 50,
                  "cachedReadTokens": 400,
                  "cacheCreationTokens": 100,
                  "modelCalls": 3
                },
                "default": {
                  "inputTokens": 200,
                  "outputTokens": 20,
                  "cachedReadTokens": 50,
                  "cacheCreationTokens": 0,
                  "modelCalls": 1
                }
              }
            },
            {
              "endedAt": "\(iso(now))",
              "inputTokens": 0,
              "outputTokens": 0,
              "cachedReadTokens": 0,
              "cacheCreationTokens": 0,
              "modelCalls": 0
            },
            {
              "endedAt": "\(iso(yesterday))",
              "inputTokens": 300,
              "outputTokens": 10,
              "cachedReadTokens": 100,
              "cacheCreationTokens": 0,
              "modelCalls": 2,
              "primaryModelId": "grok-4.7"
            }
          ]
        }
        """
        try json.write(to: sessionDir.appendingPathComponent("usage.json"), atomically: true, encoding: .utf8)

        let scanner = GrokScanner()
        let source = TrackedSource(id: "grok:test", provider: .grok, displayName: "Grok", path: root.path)
        let snap = scanner.scan(source: source, daysBack: 31, pricing: .bundled, now: now)
        let summary = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: 31, endingOn: now)

        let today = snap.dailyByDate[todayKey]
        let prior = snap.dailyByDate[yesterdayKey]
        let priced = today?.models["grok-4.7"]
        let unpriced = today?.models["default"]

        #expect(snap.warning == nil)
        #expect(today?.tokens.total == 1270)
        #expect(priced?.tokens.input == 500)
        #expect(priced?.tokens.cacheRead == 400)
        #expect(priced?.tokens.cacheWrite5m == 100)
        #expect(priced?.tokens.output == 50)
        #expect(priced?.requestCount == 3)
        #expect(priced?.hasCost == true)
        #expect(unpriced?.tokens.total == 220)
        #expect(unpriced?.requestCount == 1)
        #expect(unpriced?.hasCost == false)
        #expect(prior?.tokens.total == 310)
        #expect(prior?.models["grok-4.7"]?.requestCount == 2)
        #expect(summary.windowTokens == 1580)
        #expect(summary.windowRequestCount == 6)
        #expect(summary.hasWindowCost)
        #expect(summary.hasUnpricedModels)
        #expect(abs(summary.windowCostUSD - 0.00221) < 0.0000001)

        let sessionsPath = root.appendingPathComponent("agent-host/sessions").path
        let viaSessions = scanner.scan(
            source: TrackedSource(id: "grok:sessions", provider: .grok, displayName: "Grok", path: sessionsPath),
            daysBack: 31,
            pricing: .bundled,
            now: now
        )
        #expect(viaSessions.dailyByDate[todayKey]?.tokens.total == 1270)
    }

    @Test("Warns when the sessions directory is missing")
    func warnsWhenSessionsDirectoryIsMissing() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let snap = GrokScanner().scan(
            source: TrackedSource(id: "grok:missing", provider: .grok, displayName: "Grok", path: root.path),
            daysBack: 7
        )
        #expect(snap.warning == .missingSessionsDirectory)
        #expect(snap.dailyByDate.isEmpty)
    }

    @Test("Discovers the default Grok home and labeled extras")
    func discoversGrokHomes() throws {
        let home = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: home) }

        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".grok/agent-host/sessions"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".grok-work/agent-host/sessions"),
            withIntermediateDirectories: true
        )
        try FileManager.default.createDirectory(
            at: home.appendingPathComponent(".grok-empty"),
            withIntermediateDirectories: true
        )

        let grok = AccountConfigManager.discoverDefaultSources(homeDirectory: home)
            .filter { $0.provider == .grok }
            .sorted { $0.id < $1.id }

        #expect(grok.map(\.id) == ["grok:default", "grok:work"])
        #expect(grok.map(\.displayName) == ["Grok", "Grok (Work)"])
    }
}
