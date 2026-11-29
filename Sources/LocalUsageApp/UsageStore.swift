import AppKit
import Foundation
import Observation
import ServiceManagement
import LocalUsageCore

enum ChartMetric: String, CaseIterable, Identifiable {
    case cost = "cost"
    case tokens = "tokens"

    var id: String { rawValue }

    func label(in language: AppLanguage) -> String {
        switch (self, language) {
        case (.cost, .zhHans): return "费用 ($)"
        case (.cost, .en): return "Cost ($)"
        case (.tokens, _): return "Tokens"
        }
    }
}

enum CurveDisplayMode: String, CaseIterable, Identifiable {
    case barsAndCurve = "barsAndCurve"
    case dailyCurve = "dailyCurve"
    case cumulativeCurve = "cumulativeCurve"
    case barsOnly = "barsOnly"

    var id: String { rawValue }

    func label(in language: AppLanguage) -> String {
        switch (self, language) {
        case (.barsAndCurve, .zhHans): return "柱+曲线"
        case (.dailyCurve, .zhHans): return "每日曲线"
        case (.cumulativeCurve, .zhHans): return "累计曲线"
        case (.barsOnly, .zhHans): return "柱状图"
        case (.barsAndCurve, .en): return "Bars + Curve"
        case (.dailyCurve, .en): return "Daily"
        case (.cumulativeCurve, .en): return "Cumulative"
        case (.barsOnly, .en): return "Bars"
        }
    }
}

enum DashboardNavItem: Hashable, Identifiable {
    case overview
    case source(String)
    case settings

    var id: String {
        switch self {
        case .overview: return "overview"
        case .source(let sid): return "source:\(sid)"
        case .settings: return "settings"
        }
    }
}

@MainActor
@Observable
final class UsageStore {
    var config: AppConfig
    var snapshots: [SourceUsageSnapshot] = []
    var isScanning: Bool = false
    var lastUpdated: Date?
    var lastTotalDurationMs: Int = 0
    var selectedDays: Int = 31
    var chartMetric: ChartMetric = .cost
    var curveMode: CurveDisplayMode = .barsAndCurve
    var compareByAccount: Bool = false
    var selectedNav: DashboardNavItem = .overview
    var statusNotice: StatusNotice?
    var launchAtLogin: Bool = false
    var isSyncingPricing: Bool = false
    var isRebuildingCache: Bool = false
    var pricingMetadata: PricingCatalogMetadata = PricingCatalog.loadEffective().metadata
    var cacheStats: UsageCacheStore.CacheStats = UsageCacheStore.CacheStats()

    var language: AppLanguage {
        config.language
    }

    var l10n: L10n {
        L10n(config.language)
    }

    var statusMessage: String? {
        statusNotice.map { l10n.statusText($0) }
    }

    private let cacheStore: UsageCacheStore
    private let claudeScanner: ClaudeScanner
    private let agyScanner: AntigravityScanner
    private let cursorScanner: CursorLocalScanner
    private var refreshTimer: Timer?

    init() {
        let store = UsageCacheStore()
        self.cacheStore = store
        self.claudeScanner = ClaudeScanner(cacheStore: store)
        self.agyScanner = AntigravityScanner(cacheStore: store)
        self.cursorScanner = CursorLocalScanner(cacheStore: store)

        let loadedConfig = AccountConfigManager.loadOrDiscover()
        self.config = loadedConfig
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.pricingMetadata = PricingCatalog.loadEffective(customRates: loadedConfig.customRates).metadata

        // Hydrate dashboard immediately from persisted SQLite snapshots before live incremental sync runs.
        self.snapshots = store.loadAnyCachedSnapshots(for: loadedConfig.sources.filter(\.isEnabled))
        self.cacheStats = store.stats()

        scheduleRefreshTimer()
        Task {
            await refreshAll()
        }
    }

    var enabledSources: [TrackedSource] {
        config.sources.filter(\.isEnabled)
    }

    var enabledSnapshots: [SourceUsageSnapshot] {
        let enabledOrder = enabledSources.map(\.id)
        let byId = Dictionary(uniqueKeysWithValues: snapshots.map { ($0.source.id, $0) })
        return enabledOrder.compactMap { byId[$0] }
    }

