import AppKit
import Foundation
import UserNotifications
import LocalUsageCore

/// Posts the daily usage report as a local notification at the configured time of day
/// (18:00 by default) and routes notification clicks to the in-app report.
///
/// The notification body is computed from live data at delivery time, so instead of a
/// pre-scheduled calendar trigger it uses an in-process timer plus a catch-up check on
/// launch, wake and settings changes. Each local day is delivered at most once.
@MainActor
final class DailyReportScheduler: NSObject, UNUserNotificationCenterDelegate {
    private static let lastSentDayKey = "dailyReport.lastSentDayKey"
    nonisolated private static let categoryIdentifier = "localusage.dailyReport"

    weak var store: UsageStore? {
        didSet { reschedule() }
    }
    /// Opens the dashboard window; captured from a SwiftUI view's `openWindow` environment.
    var openDashboard: (() -> Void)?

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var isDelivering = false
    private var pendingOpenReport = false

    /// UNUserNotificationCenter traps when the process has no bundle (e.g. `swift run`).
    private var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    func start() {
        guard isAvailable else { return }
        UNUserNotificationCenter.current().delegate = self
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
    }

    /// Re-arms the timer for the next delivery time and catches up on a missed delivery today.
    func reschedule(now: Date = Date()) {
        timer?.invalidate()
        timer = nil
        guard isAvailable, let store, store.config.dailyReportEnabled else { return }
        requestAuthorizationIfNeeded()

        let calendar = Calendar.current
        let minutes = store.config.dailyReportMinutes
        let todayFire = calendar.date(
            bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now
        ) ?? now
        let todayKey = DateUtils.localDayKey(from: now, calendar: calendar)

        if now >= todayFire, UserDefaults.standard.string(forKey: Self.lastSentDayKey) != todayKey {
            Task { await deliver(force: false) }
        }

        let nextFire = now < todayFire ? todayFire : (calendar.date(byAdding: .day, value: 1, to: todayFire) ?? todayFire)
        let timer = Timer(fire: nextFire, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Builds today's report from freshly scanned data and posts it.
    /// `force` (the Settings "Send Now" button) bypasses the once-per-day and empty-day checks.
    func deliver(force: Bool) async {
        guard isAvailable, let store, !isDelivering else { return }
        isDelivering = true
        defer { isDelivering = false }

        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var status = settings.authorizationStatus
        if status == .notDetermined {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            status = granted ? .authorized : .denied
        }
        guard status == .authorized || status == .provisional else {
            if force { store.statusNotice = .notificationsDenied }
            return
        }

        let report = await store.refreshedDailyReport()
        if !force {
            guard UserDefaults.standard.string(forKey: Self.lastSentDayKey) != report.dateKey else { return }
            // Nothing to report yet: leave the day unmarked so a later wake/launch can still deliver.
            guard !report.isEmpty else { return }
        }

        let t = store.l10n
        let content = UNMutableNotificationContent()
        content.title = t.reportNotificationTitle(report)
        content.body = t.reportNotificationBody(report)
        content.sound = .default
        content.threadIdentifier = Self.categoryIdentifier
        content.categoryIdentifier = Self.categoryIdentifier

        let request = UNNotificationRequest(
            identifier: "\(Self.categoryIdentifier).\(report.dateKey)",
            content: content,
            trigger: nil
        )
        do {
            try await center.add(request)
            UserDefaults.standard.set(report.dateKey, forKey: Self.lastSentDayKey)
            if force { store.statusNotice = .dailyReportSent }
        } catch {
            if force { store.statusNotice = .notificationsDenied }
        }
    }

    /// Opens the dashboard on the report page; deferred until the store is attached on cold launch.
    func openReport() {
        guard let store else {
            pendingOpenReport = true
            return
        }
        pendingOpenReport = false
        store.showDailyReport()
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.identifier?.rawValue.hasPrefix("dashboard") == true }) {
            window.makeKeyAndOrderFront(nil)
        } else {
            openDashboard?()
        }
    }

    func attach(store: UsageStore) {
        guard self.store !== store else { return }
        store.dailyReportScheduler = self
        self.store = store
        if pendingOpenReport { openReport() }
    }

    private func requestAuthorizationIfNeeded() {
        Task {
            let center = UNUserNotificationCenter.current()
            guard await center.notificationSettings().authorizationStatus == .notDetermined else { return }
            _ = try? await center.requestAuthorization(options: [.alert, .sound])
        }
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        guard response.notification.request.content.categoryIdentifier == Self.categoryIdentifier else { return }
        await MainActor.run { self.openReport() }
    }
}
