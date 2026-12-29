import Foundation

public struct ModelRates: Sendable, Hashable {
    public var inputPerMillion: Double
    public var outputPerMillion: Double
    public var cacheWritePerMillion: Double
    public var cacheReadPerMillion: Double
    public var inputAbove200k: Double?
    public var outputAbove200k: Double?
    public var cacheWriteAbove200k: Double?
    public var cacheReadAbove200k: Double?
    public var longContextThresholdTokens: Int64
    public var fastMultiplier: Double

    public init(
        inputPerMillion: Double,
        outputPerMillion: Double,
        cacheWritePerMillion: Double,
        cacheReadPerMillion: Double,
        inputAbove200k: Double? = nil,
        outputAbove200k: Double? = nil,
        cacheWriteAbove200k: Double? = nil,
        cacheReadAbove200k: Double? = nil,
        longContextThresholdTokens: Int64 = 200_000,
        fastMultiplier: Double = 1.0
    ) {
        self.inputPerMillion = inputPerMillion
        self.outputPerMillion = outputPerMillion
        self.cacheWritePerMillion = cacheWritePerMillion
        self.cacheReadPerMillion = cacheReadPerMillion
        self.inputAbove200k = inputAbove200k
        self.outputAbove200k = outputAbove200k
        self.cacheWriteAbove200k = cacheWriteAbove200k
        self.cacheReadAbove200k = cacheReadAbove200k
        self.longContextThresholdTokens = longContextThresholdTokens
        self.fastMultiplier = fastMultiplier
    }

    public func scaled(by factor: Double) -> ModelRates {
        ModelRates(
            inputPerMillion: inputPerMillion * factor,
            outputPerMillion: outputPerMillion * factor,
            cacheWritePerMillion: cacheWritePerMillion * factor,
            cacheReadPerMillion: cacheReadPerMillion * factor,
            inputAbove200k: inputAbove200k.map { $0 * factor },
            outputAbove200k: outputAbove200k.map { $0 * factor },
            cacheWriteAbove200k: cacheWriteAbove200k.map { $0 * factor },
            cacheReadAbove200k: cacheReadAbove200k.map { $0 * factor },
            longContextThresholdTokens: longContextThresholdTokens,
            fastMultiplier: 1.0
        )
    }

    public func costDollars(for tokens: TokenUsage, applyLongContextRates: Bool = true) -> Double {
        let mult = tokens.isFast ? fastMultiplier : 1.0
        let useLong = applyLongContextRates && tokens.promptTokens > longContextThresholdTokens

        let inputRate = useLong ? (inputAbove200k ?? inputPerMillion) : inputPerMillion
        let outputRate = useLong ? (outputAbove200k ?? outputPerMillion) : outputPerMillion
        let cacheWrite5mRate = useLong ? (cacheWriteAbove200k ?? cacheWritePerMillion) : cacheWritePerMillion
        let cacheReadRate = useLong ? (cacheReadAbove200k ?? cacheReadPerMillion) : cacheReadPerMillion
        let cacheWrite1hRate = inputRate * 2.0

        let cost =
            flatCost(tokens.input, ratePerMillion: inputRate) +
            flatCost(tokens.output, ratePerMillion: outputRate) +
            flatCost(tokens.cacheWrite5m, ratePerMillion: cacheWrite5mRate) +
            flatCost(tokens.cacheWrite1h, ratePerMillion: cacheWrite1hRate) +
            flatCost(tokens.cacheRead, ratePerMillion: cacheReadRate)
        return cost * mult
    }

    private func flatCost(_ count: Int64, ratePerMillion: Double) -> Double {
        guard count > 0 else { return 0 }
        return Double(count) * ratePerMillion / 1_000_000.0
    }
}

/// The price list entry a model name was matched to.
public struct PriceMatch: Sendable, Hashable {
    /// The matched entry's own name, which can differ from the model's (alias, provider prefix, suffix).
    public let entry: String
    public let rates: ModelRates
    public let isCustom: Bool
}

