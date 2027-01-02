import Foundation

public enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case opencode
    case antigravity
    case cursor

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "OpenAI Codex"
        case .opencode: return "OpenCode"
        case .antigravity: return "Antigravity"
        case .cursor: return "Cursor"
        }
    }

    public var shortName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .opencode: return "OpenCode"
        case .antigravity: return "AGY"
        case .cursor: return "Cursor"
        }
    }
}

public enum AppLanguage: String, Codable, CaseIterable, Identifiable, Sendable {
    case en = "en"
    case zhHans = "zh-Hans"

    public var id: String { rawValue }

    public var nativeDisplayName: String {
        switch self {
        case .en: return "English"
        case .zhHans: return "中文"
        }
    }

    public var locale: Locale {
        switch self {
        case .en: return Locale(identifier: "en_US")
        case .zhHans: return Locale(identifier: "zh_Hans_CN")
        }
    }

    public static func systemDefault(preferredLanguages: [String] = Locale.preferredLanguages) -> AppLanguage {
        if let first = preferredLanguages.first?.lowercased(), first.hasPrefix("zh") {
            return .zhHans
        }
        return .en
    }
}

public enum AppAppearance: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    public var id: String { rawValue }
}

/// What the menu bar title shows for today's usage.
public enum MenuBarMetric: String, Codable, CaseIterable, Identifiable, Sendable {
    case cost
    case tokens

    public var id: String { rawValue }
}

public enum DataAccuracy: String, Codable, Sendable {
    case exactLocalLog
    case estimatedOffline
    case importedCSV
    case hybridOfflineAndCSV

    public var badgeLabel: String {
        badgeLabel(language: .systemDefault())
    }

    public func badgeLabel(language: AppLanguage) -> String {
        switch (self, language) {
        case (.exactLocalLog, .zhHans): return "本地精确"
        case (.estimatedOffline, .zhHans): return "离线估算"
        case (.importedCSV, .zhHans): return "CSV 账单"
        case (.hybridOfflineAndCSV, .zhHans): return "CSV + 离线"
        case (.exactLocalLog, .en): return "Exact Local"
        case (.estimatedOffline, .en): return "Offline Est."
        case (.importedCSV, .en): return "CSV Billing"
        case (.hybridOfflineAndCSV, .en): return "CSV + Offline"
        }
    }
}

public struct TrackedSource: Identifiable, Codable, Hashable, Sendable {
    public var id: String
    public var provider: ProviderKind
    public var displayName: String
    public var path: String
    public var isEnabled: Bool
    public var isAutoDiscovered: Bool
    /// Opt-in for the 5-hour / weekly limits card. Off by default, because several sources (AGY
    /// Desktop, CLI, IDE) usually share one account. Turning it off keeps the saved sign-in.
    public var showsAccountLimits: Bool

    public init(
        id: String,
        provider: ProviderKind,
        displayName: String,
        path: String,
        isEnabled: Bool = true,
        isAutoDiscovered: Bool = true,
        showsAccountLimits: Bool = false
    ) {
        self.id = id
        self.provider = provider
        self.displayName = displayName
        self.path = path
        self.isEnabled = isEnabled
        self.isAutoDiscovered = isAutoDiscovered
        self.showsAccountLimits = showsAccountLimits
    }

    private enum CodingKeys: String, CodingKey {
        case id, provider, displayName, path, isEnabled, isAutoDiscovered, showsAccountLimits
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        provider = try container.decode(ProviderKind.self, forKey: .provider)
        displayName = try container.decode(String.self, forKey: .displayName)
        path = try container.decode(String.self, forKey: .path)
        isEnabled = try container.decode(Bool.self, forKey: .isEnabled)
        isAutoDiscovered = try container.decode(Bool.self, forKey: .isAutoDiscovered)
        showsAccountLimits = try container.decodeIfPresent(Bool.self, forKey: .showsAccountLimits) ?? false
    }
}

