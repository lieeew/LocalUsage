import Foundation
import SQLite3

public final class CursorLocalScanner: @unchecked Sendable {
    private static let charsPerToken: Int64 = 4

    private struct CachedTranscript {
        let size: UInt64
        let mtime: Date
        let inputTokensEst: Int64
        let outputTokensEst: Int64
    }

    private struct CachedCSVAux: Codable {
        let daily: [String: DailyUsageRecord]
        let rowCount: Int
        let dateRange: String?
    }

    private let cacheStore: UsageCacheStore?
    private let cacheLock = NSLock()
    private var transcriptCache: [String: CachedTranscript] = [:]

    public init(cacheStore: UsageCacheStore? = nil) {
        self.cacheStore = cacheStore
    }

    public func clearMemoryCache() {
        cacheLock.lock()
        transcriptCache.removeAll()
        cacheLock.unlock()
    }

    public func scan(
        source: TrackedSource,
        daysBack: Int = 95,
        pricing: PricingCatalog = .bundled,
        stateDBPathOverride: String? = nil,
        csvCacheURL: URL = AccountConfigManager.cursorCSVCacheURL(),
        now: Date = Date()
    ) -> SourceUsageSnapshot {
        if let cacheStore, cacheStore.isAvailable {
            return scanWithCacheStore(
                cacheStore,
                source: source,
                daysBack: daysBack,
                pricing: pricing,
                stateDBPathOverride: stateDBPathOverride,
                csvCacheURL: csvCacheURL,
                now: now
            )
        }
        return scanInMemory(
            source: source,
            daysBack: daysBack,
            pricing: pricing,
            stateDBPathOverride: stateDBPathOverride,
            csvCacheURL: csvCacheURL,
            now: now
        )
    }

    private func scanInMemory(
        source: TrackedSource,
        daysBack: Int,
        pricing: PricingCatalog,
        stateDBPathOverride: String?,
        csvCacheURL: URL,
        now: Date
    ) -> SourceUsageSnapshot {
        let started = Date()
        let cursorHome = URL(fileURLWithPath: DateUtils.expandTilde(source.path))
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)
        let sinceDayKey = DateUtils.localDayKey(from: since)

        // 1. Read ai-code-tracking.db (lightweight SQLite: models, request counts, conversationId -> model map, scored commits).
        let trackingDB = cursorHome.appendingPathComponent("ai-tracking/ai-code-tracking.db")
        let tracking = readAITrackingDB(at: trackingDB, since: since)

        // 2. Read agent-transcripts JSONL files for offline token estimation + session counts.
        let projectsDir = cursorHome.appendingPathComponent("projects")
        let (offlineDaily, sessionCount) = scanTranscripts(
            in: projectsDir,
            since: since,
            conversationModels: tracking.conversationModelMap,
            modelRequestsByDay: tracking.modelRequestsByDay,
            pricing: pricing
        )

        // 3. Read Cursor state.vscdb ItemTable ONLY (indexed range scan for aiCodeTracking.dailyStats.*).
        let stateDBURL = resolveStateDBURL(override: stateDBPathOverride)
        let dailyLines = readDailyAcceptedLines(from: stateDBURL, sinceDayKey: sinceDayKey)

        // 4. Load optional locally imported Cursor CSV rows (zero network).
        let csvRows = CursorCSVImporter.loadCachedRows(from: csvCacheURL)
        let csvDaily = CursorCSVImporter.aggregateDaily(rows: csvRows, sinceDateKey: sinceDayKey)

        let accuracy: DataAccuracy
        var mergedDaily = offlineDaily
        if !csvDaily.isEmpty {
            for (day, csvRecord) in csvDaily {
                // Exact CSV billing record supersedes estimated tokens for days covered by CSV.
                mergedDaily[day] = csvRecord
            }
            accuracy = offlineDaily.isEmpty ? .importedCSV : .hybridOfflineAndCSV
        } else {
            accuracy = .estimatedOffline
        }

