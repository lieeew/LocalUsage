import SwiftUI
import LocalUsageCore

private struct AppLanguageKey: EnvironmentKey {
    static let defaultValue: AppLanguage = .systemDefault()
}

extension EnvironmentValues {
    var appLanguage: AppLanguage {
        get { self[AppLanguageKey.self] }
        set { self[AppLanguageKey.self] = newValue }
    }
}

enum StatusNotice: Equatable {
    case rediscovered(added: Int)
    case directoryAlreadyTracked
    case addedSource(label: String)
    case csvImported(totalRows: Int)
    case csvImportFailed(CursorCSVImportError?, fallback: String)
    case csvCleared
    case pricingSynced(PricingSyncResult)
    case pricingSyncFailed(PricingSyncError?, fallback: String)
    case pricingReset
    case cacheRebuilt
    case launchAtLoginFailed(String)
    case notificationsDenied
    case dailyReportSent
    case signedIn(label: String)
    case signInFailed(String)

    var isError: Bool {
        switch self {
        case .csvImportFailed, .pricingSyncFailed, .launchAtLoginFailed, .directoryAlreadyTracked, .notificationsDenied, .signInFailed: return true
        default: return false
        }
    }

    static func == (lhs: StatusNotice, rhs: StatusNotice) -> Bool {
        switch (lhs, rhs) {
        case (.rediscovered(let a), .rediscovered(let b)): return a == b
        case (.directoryAlreadyTracked, .directoryAlreadyTracked): return true
        case (.addedSource(let a), .addedSource(let b)): return a == b
        case (.csvImported(let a), .csvImported(let b)): return a == b
        case (.csvImportFailed(_, let a), .csvImportFailed(_, let b)): return a == b
        case (.csvCleared, .csvCleared): return true
        case (.pricingSynced(let a), .pricingSynced(let b)): return a == b
        case (.pricingSyncFailed(_, let a), .pricingSyncFailed(_, let b)): return a == b
        case (.pricingReset, .pricingReset): return true
        case (.cacheRebuilt, .cacheRebuilt): return true
        case (.launchAtLoginFailed(let a), .launchAtLoginFailed(let b)): return a == b
        case (.notificationsDenied, .notificationsDenied): return true
        case (.dailyReportSent, .dailyReportSent): return true
        case (.signedIn(let a), .signedIn(let b)): return a == b
        case (.signInFailed(let a), .signInFailed(let b)): return a == b
        default: return false
        }
    }
}

struct L10n {
    let language: AppLanguage

    init(_ language: AppLanguage) {
        self.language = language
    }

    private func t(_ en: String, _ zh: String) -> String {
        language == .zhHans ? zh : en
    }

    // MARK: - Sidebar

    var sidebarOverview: String { t("Overview", "概览") }
    var sidebarAllSources: String { t("All Sources", "全部汇总") }
    var sidebarClaudeAccounts: String { t("Claude Accounts", "Claude 账号") }
    var sidebarCodex: String { "OpenAI Codex" }
    var sidebarOpenCode: String { "OpenCode" }
    var sidebarAntigravity: String { "Antigravity (AGY)" }
    var sidebarCursor: String { "Cursor" }
    var sidebarPreferences: String { t("Preferences", "配置") }
    var sidebarSettings: String { t("Settings & Sources", "设置与数据源") }

    // MARK: - Overview & Source Detail

    var sourceUnavailable: String { t("Source disabled or scanning", "数据源未启用或正在扫描") }
    var overviewTitle: String { t("Usage Overview", "全部用量总览") }

    var totalConsumptionTitle: String { t("Total Consumption", "总消耗汇总") }
    var totalConsumptionSubtitle: String {
        t("Combined across all enabled Claude, Codex, OpenCode, AGY & Cursor sources", "合并全部启用的 Claude / Codex / OpenCode / AGY / Cursor 数据源")
    }
    var accountsAndDirectoriesHeading: String { t("Accounts & Directories", "各账号与目录明细") }

    // MARK: - Top Action Bar

    var rangeLabel: String { t("Range", "周期") }
    func rangeDays(_ days: Int) -> String {
        language == .zhHans ? "\(days) 天" : "\(days)d"
    }
    var refreshButton: String { t("Refresh", "刷新") }

    // MARK: - Empty State

    var emptyStateTitle: String { t("No usage sources yet", "还没有可用的数据源") }
    var emptyStateMessage: String {
        t(
            "Re-scan the default locations or add a Claude / Codex / OpenCode / AGY / Cursor data directory to start tracking usage.",
            "重新扫描默认位置，或手动添加 Claude / Codex / OpenCode / AGY / Cursor 数据目录即可开始统计用量。"
        )
    }