public struct TokenUsage: Codable, Hashable, Sendable {
    public var input: Int64
    public var output: Int64
    public var cacheWrite5m: Int64
    public var cacheWrite1h: Int64
    public var cacheRead: Int64
    public var isFast: Bool

    public init(
        input: Int64 = 0,
        output: Int64 = 0,
        cacheWrite5m: Int64 = 0,
        cacheWrite1h: Int64 = 0,
        cacheRead: Int64 = 0,
        isFast: Bool = false
    ) {
        self.input = max(0, input)
        self.output = max(0, output)
        self.cacheWrite5m = max(0, cacheWrite5m)
        self.cacheWrite1h = max(0, cacheWrite1h)
        self.cacheRead = max(0, cacheRead)
        self.isFast = isFast
    }

    public var cacheWrite: Int64 {
        cacheWrite5m + cacheWrite1h
    }

    public var promptTokens: Int64 {
        input + cacheWrite5m + cacheWrite1h + cacheRead
    }

    public var total: Int64 {
        input + output + cacheWrite5m + cacheWrite1h + cacheRead
    }

    public static let zero = TokenUsage()

    public mutating func add(_ other: TokenUsage) {
        input += other.input
        output += other.output
        cacheWrite5m += other.cacheWrite5m
        cacheWrite1h += other.cacheWrite1h
        cacheRead += other.cacheRead
    }

    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            input: lhs.input + rhs.input,
            output: lhs.output + rhs.output,
            cacheWrite5m: lhs.cacheWrite5m + rhs.cacheWrite5m,
            cacheWrite1h: lhs.cacheWrite1h + rhs.cacheWrite1h,
            cacheRead: lhs.cacheRead + rhs.cacheRead
        )
    }
}

public struct ModelUsageRecord: Codable, Hashable, Sendable, Identifiable {
    /// Bucket for usage events that carry no model name.
    public static let unattributedModel = "unattributed"

    public var id: String { model }
    public var model: String
    public var tokens: TokenUsage
    public var costUSD: Double
    public var hasCost: Bool
    public var isPriced: Bool
    public var requestCount: Int

    public init(
        model: String,
        tokens: TokenUsage = .zero,
        costUSD: Double = 0,
        hasCost: Bool = false,
        isPriced: Bool = false,
        requestCount: Int = 0
    ) {
        self.model = model
        self.tokens = tokens
        self.costUSD = costUSD
        self.hasCost = hasCost
        self.isPriced = isPriced
        self.requestCount = requestCount
    }

    public mutating func add(_ other: ModelUsageRecord) {
        tokens.add(other.tokens)
        costUSD += other.costUSD
        hasCost = hasCost || other.hasCost
        isPriced = isPriced || other.isPriced
        requestCount += other.requestCount
    }

    public mutating func record(tokens eventTokens: TokenUsage, cost: Double?, requests: Int = 1) {
        let count = max(0, requests)
        tokens.add(eventTokens)
        requestCount += count
        if let cost {
            costUSD += cost
            hasCost = true
            isPriced = true
        }
    }
}

public struct DailyUsageRecord: Codable, Hashable, Sendable, Identifiable {
    public var id: String { date }
    /// Local calendar day formatted as YYYY-MM-DD.
    public var date: String
    public var tokens: TokenUsage
    public var costUSD: Double
    public var hasCost: Bool
    public var hasUnpricedModels: Bool
    public var requestCount: Int
    public var models: [String: ModelUsageRecord]

    public init(
        date: String,
        tokens: TokenUsage = .zero,
        costUSD: Double = 0,
        hasCost: Bool = false,
        hasUnpricedModels: Bool = false,
        requestCount: Int = 0,
        models: [String: ModelUsageRecord] = [:]
    ) {
        self.date = date
        self.tokens = tokens
        self.costUSD = costUSD
        self.hasCost = hasCost
        self.hasUnpricedModels = hasUnpricedModels
        self.requestCount = requestCount
        self.models = models
    }

