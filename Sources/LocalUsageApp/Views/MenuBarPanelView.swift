import AppKit
import SwiftUI
import LocalUsageCore

/// Compact popover shown from the menu bar: today's overview plus one line per enabled source.
struct MenuBarPanelView: View {
    let store: UsageStore

    @Environment(\.openWindow) private var openWindow

    var body: some View {
        let t = store.l10n
        VStack(alignment: .leading, spacing: 12) {
            AccountCardView(
                title: t.totalConsumptionTitle,
                subtitle: nil,
                provider: nil,
                accuracyBadge: nil,
                summary: store.sidebarOverview,
                accentColor: BrandPalette.overviewTeal,
                compact: true
            )

            if !store.enabledSnapshots.isEmpty {
                VStack(spacing: 6) {
                    ForEach(store.enabledSnapshots) { snap in
                        sourceRow(snap)
                    }
                }
                .padding(.horizontal, 4)
            }

            Divider().overlay(BrandPalette.ink(0.08))

            HStack(spacing: 8) {
                Button {
                    openDashboard()
                } label: {
                    Label(t.openDashboardButton, systemImage: "macwindow")
                }

                Button {
                    Task { await store.refreshAll() }
                } label: {
                    if store.isScanning {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                }
                .help(t.refreshButton)
                .disabled(store.isScanning)

                Spacer()

                Button(t.quitButton) {
                    NSApp.terminate(nil)
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
        }
        .padding(12)
        .frame(width: 340)
        .background(BrandPalette.windowBackground)
        .environment(\.appLanguage, store.language)
        .environment(\.locale, store.language.locale)
    }

    private func sourceRow(_ snap: SourceUsageSnapshot) -> some View {
        let s = store.sidebarSummary(for: snap)
        let accent = BrandPalette.color(for: snap.source.provider)
        return Button {
            store.selectedNav = .source(snap.source.id)
            openDashboard()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: BrandPalette.symbol(for: snap.source.provider))
                    .foregroundStyle(accent)
                    .frame(width: 16)
                Text(snap.source.displayName)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(BrandPalette.textPrimary)
                    .lineLimit(1)
                Spacer()
                Text(s.hasTodayCost ? UsageFormat.cost(s.todayCostUSD) : UsageFormat.compactTokens(s.todayTokens))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(accent)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func openDashboard() {
        openWindow(id: "dashboard")
        NSApp.activate(ignoringOtherApps: true)
    }
}
