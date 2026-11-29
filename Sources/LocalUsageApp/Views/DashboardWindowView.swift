import Charts
import SwiftUI
import LocalUsageCore

struct DashboardWindowView: View {
    @Bindable var store: UsageStore

    var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 215, ideal: 235, max: 280)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(red: 0.085, green: 0.082, blue: 0.078))
        }
        .preferredColorScheme(.dark)
        .frame(minWidth: 880, minHeight: 620)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $store.selectedNav) {
            Section("概览") {
                NavigationLink(value: DashboardNavItem.overview) {
                    let s = store.overviewSummary(days: 31)
                    HStack {
                        Label("全部汇总", systemImage: "square.grid.2x2")
                        Spacer()
                        Text(s.hasWindowCost ? UsageFormat.cost(s.todayCostUSD) : UsageFormat.compactTokens(s.todayTokens))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(BrandPalette.overviewTeal)
                    }
                }
            }

            sidebarProviderSection(.claude, header: "Claude 账号")
            sidebarProviderSection(.antigravity, header: "Antigravity (AGY)")
            sidebarProviderSection(.cursor, header: "Cursor")

            Section("配置") {
                NavigationLink(value: DashboardNavItem.settings) {
                    Label("目录、CSV 与定价", systemImage: "gearshape")
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func sidebarProviderSection(_ provider: ProviderKind, header: String) -> some View {
        let items = store.snapshots(for: provider)
        if !items.isEmpty {
            Section(header) {
                ForEach(items) { snap in
                    let s = store.summary(for: snap, days: 31)
                    NavigationLink(value: DashboardNavItem.source(snap.source.id)) {
                        HStack(spacing: 6) {
                            Image(systemName: BrandPalette.symbol(for: provider))
                                .foregroundStyle(BrandPalette.color(for: provider))
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(snap.source.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Text("31d \(UsageFormat.compactTokens(s.windowTokens))")
                                    .font(.system(size: 10).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if s.hasTodayCost && s.todayCostUSD > 0 {
                                Text(UsageFormat.cost(s.todayCostUSD))
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(BrandPalette.color(for: provider))
                            } else if s.todayTokens > 0 {
                                Text(UsageFormat.compactTokens(s.todayTokens))
                                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                                    .foregroundStyle(BrandPalette.color(for: provider))
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Detail Content

    @ViewBuilder
    private var detailContent: some View {
        switch store.selectedNav {
        case .overview:
            overviewDetailView
        case .source(let sid):
            if let snap = store.snapshot(for: sid) {
                sourceDetailView(snap)
            } else {
                ContentUnavailableView("数据源未启用或正在扫描", systemImage: "tray")
            }
        case .settings:
            SettingsView(store: store)
        }
    }

    private var overviewDetailView: some View {
        let summary = store.overviewSummary(days: store.selectedDays)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                topActionBar(
                    title: "全部用量总览",
                    subtitle: "本地只读扫描 · \(store.enabledSnapshots.count) 个账号/目录 · 默认离线"
                )

                // Hero 2x2 KPI + 31d rounded bars card (matching reference screenshot)
                AccountCardView(
                    title: "Total Consumption",
                    subtitle: "合并全部启用的 Claude / AGY / Cursor 数据源",
                    provider: nil,
                    accuracyBadge: "本地离线",
                    summary: summary,
                    accentColor: BrandPalette.overviewTeal,
                    compact: false
                )

                // Main interactive Consumption Curve (daily / cumulative / bars+curve / multi-account comparison)
                ConsumptionCurveView(
                    summary: summary,
                    multiSeries: store.multiAccountSeries(days: store.selectedDays),
                    accentColor: BrandPalette.overviewTeal,
                    allowAccountComparison: true,
                    metric: $store.chartMetric,
                    mode: $store.curveMode,
                    compareByAccount: $store.compareByAccount
                )

                tokenCompositionCard(summary: summary)

                // Per-Account Cards Grid
                if !store.enabledSnapshots.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("各账号与目录明细")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)

                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
                            ForEach(Array(store.enabledSnapshots.enumerated()), id: \.element.id) { idx, snap in
                                AccountCardView(
                                    title: snap.source.displayName,
                                    subtitle: abbreviatePath(snap.source.path),
                                    provider: snap.source.provider,
                                    accuracyBadge: snap.accuracy.badgeLabel,
                                    summary: store.summary(for: snap, days: store.selectedDays),
                                    accentColor: BrandPalette.seriesColor(index: idx),
                                    compact: true,
                                    onSelect: {
                                        store.selectedNav = .source(snap.source.id)
                                    }
                                )
                            }
                        }
                    }
                }

                modelBreakdownCard(models: summary.modelBreakdown)
            }
            .padding(22)
        }
    }

    private func sourceDetailView(_ snap: SourceUsageSnapshot) -> some View {
        let summary = store.summary(for: snap, days: store.selectedDays)
        let accent = BrandPalette.color(for: snap.source.provider)

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                topActionBar(
                    title: snap.source.displayName,
                    subtitle: "\(abbreviatePath(snap.source.path)) · \(snap.accuracy.badgeLabel) · 耗时 \(snap.scanDurationMs)ms"
                )

                if let warning = snap.warning {
                    Label(warning, systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                AccountCardView(
                    title: snap.source.displayName,
                    subtitle: abbreviatePath(snap.source.path),
                    provider: snap.source.provider,
                    accuracyBadge: snap.accuracy.badgeLabel,
                    summary: summary,
                    accentColor: accent,
                    compact: false
                )

                ConsumptionCurveView(
                    summary: summary,
                    multiSeries: [],
                    accentColor: accent,
                    allowAccountComparison: false,
                    metric: $store.chartMetric,
                    mode: $store.curveMode,
                    compareByAccount: .constant(false)
                )

                tokenCompositionCard(summary: summary)

                if snap.source.provider == .cursor, let extras = snap.cursorExtras {
                    cursorOfflinePanel(extras: extras)
                }

                modelBreakdownCard(models: summary.modelBreakdown)
            }
            .padding(22)
        }
    }

    // MARK: - Subcomponents

    private func topActionBar(title: String, subtitle: String) -> some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                Text(subtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(BrandPalette.labelMuted)
            }

            Spacer()

            HStack(spacing: 6) {
                Text("周期")
                    .font(.system(size: 12))
                    .foregroundStyle(BrandPalette.labelMuted)
                    .fixedSize()

                Picker("周期", selection: $store.selectedDays) {
                    Text("7 天").tag(7)
                    Text("31 天").tag(31)
                    Text("90 天").tag(90)
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
            }

            Button {
                Task { await store.refreshAll() }
            } label: {
                HStack(spacing: 5) {
                    if store.isScanning {
                        ProgressView().controlSize(.small).scaleEffect(0.75)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text("刷新")
                }
                .font(.system(size: 12, weight: .medium))
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
        }
    }

    private func tokenCompositionCard(summary: UsageSummaryMetrics) -> some View {
        let tb = summary.windowTokenBreakdown
        let total = max(1, tb.total)
        let segments: [(String, Int64, Color)] = [
            ("Input", tb.input, Color(red: 0.30, green: 0.72, blue: 0.90)),
            ("Output", tb.output, Color(red: 0.92, green: 0.54, blue: 0.36)),
            ("Cache Read", tb.cacheRead, Color(red: 0.44, green: 0.82, blue: 0.60)),
            ("Cache Write", tb.cacheWrite, Color(red: 0.72, green: 0.56, blue: 0.94))
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Token 构成（近 \(summary.windowDays) 天）")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                Text("共 \(UsageFormat.exactInt(Int64(summary.windowRequestCount))) 次请求/会话")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted)
            }

            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(segments, id: \.0) { seg in
                        let frac = CGFloat(seg.1) / CGFloat(total)
                        if frac > 0.002 {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(seg.2)
                                .frame(width: max(3, geo.size.width * frac - 2))
                        }
                    }
                }
            }
            .frame(height: 10)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))

            HStack(spacing: 18) {
                ForEach(segments, id: \.0) { seg in
                    HStack(spacing: 5) {
                        Circle().fill(seg.2).frame(width: 7, height: 7)
                        Text(seg.0)
                            .font(.system(size: 11))
                            .foregroundStyle(BrandPalette.labelMuted)
                        Text(UsageFormat.compactTokens(seg.1))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                }
                Spacer()
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.12, green: 0.115, blue: 0.11).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(BrandPalette.cardBorder, lineWidth: 1)
        )
    }

    private func modelBreakdownCard(models: [ModelUsageRecord]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("按模型用量明细")
                    .font(.system(size: 14.5, weight: .semibold))
                    .foregroundStyle(.white)
                Spacer()
                if models.contains(where: { !$0.isPriced && $0.model != "cursor-estimated" }) {
                    Button("配置未定价模型单价 →") {
                        store.selectedNav = .settings
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(Color.orange)
                }
            }

            if models.isEmpty {
                Text("所选周期内暂无模型记录")
                    .font(.system(size: 12))
                    .foregroundStyle(BrandPalette.labelMuted)
                    .padding(.vertical, 8)
            } else {
                VStack(spacing: 0) {
                    // Header row
                    HStack {
                        Text("模型").frame(maxWidth: .infinity, alignment: .leading)
                        Text("请求").frame(width: 56, alignment: .trailing)
                        Text("Input").frame(width: 72, alignment: .trailing)
                        Text("Output").frame(width: 72, alignment: .trailing)
                        Text("Cache R").frame(width: 76, alignment: .trailing)
                        Text("Total").frame(width: 78, alignment: .trailing)
                        Text("Est. Cost").frame(width: 86, alignment: .trailing)
                    }
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(BrandPalette.labelMuted)
                    .padding(.bottom, 8)

                    Divider().overlay(Color.white.opacity(0.08))

                    ForEach(models) { m in
                        HStack {
                            HStack(spacing: 6) {
                                Text(m.model)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if !m.isPriced {
                                    Text("未定价")
                                        .font(.system(size: 9.5, weight: .medium))
                                        .foregroundStyle(.orange)
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.orange.opacity(0.14), in: Capsule())
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)

                            Text("\(m.requestCount)")
                                .frame(width: 56, alignment: .trailing)
                            Text(UsageFormat.compactTokens(m.tokens.input))
                                .frame(width: 72, alignment: .trailing)
                            Text(UsageFormat.compactTokens(m.tokens.output))
                                .frame(width: 72, alignment: .trailing)
                            Text(UsageFormat.compactTokens(m.tokens.cacheRead))
                                .frame(width: 76, alignment: .trailing)
                            Text(UsageFormat.compactTokens(m.tokens.total))
                                .fontWeight(.semibold)
                                .foregroundStyle(.white)
                                .frame(width: 78, alignment: .trailing)
                            Text(m.hasCost ? UsageFormat.cost(m.costUSD) : "—")
                                .fontWeight(.semibold)
                                .foregroundStyle(m.hasCost ? BrandPalette.overviewTeal : BrandPalette.labelMuted)
                                .frame(width: 86, alignment: .trailing)
                        }
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(Color.white.opacity(0.84))
                        .padding(.vertical, 7)

                        Divider().overlay(Color.white.opacity(0.05))
                    }
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.12, green: 0.115, blue: 0.11).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(BrandPalette.cardBorder, lineWidth: 1)
        )
    }

    private func cursorOfflinePanel(extras: CursorOfflineExtras) -> some View {
        let totalAccepted = extras.dailyLines.reduce(0) { $0 + $1.totalAcceptedLines }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Cursor 本地活动与可选 CSV 账单")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(.white)
                    Text("Cursor 本地不保存官方计费 Token；以下来自本地 ai-code-tracking.db、state.vscdb 索引与本地导入 CSV")
                        .font(.system(size: 11))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
                Spacer()
                Button {
                    store.importCursorCSV()
                } label: {
                    Label("导入 Cursor CSV...", systemImage: "doc.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandPalette.cursorAccent)
                .controlSize(.small)
            }

            HStack(spacing: 14) {
                statMiniBox(title: "本地会话数", value: "\(extras.transcriptSessionCount)")
                statMiniBox(title: "AI 代码生成请求", value: "\(extras.trackedHashRequestCount)")
                statMiniBox(title: "AI 采纳代码行", value: UsageFormat.exactInt(Int64(totalAccepted)))
                statMiniBox(
                    title: "Commit AI 占比",
                    value: extras.commitSummary.scoredCommitCount > 0
                        ? String(format: "%.1f%% (%d commits)", extras.commitSummary.aiSharePercent, extras.commitSummary.scoredCommitCount)
                        : "—"
                )
            }

            if extras.importedCSVRowCount > 0 {
                HStack {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text("已导入 Cursor 官方 CSV：\(extras.importedCSVRowCount) 条记录（\(extras.importedCSVDateRange ?? "")），对应日期已自动切换为精确计费数据。")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.white.opacity(0.85))
                    Spacer()
                    Button("清空 CSV", role: .destructive) {
                        store.clearCursorCSVCache()
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 11))
                    .foregroundStyle(.red.opacity(0.85))
                }
                .padding(10)
                .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
            }

            if !extras.dailyLines.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("每日 AI 采纳代码行数（Tab + Composer）")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(BrandPalette.labelMuted)
                    Chart(extras.dailyLines.suffix(31)) { item in
                        BarMark(
                            x: .value("Date", item.date),
                            y: .value("Lines", item.totalAcceptedLines)
                        )
                        .foregroundStyle(BrandPalette.cursorAccent.gradient)
                        .cornerRadius(3)
                    }
                    .chartXAxis(.hidden)
                    .frame(height: 90)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(red: 0.12, green: 0.115, blue: 0.11).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(BrandPalette.cardBorder, lineWidth: 1)
        )
    }

    private func statMiniBox(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(BrandPalette.labelMuted)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.white)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