    // MARK: - Menu Bar

    var openDashboardButton: String { t("Open Dashboard", "打开主窗口") }
    var quitButton: String { t("Quit LocalUsage", "退出 LocalUsage") }
    var panelIdleToday: String { t("No usage today", "今日无用量") }
    var panelScanning: String { t("Scanning…", "正在扫描…") }
    var panelReorderHint: String { t("Drag to reorder", "拖动以调整顺序") }
    var panelNoSources: String { t("No enabled sources", "没有启用的数据源") }
    var metricYesterday: String { t("Yesterday", "昨天") }
    var metricLast30Days: String { t("Last 30 Days", "近 30 天") }
    var metricRequests: String { t("Requests", "请求数") }
    var moreMenu: String { t("More", "更多") }
    var tokensUnit: String { t("tokens", "Token") }

    func panelUpdated(relative: String) -> String {
        language == .zhHans ? "更新于 \(relative)" : "Updated \(relative)"
    }

    // MARK: - Account Card

    var switchToBarChart: String { t("Switch to Bar Chart", "切换为柱状图") }
    var switchToCurve: String { t("Switch to Consumption Curve", "切换为消耗曲线") }
    var kpiToday: String { t("Today", "今日") }
    var kpiTodayTokens: String { t("Today tokens", "今日 Token") }

    func kpiWindowCost(days: Int) -> String {
        language == .zhHans ? "近 \(days) 天费用" : "Last \(days) days Cost"
    }

    func kpiWindowTokens(days: Int) -> String {
        language == .zhHans ? "近 \(days) 天 Token" : "Last \(days) days tokens"
    }

    func kpiLatestTokens(shortDate: String?) -> String {
        if let shortDate {
            return language == .zhHans ? "最近活跃 Token (\(shortDate))" : "Latest tokens (\(shortDate))"
        }
        return t("Latest tokens", "最近活跃 Token")
    }

    // MARK: - Consumption Curve

    var consumptionCurveTitle: String { t("Consumption Curve", "消耗曲线") }
    var unpricedShowingTokens: String { t("Unpriced — showing tokens", "暂无定价，自动显示 Token") }
    var compareByAccount: String { t("Compare by Account", "按账号对比") }
    var chartModeLabel: String { t("Mode", "模式") }
    var chartMetricLabel: String { t("Metric", "指标") }

    func curveSubtitle(mode: CurveDisplayMode, windowDays: Int) -> String {
        switch mode {
        case .barsAndCurve:
            return t("Daily bars + smooth trend curve (hover for daily details)", "每日消耗柱状 + 平滑趋势曲线（悬停查看单日明细）")
        case .dailyCurve:
            return t("Smooth daily consumption curve (hover for daily details)", "每日平滑消耗曲线（悬停查看单日明细）")
        case .cumulativeCurve:
            return t("Cumulative burn curve showing spend velocity over time", "周期内累计消耗爬坡曲线，直观反映消耗速率")
        case .barsOnly:
            return language == .zhHans
                ? "连续 \(windowDays) 天每日柱状统计"
                : "Daily bar breakdown over the last \(windowDays) days"
        }
    }

    func tooltipCumulative(_ value: String) -> String {
        language == .zhHans ? "累计 \(value)" : "Cumulative \(value)"
    }

    func tooltipRequests(_ count: Int) -> String {
        if language == .zhHans {
            return "\(count) 次"
        }
        return count == 1 ? "1 req" : "\(count) reqs"
    }

    var tooltipNoUsage: String { t("No usage recorded", "当日无用量记录") }

    // MARK: - Token Composition & Model Breakdown

    func tokenCompositionTitle(days: Int) -> String {
        language == .zhHans ? "Token 构成（近 \(days) 天）" : "Token Composition (Last \(days) days)"
    }

    func totalRequestsSessions(_ formatted: String) -> String {
        language == .zhHans ? "共 \(formatted) 次请求/会话" : "\(formatted) requests / sessions"
    }

    var modelBreakdownTitle: String { t("Model Breakdown", "按模型用量明细") }
    var configureUnpricedRates: String { t("Set custom rates →", "配置未定价模型单价 →") }
    var noModelsInRange: String { t("No model usage in the selected range", "所选周期内暂无模型记录") }
    var tableHeaderModel: String { t("Model", "模型") }
    var tableHeaderReqs: String { t("Reqs", "请求") }
    var unpricedBadge: String { t("Unpriced", "未定价") }

