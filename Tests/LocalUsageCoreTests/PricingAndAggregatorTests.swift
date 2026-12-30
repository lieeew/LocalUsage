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

    @Test("Pricing resolve memoizes hits and misses, effective catalog is reused until inputs change")
    func pricingResolveMemoAndEffectiveReuse() {
        let catalog = PricingCatalog(customRates: [])
        let first = catalog.resolve("claude-opus-5-5")
        #expect(first != nil)
        #expect(catalog.resolve("claude-opus-5-5") == first)
        #expect(catalog.resolve("totally-unknown-model-xyz") == nil)
        #expect(catalog.resolve("totally-unknown-model-xyz") == nil)

        let rates = [CustomModelRate(model: "my-model", inputPerMillion: 1, outputPerMillion: 2)]
        let a = PricingCatalog.loadEffective(customRates: rates)
        let b = PricingCatalog.loadEffective(customRates: rates)
        #expect(a === b)
        #expect(a.resolve("my-model")?.outputPerMillion == 2)

        let changed = [CustomModelRate(model: "my-model", inputPerMillion: 1, outputPerMillion: 3)]
        let c = PricingCatalog.loadEffective(customRates: changed)
        #expect(c !== a)
        #expect(c.resolve("my-model")?.outputPerMillion == 3)
    }

    @Test("A downloaded price list is only used while it is newer than the bundled one", arguments: [
        ("2020-01-01T00:00:00Z", false), ("2099-01-01T00:00:00Z", true)
    ])
    func newestPriceListWins(updatedAt: String, usesDownload: Bool) throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("LocalUsage-Prices-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        try Data(#"{"updated_at":"\#(updatedAt)","models":{"only-downloaded":{"i":1,"o":2,"cw":1,"cr":0.1}}}"#.utf8).write(to: url)

        let loaded = PricingCatalog.loadFile(
            PricingCatalog.CompactCatalogFile.self, override: nil, cacheURL: url, resource: "pricing_litellm_snapshot"
        )
        #expect(loaded?.isCached == usesDownload)
        #expect((loaded?.file.models["only-downloaded"] != nil) == usesDownload)
    }

    @Test("A match names the price list entry it came from")
    func priceMatches() {
        let json = #"{"models":{"vendor/model-a":{"i":1,"o":2,"cw":1,"cr":0.1,"fast":3}}}"#
        let catalog = PricingCatalog(
            customRates: [CustomModelRate(model: "Mine", inputPerMillion: 5, outputPerMillion: 6)],
            snapshotDataOverride: Data(json.utf8)
        )
        #expect(catalog.match("model-a-20261201")?.entry == "vendor/model-a")
        #expect(catalog.match("model-a-fast")?.rates.inputPerMillion == 3)
        #expect(catalog.match("mine")?.isCustom == true)
        #expect(catalog.match("model-b") == nil)
        // Costless usage of a listed model (Cursor requests without tokens) needs no custom rate.
        #expect(!catalog.lacksRate(for: ModelUsageRecord(model: "model-a", requestCount: 1)))
        #expect(catalog.lacksRate(for: ModelUsageRecord(model: "model-b", requestCount: 1)))
        #expect(PricingCatalog.bundled.match("gpt-6.3-astra")?.entry == "gpt-6.3-astra")
    }

    @Test("DayKeyCache matches localDayKey across midnight and DST boundaries")
    func dayKeyCacheMatchesLocalDayKey() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        var cache = DayKeyCache(calendar: cal)
        // Spans the 2026-03-08 spring-forward and 2026-11-01 fall-back transitions, in 37-minute steps.
        let start = cal.date(from: DateComponents(year: 2026, month: 3, day: 7, hour: 22))!
        let ranges = [start, cal.date(from: DateComponents(year: 2026, month: 10, day: 31, hour: 22))!]
        for base in ranges {
            for step in 0..<200 {
                let date = base.addingTimeInterval(Double(step) * 37 * 60)
                #expect(cache.key(for: date) == DateUtils.localDayKey(from: date, calendar: cal))
            }
        }
        // Out-of-order lookups still resolve correctly.
        #expect(cache.key(for: start) == DateUtils.localDayKey(from: start, calendar: cal))
    }

    @Test("30-day summary latest tokens fallback and cumulative series")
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

        let summary = UsageAggregator.summarize(dailyByDate: daily, windowDays: 30, endingOn: today, calendar: cal)
        #expect(summary.dailyPoints.count == 30)
        #expect(summary.todayTokens == 0)
        #expect(summary.latestTokens == 5000)
        #expect(summary.latestTokensDateKey == dayMinus1)
        #expect(!summary.isLatestToday)
        #expect(summary.windowTokens == 6500)
        #expect(abs(summary.windowCostUSD - 10.0) < 0.0001)
        #expect(abs((summary.dailyPoints.last?.cumulativeCostUSD ?? 0) - 10.0) < 0.0001)
        #expect(summary.dailyPoints.last?.cumulativeTokens == 6500)
        #expect(summary.dailyPoint(daysAgo: 0)?.tokens == 0)
        #expect(summary.dailyPoint(daysAgo: 1)?.date == dayMinus1)
        #expect(summary.dailyPoint(daysAgo: 2)?.date == dayMinus2)
        #expect(summary.dailyPoint(daysAgo: 30) == nil)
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

    @Test("AppConfig clamps refresh interval to manual or 15s...24h")
    func appConfigClampsRefreshInterval() throws {
        func decode(_ seconds: Int) throws -> Int {
            let json = "{\"refreshIntervalSeconds\": \(seconds)}".data(using: .utf8)!
            return try JSONDecoder().decode(AppConfig.self, from: json).refreshIntervalSeconds
        }
        #expect(try decode(200_000) == 86_400)
        #expect(try decode(5) == 15)
        #expect(try decode(0) == 0)
        #expect(try decode(-10) == 0)
        #expect(try decode(1800) == 1800)
        #expect(AppConfig(refreshIntervalSeconds: 100_000).refreshIntervalSeconds == 86_400)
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

    @Test("AppLanguage system default detection and AppConfig language persistence")
    func appLanguageAndConfigPersistence() throws {
        #expect(AppLanguage.systemDefault(preferredLanguages: ["zh-Hans-CN", "en-US"]) == .zhHans)
        #expect(AppLanguage.systemDefault(preferredLanguages: ["zh-Hant-TW"]) == .zhHans)
        #expect(AppLanguage.systemDefault(preferredLanguages: ["en-US", "zh-Hans-CN"]) == .en)
        #expect(AppLanguage.systemDefault(preferredLanguages: ["ja-JP"]) == .en)
        #expect(AppLanguage.systemDefault(preferredLanguages: []) == .en)

        // Legacy config without "language" field decodes gracefully.
        let legacyJSON = """
        {
          "refreshIntervalSeconds": 90,
          "sources": [],
          "customRates": []
        }
        """.data(using: .utf8)!
        let decodedLegacy = try JSONDecoder().decode(AppConfig.self, from: legacyJSON)
        #expect(decodedLegacy.language == AppLanguage.systemDefault())

        // Invalid language string falls back gracefully instead of throwing.
        let invalidLangJSON = """
        {
          "language": "fr-FR",
          "refreshIntervalSeconds": 60,
          "sources": [],
          "customRates": []
        }
        """.data(using: .utf8)!
        let decodedInvalid = try JSONDecoder().decode(AppConfig.self, from: invalidLangJSON)
        #expect(decodedInvalid.language == AppLanguage.systemDefault())

        // Round-trip preserves explicit language selections.
        for lang in AppLanguage.allCases {
            let cfg = AppConfig(sources: [], refreshIntervalSeconds: 60, customRates: [], language: lang)
            let encoded = try JSONEncoder().encode(cfg)
            let roundTripped = try JSONDecoder().decode(AppConfig.self, from: encoded)
            #expect(roundTripped.language == lang)
        }
    }

    @Test("Localized badges, warnings, and errors provide English and Chinese strings")
    func localizedCoreStrings() {
        for acc in [DataAccuracy.exactLocalLog, .estimatedOffline, .importedCSV, .hybridOfflineAndCSV] {
            let en = acc.badgeLabel(language: .en)
            let zh = acc.badgeLabel(language: .zhHans)
            #expect(!en.isEmpty)
            #expect(!zh.isEmpty)
            #expect(en != zh)
        }

        let warnings: [SourceWarning] = [.missingProjectsDirectory, .missingConversationsDirectory]
        for w in warnings {
            #expect(w.message(language: .en) != w.message(language: .zhHans))
        }

        let csvErr = CursorCSVImportError.missingColumn("Date")
        #expect(csvErr.localizedMessage(language: .en).contains("Date"))
        #expect(csvErr.localizedMessage(language: .zhHans).contains("Date"))
        #expect(csvErr.localizedMessage(language: .en) != csvErr.localizedMessage(language: .zhHans))

        let syncErr = PricingSyncError.invalidCatalog(count: 10, minimum: 500)
        #expect(syncErr.localizedMessage(language: .en).contains("10"))
        #expect(syncErr.localizedMessage(language: .zhHans).contains("500"))
        #expect(syncErr.localizedMessage(language: .en) != syncErr.localizedMessage(language: .zhHans))

        let syncResult = PricingSyncResult(
            modelCount: 1200,
            updatedAt: "2026-11-29T00:00:00Z",
            usedRepoSnapshot: true,
            sources: ["LiteLLM", "models.dev"],
            updatedSupplement: true
        )
        #expect(syncResult.formattedSourceLabel(language: .en).contains("GitHub repo snapshot"))
        #expect(syncResult.formattedSourceLabel(language: .zhHans).contains("GitHub 仓库快照"))
    }

    @Test("AppConfig ignores removed provider entries while preserving remaining sources and settings")
    func appConfigSkipsUnknownProviders() throws {
        let json = """
        {
          "language": "zh-Hans",
          "menuBarMetric": "tokens",
          "refreshIntervalSeconds": 900,
          "sources": [
            {
              "id": "claude:default",
              "provider": "claude",
              "displayName": "Claude (Default)",
              "path": "/Users/test/.claude",
              "isEnabled": true,
              "isAutoDiscovered": true
            },
            {
              "id": "grok:default",
              "provider": "grok",
              "displayName": "Grok",
              "path": "/Users/test/.grok",
              "isEnabled": true,
              "isAutoDiscovered": true
            }
          ]
        }
        """.data(using: .utf8)!

        let decoded = try JSONDecoder().decode(AppConfig.self, from: json)
        #expect(decoded.language == .zhHans)
        #expect(decoded.menuBarMetric == .tokens)
        #expect(decoded.refreshIntervalSeconds == 900)
        #expect(decoded.sources.count == 1)
        #expect(decoded.sources.first?.id == "claude:default")
    }
}
