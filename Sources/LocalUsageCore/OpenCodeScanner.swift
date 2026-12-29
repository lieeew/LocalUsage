import Foundation

/// Reads opencode usage from its local SQLite databases.
///
/// Every session is indexed like a log file of its own, so only changed sessions are read again and
/// usage survives when a session is deleted in opencode.
public final class OpenCodeScanner: Sendable {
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
        let databases = Self.databases(in: URL(fileURLWithPath: DateUtils.expandTilde(source.path)))
        let hasNewData = syncSessions(in: databases, sourceId: source.id, since: since)
        return cacheStore.logSnapshot(
            for: source,
            daysBack: daysBack,
            pricing: pricing,
            now: now,
            started: started,
            hasNewData: hasNewData,
            warning: databases.isEmpty ? .missingOpenCodeDatabase : nil
        )
    }

    /// `opencode.db` plus the `opencode-<channel>.db` files of preview builds.
    static func databases(in directory: URL) -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "db" && $0.lastPathComponent.hasPrefix("opencode") }
            .sorted { $0.path < $1.path }
    }

    // MARK: - Incremental Sync

    /// Re-reads changed sessions into the cache. Returns whether any usage was (re)indexed.
    private func syncSessions(in databases: [URL], sourceId: String, since: Date) -> Bool {
        let indexed = cacheStore.loadIndexedFiles(sourceId: sourceId, provider: ProviderKind.opencode.rawValue)
        let sinceMs = UsageCacheStore.timestampMs(from: since)
        var presentPaths = Set<String>()
        var replacements: [UsageCacheStore.LogFileReplacement] = []

        for url in databases {
            guard let database = OpenCodeDatabase(url: url), let sessions = database.sessions() else {
                // Locked or unreadable right now, which says nothing about its sessions being gone.
                presentPaths.formUnion(indexed.keys.filter { $0.hasPrefix(url.path + "/") })
                continue
            }
            for session in sessions {
                let path = "\(url.path)/\(session.table.name)/\(session.id)"
                presentPaths.insert(path)
                let size = UInt64(session.responseCount)
                let mtimeUs = session.updatedMs * 1000
                if let stamp = indexed[path], !stamp.isMissing, stamp.fileSize == size, stamp.mtimeUs == mtimeUs {
                    continue
                }
                guard session.updatedMs >= sinceMs, let entries = database.entries(of: session) else { continue }
                replacements.append(UsageCacheStore.LogFileReplacement(
                    filePath: path, fileSize: size, mtimeUs: mtimeUs, entries: entries
                ))
            }
        }

        cacheStore.upsertLogUpdates(
            sourceId: sourceId,
            provider: .opencode,
            fullReplacements: replacements,
            tailAppends: [],
            missingPaths: indexed.values.filter { !$0.isMissing && !presentPaths.contains($0.filePath) }.map(\.filePath)
        )
        return !replacements.isEmpty
    }
}
