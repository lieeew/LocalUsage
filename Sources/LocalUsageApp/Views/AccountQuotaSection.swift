import SwiftUI
import LocalUsageCore

/// 5-hour and weekly limits for one Claude or AGY account, with its LocalUsage sign-in.
struct AccountQuotaSection: View {
    let store: UsageStore
    let source: TrackedSource
    var embedded: Bool = false

    @Environment(\.appLanguage) private var language

    private var t: L10n { L10n(language) }

    var body: some View {
        if let reason = store.quotaAccessBlockReason {
            framed { noteLabel(t.quotaAccessAlertMessage(for: reason)) }
        } else if let quota = store.quotaBySourceID[source.id] {
            framed { quotaBody(quota) }
        }
    }

    private func quotaBody(_ quota: AccountQuota) -> some View {
        let accent = BrandPalette.color(for: source.provider)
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
            AccountLoginControl(store: store, source: source)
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

/// Sign in, sign in again, or sign out of one source's LocalUsage login. Sign Out is only offered
/// where the sign-in is managed (Settings), not on the limits card.
struct AccountLoginControl: View {
    let store: UsageStore
    let source: TrackedSource
    var offersSignOut: Bool = false

    @Environment(\.appLanguage) private var language

    private var t: L10n { L10n(language) }

    var body: some View {
        let quota = store.quotaBySourceID[source.id]
        HStack(spacing: 8) {
            if store.signingInSourceIDs.contains(source.id) {
                ProgressView().controlSize(.mini)
                caption(t.signInWaiting)
                Spacer(minLength: 4)
                Button(t.signInCancelButton) { store.cancelSignIn(sourceID: source.id) }
            } else if let quota, quota.isSignedIn {
                caption(quota.email ?? t.signedInFallbackLabel)
                Spacer(minLength: 4)
                if quota.note == .expired {
                    Button(t.signInAgainButton) { store.signIn(source: source) }
                }
                if offersSignOut {
                    Button(t.signOutButton) { store.signOut(source: source) }
                }
            } else if quota != nil {
                Spacer(minLength: 0)
                Button(t.signInButton) { store.signIn(source: source) }
                    .buttonStyle(.borderedProminent)
            }
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func caption(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(BrandPalette.labelMuted)
            .lineLimit(1)
            .truncationMode(.middle)
    }
}
