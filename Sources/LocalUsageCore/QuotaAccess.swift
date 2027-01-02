import Foundation

public struct QuotaWindow: Codable, Hashable, Sendable, Identifiable {
    public var id: String
    /// Share of the window already used, from 0 to 1.
    public var usedFraction: Double
    public var resetsAt: Date?

    public init(id: String, usedFraction: Double, resetsAt: Date?) {
        self.id = id
        self.usedFraction = usedFraction
        self.resetsAt = resetsAt
    }

    /// A window as OpenAI reports it: by its length, with the used share in percent.
    init(minutes: Int, usedPercent: Double, resetsAtSeconds: Double?) {
        self.init(
            id: Self.id(minutes: minutes),
            usedFraction: min(1, max(0, usedPercent / 100)),
            resetsAt: resetsAtSeconds.map(Date.init(timeIntervalSince1970:))
        )
    }

    static let rollingIDPrefix = "rolling:"

    /// The id of a window known only by its length.
    private static func id(minutes: Int) -> String {
        let hours = max(1, Int((Double(minutes) / 60).rounded()))
        switch hours {
        case 5: return "five_hour"
        case 7 * 24: return "seven_day"
        default: return "\(rollingIDPrefix)\(hours)"
        }
    }

    /// The length in hours of a window that has no name of its own.
    public var rollingHours: Int? {
        id.hasPrefix(Self.rollingIDPrefix) ? Int(id.dropFirst(Self.rollingIDPrefix.count)) : nil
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
    /// The LocalUsage sign-in's account, when there is one.
    public var email: String?
    public var resetCredits: [ResetCredit]

    public var id: String { sourceID }

    public var isSignedIn: Bool { note != .signedOut }

    public init(
        sourceID: String,
        windows: [QuotaWindow],
        note: AccountQuotaNote?,
        email: String? = nil,
        resetCredits: [ResetCredit] = []
    ) {
        self.sourceID = sourceID
        self.windows = windows
        self.note = note
        self.email = email
        self.resetCredits = resetCredits
    }
}

public enum QuotaAccessBlockReason: Equatable, Sendable {
    case nonUS(ip: String, country: String)
    case lookupFailed
}

public struct AccountQuotaResult: Equatable, Sendable {
    public var blockReason: QuotaAccessBlockReason?
    public var quotas: [AccountQuota]

    public var blocked: Bool { blockReason != nil }

    public init(blockReason: QuotaAccessBlockReason? = nil, quotas: [AccountQuota]) {
        self.blockReason = blockReason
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
    private static let liveSessions = AccountSessions(store: KeychainAccountLoginStore()) { client, login in
        try await AccountSignIn.renew(login, with: client, now: Date(), send: QuotaHTTP.live)
    }

    public static func load(sources: [TrackedSource], now: Date = Date()) async -> AccountQuotaResult {
        await load(sources: sources, now: now, send: QuotaHTTP.live, sessions: liveSessions)
    }

    static func load(
        sources: [TrackedSource],
        now: Date = Date(),
        send: @escaping QuotaHTTPSend,
        sessions: AccountSessions
    ) async -> AccountQuotaResult {
        let targets = sources.compactMap { source in
            source.readsAccountLimits ? source.provider.accountLimitsClient.map { (source, $0) } : nil
        }
        guard !targets.isEmpty else {
            return AccountQuotaResult(quotas: [])
        }
        if let blockReason = await QuotaRegionGate.checkUnitedStates(send: send) {
            return AccountQuotaResult(blockReason: blockReason, quotas: [])
        }

        let quotas = await withTaskGroup(of: AccountQuota.self) { group in
            for (source, client) in targets {
                group.addTask {
                    await sessions.quota(for: source, client: client, now: now, send: send)
                }
            }
            var collected: [AccountQuota] = []
            for await quota in group {
                collected.append(quota)
            }
            return collected
        }
        return AccountQuotaResult(quotas: quotas)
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
/// Queries single-request endpoints that return both IP and country in one round trip,
/// falling back across providers on network/rate-limit errors while failing closed on any
/// confirmed non-US country or total lookup failure.
enum QuotaRegionGate {
    static let cloudflareTraceURL = URL(string: "https://www.cloudflare.com/cdn-cgi/trace")!
    static let ipinfoURL = URL(string: "https://ipinfo.io/json")!
    static let countryIsURL = URL(string: "https://api.country.is/")!
    static let requestTimeout: TimeInterval = 8
    /// A generic client name, so the IP lookup doesn't announce LocalUsage.
    static let userAgent = "curl/8.7.1"

    private struct Provider: Sendable {
        enum Format: Sendable {
            case cloudflareTrace
            case json

            var accept: String {
                switch self {
                case .cloudflareTrace: return "text/plain"
                case .json: return "application/json"
                }
            }

            func parse(_ data: Data) -> (ip: String, country: String)? {
                switch self {
                case .cloudflareTrace: return QuotaRegionGate.parseCloudflareTrace(data)
                case .json: return QuotaRegionGate.parseJSONLocation(data)
                }
            }
        }

        let url: URL
        let format: Format
    }

    private static let providers: [Provider] = [
        Provider(url: cloudflareTraceURL, format: .cloudflareTrace),
        Provider(url: ipinfoURL, format: .json),
        Provider(url: countryIsURL, format: .json)
    ]

    /// Returns `nil` when the current exit IP is confirmed to be in the United States,
    /// or the specific `QuotaAccessBlockReason` otherwise.
    static func checkUnitedStates(send: QuotaHTTPSend) async -> QuotaAccessBlockReason? {
        for provider in providers {
            guard let response = try? await send(request(provider.url, accept: provider.format.accept)),
                  (200...299).contains(response.statusCode),
                  let resolved = provider.format.parse(response.body)
            else {
                continue
            }
            if resolved.country == "US" {
                return nil
            }
            return .nonUS(ip: resolved.ip, country: resolved.country)
        }
        return .lookupFailed
    }

    private static func request(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
        request.httpMethod = "GET"
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    private static func parseCloudflareTrace(_ data: Data) -> (ip: String, country: String)? {
        let text = String(decoding: data, as: UTF8.self)
        var rawIP: String?
        var rawCountry: String?
        for line in text.split(whereSeparator: \.isNewline) {
            guard let sep = line.firstIndex(of: "=") else { continue }
            let key = line[..<sep]
            let value = String(line[line.index(after: sep)...])
            if key == "ip" {
                rawIP = value
            } else if key == "loc" {
                rawCountry = value
            }
        }
        guard let rawIP, let ip = normalizeIP(rawIP),
              let rawCountry, let country = normalizeCountry(rawCountry)
        else {
            return nil
        }
        return (ip, country)
    }

    private static func parseJSONLocation(_ data: Data) -> (ip: String, country: String)? {
        guard let object = QuotaJSON.object(data),
              let rawIP = object["ip"] as? String,
              let ip = normalizeIP(rawIP),
              let rawCountry = object["country"] as? String,
              let country = normalizeCountry(rawCountry)
        else {
            return nil
        }
        return (ip, country)
    }

    static func normalizeCountry(_ raw: String) -> String? {
        let code = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard code.count == 2,
              code.allSatisfy({ $0.isASCII && $0.isLetter }),
              code != "XX"
        else {
            return nil
        }
        return code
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
