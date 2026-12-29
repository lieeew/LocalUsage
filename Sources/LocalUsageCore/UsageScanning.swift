import Foundation

/// Common surface shared by every provider scanner so callers can dispatch by `ProviderKind`
/// without hard-coding a `switch` over concrete scanner types.
public protocol UsageScanning: AnyObject, Sendable {
    func scanUsage(source: TrackedSource, daysBack: Int, pricing: PricingCatalog) -> SourceUsageSnapshot
    func clearMemoryCache()
}

extension ClaudeScanner: UsageScanning {
    public func scanUsage(source: TrackedSource, daysBack: Int, pricing: PricingCatalog) -> SourceUsageSnapshot {
        scan(source: source, daysBack: daysBack, pricing: pricing)
    }
}

extension CodexScanner: UsageScanning {
    public func scanUsage(source: TrackedSource, daysBack: Int, pricing: PricingCatalog) -> SourceUsageSnapshot {
        scan(source: source, daysBack: daysBack, pricing: pricing)
    }

    /// Everything is cached in the `UsageCacheStore`.
    public func clearMemoryCache() {}
}

extension OpenCodeScanner: UsageScanning {
    public func scanUsage(source: TrackedSource, daysBack: Int, pricing: PricingCatalog) -> SourceUsageSnapshot {
        scan(source: source, daysBack: daysBack, pricing: pricing)
    }

    /// Everything is cached in the `UsageCacheStore`.
    public func clearMemoryCache() {}
}

extension AntigravityScanner: UsageScanning {
    public func scanUsage(source: TrackedSource, daysBack: Int, pricing: PricingCatalog) -> SourceUsageSnapshot {
        scan(source: source, daysBack: daysBack, pricing: pricing)
    }
}

extension CursorLocalScanner: UsageScanning {
    public func scanUsage(source: TrackedSource, daysBack: Int, pricing: PricingCatalog) -> SourceUsageSnapshot {
        scan(source: source, daysBack: daysBack, pricing: pricing)
    }
}

public enum ScannerRegistry {
    /// Scan horizon in days; covers the largest dashboard range (90d) plus a small buffer.
    public static let scanDaysBack = 95

    public static func makeDefault(cacheStore: UsageCacheStore) -> [ProviderKind: any UsageScanning] {
        [
            .claude: ClaudeScanner(cacheStore: cacheStore),
            .codex: CodexScanner(cacheStore: cacheStore),
            .opencode: OpenCodeScanner(cacheStore: cacheStore),
            .antigravity: AntigravityScanner(cacheStore: cacheStore),
            .cursor: CursorLocalScanner(cacheStore: cacheStore)
        ]
    }
}
