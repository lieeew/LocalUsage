import Charts
import SwiftUI
import LocalUsageCore

struct ConsumptionCurveView: View {
    let summary: UsageSummaryMetrics
    let multiSeries: [MultiSeriesPoint]
    let accentColor: Color
    let allowAccountComparison: Bool

    @Binding var metric: ChartMetric
    @Binding var mode: CurveDisplayMode
    @Binding var compareByAccount: Bool

    @Environment(\.appLanguage) private var language
    @State private var hoverAnchor: ChartHoverAnchor?
    @State private var hiddenSourceIds: Set<String> = []

    private var t: L10n { L10n(language) }

    private var distinctSources: [(id: String, name: String, color: Color)] {
        var seen = Set<String>()
        var list: [(String, String)] = []
        for pt in multiSeries where seen.insert(pt.sourceId).inserted {
            list.append((pt.sourceId, pt.sourceName))
        }
        return list.enumerated().map { idx, item in
            (item.0, item.1, BrandPalette.seriesColor(index: idx))
        }
    }

    private var orderedDayKeys: [String] {
        summary.dailyPoints.map(\.date)
    }

    private var hoveredDailyPoint: DailyChartPoint? {
        guard let key = hoverAnchor?.dayKey else { return nil }
        return summary.dailyPoints.first { $0.date == key }
    }

    private var effectiveMetric: ChartMetric {
        // If user selected Cost but this single account has no priced entries, auto-show Tokens note.
        if metric == .cost && !summary.hasWindowCost && !compareByAccount {
            return .tokens
        }
        return metric
    }

