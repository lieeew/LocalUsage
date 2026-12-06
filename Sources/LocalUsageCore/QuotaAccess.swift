import Foundation

public struct QuotaWindow: Equatable, Sendable, Identifiable {
    public var id: String
    /// Share of the window already used, from 0 to 1.
    public var usedFraction: Double
    public var resetsAt: Date?

    public init(id: String, usedFraction: Double, resetsAt: Date?) {
        self.id = id
        self.usedFraction = usedFraction
        self.resetsAt = resetsAt
    }
}

public enum AccountQuotaNote: Equatable, Sendable {
    case signedOut
    case expired
    case requestFailed
}

public struct AccountQuota: Equatable, Sendable, Identifiable {
    public var sourceID: String
    public var windows: [QuotaWindow]
    public var note: AccountQuotaNote?

    public var id: String { sourceID }

    public init(sourceID: String, windows: [QuotaWindow], note: AccountQuotaNote?) {
        self.sourceID = sourceID
        self.windows = windows
        self.note = note
    }
}

public struct AccountQuotaResult: Equatable, Sendable {
    public var blocked: Bool
    public var quotas: [AccountQuota]

    public init(blocked: Bool, quotas: [AccountQuota]) {
        self.blocked = blocked
        self.quotas = quotas
    }
}

public struct QuotaHTTPResponse: Equatable, Sendable {
    public var statusCode: Int
    public var body: Data

    public init(statusCode: Int, body: Data) {
        self.statusCode = statusCode
        self.body = body
    }
}

public typealias QuotaHTTPSend = @Sendable (URLRequest) async throws -> QuotaHTTPResponse

public enum AccountQuotaLoader {
    public static func load(
        sources: [TrackedSource],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date(),
        retryDeniedKeychain: Bool = false
    ) async -> AccountQuotaResult {
        await load(
            sources: sources,
            homeDirectory: homeDirectory,
            now: now,
            send: QuotaHTTP.live,
            readKeychain: { KeychainSecretReader.read(service: $0, retryDenied: retryDeniedKeychain) },
            invalidateKeychain: { KeychainSecretReader.invalidate(service: $0) },
            readAntigravityKeychain: {
                KeychainSecretReader.read(
                    service: AntigravityAccountQuota.keychainService,
                    account: AntigravityAccountQuota.keychainAccount,
                    retryDenied: retryDeniedKeychain
                )
            },
            invalidateAntigravityKeychain: {
                KeychainSecretReader.invalidate(
                    service: AntigravityAccountQuota.keychainService,
                    account: AntigravityAccountQuota.keychainAccount
                )
            }
        )
    }

    static func load(
        sources: [TrackedSource],
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser,
        now: Date = Date(),
        send: @escaping QuotaHTTPSend,
        readKeychain: @escaping @Sendable (String) -> String? = { _ in nil },
        invalidateKeychain: @escaping @Sendable (String) -> Void = { _ in },
        readAntigravityKeychain: @escaping @Sendable () -> String? = { nil },
        invalidateAntigravityKeychain: @escaping @Sendable () -> Void = {}
    ) async -> AccountQuotaResult {
        let targets = sources.filter { source in
            source.isEnabled && (source.provider == .claude || source.provider == .antigravity)
        }
        guard !targets.isEmpty else {
            return AccountQuotaResult(blocked: false, quotas: [])
        }
        guard await QuotaRegionGate.allowsUnitedStates(send: send) else {
            return AccountQuotaResult(blocked: true, quotas: [])
        }

        let quotas = await withTaskGroup(of: AccountQuota.self) { group in
            for source in targets {
                let directory = URL(fileURLWithPath: DateUtils.expandTilde(source.path), isDirectory: true)
                group.addTask {
                    let fetched: FetchedAccountQuota
                    switch source.provider {
                    case .claude:
                        fetched = await ClaudeAccountQuota.fetch(
                            directory: directory,
                            homeDirectory: homeDirectory,
                            now: now,
                            send: send,
                            readKeychain: readKeychain,
                            invalidateKeychain: invalidateKeychain
                        )
                    case .antigravity:
                        fetched = await AntigravityAccountQuota.fetch(
                            directory: directory,
                            now: now,
                            send: send,
                            readKeychain: readAntigravityKeychain,
                            invalidateKeychain: invalidateAntigravityKeychain
                        )
                    case .cursor, .grok:
                        fetched = FetchedAccountQuota(windows: [], note: nil)
                    }
                    return AccountQuota(sourceID: source.id, windows: fetched.windows, note: fetched.note)
                }
            }
            var collected: [AccountQuota] = []
            for await quota in group {
                collected.append(quota)
            }
            return collected
        }
        return AccountQuotaResult(blocked: false, quotas: quotas)
    }
}