    func snapshots(for provider: ProviderKind) -> [SourceUsageSnapshot] {
        enabledSnapshots.filter { $0.source.provider == provider }
    }

    func snapshot(for sourceId: String) -> SourceUsageSnapshot? {
        snapshots.first { $0.source.id == sourceId }
    }

    func overviewSummary(days: Int? = nil) -> UsageSummaryMetrics {
        let merged = UsageAggregator.mergeDaily(snapshots: enabledSnapshots)
        return UsageAggregator.summarize(dailyByDate: merged, windowDays: days ?? selectedDays)
    }

    func summary(for snapshot: SourceUsageSnapshot, days: Int? = nil) -> UsageSummaryMetrics {
        UsageAggregator.summarize(dailyByDate: snapshot.dailyByDate, windowDays: days ?? selectedDays)
    }

    func multiAccountSeries(days: Int? = nil) -> [MultiSeriesPoint] {
        UsageAggregator.multiSourceSeries(snapshots: enabledSnapshots, windowDays: days ?? selectedDays)
    }

    var unpricedDiscoveredModels: [String] {
        var models = Set<String>()
        for snap in enabledSnapshots {
            for rec in snap.dailyByDate.values {
                for (name, m) in rec.models where !m.isPriced && name != "cursor-estimated" && name != "unattributed" && name != AntigravityGenerationEvent.unknownModel {
                    models.insert(name)
                }
            }
        }
        return models.sorted()
    }

    func refreshAll() async {
        guard !isScanning else { return }
        isScanning = true
        let started = Date()

        let activeSources = config.sources.filter(\.isEnabled)
        let pricing = PricingCatalog.loadEffective(customRates: config.customRates)
        self.pricingMetadata = pricing.metadata
        let claude = self.claudeScanner
        let agy = self.agyScanner
        let cursor = self.cursorScanner
        let dbStore = self.cacheStore

        let (results, stats): ([SourceUsageSnapshot], UsageCacheStore.CacheStats) = await Task.detached(priority: .utility) {
            let snapshots: [SourceUsageSnapshot] = await withTaskGroup(of: (Int, SourceUsageSnapshot).self) { group in
                for (index, source) in activeSources.enumerated() {
                    group.addTask {
                        let snap: SourceUsageSnapshot
                        switch source.provider {
                        case .claude:
                            snap = claude.scan(source: source, daysBack: 95, pricing: pricing)
                        case .antigravity:
                            snap = agy.scan(source: source, daysBack: 95, pricing: pricing)
                        case .cursor:
                            snap = cursor.scan(source: source, daysBack: 95, pricing: pricing)
                        }
                        return (index, snap)
                    }
                }
                var ordered: [(Int, SourceUsageSnapshot)] = []
                for await pair in group {
                    ordered.append(pair)
                }
                return ordered.sorted { $0.0 < $1.0 }.map(\.1)
            }
            return (snapshots, dbStore.stats())
        }.value

        self.snapshots = results
        self.cacheStats = stats
        self.lastUpdated = Date()
        self.lastTotalDurationMs = Int(Date().timeIntervalSince(started) * 1000.0)
        self.isScanning = false
    }

    // MARK: - Config & Account CRUD

    func saveConfigOnly() {
        AccountConfigManager.save(config)
    }

    func saveConfigAndRefresh() {
        AccountConfigManager.save(config)
        scheduleRefreshTimer()
        Task { await refreshAll() }
    }

    func rediscoverSources() {
        let discovered = AccountConfigManager.discoverDefaultSources()
        let existingPaths = Set(config.sources.map { URL(fileURLWithPath: DateUtils.expandTilde($0.path)).standardizedFileURL.path })
        var added = 0
        for item in discovered {
            let std = URL(fileURLWithPath: DateUtils.expandTilde(item.path)).standardizedFileURL.path
            if !existingPaths.contains(std) {
                config.sources.append(item)
                added += 1
            }
        }
        statusNotice = .rediscovered(added: added)
        saveConfigAndRefresh()
    }

