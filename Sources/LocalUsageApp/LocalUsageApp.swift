import AppKit
import SwiftUI

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct LocalUsageApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @State private var store = UsageStore()

    var body: some Scene {
        Window("LocalUsage", id: "dashboard") {
            DashboardWindowView(store: store)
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
    }
}
