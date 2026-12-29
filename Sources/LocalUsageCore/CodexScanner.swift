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
        let directories = Self.logDirectories(in: source.path)
        let hasNewData = syncLogs(in: directories, sourceId: source.id, since: since)
        return cacheStore.logSnapshot(
            for: source,
            daysBack: daysBack,
            pricing: pricing,
            now: now,
            started: started,
            hasNewData: hasNewData,
            warning: directories.isEmpty ? .missingSessionsDirectory : nil,
            recordedLimits: loadLimits(sourceId: source.id)
        )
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
}