    public mutating func merge(_ other: DailyUsageRecord) {
        tokens.add(other.tokens)
        costUSD += other.costUSD
        hasCost = hasCost || other.hasCost
        hasUnpricedModels = hasUnpricedModels || other.hasUnpricedModels
        requestCount += other.requestCount
        for (modelName, usage) in other.models {
            if models[modelName] == nil {
                models[modelName] = usage
            } else {
                models[modelName]!.add(usage)
            }
        }
    }

    /// Accumulates one usage event into the day and its per-model row in place.
    /// A `nil` cost marks the day as containing unpriced usage.
    /// `requests` is the number of model calls bundled into this event.
    public mutating func record(model: String, tokens eventTokens: TokenUsage, cost: Double?, requests: Int = 1) {
        let count = max(0, requests)
        tokens.add(eventTokens)
        requestCount += count
        if let cost {
            costUSD += cost
            hasCost = true
        } else {
            hasUnpricedModels = true
        }
        models[model, default: ModelUsageRecord(model: model)].record(tokens: eventTokens, cost: cost, requests: count)
    }
}

public struct CursorDailyLines: Codable, Hashable, Sendable, Identifiable {
    public var id: String { date }
    public var date: String
    public var tabSuggestedLines: Int
    public var tabAcceptedLines: Int
    public var composerSuggestedLines: Int
    public var composerAcceptedLines: Int

    public var totalAcceptedLines: Int {
        tabAcceptedLines + composerAcceptedLines
    }

    public var totalSuggestedLines: Int {
        tabSuggestedLines + composerSuggestedLines
    }

    public init(
        date: String,
        tabSuggestedLines: Int = 0,
        tabAcceptedLines: Int = 0,
        composerSuggestedLines: Int = 0,
        composerAcceptedLines: Int = 0
    ) {
        self.date = date
        self.tabSuggestedLines = tabSuggestedLines
        self.tabAcceptedLines = tabAcceptedLines
        self.composerSuggestedLines = composerSuggestedLines
        self.composerAcceptedLines = composerAcceptedLines
    }
}

public struct CursorCommitSummary: Codable, Hashable, Sendable {
    public var scoredCommitCount: Int
    public var totalLinesAdded: Int
    public var composerLinesAdded: Int
    public var tabLinesAdded: Int
    public var humanLinesAdded: Int

    public var aiSharePercent: Double {
        let ai = composerLinesAdded + tabLinesAdded
        let denom = ai + humanLinesAdded
        guard denom > 0 else { return 0 }
        return Double(ai) * 100.0 / Double(denom)
    }

    public init(
        scoredCommitCount: Int = 0,
        totalLinesAdded: Int = 0,
        composerLinesAdded: Int = 0,
        tabLinesAdded: Int = 0,
        humanLinesAdded: Int = 0
    ) {
        self.scoredCommitCount = scoredCommitCount
        self.totalLinesAdded = totalLinesAdded
        self.composerLinesAdded = composerLinesAdded
        self.tabLinesAdded = tabLinesAdded
        self.humanLinesAdded = humanLinesAdded
    }
}

public struct CursorOfflineExtras: Codable, Hashable, Sendable {
    public var dailyLines: [CursorDailyLines]
    public var commitSummary: CursorCommitSummary
    public var transcriptSessionCount: Int
    public var trackedHashRequestCount: Int
    public var importedCSVRowCount: Int
    public var importedCSVDateRange: String?

    public init(
        dailyLines: [CursorDailyLines] = [],
        commitSummary: CursorCommitSummary = CursorCommitSummary(),
        transcriptSessionCount: Int = 0,
        trackedHashRequestCount: Int = 0,
        importedCSVRowCount: Int = 0,
        importedCSVDateRange: String? = nil
    ) {
        self.dailyLines = dailyLines
        self.commitSummary = commitSummary
        self.transcriptSessionCount = transcriptSessionCount
        self.trackedHashRequestCount = trackedHashRequestCount
        self.importedCSVRowCount = importedCSVRowCount
        self.importedCSVDateRange = importedCSVDateRange
    }
}

