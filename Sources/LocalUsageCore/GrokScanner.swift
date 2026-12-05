import Foundation

public final class GrokScanner: @unchecked Sendable {
    private struct UsageEvent: Sendable {
        let timestamp: Date
        let model: String
        let tokens: TokenUsage
        let requests: Int
    }

    private struct CachedFile {
        let size: UInt64
        let mtime: Date
        let events: [UsageEvent]
    }

    private struct DiscoveredFile {
        let url: URL
        let size: UInt64
        let mtime: Date
    }

    private struct UsageFile: Decodable {
        var turns: [Turn]?
    }

    private struct Turn: Decodable {
        var endedAt: String?
        var inputTokens: Int64?
        var outputTokens: Int64?
        var cachedReadTokens: Int64?
        var cacheCreationTokens: Int64?
        var modelCalls: Int?
        var primaryModelId: String?
        var modelUsage: [String: ModelSlice]?
    }

    private struct ModelSlice: Decodable {
        var inputTokens: Int64?
        var outputTokens: Int64?
        var cachedReadTokens: Int64?
        var cacheCreationTokens: Int64?
        var modelCalls: Int?
    }

    private let cacheLock = NSLock()
    private var fileCache: [String: CachedFile] = [:]

    public init() {}

    public func clearMemoryCache() {
        cacheLock.lock()
        fileCache.removeAll()
        cacheLock.unlock()
    }

    public func scan(
        source: TrackedSource,
        daysBack: Int = 95,
        pricing: PricingCatalog = .bundled,
        now: Date = Date()
    ) -> SourceUsageSnapshot {
        let started = Date()
        let sessionsURL = sessionsDirectory(source.path)
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)
        let sessionsExist = FileManager.default.fileExists(atPath: sessionsURL.path)

        var files = discoverUsageFiles(in: sessionsURL)
        files.sort { $0.url.path < $1.url.path }

        cacheLock.lock()
        var nextCache = fileCache
        cacheLock.unlock()

        var events: [UsageEvent] = []
        for file in files {
            if file.mtime < since {
                continue
            }
            let key = file.url.path
            let parsed: [UsageEvent]
            if let cached = nextCache[key], cached.size == file.size, cached.mtime == file.mtime {
                parsed = cached.events
            } else {
                parsed = parseFile(at: file.url)
                nextCache[key] = CachedFile(size: file.size, mtime: file.mtime, events: parsed)
            }
            events.append(contentsOf: parsed)
        }

        cacheLock.lock()
        fileCache = nextCache
        cacheLock.unlock()

        return SourceUsageSnapshot(
            source: source,
            accuracy: .exactLocalLog,
            dailyByDate: aggregate(events: events, since: since, pricing: pricing),
            scannedAt: Date(),
            scanDurationMs: elapsedMs(since: started),
            warning: sessionsExist ? nil : .missingSessionsDirectory
        )
    }

    private func sessionsDirectory(_ rawPath: String) -> URL {
        let url = URL(fileURLWithPath: DateUtils.expandTilde(rawPath)).standardizedFileURL
        if url.lastPathComponent == "sessions",
           url.deletingLastPathComponent().lastPathComponent == "agent-host" {
            return url
        }
        return url.appendingPathComponent("agent-host/sessions", isDirectory: true)
    }

    private func discoverUsageFiles(in sessionsDir: URL) -> [DiscoveredFile] {
        guard let dirs = try? FileManager.default.contentsOfDirectory(
            at: sessionsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var result: [DiscoveredFile] = []
        for dir in dirs {
            let file = dir.appendingPathComponent("usage.json")
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            result.append(DiscoveredFile(
                url: file,
                size: UInt64(values.fileSize ?? 0),
                mtime: values.contentModificationDate ?? .distantPast
            ))
        }
        return result
    }

    private func parseFile(at url: URL) -> [UsageEvent] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
              let file = try? JSONDecoder().decode(UsageFile.self, from: data) else {
            return []
        }
        return (file.turns ?? []).flatMap(events(in:))
    }

    private func events(in turn: Turn) -> [UsageEvent] {
        guard let endedAt = turn.endedAt, let timestamp = DateUtils.parseISOTimestamp(endedAt) else {
            return []
        }
        if let usage = turn.modelUsage, !usage.isEmpty {
            return usage.compactMap { model, slice in
                event(
                    timestamp: timestamp,
                    model: model,
                    input: slice.inputTokens ?? 0,
                    output: slice.outputTokens ?? 0,
                    cacheRead: slice.cachedReadTokens ?? 0,
                    cacheWrite: slice.cacheCreationTokens ?? 0,
                    modelCalls: slice.modelCalls
                )
            }
        }
        guard let parsed = event(
            timestamp: timestamp,
            model: turn.primaryModelId ?? "",
            input: turn.inputTokens ?? 0,
            output: turn.outputTokens ?? 0,
            cacheRead: turn.cachedReadTokens ?? 0,
            cacheWrite: turn.cacheCreationTokens ?? 0,
            modelCalls: turn.modelCalls
        ) else { return [] }
        return [parsed]
    }

    private func event(
        timestamp: Date,
        model: String,
        input: Int64,
        output: Int64,
        cacheRead: Int64,
        cacheWrite: Int64,
        modelCalls: Int?
    ) -> UsageEvent? {
        let read = max(0, cacheRead)
        let write = max(0, cacheWrite)
        let tokens = TokenUsage(
            input: max(0, input - read - write),
            output: max(0, output),
            cacheWrite5m: write,
            cacheRead: read
        )
        guard tokens.total > 0 else { return nil }
        let name = model.isEmpty ? ModelUsageRecord.unattributedModel : model
        let requests = modelCalls.map { max(0, $0) } ?? 1
        return UsageEvent(timestamp: timestamp, model: name, tokens: tokens, requests: requests)
    }

    private func aggregate(
        events: [UsageEvent],
        since: Date,
        pricing: PricingCatalog
    ) -> [String: DailyUsageRecord] {
        var byDate: [String: DailyUsageRecord] = [:]
        var dayKeys = DayKeyCache()
        for event in events {
            guard event.timestamp >= since else { continue }
            let dayKey = dayKeys.key(for: event.timestamp)
            // usage.json labels an unnamed side call "default". The catalog aliases that
            // word to Cursor's auto router, which is a different model.
            let cost = event.model == "default"
                ? nil
                : pricing.estimatedCostDollars(model: event.model, tokens: event.tokens)
            byDate[dayKey, default: DailyUsageRecord(date: dayKey)]
                .record(model: event.model, tokens: event.tokens, cost: cost, requests: event.requests)
        }
        return byDate
    }

    private func elapsedMs(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000.0)
    }
}
