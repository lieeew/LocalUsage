import Foundation

public extension [ProviderKind] {
    /// Every provider exactly once: `saved` first, then the ones it does not mention in default order.
    static func complete(from saved: [ProviderKind]) -> [ProviderKind] {
        var seen = Set<ProviderKind>()
        return (saved + ProviderKind.allCases).filter { seen.insert($0).inserted }
    }

    /// Puts `provider` in `target`'s place; everything in between shifts by one.
    mutating func move(_ provider: ProviderKind, to target: ProviderKind) {
        guard let from = firstIndex(of: provider), let to = firstIndex(of: target) else { return }
        insert(remove(at: from), at: to)
    }
}
