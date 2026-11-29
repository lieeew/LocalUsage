import Foundation

public struct PricingSyncResult: Sendable, Hashable {
    public let modelCount: Int
    public let updatedAt: String
    public let usedRepoSnapshot: Bool
    public let sources: [String]
    public let updatedSupplement: Bool

    public var sourceLabel: String {
        formattedSourceLabel(language: .systemDefault())
    }

    public func formattedSourceLabel(language: AppLanguage) -> String {
        let joined = sources.joined(separator: " + ")
        if usedRepoSnapshot {
            switch language {
            case .zhHans:
                return joined.isEmpty ? "GitHub 仓库快照" : "GitHub 仓库快照（\(joined)）"
            case .en:
                return joined.isEmpty ? "GitHub repo snapshot" : "GitHub repo snapshot (\(joined))"
            }
        }
        return joined.isEmpty ? "LiteLLM" : joined
    }

    public init(
        modelCount: Int,
        updatedAt: String,
        usedRepoSnapshot: Bool,
        sources: [String],
        updatedSupplement: Bool
    ) {
        self.modelCount = modelCount
        self.updatedAt = updatedAt
        self.usedRepoSnapshot = usedRepoSnapshot
        self.sources = sources
        self.updatedSupplement = updatedSupplement
    }
}

public enum PricingSyncError: LocalizedError, Sendable {
    case allSourcesUnreachable
    case networkFailed(String)
    case invalidCatalog(count: Int, minimum: Int)
    case saveFailed(String)

    public var errorDescription: String? {
        localizedMessage(language: .systemDefault())
    }

    public func localizedMessage(language: AppLanguage) -> String {
        switch (self, language) {
        case (.allSourcesUnreachable, .zhHans):
            return "无法连接定价源：GitHub 仓库与上游定价源（LiteLLM / models.dev）均无法访问，请检查网络或代理设置。"
        case (.allSourcesUnreachable, .en):
            return "Unable to reach pricing sources: GitHub repo and upstream catalogs (LiteLLM / models.dev) are unreachable. Check your network or proxy settings."
        case (.networkFailed(let msg), .zhHans):
            return "无法连接定价源：\(msg)"
        case (.networkFailed(let msg), .en):
            return "Unable to connect to pricing source: \(msg)"
        case (.invalidCatalog(let count, let minimum), .zhHans):
            return "定价数据校验未通过：解析得到有效模型仅 \(count) 条（低于阈值 \(minimum)）"
        case (.invalidCatalog(let count, let minimum), .en):
            return "Pricing validation failed: parsed only \(count) valid models (below threshold \(minimum))."
        case (.saveFailed(let msg), .zhHans):
            return "保存本地定价缓存失败：\(msg)"
        case (.saveFailed(let msg), .en):
            return "Failed to save local pricing cache: \(msg)"
        }
    }
}

/// On-demand pricing synchronization service.
/// Never invoked automatically; only executes network requests when explicitly triggered by the user.
public enum PricingSyncService {
    public static let repoSnapshotURL = URL(string: "https://raw.githubusercontent.com/lieeew/LocalUsage/main/Sources/LocalUsageCore/Resources/pricing_litellm_snapshot.json")!
    public static let repoSupplementURL = URL(string: "https://raw.githubusercontent.com/lieeew/LocalUsage/main/Sources/LocalUsageCore/Resources/pricing_supplement.json")!
    public static let litellmUpstreamURL = URL(string: "https://raw.githubusercontent.com/BerriAI/litellm/main/model_prices_and_context_window.json")!
    public static let modelsDevUpstreamURL = URL(string: "https://models.dev/api.json")!

    public static func syncLatest(
        snapshotCacheURL: URL = AccountConfigManager.cachedPricingSnapshotURL(),
        supplementCacheURL: URL = AccountConfigManager.cachedPricingSupplementURL(),
        minimumModelCount: Int = 500
    ) async throws -> PricingSyncResult {
        let nowISO = isoTimestamp(Date())

        // Path 1: Prefer the repository's GitHub Action curated compact snapshot + supplement.
        if let repoSnapshotData = try? await fetchData(from: repoSnapshotURL),
           let decoded = try? JSONDecoder().decode(PricingCatalog.CompactCatalogFile.self, from: repoSnapshotData),
           decoded.models.count >= minimumModelCount {
            let updatedSupplement = await syncSupplementIfAvailable(to: supplementCacheURL)
            try writeAtomic(data: repoSnapshotData, to: snapshotCacheURL)
            let stamp = decoded.updated_at ?? nowISO
            return PricingSyncResult(
                modelCount: decoded.models.count,
                updatedAt: stamp,
                usedRepoSnapshot: true,
                sources: decoded.sources ?? [],
                updatedSupplement: updatedSupplement
            )
        }

        // Path 2: Fallback directly to LiteLLM + models.dev upstream APIs and build the compact snapshot locally.
        async let litellmFetch: Data? = try? await fetchData(from: litellmUpstreamURL)
        async let modelsDevFetch: Data? = try? await fetchData(from: modelsDevUpstreamURL)

        let (litellmData, modelsDevData) = await (litellmFetch, modelsDevFetch)
        guard litellmData != nil || modelsDevData != nil else {
            throw PricingSyncError.allSourcesUnreachable
        }

        let built = try buildCompactSnapshot(
            litellmData: litellmData,
            modelsDevData: modelsDevData,
            minimumModelCount: minimumModelCount
        )
        try writeAtomic(data: built.data, to: snapshotCacheURL)
        let updatedSupplement = await syncSupplementIfAvailable(to: supplementCacheURL)
        return PricingSyncResult(
            modelCount: built.modelCount,
            updatedAt: built.updatedAt,
            usedRepoSnapshot: false,
            sources: built.sources,
            updatedSupplement: updatedSupplement
        )
    }