public enum SourceWarning: Codable, Hashable, Sendable {
    case missingProjectsDirectory
    case missingSessionsDirectory
    case missingConversationsDirectory
    case missingOpenCodeDatabase
    case custom(String)

    public func message(language: AppLanguage) -> String {
        switch (self, language) {
        case (.missingProjectsDirectory, .zhHans):
            return "未找到 projects 日志目录"
        case (.missingProjectsDirectory, .en):
            return "projects log directory not found"
        case (.missingSessionsDirectory, .zhHans):
            return "未找到 sessions 日志目录"
        case (.missingSessionsDirectory, .en):
            return "sessions log directory not found"
        case (.missingConversationsDirectory, .zhHans):
            return "未找到 conversations 数据库目录"
        case (.missingConversationsDirectory, .en):
            return "conversations database directory not found"
        case (.missingOpenCodeDatabase, .zhHans):
            return "未找到 opencode.db 数据库"
        case (.missingOpenCodeDatabase, .en):
            return "opencode.db database not found"
        case (.custom(let text), _):
            return text
        }
    }
}

public struct SourceUsageSnapshot: Identifiable, Codable, Hashable, Sendable {
    public var id: String { source.id }
    public var source: TrackedSource
    public var accuracy: DataAccuracy
    public var dailyByDate: [String: DailyUsageRecord]
    public var cursorExtras: CursorOfflineExtras?
    /// Limits found in the source's own logs (Codex).
    public var recordedLimits: RecordedAccountLimits?
    public var scannedAt: Date
    public var scanDurationMs: Int
    public var warning: SourceWarning?

    public init(
        source: TrackedSource,
        accuracy: DataAccuracy,
        dailyByDate: [String: DailyUsageRecord],
        cursorExtras: CursorOfflineExtras? = nil,
        recordedLimits: RecordedAccountLimits? = nil,
        scannedAt: Date = Date(),
        scanDurationMs: Int = 0,
        warning: SourceWarning? = nil
    ) {
        self.source = source
        self.accuracy = accuracy
        self.dailyByDate = dailyByDate
        self.cursorExtras = cursorExtras
        self.recordedLimits = recordedLimits
        self.scannedAt = scannedAt
        self.scanDurationMs = scanDurationMs
        self.warning = warning
    }
}

public struct CustomModelRate: Codable, Hashable, Sendable, Identifiable {
    public var id: String { model }
    public var model: String
    public var inputPerMillion: Double
    public var outputPerMillion: Double
    public var cacheWritePerMillion: Double
    public var cacheReadPerMillion: Double

    public init(
        model: String,
        inputPerMillion: Double,
        outputPerMillion: Double,
        cacheWritePerMillion: Double? = nil,
        cacheReadPerMillion: Double? = nil
    ) {
        self.model = model
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
        self.cacheWritePerMillion = cacheWritePerMillion ?? inputPerMillion
        self.cacheReadPerMillion = cacheReadPerMillion ?? (inputPerMillion * 0.1)
    }
}

public struct AppConfig: Codable, Hashable, Sendable {
    public var sources: [TrackedSource]
    public var refreshIntervalSeconds: Int
    public var customRates: [CustomModelRate]
    public var language: AppLanguage
    public var appearance: AppAppearance
    public var showMenuBarExtra: Bool
    public var menuBarMetric: MenuBarMetric
    /// Order of the provider groups in the menu bar panel. Always holds every provider once.
    public var menuBarProviderOrder: [ProviderKind]
    public var dailyReportEnabled: Bool
    /// Local time-of-day for the daily report notification, in minutes after midnight.
    public var dailyReportMinutes: Int

    /// Default daily report time: 18:00.
    public static let defaultDailyReportMinutes = 18 * 60

