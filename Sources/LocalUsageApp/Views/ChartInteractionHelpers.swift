import Charts
import SwiftUI
import LocalUsageCore

struct ChartHoverAnchor: Equatable {
    let dayKey: String
    /// Horizontal center of the hovered day's column in the Chart's coordinate space.
    let anchorX: CGFloat
    /// Top Y coordinate of the hovered bar/point in the Chart's coordinate space (if single-value).
    let anchorY: CGFloat?
    /// Resolved plot area frame in the Chart's coordinate space.
    let plotRect: CGRect
}

extension View {
    /// Tracks pointer hover over a Swift Charts daily Date X-axis using passive `onContinuousHover`
    /// instead of `.chartXSelection`, ensuring vertical `ScrollView` wheel/trackpad scrolling is never blocked.
    func chartPassiveDayHover(
        orderedDayKeys: [String],
        dayDateForKey: @escaping (String) -> Date?,
        yValueForKey: ((String) -> Double?)? = nil,
        hovered: Binding<ChartHoverAnchor?>
    ) -> some View {
        self.chartOverlay { proxy in
            GeometryReader { geo in
                Color.clear
                    .contentShape(Rectangle())
                    .onContinuousHover(coordinateSpace: .local) { phase in
                        switch phase {
                        case .active(let location):
                            guard let plotAnchor = proxy.plotFrame else {
                                if hovered.wrappedValue != nil { hovered.wrappedValue = nil }
                                return
                            }
                            let plotRect = geo[plotAnchor]
                            guard plotRect.contains(location) else {
                                if hovered.wrappedValue != nil { hovered.wrappedValue = nil }
                                return
                            }
                            let xInPlot = location.x - plotRect.origin.x
                            guard let sampledDate: Date = proxy.value(atX: xInPlot),
                                  let dayKey = DateUtils.resolveChartDayKey(
                                      for: sampledDate,
                                      orderedDayKeys: orderedDayKeys
                                  ) else {
                                if hovered.wrappedValue != nil { hovered.wrappedValue = nil }
                                return
                            }

                            let anchorX: CGFloat = {
                                if let startDate = dayDateForKey(dayKey) {
                                    let centerDate = Calendar.current.date(byAdding: .hour, value: 12, to: startDate) ?? startDate
                                    if let pos = proxy.position(forX: centerDate) ?? proxy.position(forX: startDate) {
                                        return plotRect.origin.x + pos
                                    }
                                }
                                return location.x
                            }()

                            let anchorY: CGFloat? = {
                                guard let yVal = yValueForKey?(dayKey),
                                      let yPos = proxy.position(forY: yVal) else {
                                    return nil
                                }
                                return plotRect.origin.y + yPos
                            }()

                            let next = ChartHoverAnchor(
                                dayKey: dayKey,
                                anchorX: anchorX,
                                anchorY: anchorY,
                                plotRect: plotRect
                            )
                            if hovered.wrappedValue?.dayKey != next.dayKey ||
                                abs((hovered.wrappedValue?.plotRect.width ?? 0) - next.plotRect.width) > 1 {
                                hovered.wrappedValue = next
                            }

                        case .ended:
                            if hovered.wrappedValue != nil {
                                hovered.wrappedValue = nil
                            }
                        }
                    }
            }
        }
    }

    @ViewBuilder
    func optionalTapGesture(_ action: (() -> Void)?) -> some View {
        if let action {
            self
                .contentShape(Rectangle())
                .onTapGesture(perform: action)
        } else {
            self
        }
    }
}

/// Lightweight wrapping flow layout that avoids nested horizontal ScrollViews inside vertical ScrollViews.
struct WrapFlowLayout: Layout {
    var horizontalSpacing: CGFloat = 8
    var verticalSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            currentX += size.width
            totalWidth = max(totalWidth, currentX)
            currentX += horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }

        return CGSize(
            width: proposal.width ?? totalWidth,
            height: subviews.isEmpty ? 0 : currentY + rowHeight
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + verticalSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + horizontalSpacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
