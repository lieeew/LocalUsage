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
                .background(BrandPalette.windowBackground)
                .overlay(alignment: .top) { statusToast }
                .animation(.easeInOut(duration: 0.2), value: store.statusNotice)
        }
        .onAppear { store.applyAppearance() }
        .onChange(of: store.config.appearance) { _, _ in store.applyAppearance() }
        .environment(\.appLanguage, store.language)
        .environment(\.locale, store.language.locale)
        .frame(minWidth: 880, minHeight: 620)
        .alert(store.l10n.quotaAccessAlertTitle, isPresented: $store.showQuotaAccessAlert) {
            Button(store.l10n.dismissButton, role: .cancel) {}
        } message: {
            Text(store.l10n.quotaAccessAlertMessage(for: store.quotaAccessBlockReason ?? .lookupFailed))
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        let t = store.l10n
        return List(selection: $store.selectedNav) {
            Section(t.sidebarOverview) {
                NavigationLink(value: DashboardNavItem.overview) {
                    let s = store.sidebarOverview
                    HStack {
                        Label(t.sidebarAllSources, systemImage: "square.grid.2x2")
                        Spacer()
                        Text(s.hasWindowCost ? UsageFormat.cost(s.todayCostUSD) : UsageFormat.compactTokens(s.todayTokens))
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(BrandPalette.overviewTeal)
                    }
                }
                NavigationLink(value: DashboardNavItem.dailyReport) {
                    Label(t.sidebarDailyReport, systemImage: "calendar.badge.clock")
                }
                NavigationLink(value: DashboardNavItem.calendar) {
                    Label(t.calendarTitle, systemImage: "calendar")
                }
            }

            sidebarProviderSection(.claude, header: t.sidebarClaudeAccounts)
            sidebarProviderSection(.codex, header: t.sidebarCodex)
            sidebarProviderSection(.antigravity, header: t.sidebarAntigravity)
            sidebarProviderSection(.cursor, header: t.sidebarCursor)

            Section(t.sidebarPreferences) {
                NavigationLink(value: DashboardNavItem.settings) {
                    Label(t.sidebarSettings, systemImage: "gearshape")
                }
            }
        }
        .listStyle(.sidebar)
    }

    @ViewBuilder
    private func sidebarProviderSection(_ provider: ProviderKind, header: String) -> some View {
        let t = store.l10n
        let items = store.snapshots(for: provider)
        if !items.isEmpty {
            Section(header) {
                ForEach(items) { snap in
                    let s = store.sidebarSummary(for: snap)
                    NavigationLink(value: DashboardNavItem.source(snap.source.id)) {
                        HStack(spacing: 6) {
                            ProviderIconView(provider: provider, size: 15)
                                .frame(width: 16, height: 16)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(snap.source.displayName)
                                    .font(.system(size: 12.5, weight: .medium))
                                    .lineLimit(1)
                                Text("\(t.rangeDays(UsageStore.sidebarWindowDays)) \(UsageFormat.compactTokens(s.windowTokens))")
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
            if store.config.sources.contains(where: \.isEnabled) {
                overviewDetailView
            } else {
                emptyStateView
            }
        case .source(let sid):
            if let snap = store.snapshot(for: sid) {
                sourceDetailView(snap)
            } else {
                ContentUnavailableView(store.l10n.sourceUnavailable, systemImage: "tray")
            }
        case .dailyReport:
            DailyReportView(store: store)
        case .calendar:
            UsageCalendarView(store: store)
        case .settings:
            SettingsView(store: store)
        }
    }

    private var overviewDetailView: some View {
        let t = store.l10n
        let summary = store.overview
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                topActionBar(
                    title: t.overviewTitle,
                    subtitle: nil
                )

                // Hero 2x2 KPI + 30d rounded bars card (matching reference screenshot)
                AccountCardView(
                    title: t.totalConsumptionTitle,
                    subtitle: t.totalConsumptionSubtitle,
                    provider: nil,
                    accuracyBadge: nil,
                    summary: summary,
                    accentColor: BrandPalette.overviewTeal,
                    compact: false
                )

                // Main interactive Consumption Curve (daily / cumulative / bars+curve / multi-account comparison)
                ConsumptionCurveView(
                    summary: summary,
                    multiSeries: store.multiSeries,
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
                        Text(t.accountsAndDirectoriesHeading)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(BrandPalette.textPrimary)

                        let colorIndex = Dictionary(
                            store.enabledSnapshots.enumerated().map { ($0.element.id, $0.offset) },
                            uniquingKeysWith: { first, _ in first }
                        )
                        ForEach(ProviderKind.allCases.filter { !store.snapshots(for: $0).isEmpty }) { provider in
                            VStack(alignment: .leading, spacing: 8) {
                                ProviderSectionHeader(provider: provider, title: provider.displayName)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 320), spacing: 14)], spacing: 14) {
                                    ForEach(store.snapshots(for: provider)) { snap in
                                        AccountCardView(
                                            title: snap.source.displayName,
                                            subtitle: abbreviatePath(snap.source.path),
                                            provider: snap.source.provider,
                                            accuracyBadge: nil,
                                            summary: store.summary(for: snap),
                                            accentColor: BrandPalette.seriesColor(index: colorIndex[snap.id] ?? 0),
                                            compact: true,
                                            onSelect: {
                                                store.selectedNav = .source(snap.source.id)
                                            }
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                ModelBreakdownCard(models: summary.modelBreakdown) {
                    store.selectedNav = .settings
                }
            }
            .padding(22)
        }
    }

    private var emptyStateView: some View {
        let t = store.l10n
        return ContentUnavailableView {
            Label(t.emptyStateTitle, systemImage: "tray")
        } description: {
            Text(t.emptyStateMessage)
        } actions: {
            HStack {
                Button(t.rediscoverButton) { store.rediscoverSources() }
                    .buttonStyle(.borderedProminent)
                    .tint(BrandPalette.overviewTeal)
                Button(t.addClaudeDir) { store.addCustomSource(provider: .claude) }
                Button(t.addCodexDir) { store.addCustomSource(provider: .codex) }
                Button(t.addAGYDir) { store.addCustomSource(provider: .antigravity) }
            }
        }
    }

    @ViewBuilder
    private var statusToast: some View {
        if let notice = store.statusNotice {
            HStack(spacing: 8) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? Color.orange : Color.green)
                Text(store.l10n.statusText(notice))
                    .font(.system(size: 12))
                    .foregroundStyle(BrandPalette.textPrimary)
                    .lineLimit(2)
                Button {
                    store.statusNotice = nil
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
                .buttonStyle(.plain)
                .help(store.l10n.dismissButton)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(BrandPalette.tooltipFill, in: Capsule())
            .overlay(Capsule().strokeBorder(BrandPalette.cardBorder, lineWidth: 1))
            .shadow(color: .black.opacity(0.25), radius: 10, x: 0, y: 4)
            .padding(.top, 12)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private func sourceDetailView(_ snap: SourceUsageSnapshot) -> some View {
        let summary = store.summary(for: snap)
        let accent = BrandPalette.color(for: snap.source.provider)

        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                topActionBar(
                    title: snap.source.displayName,
                    subtitle: abbreviatePath(snap.source.path)
                )

                if let warning = snap.warning {
                    Label(warning.message(language: store.language), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundStyle(.orange)
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                }

                if snap.source.readsAccountLimits {
                    AccountQuotaSection(store: store, source: snap.source)
                }

                if let limits = snap.recordedLimits {
                    RecordedLimitsSection(limits: limits, provider: snap.source.provider)
                }

                AccountCardView(
                    title: snap.source.displayName,
                    subtitle: abbreviatePath(snap.source.path),
                    provider: snap.source.provider,
                    accuracyBadge: nil,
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

                ModelBreakdownCard(models: summary.modelBreakdown) {
                    store.selectedNav = .settings
                }
            }
            .padding(22)
        }
    }

    // MARK: - Subcomponents

    private func topActionBar(title: String, subtitle: String?) -> some View {
        let t = store.l10n
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(BrandPalette.textPrimary)
                if let subtitle {
                    Text(subtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
            }

            Spacer()

            HStack(spacing: 6) {
                Text(t.rangeLabel)
                    .font(.system(size: 12))
                    .foregroundStyle(BrandPalette.labelMuted)
                    .fixedSize()

                PillSegmentedControl(
                    selection: $store.selectedDays,
                    options: [7, 30, 90].map { ($0, t.rangeDays($0)) },
                    fontSize: 12
                )
                .frame(width: 180)
            }

            CircleIconButton(
                systemName: "arrow.clockwise",
                help: "\(t.refreshButton) (⌘R)",
                size: 30,
                isBusy: store.isScanning
            ) {
                Task { await store.refreshAll(userInitiated: true) }
            }
            .keyboardShortcut("r", modifiers: .command)
            .disabled(store.isScanning)
        }
    }

    private func tokenCompositionCard(summary: UsageSummaryMetrics) -> some View {
        let t = store.l10n
        let tb = summary.windowTokenBreakdown
        let total = max(1, tb.total)
        let segments: [(String, Int64, Color)] = [
            (t.tokenInput, tb.input, BrandPalette.tokenInput),
            (t.tokenOutput, tb.output, BrandPalette.tokenOutput),
            (t.tokenCacheRead, tb.cacheRead, BrandPalette.tokenCacheRead),
            (t.tokenCacheWrite, tb.cacheWrite, BrandPalette.tokenCacheWrite)
        ]

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(t.tokenCompositionTitle(days: summary.windowDays))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(BrandPalette.textPrimary)
                Spacer()
                Text(t.totalRequestsSessions(UsageFormat.exactInt(Int64(summary.windowRequestCount))))
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted)
            }

            GeometryReader { geo in
                HStack(spacing: 2) {
                    ForEach(segments, id: \.0) { seg in
                        let frac = CGFloat(seg.1) / CGFloat(total)
                        if frac > 0.002 {
                            Capsule()
                                .fill(seg.2)
                                .frame(width: max(4, geo.size.width * frac - 2))
                        }
                    }
                }
            }
            .frame(height: 8)
            .background(BrandPalette.ink(0.10), in: Capsule())

            HStack(spacing: 18) {
                ForEach(segments, id: \.0) { seg in
                    HStack(spacing: 5) {
                        Circle().fill(seg.2).frame(width: 7, height: 7)
                        Text(seg.0)
                            .font(.system(size: 11))
                            .foregroundStyle(BrandPalette.labelMuted)
                        Text(UsageFormat.compactTokens(seg.1))
                            .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(BrandPalette.textPrimary)
                    }
                }
                Spacer()
            }
        }
        .padding(16)
        .cardStyle(cornerRadius: 14)
    }

    private func cursorOfflinePanel(extras: CursorOfflineExtras) -> some View {
        let t = store.l10n
        let totalAccepted = extras.dailyLines.reduce(0) { $0 + $1.totalAcceptedLines }
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.cursorPanelTitle)
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(BrandPalette.textPrimary)
                    Text(t.cursorPanelSubtitle)
                        .font(.system(size: 11))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
                Spacer()
                Button {
                    store.importCursorCSV()
                } label: {
                    Label(t.importCursorCSVButton, systemImage: "doc.badge.plus")
                }
                .buttonStyle(.borderedProminent)
                .tint(BrandPalette.cursorAccent)
                .controlSize(.small)
            }

            HStack(spacing: 14) {
                statMiniBox(title: t.cursorStatSessions, value: "\(extras.transcriptSessionCount)")
                statMiniBox(title: t.cursorStatRequests, value: "\(extras.trackedHashRequestCount)")
                statMiniBox(title: t.cursorStatAcceptedLines, value: UsageFormat.exactInt(Int64(totalAccepted)))
                statMiniBox(
                    title: t.cursorStatCommitAIShare,
                    value: extras.commitSummary.scoredCommitCount > 0
                        ? t.commitAIShareValue(percent: extras.commitSummary.aiSharePercent, commits: extras.commitSummary.scoredCommitCount)
                        : "—"
                )
            }

            if extras.importedCSVRowCount > 0 {
                HStack {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(.green)
                    Text(t.cursorImportedCSVBanner(rows: extras.importedCSVRowCount, range: extras.importedCSVDateRange ?? ""))
                        .font(.system(size: 11.5))
                        .foregroundStyle(BrandPalette.ink(0.85))
                    Spacer()
                    Button(t.clearCSVButton, role: .destructive) {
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
                    Text(t.cursorDailyLinesChartTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(BrandPalette.labelMuted)
                    Chart(extras.dailyLines.suffix(30)) { item in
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
        .cardStyle(cornerRadius: 14)
    }

    private func statMiniBox(title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(BrandPalette.labelMuted)
            Text(value)
                .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(BrandPalette.textPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(10)
        .groupCardStyle()
    }

    private func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
