import SwiftUI
import LocalUsageCore

/// Month calendar heatmap of merged usage; clicking a day shows that day's totals and models.
struct UsageCalendarView: View {
    @Bindable var store: UsageStore

    @State private var displayedMonth = Date()
    @State private var selectedDayKey: String? = DateUtils.localDayKey(from: Date())

    private var t: L10n { store.l10n }
    private let columns = Array(repeating: GridItem(.flexible(), spacing: 6), count: 7)

    var body: some View {
        let month = CalendarMonth.build(monthContaining: displayedMonth, dailyByDate: store.mergedDaily)
        let usesCost = store.chartMetric == .cost && month.hasCost

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header(month)
                monthSummary(month, usesCost: usesCost)
                grid(month, usesCost: usesCost)
                dayDetail(month.days.first { $0.dayKey == selectedDayKey })
            }
            .padding(22)
        }
    }

    // MARK: - Header

    private func header(_ month: CalendarMonth) -> some View {
        HStack(spacing: 12) {
            Text(t.calendarTitle)
                .font(.system(size: 20, weight: .bold))
                .foregroundStyle(BrandPalette.textPrimary)

            Spacer()

            PillSegmentedControl(
                selection: $store.chartMetric,
                options: ChartMetric.allCases.map { ($0, $0.label(in: store.language)) },
                fontSize: 12
            )
            .frame(width: 170)

            HStack(spacing: 6) {
                CircleIconButton(systemName: "chevron.left", help: t.calendarPreviousMonth, size: 28) { shiftMonth(-1) }
                Text(CalendarSheet.format(month.monthStart, "yMMMM", store.language))
                    .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(BrandPalette.textPrimary)
                    .frame(minWidth: 110)
                CircleIconButton(systemName: "chevron.right", help: t.calendarNextMonth, size: 28) { shiftMonth(1) }
                    .disabled(month.isCurrentMonth)
                    .opacity(month.isCurrentMonth ? 0.4 : 1)
            }

            Button(t.calendarToday) {
                displayedMonth = Date()
                selectedDayKey = DateUtils.localDayKey(from: Date())
            }
            .controlSize(.small)
        }
    }

    private func shiftMonth(_ delta: Int) {
        guard let next = Calendar.current.date(byAdding: .month, value: delta, to: displayedMonth) else { return }
        displayedMonth = next
        selectedDayKey = nil
    }

    // MARK: - Summary

    private func monthSummary(_ month: CalendarMonth, usesCost: Bool) -> some View {
        let peak = month.days.max { value($0, usesCost) < value($1, usesCost) }
        return HStack(spacing: 14) {
            summaryBox(t.calendarMonthTotal, usesCost ? UsageFormat.cost(month.totalCostUSD) : UsageFormat.compactTokens(month.totalTokens))
            summaryBox(t.calendarActiveDays, "\(month.activeDays)")
            summaryBox(
                t.calendarPeakDay,
                peak.map { $0.isActive ? "\(DateUtils.shortMonthDay(fromDayKey: $0.dayKey)) · \(formatted($0, usesCost))" : "—" } ?? "—"
            )
        }
    }

    private func summaryBox(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 10.5))
                .foregroundStyle(BrandPalette.labelMuted)
            Text(value)
                .font(.system(size: 16, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(BrandPalette.textPrimary)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .cardStyle(cornerRadius: 12)
    }

    // MARK: - Grid

    private func grid(_ month: CalendarMonth, usesCost: Bool) -> some View {
        let maxValue = usesCost ? month.maxCostUSD : Double(month.maxTokens)
        return VStack(spacing: 8) {
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(Array(weekdaySymbols.enumerated()), id: \.offset) { _, symbol in
                    Text(symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
            }
            LazyVGrid(columns: columns, spacing: 6) {
                ForEach(0..<month.leadingBlanks, id: \.self) { _ in Color.clear.frame(height: 64) }
                ForEach(month.days) { day in
                    dayCell(day, usesCost: usesCost, maxValue: maxValue)
                }
            }
        }
        .padding(16)
        .cardStyle(cornerRadius: 14)
    }

    private func dayCell(_ day: CalendarMonth.Day, usesCost: Bool, maxValue: Double) -> some View {
        let fraction = maxValue > 0 ? value(day, usesCost) / maxValue : 0
        let isSelected = day.dayKey == selectedDayKey
        let fill = day.isActive ? BrandPalette.overviewTeal.opacity(0.15 + 0.75 * fraction) : BrandPalette.ink(0.04)
        let strong = fraction > 0.55

        return Button {
            selectedDayKey = day.dayKey
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(day.dayOfMonth)")
                    .font(.system(size: 12, weight: day.isToday ? .bold : .medium).monospacedDigit())
                    .foregroundStyle(strong ? Color.white : (day.isToday ? BrandPalette.overviewTeal : BrandPalette.textPrimary))
                Spacer(minLength: 0)
                if day.isActive {
                    Text(formatted(day, usesCost))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(strong ? Color.white : BrandPalette.textPrimary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
            }
            .padding(7)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: 64, alignment: .leading)
            .background(fill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isSelected ? BrandPalette.textPrimary : (day.isToday ? BrandPalette.overviewTeal : .clear),
                        lineWidth: isSelected ? 2 : 1.5
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(.plain)
        .disabled(day.isFuture)
        .opacity(day.isFuture ? 0.4 : 1)
    }

    /// Very short weekday names in the app language, starting at the system first weekday
    /// (the same one `CalendarMonth` lays the grid out with).
    private var weekdaySymbols: [String] {
        let formatter = DateFormatter()
        formatter.locale = store.language.locale
        let symbols = formatter.veryShortStandaloneWeekdaySymbols ?? []
        let first = Calendar.current.firstWeekday - 1
        guard symbols.indices.contains(first) else { return symbols }
        return Array(symbols[first...] + symbols[..<first])
    }

    // MARK: - Day Detail

    @ViewBuilder
    private func dayDetail(_ day: CalendarMonth.Day?) -> some View {
        if let day {
            VStack(alignment: .leading, spacing: 14) {
                Text(DateUtils.date(fromDayKey: day.dayKey).map { CalendarSheet.format($0, "yMMMMdEEEE", store.language) } ?? day.dayKey)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(BrandPalette.textPrimary)

                if let record = day.record, day.isActive {
                    HStack(spacing: 14) {
                        summaryBox(t.reportCost, record.hasCost ? UsageFormat.cost(record.costUSD) : "—")
                        summaryBox(t.reportTokens, UsageFormat.compactTokens(record.tokens.total))
                        summaryBox(t.reportRequests, UsageFormat.exactInt(Int64(record.requestCount)))
                    }
                    ModelBreakdownCard(models: Array(record.models.values), pricing: store.pricing) {
                        store.selectedNav = .settings
                    }
                } else {
                    Text(t.calendarNoUsage)
                        .font(.system(size: 12))
                        .foregroundStyle(BrandPalette.labelMuted)
                }
            }
        } else {
            Text(t.calendarSelectHint)
                .font(.system(size: 12))
                .foregroundStyle(BrandPalette.labelMuted)
        }
    }

    // MARK: - Helpers

    private func value(_ day: CalendarMonth.Day, _ usesCost: Bool) -> Double {
        usesCost ? day.costUSD : Double(day.tokens)
    }

    private func formatted(_ day: CalendarMonth.Day, _ usesCost: Bool) -> String {
        usesCost ? UsageFormat.cost(day.costUSD) : UsageFormat.compactTokens(day.tokens)
    }
}