    /// The matched entry is only named when it isn't simply the model itself.
    func priceMatch(_ match: PriceMatch, for model: String) -> String {
        let rates = match.rates
        let prices = [
            (tokenInput, rates.inputPerMillion), (tokenOutput, rates.outputPerMillion),
            (tableHeaderCacheRead, rates.cacheReadPerMillion)
        ].map { "\($0) $\(String(format: "%g", $1))" }.joined(separator: " · ")
        let origin = match.isCustom ? t("Custom rate", "自定义单价") : t("List price", "参考单价")
        let entry = match.entry.lowercased() == model.lowercased() ? "" : t(" (matched \(match.entry))", "（匹配 \(match.entry)）")
        return "\(origin)\(entry): \(prices) / 1M"
    }

    func noPriceMatch(in list: PricingCatalogMetadata) -> String {
        let date = list.updatedAt.map { String($0.prefix(10)) } ?? "—"
        return t(
            "No match among \(list.modelCount) prices updated \(date)",
            "价格表（\(date) 更新，\(list.modelCount) 条）中没有匹配的模型"
        )
    }
    var tokenInput: String { t("Input", "输入") }
    var tokenOutput: String { t("Output", "输出") }
    var tokenCacheRead: String { t("Cache Read", "缓存读取") }
    var tokenCacheWrite: String { t("Cache Write", "缓存写入") }
    var tableHeaderCacheRead: String { t("Cache R", "缓存读") }
    var tableHeaderCacheWrite: String { t("Cache W", "缓存写") }
    var tableHeaderTotal: String { t("Total", "合计") }
    var tableHeaderCost: String { t("Est. Cost", "估算费用") }

    // MARK: - Cursor Offline Panel

    var cursorPanelTitle: String { t("Cursor Local Activity & Optional CSV Billing", "Cursor 本地活动与可选 CSV 账单") }
    var cursorPanelSubtitle: String {
        t(
            "Cursor does not store official billing tokens locally; data below comes from ai-code-tracking.db, state.vscdb index, and optional local CSV imports",
            "Cursor 本地不保存官方计费 Token；以下来自本地 ai-code-tracking.db、state.vscdb 索引与本地导入 CSV"
        )
    }
    var importCursorCSVButton: String { t("Import Cursor CSV...", "导入 Cursor CSV...") }
    var cursorStatSessions: String { t("Local Sessions", "本地会话数") }
    var cursorStatRequests: String { t("AI Code Requests", "AI 代码生成请求") }
    var cursorStatAcceptedLines: String { t("Accepted AI Lines", "AI 采纳代码行") }
    var cursorStatCommitAIShare: String { t("Commit AI Share", "Commit AI 占比") }

    func commitAIShareValue(percent: Double, commits: Int) -> String {
        let pct = String(format: "%.1f%%", percent)
        return language == .zhHans ? "\(pct)（\(commits) 次提交）" : "\(pct) (\(commits) commits)"
    }

    func cursorImportedCSVBanner(rows: Int, range: String) -> String {
        if language == .zhHans {
            return "已导入 Cursor 官方 CSV：\(rows) 条记录（\(range)），对应日期已自动切换为精确计费数据。"
        }
        return "Imported official Cursor CSV: \(rows) records (\(range)). Matching dates automatically use exact billing data."
    }

    var clearCSVButton: String { t("Clear CSV", "清空 CSV") }
    var cursorDailyLinesChartTitle: String { t("Daily Accepted AI Lines (Tab + Composer)", "每日 AI 采纳代码行数（Tab + Composer）") }

    // MARK: - Settings

    var settingsTitle: String { t("Settings & Multi-Account Directories", "设置与多账号目录管理") }
    var settingsSubtitle: String {
        t(
            "All usage data is scanned locally; pricing uses the local snapshot by default and only fetches online when updated manually",
            "全部用量数据仅在本机扫描分析；定价默认使用本地快照，仅在手动点击更新定价时联网拉取"
        )
    }
    var dismissButton: String { t("Dismiss", "关闭") }

    // MARK: - Account limits

    var quotaAccessAlertTitle: String { t("Limits not requested", "限额未请求") }
    func quotaAccessAlertMessage(for reason: QuotaAccessBlockReason) -> String {
        switch reason {
        case let .nonUS(ip, country):
            return t(
                "Current IP (\(ip), \(country)) is not in the United States, so account limits were not requested.",
                "当前出口 IP（\(ip)，\(country)）不在美国，已停止请求账号限额。"
            )
        case .lookupFailed:
            return t(
                "Could not verify whether your IP is in the United States (lookup timed out or failed), so account limits were not requested.",
                "无法确认当前出口 IP 是否在美国（IP 检测超时或失败），已停止请求账号限额。"
            )
        }
    }

