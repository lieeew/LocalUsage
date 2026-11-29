import AppKit
import SwiftUI
import LocalUsageCore

// MARK: - Palette

enum ReportPalette {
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

// MARK: - Small components

struct DeltaPill: View {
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
struct CountingText: View, Animatable {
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

struct RevealModifier: ViewModifier {
    let index: Int
    let revealed: Bool

    func body(content: Content) -> some View {
        content
            .opacity(revealed ? 1 : 0)
            .offset(y: revealed ? 0 : 14)
            .animation(.spring(response: 0.5, dampingFraction: 0.85).delay(0.1 + Double(index) * 0.08), value: revealed)
    }
}

extension View {
    func reveal(_ index: Int, _ revealed: Bool) -> some View {
        modifier(RevealModifier(index: index, revealed: revealed))
    }
}

struct DashedLine: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.midY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.midY))
        return p
    }
}

/// Paper rectangle with one torn (randomly jagged) edge; deterministic so the edge doesn't flicker.
struct TornEdgeShape: Shape {
    var amplitude: CGFloat
    var jaggedTop: Bool

    var animatableData: CGFloat {
        get { amplitude }
        set { amplitude = newValue }
    }

    func path(in rect: CGRect) -> Path {
        var rng = SeededGenerator(seed: 0x9E37_79B9_7F4A_7C15)
        let count = max(2, Int(rect.width / 7))
        let xs = (0...count).map { rect.minX + rect.width * CGFloat($0) / CGFloat(count) }
        let jag = xs.map { _ in CGFloat.random(in: 0..<1, using: &rng) * amplitude }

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
struct ZigZagBottomShape: Shape {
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
struct Barcode: Shape {
    let seed: String

    func path(in rect: CGRect) -> Path {
        var rng = SeededGenerator(seed: seed)
        var p = Path()
        var x = rect.minX
        while x < rect.maxX {
            let bar = CGFloat(Int.random(in: 1...3, using: &rng))
            let gap = CGFloat(Int.random(in: 1...3, using: &rng))
            p.addRect(CGRect(x: x, y: rect.minY, width: min(bar, rect.maxX - x), height: rect.height))
            x += bar + gap
        }
        return p
    }
}

/// Deterministic LCG so decorative randomness (torn edges, barcode, almanac) is stable across redraws.
struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    init(seed: String) {
        self.init(seed: seed.unicodeScalars.reduce(UInt64(5381)) { ($0 << 5) &+ $0 &+ UInt64($1.value) })
    }

    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state
    }
}
