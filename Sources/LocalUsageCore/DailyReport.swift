import Foundation

/// Usage totals for a single local day, merged across sources.
public struct DayTotals: Hashable, Sendable {
    public var tokens: TokenUsage
    public var costUSD: Double
    public var hasCost: Bool
    public var requestCount: Int

    public init(tokens: TokenUsage = .zero, costUSD: Double = 0, hasCost: Bool = false, requestCount: Int = 0) {
        self.tokens = tokens
        self.costUSD = costUSD
        self.hasCost = hasCost
        self.requestCount = requestCount
    }

    init(_ record: DailyUsageRecord?) {
        self.init(
            tokens: record?.tokens ?? .zero,
            costUSD: record?.costUSD ?? 0,
            hasCost: record?.hasCost ?? false,
            requestCount: record?.requestCount ?? 0
        )
    }
}

public struct ModelShare: Hashable, Sendable, Identifiable {
    public var id: String { model }
    public let model: String
    public let tokens: Int64
    public let costUSD: Double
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
    public let today: DayTotals
    public let yesterday: DayTotals
    /// Percent change of tokens vs yesterday; nil when yesterday had no usage.
    public let tokenDeltaPercent: Double?
    /// Percent change of cost vs yesterday; nil when yesterday had no priced usage.
    public let costDeltaPercent: Double?
    public let topModels: [ModelShare]
    public let providerShares: [ProviderShare]
    /// Last 7 local days, oldest first, ending today.
    public let last7Days: [DailyReportDay]
    /// Consecutive active days ending today (0 if today is idle).
    public let streakDays: Int
    /// cacheRead / prompt tokens for today, nil when there were no prompt tokens.
    public let cacheHitRate: Double?

    public var isEmpty: Bool { today.tokens.total == 0 && today.requestCount == 0 }
    public var favoriteModel: ModelShare? { topModels.first }
    public var favoriteProvider: ProviderShare? { providerShares.first }

    public var sevenDayAverageTokens: Int64 {
        guard !last7Days.isEmpty else { return 0 }
        return last7Days.reduce(0) { $0 + $1.tokens } / Int64(last7Days.count)
    }

    static let ignoredModels: Set<String> = ["unattributed"]

    public static func build(
        snapshots: [SourceUsageSnapshot],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> DailyReport {
        let merged = UsageAggregator.mergeDaily(snapshots: snapshots)
        let todayKey = DateUtils.localDayKey(from: now, calendar: calendar)
        let yesterdayKey = DateUtils.localDayKey(from: DateUtils.startOfLocalDay(daysAgo: 1, from: now, calendar: calendar), calendar: calendar)

        let todayRec = merged[todayKey]
        let today = DayTotals(todayRec)
        let yesterday = DayTotals(merged[yesterdayKey])
        let todayTotal = today.tokens.total

        func share(_ tokens: Int64) -> Double {
            todayTotal > 0 ? Double(tokens) / Double(todayTotal) : 0
        }

        let topModels = (todayRec.map { Array($0.models.values) } ?? [])
            .filter { !ignoredModels.contains($0.model) && ($0.tokens.total > 0 || $0.requestCount > 0) }
            .sorted { lhs, rhs in
                if lhs.costUSD != rhs.costUSD { return lhs.costUSD > rhs.costUSD }
                if lhs.tokens.total != rhs.tokens.total { return lhs.tokens.total > rhs.tokens.total }
                if lhs.requestCount != rhs.requestCount { return lhs.requestCount > rhs.requestCount }
                return lhs.model < rhs.model
            }
            .map { ModelShare(model: $0.model, tokens: $0.tokens.total, costUSD: $0.costUSD, requestCount: $0.requestCount, share: share($0.tokens.total)) }

        var byProvider: [ProviderKind: DayTotals] = [:]
        for snap in snapshots {
            guard let rec = snap.dailyByDate[todayKey] else { continue }
            var totals = byProvider[snap.source.provider, default: DayTotals()]
            totals.tokens.add(rec.tokens)
            totals.costUSD += rec.costUSD
            totals.requestCount += rec.requestCount
            byProvider[snap.source.provider] = totals
        }
        let providerShares = byProvider
            .filter { $0.value.tokens.total > 0 || $0.value.requestCount > 0 }
            .map { ProviderShare(provider: $0.key, tokens: $0.value.tokens.total, costUSD: $0.value.costUSD, requestCount: $0.value.requestCount, share: share($0.value.tokens.total)) }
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
        while true {
            let key = DateUtils.localDayKey(from: DateUtils.startOfLocalDay(daysAgo: streak, from: now, calendar: calendar), calendar: calendar)
            guard let rec = merged[key], rec.tokens.total > 0 || rec.requestCount > 0 else { break }
            streak += 1
        }

        let prompt = today.tokens.promptTokens
        return DailyReport(
            dateKey: todayKey,
            date: calendar.startOfDay(for: now),
            today: today,
            yesterday: yesterday,
            tokenDeltaPercent: percentChange(Double(todayTotal), from: Double(yesterday.tokens.total)),
            costDeltaPercent: yesterday.hasCost ? percentChange(today.costUSD, from: yesterday.costUSD) : nil,
            topModels: topModels,
            providerShares: providerShares,
            last7Days: last7Days,
            streakDays: streak,
            cacheHitRate: prompt > 0 ? Double(today.tokens.cacheRead) / Double(prompt) : nil
        )
    }

    static func percentChange(_ value: Double, from base: Double) -> Double? {
        guard base > 0 else { return nil }
        return (value - base) / base * 100
    }
}
