import Charts
import SwiftUI
import LocalUsageCore

/// Replicates the dark translucent 2x2 KPI + 31-day rounded bar strip card (with optional smooth curve toggle).
struct AccountCardView: View {
    let title: String
    let subtitle: String?
    let provider: ProviderKind?
    let accuracyBadge: String?
    let summary: UsageSummaryMetrics
    let accentColor: Color
    var compact: Bool = false
    var onSelect: (() -> Void)? = nil

    @Environment(\.appLanguage) private var language
    @State private var showCurve: Bool = false
    @State private var hoverAnchor: ChartHoverAnchor?

    private var t: L10n { L10n(language) }

    private var hoveredPoint: DailyChartPoint? {
        guard let key = hoverAnchor?.dayKey else { return nil }
        return summary.dailyPoints.first { $0.date == key }
    }

    private var useTokensForBars: Bool {
        // When a provider/account has no priced models (e.g. Gemini 4 preview without custom rate),
        // plot tokens so the 31-day activity strip is still vividly populated!
        !summary.hasWindowCost || summary.windowCostUSD <= 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 10 : 14) {
            headerRow
            kpiGrid
            miniChartArea
        }
        .padding(compact ? 14 : 18)
        .background(
            RoundedRectangle(cornerRadius: compact ? 14 : 18, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            Color(red: 0.14, green: 0.13, blue: 0.12).opacity(0.92),
                            Color(red: 0.10, green: 0.095, blue: 0.09).opacity(0.95)
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 14 : 18, style: .continuous)
                .strokeBorder(BrandPalette.cardBorder, lineWidth: 1)
        )
        .optionalTapGesture(onSelect)
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            if let provider {
                Image(systemName: BrandPalette.symbol(for: provider))
                    .font(.system(size: compact ? 12 : 14, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: compact ? 22 : 26, height: compact ? 22 : 26)
                    .background(accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            } else {
                Image(systemName: "chart.bar.xaxis")
                    .font(.system(size: compact ? 12 : 14, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: compact ? 22 : 26, height: compact ? 22 : 26)
                    .background(accentColor.opacity(0.16), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: compact ? 13 : 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 10))
                        .foregroundStyle(BrandPalette.labelMuted)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if let accuracyBadge {
                Text(accuracyBadge)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.72))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.white.opacity(0.08), in: Capsule())
            }