    private var isMultiAccountActive: Bool {
        allowAccountComparison && compareByAccount
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            controlsBar
            if isMultiAccountActive {
                legendBar
            }
            chartCanvas
                .overlay(alignment: .topLeading) {
                    floatingTooltipLayer
                }
                .padding(.top, 4)
                .padding(.trailing, 10)
                .frame(height: 258)
        }
        .padding(18)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(red: 0.12, green: 0.115, blue: 0.11).opacity(0.95))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(BrandPalette.cardBorder, lineWidth: 1)
        )
        .onChange(of: mode) { _, _ in hoverAnchor = nil }
        .onChange(of: metric) { _, _ in hoverAnchor = nil }
        .onChange(of: compareByAccount) { _, _ in hoverAnchor = nil }
        .onChange(of: summary.windowDays) { _, _ in hoverAnchor = nil }
    }

    private var controlsBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 12) {
                titleBlock
                Spacer(minLength: 12)
                controlsCluster
            }

            VStack(alignment: .leading, spacing: 10) {
                titleBlock
                controlsCluster
            }
        }
    }

    private var titleBlock: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Text(t.consumptionCurveTitle)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                if metric == .cost && !summary.hasWindowCost && !compareByAccount {
                    Text(t.unpricedShowingTokens)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(Color.orange.opacity(0.92))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.14), in: Capsule())
                }
            }
            Text(modeSubtitle)
                .font(.system(size: 11))
                .foregroundStyle(BrandPalette.labelMuted)
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var controlsCluster: some View {
        HStack(spacing: 10) {
            if allowAccountComparison {
                Toggle(t.compareByAccount, isOn: $compareByAccount)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize()
            }

            Picker(t.chartModeLabel, selection: $mode) {
                ForEach(CurveDisplayMode.allCases) { m in
                    Text(m.label(in: language)).tag(m)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()

            Picker(t.chartMetricLabel, selection: $metric) {
                ForEach(ChartMetric.allCases) { item in
                    Text(item.label(in: language)).tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    private var modeSubtitle: String {
        t.curveSubtitle(mode: mode, windowDays: summary.windowDays)
    }

    private var legendBar: some View {
        WrapFlowLayout(horizontalSpacing: 8, verticalSpacing: 8) {
            ForEach(distinctSources, id: \.id) { item in
                let isHidden = hiddenSourceIds.contains(item.id)
                Button {
                    if isHidden {
                        hiddenSourceIds.remove(item.id)
                    } else {
                        hiddenSourceIds.insert(item.id)
                    }
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(item.color)
                            .frame(width: 8, height: 8)
                        Text(item.name)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(isHidden ? Color.white.opacity(0.35) : .white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(
                        Capsule().fill(isHidden ? Color.white.opacity(0.04) : item.color.opacity(0.18))
                    )
                    .overlay(
                        Capsule().strokeBorder(isHidden ? Color.white.opacity(0.08) : item.color.opacity(0.45), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Floating Tooltip (Zero Layout Shift)

    @ViewBuilder
    private var floatingTooltipLayer: some View {
        if let anchor = hoverAnchor, let hp = hoveredDailyPoint {
            let plotRect = anchor.plotRect
            let multiRows = isMultiAccountActive ? hoveredMultiAccountRows(forDayKey: hp.date) : []
            let cardWidth: CGFloat = isMultiAccountActive ? 236 : 226
            let estimatedHeight: CGFloat = isMultiAccountActive
                ? CGFloat(46 + max(1, multiRows.count) * 18)
                : 76
            let placement = computeTooltipCenter(
                anchor: anchor,
                plotRect: plotRect,
                cardWidth: cardWidth,
                cardHeight: estimatedHeight,
                preferSide: isMultiAccountActive
            )

            Group {
                if isMultiAccountActive {
                    multiAccountTooltipCard(point: hp, rows: multiRows, width: cardWidth)
                } else {
                    singleSeriesTooltipCard(point: hp, width: cardWidth)
                }
            }
            .position(x: placement.x, y: placement.y)
            .allowsHitTesting(false)
            .zIndex(10)
        }
    }

    private func computeTooltipCenter(
        anchor: ChartHoverAnchor,
        plotRect: CGRect,
        cardWidth: CGFloat,
        cardHeight: CGFloat,
        preferSide: Bool
    ) -> CGPoint {
        let halfW = cardWidth / 2
        let halfH = cardHeight / 2
        let sideGap: CGFloat = 14
        let topGap: CGFloat = 12

        if !preferSide, let anchorY = anchor.anchorY {
            let topAbove = anchorY - cardHeight - topGap
            if topAbove >= -8 {
                let clampedX = min(
                    max(anchor.anchorX, plotRect.minX + halfW + 4),
                    max(plotRect.minX + halfW + 4, plotRect.maxX - halfW - 4)
                )
                return CGPoint(x: clampedX, y: topAbove + halfH)
            }
        }

        // Peak too close to top or multi-series: place cleanly beside the vertical guide line.
        let rightX = anchor.anchorX + sideGap + halfW
        let leftX = anchor.anchorX - sideGap - halfW
        let centerX: CGFloat
        if rightX + halfW <= plotRect.maxX - 4 {
            centerX = rightX
        } else if leftX - halfW >= plotRect.minX + 4 {
            centerX = leftX
        } else {
            centerX = min(
                max(anchor.anchorX, plotRect.minX + halfW + 4),
                max(plotRect.minX + halfW + 4, plotRect.maxX - halfW - 4)
            )
        }

        let targetY: CGFloat
        if let anchorY = anchor.anchorY, !preferSide {
            targetY = min(max(anchorY, plotRect.minY + halfH + 4), plotRect.maxY - halfH - 4)
        } else {
            targetY = plotRect.minY + halfH + 8
        }
        return CGPoint(x: centerX, y: targetY)
    }

    private func singleSeriesTooltipCard(point hp: DailyChartPoint, width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(hp.date, systemImage: "calendar")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 6)
                if hp.hasCost {
                    Text(UsageFormat.cost(hp.costUSD))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                } else {
                    Text(UsageFormat.compactTokens(hp.tokens))
                        .font(.system(size: 12, weight: .bold).monospacedDigit())
                        .foregroundStyle(accentColor)
                        .lineLimit(1)
                }
            }

            HStack(spacing: 8) {
                Text("Tokens \(UsageFormat.compactTokens(hp.tokens))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))
                    .lineLimit(1)
                Spacer(minLength: 4)
                if mode == .cumulativeCurve {
                    Text(t.tooltipCumulative(effectiveMetric == .cost ? UsageFormat.cost(hp.cumulativeCostUSD) : UsageFormat.compactTokens(hp.cumulativeTokens)))
                        .font(.system(size: 11, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.mint)
                        .lineLimit(1)
                } else if hp.requestCount > 0 {
                    Text(t.tooltipRequests(hp.requestCount))
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(BrandPalette.labelMuted)
                        .lineLimit(1)
                }
            }

            Text("In \(UsageFormat.compactTokens(hp.inputTokens)) · Out \(UsageFormat.compactTokens(hp.outputTokens)) · CacheR \(UsageFormat.compactTokens(hp.cacheReadTokens))")
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(BrandPalette.labelMuted)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 0.15, green: 0.145, blue: 0.14).opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 5)
    }

    private func hoveredMultiAccountRows(forDayKey dayKey: String) -> [(name: String, color: Color, valueText: String, sortValue: Double)] {
        let colorMap = Dictionary(uniqueKeysWithValues: distinctSources.map { ($0.id, $0.color) })
        let rows = multiSeries
            .filter { $0.date == dayKey && !hiddenSourceIds.contains($0.sourceId) }
            .map { pt -> (name: String, color: Color, valueText: String, sortValue: Double) in
                let v = multiValue(for: pt)
                let text: String = metric == .cost
                    ? UsageFormat.cost(v)
                    : UsageFormat.compactTokens(Int64(max(0, v)))
                return (
                    name: pt.sourceName,
                    color: colorMap[pt.sourceId] ?? BrandPalette.overviewTeal,
                    valueText: text,
                    sortValue: v
                )
            }
            .filter { $0.sortValue > 0 }
            .sorted { $0.sortValue > $1.sortValue }
        return Array(rows.prefix(4))
    }

    private func multiAccountTooltipCard(
        point hp: DailyChartPoint,
        rows: [(name: String, color: Color, valueText: String, sortValue: Double)],
        width: CGFloat
    ) -> some View {
        let totalText: String = {
            switch (metric, mode) {
            case (.cost, .cumulativeCurve): return UsageFormat.cost(hp.cumulativeCostUSD)
            case (.cost, _): return UsageFormat.cost(hp.costUSD)
            case (.tokens, .cumulativeCurve): return UsageFormat.compactTokens(hp.cumulativeTokens)
            case (.tokens, _): return UsageFormat.compactTokens(hp.tokens)
            }
        }()

        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Label(hp.date, systemImage: "calendar")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(totalText)
                    .font(.system(size: 11.5, weight: .bold).monospacedDigit())
                    .foregroundStyle(accentColor)
                    .lineLimit(1)
            }

            if rows.isEmpty {
                Text(t.tooltipNoUsage)
                    .font(.system(size: 10.5))
                    .foregroundStyle(BrandPalette.labelMuted)
            } else {
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        Circle()
                            .fill(row.color)
                            .frame(width: 6.5, height: 6.5)
                        Text(row.name)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(1)
                        Spacer(minLength: 6)
                        Text(row.valueText)
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                }
            }
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .frame(width: width, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(red: 0.15, green: 0.145, blue: 0.14).opacity(0.96))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.white.opacity(0.16), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 5)
    }

    // MARK: - Charts

    @ViewBuilder
    private var chartCanvas: some View {
        if isMultiAccountActive {
            multiAccountChart
        } else {
            singleSeriesChart
        }
    }

    private var singleSeriesChart: some View {
        let points = summary.dailyPoints
        let maxY = points.map { value(for: $0) }.max() ?? 0
        let yDomainMax = maxY > 0 ? maxY * 1.14 : 1.0
        let hoveredKey = hoverAnchor?.dayKey

        return Chart {
            ForEach(points) { pt in
                let yVal = value(for: pt)
                let isHovered = (hoveredKey == pt.date)

                switch mode {
                case .barsOnly:
                    BarMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal),
                        width: .ratio(0.72)
                    )
                    .cornerRadius(4)
                    .foregroundStyle(
                        hoveredKey == nil
                            ? accentColor.opacity(0.92)
                            : (isHovered ? accentColor : accentColor.opacity(0.45))
                    )

                case .dailyCurve, .cumulativeCurve:
                    AreaMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal)
                    )
                    .interpolationMethod(.catmullRom)
                    .foregroundStyle(
                        LinearGradient(
                            colors: [accentColor.opacity(0.38), accentColor.opacity(0.02)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    )

                    LineMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .foregroundStyle(accentColor)

                case .barsAndCurve:
                    BarMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal),
                        width: .ratio(0.68)
                    )
                    .cornerRadius(3)
                    .foregroundStyle(isHovered ? accentColor.opacity(0.62) : accentColor.opacity(0.34))

                    LineMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round))
                    .foregroundStyle(accentColor)
                }
            }

            if let hp = hoveredDailyPoint {
                RuleMark(x: .value("Selected", hp.dayDate, unit: .day))
                    .foregroundStyle(Color.white.opacity(0.32))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))

                if mode != .barsOnly {
                    PointMark(
                        x: .value("Date", hp.dayDate, unit: .day),
                        y: .value("Value", value(for: hp))
                    )
                    .symbolSize(64)
                    .foregroundStyle(.white)
                }
            }
        }
        .chartYScale(domain: 0...yDomainMax)
        .chartYAxis {
            AxisMarks(position: .leading) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let d = val.as(Double.self) {
                        Text(formatYAxis(d))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(BrandPalette.labelMuted)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.05))
                AxisValueLabel(format: .dateTime.month(.defaultDigits).day(.defaultDigits))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted)
            }
        }
        .chartPassiveDayHover(
            orderedDayKeys: orderedDayKeys,
            dayDateForKey: { key in summary.dailyPoints.first(where: { $0.date == key })?.dayDate },
            yValueForKey: { key in
                guard let pt = summary.dailyPoints.first(where: { $0.date == key }) else { return nil }
                return value(for: pt)
            },
            hovered: $hoverAnchor
        )
    }

    private var multiAccountChart: some View {
        let visiblePoints = multiSeries.filter { !hiddenSourceIds.contains($0.sourceId) }
        let colorMap = Dictionary(uniqueKeysWithValues: distinctSources.map { ($0.name, $0.color) })
        let maxY: Double = {
            if mode == .barsOnly {
                var totalsByDay: [String: Double] = [:]
                for pt in visiblePoints {
                    totalsByDay[pt.date, default: 0] += multiValue(for: pt)
                }
                return totalsByDay.values.max() ?? 0
            }
            return visiblePoints.map { multiValue(for: $0) }.max() ?? 0
        }()
        let yDomainMax = maxY > 0 ? maxY * 1.14 : 1.0

        return Chart {
            ForEach(visiblePoints) { pt in
                let yVal = multiValue(for: pt)
                if mode == .barsOnly {
                    BarMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal)
                    )
                    .foregroundStyle(by: .value("Account", pt.sourceName))
                    .cornerRadius(2)
                } else {
                    LineMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal)
                    )
                    .interpolationMethod(.catmullRom)
                    .lineStyle(StrokeStyle(lineWidth: 2.2, lineCap: .round))
                    .foregroundStyle(by: .value("Account", pt.sourceName))
                }
            }

            if let hp = hoveredDailyPoint {
                RuleMark(x: .value("Selected", hp.dayDate, unit: .day))
                    .foregroundStyle(Color.white.opacity(0.32))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartForegroundStyleScale { (name: String) -> Color in
            colorMap[name] ?? BrandPalette.overviewTeal
        }
        .chartLegend(.hidden)
        .chartYScale(domain: 0...yDomainMax)
        .chartYAxis {
            AxisMarks(position: .leading) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.08))
                AxisValueLabel {
                    if let d = val.as(Double.self) {
                        Text(formatYAxis(d))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(BrandPalette.labelMuted)
                    }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 7)) { _ in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.05))
                AxisValueLabel(format: .dateTime.month(.defaultDigits).day(.defaultDigits))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted)
            }
        }
        .chartPassiveDayHover(
            orderedDayKeys: orderedDayKeys,
            dayDateForKey: { key in summary.dailyPoints.first(where: { $0.date == key })?.dayDate },
            yValueForKey: nil,
            hovered: $hoverAnchor
        )
    }

    private func value(for pt: DailyChartPoint) -> Double {
        switch (effectiveMetric, mode) {
        case (.cost, .cumulativeCurve): return pt.cumulativeCostUSD
        case (.cost, _): return pt.costUSD
        case (.tokens, .cumulativeCurve): return Double(pt.cumulativeTokens)
        case (.tokens, _): return Double(pt.tokens)
        }
    }

    private func multiValue(for pt: MultiSeriesPoint) -> Double {
        switch (metric, mode) {
        case (.cost, .cumulativeCurve): return pt.cumulativeCostUSD
        case (.cost, _): return pt.costUSD
        case (.tokens, .cumulativeCurve): return Double(pt.cumulativeTokens)
        case (.tokens, _): return Double(pt.tokens)
        }
    }

    private func formatYAxis(_ value: Double) -> String {
        if effectiveMetric == .cost && !(allowAccountComparison && compareByAccount && metric == .tokens) {
            if value >= 1000 { return String(format: "$%.1fK", value / 1000.0) }
            if value >= 10 { return String(format: "$%.0f", value) }
            return String(format: "$%.1f", value)
        }
        return UsageFormat.compactTokens(Int64(max(0, value)))
    }
}