    func quotaWindowTitle(_ window: QuotaWindow) -> String {
        if let hours = window.rollingHours {
            return rollingWindowTitle(hours: hours)
        }
        let id = window.id
        switch id {
        case "five_hour": return t("5-hour", "5 小时")
        case "seven_day": return t("Weekly", "周限额")
        case "seven_day_sonnet": return t("Sonnet weekly", "Sonnet 周限额")
        case "gemini-5h": return t("Gemini 5-hour", "Gemini 5 小时")
        case "gemini-weekly": return t("Gemini weekly", "Gemini 周限额")
        case "argon-weekly": return t("Argon weekly", "Argon 周限额")
        default:
            if id.hasPrefix("weekly_scoped:") {
                let name = String(id.dropFirst("weekly_scoped:".count))
                return language == .zhHans ? "\(name) 周限额" : "\(name) weekly"
            }
            return id
        }
    }

    private func rollingWindowTitle(hours: Int) -> String {
        hours >= 24 ? t("\(hours / 24)-day", "\(hours / 24) 天") : t("\(hours)-hour", "\(hours) 小时")
    }

    func recordedLimitsCaption(relative: String) -> String {
        t("From Codex's local logs, recorded \(relative)", "来自 Codex 本地日志，记录于\(relative)")
    }

    func quotaRemaining(_ percent: Int) -> String {
        language == .zhHans ? "剩余 \(percent)%" : "\(percent)% left"
    }

    func quotaResets(in interval: String) -> String {
        language == .zhHans ? "\(interval)后重置" : "Resets in \(interval)"
    }

    var resetCreditsTitle: String { t("Saved resets", "重置卡") }

    func resetCreditsCount(_ count: Int) -> String {
        t("\(count) available", "\(count) 张可用")
    }

    func resetCreditsExpiry(count: Int, date: String, interval: String) -> String {
        t("\(count) expires \(date) (in \(interval))", "\(count) 张 \(date) 到期（还剩 \(interval)）")
    }

    /// `6d 0h` once a full day remains, otherwise `3h 5m`.
    func quotaResetInterval(until date: Date, now: Date = Date()) -> String {
        let minutes = max(0, Int(date.timeIntervalSince(now) / 60))
        let days = minutes / 1_440
        let hours = (minutes % 1_440) / 60
        let mins = minutes % 60
        if days > 0 {
            return language == .zhHans ? "\(days)天\(hours)小时" : "\(days)d \(hours)h"
        }
        return language == .zhHans ? "\(hours)小时\(mins)分" : "\(hours)h \(mins)m"
    }

    func quotaNote(_ note: AccountQuotaNote) -> String {
        switch note {
        case .signedOut:
            return t("Sign in to show this account's limits.", "登录后显示这个账号的限额。")
        case .expired:
            return t("This sign-in expired. Sign in again.", "登录已过期，请重新登录。")
        case .requestFailed:
            return t("Couldn't read this account's limits.", "没能读到这个账号的限额。")
        }
    }

    var showAccountLimitsToggle: String { t("Show limits", "显示限额") }
    var showAccountLimitsHelp: String {
        t("Sign in and show this account's 5-hour / weekly limits. Turning it off keeps the sign-in.",
          "登录并显示该账号的 5 小时 / 每周限额。关闭只是不展示、不请求，不会退出登录。")
    }
    var signInButton: String { t("Sign In", "登录") }
    var signInAgainButton: String { t("Sign In Again", "重新登录") }
    var signOutButton: String { t("Sign Out", "退出登录") }
    var signInWaiting: String { t("Waiting for the browser…", "等待浏览器完成登录…") }
    var signInCancelButton: String { t("Cancel", "取消") }
    var signedInFallbackLabel: String { t("Signed in", "已登录") }

