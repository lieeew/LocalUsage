import Foundation
import SQLite3

public final class AntigravityScanner: @unchecked Sendable {
    public static let maxBlobBytes: Int64 = 1_048_576
    private static let batchSize: Int64 = 16

    private struct ResolvedEvent: Sendable {
        let model: String
        let inputTokens: Int64
        let outputTokens: Int64
        let cacheReadTokens: Int64
        let timestamp: Date
    }

    private struct CachedDB {
        let dbSize: UInt64
        let dbMtime: Date
        let walSize: UInt64
        let walMtime: Date?
        let events: [ResolvedEvent]
    }

    private let cacheStore: UsageCacheStore?
    private let cacheLock = NSLock()
    private var dbCache: [String: CachedDB] = [:]

    public init(cacheStore: UsageCacheStore? = nil) {
        self.cacheStore = cacheStore
    }

    public func clearMemoryCache() {
        cacheLock.lock()
        dbCache.removeAll()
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
        let convDir = resolveConversationsDir(source.path)
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)

        let dbURLs = discoverDatabases(in: convDir)
        guard !dbURLs.isEmpty else {
            return SourceUsageSnapshot(
                source: source,
                accuracy: .exactLocalLog,
                dailyByDate: [:],
                scannedAt: Date(),
                scanDurationMs: elapsedMs(since: started),
                warning: FileManager.default.fileExists(atPath: convDir.path) ? nil : .missingConversationsDirectory
            )
        }

        cacheLock.lock()
        var nextCache = dbCache
        cacheLock.unlock()

        var allEvents: [ResolvedEvent] = []
        for url in dbURLs {
            let meta = fileStamp(for: url)
            let effectiveMtime = max(meta.dbMtime, meta.walMtime ?? .distantPast)
            if effectiveMtime < since {
                continue
            }
            let key = url.path
            let events: [ResolvedEvent]
            if let cached = nextCache[key],
               cached.dbSize == meta.dbSize,
               cached.dbMtime == meta.dbMtime,
               cached.walSize == meta.walSize,
               cached.walMtime == meta.walMtime {
                events = cached.events
            } else {
                events = readDatabase(at: url, fallbackDate: effectiveMtime)
                nextCache[key] = CachedDB(
                    dbSize: meta.dbSize,
                    dbMtime: meta.dbMtime,
                    walSize: meta.walSize,
                    walMtime: meta.walMtime,
                    events: events
                )
            }
            allEvents.append(contentsOf: events)
        }

        cacheLock.lock()
        dbCache = nextCache
        cacheLock.unlock()

        let daily = aggregate(events: allEvents, since: since, pricing: pricing)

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
        let convDir = resolveConversationsDir(source.path)
        let since = DateUtils.startOfLocalDay(daysAgo: max(1, daysBack), from: now)
        let todayKey = DateUtils.localDayKey(from: now)
        let tzId = TimeZone.current.identifier

        let convExists = FileManager.default.fileExists(atPath: convDir.path)
        let warning: SourceWarning? = convExists ? nil : .missingConversationsDirectory

        let dbURLs = discoverDatabases(in: convDir)
        let existingStamps = store.loadIndexedFiles(sourceId: source.id, provider: "antigravity")
        let seenDiskPaths = Set(dbURLs.map(\.path))

        var missingPaths: [String] = []
        for (path, stamp) in existingStamps where !stamp.isMissing && !seenDiskPaths.contains(path) {
            missingPaths.append(path)
        }

        if dbURLs.isEmpty && existingStamps.isEmpty {
            return SourceUsageSnapshot(
                source: source,
                accuracy: .exactLocalLog,
                dailyByDate: [:],
                scannedAt: Date(),
                scanDurationMs: elapsedMs(since: started),
                warning: warning
            )
        }

        var replacements: [UsageCacheStore.AGYFileReplacement] = []

        for url in dbURLs {
            let meta = fileStamp(for: url)
            let effectiveMtime = max(meta.dbMtime, meta.walMtime ?? .distantPast)
            if effectiveMtime < since {
                continue
            }

            let path = url.path
            let dbMtimeUs = UsageCacheStore.timestampUs(from: meta.dbMtime)
            let walMtimeUs = meta.walMtime.map { UsageCacheStore.timestampUs(from: $0) } ?? 0

            if let cached = existingStamps[path],
               !cached.isMissing,
               cached.fileSize == meta.dbSize,
               cached.mtimeUs == dbMtimeUs,
               cached.walSize == meta.walSize,
               cached.walMtimeUs == walMtimeUs {
                continue
            }

            let parsedEvents = readDatabase(at: url, fallbackDate: effectiveMtime).map { ev in
                UsageCacheStore.CachedAGYEvent(
                    timestampMs: UsageCacheStore.timestampMs(from: ev.timestamp),
                    model: ev.model,
                    inputTokens: ev.inputTokens,
                    outputTokens: ev.outputTokens,
                    cacheReadTokens: ev.cacheReadTokens
                )
            }

            replacements.append(UsageCacheStore.AGYFileReplacement(
                filePath: path,
                dbSize: meta.dbSize,
                dbMtimeUs: dbMtimeUs,
                walSize: meta.walSize,
                walMtimeUs: walMtimeUs,
                events: parsedEvents
            ))
        }

