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

    @State private var hoveredDate: Date?
    @State private var hiddenSourceIds: Set<String> = []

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

    private var hoveredDailyPoint: DailyChartPoint? {
        guard let hoveredDate else { return nil }
        let key = DateUtils.localDayKey(from: hoveredDate)
        return summary.dailyPoints.first { $0.date == key }
    }

    private var effectiveMetric: ChartMetric {
        // If user selected Cost but this single account has no priced entries, auto-show Tokens note.
        if metric == .cost && !summary.hasWindowCost && !compareByAccount {
            return .tokens
        }
        return metric
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            controlsBar
            if allowAccountComparison && compareByAccount {
                legendBar
            }
            hoverReadoutBar
            chartCanvas
                .frame(height: 250)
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
            Text("消耗曲线")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white)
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
                Toggle("按账号对比", isOn: $compareByAccount)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize()
            }

            Picker("模式", selection: $mode) {
                ForEach(CurveDisplayMode.allCases) { m in
                    Text(m.label).tag(m)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()

            Picker("指标", selection: $metric) {
                ForEach(ChartMetric.allCases) { item in
                    Text(item.label).tag(item)
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
        }
    }

    private var modeSubtitle: String {
        switch mode {
        case .barsAndCurve: return "每日消耗柱状 + 平滑趋势曲线（悬停查看单日明细）"
        case .dailyCurve: return "每日平滑消耗曲线（悬停查看单日明细）"
        case .cumulativeCurve: return "周期内累计消耗爬坡曲线，直观反映消耗速率"
        case .barsOnly: return "连续 \(summary.windowDays) 天每日柱状统计"
        }
    }

    private var legendBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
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
    }

    @ViewBuilder
    private var hoverReadoutBar: some View {
        if let hp = hoveredDailyPoint {
            HStack(spacing: 14) {
                Label(hp.date, systemImage: "calendar")
                    .font(.system(size: 12, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)

                if hp.hasCost {
                    Text("当日 \(UsageFormat.cost(hp.costUSD))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(accentColor)
                }
                Text("Tokens \(UsageFormat.compactTokens(hp.tokens))")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.9))

                if mode == .cumulativeCurve {
                    Text("累计 \(effectiveMetric == .cost ? UsageFormat.cost(hp.cumulativeCostUSD) : UsageFormat.compactTokens(hp.cumulativeTokens))")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.mint)
                } else {
                    Text("In \(UsageFormat.compactTokens(hp.inputTokens)) · Out \(UsageFormat.compactTokens(hp.outputTokens)) · CacheR \(UsageFormat.compactTokens(hp.cacheReadTokens))")
                        .font(.system(size: 11).monospacedDigit())
                        .foregroundStyle(BrandPalette.labelMuted)
                }

                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(0.06), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        } else {
            HStack {
                Text("将鼠标移动到图表上可查看具体日期的费用与 Token 构成")
                    .font(.system(size: 11))
                    .foregroundStyle(BrandPalette.labelMuted)
                Spacer()
                if metric == .cost && !summary.hasWindowCost && !compareByAccount {
                    Text("当前账号暂无模型定价，自动以 Token 绘制曲线")
                        .font(.system(size: 11))
                        .foregroundStyle(Color.orange.opacity(0.9))
                }
            }
            .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private var chartCanvas: some View {
        if allowAccountComparison && compareByAccount {
            multiAccountChart
        } else {
            singleSeriesChart
        }
    }

    private var singleSeriesChart: some View {
        let points = summary.dailyPoints
        return Chart(points) { pt in
            let yVal = value(for: pt)

            switch mode {
            case .barsOnly:
                BarMark(
                    x: .value("Date", pt.dayDate, unit: .day),
                    y: .value("Value", yVal),
                    width: .ratio(0.72)
                )
                .cornerRadius(4)
                .foregroundStyle(accentColor.gradient)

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

                if let hp = hoveredDailyPoint, hp.date == pt.date {
                    PointMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal)
                    )
                    .symbolSize(64)
                    .foregroundStyle(.white)
                }

            case .barsAndCurve:
                BarMark(
                    x: .value("Date", pt.dayDate, unit: .day),
                    y: .value("Value", yVal),
                    width: .ratio(0.68)
                )
                .cornerRadius(3)
                .foregroundStyle(accentColor.opacity(0.35))

                LineMark(
                    x: .value("Date", pt.dayDate, unit: .day),
                    y: .value("Value", yVal)
                )
                .interpolationMethod(.catmullRom)
                .lineStyle(StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .foregroundStyle(accentColor)

                if let hp = hoveredDailyPoint, hp.date == pt.date {
                    PointMark(
                        x: .value("Date", pt.dayDate, unit: .day),
                        y: .value("Value", yVal)
                    )
                    .symbolSize(58)
                    .foregroundStyle(.white)
                }
            }

            if let hp = hoveredDailyPoint, hp.date == pt.date {
                RuleMark(x: .value("Selected", pt.dayDate, unit: .day))
                    .foregroundStyle(Color.white.opacity(0.3))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
            }
        }
        .chartXSelection(value: $hoveredDate)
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
            AxisMarks(values: .automatic(desiredCount: 7)) { val in
                AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                    .foregroundStyle(Color.white.opacity(0.05))
                AxisValueLabel(format: .dateTime.month(.defaultDigits).day(.defaultDigits))
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundStyle(BrandPalette.labelMuted)
            }
        }
    }

    private var multiAccountChart: some View {
        let visiblePoints = multiSeries.filter { !hiddenSourceIds.contains($0.sourceId) }
        let colorMap = Dictionary(uniqueKeysWithValues: distinctSources.map { ($0.name, $0.color) })

        return Chart(visiblePoints) { pt in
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
        .chartForegroundStyleScale { (name: String) -> Color in
            colorMap[name] ?? BrandPalette.overviewTeal
        }
        .chartLegend(.hidden)
        .chartXSelection(value: $hoveredDate)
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