    public static func clearCache(
        snapshotCacheURL: URL = AccountConfigManager.cachedPricingSnapshotURL(),
        supplementCacheURL: URL = AccountConfigManager.cachedPricingSupplementURL()
    ) {
        try? FileManager.default.removeItem(at: snapshotCacheURL)
        try? FileManager.default.removeItem(at: supplementCacheURL)
    }

    /// Pure offline parser/merger for LiteLLM and models.dev JSON payloads.
    public static func buildCompactSnapshot(
        litellmData: Data?,
        modelsDevData: Data?,
        now: Date = Date(),
        minimumModelCount: Int = 500
    ) throws -> (data: Data, modelCount: Int, updatedAt: String, sources: [String]) {
        var models: [String: PricingCatalog.CompactModel] = [:]
        var usedSources: [String] = []

        if let data = litellmData,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var added = 0
            for (rawKey, rawValue) in root {
                if rawKey == "sample_spec" { continue }
                guard let dict = rawValue as? [String: Any] else { continue }
                guard let parsed = parseLiteLLMEntry(dict) else { continue }
                models[rawKey] = parsed
                added += 1
            }
            if added > 0 {
                usedSources.append("LiteLLM")
            }
        }

        if let data = modelsDevData,
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            var added = 0
            let firstPartyOrder = [
                "anthropic", "openai", "google", "google-vertex", "xai",
                "deepseek", "mistral", "moonshotai", "zai", "zhipuai",
                "cohere", "alibaba", "minimax", "amazon-bedrock", "azure"
            ]
            let firstPartySet = Set(firstPartyOrder)
            let orderedProviders = firstPartyOrder.filter { root[$0] != nil } +
                root.keys.filter { !firstPartySet.contains($0) }.sorted()