    var generalSectionTitle: String { t("General", "常规") }
    var languageLabel: String { t("Language", "界面语言") }
    var refreshIntervalLabel: String { t("Auto-Refresh Interval", "自动刷新频率") }
    var every30Seconds: String { t("Every 30 seconds", "每 30 秒") }
    var every60Seconds: String { t("Every 60 seconds", "每 60 秒") }
    var every5Minutes: String { t("Every 5 minutes", "每 5 分钟") }
    var every15Minutes: String { t("Every 15 minutes", "每 15 分钟") }
    var every30Minutes: String { t("Every 30 minutes", "每 30 分钟") }
    var every1Hour: String { t("Every hour", "每 1 小时") }
    var every6Hours: String { t("Every 6 hours", "每 6 小时") }
    var every12Hours: String { t("Every 12 hours", "每 12 小时") }
    var every24Hours: String { t("Every 24 hours", "每 24 小时") }
    var customInterval: String { t("Custom…", "自定义…") }
    var customIntervalMinutesLabel: String { t("minutes", "分钟") }
    var customIntervalHint: String { t("1–1440 minutes (max 24 hours)", "1–1440 分钟（最长 24 小时）") }
    var manualOnly: String { t("Manual only", "仅手动刷新") }
    var showMenuBarLabel: String { t("Show today's usage in the menu bar", "在菜单栏显示今日用量") }
    var menuBarMetricLabel: String { t("Menu bar shows", "菜单栏显示") }

    func menuBarMetricName(_ metric: MenuBarMetric) -> String {
        switch metric {
        case .cost: return t("Cost", "金额")
        case .tokens: return t("Tokens", "Token")
        }
    }

    var appearanceLabel: String { t("Appearance", "外观") }

    func appearanceName(_ appearance: AppAppearance) -> String {
        switch appearance {
        case .system: return t("System", "跟随系统")
        case .light: return t("Light", "浅色")
        case .dark: return t("Dark", "深色")
        }
    }

    var launchAtLoginLabel: String { t("Launch LocalUsage at macOS login", "登录 macOS 时自动启动 LocalUsage") }

    var sourcesSectionTitle: String { t("Accounts & Local Directories (Claude / Codex / OpenCode / AGY / Cursor)", "账号与本地目录（Claude / Codex / OpenCode / AGY / Cursor）") }
    var addDirectoryMenu: String { t("Add Directory", "添加目录") }
    var rediscoverButton: String { t("Re-scan Defaults", "重新自动发现") }
    var displayNamePlaceholder: String { t("Display Name", "显示名称") }
    var showInFinderHelp: String { t("Show in Finder", "在 Finder 中打开目录") }
    var removeCustomDirHelp: String { t("Remove custom directory", "移除此自定义目录") }

    var cursorCSVSectionTitle: String { t("Cursor Offline CSV Billing Import (Optional)", "Cursor 离线 CSV 账单导入（可选）") }
    var cursorCSVDesc1: String {
        t(
            "Export Usage Events CSV from the Cursor Dashboard and import it locally here for exact billing costs and tokens.",
            "从 Cursor 官网 Dashboard 导出 Usage Events CSV 后，可在此本地导入以获得精确账单费用与 Token。"
        )
    }
    var cursorCSVDesc2: String {
        t(
            "Supports repeated incremental imports with automatic deduplication, 100% offline.",
            "支持多次增量导入，自动去重合并，全程不发网络请求。"
        )
    }
    var importCSVShortButton: String { t("Import CSV...", "导入 CSV...") }
    var clearCacheButton: String { t("Clear Cache", "清空缓存") }

    var cacheSectionTitle: String { t("Local SQLite Index Cache", "本地 SQLite 增量索引库") }

    func cacheStatusLine(indexedFiles: Int, archivedFiles: Int, sizeText: String) -> String {
        if language == .zhHans {
            if archivedFiles > 0 {
                return "已索引 \(indexedFiles) 个文件（含 \(archivedFiles) 个历史归档） · 占用 \(sizeText)"
            }
            return "已索引 \(indexedFiles) 个文件 · 占用 \(sizeText)"
        }
        if archivedFiles > 0 {
            return "Indexed \(indexedFiles) files (\(archivedFiles) archived) · \(sizeText)"
        }
        return "Indexed \(indexedFiles) files · \(sizeText)"
    }

    var cacheDescription: String {
        t(
            "Persists parsed usage events for instant startup and incremental sync, while retaining archived history if source tools clean up old logs.",
            "持久化已解析的用量事件以实现启动秒开与增量同步；源工具清理旧日志后仍保留历史归档，点击右侧可按磁盘现状彻底重建。"
        )
    }

    var rebuildCacheButton: String { t("Rebuild Cache", "重建缓存") }
    var rebuildingCache: String { t("Rebuilding...", "重建中...") }
    var showDBInFinderHelp: String { t("Reveal SQLite database in Finder", "在 Finder 中显示 SQLite 数据库文件") }