        let csvRange: String?
        if let first = csvRows.first?.date, let last = csvRows.last?.date {
            csvRange = first == last ? first : "\(first) ~ \(last)"
        } else {
            csvRange = nil
        }

        let extras = CursorOfflineExtras(
            dailyLines: dailyLines,
            commitSummary: tracking.commitSummary,
            transcriptSessionCount: sessionCount,
            trackedHashRequestCount: tracking.totalDistinctRequests,
            importedCSVRowCount: csvRows.count,
            importedCSVDateRange: csvRange
        )

        return SourceUsageSnapshot(
            source: source,
            accuracy: accuracy,
            dailyByDate: mergedDaily,
            cursorExtras: extras,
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
        stateDBPathOverride: String?,
        csvCacheURL: URL,
        now: Date
    ) -> SourceUsageSnapshot {
        let started = Date()
        let cursorHome = URL(fileURLWithPath: DateUtils.expandTilde(source.path))
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)
        let sinceDayKey = DateUtils.localDayKey(from: since)
        let todayKey = DateUtils.localDayKey(from: now)
        let tzId = TimeZone.current.identifier

        var anyDataChanged = false

        // 1. ai-code-tracking.db (cached in source_aux_cache by DB + WAL stamp + sinceDayKey)
        let trackingDB = cursorHome.appendingPathComponent("ai-tracking/ai-code-tracking.db")
        let trackingStamp = dbStampHash(at: trackingDB, extra: sinceDayKey)
        let tracking: TrackingResult
        if let cachedTracking = store.loadAuxPayload(
            sourceId: source.id,
            kind: "cursor_tracking",
            expectedStamp: trackingStamp,
            as: TrackingResult.self
        ) {
            tracking = cachedTracking
        } else {
            tracking = readAITrackingDB(at: trackingDB, since: since)
            store.saveAuxPayload(sourceId: source.id, kind: "cursor_tracking", stamp: trackingStamp, value: tracking)
            anyDataChanged = true
        }

        // 2. state.vscdb ItemTable dailyStats (cached in source_aux_cache by DB + WAL stamp + sinceDayKey)
        let stateDBURL = resolveStateDBURL(override: stateDBPathOverride)
        let stateStamp = dbStampHash(at: stateDBURL, extra: sinceDayKey)
        let dailyLines: [CursorDailyLines]
        if let cachedLines = store.loadAuxPayload(
            sourceId: source.id,
            kind: "cursor_daily_lines",
            expectedStamp: stateStamp,
            as: [CursorDailyLines].self
        ) {
            dailyLines = cachedLines
        } else {
            dailyLines = readDailyAcceptedLines(from: stateDBURL, sinceDayKey: sinceDayKey)
            store.saveAuxPayload(sourceId: source.id, kind: "cursor_daily_lines", stamp: stateStamp, value: dailyLines)
            anyDataChanged = true
        }

        // 3. Imported CSV cache file (cached in source_aux_cache by file stamp + sinceDayKey)
        let csvStamp = fileStampHash(at: csvCacheURL, extra: sinceDayKey)
        let csvAux: CachedCSVAux
        if let cachedCSV = store.loadAuxPayload(
            sourceId: source.id,
            kind: "cursor_csv",
            expectedStamp: csvStamp,
            as: CachedCSVAux.self
        ) {
            csvAux = cachedCSV
        } else {
            let csvRows = CursorCSVImporter.loadCachedRows(from: csvCacheURL)
            let csvDaily = CursorCSVImporter.aggregateDaily(rows: csvRows, sinceDateKey: sinceDayKey)
            let csvRange: String?
            if let first = csvRows.first?.date, let last = csvRows.last?.date {
                csvRange = first == last ? first : "\(first) ~ \(last)"
            } else {
                csvRange = nil
            }
            csvAux = CachedCSVAux(daily: csvDaily, rowCount: csvRows.count, dateRange: csvRange)
            store.saveAuxPayload(sourceId: source.id, kind: "cursor_csv", stamp: csvStamp, value: csvAux)
            anyDataChanged = true
        }