enum QuotaHTTP {
    static let live: QuotaHTTPSend = { request in
        let (data, response) = try await URLSession.shared.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        return QuotaHTTPResponse(statusCode: code, body: data)
    }
}

/// Confirms the current public IP is in the United States before any quota request.
/// `https://ipinfo.io/ip` is the address; `https://ipinfo.io/json` is the location of that same address.
enum QuotaRegionGate {
    static let addressURL = URL(string: "https://ipinfo.io/ip")!
    static let locationURL = URL(string: "https://ipinfo.io/json")!

    static func allowsUnitedStates(send: QuotaHTTPSend) async -> Bool {
        guard let address = await plaintext(addressURL, send: send).map(normalizeIP),
              let address,
              let location = await json(locationURL, send: send),
              let country = location["country"] as? String
        else {
            return false
        }
        if let reported = location["ip"] as? String {
            guard normalizeIP(reported) == address else { return false }
        }
        return country.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() == "US"
    }

    private static func plaintext(_ url: URL, send: QuotaHTTPSend) async -> String? {
        guard let response = try? await send(request(url, accept: "text/plain")),
              (200...299).contains(response.statusCode)
        else {
            return nil
        }
        let text = String(decoding: response.body, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    private static func json(_ url: URL, send: QuotaHTTPSend) async -> [String: Any]? {
        guard let response = try? await send(request(url, accept: "application/json")),
              (200...299).contains(response.statusCode)
        else {
            return nil
        }
        return QuotaJSON.object(response.body)
    }

    private static func request(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 5)
        request.httpMethod = "GET"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("LocalUsage/1.0", forHTTPHeaderField: "User-Agent")
        return request
    }

    static func normalizeIP(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if isIPv4(text) || isIPv6(text) { return text.lowercased() }
        return nil
    }

    private static func isIPv4(_ text: String) -> Bool {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return false }
        return parts.allSatisfy { part in
            guard !part.isEmpty, part.count <= 3, part.allSatisfy(\.isNumber),
                  let value = Int(part), (0...255).contains(value)
            else { return false }
            return true
        }
    }

    private static func isIPv6(_ text: String) -> Bool {
        let colons = text.filter { $0 == ":" }.count
        guard (2...7).contains(colons), text.count <= 45 else { return false }
        return text.allSatisfy { $0.isHexDigit || $0 == ":" }
    }
}

enum QuotaJSON {
    static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    static func number(_ value: Any?) -> Double? {
        if let number = value as? Double, number.isFinite { return number }
        if let number = value as? NSNumber {
            let value = number.doubleValue
            return value.isFinite ? value : nil
        }
        if let text = value as? String, let number = Double(text), number.isFinite { return number }
        return nil
    }

    static func percentFraction(_ value: Any?) -> Double? {
        guard let number = number(value) else { return nil }
        return min(1, max(0, number / 100))
    }

    static func isoDate(_ value: Any?) -> Date? {
        guard let text = value as? String else { return nil }
        return DateUtils.parseISOTimestamp(text)
    }
}

struct FetchedAccountQuota: Sendable {
    var windows: [QuotaWindow]
    var note: AccountQuotaNote?
}
