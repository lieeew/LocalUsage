import AppKit
import SwiftUI

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var store: UsageStore?
    let reportScheduler = DailyReportScheduler()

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
        !(store?.config.showMenuBarExtra ?? false)
    }

    func attach(_ store: UsageStore, openWindow: OpenWindowAction) {
        self.store = store
        reportScheduler.openDashboard = { openWindow(id: "dashboard") }
        reportScheduler.attach(store: store)
    }
}

/// Hands the scene's `openWindow` action and the store to the app delegate once a view appears.
private struct AppDelegateBridge: ViewModifier {
    let delegate: AppLifecycleDelegate
    let store: UsageStore
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content.onAppear { delegate.attach(store, openWindow: openWindow) }
    }
}

@main
struct LocalUsageApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @State private var store = UsageStore()

    var body: some Scene {
        Window("LocalUsage", id: "dashboard") {
            DashboardWindowView(store: store)
                .modifier(AppDelegateBridge(delegate: appDelegate, store: store))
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
                .modifier(AppDelegateBridge(delegate: appDelegate, store: store))
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "chart.bar.xaxis")
                Text(store.menuBarTitle)
                    .monospacedDigit()
            }
            .modifier(AppDelegateBridge(delegate: appDelegate, store: store))
        }
        .menuBarExtraStyle(.window)
    }
}
