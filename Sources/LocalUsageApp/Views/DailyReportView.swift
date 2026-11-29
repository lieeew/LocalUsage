import AppKit
import Charts
import SwiftUI
import LocalUsageCore

/// Daily report page: a tear-off calendar sheet that the user drags (or swipes / clicks) away
/// to reveal a thermal-receipt style digest of today's usage.
struct DailyReportView: View {
    @Bindable var store: UsageStore

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TearOffReport(
                    report: store.dailyReport,
                    language: store.language,
                    onReplay: { store.tearReplayToken += 1 }
                )
                // A new token rebuilds the view, putting the calendar sheet back on top.
                .id(store.tearReplayToken)
                .frame(maxWidth: 440)
                .padding(.horizontal, 24)
                .padding(.vertical, 28)
                .frame(maxWidth: .infinity)
            }
            // "Tear again" sits at the bottom of the receipt; bring the fresh cover into view.
            .onChange(of: store.tearReplayToken) { _, token in
                proxy.scrollTo(token, anchor: .top)
            }
        }
        .background(BrandPalette.windowBackground)
    }
}

// MARK: - Palette

private enum ReportPalette {
    static let calendarRed = Color(red: 0.84, green: 0.23, blue: 0.19)
    static let coverPaper = dynamic(
        light: NSColor(red: 0.992, green: 0.972, blue: 0.937, alpha: 1),
        dark: NSColor(red: 0.205, green: 0.190, blue: 0.172, alpha: 1)
    )
    static let receiptPaper = dynamic(
        light: NSColor(red: 0.998, green: 0.992, blue: 0.978, alpha: 1),
        dark: NSColor(red: 0.170, green: 0.165, blue: 0.158, alpha: 1)
    )
    static let binding = Color(red: 0.24, green: 0.21, blue: 0.20)
    static let up = Color(red: 0.86, green: 0.36, blue: 0.24)
    static let down = Color(red: 0.24, green: 0.64, blue: 0.42)
    static let modelColors: [Color] = [
        calendarRed,
        BrandPalette.claudeSecondary,
        BrandPalette.agyAccent,
        BrandPalette.cursorAccent
    ]

    static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }
}

// MARK: - Tear-off container

private struct TearOffReport: View {
    let report: DailyReport
    let language: AppLanguage
    let onReplay: () -> Void

    @State private var drag: CGSize = .zero
    @State private var pullFromLeft = false
    @State private var crossedThreshold = false
    @State private var isTorn = false
    @State private var isGone = false
    @State private var isHovering = false
    @State private var scrollMonitor: Any?
    @State private var wheelRelease: DispatchWorkItem?

    private static let sheetHeight: CGFloat = 500
    private static let tearDistance: CGFloat = 240
    private static let tearThreshold: CGFloat = 0.45

    private var t: L10n { L10n(language) }

    private var progress: CGFloat {
        min(1, max(0, drag.height) / Self.tearDistance + abs(drag.width) / (Self.tearDistance * 3))
    }

