import AppKit
import SwiftUI
import LocalUsageCore

/// Compact popover shown from the menu bar (OpenUsage-style): an Overview tab ranking today's
/// sources by share, and an All Sources tab with provider-grouped cards.
struct MenuBarPanelView: View {
    let store: UsageStore

    private enum PanelTab: Hashable {
        case overview
        case allSources
    }

    @Environment(\.openWindow) private var openWindow
    @State private var tab: PanelTab = .overview
    @State private var contentHeight: CGFloat = 0
    @State private var panelHeight: CGFloat = 0

    /// Resets itself when the drag ends or is cancelled, so the reorder list can never get stuck open.
    @GestureState private var providerDrag: ProviderDrag?

    private static let maxContentHeight: CGFloat = 470
    private static let scrollAreaSpace = "panelScrollArea"

    var body: some View {
        let t = store.l10n
        VStack(spacing: 0) {
            PillSegmentedControl(
                selection: $tab,
                options: [(.overview, t.sidebarOverview), (.allSources, t.sidebarAllSources)]
            )
            .padding([.horizontal, .top], 12)
            .padding(.bottom, 8)

            ScrollViewReader { scroll in
                ScrollView {
                    Group {
                        switch tab {
                        case .overview: overviewTab
                        case .allSources: allSourcesTab(scroll: scroll)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 12)
                    .background(
                        GeometryReader { geo in
                            Color.clear.preference(key: PanelContentHeightKey.self, value: geo.size.height)
                        }
                    )
                }
            }
            .scrollIndicators(.never)
            .frame(height: min(max(contentHeight, 60), Self.maxContentHeight))
            .onPreferenceChange(PanelContentHeightKey.self) { contentHeight = $0 }
            // Only the pill slides; swapping content/height animated would fight the window resize and flicker.
            .transaction { $0.animation = nil }
            .overlay {
                if let providerDrag {
                    ProviderReorderList(providers: panelProviders, drag: providerDrag)
                }
            }
            .coordinateSpace(.named(Self.scrollAreaSpace))

            footer
                .transaction { $0.animation = nil }
        }
        .frame(width: 360)
        .background(BrandPalette.windowBackground)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { panelHeight = $0 }
        .background(MenuBarWindowTopAnchor(height: panelHeight))
        .environment(\.appLanguage, store.language)
        .environment(\.locale, store.language.locale)
    }

    // MARK: - Shared metric helpers

    private var overall: UsageSummaryMetrics { store.sidebarOverview }

    /// Shares and headline values use cost when anything is priced, otherwise tokens.
    private var usesCost: Bool { overall.hasWindowCost }

    private func todayValue(_ s: UsageSummaryMetrics) -> Double {
        usesCost ? s.todayCostUSD : Double(s.todayTokens)
    }

    private func dayValue(_ day: DailyChartPoint) -> Double {
        usesCost ? day.costUSD : Double(day.tokens)
    }

    private func windowValue(_ s: UsageSummaryMetrics) -> Double {
        usesCost ? s.windowCostUSD : Double(s.windowTokens)
    }

    private func share(_ value: Double, of total: Double) -> Double {
        total > 0 ? value / total : 0
    }

    private func tokensText(_ count: Int64) -> String {
        "\(UsageFormat.compactTokens(count)) \(store.l10n.tokensUnit)"
    }

    // MARK: - Overview tab

    private var overviewTab: some View {
        let t = store.l10n
        let rows = store.enabledSnapshots.map { ($0, store.sidebarSummary(for: $0)) }
        let active = rows
            .filter { $0.1.todayTokens > 0 || $0.1.todayCostUSD > 0 }
            .sorted { todayValue($0.1) > todayValue($1.1) }
        let idle = rows.filter { $0.1.todayTokens == 0 && $0.1.todayCostUSD == 0 }
        let todayTotal = todayValue(overall)

        return VStack(alignment: .leading, spacing: 12) {
            overviewHeader

            if rows.isEmpty {
                Text(t.panelNoSources)
                    .font(.system(size: 12))
                    .foregroundStyle(BrandPalette.labelMuted)
            }

            if !active.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(t.kpiToday)
                    ForEach(active, id: \.0.id) { snap, s in
                        activeRow(snap, summary: s, fraction: share(todayValue(s), of: todayTotal))
                    }
                }
            }

            if !idle.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    SectionLabel(t.panelIdleToday)
                        .opacity(0.7)
                    ForEach(idle, id: \.0.id) { snap, s in
                        idleRow(snap, summary: s)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var overviewHeader: some View {
        let t = store.l10n
        let s = overall

        return HStack(alignment: .lastTextBaseline) {
            headerStat(
                label: t.totalConsumptionTitle,
                cost: s.todayCostUSD,
                tokens: s.todayTokens,
                alignment: .leading,
                valueFont: .system(size: 26, weight: .semibold, design: .rounded),
                valueColor: BrandPalette.textPrimary
            )
            Spacer(minLength: 12)
            headerStat(
                label: t.metricLast30Days,
                cost: s.windowCostUSD,
                tokens: s.windowTokens,
                alignment: .trailing,
                valueFont: .system(size: 20, weight: .semibold, design: .rounded),
                valueColor: BrandPalette.ink(0.78)
            )
        }
        .padding(12)
        .groupCardStyle()
    }

    /// Label, primary value (cost when priced, otherwise tokens) and, when priced, a muted token line.
    private func headerStat(
        label: String,
        cost: Double,
        tokens: Int64,
        alignment: HorizontalAlignment,
        valueFont: Font,
        valueColor: Color
    ) -> some View {
        VStack(alignment: alignment, spacing: 2) {
            Text(label)
                .font(.system(size: 11.5))
                .foregroundStyle(BrandPalette.labelMuted)
            Text(usesCost ? UsageFormat.cost(cost) : UsageFormat.compactTokens(tokens))
                .font(valueFont.monospacedDigit())
                .foregroundStyle(valueColor)
            if usesCost {
                Text(tokensText(tokens))
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted)
            }
        }
    }

    private func activeRow(_ snap: SourceUsageSnapshot, summary s: UsageSummaryMetrics, fraction: Double) -> some View {
        Button {
            openSource(snap)
        } label: {
            HStack(spacing: 10) {
                UsageRing(fraction: fraction, provider: snap.source.provider)
                VStack(alignment: .leading, spacing: 1) {
                    Text(snap.source.displayName)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(BrandPalette.textPrimary)
                        .lineLimit(1)
                    Text(snap.source.provider.shortName)
                        .font(.system(size: 11.5))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 1) {
                    Text(s.hasTodayCost ? UsageFormat.cost(s.todayCostUSD) : UsageFormat.compactTokens(s.todayTokens))
                        .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(BrandPalette.textPrimary)
                    Text(s.hasTodayCost ? tokensText(s.todayTokens) : "\(Int((fraction * 100).rounded()))%")
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(BrandPalette.labelMuted)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func idleRow(_ snap: SourceUsageSnapshot, summary s: UsageSummaryMetrics) -> some View {
        Button {
            openSource(snap)
        } label: {
            HStack(spacing: 8) {
                ProviderIconView(provider: snap.source.provider, size: 15, muted: true)
                    .frame(width: 18, height: 18)
                Text(snap.source.displayName)
                    .font(.system(size: 12.5))
                    .lineLimit(1)
                Text(snap.source.provider.shortName)
                    .font(.system(size: 11))
                    .foregroundStyle(BrandPalette.ink(0.35))
                Spacer(minLength: 8)
                Text("\(store.l10n.rangeDays(UsageStore.sidebarWindowDays)) \(UsageFormat.compactTokens(s.windowTokens))")
                    .font(.system(size: 11.5).monospacedDigit())
            }
            .foregroundStyle(BrandPalette.ink(0.5))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - All Sources tab

    private var panelProviders: [ProviderKind] {
        store.config.menuBarProviderOrder.filter { !store.snapshots(for: $0).isEmpty }
    }

    private func allSourcesTab(scroll: ScrollViewProxy) -> some View {
        let t = store.l10n
        let providers = panelProviders
        return VStack(alignment: .leading, spacing: 14) {
            if providers.isEmpty {
                Text(t.panelNoSources)
                    .font(.system(size: 12))
                    .foregroundStyle(BrandPalette.labelMuted)
            }
            ForEach(providers) { provider in
                VStack(alignment: .leading, spacing: 8) {
                    Group {
                        if providers.count > 1 {
                            ProviderDragHeader(provider: provider)
                                .help(t.panelReorderHint)
                                .gesture(reorderGesture(for: provider, scroll: scroll))
                        } else {
                            ProviderSectionHeader(provider: provider, title: provider.displayName)
                        }
                    }
                    .padding(.horizontal, 2)
                    ForEach(store.snapshots(for: provider)) { snap in
                        sourceGroupCard(snap)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func reorderGesture(for provider: ProviderKind, scroll: ScrollViewProxy) -> some Gesture {
        DragGesture(minimumDistance: 4, coordinateSpace: .named(Self.scrollAreaSpace))
            .updating($providerDrag) { value, drag, _ in
                drag = ProviderDrag(provider: provider, gesture: value)
            }
            .onEnded { value in
                let drag = ProviderDrag(provider: provider, gesture: value)
                store.moveMenuBarProvider(provider, to: drag.target(in: panelProviders))
                // Once the groups are laid out in their new order, show where this one landed.
                DispatchQueue.main.async { scroll.scrollTo(provider.id, anchor: .top) }
            }
    }

    private func sourceGroupCard(_ snap: SourceUsageSnapshot) -> some View {
        let t = store.l10n
        let s = store.sidebarSummary(for: snap)
        return Button {
            openSource(snap)
        } label: {
            VStack(alignment: .leading, spacing: 7) {
                HStack {
                    Text(snap.source.displayName)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(BrandPalette.labelMuted)
                        .lineLimit(1)
                    Spacer()
                }
                dayRow(t.kpiToday, daysAgo: 0, summary: s)
                dayRow(t.metricYesterday, daysAgo: 1, summary: s)
                usageRow(
                    t.metricLast30Days,
                    fraction: share(windowValue(s), of: windowValue(overall)),
                    cost: s.hasWindowCost ? s.windowCostUSD : nil,
                    tokens: s.windowTokens
                )
                MetricRow(
                    label: t.metricRequests,
                    value: UsageFormat.exactInt(Int64(s.windowRequestCount))
                )
                SourceLimitsSection(store: store, snapshot: snap, embedded: true)
                if let warning = snap.warning {
                    Label(warning.message(language: store.language), systemImage: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            .padding(10)
            .groupCardStyle()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// One day of a source, with the bar showing its share of all sources on that same day.
    @ViewBuilder
    private func dayRow(_ label: String, daysAgo: Int, summary: UsageSummaryMetrics) -> some View {
        if let day = summary.dailyPoint(daysAgo: daysAgo), let total = overall.dailyPoint(daysAgo: daysAgo) {
            usageRow(
                label,
                fraction: share(dayValue(day), of: dayValue(total)),
                cost: day.hasCost ? day.costUSD : nil,
                tokens: day.tokens
            )
        }
    }

    /// Cost with muted tokens when priced (`cost` non-nil), otherwise tokens alone.
    private func usageRow(_ label: String, fraction: Double, cost: Double?, tokens: Int64) -> some View {
        let compactTokens = UsageFormat.compactTokens(tokens)
        return MetricRow(
            label: label,
            fraction: fraction,
            value: cost.map { UsageFormat.cost($0) } ?? compactTokens,
            secondary: cost == nil ? nil : compactTokens
        )
    }

    // MARK: - Footer

    private var footer: some View {
        let t = store.l10n
        return HStack(spacing: 8) {
            if store.isScanning {
                ProgressView().controlSize(.small).scaleEffect(0.7)
                Text(t.panelScanning)
            } else {
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    Text(t.panelUpdated(relative: UsageFormat.relativeTime(store.lastUpdated, language: store.language)))
                }
            }
            Spacer()
            CircleIconButton(systemName: "arrow.clockwise", help: t.refreshButton, isBusy: store.isScanning) {
                Task { await store.refreshAll(userInitiated: true) }
            }
            .disabled(store.isScanning)
            CircleIconButton(systemName: "macwindow", help: t.openDashboardButton) {
                openDashboard()
            }
            Menu {
                Button(t.openDashboardButton) { openDashboard() }
                Button(t.refreshButton) { Task { await store.refreshAll(userInitiated: true) } }
                    .disabled(store.isScanning)
                Button(t.sidebarSettings) {
                    store.selectedNav = .settings
                    openDashboard()
                }
                Divider()
                Button(t.quitButton) { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(BrandPalette.ink(0.78))
                    .frame(width: 28, height: 28)
                    .background(BrandPalette.ink(0.08), in: Circle())
                    .contentShape(Circle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help(t.moreMenu)
        }
        .font(.system(size: 12))
        .foregroundStyle(BrandPalette.labelMuted)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(BrandPalette.ink(0.03))
        .overlay(alignment: .top) {
            Rectangle().fill(BrandPalette.ink(0.08)).frame(height: 1)
        }
    }

    private func openSource(_ snap: SourceUsageSnapshot) {
        store.selectedNav = .source(snap.source.id)
        openDashboard()
    }

    private func openDashboard() {
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }
}

/// MenuBarExtra grows its window when the content gets taller but never shrinks it, so switching back
/// to a shorter tab leaves the content centered in an oversized window (a blank strip under the menu
/// bar). This sets the window height to the panel's measured height, keeping the top edge in place.
private struct MenuBarWindowTopAnchor: NSViewRepresentable {
    /// Measured height of the whole panel (the hosting view's fittingSize is always zero here).
    let height: CGFloat

    final class Coordinator {
        var targetHeight: CGFloat = 0
        var observer: NSObjectProtocol?

        deinit {
            if let observer { NotificationCenter.default.removeObserver(observer) }
        }

        func refit(_ window: NSWindow?) {
            guard let window, targetHeight > 0 else { return }
            if observer == nil {
                // SwiftUI may resize the window again after us; re-apply the panel height when it does.
                observer = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResizeNotification,
                    object: window,
                    queue: .main
                ) { [weak self] note in self?.refit(note.object as? NSWindow) }
            }
            var frame = window.frame
            guard abs(frame.height - targetHeight) > 0.5 else { return }
            let top = frame.maxY
            frame.size.height = targetHeight
            frame.origin.y = top - targetHeight
            window.setFrame(frame, display: true, animate: false)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ nsView: NSView, context: Context) {
        let coordinator = context.coordinator
        coordinator.targetHeight = height
        // Resize in the same update so the content never renders centered in the old, taller window.
        if let window = nsView.window {
            coordinator.refit(window)
        } else {
            DispatchQueue.main.async { coordinator.refit(nsView.window) }
        }
    }
}

private struct PanelContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}
