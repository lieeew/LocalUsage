import AppKit
import SwiftUI

final class AppLifecycleDelegate: NSObject, NSApplicationDelegate {
    private var windowCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Keep the app lightweight in the menu bar when no standard window is visible.
        windowCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: nil,
            queue: .main
        ) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                let hasVisibleDashboard = NSApp.windows.contains { win in
                    win.isVisible && win.canBecomeMain && win.level == .normal
                }
                if !hasVisibleDashboard {
                    NSApp.setActivationPolicy(.accessory)
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // Keep running in the menu bar after closing the Dashboard window.
        false
    }
}

@main
struct LocalUsageApp: App {
    @NSApplicationDelegateAdaptor(AppLifecycleDelegate.self) private var appDelegate
    @State private var store = UsageStore()

    var body: some Scene {
        MenuBarExtra {
            MenuBarPopoverView(store: store)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "waveform.path.ecg")
                if !store.menuBarTitle.isEmpty {
                    Text(store.menuBarTitle)
                        .monospacedDigit()
                }
            }
        }
        .menuBarExtraStyle(.window)

        Window("LocalUsage", id: "dashboard") {
            DashboardWindowView(store: store)
        }
        .defaultSize(width: 1020, height: 700)
        .windowStyle(.titleBar)
    }
}