    var body: some View {
        VStack(spacing: 0) {
            BindingStrip()
                .zIndex(3)
            ZStack(alignment: .top) {
                ReceiptView(report: report, language: language, revealed: isTorn)
                    .opacity(isTorn ? 1 : Double(progress) * 0.7)

                if isTorn || progress > 0.02 {
                    TornEdgeShape(amplitude: 6, jaggedTop: false)
                        .fill(ReportPalette.coverPaper)
                        .frame(height: 9)
                        .zIndex(2)
                }

                if !isGone {
                    sheet.zIndex(1)
                }
            }
            // The hidden receipt must not make the page taller than the cover, or the
            // scroll view can sit in an empty area below it. It still draws (peeks) while pulled.
            .frame(height: isTorn ? nil : Self.sheetHeight, alignment: .top)

            if isGone {
                Button(action: onReplay) {
                    Label(t.reportTearAgain, systemImage: "arrow.counterclockwise")
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .padding(.top, 22)
                .transition(.opacity)
            }
        }
        .onAppear(perform: installScrollMonitor)
        .onDisappear(perform: removeScrollMonitor)
    }

    // MARK: Sheet

    private var sheet: some View {
        let sign: Double = pullFromLeft ? -1 : 1
        let fly = isTorn
        let p = Double(progress)
        return CalendarSheet(report: report, language: language, tearProgress: progress)
            .frame(height: Self.sheetHeight)
            .background(
                TornEdgeShape(amplitude: progress > 0.02 || fly ? 3 + progress * 5 : 0, jaggedTop: true)
                    .fill(ReportPalette.coverPaper)
                    .shadow(color: .black.opacity(0.10 + p * 0.18), radius: 3 + progress * 16, y: 2 + progress * 12)
            )
            .rotation3DEffect(.degrees(fly ? 32 : p * 16), axis: (x: 1, y: 0, z: 0), anchor: .top, perspective: 0.5)
            .rotationEffect(
                .degrees(sign * (fly ? 38 : p * 14)),
                anchor: pullFromLeft ? .topTrailing : .topLeading
            )
            .offset(
                x: fly ? sign * 260 : drag.width * 0.5,
                y: fly ? 1100 : max(0, drag.height) * 0.55
            )
            .opacity(fly ? 0 : 1)
            .onHover { isHovering = $0 }
            .contentShape(Rectangle())
            .gesture(dragGesture)
            .onTapGesture { tear() }
    }

    private var dragGesture: some Gesture {
        DragGesture(minimumDistance: 3)
            .onChanged { value in
                guard !isTorn else { return }
                if drag == .zero {
                    pullFromLeft = value.startLocation.x < 220
                }
                drag = value.translation
                updateThresholdFeedback()
            }
            .onEnded { value in
                guard !isTorn else { return }
                let flung = value.predictedEndTranslation.height > Self.tearDistance * 1.4
                finishPull(tear: progress >= Self.tearThreshold || flung)
            }
    }

    private func updateThresholdFeedback() {
        let crossed = progress >= Self.tearThreshold
        if crossed != crossedThreshold {
            crossedThreshold = crossed
            NSHapticFeedbackManager.defaultPerformer.perform(.levelChange, performanceTime: .now)
        }
    }

    private func finishPull(tear shouldTear: Bool) {
        if shouldTear {
            tear()
        } else {
            crossedThreshold = false
            withAnimation(.spring(response: 0.42, dampingFraction: 0.62)) {
                drag = .zero
            }
        }
    }

    private func tear() {
        guard !isTorn else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now)
        removeScrollMonitor()
        withAnimation(.easeIn(duration: 0.55)) {
            isTorn = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            withAnimation(.easeOut(duration: 0.25)) { isGone = true }
        }
    }

    // MARK: Trackpad swipe / scroll wheel

    /// Lets a two-finger swipe (or mouse wheel) over the sheet pull it down like a drag.
    private func installScrollMonitor() {
        guard scrollMonitor == nil, !isTorn else { return }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            let consumed = MainActor.assumeIsolated { handleScroll(event) }
            return consumed ? nil : event
        }
    }

    private func removeScrollMonitor() {
        if let scrollMonitor { NSEvent.removeMonitor(scrollMonitor) }
        scrollMonitor = nil
        wheelRelease?.cancel()
    }

    /// Returns true when the event was used to pull the sheet (and must not reach the scroll view).
    private func handleScroll(_ event: NSEvent) -> Bool {
        guard isHovering, !isTorn else { return false }
        // Momentum after the fingers lift is swallowed so it cannot fling the sheet.
        guard event.momentumPhase.isEmpty else { return true }

        let multiplier: CGFloat = event.hasPreciseScrollingDeltas ? 1 : 12
        let fingersDown = (event.isDirectionInvertedFromDevice ? event.scrollingDeltaY : -event.scrollingDeltaY) * multiplier
        let sideways = (event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX) * multiplier

        if event.phase.contains(.began) || drag == .zero {
            pullFromLeft = sideways < 0
        }
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            finishPull(tear: progress >= Self.tearThreshold)
            return true
        }

        drag.height = max(0, drag.height + fingersDown)
        drag.width += sideways * 0.6
        updateThresholdFeedback()

        if event.phase.isEmpty {
            // Mouse wheels have no gesture phases: tear once far enough, otherwise spring back when idle.
            wheelRelease?.cancel()
            if progress >= 1 {
                tear()
            } else {
                let work = DispatchWorkItem { finishPull(tear: progress >= Self.tearThreshold) }
                wheelRelease = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
            }
        }
        return true
    }
}

// MARK: - Calendar sheet

