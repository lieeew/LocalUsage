import Foundation
import Testing
@testable import LocalUsageCore

@Suite("PricingAndAggregator")
struct PricingAndAggregatorTests {
    @Test("Bundled pricing resolves latest local models")
    func bundledPricingResolvesLatestModels() {
        let catalog = PricingCatalog.bundled
        #expect(catalog.resolve("claude-opus-5-5") != nil)
        #expect(catalog.resolve("grok-4.7") != nil)
        #expect(catalog.resolve("gemini-3.8-flash") != nil)

        let cost = catalog.estimatedCostDollars(
            model: "claude-opus-5-5",
            tokens: TokenUsage(input: 1_000_000, output: 1_000_000)
        )
        #expect(cost != nil)
        #expect((cost ?? 0) > 10.0)
    }

    @Test("31-day summary latest tokens fallback and cumulative series")
    func aggregatorLatestTokensAndCumulativeCurve() {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let dayMinus2 = DateUtils.localDayKey(from: cal.date(byAdding: .day, value: -2, to: today)!, calendar: cal)
        let dayMinus1 = DateUtils.localDayKey(from: cal.date(byAdding: .day, value: -1, to: today)!, calendar: cal)

        let daily: [String: DailyUsageRecord] = [
            dayMinus2: DailyUsageRecord(
                date: dayMinus2,
                tokens: TokenUsage(input: 1000, output: 500),
                costUSD: 2.5,
                hasCost: true,
                requestCount: 3
            ),
            dayMinus1: DailyUsageRecord(
                date: dayMinus1,
                tokens: TokenUsage(input: 4000, output: 1000),
                costUSD: 7.5,
                hasCost: true,
                requestCount: 5
            )
        ]

        let summary = UsageAggregator.summarize(dailyByDate: daily, windowDays: 31, endingOn: today, calendar: cal)
        #expect(summary.dailyPoints.count == 31)
        #expect(summary.todayTokens == 0)
        #expect(summary.latestTokens == 5000)
        #expect(summary.latestTokensDateKey == dayMinus1)
        #expect(!summary.isLatestToday)
        #expect(summary.windowTokens == 6500)
        #expect(abs(summary.windowCostUSD - 10.0) < 0.0001)
        #expect(abs((summary.dailyPoints.last?.cumulativeCostUSD ?? 0) - 10.0) < 0.0001)
        #expect(summary.dailyPoints.last?.cumulativeTokens == 6500)
    }
}
