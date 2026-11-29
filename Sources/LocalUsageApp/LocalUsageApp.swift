import AppKit
import SwiftUI

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    /// Created with the delegate so it exists before launch completes (e.g. when a notification click launches the app).
    let store: UsageStore
    let reportScheduler: DailyReportScheduler

    override init() {
        store = UsageStore()
        reportScheduler = DailyReportScheduler(store: store)
        super.init()
    }

    func applicationWillFinishLaunching(_ notification: Notification) {
        // Must be set before launch completes so a click on a notification that launched the app is delivered.
        reportScheduler.start()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar when the extra is enabled.
        !store.config.showMenuBarExtra
    }
}

/// Hands the scene's `openWindow` action to the report scheduler once a view appears.
private struct DashboardOpenerBridge: ViewModifier {
    let scheduler: DailyReportScheduler
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { scheduler.openDashboard = { openWindow(id: "dashboard") } }
    }
}

@main
struct LocalUsageApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate

    private var store: UsageStore { appDelegate.store }

    var body: some Scene {
        Window("LocalUsage", id: "dashboard") {
            DashboardWindowView(store: store)
                .environment(\.dailyReportScheduler, appDelegate.reportScheduler)
                .modifier(DashboardOpenerBridge(scheduler: appDelegate.reportScheduler))
        }
        .defaultSize(width: 1020, height: 700)
        .windowStyle(.titleBar)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button(store.l10n.sidebarSettings) {
                    store.selectedNav = .settings
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }

        MenuBarExtra(isInserted: Binding(
            get: { store.config.showMenuBarExtra },
            set: { newValue in
                guard store.config.showMenuBarExtra != newValue else { return }
                store.config.showMenuBarExtra = newValue
                store.saveConfigOnly()
            }
        )) {
            MenuBarPanelView(store: store)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "chart.bar.xaxis")
                Text(store.menuBarTitle)
                    .monospacedDigit()
            }
            // The label is always rendered, so this works even while the dashboard window is closed.
            .modifier(DashboardOpenerBridge(scheduler: appDelegate.reportScheduler))
        }
        .menuBarExtraStyle(.window)
    }
}
