import SwiftUI
import LocalUsageCore

/// Pure-vector brand icons for Claude, OpenAI Codex, opencode, Antigravity (AGY), and Cursor.
/// All marks share a normalized 100×100 coordinate grid (~80% optical height) so they
/// align uniformly across the sidebar, cards, settings, and menu bar popover.
struct ProviderIconView: View {
    let provider: ProviderKind
    var size: CGFloat = 16
    var muted: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        iconContent
            .frame(width: size, height: size)
            .compositingGroup()
            .saturation(muted ? 0.35 : 1.0)
            .opacity(muted ? 0.55 : 1.0)
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var iconContent: some View {
        switch provider {
        case .claude:
            ClaudeMarkShape()
                .fill(Color(red: 0.851, green: 0.467, blue: 0.341)) // Anthropic #D97757
        case .codex:
            OpenAIMarkShape()
                .fill(BrandPalette.textPrimary, style: FillStyle(eoFill: true))
        case .opencode:
            OpenCodeMark()
        case .antigravity:
            antigravityIcon
        case .cursor:
            CursorCubeIcon(isDark: colorScheme == .dark)
        }
    }

    /// Google Antigravity 4-color gradient arch matching Antigravity.app's icon.
    private var antigravityIcon: some View {
        GeometryReader { geo in
            let s = min(geo.size.width, geo.size.height)
            ZStack {
                Color(red: 0.192, green: 0.525, blue: 1.0) // #3186FF Google Blue base

                // Upper-right coral red (#FC413D)
                RadialGradient(
                    colors: [
                        Color(red: 0.988, green: 0.255, blue: 0.239),
                        Color(red: 0.988, green: 0.255, blue: 0.239).opacity(0)
                    ],
                    center: UnitPoint(x: 0.72, y: 0.27),
                    startRadius: s * 0.04,
                    endRadius: s * 0.46
                )

                // Top apex golden yellow (#FBBC04)
                RadialGradient(
                    colors: [
                        Color(red: 0.984, green: 0.737, blue: 0.016),
                        Color(red: 0.984, green: 0.737, blue: 0.016).opacity(0)
                    ],
                    center: UnitPoint(x: 0.48, y: 0.14),
                    startRadius: s * 0.03,
                    endRadius: s * 0.36
                )

                // Upper-left Google green (#00B95C)
                RadialGradient(
                    colors: [
                        Color(red: 0.0, green: 0.725, blue: 0.361),
                        Color(red: 0.0, green: 0.725, blue: 0.361).opacity(0)
                    ],
                    center: UnitPoint(x: 0.25, y: 0.38),
                    startRadius: s * 0.04,
                    endRadius: s * 0.42
                )

                // Reinforce crisp Google blue across inner arch & lower legs
                RadialGradient(
                    colors: [
                        Color(red: 0.192, green: 0.525, blue: 1.0).opacity(0.95),
                        Color(red: 0.192, green: 0.525, blue: 1.0).opacity(0)
                    ],
                    center: UnitPoint(x: 0.50, y: 0.66),
                    startRadius: s * 0.06,
                    endRadius: s * 0.48
                )
            }
            .mask(AntigravityMarkShape())
        }
    }
}

// MARK: - Normalized 100×100 Coordinate Helper

struct IconCoordSpace {
    let originX: CGFloat
    let originY: CGFloat
    let scale: CGFloat

    init(in rect: CGRect) {
        let side = min(rect.width, rect.height)
        self.scale = side / 100.0
        self.originX = rect.midX - side / 2.0
        self.originY = rect.midY - side / 2.0
    }

    func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
        CGPoint(x: originX + x * scale, y: originY + y * scale)
    }

    func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
        CGRect(origin: pt(x, y), size: CGSize(width: width * scale, height: height * scale))
    }
}

// MARK: - opencode Mark

