import SwiftUI
import LocalUsageCore

struct BindingStrip: View {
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

struct CalendarSheet: View {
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
        var rng = SeededGenerator(seed: report.dateKey)
        return HStack(spacing: 18) {
            almanacTag(t.reportAlmanacDo, t.reportAlmanacGoods.randomElement(using: &rng) ?? "", color: ReportPalette.down)
            almanacTag(t.reportAlmanacDont, t.reportAlmanacBads.randomElement(using: &rng) ?? "", color: ReportPalette.calendarRed)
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