    var onlinePricingSectionTitle: String { t("Online Model Pricing Sync (On-Demand)", "在线模型定价同步（按需手动更新）") }
    var pricingModeCached: String { t("Local online cache", "本地在线缓存") }
    var pricingModeBundled: String { t("Bundled snapshot", "内置随包快照") }
    var pricingUpdatedBundledFallback: String { t("Bundled baseline", "内置基线版本") }

    func pricingStatusLine(mode: String, modelCount: Int, sources: String) -> String {
        if language == .zhHans {
            return "当前状态：\(mode) · 收录 \(modelCount) 个模型（\(sources)）"
        }
        return "Status: \(mode) · \(modelCount) models (\(sources))"
    }

    func pricingSnapshotLine(updated: String) -> String {
        if language == .zhHans {
            return "快照时间：\(updated) · 平时严格离线扫描，仅在点击右侧按钮时拉取 GitHub Action 每日聚合的 LiteLLM + models.dev 最新价格"
        }
        return "Snapshot: \(updated) · Strictly offline during scans; only fetches the daily LiteLLM + models.dev snapshot when clicked"
    }

    var updatingPricing: String { t("Updating...", "更新中...") }
    var updatePricingButton: String { t("Update Pricing", "立即更新定价") }
    var resetPricingButton: String { t("Reset to Bundled", "恢复内置默认") }

    var customPricingSectionTitle: String { t("Custom Local Model Rates (USD / 1M Tokens)", "自定义模型本地单价（USD / 百万 Token）") }
    var customPricingDesc: String {
        t(
            "Set local reference rates for new or unpriced models (e.g. gemini-4-neon, gemini-4-hydrogen) to include them in cost cards and curves.",
            "为尚未公开定价的新模型（如 gemini-4-neon、gemini-4-hydrogen）设置本地参考单价后，将自动计入费用卡片与费用消耗曲线。"
        )
    }
    var unpricedModelsFound: String { t("Unpriced models found:", "已发现未定价模型：") }
    var modelNamePlaceholder: String { t("Model name (e.g. gemini-4-neon)", "模型名 (如 gemini-4-neon)") }
    var saveRateButton: String { t("Save Rate", "保存单价") }

    // MARK: - Open Panels & Status Notices

    func chooseDataDirTitle(provider: ProviderKind) -> String {
        language == .zhHans ? "选择 \(provider.displayName) 数据目录" : "Select \(provider.displayName) Data Directory"
    }

    func chooseDataDirMessage(provider: ProviderKind) -> String {
        switch provider {
        case .claude:
            return t("Select a Claude config directory containing projects/ (e.g. ~/.claude-work)", "选择包含 projects/ 的 Claude 配置目录（如 ~/.claude-work）")
        case .codex:
            return t("Select a Codex home directory containing sessions/ (e.g. ~/.codex-work)", "选择包含 sessions/ 的 Codex 目录（如 ~/.codex-work）")
        case .opencode:
            return t("Select an opencode data directory containing opencode.db (e.g. ~/.local/share/opencode)", "选择包含 opencode.db 的 opencode 数据目录（如 ~/.local/share/opencode）")
        case .antigravity:
            return t("Select an AGY data directory containing conversations/ (e.g. ~/.gemini/antigravity-work)", "选择包含 conversations/ 的 AGY 数据目录（如 ~/.gemini/antigravity-work）")
        case .cursor:
            return t("Select a Cursor data directory (e.g. ~/.cursor)", "选择 Cursor 数据目录（如 ~/.cursor）")
        }
    }

    var importCSVPanelTitle: String { t("Import Cursor Usage Events CSV", "导入 Cursor Usage Events CSV") }
    var importCSVPanelMessage: String {
        t(
            "Select CSV files manually exported from Cursor Dashboard (parsed locally with zero network requests)",
            "选择从 Cursor Dashboard 手动导出的 CSV 文件（纯本地解析，不发送网络请求）"
        )
    }