/// opencode's upright frame with its lower half filled in a lighter tone.
private struct OpenCodeMark: View {
    var body: some View {
        ZStack {
            OpenCodeFrameShape()
                .fill(BrandPalette.textPrimary, style: FillStyle(eoFill: true))
            OpenCodeCoreShape()
                .fill(BrandPalette.textPrimary.opacity(0.35))
        }
    }
}

private struct OpenCodeFrameShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = IconCoordSpace(in: rect)
        var p = Path()
        p.addRect(c.rect(18, 10, 64, 80))
        p.addRect(c.rect(34, 26, 32, 48))
        return p
    }
}

private struct OpenCodeCoreShape: Shape {
    func path(in rect: CGRect) -> Path {
        Path(IconCoordSpace(in: rect).rect(34, 42, 32, 32))
    }
}

// MARK: - Claude Starburst Shape

private struct ClaudeMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = IconCoordSpace(in: rect)
        var p = Path()

        p.move(to: c.pt(25.7146, 63.2153))
        p.addLine(to: c.pt(41.4393, 54.3917))
        p.addLine(to: c.pt(41.7025, 53.6226))
        p.addLine(to: c.pt(41.4393, 53.1976))
        p.addLine(to: c.pt(40.6705, 53.1976))
        p.addLine(to: c.pt(38.0394, 53.0359))
        p.addLine(to: c.pt(29.0540, 52.7929))
        p.addLine(to: c.pt(21.2624, 52.4691))
        p.addLine(to: c.pt(13.7134, 52.0644))
        p.addLine(to: c.pt(11.8111, 51.6594))
        p.addLine(to: c.pt(10.0303, 49.3118))
        p.addLine(to: c.pt(10.2123, 48.1380))
        p.addLine(to: c.pt(11.8111, 47.0657))
        p.addLine(to: c.pt(14.0981, 47.2681))
        p.addLine(to: c.pt(19.1574, 47.6119))
        p.addLine(to: c.pt(26.7467, 48.1380))
        p.addLine(to: c.pt(32.2516, 48.4618))
        p.addLine(to: c.pt(40.4073, 49.3118))
        p.addLine(to: c.pt(41.7025, 49.3118))
        p.addLine(to: c.pt(41.8846, 48.7857))
        p.addLine(to: c.pt(41.4393, 48.4618))
        p.addLine(to: c.pt(41.0955, 48.1380))
        p.addLine(to: c.pt(33.2430, 42.8155))
        p.addLine(to: c.pt(24.7432, 37.1894))
        p.addLine(to: c.pt(20.2909, 33.9513))
        p.addLine(to: c.pt(17.8824, 32.3119))
        p.addLine(to: c.pt(16.6684, 30.7740))
        p.addLine(to: c.pt(16.1422, 27.4147))
        p.addLine(to: c.pt(18.3280, 25.0062))
        p.addLine(to: c.pt(21.2624, 25.2088))
        p.addLine(to: c.pt(22.0112, 25.4112))
        p.addLine(to: c.pt(24.9861, 27.6979))
        p.addLine(to: c.pt(31.3407, 32.6160))
        p.addLine(to: c.pt(39.6381, 38.7273))
        p.addLine(to: c.pt(40.8525, 39.7391))
        p.addLine(to: c.pt(41.3381, 39.3950))
        p.addLine(to: c.pt(41.3990, 39.1523))
        p.addLine(to: c.pt(40.8525, 38.2415))
        p.addLine(to: c.pt(36.3394, 30.0858))
        p.addLine(to: c.pt(31.5227, 21.7883))
        p.addLine(to: c.pt(29.3775, 18.3478))
        p.addLine(to: c.pt(28.8110, 16.2837))
        p.addCurve(
            to: c.pt(28.4669, 13.8549),
            control1: c.pt(28.6087, 15.4334),
            control2: c.pt(28.4669, 14.7252)
        )
        p.addLine(to: c.pt(30.9563, 10.4753))
        p.addLine(to: c.pt(32.3321, 10.0303))
        p.addLine(to: c.pt(35.6515, 10.4756))
        p.addLine(to: c.pt(37.0479, 11.6897))
        p.addLine(to: c.pt(39.1120, 16.4052))
        p.addLine(to: c.pt(42.4513, 23.8327))
        p.addLine(to: c.pt(47.6321, 33.9313))
        p.addLine(to: c.pt(49.1500, 36.9265))
        p.addLine(to: c.pt(49.9594, 39.6991))
        p.addLine(to: c.pt(50.2632, 40.5491))
        p.addLine(to: c.pt(50.7894, 40.5491))
        p.addLine(to: c.pt(50.7894, 40.0632))
        p.addLine(to: c.pt(51.2141, 34.3766))
        p.addLine(to: c.pt(52.0035, 27.3944))
        p.addLine(to: c.pt(52.7726, 18.4087))
        p.addLine(to: c.pt(53.0358, 15.8793))
        p.addLine(to: c.pt(54.2905, 12.8435))
        p.addLine(to: c.pt(56.7795, 11.2041))
        p.addLine(to: c.pt(58.7224, 12.1350))
        p.addLine(to: c.pt(60.3212, 14.4220))
        p.addLine(to: c.pt(60.0986, 15.8990))
        p.addLine(to: c.pt(59.1474, 22.0718))
        p.addLine(to: c.pt(57.2857, 31.7458))
        p.addLine(to: c.pt(56.0713, 38.2218))
        p.addLine(to: c.pt(56.7795, 38.2218))
        p.addLine(to: c.pt(57.5892, 37.4121))
        p.addLine(to: c.pt(60.8677, 33.0610))
        p.addLine(to: c.pt(66.3723, 26.1800))
        p.addLine(to: c.pt(68.8010, 23.4480))
        p.addLine(to: c.pt(71.6342, 20.4325))
        p.addLine(to: c.pt(73.4556, 18.9957))
        p.addLine(to: c.pt(76.8962, 18.9957))
        p.addLine(to: c.pt(79.4255, 22.7601))
        p.addLine(to: c.pt(78.2926, 26.6456))
        p.addLine(to: c.pt(74.7509, 31.1384))
        p.addLine(to: c.pt(71.8163, 34.9430))
        p.addLine(to: c.pt(67.6070, 40.6097))
        p.addLine(to: c.pt(64.9758, 45.1431))
        p.addLine(to: c.pt(65.2188, 45.5072))
        p.addLine(to: c.pt(65.8464, 45.4466))
        p.addLine(to: c.pt(75.3580, 43.4228))
        p.addLine(to: c.pt(80.4984, 42.4917))
        p.addLine(to: c.pt(86.6304, 41.4393))
        p.addLine(to: c.pt(89.4033, 42.7346))
        p.addLine(to: c.pt(89.7065, 44.0502))
        p.addLine(to: c.pt(88.6135, 46.7419))
        p.addLine(to: c.pt(82.0566, 48.3607))
        p.addLine(to: c.pt(74.3662, 49.8989))
        p.addLine(to: c.pt(62.9118, 52.6109))
        p.addLine(to: c.pt(62.7700, 52.7121))
        p.addLine(to: c.pt(62.9321, 52.9144))
        p.addLine(to: c.pt(68.0925, 53.4000))
        p.addLine(to: c.pt(70.2987, 53.5214))
        p.addLine(to: c.pt(75.7021, 53.5214))
        p.addLine(to: c.pt(85.7601, 54.2702))
        p.addLine(to: c.pt(88.3912, 56.0108))
        p.addLine(to: c.pt(89.9697, 58.1358))
        p.addLine(to: c.pt(89.7065, 59.7545))
        p.addLine(to: c.pt(85.6589, 61.8189))
        p.addLine(to: c.pt(80.1949, 60.5236))
        p.addLine(to: c.pt(67.4452, 57.4881))
        p.addLine(to: c.pt(63.0735, 56.3952))
        p.addLine(to: c.pt(62.4665, 56.3952))
        p.addLine(to: c.pt(62.4665, 56.7596))
        p.addLine(to: c.pt(66.1093, 60.3213))
        p.addLine(to: c.pt(72.7877, 66.3523))
        p.addLine(to: c.pt(81.1461, 74.1236))
        p.addLine(to: c.pt(81.5707, 76.0462))
        p.addLine(to: c.pt(80.4984, 77.5638))
        p.addLine(to: c.pt(79.3649, 77.4021))
        p.addLine(to: c.pt(72.0186, 71.8772))
        p.addLine(to: c.pt(69.1854, 69.3879))
        p.addLine(to: c.pt(62.7700, 63.9844))
        p.addLine(to: c.pt(62.3453, 63.9844))
        p.addLine(to: c.pt(62.3453, 64.5509))
        p.addLine(to: c.pt(63.8223, 66.7164))
        p.addLine(to: c.pt(71.6342, 78.4544))
        p.addLine(to: c.pt(72.0389, 82.0567))
        p.addLine(to: c.pt(71.4725, 83.2308))
        p.addLine(to: c.pt(69.4487, 83.9390))
        p.addLine(to: c.pt(67.2222, 83.5340))
        p.addLine(to: c.pt(62.6485, 77.1189))
        p.addLine(to: c.pt(57.9333, 69.8937))
        p.addLine(to: c.pt(54.1284, 63.4177))
        p.addLine(to: c.pt(53.6631, 63.6809))
        p.addLine(to: c.pt(51.4167, 87.8651))
        p.addLine(to: c.pt(50.3644, 89.0995))
        p.addLine(to: c.pt(47.9356, 90.0303))
        p.addLine(to: c.pt(45.9121, 88.4924))
        p.addLine(to: c.pt(44.8392, 86.0031))
        p.addLine(to: c.pt(45.9118, 81.0852))
        p.addLine(to: c.pt(47.2071, 74.6701))
        p.addLine(to: c.pt(48.2594, 69.5699))
        p.addLine(to: c.pt(49.2106, 63.2356))
        p.addLine(to: c.pt(49.7773, 61.1310))
        p.addLine(to: c.pt(49.7367, 60.9892))
        p.addLine(to: c.pt(49.2715, 61.0498))
        p.addLine(to: c.pt(44.4954, 67.6070))
        p.addLine(to: c.pt(37.2300, 77.4224))
        p.addLine(to: c.pt(31.4825, 83.5746))
        p.addLine(to: c.pt(30.1063, 84.1211))
        p.addLine(to: c.pt(27.7181, 82.8864))
        p.addLine(to: c.pt(27.9408, 80.6805))
        p.addLine(to: c.pt(29.2763, 78.7177))
        p.addLine(to: c.pt(37.2297, 68.5988))
        p.addLine(to: c.pt(42.0260, 62.3248))
        p.addLine(to: c.pt(45.1227, 58.7025))
        p.addLine(to: c.pt(45.1024, 58.1760))
        p.addLine(to: c.pt(44.9204, 58.1760))
        p.addLine(to: c.pt(23.7917, 71.8975))
        p.addLine(to: c.pt(20.0274, 72.3831))
        p.addLine(to: c.pt(18.4083, 70.8655))
        p.addLine(to: c.pt(18.6106, 68.3761))
        p.addLine(to: c.pt(19.3798, 67.5664))
        p.addLine(to: c.pt(25.7343, 63.1950))
        p.closeSubpath()

        return p
    }
}

