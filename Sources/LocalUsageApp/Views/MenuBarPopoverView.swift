import SwiftUI
import LocalUsageCore

struct MenuBarPopoverView: View {
    @Bindable var store: UsageStore
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            topHeader
            Divider().overlay(Color.white.opacity(0.08))

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 12) {
                    // Combined All-Accounts Hero Card (2x2 + 31-day bar/curve)
                    AccountCardView(
                        title: "All Usage",
                        subtitle: "\(store.enabledSnapshots.count) 个本地数据源 · 零网络",
                        provider: nil,
                        accuracyBadge: "31天总览",
                        summary: store.overviewSummary(days: 31),
                        accentColor: BrandPalette.overviewTeal,
                        compact: true,
                        onSelect: {
                            store.selectedNav = .overview
                            openDashboardWindow()
                        }
                    )

                    providerSection(.claude, title: "Claude")
                    providerSection(.antigravity, title: "Antigravity (AGY)")
                    providerSection(.cursor, title: "Cursor")
                }
                .padding(12)
            }
            .frame(maxHeight: 520)

            Divider().overlay(Color.white.opacity(0.08))
            footerBar
        }
        .frame(width: 390)
        .background(Color(red: 0.08, green: 0.078, blue: 0.075))
        .preferredColorScheme(.dark)
    }

    private var topHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.path.ecg")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(BrandPalette.overviewTeal)
            Text("LocalUsage")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
            Spacer()

            Button {
                Task { await store.refreshAll() }
            } label: {
                if store.isScanning {
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(0.75)
                } else {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Color.white.opacity(0.8))
                }
            }
            .buttonStyle(.plain)
            .frame(width: 24, height: 24)
            .help("立即重新扫描本地数据")

            Button {
                openDashboardWindow()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "macwindow")
                    Text("仪表盘")
                }
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(BrandPalette.overviewTeal.opacity(0.28), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func providerSection(_ provider: ProviderKind, title: String) -> some View {
        let items = store.snapshots(for: provider)
        if !items.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(title.uppercased())
                        .font(.system(size: 10, weight: .bold))
                        .tracking(0.8)
                        .foregroundStyle(BrandPalette.labelMuted)
                    Spacer()
                    if items.count > 1 {
                        let combined = UsageAggregator.summarize(
                            dailyByDate: UsageAggregator.mergeDaily(snapshots: items),
                            windowDays: 31
                        )
                        Text("合计 \(combined.hasWindowCost ? UsageFormat.cost(combined.windowCostUSD) : UsageFormat.compactTokens(combined.windowTokens))")
                            .font(.system(size: 10, weight: .medium).monospacedDigit())
                            .foregroundStyle(BrandPalette.color(for: provider))
                    }
                }
                .padding(.horizontal, 2)

                ForEach(Array(items.enumerated()), id: \.element.id) { idx, snap in
                    let accent = accentFor(provider: provider, index: idx)
                    AccountCardView(
                        title: snap.source.displayName,
                        subtitle: abbreviatePath(snap.source.path),
                        provider: provider,
                        accuracyBadge: snap.accuracy.badgeLabel,
                        summary: store.summary(for: snap, days: 31),
                        accentColor: accent,
                        compact: true,
                        onSelect: {
                            store.selectedNav = .source(snap.source.id)
                            openDashboardWindow()
                        }
                    )
                }
            }
        }
    }

    private var footerBar: some View {
        HStack(spacing: 10) {
            Text("更新：\(UsageFormat.relativeTime(store.lastUpdated))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(BrandPalette.labelMuted)
            if store.lastTotalDurationMs > 0 {
                Text("(\(store.lastTotalDurationMs)ms)")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted.opacity(0.7))
            }
            Spacer()

            Button {
                store.selectedNav = .settings
                openDashboardWindow()
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.75))
            }
            .buttonStyle(.plain)
            .help("账号与目录设置")

            Button {
                NSApplication.shared.terminate(nil)
            } label: {
                Text("退出")
                    .font(.system(size: 11))
                    .foregroundStyle(Color.white.opacity(0.65))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func openDashboardWindow() {
        NSApp.setActivationPolicy(.regular)
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }

    private func accentFor(provider: ProviderKind, index: Int) -> Color {
        switch provider {
        case .claude: return index % 2 == 0 ? BrandPalette.claudeAccent : BrandPalette.claudeSecondary
        case .antigravity: return index % 2 == 0 ? BrandPalette.agyAccent : BrandPalette.agySecondary
        case .cursor: return BrandPalette.cursorAccent
        }
    }

    private func abbreviatePath(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path.hasPrefix(home) {
            return "~" + path.dropFirst(home.count)
        }
        return path
    }
}