private struct BindingStrip: View {
    var body: some View {
        ZStack {
            UnevenRoundedRectangle(topLeadingRadius: 12, topTrailingRadius: 12)
                .fill(
                    LinearGradient(
                        colors: [ReportPalette.binding.opacity(0.92), ReportPalette.binding],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .frame(height: 30)
            HStack {
                ring
                Spacer()
                Text("LOCALUSAGE")
                    .font(.system(size: 10, weight: .bold, design: .monospaced))
                    .kerning(3)
                    .foregroundStyle(.white.opacity(0.55))
                Spacer()
                ring
            }
            .padding(.horizontal, 56)
        }
        .shadow(color: .black.opacity(0.18), radius: 3, y: 2)
    }

    private var ring: some View {
        Capsule()
            .fill(LinearGradient(colors: [Color(white: 0.92), Color(white: 0.55)], startPoint: .leading, endPoint: .trailing))
            .frame(width: 9, height: 26)
            .offset(y: -12)
            .shadow(color: .black.opacity(0.3), radius: 1, y: 1)
    }
}

private struct CalendarSheet: View {
    let report: DailyReport
    let language: AppLanguage
    let tearProgress: CGFloat

    @State private var hintBob = false

    private var t: L10n { L10n(language) }

    var body: some View {
        VStack(spacing: 0) {
            DashedLine()
                .stroke(BrandPalette.ink(0.18), style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [0.1, 7]))
                .frame(height: 3)
                .padding(.horizontal, 10)
                .padding(.top, 10)
                .opacity(1 - Double(tearProgress))

            HStack {
                Text(Self.format(report.date, "yMMMM", language))
                Spacer()
                Text(Self.format(report.date, "EEEE", language))
            }
            .font(.system(size: 13, weight: .semibold, design: .serif))
            .foregroundStyle(BrandPalette.textPrimary.opacity(0.75))
            .padding(.horizontal, 26)
            .padding(.top, 16)

            Text(Self.format(report.date, "d", language))
                .font(.system(size: 150, weight: .black, design: .serif))
                .foregroundStyle(ReportPalette.calendarRed)
                .minimumScaleFactor(0.5)
                .padding(.top, 2)
                .shadow(color: ReportPalette.calendarRed.opacity(0.18), radius: 8, y: 4)

            DashedLine()
                .stroke(BrandPalette.ink(0.14), style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
                .frame(height: 1)
                .padding(.horizontal, 34)

            Text(t.reportCoverTitle)
                .font(.system(size: 22, weight: .bold, design: .serif))
                .foregroundStyle(BrandPalette.textPrimary)
                .padding(.top, 14)

            Text(t.reportHeadline(report))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(BrandPalette.labelMuted)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 30)
                .padding(.top, 6)

            almanac
                .padding(.top, 16)

            Spacer(minLength: 0)

            VStack(spacing: 4) {
                Image(systemName: "chevron.compact.down")
                    .font(.system(size: 22, weight: .semibold))
                    .offset(y: hintBob ? 4 : -2)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { hintBob = true }
                    }
                Text(t.reportTearHint)
                    .font(.system(size: 12, weight: .semibold))
                Text(t.reportTapHint)
                    .font(.system(size: 10))
                    .opacity(0.7)
            }
            .foregroundStyle(ReportPalette.calendarRed.opacity(0.85))
            .opacity(1 - Double(tearProgress) * 1.6)
            .padding(.bottom, 22)
        }
        .frame(maxWidth: .infinity)
    }

    /// Old-almanac style "good for / avoid" line, picked deterministically from the date.
    private var almanac: some View {
        let seed = report.dateKey.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let goods = language == .zhHans
            ? ["合并 PR", "写测试", "重构", "读文档", "清理 TODO", "早点下班"]
            : ["Ship it", "Write tests", "Refactor", "Read docs", "Clear TODOs", "Log off early"]
        let bads = language == .zhHans
            ? ["熬夜", "硬编码", "跳过测试", "直推 main", "爆 Token", "周五上线"]
            : ["All-nighters", "Hardcoding", "Skipping tests", "Push to main", "Token binges", "Friday deploys"]
        return HStack(spacing: 18) {
            almanacTag(language == .zhHans ? "宜" : "DO", goods[seed % goods.count], color: ReportPalette.down)
            almanacTag(language == .zhHans ? "忌" : "DON'T", bads[(seed / 7) % bads.count], color: ReportPalette.calendarRed)
        }
    }

    private func almanacTag(_ tag: String, _ text: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(tag)
                .font(.system(size: 11, weight: .heavy, design: .serif))
                .foregroundStyle(.white)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(color, in: RoundedRectangle(cornerRadius: 4))
            Text(text)
                .font(.system(size: 12, weight: .medium, design: .serif))
                .foregroundStyle(BrandPalette.textPrimary.opacity(0.8))
        }
    }

    static func format(_ date: Date, _ template: String, _ language: AppLanguage) -> String {
        let f = DateFormatter()
        f.locale = language.locale
        f.setLocalizedDateFormatFromTemplate(template)
        return f.string(from: date)
    }
}

// MARK: - Receipt