// MARK: - Antigravity Arch Shape

private struct AntigravityMarkShape: Shape {
    func path(in rect: CGRect) -> Path {
        let c = IconCoordSpace(in: rect)
        var p = Path()

        p.move(to: c.pt(85.2843, 88.0301))
        p.addCurve(
            to: c.pt(90.7389, 82.5755),
            control1: c.pt(90.1329, 91.6664),
            control2: c.pt(97.4057, 89.2422)
        )
        p.addCurve(
            to: c.pt(50.1329, 9.84827),
            control1: c.pt(70.7389, 63.1816),
            control2: c.pt(74.9813, 9.84827)
        )
        p.addCurve(
            to: c.pt(9.52673, 82.5755),
            control1: c.pt(25.2843, 9.84827),
            control2: c.pt(29.5267, 63.1816)
        )
        p.addCurve(
            to: c.pt(14.9813, 88.0301),
            control1: c.pt(2.25402, 89.8483),
            control2: c.pt(10.1328, 91.6664)
        )
        p.addCurve(
            to: c.pt(50.1329, 52.8786),
            control1: c.pt(33.7692, 75.3028),
            control2: c.pt(32.5571, 52.8786)
        )
        p.addCurve(
            to: c.pt(85.2843, 88.0301),
            control1: c.pt(67.7086, 52.8786),
            control2: c.pt(66.4965, 75.3028)
        )
        p.closeSubpath()

        return p
    }
}

