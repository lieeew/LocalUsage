import SwiftUI
import LocalUsageCore

/// A source's 5-hour / weekly limits: read live once the user turned that on, otherwise whatever its
/// own logs recorded.
struct SourceLimitsSection: View {
    let store: UsageStore
    let snapshot: SourceUsageSnapshot
    var embedded: Bool = false

    var body: some View {
        if snapshot.source.readsAccountLimits {
            AccountQuotaSection(store: store, source: snapshot.source, embedded: embedded)
        } else if let limits = snapshot.recordedLimits {
            RecordedLimitsSection(limits: limits, provider: snapshot.source.provider, embedded: embedded)
        }
    }
}

/// Live limits for one account, with its LocalUsage sign-in.
private struct AccountQuotaSection: View {
    let store: UsageStore
    let source: TrackedSource
    var embedded: Bool = false

    @Environment(\.appLanguage) private var language

    private var t: L10n { L10n(language) }

    var body: some View {
        if let reason = store.quotaAccessBlockReason {
            noteLabel(t.quotaAccessAlertMessage(for: reason)).quotaCard(embedded: embedded)
        } else if let quota = store.quotaBySourceID[source.id] {
            quotaBody(quota).quotaCard(embedded: embedded)
        }
    }

    private func quotaBody(_ quota: AccountQuota) -> some View {
        VStack(alignment: .leading, spacing: embedded ? 8 : 10) {
            if let note = quota.note {
                noteLabel(t.quotaNote(note))
            }
            QuotaWindowList(windows: quota.windows, tint: BrandPalette.color(for: source.provider), embedded: embedded)
            if embedded, !quota.resetCredits.isEmpty {
                ResetCreditsList(credits: quota.resetCredits)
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
}

/// Limits Codex recorded in its own logs: always available offline, with their age spelled out.
private struct RecordedLimitsSection: View {
    let limits: RecordedAccountLimits
    let provider: ProviderKind
    var embedded: Bool = false

    @Environment(\.appLanguage) private var language

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            VStack(alignment: .leading, spacing: embedded ? 8 : 10) {
                QuotaWindowList(
                    windows: limits.windows(at: context.date),
                    tint: BrandPalette.color(for: provider),
                    embedded: embedded
                )
                Text(L10n(language).recordedLimitsCaption(
                    relative: UsageFormat.relativeTime(limits.recordedAt, language: language)
                ))
                .font(.system(size: 10.5))
                .foregroundStyle(BrandPalette.labelMuted)
            }
        }
        .quotaCard(embedded: embedded)
    }
}

/// One remaining-share bar with a reset countdown per window.
private struct QuotaWindowList: View {
    let windows: [QuotaWindow]
    let tint: Color
    let embedded: Bool

    @Environment(\.appLanguage) private var language

    private var t: L10n { L10n(language) }

    var body: some View {
        ForEach(windows) { window in
            let remaining = remainingFraction(window.usedFraction)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(t.quotaWindowTitle(window))
                        .font(.system(size: embedded ? 11.5 : 12.5))
                        .foregroundStyle(BrandPalette.ink(0.78))
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(t.quotaRemaining(Int((remaining * 100).rounded())))
                        .font(.system(size: embedded ? 11.5 : 12.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(remainingColor(remaining))
                }
                UsageBar(fraction: remaining, tint: tint, height: embedded ? 4 : 6)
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

    private func remainingFraction(_ usedFraction: Double) -> Double {
        1 - min(1, max(0, usedFraction))
    }

    private func remainingColor(_ remaining: Double) -> Color {
        remaining <= 0.2
            ? Color(red: 0.90, green: 0.33, blue: 0.28)
            : Color(red: 0.30, green: 0.69, blue: 0.40)
    }
}

/// How many saved resets an account has and when they expire. Shown in the menu bar only, and only
/// while there are any.
private struct ResetCreditsList: View {
    let credits: [ResetCredit]

    @Environment(\.appLanguage) private var language

    private var t: L10n { L10n(language) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let usable = credits.unexpired(at: context.date)
            if !usable.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 8) {
                        Label(t.resetCreditsTitle, systemImage: "arrow.counterclockwise.circle")
                            .foregroundStyle(BrandPalette.ink(0.78))
                        Spacer(minLength: 8)
                        Text(t.resetCreditsCount(usable.reduce(0) { $0 + $1.count }))
                            .fontWeight(.medium)
                            .foregroundStyle(BrandPalette.textPrimary)
                    }
                    .font(.system(size: 11.5).monospacedDigit())
                    ForEach(usable, id: \.self) { credit in
                        if let expiresAt = credit.expiresAt {
                            Text(t.resetCreditsExpiry(
                                count: credit.count,
                                date: UsageFormat.dayClock(expiresAt),
                                interval: t.quotaResetInterval(until: expiresAt, now: context.date)
                            ))
                            .font(.system(size: 10).monospacedDigit())
                            .foregroundStyle(BrandPalette.labelMuted)
                            .lineLimit(1)
                        }
                    }
                }
            }
        }
    }
}

private extension View {
    /// A card of its own on the account page; bare inside a menu bar card.
    @ViewBuilder
    func quotaCard(embedded: Bool) -> some View {
        if embedded {
            self
        } else {
            padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(cornerRadius: 12)
        }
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
