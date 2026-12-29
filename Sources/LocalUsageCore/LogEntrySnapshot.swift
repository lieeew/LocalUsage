import Foundation

extension UsageCacheStore {
    /// Builds a source's snapshot from its indexed log entries, reusing the stored one while nothing
    /// that feeds it (entries, pricing, time zone, day) has changed.
    func logSnapshot(
        for source: TrackedSource,
        daysBack: Int,
        pricing: PricingCatalog,
        now: Date,
        started: Date,
        hasNewData: Bool,
        warning: SourceWarning?,
        recordedLimits: @autoclosure () -> RecordedAccountLimits? = nil
    ) -> SourceUsageSnapshot {
        let dayKey = DateUtils.localDayKey(from: now)
        let timezoneId = TimeZone.current.identifier

        if !hasNewData,
           var cached = loadCachedSnapshot(
               sourceId: source.id,
               daysBack: daysBack,
               pricingFingerprint: pricing.fingerprint,
               timezoneId: timezoneId,
               dayKey: dayKey
           ),
           cached.warning == warning {
            cached.source = source
            cached.scannedAt = Date()
            cached.scanDurationMs = DateUtils.elapsedMs(since: started)
            return cached
        }

        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)
        let entries = loadLogEntries(sourceId: source.id, sinceMs: Self.timestampMs(from: since))
        let snapshot = SourceUsageSnapshot(
            source: source,
            accuracy: .exactLocalLog,
            dailyByDate: Self.dailyUsage(of: entries, pricing: pricing),
            recordedLimits: recordedLimits(),
            scannedAt: Date(),
            scanDurationMs: DateUtils.elapsedMs(since: started),
            warning: warning
        )
        saveSnapshot(
            snapshot,
            daysBack: daysBack,
            pricingFingerprint: pricing.fingerprint,
            timezoneId: timezoneId,
            dayKey: dayKey
        )
        return snapshot
    }

    /// Counts every `messageId` once: the same response can be indexed under several paths, e.g.
    /// after its session was archived, forked or migrated. A cost carried by the entry wins over
    /// the catalog's estimate.
    private static func dailyUsage(of entries: [CachedLogEntry], pricing: PricingCatalog) -> [String: DailyUsageRecord] {
        var byDate: [String: DailyUsageRecord] = [:]
        var dayKeys = DayKeyCache()
        var seenKeys = Set<String>()

        for entry in entries where entry.tokens.total > 0 {
            if let key = entry.messageId, !seenKeys.insert(key).inserted { continue }
            let day = dayKeys.key(for: Date(timeIntervalSince1970: TimeInterval(entry.timestampMs) / 1000))
            byDate[day, default: DailyUsageRecord(date: day)].record(
                model: entry.model ?? ModelUsageRecord.unattributedModel,
                tokens: entry.tokens,
                cost: entry.costUSD ?? entry.model.flatMap { estimatedCost(model: $0, tokens: entry.tokens, pricing: pricing) }
            )
        }
        return byDate
    }

    /// Priority-tier ("fast") requests are priced through the catalog's `-fast` variants.
    private static func estimatedCost(model: String, tokens: TokenUsage, pricing: PricingCatalog) -> Double? {
        pricing.estimatedCostDollars(model: tokens.isFast ? "\(model)-fast" : model, tokens: tokens)
    }
}