        // 4. agent-transcripts JSONL incremental index
        let projectsDir = cursorHome.appendingPathComponent("projects")
        let discoveredFiles = discoverTranscriptFiles(in: projectsDir, since: since)
        let existingStamps = store.loadIndexedFiles(sourceId: source.id, provider: "cursor_transcript")
        let seenDiskPaths = Set(discoveredFiles.map { $0.url.path })

        var missingPaths: [String] = []
        for (path, stamp) in existingStamps where !stamp.isMissing && !seenDiskPaths.contains(path) {
            missingPaths.append(path)
        }

        var replacements: [UsageCacheStore.CursorTranscriptReplacement] = []
        for file in discoveredFiles {
            let path = file.url.path
            let mtimeUs = UsageCacheStore.timestampUs(from: file.mtime)
            if let cached = existingStamps[path],
               !cached.isMissing,
               cached.fileSize == file.size,
               cached.mtimeUs == mtimeUs {
                continue
            }
            let (inTok, outTok) = estimateTranscriptTokens(at: file.url)
            let conversationId = file.url.deletingPathExtension().lastPathComponent
            replacements.append(UsageCacheStore.CursorTranscriptReplacement(
                filePath: path,
                fileSize: file.size,
                mtimeUs: mtimeUs,
                conversationId: conversationId,
                inputTokensEst: inTok,
                outputTokensEst: outTok
            ))
        }

        if !replacements.isEmpty {
            anyDataChanged = true
        }
        if !replacements.isEmpty || !missingPaths.isEmpty {
            store.upsertCursorTranscripts(
                sourceId: source.id,
                replacements: replacements,
                missingPaths: missingPaths
            )
        }

        // Fast path: nothing changed across all 4 Cursor sources and snapshot matches pricing/day/timezone.
        if !anyDataChanged,
           var cachedSnap = store.loadCachedSnapshot(
               sourceId: source.id,
               daysBack: daysBack,
               pricingFingerprint: pricing.fingerprint,
               timezoneId: tzId,
               dayKey: todayKey
           ) {
            cachedSnap.source = source
            cachedSnap.scannedAt = Date()
            cachedSnap.scanDurationMs = elapsedMs(since: started)
            return cachedSnap
        }

        let sinceUs = UsageCacheStore.timestampUs(from: since)
        let cachedTranscripts = store.loadCursorTranscripts(sourceId: source.id, sinceUs: sinceUs)
        let (offlineDaily, sessionCount) = aggregateCachedTranscripts(
            cachedTranscripts,
            conversationModels: tracking.conversationModelMap,
            modelRequestsByDay: tracking.modelRequestsByDay,
            pricing: pricing
        )

        let accuracy: DataAccuracy
        var mergedDaily = offlineDaily
        if !csvAux.daily.isEmpty {
            for (day, csvRecord) in csvAux.daily {
                mergedDaily[day] = csvRecord
            }
            accuracy = offlineDaily.isEmpty ? .importedCSV : .hybridOfflineAndCSV
        } else {
            accuracy = .estimatedOffline
        }

        let extras = CursorOfflineExtras(
            dailyLines: dailyLines,
            commitSummary: tracking.commitSummary,
            transcriptSessionCount: sessionCount,
            trackedHashRequestCount: tracking.totalDistinctRequests,
            importedCSVRowCount: csvAux.rowCount,
            importedCSVDateRange: csvAux.dateRange
        )

