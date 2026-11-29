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

    @Test("PricingSyncService merges LiteLLM and models.dev payloads")
    func pricingSyncMergesLiteLLMAndModelsDev() throws {
        let litellmJSON = """
        {
          "sample_spec": { "input_cost_per_token": 0.0 },
          "claude-sonnet-4-5": {
            "input_cost_per_token": 0.000003,
            "output_cost_per_token": 0.000015,
            "cache_creation_input_token_cost": 0.00000375,
            "cache_read_input_token_cost": 0.0000003,
            "input_cost_per_token_above_200k_tokens": 0.000006,
            "output_cost_per_token_above_200k_tokens": 0.0000225
          },
          "zero-placeholder": {
            "input_cost_per_token": 0.0,
            "output_cost_per_token": 0.0
          }
        }
        """.data(using: .utf8)!

        let modelsDevJSON = """
        {
          "google": {
            "models": {
              "gemini-4-preview": {
                "cost": {
                  "input": 2.5,
                  "output": 15.0,
                  "cache_read": 0.25,
                  "cache_write": 2.5
                }
              },
              "zero-placeholder": {
                "cost": {
                  "input": 1.2,
                  "output": 4.8
                }
              }
            }
          }
        }
        """.data(using: .utf8)!

        let built = try PricingSyncService.buildCompactSnapshot(
            litellmData: litellmJSON,
            modelsDevData: modelsDevJSON,
            minimumModelCount: 1
        )
        #expect(built.sources == ["LiteLLM", "models.dev"])
        #expect(built.modelCount >= 3)

        let catalog = PricingCatalog(snapshotDataOverride: built.data)
        #expect(catalog.metadata.isUsingCachedCatalog)
        #expect(catalog.metadata.updatedAt == built.updatedAt)

        let sonnet = catalog.resolve("claude-sonnet-4-5")
        #expect(sonnet != nil)
        #expect(abs((sonnet?.inputPerMillion ?? 0) - 3.0) < 0.0001)
        #expect(abs((sonnet?.inputAbove200k ?? 0) - 6.0) < 0.0001)

        let gemini4 = catalog.resolve("gemini-4-preview")
        #expect(gemini4 != nil)
        #expect(abs((gemini4?.inputPerMillion ?? 0) - 2.5) < 0.0001)
        #expect(abs((gemini4?.outputPerMillion ?? 0) - 15.0) < 0.0001)

        // Zero-priced LiteLLM entry should be upgraded by models.dev positive price.
        let upgraded = catalog.resolve("zero-placeholder")
        #expect(upgraded != nil)
        #expect(abs((upgraded?.inputPerMillion ?? 0) - 1.2) < 0.0001)
    }

    @Test("AppConfig decodes legacy config containing menuBarDisplayStyle")
    func appConfigBackwardCompatibility() throws {
        let legacyJSON = """
        {
          "menuBarDisplayStyle": "todayCost",
          "refreshIntervalSeconds": 120,
          "sources": [],
          "customRates": []
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        #expect(decoded.refreshIntervalSeconds == 120)
        #expect(decoded.sources.isEmpty)
        #expect(decoded.customRates.isEmpty)
    }

    @Test("DateUtils.resolveChartDayKey maps interior and boundary dates cleanly")
    func resolveChartDayKeyHandlesInteriorAndEdges() {
        let cal = Calendar.current
        let keys = ["2026-11-10", "2026-11-11", "2026-11-12"]

        let midday = cal.date(byAdding: .hour, value: 14, to: DateUtils.date(fromDayKey: "2026-11-11", calendar: cal)!)!
        #expect(DateUtils.resolveChartDayKey(for: midday, orderedDayKeys: keys, calendar: cal) == "2026-11-11")

        let beforeStart = DateUtils.date(fromDayKey: "2026-11-09", calendar: cal)!
        #expect(DateUtils.resolveChartDayKey(for: beforeStart, orderedDayKeys: keys, calendar: cal) == "2026-11-10")

        // Right edge of last bar can sample next day's 00:00:00; should clamp to last valid key.
        let rightEdge = DateUtils.date(fromDayKey: "2026-11-13", calendar: cal)!
        #expect(DateUtils.resolveChartDayKey(for: rightEdge, orderedDayKeys: keys, calendar: cal) == "2026-11-12")

        #expect(DateUtils.resolveChartDayKey(for: midday, orderedDayKeys: [], calendar: cal) == nil)
    }
}
