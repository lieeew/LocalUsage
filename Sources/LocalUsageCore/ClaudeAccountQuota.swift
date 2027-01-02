import Foundation

enum ClaudeAccountQuota {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let userAgent = "claude-cli/2.1.294 (external, cli)"

    static func fetch(accessToken: String, send: QuotaHTTPSend) async -> FetchedAccountQuota {
        guard let response = try? await send(request(usageURL, accessToken: accessToken)) else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }
        if response.statusCode == 401 || response.statusCode == 403 {
            return FetchedAccountQuota(windows: [], note: .expired)
        }
        guard (200...299).contains(response.statusCode), QuotaJSON.object(response.body) != nil else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }
        return FetchedAccountQuota(windows: parseUsage(response.body), note: nil)
    }

    private static func request(_ url: URL, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }

    static func parseUsage(_ data: Data) -> [QuotaWindow] {
        guard let body = QuotaJSON.object(data) else { return [] }
        var windows: [QuotaWindow] = []
        appendWindow(body["five_hour"], id: "five_hour", to: &windows)
        appendWindow(body["seven_day"], id: "seven_day", to: &windows)
        appendWindow(body["seven_day_sonnet"], id: "seven_day_sonnet", to: &windows)
        if let limits = body["limits"] as? [Any] {
            for entry in limits {
                guard let object = entry as? [String: Any],
                      object["kind"] as? String == "weekly_scoped",
                      let scope = object["scope"] as? [String: Any],
                      let model = scope["model"] as? [String: Any],
                      let name = (model["display_name"] as? String)?
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      !name.isEmpty,
                      let fraction = QuotaJSON.percentFraction(object["percent"])
                else { continue }
                let id = "weekly_scoped:\(name)"
                guard !windows.contains(where: { $0.id == id }) else { continue }
                windows.append(QuotaWindow(
                    id: id,
                    usedFraction: fraction,
                    resetsAt: QuotaJSON.isoDate(object["resets_at"])
                ))
            }
        }
        return windows
    }

    private static func appendWindow(_ value: Any?, id: String, to windows: inout [QuotaWindow]) {
        guard let object = value as? [String: Any],
              let fraction = QuotaJSON.percentFraction(object["utilization"])
        else { return }
        windows.append(QuotaWindow(
            id: id,
            usedFraction: fraction,
            resetsAt: QuotaJSON.isoDate(object["resets_at"])
        ))
    }
}

// MARK: - Saved resets

extension ClaudeAccountQuota {
    /// The usage read, asking for the saved resets too; the plain one leaves them out.
    static let resetCreditsURL = URL(string: "https://api.anthropic.com/api/oauth/usage?cedar_ember=1&skip_spend=1")!
    /// Anthropic answers 429 when this variant is polled like the plain one.
    static let resetCreditsInterval: TimeInterval = 60 * 60

    static func fetchResetCredits(accessToken: String, now: Date, send: QuotaHTTPSend) async -> [ResetCredit]? {
        guard let response = try? await send(request(resetCreditsURL, accessToken: accessToken)),
              (200...299).contains(response.statusCode)
        else { return nil }
        return parseResetCredits(response.body, now: now)
    }

    static func parseResetCredits(_ data: Data, now: Date) -> [ResetCredit]? {
        guard let status = QuotaJSON.object(data)?["cedar_ember"] as? [String: Any],
              let eligible = status["eligible"] as? Bool
        else { return nil }
        guard eligible, let grants = status["grants"] as? [[String: Any]] else { return [] }
        return grants.compactMap { grant in
            guard let left = grant["resets_left"] as? Int,
                  grant["paused"] as? Bool != true,
                  QuotaJSON.isoDate(grant["starts_at"]).map({ $0 <= now }) ?? true
            else { return nil }
            return ResetCredit(count: left, expiresAt: QuotaJSON.isoDate(grant["ends_at"]))
        }.groupedByExpiry()
    }
}

// MARK: - Sign-in

extension ClaudeAccountQuota: AccountLimitsClient {
    static let oauthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    static let authorizeURL = URL(string: "https://claude.ai/oauth/authorize")!
    static let tokenURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    static let profileURL = URL(string: "https://api.anthropic.com/api/oauth/profile")!
    /// `/api/oauth/usage` needs `user:profile` and nothing else.
    static let scopes = "user:profile"

    static func signIn(open: @escaping @Sendable (URL) -> Void, send: QuotaHTTPSend) async throws -> AccountLogin {
        let pkce = PKCE()
        let state = UUID().uuidString
        let server = try await LoopbackCallbackServer.start(state: state)
        let code = try await authorizeInBrowser(
            authorizeURL, clientID: oauthClientID, scopes: scopes, pkce: pkce, state: state, server: server,
            extraQuery: [URLQueryItem(name: "code", value: "true")], open: open
        )
        let token = try await OAuthTokenResponse.exchange(OAuthRequest.json(tokenURL, fields: [
            "grant_type": "authorization_code",
            "client_id": oauthClientID,
            "code": code,
            "state": state,
            "redirect_uri": server.redirectURI,
            "code_verifier": pkce.verifier
        ], userAgent: userAgent), send: send)
        var profile = URLRequest(url: profileURL, timeoutInterval: 15)
        profile.setValue("Bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
        profile.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        profile.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let body = (try? await send(profile)).flatMap { QuotaJSON.object($0.body) }
        let email = (body?["account"] as? [String: Any])?["email"] as? String ?? body?["email"] as? String
        return token.login(now: Date(), keepingRefreshToken: nil, email: email)
    }

    /// Claude rotates the refresh token on every renewal; the caller must keep the new one.
    static func renew(_ refreshToken: String, send: QuotaHTTPSend) async throws -> OAuthTokenResponse {
        try await OAuthTokenResponse.renewal(OAuthRequest.json(tokenURL, fields: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": oauthClientID,
            "scope": scopes
        ], userAgent: userAgent), send: send)
    }
}
