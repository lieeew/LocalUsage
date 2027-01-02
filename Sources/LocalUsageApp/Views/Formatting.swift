import AppKit
import SwiftUI
import LocalUsageCore

enum UsageFormat {
    private static let currencyFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .currency
        f.currencySymbol = "$"
        f.locale = Locale(identifier: "en_US_POSIX")
        f.minimumFractionDigits = 2
        f.maximumFractionDigits = 2
        return f
    }()

    private static let intFormatter: NumberFormatter = {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()

    static func cost(_ value: Double, hasCost: Bool = true) -> String {
        guard hasCost else { return "—" }
        if value < 0.005 && value > 0 {
            return "<$0.01"
        }
        return currencyFormatter.string(from: NSNumber(value: value)) ?? String(format: "$%.2f", value)
    }

    static func compactTokens(_ count: Int64) -> String {
        let absVal = Double(max(0, count))
        if absVal >= 1_000_000_000 {
            let v = absVal / 1_000_000_000.0
            return v >= 100 ? String(format: "%.0fB", v) : String(format: "%.1fB", v)
        }
        if absVal >= 1_000_000 {
            let v = absVal / 1_000_000.0
            return v >= 100 ? String(format: "%.0fM", v) : String(format: "%.1fM", v)
        }
        if absVal >= 1_000 {
            let v = absVal / 1_000.0
            return v >= 100 ? String(format: "%.0fK", v) : String(format: "%.1fK", v)
        }
        return "\(max(0, count))"
    }

    static func exactInt(_ count: Int64) -> String {
        intFormatter.string(from: NSNumber(value: count)) ?? "\(count)"
    }

    static func relativeTime(_ date: Date?, language: AppLanguage = .systemDefault()) -> String {
        guard let date else { return language == .zhHans ? "未刷新" : "Not refreshed" }
        let sec = Int(Date().timeIntervalSince(date))
        if sec < 5 { return language == .zhHans ? "刚刚" : "Just now" }
        if sec < 60 { return language == .zhHans ? "\(sec)秒前" : "\(sec)s ago" }
        let min = sec / 60
        if min < 60 { return language == .zhHans ? "\(min)分钟前" : "\(min)m ago" }
        return (Calendar.current.isDateInToday(date) ? clockFormatter : dayClockFormatter).string(from: date)
    }

    static func dayClock(_ date: Date) -> String {
        dayClockFormatter.string(from: date)
    }

    private static let clockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "HH:mm"
        return df
    }()

    private static let dayClockFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "M/d HH:mm"
        return df
    }()
}

enum BrandPalette {
    /// Signature ocean teal matching the reference 30-day bar chart.
    static let overviewTeal = Color(red: 0.20, green: 0.58, blue: 0.72)
    static let claudeAccent = Color(red: 0.87, green: 0.49, blue: 0.35)
    static let claudeSecondary = Color(red: 0.94, green: 0.67, blue: 0.36)
    static let codexAccent = Color(red: 0.06, green: 0.64, blue: 0.50)
    static let openCodeAccent = Color(red: 0.88, green: 0.38, blue: 0.58)
    static let agyAccent = Color(red: 0.22, green: 0.66, blue: 0.84)
    static let agySecondary = Color(red: 0.34, green: 0.80, blue: 0.76)
    static let cursorAccent = Color(red: 0.58, green: 0.48, blue: 0.95)

    // Surfaces & text adapt to light / dark appearance; brand accents stay fixed.
    static let windowBackground = dynamic(light: NSColor(white: 0.965, alpha: 1), dark: NSColor(white: 0.115, alpha: 1))
    static let cardFill = dynamic(light: NSColor(white: 1.0, alpha: 1), dark: NSColor(white: 0.155, alpha: 1))
    static let cardGradientTop = cardFill
    static let cardGradientBottom = cardFill
    static let tooltipFill = dynamic(light: NSColor(white: 1.0, alpha: 0.98), dark: NSColor(white: 0.19, alpha: 0.97))
    static let textPrimary = dynamic(light: NSColor(white: 0.0, alpha: 0.86), dark: NSColor(white: 1.0, alpha: 0.92))
    static let cardBorder = ink(0.07)
    static let labelMuted = ink(0.55)
    static let sectionLabel = ink(0.5)
    /// Inner group containers (OpenUsage-style account cards, stat boxes).
    static let groupFill = ink(0.04)
    /// Uniform fill for usage bars and share rings.
    static let usageBar = Color(red: 0.26, green: 0.54, blue: 0.96)

    static let tokenInput = Color(red: 0.30, green: 0.72, blue: 0.90)
    static let tokenOutput = Color(red: 0.92, green: 0.54, blue: 0.36)
    static let tokenCacheRead = Color(red: 0.44, green: 0.82, blue: 0.60)
    static let tokenCacheWrite = Color(red: 0.72, green: 0.56, blue: 0.94)

    /// Foreground "ink" at the given opacity: white on dark backgrounds, black on light ones.
    static func ink(_ opacity: Double) -> Color {
        dynamic(light: NSColor(white: 0.0, alpha: opacity), dark: NSColor(white: 1.0, alpha: opacity))
    }

    private static func dynamic(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    static func color(for provider: ProviderKind) -> Color {
        switch provider {
        case .claude: return claudeAccent
        case .codex: return codexAccent
        case .opencode: return openCodeAccent
        case .antigravity: return agyAccent
        case .cursor: return cursorAccent
        }
    }

    private static let seriesPalette: [Color] = [
        Color(red: 0.88, green: 0.49, blue: 0.35), // Claude 1
        Color(red: 0.95, green: 0.70, blue: 0.33), // Claude 2
        Color(red: 0.22, green: 0.66, blue: 0.84), // AGY 1
        Color(red: 0.30, green: 0.80, blue: 0.70), // AGY 2
        Color(red: 0.58, green: 0.48, blue: 0.95), // Cursor
        Color(red: 0.85, green: 0.44, blue: 0.68),
        Color(red: 0.46, green: 0.78, blue: 0.42)
    ]

    static func seriesColor(index: Int) -> Color {
        seriesPalette[abs(index) % seriesPalette.count]
    }
}

struct CardStyle: ViewModifier {
    var cornerRadius: CGFloat = 12

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(BrandPalette.cardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(BrandPalette.cardBorder, lineWidth: 1)
            )
    }
}

extension View {
    func cardStyle(cornerRadius: CGFloat = 12) -> some View {
        modifier(CardStyle(cornerRadius: cornerRadius))
    }
}
