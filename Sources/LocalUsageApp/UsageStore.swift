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
    case dailyReport
    case calendar
    case source(String)
    case settings

    var id: String {
        switch self {
        case .overview: return "overview"
        case .dailyReport: return "dailyReport"
        case .calendar: return "calendar"
        case .source(let sid): return "source:\(sid)"
        case .settings: return "settings"
        }
    }
}

@MainActor
@Observable
final class UsageStore {
    var config: AppConfig {
        didSet {
            if oldValue.sources != config.sources { recomputeDerived() }
        }
    }
    var snapshots: [SourceUsageSnapshot] = [] {
        didSet { recomputeDerived() }
    }
    var isScanning: Bool = false
    var lastUpdated: Date?
    var lastTotalDurationMs: Int = 0
    var selectedDays: Int = 30 {
        didSet {
            if oldValue != selectedDays { recomputeDerived() }
        }
    }
    var chartMetric: ChartMetric = .cost
    var curveMode: CurveDisplayMode = .barsAndCurve
    var compareByAccount: Bool = false
    var selectedNav: DashboardNavItem = .overview
    var statusNotice: StatusNotice? {
        didSet { scheduleNoticeDismissal() }
    }
    var launchAtLogin: Bool = false
    var isSyncingPricing: Bool = false
    var isRebuildingCache: Bool = false
    /// The price list behind the shown costs.
    private(set) var pricing: PricingCatalog = .bundled
    var cacheStats: UsageCacheStore.CacheStats = UsageCacheStore.CacheStats()
    /// Remote 5-hour and weekly limits, keyed by source id. Empty while the IP gate is closed.
    var quotaBySourceID: [String: AccountQuota] = [:]
    var quotaAccessBlockReason: QuotaAccessBlockReason?
    var quotaAccessBlocked: Bool { quotaAccessBlockReason != nil }
    var showQuotaAccessAlert = false
    /// Sources whose browser sign-in is open.
    private(set) var signingInSourceIDs: Set<String> = []

    /// Derived data, recomputed only when snapshots, enabled sources or the selected range change,
    /// so view bodies never re-merge or re-summarize on unrelated state changes (hover, scanning flag…).
    private(set) var enabledSnapshots: [SourceUsageSnapshot] = []
    /// All enabled sources merged per local day (feeds the calendar).
    private(set) var mergedDaily: [String: DailyUsageRecord] = [:]
    private(set) var overview: UsageSummaryMetrics = UsageAggregator.summarize(dailyByDate: [:])
    private(set) var sidebarOverview: UsageSummaryMetrics = UsageAggregator.summarize(dailyByDate: [:])
    private(set) var multiSeries: [MultiSeriesPoint] = []
    private(set) var unpricedDiscoveredModels: [String] = []
    private(set) var dailyReport: DailyReport = DailyReport.build(snapshots: [])
    /// Bumped to reset the daily report's tear-off cover (e.g. when opened from a notification).
    var tearReplayToken: Int = 0
    private var windowSummaries: [String: UsageSummaryMetrics] = [:]
    private var sidebarSummaries: [String: UsageSummaryMetrics] = [:]

    static let sidebarWindowDays = 30

    var language: AppLanguage {
        config.language
    }

    var l10n: L10n {
        L10n(config.language)
    }

    private let cacheStore: UsageCacheStore
    private let scanners: [ProviderKind: any UsageScanning]
    @ObservationIgnored private var refreshTimer: Timer?
    @ObservationIgnored private var pendingRefresh = false
    @ObservationIgnored private var quotaRefreshUserInitiated = false
    @ObservationIgnored private var scanTask: Task<Void, Never>?
    @ObservationIgnored private var noticeDismissTask: Task<Void, Never>?
    @ObservationIgnored private var signInTasks: [String: Task<Void, Never>] = [:]
    private let loginStore: AccountLoginStore = KeychainAccountLoginStore()

    init() {
        let store = UsageCacheStore()
        self.cacheStore = store
        self.scanners = ScannerRegistry.makeDefault(cacheStore: store)

        let loadedConfig = AccountConfigManager.loadOrDiscover()
        self.config = loadedConfig
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)

