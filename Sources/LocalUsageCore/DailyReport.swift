import Foundation

public struct ModelShare: Hashable, Sendable, Identifiable {
    public var id: String { model }
    public let model: String
    public let tokens: Int64
    public let costUSD: Double
    public let hasCost: Bool
    public let requestCount: Int
    /// Fraction of today's tokens, 0...1.
    public let share: Double
}

public struct ProviderShare: Hashable, Sendable, Identifiable {
    public var id: String { provider.rawValue }
    public let provider: ProviderKind
    public let tokens: Int64
    public let costUSD: Double
    public let requestCount: Int
    /// Fraction of today's tokens, 0...1.
    public let share: Double
}

public struct DailyReportDay: Hashable, Sendable, Identifiable {
    public var id: String { dateKey }
    public let dateKey: String
    public let dayDate: Date
    public let tokens: Int64
    public let costUSD: Double
}

/// End-of-day digest: today vs yesterday, favourite model and tool, recent trend.
public struct DailyReport: Hashable, Sendable {
    public let dateKey: String
    public let date: Date
    /// Today's usage merged across sources (an empty record when idle).
    public let today: DailyUsageRecord
    public let yesterday: DailyUsageRecord
    /// Percent change vs yesterday; nil when yesterday had none of that metric.
    public let tokenDeltaPercent: Double?
    public let costDeltaPercent: Double?
    public let requestDeltaPercent: Double?
    public let topModels: [ModelShare]
    public let providerShares: [ProviderShare]
    /// Last 7 local days, oldest first, ending today.
    public let last7Days: [DailyReportDay]
    /// Consecutive active days ending today (0 if today is idle).
    public let streakDays: Int
    /// cacheRead / prompt tokens for today, nil when there were no prompt tokens.
    public let cacheHitRate: Double?
    /// Output / input tokens for today, nil when there was no input.
    public let outputRatio: Double?

    public var isEmpty: Bool { !today.hasActivity }
    public var favoriteModel: ModelShare? { topModels.first }
    public var favoriteProvider: ProviderShare? { providerShares.first }

    public var sevenDayAverageTokens: Int64 {
        guard !last7Days.isEmpty else { return 0 }
        return last7Days.reduce(0) { $0 + $1.tokens } / Int64(last7Days.count)
    }

    public static func build(
        snapshots: [SourceUsageSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> DailyReport {
        func dayKey(daysAgo: Int) -> String {
            DateUtils.localDayKey(from: DateUtils.startOfLocalDay(daysAgo: daysAgo, from: now, calendar: calendar), calendar: calendar)
        }

        let merged = UsageAggregator.mergeDaily(snapshots: snapshots)
        let todayKey = dayKey(daysAgo: 0)
        let yesterdayKey = dayKey(daysAgo: 1)
        let today = merged[todayKey] ?? DailyUsageRecord(date: todayKey)
        let yesterday = merged[yesterdayKey] ?? DailyUsageRecord(date: yesterdayKey)
        let todayTotal = today.tokens.total

        func share(_ tokens: Int64) -> Double {
            todayTotal > 0 ? Double(tokens) / Double(todayTotal) : 0
        }

        let topModels = today.models.values
            .filter { $0.model != ModelUsageRecord.unattributedModel && $0.hasActivity }
            .sorted { lhs, rhs in
                if lhs.costUSD != rhs.costUSD { return lhs.costUSD > rhs.costUSD }
                if lhs.tokens.total != rhs.tokens.total { return lhs.tokens.total > rhs.tokens.total }
                if lhs.requestCount != rhs.requestCount { return lhs.requestCount > rhs.requestCount }
                return lhs.model < rhs.model
            }
            .map {
                ModelShare(
                    model: $0.model, tokens: $0.tokens.total, costUSD: $0.costUSD, hasCost: $0.hasCost,
                    requestCount: $0.requestCount, share: share($0.tokens.total)
                )
            }

        let providerShares = Dictionary(grouping: snapshots, by: \.source.provider)
            .compactMapValues { UsageAggregator.mergeDaily(snapshots: $0)[todayKey] }
            .filter { $0.value.hasActivity }
            .map {
                ProviderShare(
                    provider: $0.key, tokens: $0.value.tokens.total, costUSD: $0.value.costUSD,
                    requestCount: $0.value.requestCount, share: share($0.value.tokens.total)
                )
            }
            .sorted { lhs, rhs in
                if lhs.tokens != rhs.tokens { return lhs.tokens > rhs.tokens }
                if lhs.requestCount != rhs.requestCount { return lhs.requestCount > rhs.requestCount }
                return lhs.provider.rawValue < rhs.provider.rawValue
            }

        let last7Days = DateUtils.trailingDayKeys(days: 7, endingOn: now, calendar: calendar).map { key in
            DailyReportDay(
                dateKey: key,
                dayDate: DateUtils.date(fromDayKey: key, calendar: calendar) ?? now,
                tokens: merged[key]?.tokens.total ?? 0,
                costUSD: merged[key]?.costUSD ?? 0
            )
        }

        var streak = 0
        while merged[dayKey(daysAgo: streak)]?.hasActivity == true {
            streak += 1
        }

        let prompt = today.tokens.promptTokens
        let input = today.tokens.input
        return DailyReport(
            dateKey: todayKey,
            date: calendar.startOfDay(for: now),
            today: today,
            yesterday: yesterday,
            tokenDeltaPercent: percentChange(Double(todayTotal), from: Double(yesterday.tokens.total)),
            costDeltaPercent: yesterday.hasCost ? percentChange(today.costUSD, from: yesterday.costUSD) : nil,
            requestDeltaPercent: percentChange(Double(today.requestCount), from: Double(yesterday.requestCount)),
            topModels: topModels,
            providerShares: providerShares,
            last7Days: last7Days,
            streakDays: streak,
            cacheHitRate: prompt > 0 ? Double(today.tokens.cacheRead) / Double(prompt) : nil,
            outputRatio: input > 0 ? Double(today.tokens.output) / Double(input) : nil
        )
    }

    static func percentChange(_ value: Double, from base: Double) -> Double? {
        guard base > 0 else { return nil }
        return (value - base) / base * 100
    }
}

private extension DailyUsageRecord {
    var hasActivity: Bool { tokens.total > 0 || requestCount > 0 }
}

private extension ModelUsageRecord {
    var hasActivity: Bool { tokens.total > 0 || requestCount > 0 }
}
