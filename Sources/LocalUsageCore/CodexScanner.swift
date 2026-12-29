import Foundation

/// Reads OpenAI Codex usage (CLI, IDE extension and desktop app) from its local session logs.
public final class CodexScanner: Sendable {
    private static let logDirectories = ["sessions", "archived_sessions"]
    private static let limitsCacheKind = "codex_limits"
    private static let limitsCacheStamp = "v1"

    private let cacheStore: UsageCacheStore

    public init(cacheStore: UsageCacheStore) {
        self.cacheStore = cacheStore
    }

    public func scan(
        source: TrackedSource,
        daysBack: Int = 95,
        pricing: PricingCatalog = .bundled,
        now: Date = Date()
    ) -> SourceUsageSnapshot {
        let started = Date()
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)
        let dayKey = DateUtils.localDayKey(from: now)
        let timezoneId = TimeZone.current.identifier
        let directories = Self.logDirectories(in: source.path)
        let warning: SourceWarning? = directories.isEmpty ? .missingSessionsDirectory : nil

        let hasNewData = syncLogs(in: directories, sourceId: source.id, since: since)

        if !hasNewData,
           var cached = cacheStore.loadCachedSnapshot(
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

        let entries = cacheStore.loadLogEntries(sourceId: source.id, sinceMs: UsageCacheStore.timestampMs(from: since))
        let snapshot = SourceUsageSnapshot(
            source: source,
            accuracy: .exactLocalLog,
            dailyByDate: Self.aggregate(entries, pricing: pricing),
            recordedLimits: loadLimits(sourceId: source.id),
            scannedAt: Date(),
            scanDurationMs: DateUtils.elapsedMs(since: started),
            warning: warning
        )
        cacheStore.saveSnapshot(
            snapshot,
            daysBack: daysBack,
            pricingFingerprint: pricing.fingerprint,
            timezoneId: timezoneId,
            dayKey: dayKey
        )
        return snapshot
    }

    // MARK: - Incremental Sync

    /// Re-reads changed session files into the cache. Returns whether any usage was (re)indexed.
    private func syncLogs(in directories: [URL], sourceId: String, since: Date) -> Bool {
        let files = directories.flatMap(JSONLFile.discover)
        let indexed = cacheStore.loadIndexedFiles(sourceId: sourceId, provider: ProviderKind.codex.rawValue)
        let pathsOnDisk = Set(files.map(\.url.path))
        let missingPaths = indexed.values.filter { !$0.isMissing && !pathsOnDisk.contains($0.filePath) }.map(\.filePath)

        var replacements: [UsageCacheStore.LogFileReplacement] = []
        var limits = loadLimits(sourceId: sourceId).map { [$0] } ?? []
        for file in files where file.mtime >= since {
            let path = file.url.path
            let mtimeUs = UsageCacheStore.timestampUs(from: file.mtime)
            if let stamp = indexed[path], !stamp.isMissing, stamp.fileSize == file.size, stamp.mtimeUs == mtimeUs {
                continue
            }
            guard let data = try? Data(contentsOf: file.url, options: .mappedIfSafe) else { continue }
            let log = CodexSessionLog(data: data)
            if let recorded = log.limits { limits.append(recorded) }
            replacements.append(UsageCacheStore.LogFileReplacement(
                filePath: path,
                fileSize: file.size,
                mtimeUs: mtimeUs,
                inode: 0,
                parsedOffset: 0,
                tailHash: 0,
                entries: log.entries
            ))
        }

        cacheStore.upsertLogUpdates(
            sourceId: sourceId,
            provider: .codex,
            fullReplacements: replacements,
            tailAppends: [],
            missingPaths: missingPaths
        )
        if !replacements.isEmpty, let newest = limits.max(by: { $0.recordedAt < $1.recordedAt }) {
            cacheStore.saveAuxPayload(
                sourceId: sourceId, kind: Self.limitsCacheKind, stamp: Self.limitsCacheStamp, value: newest
            )
        }
        return !replacements.isEmpty
    }

    private func loadLimits(sourceId: String) -> RecordedAccountLimits? {
        cacheStore.loadAuxPayload(
            sourceId: sourceId,
            kind: Self.limitsCacheKind,
            expectedStamp: Self.limitsCacheStamp,
            as: RecordedAccountLimits.self
        )
    }

    /// The existing log directories of a Codex home; picking its `sessions` folder works too.
    private static func logDirectories(in rawPath: String) -> [URL] {
        var home = URL(fileURLWithPath: DateUtils.expandTilde(rawPath))
        if logDirectories.contains(home.lastPathComponent) {
            home.deleteLastPathComponent()
        }
        return logDirectories
            .map { home.appendingPathComponent($0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    // MARK: - Aggregation

    /// Counts every response once. Archiving a session moves its file, so the same response is then
    /// indexed under both the old (missing) and the new path.
    private static func aggregate(
        _ entries: [UsageCacheStore.CachedLogEntry],
        pricing: PricingCatalog
    ) -> [String: DailyUsageRecord] {
        var byDate: [String: DailyUsageRecord] = [:]
        var dayKeys = DayKeyCache()
        var seenKeys = Set<String>()

        for entry in entries where entry.tokens.total > 0 {
            if let key = entry.messageId, !seenKeys.insert(key).inserted { continue }
            let day = dayKeys.key(for: Date(timeIntervalSince1970: TimeInterval(entry.timestampMs) / 1000))
            byDate[day, default: DailyUsageRecord(date: day)].record(
                model: entry.model ?? ModelUsageRecord.unattributedModel,
                tokens: entry.tokens,
                cost: entry.model.flatMap { cost(model: $0, tokens: entry.tokens, pricing: pricing) }
            )
        }
        return byDate
    }

    /// Priority-tier ("fast") requests are priced through the catalog's `-fast` variants.
    private static func cost(model: String, tokens: TokenUsage, pricing: PricingCatalog) -> Double? {
        pricing.estimatedCostDollars(model: tokens.isFast ? "\(model)-fast" : model, tokens: tokens)
    }
}
