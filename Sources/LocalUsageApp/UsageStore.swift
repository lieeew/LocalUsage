import AppKit
import Foundation
import Observation
import ServiceManagement
import LocalUsageCore

enum ChartMetric: String, CaseIterable, Identifiable {
    case cost = "cost"
    case tokens = "tokens"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .cost: return "费用 ($)"
        case .tokens: return "Tokens"
        }
    }
}

enum CurveDisplayMode: String, CaseIterable, Identifiable {
    case barsAndCurve = "barsAndCurve"
    case dailyCurve = "dailyCurve"
    case cumulativeCurve = "cumulativeCurve"
    case barsOnly = "barsOnly"

    var id: String { rawValue }
    var label: String {
        switch self {
        case .barsAndCurve: return "柱+曲线"
        case .dailyCurve: return "每日曲线"
        case .cumulativeCurve: return "累计曲线"
        case .barsOnly: return "柱状图"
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
    var statusMessage: String?
    var launchAtLogin: Bool = false
    var isSyncingPricing: Bool = false
    var pricingMetadata: PricingCatalogMetadata = PricingCatalog.loadEffective().metadata

    private let claudeScanner = ClaudeScanner()
    private let agyScanner = AntigravityScanner()
    private let cursorScanner = CursorLocalScanner()
    private var refreshTimer: Timer?

    init() {
        self.config = AccountConfigManager.loadOrDiscover()
        self.launchAtLogin = (SMAppService.mainApp.status == .enabled)
        self.pricingMetadata = PricingCatalog.loadEffective(customRates: self.config.customRates).metadata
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
                for (name, m) in rec.models where !m.isPriced && name != "cursor-estimated" && name != "unattributed" {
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

        let results: [SourceUsageSnapshot] = await Task.detached(priority: .utility) {
            await withTaskGroup(of: (Int, SourceUsageSnapshot).self) { group in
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
        }.value

        self.snapshots = results
        self.lastUpdated = Date()
        self.lastTotalDurationMs = Int(Date().timeIntervalSince(started) * 1000.0)
        self.isScanning = false
    }

    // MARK: - Config & Account CRUD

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
        statusMessage = added > 0 ? "新发现 \(added) 个本地目录" : "所有本地目录均已在列表中"
        saveConfigAndRefresh()
    }

    func addCustomSource(provider: ProviderKind) {
        let panel = NSOpenPanel()
        panel.title = "选择 \(provider.displayName) 数据目录"
        panel.message = provider == .claude
            ? "选择包含 projects/ 的 Claude 配置目录（如 ~/.claude-work）"
            : provider == .antigravity
            ? "选择包含 conversations/ 的 AGY 数据目录（如 ~/.gemini/antigravity-work）"
            : "选择 Cursor 数据目录（如 ~/.cursor）"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.showsHiddenFiles = true
        panel.allowsMultipleSelection = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        let stdPath = url.standardizedFileURL.path
        if config.sources.contains(where: { URL(fileURLWithPath: DateUtils.expandTilde($0.path)).standardizedFileURL.path == stdPath }) {
            statusMessage = "该目录已存在于追踪列表中"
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
        statusMessage = "已添加 \(label)"
        saveConfigAndRefresh()
    }

    func removeSource(id: String) {
        config.sources.removeAll { $0.id == id }
        if case .source(let sid) = selectedNav, sid == id {
            selectedNav = .overview
        }
        saveConfigAndRefresh()
    }

    func importCursorCSV() {
        let panel = NSOpenPanel()
        panel.title = "导入 Cursor Usage Events CSV"
        panel.message = "选择从 Cursor Dashboard 手动导出的 CSV 文件（纯本地解析，不发送网络请求）"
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
            statusMessage = "已成功导入 Cursor CSV（累计缓存 \(totalRows) 条精确账单记录）"
            Task { await refreshAll() }
        } catch {
            statusMessage = "导入失败：\(error.localizedDescription)"
        }
    }

    func clearCursorCSVCache() {
        CursorCSVImporter.clearCache()
        statusMessage = "已清空本地 Cursor CSV 账单缓存"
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
            let supplementHint = result.updatedSupplement ? "（含补充别名表）" : ""
            statusMessage = "已同步最新模型定价：共 \(result.modelCount) 个模型\(supplementHint)，来源：\(result.sourceLabel)"
            await refreshAll()
        } catch {
            statusMessage = "定价更新失败：\(error.localizedDescription)"
        }
    }

    func resetCachedPricing() {
        PricingSyncService.clearCache()
        self.pricingMetadata = PricingCatalog.loadEffective(customRates: config.customRates).metadata
        statusMessage = "已恢复使用内置模型定价快照"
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
            statusMessage = "开机自启设置仅在打包为 .app 后生效：\(error.localizedDescription)"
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
