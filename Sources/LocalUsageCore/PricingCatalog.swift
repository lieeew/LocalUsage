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

    private struct SupplementFile: Decodable {
        let pricing: [String: SupplementEntry]
        let fast_multipliers: [String: Double]
        let alias_rules: [AliasRuleEntry]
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

    struct CompactCatalogFile: Codable {
        let updated_at: String?
        let sources: [String]?
        let models: [String: CompactModel]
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

    /// Per-catalog memo of `resolve` results (including misses). Real usage only touches a handful of
    /// distinct model names, while every usage event asks for a price, so this stays tiny.
    private let resolveLock = NSLock()
    private var resolveCache: [String: ModelRates?] = [:]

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

        var supplementRawBytes: Data?
        let parsedSupplement: SupplementFile? = {
            if let overrideData = supplementDataOverride,
               let decoded = try? JSONDecoder().decode(SupplementFile.self, from: overrideData),
               !decoded.pricing.isEmpty {
                supplementRawBytes = overrideData
                return decoded
            }
            if useLocalCache,
               let cachedData = try? Data(contentsOf: AccountConfigManager.cachedPricingSupplementURL()),
               let decoded = try? JSONDecoder().decode(SupplementFile.self, from: cachedData),
               !decoded.pricing.isEmpty {
                supplementRawBytes = cachedData
                return decoded
            }
            if let bundledData = Self.loadResourceData(name: "pricing_supplement", ext: "json"),
               let decoded = try? JSONDecoder().decode(SupplementFile.self, from: bundledData) {
                supplementRawBytes = bundledData
                return decoded
            }
            return nil
        }()

        if let parsed = parsedSupplement {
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

        var loadedFromCache = false
        var primaryRawBytes: Data?
        let parsedPrimary: CompactCatalogFile? = {
            if let overrideData = snapshotDataOverride,
               let decoded = try? JSONDecoder().decode(CompactCatalogFile.self, from: overrideData),
               !decoded.models.isEmpty {
                loadedFromCache = true
                primaryRawBytes = overrideData
                return decoded
            }
            if useLocalCache,
               let cachedData = try? Data(contentsOf: AccountConfigManager.cachedPricingSnapshotURL()),
               let decoded = try? JSONDecoder().decode(CompactCatalogFile.self, from: cachedData),
               !decoded.models.isEmpty {
                loadedFromCache = true
                primaryRawBytes = cachedData
                return decoded
            }
            if let bundledData = Self.loadResourceData(name: "pricing_litellm_snapshot", ext: "json"),
               let decoded = try? JSONDecoder().decode(CompactCatalogFile.self, from: bundledData) {
                primaryRawBytes = bundledData
                return decoded
            }
            return nil
        }()

        if let parsed = parsedPrimary {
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
                isUsingCachedCatalog: loadedFromCache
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
            primaryData: primaryRawBytes,
            supplementData: supplementRawBytes,
            customOverrides: overrides,
            metadata: self.metadata
        )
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
        resolveLock.lock()
        if let cached = resolveCache[model] {
            resolveLock.unlock()
            return cached
        }
        resolveLock.unlock()

        let rates = resolveUncached(model)
        resolveLock.lock()
        resolveCache[model] = .some(rates)
        resolveLock.unlock()
        return rates
    }

    private func resolveUncached(_ model: String) -> ModelRates? {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // 1. User custom override always wins.
        if let custom = customOverrides[trimmed.lowercased()] {
            return custom
        }

        // 2. Alias canonicalization.
        if let canonical = canonicalName(for: trimmed), canonical != trimmed {
            if let custom = customOverrides[canonical.lowercased()] {
                return custom
            }
            if let rates = lookup(canonical) {
                return rates
            }
        }
        return lookup(trimmed)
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

    private func lookup(_ name: String) -> ModelRates? {
        if let r = supplementPricing[name] { return r }
        if let r = primaryPricing[name] { return r }
        if let r = fastVariant(name) { return r }
        return fuzzyPrimary(name)
    }

    private func fastVariant(_ name: String) -> ModelRates? {
        guard name.hasSuffix("-fast"), name.count > 5 else { return nil }
        let base = String(name.dropLast(5))
        guard let (key, rates) = baseEntry(base) else { return nil }
        let mult: Double?
        if rates.fastMultiplier != 1.0 {
            mult = rates.fastMultiplier
        } else {
            mult = fastMultiplier(for: key) ?? fastMultiplier(for: base)
        }
        guard let factor = mult else { return nil }
        return rates.scaled(by: factor)
    }

    private func baseEntry(_ base: String) -> (String, ModelRates)? {
        if let r = supplementPricing[base] { return (base, r) }
        if let r = primaryPricing[base] { return (base, r) }
        if let r = fuzzyPrimary(base) { return (base, r) }
        return nil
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

    private func fuzzyPrimary(_ model: String) -> ModelRates? {
        let normalized = Self.normalizedKey(model)
        var bestKey: String?
        var bestRates: ModelRates?
        for (key, rates) in primaryPricing {
            if Self.keyMatches(key: key, rawModel: model, normalizedModel: normalized) {
                if let current = bestKey {
                    if key.count > current.count || (key.count == current.count && key < current) {
                        bestKey = key
                        bestRates = rates
                    }
                } else {
                    bestKey = key
                    bestRates = rates
                }
            }
        }
        return bestRates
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