/// A price list file, of which the most recently updated copy is used.
protocol DatedPricingFile: Decodable {
    var updated_at: String? { get }
    var isEmpty: Bool { get }
}

public struct PricingCatalogMetadata: Sendable, Hashable {
    public var modelCount: Int
    public var updatedAt: String?
    public var sources: [String]
    public var isUsingCachedCatalog: Bool

    public init(
        modelCount: Int,
        updatedAt: String? = nil,
        sources: [String] = [],
        isUsingCachedCatalog: Bool = false
    ) {
        self.modelCount = modelCount
        self.updatedAt = updatedAt
        self.sources = sources
        self.isUsingCachedCatalog = isUsingCachedCatalog
    }
}

public final class PricingCatalog: @unchecked Sendable {
    private struct AliasRule {
        let regex: NSRegularExpression
        let canonical: String
    }

    private struct SupplementFile: DatedPricingFile {
        let updated_at: String?
        let pricing: [String: SupplementEntry]
        let fast_multipliers: [String: Double]
        let alias_rules: [AliasRuleEntry]

        var isEmpty: Bool { pricing.isEmpty }
    }

    private struct SupplementEntry: Decodable {
        let input_per_million: Double
        let output_per_million: Double
        let cache_write_per_million: Double?
        let cache_read_per_million: Double?
    }

    private struct AliasRuleEntry: Decodable {
        let pattern: String
        let canonical: String
    }

    struct CompactCatalogFile: Codable, DatedPricingFile {
        let updated_at: String?
        let sources: [String]?
        let models: [String: CompactModel]

        var isEmpty: Bool { models.isEmpty }
    }

    struct CompactModel: Codable {
        let i: Double
        let o: Double
        let cw: Double
        let cr: Double
        let ia: Double?
        let oa: Double?
        let cwa: Double?
        let cra: Double?
        let fast: Double?
    }

    private let supplementPricing: [String: ModelRates]
    private let fastMultipliers: [String: Double]
    private let aliasRules: [AliasRule]
    private let primaryPricing: [String: ModelRates]
    private let customOverrides: [String: ModelRates]
    private let usesLocalCache: Bool
    public let metadata: PricingCatalogMetadata
    public let fingerprint: String

    /// Per-catalog memo of `match` results (including misses). Real usage only touches a handful of
    /// distinct model names, while every usage event asks for a price, so this stays tiny.
    private let matchLock = NSLock()
    private var matchCache: [String: PriceMatch?] = [:]

    public static let bundled: PricingCatalog = PricingCatalog(customRates: [], useLocalCache: false)

    private struct EffectiveKey: Equatable {
        let customRates: [CustomModelRate]
        let snapshotStamp: FileStamp?
        let supplementStamp: FileStamp?
    }

    private struct FileStamp: Equatable {
        let size: Int
        let mtime: Date
    }

    private static let effectiveLock = NSLock()
    nonisolated(unsafe) private static var effectiveCache: (key: EffectiveKey, catalog: PricingCatalog)?

    /// Returns the effective catalog, reusing the previous instance while custom rates and the
    /// downloaded pricing cache files are unchanged (a sync or reset changes their stamps).
    public static func loadEffective(customRates: [CustomModelRate] = []) -> PricingCatalog {
        let key = EffectiveKey(
            customRates: customRates,
            snapshotStamp: fileStamp(AccountConfigManager.cachedPricingSnapshotURL()),
            supplementStamp: fileStamp(AccountConfigManager.cachedPricingSupplementURL())
        )
        effectiveLock.lock()
        defer { effectiveLock.unlock() }
        if let cached = effectiveCache, cached.key == key {
            return cached.catalog
        }
        let catalog = PricingCatalog(customRates: customRates, useLocalCache: true)
        effectiveCache = (key, catalog)
        return catalog
    }