            for providerId in orderedProviders {
                guard let providerDict = root[providerId] as? [String: Any],
                      let providerModels = providerDict["models"] as? [String: Any] else {
                    continue
                }
                let isFirstParty = firstPartySet.contains(providerId)
                for modelId in providerModels.keys.sorted() {
                    guard let modelDict = providerModels[modelId] as? [String: Any],
                          let parsed = parseModelsDevEntry(modelDict) else {
                        continue
                    }
                    if isFirstParty {
                        let compositeKey = modelId.contains("/") ? modelId : "\(providerId)/\(modelId)"
                        if shouldInsertModelsDev(existing: models[compositeKey], candidate: parsed) {
                            models[compositeKey] = parsed
                            added += 1
                        }
                    }
                    // Also populate bare model key if absent or zero-priced in LiteLLM.
                    let bareKey = modelId.split(separator: "/").last.map(String.init) ?? modelId
                    if shouldInsertModelsDev(existing: models[bareKey], candidate: parsed) {
                        models[bareKey] = parsed
                        added += 1
                    }
                }
            }
            if added > 0 {
                usedSources.append("models.dev")
            }
        }

        guard models.count >= minimumModelCount else {
            throw PricingSyncError.invalidCatalog(count: models.count, minimum: minimumModelCount)
        }

        let updatedAt = isoTimestamp(now)
        let catalog = PricingCatalog.CompactCatalogFile(
            updated_at: updatedAt,
            sources: usedSources,
            models: models
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let encoded = try encoder.encode(catalog)
        return (encoded, models.count, updatedAt, usedSources)
    }

    // MARK: - Private Parsing Helpers

    private static func parseLiteLLMEntry(_ dict: [String: Any]) -> PricingCatalog.CompactModel? {
        guard let rawIn = numberValue(dict["input_cost_per_token"]),
              let rawOut = numberValue(dict["output_cost_per_token"]),
              rawIn >= 0, rawOut >= 0 else {
            return nil
        }

        let i = cleanRate(rawIn * 1_000_000.0)
        let o = cleanRate(rawOut * 1_000_000.0)
        let cw: Double
        if let rawCW = numberValue(dict["cache_creation_input_token_cost"]), rawCW >= 0 {
            cw = cleanRate(rawCW * 1_000_000.0)
        } else {
            cw = i
        }
        let cr: Double
        if let rawCR = numberValue(dict["cache_read_input_token_cost"]), rawCR >= 0 {
            cr = cleanRate(rawCR * 1_000_000.0)
        } else {
            cr = cleanRate(i * 0.1)
        }

        let ia = numberValue(dict["input_cost_per_token_above_200k_tokens"]).flatMap { $0 >= 0 ? cleanRate($0 * 1_000_000.0) : nil }
        let oa = numberValue(dict["output_cost_per_token_above_200k_tokens"]).flatMap { $0 >= 0 ? cleanRate($0 * 1_000_000.0) : nil }
        let cwa = numberValue(dict["cache_creation_input_token_cost_above_200k_tokens"]).flatMap { $0 >= 0 ? cleanRate($0 * 1_000_000.0) : nil }
        let cra = numberValue(dict["cache_read_input_token_cost_above_200k_tokens"]).flatMap { $0 >= 0 ? cleanRate($0 * 1_000_000.0) : nil }

        var fast: Double? = nil
        if let prioIn = numberValue(dict["input_cost_per_token_priority"]), rawIn > 0 {
            let ratio = cleanRate(prioIn / rawIn)
            if ratio > 1.05 {
                fast = ratio
            }
        }

        return PricingCatalog.CompactModel(
            i: i, o: o, cw: cw, cr: cr,
            ia: ia, oa: oa, cwa: cwa, cra: cra,
            fast: fast
        )
    }

    private static func parseModelsDevEntry(_ dict: [String: Any]) -> PricingCatalog.CompactModel? {
        guard let cost = dict["cost"] as? [String: Any],
              let rawIn = numberValue(cost["input"]),
              let rawOut = numberValue(cost["output"]),
              rawIn >= 0, rawOut >= 0,
              (rawIn > 0 || rawOut > 0) else {
            return nil
        }

        let i = cleanRate(rawIn)
        let o = cleanRate(rawOut)
        let cw = numberValue(cost["cache_write"]).flatMap { $0 >= 0 ? cleanRate($0) : nil } ?? i
        let cr = numberValue(cost["cache_read"]).flatMap { $0 >= 0 ? cleanRate($0) : nil } ?? cleanRate(i * 0.1)

        var ia: Double? = nil
        var oa: Double? = nil
        var cwa: Double? = nil
        var cra: Double? = nil
        if let over200k = cost["context_over_200k"] as? [String: Any] {
            ia = numberValue(over200k["input"]).flatMap { $0 >= 0 ? cleanRate($0) : nil }
            oa = numberValue(over200k["output"]).flatMap { $0 >= 0 ? cleanRate($0) : nil }
            cwa = numberValue(over200k["cache_write"]).flatMap { $0 >= 0 ? cleanRate($0) : nil }
            cra = numberValue(over200k["cache_read"]).flatMap { $0 >= 0 ? cleanRate($0) : nil }
        }

        return PricingCatalog.CompactModel(
            i: i, o: o, cw: cw, cr: cr,
            ia: ia, oa: oa, cwa: cwa, cra: cra,
            fast: nil
        )
    }

    private static func shouldInsertModelsDev(
        existing: PricingCatalog.CompactModel?,
        candidate: PricingCatalog.CompactModel
    ) -> Bool {
        guard let existing else { return true }
        // Only replace an existing LiteLLM entry if it was zero-priced while models.dev has non-zero pricing.
        return existing.i == 0 && existing.o == 0 && (candidate.i > 0 || candidate.o > 0)
    }

    private static func numberValue(_ value: Any?) -> Double? {
        if let d = value as? Double, d.isFinite { return d }
        if let n = value as? NSNumber {
            let d = n.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = value as? String, let d = Double(s), d.isFinite { return d }
        return nil
    }

    private static func cleanRate(_ value: Double) -> Double {
        (value * 1_000_000.0).rounded() / 1_000_000.0
    }

    private static func fetchData(from url: URL) async throws -> Data {
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        req.setValue("LocalUsage/1.0", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw PricingSyncError.networkFailed("HTTP \(http.statusCode)")
        }
        return data
    }

    private static func syncSupplementIfAvailable(to url: URL) async -> Bool {
        guard let data = try? await fetchData(from: repoSupplementURL) else {
            return false
        }
        // Basic validation: must be JSON object containing "pricing" dictionary.
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let pricing = obj["pricing"] as? [String: Any],
              !pricing.isEmpty else {
            return false
        }
        do {
            try writeAtomic(data: data, to: url)
            return true
        } catch {
            return false
        }
    }

    private static func writeAtomic(data: Data, to url: URL) throws {
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            throw PricingSyncError.saveFailed(error.localizedDescription)
        }
    }

    private static func isoTimestamp(_ date: Date) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }
}
