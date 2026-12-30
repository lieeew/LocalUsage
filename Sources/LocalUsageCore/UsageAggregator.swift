import Foundation

public struct DailyChartPoint: Identifiable, Hashable, Sendable {
    public var id: String { date }
    public let date: String
    public let dayDate: Date
    public let tokens: Int64
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let cacheWriteTokens: Int64
    public let costUSD: Double
    public let hasCost: Bool
    public let requestCount: Int
    public let cumulativeTokens: Int64
    public let cumulativeCostUSD: Double
}

public struct MultiSeriesPoint: Identifiable, Hashable, Sendable {
    public var id: String { "\(sourceId):\(date)" }
    public let sourceId: String
    public let sourceName: String
    public let provider: ProviderKind
    public let date: String
    public let dayDate: Date
    public let tokens: Int64
    public let costUSD: Double
    public let cumulativeTokens: Int64
    public let cumulativeCostUSD: Double
}

public struct UsageSummaryMetrics: Hashable, Sendable {
    public let todayDateKey: String
    public let todayCostUSD: Double
    public let hasTodayCost: Bool
    public let todayTokens: Int64

    public let windowDays: Int
    public let windowCostUSD: Double
    public let hasWindowCost: Bool
    public let windowTokens: Int64
    public let windowTokenBreakdown: TokenUsage
    public let windowRequestCount: Int
    public let hasUnpricedModels: Bool

    /// Today's tokens if > 0; otherwise the most recent active day's tokens within the window.
    public let latestTokens: Int64
    public let latestTokensDateKey: String?
    public let latestCostUSD: Double
    public let isLatestToday: Bool

    public let dailyPoints: [DailyChartPoint]
    public let modelBreakdown: [ModelUsageRecord]

    /// The day `daysAgo` days before the window's last day (0 = today); nil when outside the window.
    public func dailyPoint(daysAgo: Int) -> DailyChartPoint? {
        let index = dailyPoints.count - 1 - daysAgo
        return dailyPoints.indices.contains(index) ? dailyPoints[index] : nil
    }
}

public enum UsageAggregator {
    public static func mergeDaily(snapshots: [SourceUsageSnapshot]) -> [String: DailyUsageRecord] {
        var combined: [String: DailyUsageRecord] = [:]
        for snap in snapshots {
            for (day, record) in snap.dailyByDate {
                if combined[day] == nil {
                    combined[day] = record
                } else {
                    combined[day]!.merge(record)
                }
            }
        }
        return combined
    }

    public static func summarize(
        dailyByDate: [String: DailyUsageRecord],
        windowDays: Int = 30,
        endingOn now: Date = Date(),
        calendar: Calendar = .current
    ) -> UsageSummaryMetrics {
        let dayKeys = DateUtils.trailingDayKeys(days: max(1, windowDays), endingOn: now, calendar: calendar)
        let todayKey = dayKeys.last ?? DateUtils.localDayKey(from: now, calendar: calendar)

        var points: [DailyChartPoint] = []
        points.reserveCapacity(dayKeys.count)

        var cumTokens: Int64 = 0
        var cumCost: Double = 0
        var hasWindowCost = false
        var hasUnpriced = false
        var totalBreakdown = TokenUsage.zero
        var totalRequests = 0
        var modelTotals: [String: ModelUsageRecord] = [:]

        var latestTokens: Int64 = 0
        var latestDateKey: String?
        var latestCost: Double = 0

        for dayKey in dayKeys {
            let rec = dailyByDate[dayKey]
            let tokens = rec?.tokens ?? .zero
            let cost = rec?.costUSD ?? 0
            let dayHasCost = rec?.hasCost ?? false
            let reqs = rec?.requestCount ?? 0

            cumTokens += tokens.total
            cumCost += cost
            hasWindowCost = hasWindowCost || dayHasCost
            hasUnpriced = hasUnpriced || (rec?.hasUnpricedModels ?? false)
            totalBreakdown.add(tokens)
            totalRequests += reqs

            if tokens.total > 0 {
                latestTokens = tokens.total
                latestDateKey = dayKey
                latestCost = cost
            }

            if let models = rec?.models {
                for (name, usage) in models {
                    if modelTotals[name] == nil {
                        modelTotals[name] = usage
                    } else {
                        modelTotals[name]!.add(usage)
                    }
                }
            }

            let dayDate = DateUtils.date(fromDayKey: dayKey, calendar: calendar) ?? now
            points.append(DailyChartPoint(
                date: dayKey,
                dayDate: dayDate,
                tokens: tokens.total,
                inputTokens: tokens.input,
                outputTokens: tokens.output,
                cacheReadTokens: tokens.cacheRead,
                cacheWriteTokens: tokens.cacheWrite,
                costUSD: cost,
                hasCost: dayHasCost,
                requestCount: reqs,
                cumulativeTokens: cumTokens,
                cumulativeCostUSD: cumCost
            ))
        }

        let todayRec = dailyByDate[todayKey]
        let todayTokens = todayRec?.tokens.total ?? 0
        let todayCost = todayRec?.costUSD ?? 0
        let hasTodayCost = todayRec?.hasCost ?? false

        let sortedModels = modelTotals.values.sorted { lhs, rhs in
            if lhs.costUSD != rhs.costUSD { return lhs.costUSD > rhs.costUSD }
            if lhs.tokens.total != rhs.tokens.total { return lhs.tokens.total > rhs.tokens.total }
            return lhs.requestCount > rhs.requestCount
        }

        return UsageSummaryMetrics(
            todayDateKey: todayKey,
            todayCostUSD: todayCost,
            hasTodayCost: hasTodayCost,
            todayTokens: todayTokens,
            windowDays: windowDays,
            windowCostUSD: cumCost,
            hasWindowCost: hasWindowCost,
            windowTokens: cumTokens,
            windowTokenBreakdown: totalBreakdown,
            windowRequestCount: totalRequests,
            hasUnpricedModels: hasUnpriced,
            latestTokens: todayTokens > 0 ? todayTokens : latestTokens,
            latestTokensDateKey: todayTokens > 0 ? todayKey : latestDateKey,
            latestCostUSD: todayTokens > 0 ? todayCost : latestCost,
            isLatestToday: todayTokens > 0,
            dailyPoints: points,
            modelBreakdown: sortedModels
        )
    }

    public static func multiSourceSeries(
        snapshots: [SourceUsageSnapshot],
        windowDays: Int = 30,
        endingOn now: Date = Date(),
        calendar: Calendar = .current
    ) -> [MultiSeriesPoint] {
        let dayKeys = DateUtils.trailingDayKeys(days: max(1, windowDays), endingOn: now, calendar: calendar)
        var out: [MultiSeriesPoint] = []
        out.reserveCapacity(snapshots.count * dayKeys.count)

        for snap in snapshots {
            var cumTokens: Int64 = 0
            var cumCost: Double = 0
            for dayKey in dayKeys {
                let rec = snap.dailyByDate[dayKey]
                let tok = rec?.tokens.total ?? 0
                let cost = rec?.costUSD ?? 0
                cumTokens += tok
                cumCost += cost
                let dayDate = DateUtils.date(fromDayKey: dayKey, calendar: calendar) ?? now
                out.append(MultiSeriesPoint(
                    sourceId: snap.source.id,
                    sourceName: snap.source.displayName,
                    provider: snap.source.provider,
                    date: dayKey,
                    dayDate: dayDate,
                    tokens: tok,
                    costUSD: cost,
                    cumulativeTokens: cumTokens,
                    cumulativeCostUSD: cumCost
                ))
            }
        }
        return out
    }
}
