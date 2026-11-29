import SwiftUI
import LocalUsageCore

/// Thin capsule progress bar (OpenUsage-style).
struct UsageBar: View {
    let fraction: Double
    var tint: Color = BrandPalette.usageBar
    var height: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let clamped = min(1, max(0, fraction))
            ZStack(alignment: .leading) {
                Capsule().fill(BrandPalette.ink(0.10))
                if clamped > 0 {
                    Capsule()
                        .fill(tint)
                        .frame(width: max(height, geo.size.width * clamped))
                }
            }
        }
        .frame(height: height)
    }
}

/// Circular share ring with a monochrome symbol in the middle.
struct UsageRing: View {
    let fraction: Double
    var tint: Color = BrandPalette.usageBar
    let symbol: String
    var size: CGFloat = 36

    var body: some View {
        let clamped = min(1, max(0, fraction))
        ZStack {
            Circle()
                .stroke(BrandPalette.ink(0.10), lineWidth: 3.5)
            Circle()
                .trim(from: 0, to: clamped)
                .stroke(tint, style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Image(systemName: symbol)
                .font(.system(size: size * 0.36, weight: .medium))
                .foregroundStyle(BrandPalette.ink(0.75))
        }
        .frame(width: size, height: size)
    }
}

/// `Label | bar | value | secondary` row used inside group cards. Pass `fraction: nil` for text-only rows.
struct MetricRow: View {
    let label: String
    var fraction: Double? = nil
    let value: String
    var secondary: String? = nil
    var valueTint: Color = BrandPalette.textPrimary

    var body: some View {
        HStack(spacing: 10) {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundStyle(BrandPalette.ink(0.78))
                .lineLimit(1)
            Spacer(minLength: 8)
            if let fraction {
                UsageBar(fraction: fraction)
                    .frame(width: 92)
            }
            HStack(spacing: 4) {
                Text(value)
                    .foregroundStyle(valueTint)
                if let secondary {
                    Text("·").foregroundStyle(BrandPalette.labelMuted)
                    Text(secondary).foregroundStyle(BrandPalette.labelMuted)
                }
            }
            .font(.system(size: 12, weight: .medium).monospacedDigit())
            .lineLimit(1)
            .frame(minWidth: fraction == nil ? nil : 110, alignment: .trailing)
        }
    }
}

/// Small rectangular badge chip ("Max 20x" style).
struct BadgeChip: View {
    let text: String
    var tint: Color? = nil

    var body: some View {
        Text(text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(tint ?? BrandPalette.ink(0.62))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .padding(.vertical, 1.5)
            .background(
                (tint?.opacity(0.14) ?? BrandPalette.ink(0.08)),
                in: RoundedRectangle(cornerRadius: 4, style: .continuous)
            )
    }
}

/// Capsule segmented control with a sliding selected pill.
struct PillSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    let options: [(value: Value, label: String)]
    var fontSize: CGFloat = 12.5
    var height: CGFloat = 28

    @Namespace private var pillNamespace
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options.indices, id: \.self) { idx in
                let option = options[idx]
                let isSelected = option.value == selection
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) { selection = option.value }
                } label: {
                    Text(option.label)
                        .font(.system(size: fontSize, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(isSelected ? BrandPalette.textPrimary : BrandPalette.labelMuted)
                        .lineLimit(1)
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity)
                        .frame(height: height - 4)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(colorScheme == .dark ? BrandPalette.ink(0.14) : Color.white)
                                    .shadow(color: .black.opacity(colorScheme == .dark ? 0 : 0.12), radius: 2, y: 1)
                                    .matchedGeometryEffect(id: "pill", in: pillNamespace)
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(BrandPalette.ink(0.06), in: Capsule())
    }
}

/// Round icon-only button used in footers and action bars.
struct CircleIconButton: View {
    let systemName: String
    let help: String
    var size: CGFloat = 28
    var isBusy: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            ZStack {
                if isBusy {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                } else {
                    Image(systemName: systemName)
                        .font(.system(size: size * 0.42, weight: .medium))
                        .foregroundStyle(BrandPalette.ink(0.78))
                }
            }
            .frame(width: size, height: size)
            .background(BrandPalette.ink(0.08), in: Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
    }
}

struct SectionLabel: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(BrandPalette.sectionLabel)
    }
}

/// Bold provider title with its monochrome symbol on the right.
struct ProviderSectionHeader: View {
    let provider: ProviderKind
    let title: String

    var body: some View {
        HStack {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(BrandPalette.textPrimary)
            Spacer()
            Image(systemName: BrandPalette.symbol(for: provider))
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(BrandPalette.ink(0.6))
        }
    }
}

extension View {
    /// Inner group container used for OpenUsage-style account cards.
    func groupCardStyle(cornerRadius: CGFloat = 10) -> some View {
        background(BrandPalette.groupFill, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(BrandPalette.ink(0.06), lineWidth: 1)
            )
    }
}