    private static func fileStamp(_ url: URL) -> FileStamp? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? NSNumber,
              let mtime = attrs[.modificationDate] as? Date
        else { return nil }
        return FileStamp(size: size.intValue, mtime: mtime)
    }

    public init(
        customRates: [CustomModelRate] = [],
        useLocalCache: Bool = false,
        snapshotDataOverride: Data? = nil,
        supplementDataOverride: Data? = nil
    ) {
        self.usesLocalCache = useLocalCache
        var overrides: [String: ModelRates] = [:]
        for item in customRates {
            let key = item.model.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard !key.isEmpty else { continue }
            overrides[key] = ModelRates(
                inputPerMillion: item.inputPerMillion,
                outputPerMillion: item.outputPerMillion,
                cacheWritePerMillion: item.cacheWritePerMillion,
                cacheReadPerMillion: item.cacheReadPerMillion
            )
        }
        self.customOverrides = overrides

        let supplement = Self.loadFile(
            SupplementFile.self,
            override: supplementDataOverride,
            cacheURL: useLocalCache ? AccountConfigManager.cachedPricingSupplementURL() : nil,
            resource: "pricing_supplement"
        )

        if let parsed = supplement?.file {
            var map: [String: ModelRates] = [:]
            for (k, v) in parsed.pricing {
                map[k] = ModelRates(
                    inputPerMillion: v.input_per_million,
                    outputPerMillion: v.output_per_million,
                    cacheWritePerMillion: v.cache_write_per_million ?? v.input_per_million,
                    cacheReadPerMillion: v.cache_read_per_million ?? (v.input_per_million * 0.1)
                )
            }
            self.supplementPricing = map
            self.fastMultipliers = parsed.fast_multipliers
            self.aliasRules = parsed.alias_rules.compactMap { entry in
                guard let regex = try? NSRegularExpression(pattern: entry.pattern) else { return nil }
                return AliasRule(regex: regex, canonical: entry.canonical)
            }
        } else {
            self.supplementPricing = [:]
            self.fastMultipliers = [:]
            self.aliasRules = []
        }

        let primary = Self.loadFile(
            CompactCatalogFile.self,
            override: snapshotDataOverride,
            cacheURL: useLocalCache ? AccountConfigManager.cachedPricingSnapshotURL() : nil,
            resource: "pricing_litellm_snapshot"
        )

        if let parsed = primary?.file {
            var map: [String: ModelRates] = [:]
            for (k, m) in parsed.models {
                map[k] = ModelRates(
                    inputPerMillion: m.i,
                    outputPerMillion: m.o,
                    cacheWritePerMillion: m.cw,
                    cacheReadPerMillion: m.cr,
                    inputAbove200k: m.ia,
                    outputAbove200k: m.oa,
                    cacheWriteAbove200k: m.cwa,
                    cacheReadAbove200k: m.cra,
                    fastMultiplier: m.fast ?? 1.0
                )
            }
            self.primaryPricing = map
            self.metadata = PricingCatalogMetadata(
                modelCount: map.count + self.supplementPricing.count,
                updatedAt: parsed.updated_at,
                sources: parsed.sources ?? ["LiteLLM"],
                isUsingCachedCatalog: primary?.isCached ?? false
            )
        } else {
            self.primaryPricing = [:]
            self.metadata = PricingCatalogMetadata(
                modelCount: self.supplementPricing.count,
                updatedAt: nil,
                sources: [],
                isUsingCachedCatalog: false
            )
        }

        self.fingerprint = Self.computeFingerprint(
            primaryData: primary?.data,
            supplementData: supplement?.data,
            customOverrides: overrides,
            metadata: self.metadata
        )
    }

    /// The downloaded copy, unless the app was updated since and now ships a newer one.
    static func loadFile<File: DatedPricingFile>(
        _ type: File.Type,
        override: Data?,
        cacheURL: URL?,
        resource: String
    ) -> (data: Data, file: File, isCached: Bool)? {
        func decode(_ data: Data?, isCached: Bool) -> (data: Data, file: File, isCached: Bool)? {
            guard let data, let file = try? JSONDecoder().decode(type, from: data), !file.isEmpty else { return nil }
            return (data, file, isCached)
        }
        if let overridden = decode(override, isCached: true) { return overridden }

        let bundled = decode(loadResourceData(name: resource, ext: "json"), isCached: false)
        guard let cached = decode(cacheURL.flatMap { try? Data(contentsOf: $0) }, isCached: true) else { return bundled }
        let updatedAt = { (file: File?) in file?.updated_at.flatMap(DateUtils.parseISOTimestamp) ?? .distantPast }
        return updatedAt(bundled?.file) > updatedAt(cached.file) ? bundled : cached
    }

    private static func computeFingerprint(
        primaryData: Data?,
        supplementData: Data?,
        customOverrides: [String: ModelRates],
        metadata: PricingCatalogMetadata
    ) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let prime: UInt64 = 1_099_511_628_211

        func mix(_ data: Data) {
            data.withUnsafeBytes { buf in
                for b in buf {
                    hash ^= UInt64(b)
                    hash &*= prime
                }
            }
            hash ^= 0xFF
            hash &*= prime
        }

        func mixString(_ s: String) {
            mix(Data(s.utf8))
        }

        if let primaryData { mix(primaryData) }
        if let supplementData { mix(supplementData) }
        mixString(metadata.updatedAt ?? "")
        mixString(metadata.isUsingCachedCatalog ? "1" : "0")
        mixString("\(metadata.modelCount)")
        for key in customOverrides.keys.sorted() {
            if let r = customOverrides[key] {
                mixString("\(key)|\(r.inputPerMillion.bitPattern)|\(r.outputPerMillion.bitPattern)|\(r.cacheWritePerMillion.bitPattern)|\(r.cacheReadPerMillion.bitPattern)")
            }
        }
        return String(format: "%016llx", hash)
    }

    public func withCustomRates(_ customRates: [CustomModelRate]) -> PricingCatalog {
        if customRates.isEmpty && self.customOverrides.isEmpty {
            return self
        }
        return PricingCatalog(customRates: customRates, useLocalCache: self.usesLocalCache)
    }

    public func resolve(_ model: String) -> ModelRates? {
        match(model)?.rates
    }

    public func match(_ model: String) -> PriceMatch? {
        matchLock.lock()
        if let cached = matchCache[model] {
            matchLock.unlock()
            return cached
        }
        matchLock.unlock()

        let match = matchUncached(model)
        matchLock.lock()
        matchCache[model] = .some(match)
        matchLock.unlock()
        return match
    }

    /// Whether `record` needs a rate from the user. Usage without a cost isn't enough: Cursor logs some
    /// requests without tokens, and its placeholder rows aren't models at all.
    public func lacksRate(for record: ModelUsageRecord) -> Bool {
        !record.isPriced
            && !["cursor-estimated", ModelUsageRecord.unattributedModel].contains(record.model)
            && match(record.model) == nil
    }

    private func matchUncached(_ model: String) -> PriceMatch? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. User custom override always wins.
        if let custom = customMatch(trimmed) { return custom }

        // 2. Alias canonicalization.
        if let canonical = canonicalName(for: trimmed), canonical != trimmed,
           let match = customMatch(canonical) ?? lookup(canonical) {
            return match
        }
        return lookup(trimmed)
    }

    private func customMatch(_ name: String) -> PriceMatch? {
        customOverrides[name.lowercased()].map { PriceMatch(entry: name, rates: $0, isCustom: true) }
    }

    public func estimatedCostDollars(model: String, tokens: TokenUsage) -> Double? {
        resolve(model)?.costDollars(for: tokens)
    }

    public func canonicalName(for model: String) -> String? {
        let nsRange = NSRange(model.startIndex..<model.endIndex, in: model)
        for rule in aliasRules {
            if rule.regex.firstMatch(in: model, range: nsRange) != nil {
                return rule.canonical
            }
        }
        return nil
    }

    private func lookup(_ name: String) -> PriceMatch? {
        exactEntry(name) ?? fastVariant(name) ?? fuzzyPrimary(name)
    }

    private func exactEntry(_ name: String) -> PriceMatch? {
        (supplementPricing[name] ?? primaryPricing[name]).map { PriceMatch(entry: name, rates: $0, isCustom: false) }
    }

    private func fastVariant(_ name: String) -> PriceMatch? {
        guard name.hasSuffix("-fast"), name.count > 5 else { return nil }
        let base = String(name.dropLast(5))
        guard let match = exactEntry(base) ?? fuzzyPrimary(base) else { return nil }
        let multiplier = match.rates.fastMultiplier != 1.0
            ? match.rates.fastMultiplier
            : fastMultiplier(for: match.entry) ?? fastMultiplier(for: base)
        return multiplier.map {
            PriceMatch(entry: match.entry, rates: match.rates.scaled(by: $0), isCustom: false)
        }
    }

    private func fastMultiplier(for model: String) -> Double? {
        if let direct = fastMultipliers[model] { return direct }
        let norm = Self.normalizedKey(model)
        for part in norm.split(whereSeparator: { $0 == "/" || $0 == ":" }) {
            let partStr = String(part)
            for (base, mult) in fastMultipliers {
                if Self.matchesModelSuffix(partStr, candidate: Self.normalizedKey(base)) {
                    return mult
                }
            }
        }
        return nil
    }

    private func fuzzyPrimary(_ model: String) -> PriceMatch? {
        let normalized = Self.normalizedKey(model)
        var best: PriceMatch?
        for (key, rates) in primaryPricing {
            if Self.keyMatches(key: key, rawModel: model, normalizedModel: normalized) {
                if let current = best?.entry,
                   key.count < current.count || (key.count == current.count && key > current) { continue }
                best = PriceMatch(entry: key, rates: rates, isCustom: false)
            }
        }
        return best
    }

    private static func normalizedKey(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    private static func keyMatches(key: String, rawModel: String, normalizedModel: String) -> Bool {
        if key == rawModel { return true }
        let normKey = normalizedKey(key)
        if normKey == normalizedModel { return true }
        let keyLast = normKey.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? normKey
        let modelLast = normalizedModel.split(whereSeparator: { $0 == "/" || $0 == ":" }).last.map(String.init) ?? normalizedModel
        if keyLast == modelLast { return true }
        return matchesModelSuffix(modelLast, candidate: keyLast)
    }

    private static func matchesModelSuffix(_ model: String, candidate: String) -> Bool {
        guard model.hasPrefix(candidate), model.count > candidate.count else { return false }
        let next = model[model.index(model.startIndex, offsetBy: candidate.count)]
        return next == "-" || next == "@" || next == ":"
    }

    private static func loadResourceData(name: String, ext: String) -> Data? {
        // 1. Standalone .app bundle (Contents/Resources/pricing_*.json) — never invokes fatalError.
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return try? Data(contentsOf: url)
        }
        // 2. SwiftPM resource bundle placed inside Contents/Resources/ or next to executable.
        let bundleName = "LocalUsage_LocalUsageCore.bundle"
        let candidateBundleURLs: [URL?] = [
            Bundle.main.resourceURL?.appendingPathComponent(bundleName),
            Bundle.main.bundleURL.appendingPathComponent(bundleName),
            Bundle(for: PricingCatalog.self).bundleURL.appendingPathComponent(bundleName)
        ]
        for case let candidateURL? in candidateBundleURLs {
            if let resBundle = Bundle(url: candidateURL) {
                if let url = resBundle.url(forResource: name, withExtension: ext) {
                    return try? Data(contentsOf: url)
                }
                if let url = resBundle.url(forResource: name, withExtension: ext, subdirectory: "Resources") {
                    return try? Data(contentsOf: url)
                }
            }
        }
        // 3. Fallback for `swift test` where SwiftPM's Bundle.module is guaranteed present.
        if let url = Bundle.module.url(forResource: name, withExtension: ext) {
            return try? Data(contentsOf: url)
        }
        if let url = Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Resources") {
            return try? Data(contentsOf: url)
        }
        return nil
    }
}
