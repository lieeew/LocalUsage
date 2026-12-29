import Foundation

/// Account limits a provider's own client wrote to its local logs, so showing them needs neither a
/// sign-in nor a network request. They are only as fresh as the last logged request.
public struct RecordedAccountLimits: Codable, Hashable, Sendable {
    public var windows: [QuotaWindow]
    public var recordedAt: Date

    public init(windows: [QuotaWindow], recordedAt: Date) {
        self.windows = windows
        self.recordedAt = recordedAt
    }

    /// The windows as of `now`: one whose reset time has passed since it was recorded is empty again.
    public func windows(at now: Date) -> [QuotaWindow] {
        windows.map { window in
            guard let resetsAt = window.resetsAt, resetsAt <= now else { return window }
            return QuotaWindow(id: window.id, usedFraction: 0, resetsAt: nil)
        }
    }
}