        let snapshot = SourceUsageSnapshot(
            source: source,
            accuracy: accuracy,
            dailyByDate: mergedDaily,
            cursorExtras: extras,
            scannedAt: Date(),
            scanDurationMs: elapsedMs(since: started),
            warning: nil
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

    private func resolveStateDBURL(override: String?) -> URL {
        if let override {
            return URL(fileURLWithPath: DateUtils.expandTilde(override))
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
    }

    private func dbStampHash(at url: URL, extra: String) -> String {
        let fm = FileManager.default
        let dbAttrs = try? fm.attributesOfItem(atPath: url.path)
        let exists = dbAttrs != nil
        let dbSize = (dbAttrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let dbMtimeUs = (dbAttrs?[.modificationDate] as? Date).map(UsageCacheStore.timestampUs) ?? 0

        let walAttrs = try? fm.attributesOfItem(atPath: url.path + "-wal")
        let walSize = (walAttrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let walMtimeUs = (walAttrs?[.modificationDate] as? Date).map(UsageCacheStore.timestampUs) ?? 0

        return "\(exists ? 1 : 0)|\(dbSize)|\(dbMtimeUs)|\(walSize)|\(walMtimeUs)|\(extra)"
    }

    private func fileStampHash(at url: URL, extra: String) -> String {
        let fm = FileManager.default
        let attrs = try? fm.attributesOfItem(atPath: url.path)
        let exists = attrs != nil
        let size = (attrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let mtimeUs = (attrs?[.modificationDate] as? Date).map(UsageCacheStore.timestampUs) ?? 0
        return "\(exists ? 1 : 0)|\(size)|\(mtimeUs)|\(extra)"
    }

    private func discoverTranscriptFiles(in projectsDir: URL, since: Date) -> [(url: URL, size: UInt64, mtime: Date)] {
        let fm = FileManager.default
        guard let projectEntries = try? fm.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var jsonlFiles: [(url: URL, size: UInt64, mtime: Date)] = []
        for proj in projectEntries {
            let txDir = proj.appendingPathComponent("agent-transcripts")
            guard let enumerator = fm.enumerator(
                at: txDir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      vals.isRegularFile == true else { continue }
                let mtime = vals.contentModificationDate ?? .distantPast
                guard mtime >= since else { continue }
                jsonlFiles.append((fileURL, UInt64(vals.fileSize ?? 0), mtime))
            }
        }
        return jsonlFiles
    }

    private func aggregateCachedTranscripts(
        _ transcripts: [UsageCacheStore.CachedCursorTranscript],
        conversationModels: [String: String],
        modelRequestsByDay: [String: [String: Int]],
        pricing: PricingCatalog
    ) -> ([String: DailyUsageRecord], Int) {
        var byDate: [String: DailyUsageRecord] = [:]
        var sessionCount = 0

        for item in transcripts {
            let tokens = TokenUsage(input: item.inputTokensEst, output: item.outputTokensEst)
            guard tokens.total > 0 else { continue }
            sessionCount += 1

            let mtime = Date(timeIntervalSince1970: TimeInterval(item.mtimeUs) / 1_000_000.0)
            let dayKey = DateUtils.localDayKey(from: mtime)
            let modelName = conversationModels[item.conversationId] ?? "cursor-estimated"
            let estCost = modelName == "cursor-estimated"
                ? nil
                : pricing.estimatedCostDollars(model: modelName, tokens: tokens)

            var record = byDate[dayKey] ?? DailyUsageRecord(date: dayKey)
            record.tokens.add(tokens)
            record.requestCount += 1
            if let estCost {
                record.costUSD += estCost
                record.hasCost = true
            } else {
                record.hasUnpricedModels = true
            }

            var modelRec = record.models[modelName] ?? ModelUsageRecord(model: modelName)
            modelRec.tokens.add(tokens)
            modelRec.requestCount += 1
            if let estCost {
                modelRec.costUSD += estCost
                modelRec.hasCost = true
                modelRec.isPriced = true
            }
            record.models[modelName] = modelRec
            byDate[dayKey] = record
        }

        for (dayKey, modelCounts) in modelRequestsByDay {
            var record = byDate[dayKey] ?? DailyUsageRecord(date: dayKey)
            for (modelName, reqCount) in modelCounts {
                if var existing = record.models[modelName] {
                    existing.requestCount = max(existing.requestCount, reqCount)
                    record.models[modelName] = existing
                } else {
                    record.models[modelName] = ModelUsageRecord(
                        model: modelName,
                        tokens: .zero,
                        costUSD: 0,
                        hasCost: false,
                        isPriced: false,
                        requestCount: reqCount
                    )
                }
            }
            byDate[dayKey] = record
        }

        return (byDate, sessionCount)
    }

    // MARK: - Transcripts JSONL

    private func scanTranscripts(
        in projectsDir: URL,
        since: Date,
        conversationModels: [String: String],
        modelRequestsByDay: [String: [String: Int]],
        pricing: PricingCatalog
    ) -> ([String: DailyUsageRecord], Int) {
        let fm = FileManager.default
        guard let projectEntries = try? fm.contentsOfDirectory(
            at: projectsDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return ([:], 0)
        }

        var jsonlFiles: [(url: URL, size: UInt64, mtime: Date)] = []
        for proj in projectEntries {
            let txDir = proj.appendingPathComponent("agent-transcripts")
            guard let enumerator = fm.enumerator(
                at: txDir,
                includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            for case let fileURL as URL in enumerator {
                guard fileURL.pathExtension == "jsonl" else { continue }
                guard let vals = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]),
                      vals.isRegularFile == true else { continue }
                let mtime = vals.contentModificationDate ?? .distantPast
                guard mtime >= since else { continue }
                jsonlFiles.append((fileURL, UInt64(vals.fileSize ?? 0), mtime))
            }
        }

        cacheLock.lock()
        var nextCache = transcriptCache
        cacheLock.unlock()

        var byDate: [String: DailyUsageRecord] = [:]
        var sessionCount = 0

        for file in jsonlFiles {
            let key = file.url.path
            let est: CachedTranscript
            if let cached = nextCache[key], cached.size == file.size, cached.mtime == file.mtime {
                est = cached
            } else {
                let (inTok, outTok) = estimateTranscriptTokens(at: file.url)
                est = CachedTranscript(size: file.size, mtime: file.mtime, inputTokensEst: inTok, outputTokensEst: outTok)
                nextCache[key] = est
            }

            let tokens = TokenUsage(input: est.inputTokensEst, output: est.outputTokensEst)
            guard tokens.total > 0 else { continue }
            sessionCount += 1

            let dayKey = DateUtils.localDayKey(from: file.mtime)
            let conversationId = file.url.deletingPathExtension().lastPathComponent
            let modelName = conversationModels[conversationId] ?? "cursor-estimated"
            let estCost = modelName == "cursor-estimated"
                ? nil
                : pricing.estimatedCostDollars(model: modelName, tokens: tokens)

            var record = byDate[dayKey] ?? DailyUsageRecord(date: dayKey)
            record.tokens.add(tokens)
            record.requestCount += 1
            if let estCost {
                record.costUSD += estCost
                record.hasCost = true
            } else {
                record.hasUnpricedModels = true
            }

            var modelRec = record.models[modelName] ?? ModelUsageRecord(model: modelName)
            modelRec.tokens.add(tokens)
            modelRec.requestCount += 1
            if let estCost {
                modelRec.costUSD += estCost
                modelRec.hasCost = true
                modelRec.isPriced = true
            }
            record.models[modelName] = modelRec
            byDate[dayKey] = record
        }

        // Fold exact model request counts from ai-code-tracking.db so model breakdown reflects tracked AI edits even without transcripts.
        for (dayKey, modelCounts) in modelRequestsByDay {
            var record = byDate[dayKey] ?? DailyUsageRecord(date: dayKey)
            for (modelName, reqCount) in modelCounts {
                if var existing = record.models[modelName] {
                    existing.requestCount = max(existing.requestCount, reqCount)
                    record.models[modelName] = existing
                } else {
                    record.models[modelName] = ModelUsageRecord(
                        model: modelName,
                        tokens: .zero,
                        costUSD: 0,
                        hasCost: false,
                        isPriced: false,
                        requestCount: reqCount
                    )
                }
            }
            byDate[dayKey] = record
        }

        cacheLock.lock()
        transcriptCache = nextCache
        cacheLock.unlock()

        return (byDate, sessionCount)
    }

    private func estimateTranscriptTokens(at url: URL) -> (Int64, Int64) {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return (0, 0) }
        var userChars: Int64 = 0
        var assistantChars: Int64 = 0

        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let data = line.data(using: .utf8),
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { continue }
            let role = (obj["role"] as? String) ?? "assistant"
            let chars = extractMessageChars(obj)
            if role == "user" {
                userChars += chars
            } else {
                assistantChars += chars
            }
        }
        return (userChars / Self.charsPerToken, assistantChars / Self.charsPerToken)
    }

    private func extractMessageChars(_ obj: [String: Any]) -> Int64 {
        guard let message = obj["message"] as? [String: Any] else { return 0 }
        if let content = message["content"] as? [[String: Any]] {
            var sum: Int64 = 0
            for item in content {
                if let t = item["text"] as? String {
                    sum += Int64(t.count)
                }
            }
            return sum
        }
        if let text = message["content"] as? String {
            return Int64(text.count)
        }
        return 0
    }

    // MARK: - ai-code-tracking.db

    private struct TrackingResult: Codable {
        var conversationModelMap: [String: String] = [:]
        var modelRequestsByDay: [String: [String: Int]] = [:]
        var totalDistinctRequests: Int = 0
        var commitSummary: CursorCommitSummary = CursorCommitSummary()
    }

    private func readAITrackingDB(at url: URL, since: Date) -> TrackingResult {
        guard FileManager.default.fileExists(atPath: url.path),
              let db = openReadOnly(at: url)
        else { return TrackingResult() }
        defer { sqlite3_close(db) }

        var result = TrackingResult()
        let sinceMs = Int64(since.timeIntervalSince1970 * 1000.0)

        // 1. Model distribution & conversation -> model lookup.
        let hashSQL = """
        SELECT model, conversationId, requestId, COALESCE(timestamp, createdAt) AS ts
        FROM ai_code_hashes
        WHERE COALESCE(timestamp, createdAt) >= ?1
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, hashSQL, -1, &stmt, nil) == SQLITE_OK, let stmt {
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, sinceMs)

            var distinctReqPerDayModel: [String: [String: Set<String>]] = [:]
            var allDistinctReqs = Set<String>()
            var convModelVotes: [String: [String: Int]] = [:]

            while sqlite3_step(stmt) == SQLITE_ROW {
                let model = columnString(stmt, 0)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard !model.isEmpty else { continue }
                let convId = columnString(stmt, 1) ?? ""
                let reqId = columnString(stmt, 2) ?? ""
                let tsMs = sqlite3_column_int64(stmt, 3)

                if !convId.isEmpty {
                    convModelVotes[convId, default: [:]][model, default: 0] += 1
                }
                if tsMs > 0 {
                    let dt = Date(timeIntervalSince1970: TimeInterval(tsMs) / 1000.0)
                    let dayKey = DateUtils.localDayKey(from: dt)
                    let reqKey = reqId.isEmpty ? "\(tsMs)" : reqId
                    distinctReqPerDayModel[dayKey, default: [:]][model, default: []].insert(reqKey)
                    allDistinctReqs.insert(reqKey)
                }
            }

            result.totalDistinctRequests = allDistinctReqs.count
            for (convId, votes) in convModelVotes {
                if let top = votes.max(by: { $0.value < $1.value })?.key {
                    result.conversationModelMap[convId] = top
                }
            }
            for (day, models) in distinctReqPerDayModel {
                var counts: [String: Int] = [:]
                for (m, set) in models { counts[m] = set.count }
                result.modelRequestsByDay[day] = counts
            }
        }

        // 2. Scored commits summary.
        let commitSQL = """
        SELECT COUNT(*), COALESCE(SUM(linesAdded),0), COALESCE(SUM(composerLinesAdded),0),
               COALESCE(SUM(tabLinesAdded),0), COALESCE(SUM(humanLinesAdded),0)
        FROM scored_commits
        WHERE scoredAt >= ?1
        """
        var cstmt: OpaquePointer?
        if sqlite3_prepare_v2(db, commitSQL, -1, &cstmt, nil) == SQLITE_OK, let cstmt {
            defer { sqlite3_finalize(cstmt) }
            sqlite3_bind_int64(cstmt, 1, sinceMs)
            if sqlite3_step(cstmt) == SQLITE_ROW {
                result.commitSummary = CursorCommitSummary(
                    scoredCommitCount: Int(sqlite3_column_int64(cstmt, 0)),
                    totalLinesAdded: Int(sqlite3_column_int64(cstmt, 1)),
                    composerLinesAdded: Int(sqlite3_column_int64(cstmt, 2)),
                    tabLinesAdded: Int(sqlite3_column_int64(cstmt, 3)),
                    humanLinesAdded: Int(sqlite3_column_int64(cstmt, 4))
                )
            }
        }

        return result
    }

    // MARK: - state.vscdb (indexed ItemTable only — never touches cursorDiskKV)

    private struct RawDailyStats: Decodable {
        let date: String?
        let tabSuggestedLines: Int?
        let tabAcceptedLines: Int?
        let composerSuggestedLines: Int?
        let composerAcceptedLines: Int?
    }

    private func readDailyAcceptedLines(from stateDB: URL, sinceDayKey: String) -> [CursorDailyLines] {
        guard FileManager.default.fileExists(atPath: stateDB.path),
              let db = openReadOnlyImmutable(at: stateDB)
        else { return [] }
        defer { sqlite3_close(db) }

        let sql = """
        SELECT key, value FROM ItemTable
        WHERE key >= 'aiCodeTracking.dailyStats.' AND key < 'aiCodeTracking.dailyStats/'
        ORDER BY key ASC
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var byDate: [String: CursorDailyLines] = [:]
        while sqlite3_step(stmt) == SQLITE_ROW {
            guard let valueText = columnString(stmt, 1),
                  let data = valueText.data(using: .utf8),
                  let parsed = try? JSONDecoder().decode(RawDailyStats.self, from: data),
                  let dateKey = parsed.date,
                  dateKey >= sinceDayKey
            else { continue }

            byDate[dateKey] = CursorDailyLines(
                date: dateKey,
                tabSuggestedLines: parsed.tabSuggestedLines ?? 0,
                tabAcceptedLines: parsed.tabAcceptedLines ?? 0,
                composerSuggestedLines: parsed.composerSuggestedLines ?? 0,
                composerAcceptedLines: parsed.composerAcceptedLines ?? 0
            )
        }
        return byDate.values.sorted { $0.date < $1.date }
    }

    private func openReadOnly(at url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK {
            sqlite3_busy_timeout(db, 150)
            return db
        }
        if let db { sqlite3_close(db) }
        return openReadOnlyImmutable(at: url)
    }

    private func openReadOnlyImmutable(at url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        let encoded = url.path
            .replacingOccurrences(of: "%", with: "%25")
            .replacingOccurrences(of: " ", with: "%20")
            .replacingOccurrences(of: "?", with: "%3F")
        let uri = "file:\(encoded)?mode=ro&immutable=1"
        if sqlite3_open_v2(uri, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_URI | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK {
            return db
        }
        if let db { sqlite3_close(db) }
        return nil
    }

    private func columnString(_ stmt: OpaquePointer, _ idx: Int32) -> String? {
        guard let cstr = sqlite3_column_text(stmt, idx) else { return nil }
        return String(cString: cstr)
    }

    private func elapsedMs(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000.0)
    }
}