        scheduleRefreshTimer()
        Task {
            await hydrateFromCache()
            await refreshAll()
        }
    }

    /// Hydrates the dashboard from persisted SQLite snapshots (off the main thread) before live incremental sync runs.
    private func hydrateFromCache() async {
        let dbStore = cacheStore
        let sources = enabledSources
        let rates = config.customRates
        let (cached, stats, pricing) = await Task.detached(priority: .userInitiated) {
            (
                dbStore.loadAnyCachedSnapshots(for: sources),
                dbStore.stats(),
                PricingCatalog.loadEffective(customRates: rates)
            )
        }.value
        self.pricing = pricing
        if snapshots.isEmpty {
            snapshots = cached
        }
        cacheStats = stats
    }

    var enabledSources: [TrackedSource] {
        config.sources.filter(\.isEnabled)
    }

    func snapshots(for provider: ProviderKind) -> [SourceUsageSnapshot] {
        enabledSnapshots.filter { $0.source.provider == provider }
    }

    func snapshot(for sourceId: String) -> SourceUsageSnapshot? {
        snapshots.first { $0.source.id == sourceId }
    }

    /// Summary for the currently selected range.
    func summary(for snapshot: SourceUsageSnapshot) -> UsageSummaryMetrics {
        windowSummaries[snapshot.source.id]
            ?? UsageAggregator.summarize(dailyByDate: snapshot.dailyByDate, windowDays: selectedDays)
    }

    /// Fixed 30-day summary used by the sidebar badges.
    func sidebarSummary(for snapshot: SourceUsageSnapshot) -> UsageSummaryMetrics {
        sidebarSummaries[snapshot.source.id]
            ?? UsageAggregator.summarize(dailyByDate: snapshot.dailyByDate, windowDays: Self.sidebarWindowDays)
    }

    /// Short text for the menu bar: today's cost or tokens per `config.menuBarMetric`; tokens when nothing is priced.
    var menuBarTitle: String {
        let s = sidebarOverview
        let showsCost = config.menuBarMetric == .cost && s.hasWindowCost
        return showsCost ? UsageFormat.cost(s.todayCostUSD) : UsageFormat.compactTokens(s.todayTokens)
    }

    private func recomputeDerived() {
        let enabledOrder = config.sources.filter(\.isEnabled).map(\.id)
        let byId = Dictionary(snapshots.map { ($0.source.id, $0) }, uniquingKeysWith: { _, last in last })
        let enabled = enabledOrder.compactMap { byId[$0] }
        let now = Date()
        let days = selectedDays
        let sidebarDays = Self.sidebarWindowDays

        let merged = UsageAggregator.mergeDaily(snapshots: enabled)
        var window: [String: UsageSummaryMetrics] = [:]
        var sidebar: [String: UsageSummaryMetrics] = [:]
        for snap in enabled {
            window[snap.source.id] = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: days, endingOn: now)
            sidebar[snap.source.id] = UsageAggregator.summarize(dailyByDate: snap.dailyByDate, windowDays: sidebarDays, endingOn: now)
        }

        enabledSnapshots = enabled
        mergedDaily = merged
        overview = UsageAggregator.summarize(dailyByDate: merged, windowDays: days, endingOn: now)
        sidebarOverview = UsageAggregator.summarize(dailyByDate: merged, windowDays: sidebarDays, endingOn: now)
        multiSeries = UsageAggregator.multiSourceSeries(snapshots: enabled, windowDays: days, endingOn: now)
        windowSummaries = window
        sidebarSummaries = sidebar
        unpricedDiscoveredModels = unpricedModels(in: enabled)
        dailyReport = DailyReport.build(snapshots: enabled, now: now)
    }

    /// Re-scans (joining any in-flight scan) and returns the fresh report.
    func refreshedDailyReport() async -> DailyReport {
        await refreshAll()
        return dailyReport
    }

    func showDailyReport() {
        selectedNav = .dailyReport
        tearReplayToken += 1
    }

    private func unpricedModels(in snapshots: [SourceUsageSnapshot]) -> [String] {
        var models = Set<String>()
        for snap in snapshots {
            for rec in snap.dailyByDate.values {
                for (name, m) in rec.models where pricing.lacksRate(for: m) {
                    models.insert(name)
                }
            }
        }
        return models.sorted()
    }

    /// Runs a full incremental scan, then the per-account quota read when the IP gate is open.
    /// Calls made while a scan is in flight are coalesced into one follow-up scan, so config
    /// changes (new source, custom rates, CSV import) are never dropped.
    /// Every caller returns only once that whole scan (including the follow-up) has finished.
    /// `userInitiated` is the refresh button: a blocked IP alerts again. The timer does not.
    func refreshAll(userInitiated: Bool = false) async {
        if userInitiated { quotaRefreshUserInitiated = true }
        if let scanTask {
            pendingRefresh = true
            await scanTask.value
            return
        }
        let task = Task {
            isScanning = true
            defer {
                isScanning = false
                scanTask = nil
            }
            repeat {
                let manual = quotaRefreshUserInitiated
                quotaRefreshUserInitiated = false
                pendingRefresh = false
                async let quotas: Void = refreshQuotas(userInitiated: manual)
                await performScan()
                await quotas
            } while pendingRefresh
        }
        scanTask = task
        await task.value
    }

    // MARK: - Account sign-in

    /// Opens the provider's sign-in in the browser and keeps the login for `source`'s limits.
    func signIn(source: TrackedSource) {
        guard source.readsAccountLimits, signInTasks[source.id] == nil else { return }
        signingInSourceIDs.insert(source.id)
        let logins = loginStore
        signInTasks[source.id] = Task {
            defer {
                signingInSourceIDs.remove(source.id)
                signInTasks[source.id] = nil
            }
            do {
                let login = try await AccountSignIn.run(provider: source.provider) { url in
                    Task { @MainActor in NSWorkspace.shared.open(url) }
                }
                try await Task.detached(priority: .userInitiated) {
                    try logins.save(login, sourceID: source.id)
                }.value
                statusNotice = .signedIn(label: login.email ?? source.displayName)
                await refreshAll()
            } catch is CancellationError {
            } catch OAuthLoginError.cancelled {
            } catch {
                statusNotice = .signInFailed(error.localizedDescription)
            }
        }
    }

    func cancelSignIn(sourceID: String) {
        signInTasks[sourceID]?.cancel()
    }

    func signOut(source: TrackedSource) {
        let logins = loginStore
        quotaBySourceID[source.id] = AccountQuota(sourceID: source.id, windows: [], note: .signedOut)
        Task {
            await Task.detached(priority: .userInitiated) { logins.delete(sourceID: source.id) }.value
            await refreshAll()
        }
    }

    /// Hiding a source's limits only stops showing and reading them; its saved sign-in is kept, so
    /// turning them back on needs no new sign-in.
    func accountLimitsVisibilityChanged(_ source: TrackedSource) {
        if !source.showsAccountLimits { cancelSignIn(sourceID: source.id) }
        saveConfigAndRefresh()
    }

    private func refreshQuotas(userInitiated: Bool) async {
        let sources = config.sources
        let result = await AccountQuotaLoader.load(sources: sources)
        let wasBlocked = quotaAccessBlocked
        quotaAccessBlockReason = result.blockReason
        quotaBySourceID = Dictionary(result.quotas.map { ($0.sourceID, $0) }, uniquingKeysWith: { _, last in last })
        if result.blocked {
            if userInitiated || !wasBlocked {
                showQuotaAccessAlert = true
            }
        } else {
            showQuotaAccessAlert = false
        }
    }

    private func performScan() async {
        let started = Date()
        let activeSources = config.sources.filter(\.isEnabled)
        let rates = config.customRates
        let scanners = self.scanners
        let dbStore = self.cacheStore
        let daysBack = ScannerRegistry.scanDaysBack

        let (results, stats, pricing) = await Task.detached(priority: .utility) {
            let pricing = PricingCatalog.loadEffective(customRates: rates)
            let snapshots: [SourceUsageSnapshot] = await withTaskGroup(of: (Int, SourceUsageSnapshot?).self) { group in
                for (index, source) in activeSources.enumerated() {
                    guard let scanner = scanners[source.provider] else { continue }
                    group.addTask {
                        (index, scanner.scanUsage(source: source, daysBack: daysBack, pricing: pricing))
                    }
                }
                var ordered: [(Int, SourceUsageSnapshot?)] = []
                for await pair in group {
                    ordered.append(pair)
                }
                return ordered.sorted { $0.0 < $1.0 }.compactMap(\.1)
            }
            return (snapshots, dbStore.stats(), pricing)
        }.value

        self.pricing = pricing
        self.snapshots = results
        self.cacheStats = stats
        self.lastUpdated = Date()
        self.lastTotalDurationMs = Int(Date().timeIntervalSince(started) * 1000.0)
    }

    // MARK: - Config & Account CRUD

    func saveConfigOnly() {
        AccountConfigManager.save(config)
    }

    func moveMenuBarProvider(_ provider: ProviderKind, to target: ProviderKind) {
        guard provider != target else { return }
        config.menuBarProviderOrder.move(provider, to: target)
        saveConfigOnly()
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
        cancelSignIn(sourceID: id)
        let logins = loginStore
        Task.detached(priority: .utility) { logins.delete(sourceID: id) }
        config.sources.removeAll { $0.id == id }
        if case .source(let sid) = selectedNav, sid == id {
            selectedNav = .overview
        }
        AccountConfigManager.save(config)
        scheduleRefreshTimer()

        let dbStore = cacheStore
        Task {
            let stats = await Task.detached(priority: .utility) {
                dbStore.deleteSource(sourceId: id)
                return dbStore.stats()
            }.value
            cacheStats = stats
            await refreshAll()
        }
    }

    func rebuildCache() async {
        guard !isScanning, !isRebuildingCache else { return }
        isRebuildingCache = true
        defer { isRebuildingCache = false }

        let dbStore = self.cacheStore
        let scanners = Array(self.scanners.values)

        await Task.detached(priority: .utility) {
            dbStore.clearAll()
            for scanner in scanners {
                scanner.clearMemoryCache()
            }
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
            statusNotice = .pricingSynced(result)
            await refreshAll()
        } catch {
            statusNotice = .pricingSyncFailed(error as? PricingSyncError, fallback: error.localizedDescription)
        }
    }

    func resetCachedPricing() {
        PricingSyncService.clearCache()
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

    private func scheduleNoticeDismissal() {
        noticeDismissTask?.cancel()
        guard let notice = statusNotice else { return }
        let seconds: UInt64 = notice.isError ? 8 : 4
        noticeDismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds * 1_000_000_000)
            guard !Task.isCancelled, let self, self.statusNotice == notice else { return }
            self.statusNotice = nil
        }
    }

    func applyAppearance() {
        switch config.appearance {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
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