// MARK: - Cursor 3D Isometric Cube Icon

/// Faceted 3D isometric cube matching Cursor.app's official logo, with calibrated
/// neutral tones for both light and dark macOS appearances.
private struct CursorCubeIcon: View {
    let isDark: Bool

    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size)
            let c = IconCoordSpace(in: rect)

            let top = c.pt(50.0, 8.0)
            let topRight = c.pt(86.37, 29.0)
            let bottomRight = c.pt(86.37, 71.0)
            let bottom = c.pt(50.0, 92.0)
            let bottomLeft = c.pt(13.63, 71.0)
            let topLeft = c.pt(13.63, 29.0)
            let center = c.pt(50.0, 50.0)
            let topMid = c.pt(50.0, 29.0)

            func polygon(_ points: [CGPoint]) -> Path {
                var path = Path()
                guard let first = points.first else { return path }
                path.move(to: first)
                for pt in points.dropFirst() {
                    path.addLine(to: pt)
                }
                path.closeSubpath()
                return path
            }

            // 1. Upper-left back cavity wall
            context.fill(
                polygon([topLeft, top, topMid]),
                with: .color(isDark ? Color(white: 0.56) : Color(white: 0.54))
            )
            // 2. Upper-right deep shadow cavity wall
            context.fill(
                polygon([top, topRight, topMid]),
                with: .color(isDark ? Color(white: 0.22) : Color(white: 0.11))
            )
            // 3. Left vertical outer wall
            context.fill(
                polygon([topLeft, bottomLeft, center]),
                with: .color(isDark ? Color(white: 0.34) : Color(white: 0.28))
            )
            // 4. Bottom-left recessed floor
            context.fill(
                polygon([bottomLeft, bottom, center]),
                with: .color(isDark ? Color(white: 0.62) : Color(white: 0.64))
            )
            // 5. Right vertical back wall
            context.fill(
                polygon([topRight, bottomRight, bottom]),
                with: .color(isDark ? Color(white: 0.24) : Color(white: 0.16))
            )
            // 6. Iconic bright upper cursor-arrow face
            context.fill(
                polygon([topLeft, topRight, center]),
                with: .color(Color.white)
            )
            // 7. Soft silver lower-right cursor-arrow face
            context.fill(
                polygon([topRight, bottom, center]),
                with: .color(isDark ? Color(white: 0.84) : Color(white: 0.89))
            )

            // Subtle outer rim so light facets stay crisp on white cards and dark facets on dark cards.
            let hex = polygon([top, topRight, bottomRight, bottom, bottomLeft, topLeft])
            let strokeWidth = max(0.5, min(size.width, size.height) * 0.032)
            context.stroke(
                hex,
                with: .color(isDark ? Color.white.opacity(0.24) : Color.black.opacity(0.20)),
                style: StrokeStyle(lineWidth: strokeWidth, lineJoin: .round)
            )
        }
    }
}
