import AppKit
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

// MARK: - Tear-off container

struct TearOffReport: View {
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