        let hasDataChanges = !replacements.isEmpty
        if hasDataChanges || !missingPaths.isEmpty {
            store.upsertAntigravityUpdates(
                sourceId: source.id,
                replacements: replacements,
                missingPaths: missingPaths
            )
        }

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

        let sinceMs = UsageCacheStore.timestampMs(from: since)
        let storedEvents = store.loadAntigravityEvents(sourceId: source.id, sinceMs: sinceMs).map { ev in
            ResolvedEvent(
                model: ev.model,
                inputTokens: ev.inputTokens,
                outputTokens: ev.outputTokens,
                cacheReadTokens: ev.cacheReadTokens,
                timestamp: Date(timeIntervalSince1970: TimeInterval(ev.timestampMs) / 1000.0)
            )
        }
        let daily = aggregate(events: storedEvents, since: since, pricing: pricing)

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

    private func resolveConversationsDir(_ rawPath: String) -> URL {
        let url = URL(fileURLWithPath: DateUtils.expandTilde(rawPath))
        if url.lastPathComponent == "conversations" {
            return url
        }
        return url.appendingPathComponent("conversations")
    }

    private func discoverDatabases(in dir: URL) -> [URL] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }
        return items
            .filter { $0.pathExtension == "db" }
            .sorted { $0.path < $1.path }
    }

    private struct DBStamp {
        let dbSize: UInt64
        let dbMtime: Date
        let walSize: UInt64
        let walMtime: Date?
    }

    private func fileStamp(for dbURL: URL) -> DBStamp {
        let fm = FileManager.default
        let dbAttrs = try? fm.attributesOfItem(atPath: dbURL.path)
        let dbSize = (dbAttrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let dbMtime = (dbAttrs?[.modificationDate] as? Date) ?? .distantPast

        let walPath = dbURL.path + "-wal"
        let walAttrs = try? fm.attributesOfItem(atPath: walPath)
        let walSize = (walAttrs?[.size] as? NSNumber)?.uint64Value ?? 0
        let walMtime = walAttrs?[.modificationDate] as? Date

        return DBStamp(dbSize: dbSize, dbMtime: dbMtime, walSize: walSize, walMtime: walMtime)
    }

    private func openReadOnly(at url: URL) -> OpaquePointer? {
        var db: OpaquePointer?
        // First open standard READONLY so SQLite reads uncommitted WAL pages on actively-open DBs.
        if sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK, let conn = db {
            sqlite3_busy_timeout(conn, 150)
            // Closed WAL-mode DBs without an existing -shm fail at prepare/step under READONLY.
            // Probe schema readability; if it fails, fall back to immutable=1 below.
            var probe: OpaquePointer?
            if sqlite3_prepare_v2(conn, "SELECT 1 FROM sqlite_master LIMIT 1", -1, &probe, nil) == SQLITE_OK {
                sqlite3_finalize(probe)
                return conn
            }
            if let probe { sqlite3_finalize(probe) }
            sqlite3_close(conn)
            db = nil
        } else if let db {
            sqlite3_close(db)
        }
        db = nil

        // Fallback to immutable URI for closed WAL DBs or read-only filesystems.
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

    private func readDatabase(at url: URL, fallbackDate: Date) -> [ResolvedEvent] {
        guard let db = openReadOnly(at: url) else { return [] }
        defer { sqlite3_close(db) }

        let rawEvents = readGenMetadataEvents(db: db)
        guard !rawEvents.isEmpty else { return [] }

        let needsStepTimestamps = rawEvents.contains { $0.timestampSeconds == nil }
        var uuidTimestamps: [String: Int64] = [:]
        var fallbackStepTs: Int64?

        if needsStepTimestamps {
            let neededUUIDs = Set(rawEvents.compactMap { $0.timestampSeconds == nil ? $0.generationUUID : nil })
            let (mapped, latestStep) = readStepTimestamps(db: db, neededUUIDs: neededUUIDs)
            uuidTimestamps = mapped
            fallbackStepTs = latestStep
        }

        return rawEvents.map { event in
            let ts: Date
            if let direct = event.timestampSeconds {
                ts = Date(timeIntervalSince1970: TimeInterval(direct))
            } else if let uid = event.generationUUID, let mapped = uuidTimestamps[uid] {
                ts = Date(timeIntervalSince1970: TimeInterval(mapped))
            } else if let latestStep = fallbackStepTs {
                ts = Date(timeIntervalSince1970: TimeInterval(latestStep))
            } else {
                ts = fallbackDate
            }

            return ResolvedEvent(
                model: event.model,
                inputTokens: event.inputTokens,
                outputTokens: event.outputTokens,
                cacheReadTokens: event.cacheReadTokens,
                timestamp: ts
            )
        }
    }

    private func readGenMetadataEvents(db: OpaquePointer) -> [AntigravityGenerationEvent] {
        let sql = """
        SELECT idx, CASE WHEN length(data) <= \(Self.maxBlobBytes) THEN data ELSE NULL END AS data
        FROM gen_metadata WHERE idx > ?1 AND data IS NOT NULL ORDER BY idx LIMIT \(Self.batchSize)
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return []
        }
        defer { sqlite3_finalize(stmt) }

        var lastIdx: Int64 = -1
        var events: [AntigravityGenerationEvent] = []

        while true {
            sqlite3_reset(stmt)
            sqlite3_bind_int64(stmt, 1, lastIdx)
            var count = 0
            var stalled = false

            while sqlite3_step(stmt) == SQLITE_ROW {
                count += 1
                let idx = sqlite3_column_int64(stmt, 0)
                if idx <= lastIdx {
                    stalled = true
                    break
                }
                lastIdx = idx

                guard sqlite3_column_type(stmt, 1) == SQLITE_BLOB,
                      let bytes = sqlite3_column_blob(stmt, 1)
                else { continue }
                let len = Int(sqlite3_column_bytes(stmt, 1))
                guard len > 0 else { continue }
                let data = Data(bytes: bytes, count: len)
                if let event = AntigravityProto.decodeGenerationEvent(data) {
                    events.append(event)
                }
            }

            if stalled || count < Int(Self.batchSize) {
                break
            }
        }
        return events
    }

    private func readStepTimestamps(
        db: OpaquePointer,
        neededUUIDs: Set<String>
    ) -> ([String: Int64], Int64?) {
        let sql = "SELECT metadata FROM steps WHERE metadata IS NOT NULL ORDER BY idx ASC"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return ([:], nil)
        }
        defer { sqlite3_finalize(stmt) }

        let uuidDataList: [(String, Data)] = neededUUIDs.map { ($0, Data($0.utf8)) }
        var matched: [String: Int64] = [:]
        var latestTs: Int64?

        while sqlite3_step(stmt) == SQLITE_ROW {
            guard sqlite3_column_type(stmt, 0) == SQLITE_BLOB,
                  let bytes = sqlite3_column_blob(stmt, 0)
            else { continue }
            let len = Int(sqlite3_column_bytes(stmt, 0))
            guard len > 0, len <= 262_144 else { continue }
            let data = Data(bytes: bytes, count: len)
            guard let ts = AntigravityProto.decodeStepTimestamp(data) else { continue }
            latestTs = max(latestTs ?? ts, ts)

            if matched.count < uuidDataList.count {
                for (uid, needle) in uuidDataList where matched[uid] == nil {
                    if data.range(of: needle) != nil {
                        matched[uid] = ts
                    }
                }
            }
        }
        return (matched, latestTs)
    }

    private func aggregate(
        events: [ResolvedEvent],
        since: Date,
        pricing: PricingCatalog
    ) -> [String: DailyUsageRecord] {
        var byDate: [String: DailyUsageRecord] = [:]

        for event in events {
            guard event.timestamp >= since else { continue }
            let tokens = TokenUsage(
                input: event.inputTokens,
                output: event.outputTokens,
                cacheWrite5m: 0,
                cacheWrite1h: 0,
                cacheRead: event.cacheReadTokens,
                isFast: false
            )
            guard tokens.total > 0 else { continue }

            let dayKey = DateUtils.localDayKey(from: event.timestamp)
            let cost = pricing.estimatedCostDollars(model: event.model, tokens: tokens)

            var record = byDate[dayKey] ?? DailyUsageRecord(date: dayKey)
            record.tokens.add(tokens)
            record.requestCount += 1
            if let cost {
                record.costUSD += cost
                record.hasCost = true
            } else {
                record.hasUnpricedModels = true
            }

            var modelRec = record.models[event.model] ?? ModelUsageRecord(model: event.model)
            modelRec.tokens.add(tokens)
            modelRec.requestCount += 1
            if let cost {
                modelRec.costUSD += cost
                modelRec.hasCost = true
                modelRec.isPriced = true
            }
            record.models[event.model] = modelRec
            byDate[dayKey] = record
        }
        return byDate
    }

    private func elapsedMs(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000.0)
    }
}
