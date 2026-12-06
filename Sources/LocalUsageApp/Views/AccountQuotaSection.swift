import SwiftUI
import LocalUsageCore

/// 5-hour and weekly limits for one Claude or AGY account.
struct AccountQuotaSection: View {
    let provider: ProviderKind
    let blocked: Bool
    let quota: AccountQuota?
    var embedded: Bool = false

    @Environment(\.appLanguage) private var language

    private var t: L10n { L10n(language) }

    var body: some View {
        if blocked {
            framed { noteLabel(t.quotaAccessAlertMessage) }
        } else if let quota, quota.note != nil || !quota.windows.isEmpty {
            framed { quotaBody(quota) }
        }
    }

    private func quotaBody(_ quota: AccountQuota) -> some View {
        let accent = BrandPalette.color(for: provider)
        return VStack(alignment: .leading, spacing: embedded ? 8 : 10) {
            if let note = quota.note {
                noteLabel(t.quotaNote(note))
            }
            ForEach(quota.windows) { window in
                let remaining = remainingFraction(window.usedFraction)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Text(t.quotaWindowTitle(window.id))
                            .font(.system(size: embedded ? 11.5 : 12.5))
                            .foregroundStyle(BrandPalette.ink(0.78))
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(t.quotaRemaining(Int((remaining * 100).rounded())))
                            .font(.system(size: embedded ? 11.5 : 12.5, weight: .medium).monospacedDigit())
                            .foregroundStyle(remainingColor(remaining))
                    }
                    UsageBar(fraction: remaining, tint: accent, height: embedded ? 4 : 6)
                    if let resetsAt = window.resetsAt {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            Text(t.quotaResets(in: t.quotaResetInterval(until: resetsAt, now: context.date)))
                                .font(.system(size: 10).monospacedDigit())
                                .foregroundStyle(BrandPalette.labelMuted)
                                .lineLimit(1)
                        }
                    }
                }
            }
        }
    }

    private func noteLabel(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.system(size: embedded ? 11 : 12))
            .foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func framed<Inner: View>(@ViewBuilder _ inner: () -> Inner) -> some View {
        if embedded {
            inner()
        } else {
            inner()
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(cornerRadius: 12)
        }
    }

    private func remainingFraction(_ usedFraction: Double) -> Double {
        1 - min(1, max(0, usedFraction))
    }

    private func remainingColor(_ remaining: Double) -> Color {
        remaining <= 0.2
            ? Color(red: 0.90, green: 0.33, blue: 0.28)
            : Color(red: 0.30, green: 0.69, blue: 0.40)
    }
}
