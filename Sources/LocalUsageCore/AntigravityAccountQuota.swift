import Foundation

enum AntigravityAccountQuota {
    /// Antigravity Desktop and CLI consume against the daily Cloud Code endpoint.
    static let loadURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    static let summaryURL = URL(string: "https://daily-cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!
    static let loadPayload = Data(
        #"{"metadata":{"ideType":"ANTIGRAVITY","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}"#.utf8
    )
    static let windowOrder = ["gemini-5h", "gemini-weekly"]
    static let argonGroupName = "Gemini 4 Argon"

    static var userAgent: String {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif
        // Google's retrieveUserQuotaSummary omits the Gemini Models group unless User-Agent carries a recent cl=.
        return "antigravity/2.36.0 (aidev_client; os_type=darwin; arch=\(arch); cl=999999999)"
    }

    static func fetch(accessToken: String, send: QuotaHTTPSend) async -> FetchedAccountQuota {
        guard let projectResponse = try? await send(cloudRequest(url: loadURL, token: accessToken, body: loadPayload)) else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }
        if projectResponse.statusCode == 401 || projectResponse.statusCode == 403 {
            return FetchedAccountQuota(windows: [], note: .expired)
        }
        guard (200...299).contains(projectResponse.statusCode) else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }

        let project = (QuotaJSON.object(projectResponse.body)?["cloudaicompanionProject"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let summaryBody: [String: String]
        if let project, !project.isEmpty {
            summaryBody = ["project": project]
        } else {
            summaryBody = [:]
        }
        guard let payload = try? JSONSerialization.data(withJSONObject: summaryBody),
              let summary = try? await send(cloudRequest(url: summaryURL, token: accessToken, body: payload))
        else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }
        if summary.statusCode == 401 || summary.statusCode == 403 {
            return FetchedAccountQuota(windows: [], note: .expired)
        }
        guard (200...299).contains(summary.statusCode) else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }
        return FetchedAccountQuota(windows: parseSummary(summary.body), note: nil)
    }

    static func parseSummary(_ data: Data) -> [QuotaWindow] {
        let groups = summaryGroups(data)
        let standard = groups.filter { $0["displayName"] as? String != argonGroupName }
        var byID: [String: QuotaWindow] = [:]
        for bucket in standard.flatMap(buckets(in:)) {
            guard let id = bucket["bucketId"] as? String, windowOrder.contains(id), byID[id] == nil else { continue }
            guard !isUnusable(bucket), let fraction = remainingUsed(bucket) else { continue }
            byID[id] = QuotaWindow(id: id, usedFraction: fraction, resetsAt: resetDate(bucket["resetTime"]))
        }
        var windows = windowOrder.compactMap { byID[$0] }
        if let argon = argonWindow(in: groups) {
            windows.append(argon)
        }
        return windows
    }

    private static func argonWindow(in groups: [[String: Any]]) -> QuotaWindow? {
        let weekly = groups
            .filter { $0["displayName"] as? String == argonGroupName }
            .flatMap(buckets(in:))
            .filter { $0["window"] as? String == "weekly" && !isUnusable($0) }
        guard weekly.count == 1, let bucket = weekly.first,
              let id = (bucket["bucketId"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !id.isEmpty, !windowOrder.contains(id),
              let fraction = remainingUsed(bucket)
        else { return nil }
        return QuotaWindow(id: "argon-weekly", usedFraction: fraction, resetsAt: resetDate(bucket["resetTime"]))
    }

    private static func resetDate(_ value: Any?) -> Date? {
        guard let date = QuotaJSON.isoDate(value), date.timeIntervalSince1970 > 0 else { return nil }
        return date
    }

    /// A missing flag is usable. `true` or a non-boolean flag drops the bucket.
    private static func isUnusable(_ bucket: [String: Any]) -> Bool {
        guard let flag = bucket["disabled"] else { return false }
        return flag as? Bool != false
    }

    private static func remainingUsed(_ bucket: [String: Any]) -> Double? {
        guard let remaining = QuotaJSON.number(bucket["remainingFraction"]), remaining.isFinite else { return nil }
        return 1 - min(1, max(0, remaining))
    }

    private static func summaryGroups(_ data: Data) -> [[String: Any]] {
        guard let object = QuotaJSON.object(data) else { return [] }
        if let groups = object["groups"] as? [[String: Any]] { return groups }
        if let response = object["response"] as? [String: Any],
           let groups = response["groups"] as? [[String: Any]] {
            return groups
        }
        return []
    }

    private static func buckets(in group: [String: Any]) -> [[String: Any]] {
        group["buckets"] as? [[String: Any]] ?? []
    }

    private static func cloudRequest(url: URL, token: String, body: Data) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}

// MARK: - Sign-in

extension AntigravityAccountQuota: AccountLimitsClient {
    /// Google has no saved resets.
    static let resetCreditsInterval: TimeInterval = .infinity
    static func fetchResetCredits(accessToken: String, now: Date, send: QuotaHTTPSend) async -> [ResetCredit]? { [] }

    /// Google "installed application" OAuth client, injected at build time into `Info.plist`
    /// (or overridden via environment variables) rather than hardcoded in source.
    struct OAuthClient: Equatable, Sendable {
        let id: String
        let secret: String

        static let idEnvKey = "LOCALUSAGE_AGY_OAUTH_CLIENT_ID"
        static let secretEnvKey = "LOCALUSAGE_AGY_OAUTH_CLIENT_SECRET"
        static let idPlistKey = "LocalUsageAntigravityOAuthClientID"
        static let secretPlistKey = "LocalUsageAntigravityOAuthClientSecret"

        static func resolve(
            infoDictionary: [String: Any]? = Bundle.main.infoDictionary,
            environment: [String: String] = ProcessInfo.processInfo.environment
        ) -> OAuthClient? {
            let envID = trimmed(environment[idEnvKey])
            let envSecret = trimmed(environment[secretEnvKey])
            if envID != nil || envSecret != nil {
                guard let envID, let envSecret else { return nil }
                return OAuthClient(id: envID, secret: envSecret)
            }
            guard let id = trimmed(infoDictionary?[idPlistKey]),
                  let secret = trimmed(infoDictionary?[secretPlistKey]) else {
                return nil
            }
            return OAuthClient(id: id, secret: secret)
        }

        private static func trimmed(_ raw: Any?) -> String? {
            guard let text = (raw as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { return nil }
            return text
        }
    }

    static let authorizeURL = URL(string: "https://accounts.google.com/o/oauth2/v2/auth")!
    static let tokenURL = URL(string: "https://oauth2.googleapis.com/token")!
    static let userInfoURL = URL(string: "https://www.googleapis.com/oauth2/v1/userinfo?alt=json")!
    /// Cloud Code quota reads take `cloud-platform`; `userinfo.email` names the account.
    static let scopes = "https://www.googleapis.com/auth/cloud-platform https://www.googleapis.com/auth/userinfo.email"
    static let callbackPort: UInt16 = 51121

    static func signIn(open: @escaping @Sendable (URL) -> Void, send: QuotaHTTPSend) async throws -> AccountLogin {
        try await signIn(client: OAuthClient.resolve(), open: open, send: send)
    }

    static func signIn(
        client: OAuthClient?,
        open: @escaping @Sendable (URL) -> Void,
        send: QuotaHTTPSend
    ) async throws -> AccountLogin {
        guard let client else { throw OAuthLoginError.notConfigured }
        let pkce = PKCE()
        let state = UUID().uuidString
        let server = try await LoopbackCallbackServer.start(state: state, port: callbackPort, path: "/oauth-callback")
        let code = try await authorizeInBrowser(
            authorizeURL, clientID: client.id, scopes: scopes, pkce: pkce, state: state, server: server,
            extraQuery: [URLQueryItem(name: "access_type", value: "offline"), URLQueryItem(name: "prompt", value: "consent")],
            open: open
        )
        let token = try await OAuthTokenResponse.exchange(OAuthRequest.form(tokenURL, fields: [
            "client_id": client.id,
            "client_secret": client.secret,
            "code": code,
            "grant_type": "authorization_code",
            "redirect_uri": server.redirectURI,
            "code_verifier": pkce.verifier
        ], userAgent: userAgent), send: send)
        var userInfo = URLRequest(url: userInfoURL, timeoutInterval: 15)
        userInfo.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        userInfo.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let email = (try? await send(userInfo)).flatMap { QuotaJSON.object($0.body)?["email"] as? String }
        return token.login(now: Date(), keepingRefreshToken: nil, email: email)
    }

    /// Google keeps the same refresh token and usually leaves it out of the answer.
    static func renew(_ refreshToken: String, send: QuotaHTTPSend) async throws -> OAuthTokenResponse {
        try await renew(refreshToken, client: OAuthClient.resolve(), send: send)
    }

    static func renew(
        _ refreshToken: String,
        client: OAuthClient?,
        send: QuotaHTTPSend
    ) async throws -> OAuthTokenResponse {
        guard let client else { throw LoginRenewalError.failed }
        return try await OAuthTokenResponse.renewal(OAuthRequest.form(tokenURL, fields: [
            "client_id": client.id,
            "client_secret": client.secret,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ], userAgent: userAgent), send: send)
    }
}