    func statusText(_ notice: StatusNotice) -> String {
        switch notice {
        case .rediscovered(let added):
            if added > 0 {
                return language == .zhHans ? "新发现 \(added) 个本地目录" : "Discovered \(added) new local \(added == 1 ? "directory" : "directories")"
            }
            return t("All default local directories are already listed", "所有本地目录均已在列表中")
        case .directoryAlreadyTracked:
            return t("This directory is already in the tracked list", "该目录已存在于追踪列表中")
        case .addedSource(let label):
            return language == .zhHans ? "已添加 \(label)" : "Added \(label)"
        case .csvImported(let totalRows):
            return language == .zhHans
                ? "已成功导入 Cursor CSV（累计缓存 \(totalRows) 条精确账单记录）"
                : "Imported Cursor CSV successfully (\(totalRows) cached billing records)"
        case .csvImportFailed(let err, let fallback):
            let detail = err?.localizedMessage(language: language) ?? fallback
            return language == .zhHans ? "导入失败：\(detail)" : "Import failed: \(detail)"
        case .csvCleared:
            return t("Cleared local Cursor CSV billing cache", "已清空本地 Cursor CSV 账单缓存")
        case .pricingSynced(let result):
            let sourceText = result.formattedSourceLabel(language: language)
            if language == .zhHans {
                let supplementHint = result.updatedSupplement ? "（含补充别名表）" : ""
                return "已同步最新模型定价：共 \(result.modelCount) 个模型\(supplementHint)，来源：\(sourceText)"
            }
            let supplementHint = result.updatedSupplement ? " (+ alias supplement)" : ""
            return "Synced latest model pricing: \(result.modelCount) models\(supplementHint), source: \(sourceText)"
        case .pricingSyncFailed(let err, let fallback):
            let detail = err?.localizedMessage(language: language) ?? fallback
            return language == .zhHans ? "定价更新失败：\(detail)" : "Pricing sync failed: \(detail)"
        case .pricingReset:
            return t("Restored bundled model pricing snapshot", "已恢复使用内置模型定价快照")
        case .cacheRebuilt:
            return t("Rebuilt local SQLite cache from current disk logs", "已清空并按当前磁盘日志重建本地 SQLite 缓存")
        case .launchAtLoginFailed(let detail):
            return language == .zhHans
                ? "开机自启设置仅在打包为 .app 后生效：\(detail)"
                : "Launch at login only takes effect when packaged as a .app bundle: \(detail)"
        case .notificationsDenied:
            return t(
                "Notifications are off for LocalUsage — enable them in System Settings › Notifications",
                "LocalUsage 的通知已关闭，请在「系统设置 › 通知」中开启"
            )
        case .dailyReportSent:
            return t("Daily report notification sent", "日报通知已发送")
        case .signedIn(let label):
            return language == .zhHans ? "已登录 \(label)" : "Signed in to \(label)"
        case .signInFailed(let detail):
            return language == .zhHans ? "登录失败：\(detail)" : "Sign-in failed: \(detail)"
        }
    }
}

// MARK: - Calendar

extension L10n {
    var calendarTitle: String { t("Usage Calendar", "用量日历") }
    var calendarToday: String { t("Today", "今天") }
    var calendarPreviousMonth: String { t("Previous month", "上个月") }
    var calendarNextMonth: String { t("Next month", "下个月") }
    var calendarMonthTotal: String { t("Month total", "本月合计") }
    var calendarActiveDays: String { t("Active days", "活跃天数") }
    var calendarPeakDay: String { t("Peak day", "用量最高") }
    var calendarNoUsage: String { t("No usage on this day.", "这一天没有用量。") }
    var calendarSelectHint: String { t("Click a day to see its details.", "点击某一天查看当天明细。") }
}

// MARK: - Daily Report

extension L10n {
    var sidebarDailyReport: String { t("Daily Report", "今日日报") }

    var reportCoverTitle: String { t("AI Daily Report", "今日 AI 日报") }
    var reportTearHint: String { t("Drag down to tear off today", "向下拖动，撕开今天") }
    var reportTapHint: String { t("or click the page", "或直接点击纸页") }
    var reportTearAgain: String { t("Tear again", "再撕一次") }
    var reportReceiptTitle: String { t("DAILY USAGE RECEIPT", "今日用量小票") }
    var reportOverview: String { t("Today", "今日总览") }
    var reportTokens: String { "Tokens" }
    var reportCost: String { t("Cost", "费用") }
    var reportRequests: String { t("Requests", "请求") }
    var reportYesterday: String { t("Yesterday", "昨日") }
    var reportFavoriteModel: String { t("Favorite Model", "今日最爱模型") }
    var reportFavoriteTool: String { t("Favorite Tool", "今日最爱工具") }
    var reportOtherModels: String { t("Others", "其他") }
    var reportLast7Days: String { t("Last 7 Days", "近 7 天") }
    var reportSevenDayAvg: String { t("7-day avg", "7 日均值") }
    var reportStreak: String { t("Streak", "连续活跃") }
    var reportCacheHit: String { t("Cache hit", "缓存命中") }
    var reportOutputRatio: String { t("Output / input", "输出 / 输入") }
    var reportEmptyTitle: String { t("Nothing on the receipt yet", "今天的小票还是空的") }
    var reportEmptyMessage: String {
        t("No AI usage recorded today. Come back after some coding!", "今天还没有记录到 AI 用量，写会儿代码再来看看吧。")
    }
    var reportFooter: String { t("THANK YOU · SEE YOU TOMORROW", "感谢使用 · 明天见") }
    var reportNoYesterday: String { t("new", "新") }
    var reportAlmanacDo: String { t("DO", "宜") }
    var reportAlmanacDont: String { t("DON'T", "忌") }
    var reportAlmanacGoods: [String] {
        language == .zhHans
            ? ["合并 PR", "写测试", "重构", "读文档", "清理 TODO", "早点下班"]
            : ["Ship it", "Write tests", "Refactor", "Read docs", "Clear TODOs", "Log off early"]
    }
    var reportAlmanacBads: [String] {
        language == .zhHans
            ? ["熬夜", "硬编码", "跳过测试", "直推 main", "爆 Token", "周五上线"]
            : ["All-nighters", "Hardcoding", "Skipping tests", "Push to main", "Token binges", "Friday deploys"]
    }

