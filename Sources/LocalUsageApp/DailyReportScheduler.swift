import AppKit
import Foundation
import SwiftUI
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

    private let store: UsageStore
    /// Opens (or focuses) the dashboard window; captured from a SwiftUI view's `openWindow` environment.
    var openDashboard: (() -> Void)?

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var isDelivering = false

    /// UNUserNotificationCenter traps when the process has no bundle (e.g. `swift run`).
    private var isAvailable: Bool {
        Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app"
    }

    init(store: UsageStore) {
        self.store = store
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
        observeSchedule()
    }

    /// Re-arms whenever `store.config` changes (toggle, delivery time). Observation tracks the whole
    /// config, so unrelated edits re-arm too; that is harmless because re-arming is idempotent.
    private func observeSchedule() {
        withObservationTracking {
            reschedule()
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeSchedule() }
        }
    }

    /// Re-arms the timer for the next delivery time and catches up on a missed delivery today.
    private func reschedule(now: Date = Date()) {
        timer?.invalidate()
        timer = nil
        // Reading `store.config` here is what `observeSchedule` tracks.
        let config = store.config
        guard config.dailyReportEnabled else { return }

        let calendar = Calendar.current
        let minutes = config.dailyReportMinutes
        let todayFire = calendar.date(
            bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now
        ) ?? now

        if now >= todayFire {
            Task { await deliverIfDue() }
        } else {
            Task { _ = await ensureAuthorized() }
        }

        let nextFire = now < todayFire ? todayFire : (calendar.date(byAdding: .day, value: 1, to: todayFire) ?? todayFire)
        let timer = Timer(fire: nextFire, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in self?.reschedule() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Scheduled delivery: at most once per local day, skipped (not marked) while today is still empty.
    private func deliverIfDue() async {
        let todayKey = DateUtils.localDayKey(from: Date())
        guard !isDelivering, UserDefaults.standard.string(forKey: Self.lastSentDayKey) != todayKey else { return }
        isDelivering = true
        defer { isDelivering = false }
        guard await ensureAuthorized() else { return }
        let report = await store.refreshedDailyReport()
        guard !report.isEmpty else { return }
        try? await post(report)
    }

    /// Settings "Send Now": always posts today's report and reports the outcome.
    func sendNow() async {
        guard isAvailable else { return }
        guard await ensureAuthorized() else {
            store.statusNotice = .notificationsDenied
            return
        }
        do {
            try await post(await store.refreshedDailyReport())
            store.statusNotice = .dailyReportSent
        } catch {
            store.statusNotice = .notificationsDenied
        }
    }

    /// Requests permission on first use; true when alerts may be posted.
    private func ensureAuthorized() async -> Bool {
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
        default:
            return false
        }
    }

    private func post(_ report: DailyReport) async throws {
        let t = store.l10n
        let content = UNMutableNotificationContent()
        content.title = t.reportNotificationTitle(report)
        content.body = t.reportNotificationBody(report)
        content.sound = .default
        content.threadIdentifier = Self.categoryIdentifier
        content.categoryIdentifier = Self.categoryIdentifier

        try await UNUserNotificationCenter.current().add(UNNotificationRequest(
            identifier: "\(Self.categoryIdentifier).\(report.dateKey)",
            content: content,
            trigger: nil
        ))
        UserDefaults.standard.set(report.dateKey, forKey: Self.lastSentDayKey)
    }

    /// Shows the report page in the dashboard window.
    func openReport() {
        store.showDailyReport()
        NSApp.activate(ignoringOtherApps: true)
        openDashboard?()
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

private struct DailyReportSchedulerKey: EnvironmentKey {
    static let defaultValue: DailyReportScheduler? = nil
}

extension EnvironmentValues {
    var dailyReportScheduler: DailyReportScheduler? {
        get { self[DailyReportSchedulerKey.self] }
        set { self[DailyReportSchedulerKey.self] = newValue }
    }
}