private struct ReceiptView: View {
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
                    delta: yesterday.requestCount > 0
                        ? Double(today.requestCount - yesterday.requestCount) / Double(yesterday.requestCount) * 100
                        : nil,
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
                        Text("Tokens")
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
                            Text("\(UsageFormat.compactTokens(model.tokens)) · \(UsageFormat.cost(model.costUSD, hasCost: model.costUSD > 0)) · \(model.requestCount)×")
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
        let tokens = report.today.tokens
        let ratio = tokens.input > 0 ? Double(tokens.output) / Double(tokens.input) : nil
        return HStack(spacing: 8) {
            factTile(icon: "flame.fill", color: .orange, title: t.reportStreak, value: t.reportStreakDays(report.streakDays))
            factTile(icon: "bolt.fill", color: BrandPalette.tokenCacheRead, title: t.reportCacheHit, value: report.cacheHitRate.map(percent) ?? "—")
            factTile(icon: "arrow.left.arrow.right", color: BrandPalette.tokenOutput, title: t.reportOutputRatio, value: ratio.map { String(format: "%.2f×", $0) } ?? "—")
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

// MARK: - Small components

private struct DeltaPill: View {
    let percent: Double?
    let t: L10n
    var compact = false

    var body: some View {
        let color = percent.map { $0 >= 0 ? ReportPalette.up : ReportPalette.down } ?? BrandPalette.labelMuted
        Text(percent.map(t.reportDeltaText) ?? t.reportNoYesterday)
            .font(.system(size: compact ? 10 : 12, weight: .bold, design: .rounded).monospacedDigit())
            .foregroundStyle(color)
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 2 : 4)
            .background(color.opacity(0.13), in: Capsule())
    }
}

/// Text whose numeric value animates (counts up) between states.
private struct CountingText: View, Animatable {
    var value: Double
    let format: (Double) -> String

    var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View {
        Text(format(value))
    }
}

private struct RevealModifier: ViewModifier {
    let index: Int
    let revealed: Bool

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed ? 0 : 14)
            .animation(.spring(response: 0.5, dampingFraction: 0.85).delay(0.1 + Double(index) * 0.08), value: revealed)
    }
}

private extension View {
    func reveal(_ index: Int, _ revealed: Bool) -> some View {
        modifier(RevealModifier(index: index, revealed: revealed))
    }
}

private struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

/// Paper rectangle with one torn (randomly jagged) edge; deterministic so the edge doesn't flicker.
private struct TornEdgeShape: Shape {
    var amplitude: CGFloat
    var jaggedTop: Bool

    var animatableData: CGFloat {
        get { amplitude }
        set { amplitude = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var state: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next() -> CGFloat {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return CGFloat((state >> 33) % 1000) / 1000
        }
        let count = max(2, Int(rect.width / 7))
        let xs = (0...count).map { rect.minX + rect.width * CGFloat($0) / CGFloat(count) }
        let jag = xs.map { _ in next() * amplitude }

        var p = Path()
        if jaggedTop {
            p.move(to: CGPoint(x: xs[0], y: rect.minY + jag[0]))
            for i in 1...count { p.addLine(to: CGPoint(x: xs[i], y: rect.minY + jag[i])) }
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        } else {
            p.move(to: CGPoint(x: rect.minX, y: rect.minY))
            p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            for i in stride(from: count, through: 0, by: -1) {
                p.addLine(to: CGPoint(x: xs[i], y: rect.maxY - amplitude + jag[i]))
            }
        }
        p.closeSubpath()
        return p
    }
}

/// Receipt paper with a saw-tooth bottom edge.
private struct ZigZagBottomShape: Shape {
    let tooth: CGFloat
    let depth: CGFloat

    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - depth))
        let teeth = max(1, Int(rect.width / tooth))
        let w = rect.width / CGFloat(teeth)
        for i in stride(from: teeth, to: 0, by: -1) {
            let x = rect.minX + CGFloat(i) * w
            p.addLine(to: CGPoint(x: x - w / 2, y: rect.maxY))
            p.addLine(to: CGPoint(x: x - w, y: rect.maxY - depth))
        }
        p.closeSubpath()
        return p
    }
}

/// Decorative barcode derived from the day key.
private struct Barcode: Shape {
    let seed: String

    func path(in rect: CGRect) -> Path {
        var state = UInt64(truncatingIfNeeded: seed.unicodeScalars.reduce(5381) { ($0 << 5) &+ $0 &+ Int($1.value) })
        var p = Path()
        var x = rect.minX
        while x < rect.maxX {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            let bar = CGFloat(1 + (state >> 40) % 3)
            let gap = CGFloat(1 + (state >> 50) % 3)
            p.addRect(CGRect(x: x, y: rect.minY, width: min(bar, rect.maxX - x), height: rect.height))
            x += bar + gap
        }
        return p
    }
}