    func reportStreakDays(_ days: Int) -> String {
        language == .zhHans ? "\(days) 天" : "\(days) \(days == 1 ? "day" : "days")"
    }

    func reportDeltaText(_ percent: Double) -> String {
        let value = abs(percent) >= 10 ? String(format: "%.0f%%", abs(percent)) : String(format: "%.1f%%", abs(percent))
        return (percent >= 0 ? "↑ " : "↓ ") + value
    }

    /// One-line theme for the day shown on the calendar cover.
    func reportHeadline(_ report: DailyReport) -> String {
        guard !report.isEmpty else { return t("A quiet day so far", "今天还很安静") }
        var parts: [String] = []
        if let model = report.favoriteModel?.model {
            parts.append(language == .zhHans ? "\(model) 主场" : "\(model) day")
        }
        if let delta = report.tokenDeltaPercent {
            let pct = String(format: "%.0f%%", abs(delta))
            if language == .zhHans {
                parts.append(delta >= 0 ? "比昨天多 \(pct)" : "比昨天少 \(pct)")
            } else {
                parts.append(delta >= 0 ? "\(pct) more than yesterday" : "\(pct) less than yesterday")
            }
        } else {
            parts.append(t("a fresh start", "崭新的一天"))
        }
        return parts.joined(separator: " · ")
    }

    func reportNotificationTitle(_ report: DailyReport) -> String {
        let tokens = UsageFormat.compactTokens(report.today.tokens.total)
        return language == .zhHans ? "今日 AI 日报 · \(tokens) Token" : "Your AI Daily Report · \(tokens) tokens"
    }

    func reportNotificationBody(_ report: DailyReport) -> String {
        guard !report.isEmpty else {
            return t("No AI usage recorded today yet.", "今天还没有记录到 AI 用量。")
        }
        var parts: [String] = []
        if let model = report.favoriteModel?.model {
            parts.append(language == .zhHans ? "最爱模型 \(model)" : "Favorite model: \(model)")
        }
        if let provider = report.favoriteProvider?.provider.displayName {
            parts.append(language == .zhHans ? "主力工具 \(provider)" : "top tool: \(provider)")
        }
        var body = parts.joined(separator: language == .zhHans ? "，" : ", ")
        if let delta = report.tokenDeltaPercent {
            let pct = String(format: "%.0f%%", abs(delta))
            if language == .zhHans {
                body += delta >= 0 ? "。比昨天多 \(pct)" : "。比昨天少 \(pct)"
            } else {
                body += delta >= 0 ? ". \(pct) more than yesterday" : ". \(pct) less than yesterday"
            }
        }
        return body + t(". Click to tear off today's page →", "。点开撕开今天 →")
    }

    var dailyReportSectionTitle: String { t("Daily Report", "每日日报") }
    var dailyReportEnableLabel: String { t("Send a daily report notification", "每天推送用量日报通知") }
    var dailyReportTimeLabel: String { t("Delivery time", "推送时间") }
    var dailyReportHint: String {
        t(
            "LocalUsage must be running (e.g. in the menu bar). Missed reports are delivered once when the Mac wakes or the app starts.",
            "需要 LocalUsage 保持运行（如常驻菜单栏）。错过时间会在电脑唤醒或启动应用时补发一次。"
        )
    }
    var dailyReportSendNow: String { t("Send Now", "立即发送") }
    var dailyReportOpen: String { t("Open Report", "查看日报") }
}
