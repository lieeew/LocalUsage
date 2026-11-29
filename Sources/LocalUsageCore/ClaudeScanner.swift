import Darwin
import Foundation

public final class ClaudeScanner: @unchecked Sendable {
    private static let tailHashWindowBytes = 64

    private struct ClaudeEntry: Sendable {
        let timestamp: Date
        let tokens: TokenUsage
        let messageId: String?
        let requestId: String?
        let isSidechain: Bool
        let hasSpeed: Bool
        let costUSD: Double?
        let model: String?
    }

    private struct CachedFile {
        let size: UInt64
        let mtime: Date
        let entries: [ClaudeEntry]
    }

    private struct ExactKey: Hashable {
        let messageId: String
        let requestId: String?
    }

    private struct IntraFileKey: Hashable {
        let messageId: String
        let requestId: String?
        let isSidechain: Bool
    }

    private let cacheStore: UsageCacheStore?
    private let cacheLock = NSLock()
    private var fileCache: [String: CachedFile] = [:]

    public init(cacheStore: UsageCacheStore? = nil) {
        self.cacheStore = cacheStore
    }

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
        if let cacheStore, cacheStore.isAvailable {
            return scanWithCacheStore(cacheStore, source: source, daysBack: daysBack, pricing: pricing, now: now)
        }
        return scanInMemory(source: source, daysBack: daysBack, pricing: pricing, now: now)
    }

    private func scanInMemory(
        source: TrackedSource,
        daysBack: Int,
        pricing: PricingCatalog,
        now: Date
    ) -> SourceUsageSnapshot {
        let started = Date()
        let rootURL = resolveRootDirectory(source.path)
        let projectsURL = rootURL.appendingPathComponent("projects")
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)

        var files = discoverJSONLFiles(in: projectsURL)
        guard !files.isEmpty else {
            return SourceUsageSnapshot(
                source: source,
                accuracy: .exactLocalLog,
                dailyByDate: [:],
                scannedAt: Date(),
                scanDurationMs: elapsedMs(since: started),
                warning: FileManager.default.fileExists(atPath: projectsURL.path) ? nil : .missingProjectsDirectory
            )
        }

        // Stable path order for deterministic deduplication.
        files.sort { $0.url.path < $1.url.path }

        var allEntries: [ClaudeEntry] = []
        cacheLock.lock()
        var nextCache = fileCache
        cacheLock.unlock()

        for file in files {
            if file.mtime < since {
                continue
            }
            let key = file.url.path
            let parsedEntries: [ClaudeEntry]
            if let cached = nextCache[key], cached.size == file.size, cached.mtime == file.mtime {
                parsedEntries = cached.entries
            } else {
                parsedEntries = parseFile(at: file.url)
                nextCache[key] = CachedFile(size: file.size, mtime: file.mtime, entries: parsedEntries)
            }
            allEntries.append(contentsOf: parsedEntries)
        }

        cacheLock.lock()
        fileCache = nextCache
        cacheLock.unlock()

        let deduped = deduplicate(allEntries)
        let daily = aggregate(entries: deduped, since: since, pricing: pricing)

        return SourceUsageSnapshot(
            source: source,
            accuracy: .exactLocalLog,
            dailyByDate: daily,
            scannedAt: Date(),
            scanDurationMs: elapsedMs(since: started),
            warning: nil
        )
    }

    private func scanWithCacheStore(
        _ store: UsageCacheStore,
        source: TrackedSource,
        daysBack: Int,
        pricing: PricingCatalog,
        now: Date
    ) -> SourceUsageSnapshot {
        let started = Date()
        let rootURL = resolveRootDirectory(source.path)
        let projectsURL = rootURL.appendingPathComponent("projects")
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)
        let todayKey = DateUtils.localDayKey(from: now)
        let tzId = TimeZone.current.identifier

        let projectsExists = FileManager.default.fileExists(atPath: projectsURL.path)
        let warning: SourceWarning? = projectsExists ? nil : .missingProjectsDirectory

        var files = discoverJSONLFiles(in: projectsURL)
        files.sort { $0.url.path < $1.url.path }

        let existingStamps = store.loadIndexedFiles(sourceId: source.id, provider: "claude")
        let seenDiskPaths = Set(files.map { $0.url.path })

        var missingPaths: [String] = []
        for (path, stamp) in existingStamps where !stamp.isMissing && !seenDiskPaths.contains(path) {
            missingPaths.append(path)
        }

        if files.isEmpty && existingStamps.isEmpty {
            return SourceUsageSnapshot(
                source: source,
                accuracy: .exactLocalLog,
                dailyByDate: [:],
                scannedAt: Date(),
                scanDurationMs: elapsedMs(since: started),
                warning: warning
            )
        }

        var fullReplacements: [UsageCacheStore.ClaudeFileReplacement] = []
        var tailAppends: [UsageCacheStore.ClaudeFileTailAppend] = []

        for file in files {
            if file.mtime < since {
                continue
            }
            let path = file.url.path
            let mtimeUs = UsageCacheStore.timestampUs(from: file.mtime)

            if let cached = existingStamps[path],
               !cached.isMissing,
               cached.fileSize == file.size,
               cached.mtimeUs == mtimeUs {
                continue
            }

            let inode = fileInode(atPath: path)
            if let cached = existingStamps[path],
               cached.inode != 0,
               cached.inode == inode,
               cached.parsedOffset > 0,
               file.size > cached.parsedOffset,
               let tailResult = tryParseTailAppend(
                   at: file.url,
                   previousOffset: cached.parsedOffset,
                   expectedTailHash: cached.tailHash,
                   currentSize: file.size
               ) {
                let compactNew = deduplicateIntraFile(tailResult.entries).map(toCachedEntry)
                tailAppends.append(UsageCacheStore.ClaudeFileTailAppend(
                    fileId: cached.id,
                    filePath: path,
                    fileSize: file.size,
                    mtimeUs: mtimeUs,
                    inode: inode,
                    parsedOffset: tailResult.newOffset,
                    tailHash: tailResult.newTailHash,
                    newEntries: compactNew
                ))
            } else {
                let parsed = parseFileWithTailMeta(at: file.url)
                let compact = deduplicateIntraFile(parsed.entries).map(toCachedEntry)
                fullReplacements.append(UsageCacheStore.ClaudeFileReplacement(
                    filePath: path,
                    fileSize: file.size,
                    mtimeUs: mtimeUs,
                    inode: inode,
                    parsedOffset: parsed.parsedOffset,
                    tailHash: parsed.tailHash,
                    entries: compact
                ))
            }
        }

        let hasDataChanges = !fullReplacements.isEmpty || !tailAppends.isEmpty
        if hasDataChanges || !missingPaths.isEmpty {
            store.upsertClaudeUpdates(
                sourceId: source.id,
                fullReplacements: fullReplacements,
                tailAppends: tailAppends,
                missingPaths: missingPaths
            )
        }

        // Fast path: zero usage data changed on disk and materialized snapshot matches pricing/day/timezone.
        if !hasDataChanges,
           var cachedSnap = store.loadCachedSnapshot(
               sourceId: source.id,
               daysBack: daysBack,
               pricingFingerprint: pricing.fingerprint,
               timezoneId: tzId,
               dayKey: todayKey
           ),
           cachedSnap.warning == warning {
            cachedSnap.source = source
            cachedSnap.scannedAt = Date()
            cachedSnap.scanDurationMs = elapsedMs(since: started)
            return cachedSnap
        }

        // Query a 1-day buffer before `since` so cross-file deduplication at the window boundary stays exact.
        let querySinceMs = UsageCacheStore.timestampMs(from: since) - 86_400_000
        let storedEntries = store.loadClaudeEntries(sourceId: source.id, sinceMs: querySinceMs).map(fromCachedEntry)
        let deduped = deduplicate(storedEntries)
        let daily = aggregate(entries: deduped, since: since, pricing: pricing)

        let snapshot = SourceUsageSnapshot(
            source: source,
            accuracy: .exactLocalLog,
            dailyByDate: daily,
            scannedAt: Date(),
            scanDurationMs: elapsedMs(since: started),
            warning: warning
        )
        store.saveSnapshot(
            snapshot,
            daysBack: daysBack,
            pricingFingerprint: pricing.fingerprint,
            timezoneId: tzId,
            dayKey: todayKey
        )
        return snapshot
    }

    private func resolveRootDirectory(_ rawPath: String) -> URL {
        let expanded = DateUtils.expandTilde(rawPath)
        let url = URL(fileURLWithPath: expanded)
        if url.lastPathComponent == "projects" {
            return url.deletingLastPathComponent()
        }
        return url
    }

    private struct DiscoveredFile {
        let url: URL
        let size: UInt64
        let mtime: Date
    }

    private func discoverJSONLFiles(in dir: URL) -> [DiscoveredFile] {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var result: [DiscoveredFile] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                  values.isRegularFile == true else { continue }
            result.append(DiscoveredFile(
                url: fileURL,
                size: UInt64(values.fileSize ?? 0),
                mtime: values.contentModificationDate ?? .distantPast
            ))
        }
        return result
    }

    private static let usageMarker = Data("\"usage\":{".utf8)

    private func parseFile(at url: URL) -> [ClaudeEntry] {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return []
        }
        return parseLines(in: data)
    }

    private func parseFileWithTailMeta(at url: URL) -> (entries: [ClaudeEntry], parsedOffset: UInt64, tailHash: UInt64) {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
            return ([], 0, 0)
        }
        let entries = parseLines(in: data)
        let offset = UInt64(data.count)
        let tailHash = computeTailHash(of: data)
        return (entries, offset, tailHash)
    }

    private func tryParseTailAppend(
        at url: URL,
        previousOffset: UInt64,
        expectedTailHash: UInt64,
        currentSize: UInt64
    ) -> (entries: [ClaudeEntry], newOffset: UInt64, newTailHash: UInt64)? {
        guard previousOffset > 0, currentSize > previousOffset else { return nil }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        let window = min(previousOffset, UInt64(Self.tailHashWindowBytes))
        let checkStart = previousOffset - window
        do {
            try handle.seek(toOffset: checkStart)
            let prefixPlusDelta = try handle.readToEnd() ?? Data()
            let windowInt = Int(window)
            guard prefixPlusDelta.count > windowInt else { return nil }

            let prefixSlice = prefixPlusDelta.prefix(windowInt)
            guard UsageCacheStore.fnv1a64(prefixSlice) == expectedTailHash else {
                return nil
            }

            let deltaData = prefixPlusDelta.subdata(in: windowInt..<prefixPlusDelta.count)
            // Ensure previousOffset sits on a line boundary (either previous char or first appended char is '\n').
            let prevEndedWithNewline = prefixSlice.last == 0x0A
            let deltaStartsWithNewline = deltaData.first == 0x0A
            guard prevEndedWithNewline || deltaStartsWithNewline else {
                return nil
            }

            let entries = parseLines(in: deltaData)
            let newOffset = checkStart + UInt64(prefixPlusDelta.count)
            let newTailHash = computeTailHash(of: prefixPlusDelta)
            return (entries, newOffset, newTailHash)
        } catch {
            return nil
        }
    }

    private func computeTailHash(of data: Data) -> UInt64 {
        guard !data.isEmpty else { return 0 }
        let len = min(data.count, Self.tailHashWindowBytes)
        return UsageCacheStore.fnv1a64(data.suffix(len))
    }

    private func fileInode(atPath path: String) -> UInt64 {
        var st = stat()
        guard stat(path, &st) == 0 else { return 0 }
        return UInt64(st.st_ino)
    }

    private func parseLines(in data: Data) -> [ClaudeEntry] {
        var entries: [ClaudeEntry] = []
        data.withUnsafeBytes { rawBuffer in
            guard let base = rawBuffer.bindMemory(to: UInt8.self).baseAddress else { return }
            let count = rawBuffer.count
            var lineStart = 0
            while lineStart < count {
                var lineEnd = lineStart
                while lineEnd < count && base[lineEnd] != 0x0A {
                    lineEnd += 1
                }
                let lineLen = lineEnd - lineStart
                if lineLen > 20 {
                    let slice = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: base + lineStart), count: lineLen, deallocator: .none)
                    if slice.range(of: Self.usageMarker) != nil {
                        entries.append(contentsOf: parseEntries(lineData: slice))
                    }
                }
                lineStart = lineEnd + 1
            }
        }
        return entries
    }

    private func parseEntries(lineData: Data) -> [ClaudeEntry] {
        guard let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any] else {
            return []
        }
        guard let timestampRaw = obj["timestamp"] as? String,
              let timestamp = DateUtils.parseISOTimestamp(timestampRaw),
              let message = obj["message"] as? [String: Any],
              let usage = message["usage"] as? [String: Any]
        else {
            return []
        }

        if hasUnsupportedNull(object: obj, message: message, usage: usage) {
            return []
        }
        guard let (tokens, hasSpeed) = parseTokenBreakdown(usage: usage) else {
            return []
        }
        guard isValidEntry(object: obj, message: message) else {
            return []
        }

        let rawModel = message["model"] as? String
        let model = rawModel.flatMap { m in (m.isEmpty || m == "<synthetic>") ? nil : m }
        let messageId = message["id"] as? String
        let requestId = obj["requestId"] as? String
        let isSidechain = (obj["isSidechain"] as? Bool) ?? false
        let costUSD = (obj["costUSD"] as? NSNumber)?.doubleValue

        let parent = ClaudeEntry(
            timestamp: timestamp,
            tokens: tokens,
            messageId: messageId,
            requestId: requestId,
            isSidechain: isSidechain,
            hasSpeed: hasSpeed,
            costUSD: costUSD,
            model: model
        )

        guard let iterations = usage["iterations"] as? [[String: Any]] else {
            return [parent]
        }

        var result = [parent]
        var advisorIndex = 0
        for iter in iterations {
            guard (iter["type"] as? String) == "advisor_message",
                  let advisorModel = iter["model"] as? String, !advisorModel.isEmpty,
                  let (advisorTokens, advisorHasSpeed) = parseTokenBreakdown(usage: iter)
            else { continue }

            result.append(ClaudeEntry(
                timestamp: timestamp,
                tokens: advisorTokens,
                messageId: messageId.map { "\($0):advisor:\(advisorIndex)" },
                requestId: requestId,
                isSidechain: isSidechain,
                hasSpeed: advisorHasSpeed,
                costUSD: nil,
                model: advisorModel
            ))
            advisorIndex += 1
        }
        return result
    }

    private func parseTokenBreakdown(usage: [String: Any]) -> (TokenUsage, Bool)? {
        guard let inputVal = int64Value(usage["input_tokens"]),
              let outputVal = int64Value(usage["output_tokens"])
        else { return nil }

        let speed = usage["speed"] as? String
        if let speed, speed != "fast" && speed != "standard" {
            return nil
        }

        let cacheWrite5m: Int64
        let cacheWrite1h: Int64
        if let cacheCreation = usage["cache_creation"] as? [String: Any] {
            cacheWrite5m = int64Value(cacheCreation["ephemeral_5m_input_tokens"]) ?? 0
            cacheWrite1h = int64Value(cacheCreation["ephemeral_1h_input_tokens"]) ?? 0
        } else {
            cacheWrite5m = int64Value(usage["cache_creation_input_tokens"]) ?? 0
            cacheWrite1h = 0
        }
        let cacheRead = int64Value(usage["cache_read_input_tokens"]) ?? 0

        return (
            TokenUsage(
                input: inputVal,
                output: outputVal,
                cacheWrite5m: cacheWrite5m,
                cacheWrite1h: cacheWrite1h,
                cacheRead: cacheRead,
                isFast: speed == "fast"
            ),
            speed != nil
        )
    }

    private func int64Value(_ value: Any?) -> Int64? {
        guard let num = value as? NSNumber else { return nil }
        // Reject booleans bridged as NSNumber.
        if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
        let d = num.doubleValue
        guard d.isFinite else { return nil }
        return max(0, Int64(d))
    }

    private func isValidEntry(object: [String: Any], message: [String: Any]) -> Bool {
        if let version = object["version"] as? String, !isSemverPrefix(version) {
            return false
        }
        for key in ["sessionId", "requestId"] {
            if let text = object[key] as? String, text.isEmpty { return false }
        }
        for key in ["id", "model"] {
            if let text = message[key] as? String, text.isEmpty { return false }
        }
        return true
    }

    private func isSemverPrefix(_ value: String) -> Bool {
        let parts = value.split(separator: ".")
        guard parts.count >= 3 else { return false }
        return parts[0].allSatisfy(\.isNumber)
            && parts[1].allSatisfy(\.isNumber)
            && (parts[2].first?.isNumber == true)
    }

    private func hasUnsupportedNull(object: [String: Any], message: [String: Any], usage: [String: Any]) -> Bool {
        let objectFields = ["cwd", "costUSD", "version", "sessionId", "requestId", "isApiErrorMessage"]
        let messageFields = ["id", "model"]
        let usageFields = ["speed", "cache_read_input_tokens", "cache_creation_input_tokens"]

        if objectFields.contains(where: { object[$0] is NSNull }) { return true }
        if messageFields.contains(where: { message[$0] is NSNull }) { return true }
        if usageFields.contains(where: { usage[$0] is NSNull }) { return true }
        return false
    }

    private func deduplicate(_ entries: [ClaudeEntry]) -> [ClaudeEntry] {
        var deduped: [ClaudeEntry] = []
        deduped.reserveCapacity(entries.count)
        var exactIndex: [ExactKey: Int] = [:]
        var messageIndex: [String: [Int]] = [:]

        for entry in entries {
            guard let msgId = entry.messageId else {
                deduped.append(entry)
                continue
            }
            let key = ExactKey(messageId: msgId, requestId: entry.requestId)
            let collision: Int? = exactIndex[key] ?? messageIndex[msgId]?.first(where: { idx in
                entry.isSidechain || deduped[idx].isSidechain
            })

            if let idx = collision {
                if shouldReplace(candidate: entry, existing: deduped[idx]) {
                    let old = deduped[idx]
                    if let oldId = old.messageId {
                        exactIndex.removeValue(forKey: ExactKey(messageId: oldId, requestId: old.requestId))
                    }
                    deduped[idx] = entry
                    exactIndex[key] = idx
                }
                continue
            }

            let idx = deduped.count
            deduped.append(entry)
            exactIndex[key] = idx
            messageIndex[msgId, default: []].append(idx)
        }
        return deduped
    }

    private func deduplicateIntraFile(_ entries: [ClaudeEntry]) -> [ClaudeEntry] {
        var out: [ClaudeEntry] = []
        out.reserveCapacity(entries.count)
        var indexByKey: [IntraFileKey: Int] = [:]

        for entry in entries {
            guard let msgId = entry.messageId else {
                out.append(entry)
                continue
            }
            let key = IntraFileKey(messageId: msgId, requestId: entry.requestId, isSidechain: entry.isSidechain)
            if let idx = indexByKey[key] {
                if shouldReplace(candidate: entry, existing: out[idx]) {
                    out[idx] = entry
                }
            } else {
                indexByKey[key] = out.count
                out.append(entry)
            }
        }
        return out
    }

    private func toCachedEntry(_ entry: ClaudeEntry) -> UsageCacheStore.CachedClaudeEntry {
        UsageCacheStore.CachedClaudeEntry(
            timestampMs: UsageCacheStore.timestampMs(from: entry.timestamp),
            tokens: entry.tokens,
            messageId: entry.messageId,
            requestId: entry.requestId,
            isSidechain: entry.isSidechain,
            hasSpeed: entry.hasSpeed,
            costUSD: entry.costUSD,
            model: entry.model
        )
    }

    private func fromCachedEntry(_ entry: UsageCacheStore.CachedClaudeEntry) -> ClaudeEntry {
        ClaudeEntry(
            timestamp: Date(timeIntervalSince1970: TimeInterval(entry.timestampMs) / 1000.0),
            tokens: entry.tokens,
            messageId: entry.messageId,
            requestId: entry.requestId,
            isSidechain: entry.isSidechain,
            hasSpeed: entry.hasSpeed,
            costUSD: entry.costUSD,
            model: entry.model
        )
    }

    private func shouldReplace(candidate: ClaudeEntry, existing: ClaudeEntry) -> Bool {
        if candidate.isSidechain != existing.isSidechain {
            return existing.isSidechain
        }
        let ct = candidate.tokens.total
        let et = existing.tokens.total
        if ct != et {
            return ct > et
        }
        return candidate.hasSpeed && !existing.hasSpeed
    }

    private func aggregate(
        entries: [ClaudeEntry],
        since: Date,
        pricing: PricingCatalog
    ) -> [String: DailyUsageRecord] {
        var byDate: [String: DailyUsageRecord] = [:]

        for entry in entries {
            guard entry.timestamp >= since else { continue }
            guard entry.tokens.total > 0 else { continue }

            let dayKey = DateUtils.localDayKey(from: entry.timestamp)
            let modelName = entry.model?.trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedModel = (modelName?.isEmpty == false) ? modelName! : "unattributed"

            let resolvedCost: Double?
            if let carried = entry.costUSD {
                resolvedCost = carried
            } else if let m = modelName, !m.isEmpty {
                resolvedCost = pricing.estimatedCostDollars(model: m, tokens: entry.tokens)
            } else {
                resolvedCost = nil
            }

            var record = byDate[dayKey] ?? DailyUsageRecord(date: dayKey)
            record.tokens.add(entry.tokens)
            record.requestCount += 1
            if let cost = resolvedCost {
                record.costUSD += cost
                record.hasCost = true
            } else {
                record.hasUnpricedModels = true
            }

            var modelRec = record.models[normalizedModel] ?? ModelUsageRecord(model: normalizedModel)
            modelRec.tokens.add(entry.tokens)
            modelRec.requestCount += 1
            if let cost = resolvedCost {
                modelRec.costUSD += cost
                modelRec.hasCost = true
                modelRec.isPriced = true
            }
            record.models[normalizedModel] = modelRec
            byDate[dayKey] = record
        }

        return byDate
    }

    private func elapsedMs(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000.0)
    }
}