    func addCustomSource(provider: ProviderKind) {
        let t = l10n
        let panel = NSOpenPanel()
        panel.title = t.chooseDataDirTitle(provider: provider)
        panel.message = t.chooseDataDirMessage(provider: provider)
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let stdPath = url.standardizedFileURL.path
        if config.sources.contains(where: { URL(fileURLWithPath: DateUtils.expandTilde($0.path)).standardizedFileURL.path == stdPath }) {
            statusNotice = .directoryAlreadyTracked
            return
        }

        let label = "\(provider.shortName) (\(url.lastPathComponent))"
        let newSource = TrackedSource(
            id: "\(provider.rawValue):custom:\(UUID().uuidString.prefix(8))",
            provider: provider,
            displayName: label,
            path: stdPath,
            isEnabled: true,
            isAutoDiscovered: false
        )
        config.sources.append(newSource)
        statusNotice = .addedSource(label: label)
        saveConfigAndRefresh()
    }

    func removeSource(id: String) {
        config.sources.removeAll { $0.id == id }
        cacheStore.deleteSource(sourceId: id)
        cacheStats = cacheStore.stats()
        if case .source(let sid) = selectedNav, sid == id {
            selectedNav = .overview
        }
        saveConfigAndRefresh()
    }

    func rebuildCache() async {
        guard !isScanning, !isRebuildingCache else { return }
        isRebuildingCache = true
        defer { isRebuildingCache = false }

        let dbStore = self.cacheStore
        let claude = self.claudeScanner
        let agy = self.agyScanner
        let cursor = self.cursorScanner

        await Task.detached(priority: .utility) {
            dbStore.clearAll()
            claude.clearMemoryCache()
            agy.clearMemoryCache()
            cursor.clearMemoryCache()
        }.value

        self.cacheStats = cacheStore.stats()
        await refreshAll()
        self.statusNotice = .cacheRebuilt
    }

    func importCursorCSV() {
        let t = l10n
        let panel = NSOpenPanel()
        panel.title = t.importCSVPanelTitle
        panel.message = t.importCSVPanelMessage
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        panel.allowsMultipleSelection = true

        guard panel.runModal() == .OK else { return }
        var totalRows = 0
        do {
            for url in panel.urls {
                let merged = try CursorCSVImporter.importAndMerge(csvURL: url)
                totalRows = merged.count
            }
            statusNotice = .csvImported(totalRows: totalRows)
            Task { await refreshAll() }
        } catch {
            statusNotice = .csvImportFailed(error as? CursorCSVImportError, fallback: error.localizedDescription)
        }
    }

    func clearCursorCSVCache() {
        CursorCSVImporter.clearCache()
        statusNotice = .csvCleared
        Task { await refreshAll() }
    }

    func upsertCustomRate(_ rate: CustomModelRate) {
        let key = rate.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        if let idx = config.customRates.firstIndex(where: { $0.model.lowercased() == key.lowercased() }) {
            config.customRates[idx] = rate
        } else {
            config.customRates.append(rate)
        }
        saveConfigAndRefresh()
    }

    func deleteCustomRate(model: String) {
        config.customRates.removeAll { $0.model.lowercased() == model.lowercased() }
        saveConfigAndRefresh()
    }

    func syncOnlinePricing() async {
        guard !isSyncingPricing else { return }
        isSyncingPricing = true
        defer { isSyncingPricing = false }

        do {
            let result = try await PricingSyncService.syncLatest()
            self.pricingMetadata = PricingCatalog.loadEffective(customRates: config.customRates).metadata
            statusNotice = .pricingSynced(result)
            await refreshAll()
        } catch {
            statusNotice = .pricingSyncFailed(error as? PricingSyncError, fallback: error.localizedDescription)
        }
    }

    func resetCachedPricing() {
        PricingSyncService.clearCache()
        self.pricingMetadata = PricingCatalog.loadEffective(customRates: config.customRates).metadata
        statusNotice = .pricingReset
        Task { await refreshAll() }
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        } catch {
            statusNotice = .launchAtLoginFailed(error.localizedDescription)
            launchAtLogin = (SMAppService.mainApp.status == .enabled)
        }
    }

    private func scheduleRefreshTimer() {
        refreshTimer?.invalidate()
        refreshTimer = nil
        let seconds = config.refreshIntervalSeconds
        guard seconds >= 15 else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(seconds), repeats: true) { [weak self] _ in
            Task { @MainActor in
                await self?.refreshAll()
            }
        }
    }
}
