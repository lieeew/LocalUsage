import Foundation

/// One month of merged daily usage laid out for a calendar grid.
public struct CalendarMonth: Hashable, Sendable {
    public struct Day: Identifiable, Hashable, Sendable {
        public var id: String { dayKey }
        public let dayKey: String
        public let dayOfMonth: Int
        public let record: DailyUsageRecord?
        public let isToday: Bool
        public let isFuture: Bool

        public var tokens: Int64 { record?.tokens.total ?? 0 }
        public var costUSD: Double { record?.costUSD ?? 0 }
        public var isActive: Bool { tokens > 0 || (record?.requestCount ?? 0) > 0 }
    }

    /// First day of the month (local midnight).
    public let monthStart: Date
    /// Empty cells before day 1 so the grid starts on `calendar.firstWeekday`.
    public let leadingBlanks: Int
    public let days: [Day]

    public let totalTokens: Int64
    public let totalCostUSD: Double
    public let hasCost: Bool
    public let activeDays: Int
    public let maxTokens: Int64
    public let maxCostUSD: Double
    /// Whether the month contains today (the next month is then still in the future).
    public let isCurrentMonth: Bool

    public static func build(
        monthContaining date: Date,
        dailyByDate: [String: DailyUsageRecord],
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> CalendarMonth {
        let comps = calendar.dateComponents([.year, .month], from: date)
        let monthStart = calendar.date(from: comps) ?? calendar.startOfDay(for: date)
        let dayCount = calendar.range(of: .day, in: .month, for: monthStart)?.count ?? 0
        let weekday = calendar.component(.weekday, from: monthStart)
        let todayKey = DateUtils.localDayKey(from: now, calendar: calendar)

        let days: [Day] = (0..<dayCount).compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: offset, to: monthStart) else { return nil }
            let key = DateUtils.localDayKey(from: day, calendar: calendar)
            return Day(
                dayKey: key,
                dayOfMonth: offset + 1,
                record: dailyByDate[key],
                isToday: key == todayKey,
                isFuture: key > todayKey
            )
        }

        return CalendarMonth(
            monthStart: monthStart,
            leadingBlanks: (weekday - calendar.firstWeekday + 7) % 7,
            days: days,
            totalTokens: days.reduce(0) { $0 + $1.tokens },
            totalCostUSD: days.reduce(0) { $0 + $1.costUSD },
            hasCost: days.contains { $0.record?.hasCost ?? false },
            activeDays: days.filter(\.isActive).count,
            maxTokens: days.map(\.tokens).max() ?? 0,
            maxCostUSD: days.map(\.costUSD).max() ?? 0,
            isCurrentMonth: days.contains(where: \.isToday)
        )
    }
}
