import Charts
import SwiftUI
import LocalUsageCore

struct ReceiptView: View {
    let report: DailyReport
    let language: AppLanguage
    let revealed: Bool

    private var t: L10n { L10n(language) }

    var body: some View {
        VStack(spacing: 16) {
            header.reveal(0, revealed)
            if report.isEmpty {
                emptyState.reveal(1, revealed)
            } else {
                dashed
                overview.reveal(1, revealed)
                dashed
                favoriteModel.reveal(2, revealed)
                dashed
                favoriteTool.reveal(3, revealed)
            }
            dashed
            lastSevenDays.reveal(4, revealed)
            if !report.isEmpty {
                dashed
                funFacts.reveal(5, revealed)
            }
            dashed
            footer.reveal(6, revealed)
        }
        .padding(.horizontal, 24)
        .padding(.top, 26)
        .padding(.bottom, 30)
        .background(
            ZigZagBottomShape(tooth: 12, depth: 6)
                .fill(ReportPalette.receiptPaper)
                .shadow(color: .black.opacity(0.12), radius: 10, y: 6)
        )
    }

    private var dashed: some View {
        DashedLine()
            .stroke(BrandPalette.ink(0.2), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            .frame(height: 1)
    }

    private func sectionTitle(_ text: String, icon: String, color: Color = BrandPalette.sectionLabel) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .foregroundStyle(color)
            Text(text)
                .foregroundStyle(BrandPalette.sectionLabel)
            Spacer()
        }
        .font(.system(size: 12, weight: .bold))
    }

    // MARK: Header

    private var header: some View {
        VStack(spacing: 4) {
            Text(t.reportReceiptTitle)
                .font(.system(size: 13, weight: .heavy, design: .monospaced))
                .kerning(2)
                .foregroundStyle(BrandPalette.textPrimary)
            Text("\(report.dateKey) · \(CalendarSheet.format(Date(), "EEEE HH:mm", language))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BrandPalette.labelMuted)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Overview

    private var overview: some View {
        let today = report.today
        let yesterday = report.yesterday
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(t.reportOverview, icon: "sun.max.fill", color: .orange)

            HStack(alignment: .firstTextBaseline) {
                CountingText(value: revealed ? Double(today.tokens.total) : 0) { UsageFormat.compactTokens(Int64($0)) }
                    .font(.system(size: 44, weight: .heavy, design: .rounded).monospacedDigit())
                    .foregroundStyle(BrandPalette.textPrimary)
                    .animation(.easeOut(duration: 1.1).delay(0.2), value: revealed)
                Text(t.reportTokens)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(BrandPalette.labelMuted)
                Spacer()
                DeltaPill(percent: report.tokenDeltaPercent, t: t)
            }

            Text("\(t.reportYesterday) \(UsageFormat.compactTokens(yesterday.tokens.total))")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(BrandPalette.labelMuted)

            HStack(spacing: 10) {
                statCell(
                    title: t.reportCost,
                    value: revealed ? today.costUSD : 0,
                    format: { UsageFormat.cost($0, hasCost: today.hasCost) },
                    delta: report.costDeltaPercent,
                    yesterday: UsageFormat.cost(yesterday.costUSD, hasCost: yesterday.hasCost)
                )
                statCell(
                    title: t.reportRequests,
                    value: revealed ? Double(today.requestCount) : 0,
                    format: { UsageFormat.exactInt(Int64($0)) },
                    delta: report.requestDeltaPercent,
                    yesterday: UsageFormat.exactInt(Int64(yesterday.requestCount))
                )
            }
        }
    }

    private func statCell(title: String, value: Double, format: @escaping (Double) -> String, delta: Double?, yesterday: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(BrandPalette.labelMuted)
                Spacer()
                DeltaPill(percent: delta, t: t, compact: true)
            }
            CountingText(value: value, format: format)
                .font(.system(size: 20, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(BrandPalette.textPrimary)
                .animation(.easeOut(duration: 1.1).delay(0.3), value: revealed)
            Text("\(t.reportYesterday) \(yesterday)")
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(BrandPalette.labelMuted)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .groupCardStyle()
    }

    // MARK: Favorite model

    private struct Slice: Identifiable {
        let id: String
        let value: Int64
        let color: Color
    }

    private var slices: [Slice] {
        let top = Array(report.topModels.prefix(3))
        var out = top.enumerated().map { Slice(id: $1.model, value: $1.tokens, color: ReportPalette.modelColors[$0]) }
        let rest = report.today.tokens.total - top.reduce(0) { $0 + $1.tokens }
        if rest > 0 {
            out.append(Slice(id: t.reportOtherModels, value: rest, color: BrandPalette.ink(0.15)))
        }
        return out
    }

    private var favoriteModel: some View {
        let top = Array(report.topModels.prefix(3))
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle(t.reportFavoriteModel, icon: "crown.fill", color: .yellow)

            HStack(spacing: 16) {
                ZStack {
                    Chart(slices) { slice in
                        SectorMark(
                            angle: .value("Tokens", revealed ? slice.value : (slice.id == slices.first?.id ? 1 : 0)),
                            innerRadius: .ratio(0.64),
                            angularInset: 1.5
                        )
                        .cornerRadius(3)
                        .foregroundStyle(slice.color)
                    }
                    .chartLegend(.hidden)
                    .animation(.easeOut(duration: 0.9).delay(0.35), value: revealed)
                    VStack(spacing: 0) {
                        Text(percent(report.favoriteModel?.share ?? 0))
                            .font(.system(size: 17, weight: .heavy, design: .rounded).monospacedDigit())
                            .foregroundStyle(BrandPalette.textPrimary)
                        Text(t.reportTokens)
                            .font(.system(size: 9))
                            .foregroundStyle(BrandPalette.labelMuted)
                    }
                }
                .frame(width: 104, height: 104)

                VStack(alignment: .leading, spacing: 9) {
                    ForEach(Array(top.enumerated()), id: \.element.id) { index, model in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(ReportPalette.modelColors[index])
                                    .frame(width: 7, height: 7)
                                Text(model.model)
                                    .font(.system(size: index == 0 ? 13.5 : 12, weight: index == 0 ? .bold : .medium))
                                    .foregroundStyle(BrandPalette.textPrimary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Spacer(minLength: 4)
                                Text(percent(model.share))
                                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                    .foregroundStyle(BrandPalette.labelMuted)
                            }
                            Text("\(UsageFormat.compactTokens(model.tokens)) · \(UsageFormat.cost(model.costUSD, hasCost: model.hasCost)) · \(model.requestCount)×")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(BrandPalette.labelMuted)
                                .padding(.leading, 13)
                        }
                    }
                }
            }
        }
    }

    // MARK: Favorite tool

    private var favoriteTool: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle(t.reportFavoriteTool, icon: "hammer.fill", color: BrandPalette.claudeAccent)
            ForEach(Array(report.providerShares.enumerated()), id: \.element.id) { index, share in
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 8) {
                        ProviderIconView(provider: share.provider, size: 16)
                            .frame(width: 18, height: 18)
                        Text(share.provider.displayName)
                            .font(.system(size: 13, weight: index == 0 ? .bold : .medium))
                            .foregroundStyle(BrandPalette.textPrimary)
                        if index == 0 {
                            Image(systemName: "star.fill")
                                .font(.system(size: 9))
                                .foregroundStyle(.yellow)
                        }
                        Spacer()
                        Text("\(UsageFormat.compactTokens(share.tokens)) · \(percent(share.share))")
                            .font(.system(size: 11, weight: .semibold, design: .monospaced))
                            .foregroundStyle(BrandPalette.labelMuted)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(BrandPalette.ink(0.07))
                            Capsule()
                                .fill(BrandPalette.color(for: share.provider))
                                .frame(width: geo.size.width * (revealed ? max(0.02, share.share) : 0))
                        }
                    }
                    .frame(height: 6)
                    .animation(.spring(response: 0.8, dampingFraction: 0.8).delay(0.45 + Double(index) * 0.1), value: revealed)
                }
            }
        }
    }

    // MARK: Last 7 days

    private var lastSevenDays: some View {
        let avg = report.sevenDayAverageTokens
        return VStack(alignment: .leading, spacing: 10) {
            sectionTitle(t.reportLast7Days, icon: "chart.bar.fill", color: BrandPalette.usageBar)
            Chart {
                ForEach(report.last7Days) { day in
                    BarMark(
                        x: .value("Day", day.dayDate, unit: .day),
                        y: .value("Tokens", revealed ? day.tokens : 0)
                    )
                    .cornerRadius(3)
                    .foregroundStyle(day.dateKey == report.dateKey ? ReportPalette.calendarRed : BrandPalette.ink(0.2))
                }
                if avg > 0 {
                    RuleMark(y: .value("Avg", avg))
                        .lineStyle(StrokeStyle(lineWidth: 1, dash: [3, 3]))
                        .foregroundStyle(BrandPalette.ink(0.45))
                        .annotation(position: .top, alignment: .leading) {
                            Text("\(t.reportSevenDayAvg) \(UsageFormat.compactTokens(avg))")
                                .font(.system(size: 9, design: .monospaced))
                                .foregroundStyle(BrandPalette.labelMuted)
                        }
                }
            }
            .chartYAxis(.hidden)
            .chartXAxis {
                AxisMarks(values: .stride(by: .day)) { _ in
                    AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true)
                }
            }
            .environment(\.locale, language.locale)
            .frame(height: 110)
            .animation(.spring(response: 0.7, dampingFraction: 0.8).delay(0.5), value: revealed)
        }
    }

    // MARK: Fun facts

    private var funFacts: some View {
        HStack(spacing: 8) {
            factTile(icon: "flame.fill", color: .orange, title: t.reportStreak, value: t.reportStreakDays(report.streakDays))
            factTile(icon: "bolt.fill", color: BrandPalette.tokenCacheRead, title: t.reportCacheHit, value: report.cacheHitRate.map(percent) ?? "—")
            factTile(icon: "arrow.left.arrow.right", color: BrandPalette.tokenOutput, title: t.reportOutputRatio, value: report.outputRatio.map { String(format: "%.2f×", $0) } ?? "—")
        }
    }

    private func factTile(icon: String, color: Color, title: String, value: String) -> some View {
        VStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 15))
                .foregroundStyle(color)
            Text(value)
                .font(.system(size: 14, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(BrandPalette.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(title)
                .font(.system(size: 10))
                .foregroundStyle(BrandPalette.labelMuted)
                .lineLimit(1)
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .groupCardStyle()
    }

    // MARK: Empty & footer

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "cup.and.saucer.fill")
                .font(.system(size: 28))
                .foregroundStyle(BrandPalette.claudeSecondary)
            Text(t.reportEmptyTitle)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(BrandPalette.textPrimary)
            Text(t.reportEmptyMessage)
                .font(.system(size: 12))
                .foregroundStyle(BrandPalette.labelMuted)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
    }

    private var footer: some View {
        VStack(spacing: 8) {
            Barcode(seed: report.dateKey)
                .fill(BrandPalette.textPrimary.opacity(0.85))
                .frame(height: 34)
                .padding(.horizontal, 30)
            Text(t.reportFooter)
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .kerning(1.5)
                .foregroundStyle(BrandPalette.labelMuted)
        }
        .frame(maxWidth: .infinity)
    }

    private func percent(_ share: Double) -> String {
        String(format: share >= 0.1 || share == 0 ? "%.0f%%" : "%.1f%%", share * 100)
    }
}
