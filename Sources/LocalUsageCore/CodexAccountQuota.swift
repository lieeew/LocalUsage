import Foundation

/// Reads the 5-hour / weekly limits of a ChatGPT account, the way the Codex CLI does.
enum CodexAccountQuota {
    static let usageURL = URL(string: "https://chatgpt.com/backend-api/wham/usage")!
    static let userAgent = "codex-cli"

    static func fetch(accessToken: String, send: QuotaHTTPSend) async -> FetchedAccountQuota {
        guard let response = try? await send(request(usageURL, accessToken: accessToken)) else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }
        // A 403 comes from the edge in front of the API, not from the sign-in.
        if response.statusCode == 401 {
            return FetchedAccountQuota(windows: [], note: .expired)
        }
        guard (200...299).contains(response.statusCode), let windows = parseUsage(response.body) else {
            return FetchedAccountQuota(windows: [], note: .requestFailed)
        }
        return FetchedAccountQuota(windows: windows, note: nil)
    }

    private static func request(_ url: URL, accessToken: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if let accountID = TokenClaims(accessToken: accessToken)?.accountID {
            request.setValue(accountID, forHTTPHeaderField: "ChatGPT-Account-Id")
        }
        return request
    }

    /// The account-wide windows; which ones exist depends on the plan (Free has a single 30-day one).
    static func parseUsage(_ data: Data) -> [QuotaWindow]? {
        guard let usage = try? JSONDecoder().decode(Usage.self, from: data) else { return nil }
        return [usage.rate_limit?.primary_window, usage.rate_limit?.secondary_window].compactMap { window in
            window.map {
                QuotaWindow(
                    minutes: $0.limit_window_seconds / 60, usedPercent: $0.used_percent, resetsAtSeconds: $0.reset_at
                )
            }
        }
    }

    private struct Usage: Decodable {
        let rate_limit: RateLimit?

        struct RateLimit: Decodable {
            let primary_window: Window?
            let secondary_window: Window?
        }

        struct Window: Decodable {
            let used_percent: Double
            let limit_window_seconds: Int
            let reset_at: Double?
        }
    }
}

// MARK: - Saved resets

extension CodexAccountQuota {
    static let resetCreditsURL = URL(string: "https://chatgpt.com/backend-api/wham/rate-limit-reset-credits")!
    /// Read along with every limits read.
    static let resetCreditsInterval: TimeInterval = 0

    static func fetchResetCredits(accessToken: String, now: Date, send: QuotaHTTPSend) async -> [ResetCredit]? {
        guard let response = try? await send(request(resetCreditsURL, accessToken: accessToken)),
              (200...299).contains(response.statusCode)
        else { return nil }
        return parseResetCredits(response.body)
    }

    /// `available_count` is the real total; OpenAI may list only some of the resets with their expiry.
    static func parseResetCredits(_ data: Data) -> [ResetCredit]? {
        guard let inventory = try? JSONDecoder().decode(ResetInventory.self, from: data) else { return nil }
        let listed = (inventory.credits ?? [])
            .filter { $0.status == nil || $0.status == "available" }
            .map { ResetCredit(count: 1, expiresAt: QuotaJSON.isoDate($0.expires_at)) }
        let unlisted = ResetCredit(count: max(0, inventory.available_count - listed.count), expiresAt: nil)
        return (listed + [unlisted]).groupedByExpiry()
    }

    private struct ResetInventory: Decodable {
        let available_count: Int
        let credits: [Credit]?

        struct Credit: Decodable {
            let status: String?
            let expires_at: String?
        }
    }
}

// MARK: - Sign-in

extension CodexAccountQuota: AccountLimitsClient {
    static let oauthClientID = "app_EMoamEEZ73f0CkXaXp7hrann"
    static let authorizeURL = URL(string: "https://auth.openai.com/oauth/authorize")!
    static let tokenURL = URL(string: "https://auth.openai.com/oauth/token")!
    /// Names the account and allows renewals; Codex's connector scopes aren't needed for limits.
    static let scopes = "openid profile email offline_access"
    /// The callback ports registered for the client. The Codex CLI and opencode sign in on the first.
    static let callbackPorts: [UInt16] = [1455, 1457]

    static func signIn(open: @escaping @Sendable (URL) -> Void, send: QuotaHTTPSend) async throws -> AccountLogin {
        let pkce = PKCE()
        let state = UUID().uuidString
        let server = try await LoopbackCallbackServer.start(
            state: state, firstFreeOf: callbackPorts, host: "127.0.0.1", path: "/auth/callback"
        )
        let code = try await authorizeInBrowser(
            authorizeURL, clientID: oauthClientID, scopes: scopes, pkce: pkce, state: state, server: server,
            extraQuery: [
                URLQueryItem(name: "id_token_add_organizations", value: "true"),
                URLQueryItem(name: "codex_cli_simplified_flow", value: "true"),
                URLQueryItem(name: "originator", value: "codex_cli_rs")
            ],
            open: open
        )
        let token = try await OAuthTokenResponse.exchange(OAuthRequest.form(tokenURL, fields: [
            "grant_type": "authorization_code",
            "client_id": oauthClientID,
            "code": code,
            "redirect_uri": server.redirectURI,
            "code_verifier": pkce.verifier
        ], userAgent: userAgent), send: send)
        return token.login(
            now: Date(), keepingRefreshToken: nil, email: TokenClaims(accessToken: token.accessToken)?.email
        )
    }

    /// OpenAI rotates the refresh token on every renewal; the caller must keep the new one.
    static func renew(_ refreshToken: String, send: QuotaHTTPSend) async throws -> OAuthTokenResponse {
        try await OAuthTokenResponse.renewal(OAuthRequest.json(tokenURL, fields: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": oauthClientID
        ], userAgent: userAgent), send: send)
    }

    /// What OpenAI's access token (a JWT) says about the account it belongs to.
    struct TokenClaims: Decodable {
        private let auth: Auth?
        private let profile: Profile?

        var accountID: String? { auth?.chatgpt_account_id }
        var email: String? { profile?.email }

        private struct Auth: Decodable { let chatgpt_account_id: String? }
        private struct Profile: Decodable { let email: String? }

        private enum CodingKeys: String, CodingKey {
            case auth = "https://api.openai.com/auth"
            case profile = "https://api.openai.com/profile"
        }

        init?(accessToken: String) {
            let parts = accessToken.split(separator: ".")
            guard parts.count == 3,
                  let payload = PKCE.decodeBase64URL(String(parts[1])),
                  let claims = try? JSONDecoder().decode(Self.self, from: payload)
            else { return nil }
            self = claims
        }
    }
}
