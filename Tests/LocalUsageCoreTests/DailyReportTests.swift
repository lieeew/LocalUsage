import Foundation
import Testing
@testable import LocalUsageCore

@Suite("DailyReport")
struct DailyReportTests {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return cal
    }()

    private var now: Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 29, hour: 18))!
    }

    private func snapshot(_ provider: ProviderKind, id: String, days: [String: [(String, Int64, Double?)]]) -> SourceUsageSnapshot {
        var daily: [String: DailyUsageRecord] = [:]
        for (key, events) in days {
            var rec = DailyUsageRecord(date: key)
            for (model, tokens, cost) in events {
                rec.record(model: model, tokens: TokenUsage(input: tokens / 2, output: tokens - tokens / 2), cost: cost)
            }
            daily[key] = rec
        }
        let source = TrackedSource(id: id, provider: provider, displayName: id, path: "/tmp/\(id)")
        return SourceUsageSnapshot(source: source, accuracy: .exactLocalLog, dailyByDate: daily)
    }

    @Test("Compares today with yesterday and picks favourite model and provider")
    func comparesAndRanks() {
        let claude = snapshot(.claude, id: "c", days: [
            "2026-11-29": [("claude-opus", 600, 3.0), ("claude-sonnet", 200, 0.5)],
            "2026-11-28": [("claude-opus", 500, 2.0)]
        ])
        let cursor = snapshot(.cursor, id: "u", days: [
            "2026-11-29": [("gpt-5", 200, 0.5), ("unattributed", 0, nil)]
        ])
        let report = DailyReport.build(snapshots: [claude, cursor], now: now, calendar: calendar)

        #expect(report.dateKey == "2026-11-29")
        #expect(report.today.tokens.total == 1000)
        #expect(report.yesterday.tokens.total == 500)
        #expect(report.tokenDeltaPercent == 100)
        #expect(report.costDeltaPercent == 100)
        #expect(report.requestDeltaPercent == 300)
        #expect(report.outputRatio == 1)
        #expect(report.favoriteModel?.model == "claude-opus")
        #expect(report.favoriteModel?.share == 0.6)
        #expect(report.favoriteModel?.hasCost == true)
        #expect(!report.topModels.contains { $0.model == "unattributed" })
        #expect(report.providerShares.map(\.provider) == [.claude, .cursor])
        #expect(report.favoriteProvider?.share == 0.8)
        #expect(report.streakDays == 2)
        #expect(report.last7Days.count == 7)
        #expect(report.last7Days.last?.dateKey == "2026-11-29")
        #expect(report.last7Days.last?.tokens == 1000)
        #expect(!report.isEmpty)
    }

    @Test("Missing yesterday yields nil deltas; idle today is empty")
    func emptyAndNilDeltas() {
        let only = snapshot(.claude, id: "c", days: ["2026-11-29": [("m", 100, nil)]])
        let report = DailyReport.build(snapshots: [only], now: now, calendar: calendar)
        #expect(report.tokenDeltaPercent == nil)
        #expect(report.costDeltaPercent == nil)
        #expect(report.requestDeltaPercent == nil)
        #expect(report.topModels.first?.hasCost == false)
        #expect(report.streakDays == 1)

        let empty = DailyReport.build(snapshots: [], now: now, calendar: calendar)
        #expect(empty.isEmpty)
        #expect(empty.streakDays == 0)
        #expect(empty.favoriteModel == nil)
        #expect(empty.cacheHitRate == nil)
        #expect(empty.outputRatio == nil)
    }

    @Test("Legacy config JSON decodes daily report defaults")
    func legacyConfigDefaults() throws {
        let json = #"{"sources":[],"refreshIntervalSeconds":60}"#
        let config = try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8))
        #expect(config.dailyReportEnabled)
        #expect(config.dailyReportMinutes == 18 * 60)

        var custom = AppConfig()
        custom.dailyReportMinutes = 17 * 60 + 45
        custom.dailyReportEnabled = false
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(custom))
        #expect(decoded.dailyReportMinutes == 17 * 60 + 45)
        #expect(!decoded.dailyReportEnabled)
    }

    @Test("Menu bar metric defaults to cost and round-trips")
    func menuBarMetricConfig() throws {
        let json = #"{"sources":[],"refreshIntervalSeconds":60}"#
        #expect(try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8)).menuBarMetric == .cost)

        var custom = AppConfig()
        custom.menuBarMetric = .tokens
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(custom))
        #expect(decoded.menuBarMetric == .tokens)
    }

    @Test("Menu bar provider order defaults, round-trips, and stays complete")
    func menuBarProviderOrderConfig() throws {
        func order(_ json: String) throws -> [ProviderKind] {
            try JSONDecoder().decode(AppConfig.self, from: Data(json.utf8)).menuBarProviderOrder
        }
        #expect(try order("{}") == ProviderKind.allCases)
        // Removed providers and duplicates are dropped; missing ones are appended.
        #expect(try order(#"{"menuBarProviderOrder":["cursor","grok","claude","cursor"]}"#)
            == [.cursor, .claude, .codex, .opencode, .antigravity])

        var custom = AppConfig()
        custom.menuBarProviderOrder.move(.opencode, to: .claude)
        let decoded = try JSONDecoder().decode(AppConfig.self, from: JSONEncoder().encode(custom))
        #expect(decoded.menuBarProviderOrder == [.opencode, .claude, .codex, .antigravity, .cursor])
    }

    @Test("Moving a provider takes the target's place in both directions")
    func moveProvider() {
        var order: [ProviderKind] = [.claude, .codex, .opencode, .cursor]
        order.move(.claude, to: .opencode)
        #expect(order == [.codex, .opencode, .claude, .cursor])
        order.move(.cursor, to: .codex)
        #expect(order == [.cursor, .codex, .opencode, .claude])
        order.move(.codex, to: .codex)
        order.move(.antigravity, to: .codex)
        #expect(order == [.cursor, .codex, .opencode, .claude])
    }
}