    public static func clampedDailyReportMinutes(_ minutes: Int) -> Int {
        min(max(minutes, 0), 24 * 60 - 1)
    }

    /// Shortest timer interval the app schedules; anything lower (but > 0) is raised to this.
    public static let minRefreshIntervalSeconds = 15
    /// Longest allowed auto-refresh interval (24 hours).
    public static let maxRefreshIntervalSeconds = 86_400

    /// `0` (or negative) means manual refresh only; otherwise clamps into `[15s, 24h]`.
    public static func clampedRefreshInterval(_ seconds: Int) -> Int {
        guard seconds > 0 else { return 0 }
        return min(max(seconds, minRefreshIntervalSeconds), maxRefreshIntervalSeconds)
    }

    enum CodingKeys: String, CodingKey {
        case sources
        case refreshIntervalSeconds
        case customRates
        case language
        case appearance
        case showMenuBarExtra
        case menuBarMetric
        case menuBarProviderOrder
        case dailyReportEnabled
        case dailyReportMinutes
    }

    public init(
        sources: [TrackedSource] = [],
        refreshIntervalSeconds: Int = 60,
        customRates: [CustomModelRate] = [],
        language: AppLanguage = .systemDefault(),
        appearance: AppAppearance = .system,
        showMenuBarExtra: Bool = true,
        menuBarMetric: MenuBarMetric = .cost,
        menuBarProviderOrder: [ProviderKind] = ProviderKind.allCases,
        dailyReportEnabled: Bool = true,
        dailyReportMinutes: Int = AppConfig.defaultDailyReportMinutes
    ) {
        self.sources = sources
        self.refreshIntervalSeconds = Self.clampedRefreshInterval(refreshIntervalSeconds)
        self.customRates = customRates
        self.language = language
        self.appearance = appearance
        self.showMenuBarExtra = showMenuBarExtra
        self.menuBarMetric = menuBarMetric
        self.menuBarProviderOrder = .complete(from: menuBarProviderOrder)
        self.dailyReportEnabled = dailyReportEnabled
        self.dailyReportMinutes = Self.clampedDailyReportMinutes(dailyReportMinutes)
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sources = (try container.decodeIfPresent([FailableDecodable<TrackedSource>].self, forKey: .sources) ?? [])
            .compactMap(\.value)
        self.refreshIntervalSeconds = Self.clampedRefreshInterval(
            try container.decodeIfPresent(Int.self, forKey: .refreshIntervalSeconds) ?? 60
        )
        self.customRates = try container.decodeIfPresent([CustomModelRate].self, forKey: .customRates) ?? []
        self.language = (try? container.decodeIfPresent(AppLanguage.self, forKey: .language)) ?? .systemDefault()
        self.appearance = (try? container.decodeIfPresent(AppAppearance.self, forKey: .appearance)) ?? .system
        self.showMenuBarExtra = try container.decodeIfPresent(Bool.self, forKey: .showMenuBarExtra) ?? true
        self.menuBarMetric = (try? container.decodeIfPresent(MenuBarMetric.self, forKey: .menuBarMetric)) ?? .cost
        let savedOrder = try container.decodeIfPresent([FailableDecodable<ProviderKind>].self, forKey: .menuBarProviderOrder) ?? []
        self.menuBarProviderOrder = .complete(from: savedOrder.compactMap(\.value))
        self.dailyReportEnabled = try container.decodeIfPresent(Bool.self, forKey: .dailyReportEnabled) ?? true
        self.dailyReportMinutes = Self.clampedDailyReportMinutes(
            try container.decodeIfPresent(Int.self, forKey: .dailyReportMinutes) ?? Self.defaultDailyReportMinutes
        )
    }
}

private struct FailableDecodable<Value: Decodable>: Decodable {
    let value: Value?

    init(from decoder: Decoder) throws {
        self.value = try? Value(from: decoder)
    }
}
