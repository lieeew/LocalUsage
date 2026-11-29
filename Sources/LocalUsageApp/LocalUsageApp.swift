import AppKit
import SwiftUI

@MainActor
final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    weak var store: UsageStore?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar when the extra is enabled.
        !(store?.config.showMenuBarExtra ?? false)
    }
}

@main
struct LocalUsageApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @State private var store = UsageStore()

    var body: some Scene {
        Window("LocalUsage", id: "dashboard") {
            DashboardWindowView(store: store)
                .onAppear { appDelegate.store = store }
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
                .onAppear { appDelegate.store = store }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "chart.bar.xaxis")
                Text(store.menuBarTitle)
                    .monospacedDigit()
            }
        }
        .menuBarExtraStyle(.window)
    }
}
