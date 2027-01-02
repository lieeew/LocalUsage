import Foundation

/// Saved one-off resets ("重置卡") that refill an account's limits early and expire unless used.
public struct ResetCredit: Hashable, Sendable {
    public var count: Int
    /// `nil` when the provider gives no expiry for them.
    public var expiresAt: Date?

    public init(count: Int, expiresAt: Date?) {
        self.count = count
        self.expiresAt = expiresAt
    }
}

extension [ResetCredit] {
    /// One entry per expiry, soonest first; resets without one come last.
    func groupedByExpiry() -> [ResetCredit] {
        Dictionary(grouping: self, by: \.expiresAt)
            .map { ResetCredit(count: $1.reduce(0) { $0 + $1.count }, expiresAt: $0) }
            .filter { $0.count > 0 }
            .sorted { ($0.expiresAt ?? .distantFuture) < ($1.expiresAt ?? .distantFuture) }
    }

    public func unexpired(at now: Date) -> [ResetCredit] {
        filter { $0.expiresAt.map { $0 > now } ?? true }
    }
}
