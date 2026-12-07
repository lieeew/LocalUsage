import Foundation
import Testing
@testable import LocalUsageCore

@Suite("CalendarMonth")
struct CalendarMonthTests {
    private let calendar: Calendar = {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        cal.firstWeekday = 2 // Monday
        return cal
    }()

    private func record(_ key: String, tokens: Int64, cost: Double?) -> DailyUsageRecord {
        var rec = DailyUsageRecord(date: key)
        rec.record(model: "m", tokens: TokenUsage(input: tokens), cost: cost)
        return rec
    }

    @Test("Lays out the month from the first weekday and totals its days")
    func laysOutAndTotals() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 19))!
        let daily = [
            "2026-11-30": record("2026-11-30", tokens: 999, cost: 9),
            "2026-12-01": record("2026-12-01", tokens: 100, cost: 1),
            "2026-12-07": record("2026-12-07", tokens: 300, cost: 0.5)
        ]
        let month = CalendarMonth.build(monthContaining: now, dailyByDate: daily, now: now, calendar: calendar)

        #expect(month.days.count == 31)
        #expect(month.leadingBlanks == 1) // Dec 1 2026 is a Tuesday
        #expect(month.days.first?.dayKey == "2026-12-01")
        #expect(month.totalTokens == 400)
        #expect(month.totalCostUSD == 1.5)
        #expect(month.hasCost)
        #expect(month.activeDays == 2)
        #expect(month.maxTokens == 300)
        #expect(month.maxCostUSD == 1)
        #expect(month.isCurrentMonth)
        #expect(month.days[6].isToday)
        #expect(!month.days[6].isFuture)
        #expect(month.days[7].isFuture)
    }

    @Test("Past months are not current and have no future days")
    func pastMonth() {
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 7))!
        let feb = calendar.date(from: DateComponents(year: 2026, month: 2, day: 15))!
        let month = CalendarMonth.build(monthContaining: feb, dailyByDate: [:], now: now, calendar: calendar)

        #expect(month.days.count == 28)
        #expect(month.leadingBlanks == 6) // Feb 1 2026 is a Sunday
        #expect(!month.isCurrentMonth)
        #expect(!month.hasCost)
        #expect(month.activeDays == 0)
        #expect(!month.days.contains { $0.isFuture || $0.isToday })
    }
}
