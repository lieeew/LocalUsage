import Foundation

/// Memoizes the local day key of the most recently seen day, so aggregating time-ordered
/// events only pays for calendar math once per day instead of once per event.
public struct DayKeyCache {
    private let calendar: Calendar
    private var dayStart: Date = .distantFuture
    private var nextDayStart: Date = .distantPast
    private var key: String = ""

    public init(calendar: Calendar = .current) {
        self.calendar = calendar
    }

    public mutating func key(for date: Date) -> String {
        if date >= dayStart && date < nextDayStart {
            return key
        }
        let start = calendar.startOfDay(for: date)
        guard let next = calendar.date(byAdding: .day, value: 1, to: start) else {
            return DateUtils.localDayKey(from: date, calendar: calendar)
        }
        dayStart = start
        nextDayStart = next
        key = DateUtils.localDayKey(from: start, calendar: calendar)
        return key
    }
}

public enum DateUtils {
    private static let calendarLock = NSLock()

    public static func localDayKey(from date: Date, calendar: Calendar = .current) -> String {
        let comps = calendar.dateComponents([.year, .month, .day], from: date)
        guard let y = comps.year, let m = comps.month, let d = comps.day else {
            return "1970-01-01"
        }
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    public static func date(fromDayKey key: String, calendar: Calendar = .current) -> Date? {
        let parts = key.split(separator: "-")
        guard parts.count == 3,
              let y = Int(parts[0]),
              let m = Int(parts[1]),
              let d = Int(parts[2])
        else { return nil }
        var comps = DateComponents()
        comps.year = y
        comps.month = m
        comps.day = d
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        return calendar.date(from: comps)
    }

    /// Returns an ordered array of consecutive local day keys ending on `endDate` (inclusive),
    /// with total length `days` (e.g., 30 returns [today-29d, ..., today]).
    public static func trailingDayKeys(days: Int, endingOn endDate: Date = Date(), calendar: Calendar = .current) -> [String] {
        guard days > 0 else { return [] }
        let startOfEnd = calendar.startOfDay(for: endDate)
        return (0..<days).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: startOfEnd).map { localDayKey(from: $0, calendar: calendar) }
        }
    }

    public static func startOfLocalDay(daysAgo: Int, from now: Date = Date(), calendar: Calendar = .current) -> Date {
        let startOfToday = calendar.startOfDay(for: now)
        return calendar.date(byAdding: .day, value: -max(0, daysAgo), to: startOfToday) ?? startOfToday
    }

    /// Maps a continuous date sampled from a chart X-axis to a valid day key in `orderedDayKeys`.
    /// Clamps boundary samples (such as the exact right edge of the last day rounding to next day's 00:00)
    /// to prevent hover flicker near plot edges.
    public static func resolveChartDayKey(
        for date: Date,
        orderedDayKeys: [String],
        calendar: Calendar = .current
    ) -> String? {
        guard let firstKey = orderedDayKeys.first, let lastKey = orderedDayKeys.last else {
            return nil
        }
        let key = localDayKey(from: date, calendar: calendar)
        if orderedDayKeys.contains(key) {
            return key
        }
        if key < firstKey {
            return firstKey
        }
        if key > lastKey {
            return lastKey
        }
        return nil
    }

    public static func parseISOTimestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        calendarLock.lock()
        defer { calendarLock.unlock() }
        if let date = isoWithFractional.date(from: trimmed) {
            return date
        }
        if let date = isoStandard.date(from: trimmed) {
            return date
        }
        return nil
    }

    private static let isoWithFractional: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let isoStandard: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime]
        return f
    }()

    static func elapsedMs(since start: Date) -> Int {
        Int(Date().timeIntervalSince(start) * 1000.0)
    }

    public static func expandTilde(_ path: String) -> String {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        if trimmed == "~" {
            return FileManager.default.homeDirectoryForCurrentUser.path
        }
        if trimmed.hasPrefix("~/") {
            let suffix = String(trimmed.dropFirst(2))
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(suffix).path
        }
        return trimmed
    }

    public static func shortMonthDay(fromDayKey key: String) -> String {
        let parts = key.split(separator: "-")
        guard parts.count == 3, let m = Int(parts[1]), let d = Int(parts[2]) else { return key }
        return "\(m)/\(d)"
    }
}