            Button {
                withAnimation(.easeInOut(duration: 0.18)) {
                    showCurve.toggle()
                }
            } label: {
                Image(systemName: showCurve ? "chart.bar.fill" : "chart.xyaxis.line")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.75))
                    .frame(width: 24, height: 22)
                    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .help(showCurve ? t.switchToBarChart : t.switchToCurve)
        }
    }

    private var kpiGrid: some View {
        let todayValue: String = {
            if summary.hasTodayCost || summary.hasWindowCost {
                return UsageFormat.cost(summary.todayCostUSD, hasCost: true)
            }
            return summary.todayTokens > 0 ? UsageFormat.compactTokens(summary.todayTokens) : "—"
        }()

        let latestLabel: String = {
            if let key = summary.latestTokensDateKey, !summary.isLatestToday {
                return t.kpiLatestTokens(shortDate: DateUtils.shortMonthDay(fromDayKey: key))
            }
            return t.kpiLatestTokens(shortDate: nil)
        }()

        return Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: compact ? 8 : 12) {
            GridRow {
                kpiCell(
                    label: summary.hasWindowCost ? t.kpiToday : t.kpiTodayTokens,
                    value: todayValue
                )
                kpiCell(
                    label: t.kpiWindowCost(days: summary.windowDays),
                    value: UsageFormat.cost(summary.windowCostUSD, hasCost: summary.hasWindowCost),
                    mutedNote: summary.hasUnpricedModels ? t.unpricedNote(hasWindowCost: summary.hasWindowCost) : nil
                )
            }
            GridRow {
                kpiCell(
                    label: t.kpiWindowTokens(days: summary.windowDays),
                    value: UsageFormat.compactTokens(summary.windowTokens)
                )
                kpiCell(
                    label: latestLabel,
                    value: UsageFormat.compactTokens(summary.latestTokens)
                )
            }
        }
    }

    private func kpiCell(label: String, value: String, mutedNote: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: compact ? 11 : 12, weight: .regular))
                    .foregroundStyle(BrandPalette.labelMuted)
                    .lineLimit(1)
                if let mutedNote {
                    Text(mutedNote)
                        .font(.system(size: 9, weight: .medium))
                        .foregroundStyle(Color.orange.opacity(0.85))
                }
            }
            Text(value)
                .font(.system(size: compact ? 19 : 24, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var miniChartArea: some View {
        let points = summary.dailyPoints
        let orderedKeys = points.map(\.date)
        let maxVal: Double = max(
            points.map { useTokensForBars ? Double($0.tokens) : $0.costUSD }.max() ?? 0,
            1e-6
        )
        let stubHeight = maxVal * 0.045
        let hoveredKey = hoverAnchor?.dayKey

        return Chart {
            ForEach(points) { pt in
                let rawValue = useTokensForBars ? Double(pt.tokens) : pt.costUSD
                let isHovered = (hoveredKey == pt.date)

                if showCurve {
                    AreaMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Usage", rawValue)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [accentColor.opacity(0.40), accentColor.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Usage", rawValue)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.0, lineCap: .round))
                    .foregroundStyle(accentColor)
                } else {
                    // Render tiny baseline stub on quiet days just like the reference screenshot.
                    let displayVal = rawValue > 0 ? max(rawValue, maxVal * 0.06) : stubHeight
                    BarMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Usage", displayVal),
                        width: .ratio(0.76)
                    )
                    .cornerRadius(3)
                    .foregroundStyle(
                        rawValue > 0
                            ? (hoveredKey == nil ? accentColor : (isHovered ? accentColor : accentColor.opacity(0.50)))
                            : accentColor.opacity(isHovered ? 0.58 : 0.30)
                    )
                }
            }

            if let hp = hoveredPoint {
                RuleMark(x: .value("Selected", hp.dayDate, unit: .day))
                    .foregroundStyle(Color.white.opacity(0.32))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [2, 2]))

                if showCurve {
                    let yVal = useTokensForBars ? Double(hp.tokens) : hp.costUSD
                    PointMark(
                        x: .value("Date", hp.dayDate, unit: .day),
                        y: .value("Usage", yVal)
                    )
                    .symbolSize(38)
                    .foregroundStyle(.white)
                }
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: 0...(maxVal * 1.10))
        .chartPassiveDayHover(
            orderedDayKeys: orderedKeys,
            dayDateForKey: { key in points.first(where: { $0.date == key })?.dayDate },
            yValueForKey: nil,
            hovered: $hoverAnchor
        )
        .frame(height: compact ? 52 : 76)
        .overlay(alignment: .topLeading) {
            miniFloatingTooltip
        }
        .onChange(of: summary.windowDays) { _, _ in hoverAnchor = nil }
    }

    @ViewBuilder
    private var miniFloatingTooltip: some View {
        if let anchor = hoverAnchor, let hp = hoveredPoint {
            let pillWidth: CGFloat = compact ? 156 : 186
            let halfW = pillWidth / 2
            let minX = anchor.plotRect.minX + halfW
            let maxX = max(minX, anchor.plotRect.maxX - halfW)
            let clampedX = min(max(anchor.anchorX, minX), maxX)

            HStack(spacing: 6) {
                Text(compact ? DateUtils.shortMonthDay(fromDayKey: hp.date) : hp.date)
                    .font(.system(size: 10, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                if hp.hasCost {
                    Text(UsageFormat.cost(hp.costUSD))
                        .font(.system(size: 10, weight: .bold).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                }
                Text(UsageFormat.compactTokens(hp.tokens))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted)
                    .lineLimit(1)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3.5)
            .frame(maxWidth: pillWidth)
            .fixedSize(horizontal: true, vertical: true)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(red: 0.15, green: 0.145, blue: 0.14).opacity(0.96))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
            )
            .shadow(color: .black.opacity(0.42), radius: 8, x: 0, y: 3)
            .position(x: clampedX, y: -13)
            .allowsHitTesting(false)
            .zIndex(10)
        }
    }
}
