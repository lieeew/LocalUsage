import SwiftUI
import LocalUsageCore

/// A provider group being dragged by its header in the menu bar panel.
struct ProviderDrag: Equatable {
    static let rowHeight: CGFloat = 40

    let provider: ProviderKind
    /// Where the drag began, measured from the top of the visible scroll area.
    let startY: CGFloat
    let translation: CGFloat

    init(provider: ProviderKind, gesture: DragGesture.Value) {
        self.provider = provider
        startY = gesture.startLocation.y
        translation = gesture.translation.height
    }

    /// The provider whose place the dragged one takes if dropped now.
    func target(in providers: [ProviderKind]) -> ProviderKind {
        guard let start = providers.firstIndex(of: provider) else { return provider }
        let index = start + Int((translation / Self.rowHeight).rounded())
        return providers[min(max(index, 0), providers.count - 1)]
    }
}

/// Covers the panel during a drag with one short row per provider. The real groups are often taller
/// than the panel, so this keeps every drop position in reach without scrolling.
struct ProviderReorderList: View {
    let providers: [ProviderKind]
    let drag: ProviderDrag

    var body: some View {
        let rowHeight = ProviderDrag.rowHeight
        let start = CGFloat(providers.firstIndex(of: drag.provider) ?? 0)
        let listHeight = CGFloat(providers.count) * rowHeight
        var order = providers
        order.move(drag.provider, to: drag.target(in: providers))

        return GeometryReader { geo in
            ZStack(alignment: .top) {
                ForEach(providers) { provider in
                    let isDragged = provider == drag.provider
                    let slot = CGFloat(order.firstIndex(of: provider) ?? 0)
                    ProviderDragHeader(provider: provider)
                        .padding(.horizontal, 10)
                        .frame(height: rowHeight - 6)
                        .groupCardStyle()
                        .background(BrandPalette.windowBackground, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .shadow(color: .black.opacity(isDragged ? 0.25 : 0), radius: 6, y: 2)
                        .offset(y: isDragged
                            ? min(max(start * rowHeight + drag.translation, 0), listHeight - rowHeight)
                            : slot * rowHeight)
                        .animation(isDragged ? nil : .snappy(duration: 0.2), value: slot)
                        .zIndex(isDragged ? 1 : 0)
                }
            }
            .padding(.horizontal, 12)
            // Line the grabbed row up with the pointer, as far as the list still fits.
            .offset(y: max(0, min(drag.startY - (start + 0.5) * rowHeight, geo.size.height - listHeight)))
        }
        .background(BrandPalette.windowBackground)
        .allowsHitTesting(false)
    }
}

/// Provider header with a grip, used for the panel's groups and for the rows shown while dragging.
struct ProviderDragHeader: View {
    let provider: ProviderKind

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(BrandPalette.ink(0.35))
            ProviderSectionHeader(provider: provider, title: provider.displayName)
        }
        .contentShape(Rectangle())
    }
}
