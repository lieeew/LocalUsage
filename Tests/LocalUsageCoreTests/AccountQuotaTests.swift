import Foundation
import SQLite3
import Testing
@testable import LocalUsageCore

@Suite("Account quotas")
struct AccountQuotaTests {
    private struct Call: Sendable {
        var url: String
        var authorization: String?
        var userAgent: String?
        var beta: String?
        var body: String
    }

    private actor HTTPLog {
        private(set) var calls: [Call] = []
        var handler: @Sendable (Call) -> QuotaHTTPResponse

        init(handler: @escaping @Sendable (Call) -> QuotaHTTPResponse) {
            self.handler = handler
        }

        func send(_ request: URLRequest) -> QuotaHTTPResponse {
            let call = Call(
                url: request.url?.absoluteString ?? "",
                authorization: request.value(forHTTPHeaderField: "Authorization"),
                userAgent: request.value(forHTTPHeaderField: "User-Agent"),
                beta: request.value(forHTTPHeaderField: "anthropic-beta"),
                body: String(decoding: request.httpBody ?? Data(), as: UTF8.self)
            )
            calls.append(call)
            return handler(call)
        }

        func recorded() -> [Call] { calls }
    }

    /// In-memory stand-in for the Keychain login store.
    private final class MemoryLogins: AccountLoginStore, @unchecked Sendable {
        private let lock = NSLock()
        private var logins: [String: AccountLogin]

        init(_ logins: [String: AccountLogin] = [:]) {
            self.logins = logins
        }

        func load(sourceID: String) -> AccountLogin? {
            lock.lock()
            defer { lock.unlock() }
            return logins[sourceID]
        }

        func save(_ login: AccountLogin, sourceID: String) throws {
            lock.lock()
            logins[sourceID] = login
            lock.unlock()
        }

        func delete(sourceID: String) {
            lock.lock()
            logins[sourceID] = nil
            lock.unlock()
        }
    }

    private actor RenewLog {
        private(set) var refreshTokens: [String] = []

        func record(_ token: String?) {
            refreshTokens.append(token ?? "")
        }
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func tempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-Quota-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func source(_ id: String, _ provider: ProviderKind, showsLimits: Bool = true) -> TrackedSource {
        TrackedSource(
            id: id, provider: provider, displayName: id, path: "/tmp/\(id)",
            isEnabled: true, isAutoDiscovered: true, showsAccountLimits: showsLimits
        )
    }

    private func login(_ token: String, refresh: String? = "refresh-1", expiresIn seconds: TimeInterval = 3_600) -> AccountLogin {
        AccountLogin(accessToken: token, refreshToken: refresh, expiresAt: now.addingTimeInterval(seconds), email: "me@example.com")
    }

    private func sessions(
        _ store: AccountLoginStore,
        log: RenewLog = RenewLog(),
        renew: @escaping @Sendable (AccountLogin) throws -> AccountLogin = { _ in throw LoginRenewalError.failed }
    ) -> AccountSessions {
        AccountSessions(store: store) { _, login in
            await log.record(login.refreshToken)
            return try renew(login)
        }
    }

    private static func ok(_ body: String) -> QuotaHTTPResponse {
        QuotaHTTPResponse(statusCode: 200, body: Data(body.utf8))
    }

    /// A US IP via Cloudflare trace, plus `usage` for Claude's usage endpoint and a one-bucket summary for AGY.
    private func unitedStates(
        _ country: String = "US",
        ip: String = "8.8.8.8",
        usage: @escaping @Sendable (Call) -> QuotaHTTPResponse = { _ in ok(#"{"seven_day":{"utilization":10}}"#) }
    ) -> @Sendable (Call) -> QuotaHTTPResponse {
        { call in
            if call.url == QuotaRegionGate.cloudflareTraceURL.absoluteString {
                return Self.ok("fl=29f1\nh=www.cloudflare.com\nip=\(ip)\nloc=\(country)\n")
            }
            if call.url == ClaudeAccountQuota.usageURL.absoluteString {
                return usage(call)
            }
            if call.url == AntigravityAccountQuota.loadURL.absoluteString {
                return Self.ok(#"{"cloudaicompanionProject":"p"}"#)
            }
            if call.url == AntigravityAccountQuota.summaryURL.absoluteString {
                return Self.ok(#"{"groups":[{"displayName":"Gemini","buckets":[{"bucketId":"gemini-5h","remainingFraction":0.5}]}]}"#)
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
    }

    @Test("A non-US IP stops the quota requests immediately without falling back")
    func blocksOutsideTheUnitedStates() async {
        let http = HTTPLog(handler: unitedStates("CN", ip: "1.2.3.4"))
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(MemoryLogins(["claude:default": login("secret")]))
        )
        #expect(result.blocked)
        #expect(result.blockReason == .nonUS(ip: "1.2.3.4", country: "CN"))
        #expect(result.quotas.isEmpty)
        let calls = await http.recorded()
        #expect(calls.map(\.url) == [
            QuotaRegionGate.cloudflareTraceURL.absoluteString
        ])
        #expect(calls.allSatisfy { $0.authorization == nil })
    }

    @Test("Falls back to ipinfo.io when Cloudflare trace fails or returns unknown loc")
    func fallsBackToIPInfo() async {
        let http = HTTPLog { call in
            if call.url == QuotaRegionGate.cloudflareTraceURL.absoluteString {
                return Self.ok("ip=8.8.8.8\nloc=XX\n")
            }
            if call.url == QuotaRegionGate.ipinfoURL.absoluteString {
                return Self.ok(#"{"ip":"8.8.8.8","country":"US"}"#)
            }
            if call.url == ClaudeAccountQuota.usageURL.absoluteString {
                return Self.ok(#"{"seven_day":{"utilization":10}}"#)
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(MemoryLogins(["claude:default": login("secret")]))
        )
        #expect(!result.blocked)
        #expect(result.blockReason == nil)
        #expect(result.quotas.count == 1)
        let calls = await http.recorded()
        #expect(calls.map(\.url) == [
            QuotaRegionGate.cloudflareTraceURL.absoluteString,
            QuotaRegionGate.ipinfoURL.absoluteString,
            ClaudeAccountQuota.usageURL.absoluteString,
            ClaudeAccountQuota.resetCreditsURL.absoluteString
        ])
    }

    @Test("Falls back to api.country.is when Cloudflare and ipinfo fail")
    func fallsBackToCountryIs() async {
        let http = HTTPLog { call in
            if call.url == QuotaRegionGate.cloudflareTraceURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 503, body: Data())
            }
            if call.url == QuotaRegionGate.ipinfoURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 429, body: Data())
            }
            if call.url == QuotaRegionGate.countryIsURL.absoluteString {
                return Self.ok(#"{"ip":"8.8.8.8","country":"US"}"#)
            }
            if call.url == ClaudeAccountQuota.usageURL.absoluteString {
                return Self.ok(#"{"seven_day":{"utilization":10}}"#)
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(MemoryLogins(["claude:default": login("secret")]))
        )
        #expect(!result.blocked)
        #expect(result.quotas.count == 1)
    }

    @Test("Blocks with lookupFailed when all IP lookup providers fail")
    func blocksWhenAllProvidersFail() async {
        let http = HTTPLog { _ in QuotaHTTPResponse(statusCode: 503, body: Data()) }
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(MemoryLogins(["claude:default": login("secret")]))
        )
        #expect(result.blocked)
        #expect(result.blockReason == .lookupFailed)
        #expect(result.quotas.isEmpty)
        let calls = await http.recorded()
        #expect(calls.map(\.url) == [
            QuotaRegionGate.cloudflareTraceURL.absoluteString,
            QuotaRegionGate.ipinfoURL.absoluteString,
            QuotaRegionGate.countryIsURL.absoluteString
        ])
        #expect(!calls.contains { $0.url.contains("api.anthropic.com") })
    }

    @Test("Each source reads its limits with its own LocalUsage sign-in")
    func separatesAccounts() async {
        let store = MemoryLogins([
            "claude:default": login("default-token"),
            "claude:work": login("work-token"),
            "agy:cli": login("agy-token")
        ])
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude), source("claude:work", .claude), source("agy:cli", .antigravity)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(store)
        )
        let byID = Dictionary(uniqueKeysWithValues: result.quotas.map { ($0.sourceID, $0) })
        #expect(byID["claude:default"]?.windows.map(\.id) == ["seven_day"])
        #expect(byID["claude:work"]?.windows.map(\.id) == ["seven_day"])
        #expect(byID["agy:cli"]?.windows.map(\.id) == ["gemini-5h"])
        #expect(result.quotas.allSatisfy { $0.note == nil && $0.email == "me@example.com" })

        let calls = await http.recorded()
        let usage = calls.filter { $0.url == ClaudeAccountQuota.usageURL.absoluteString }
        #expect(usage.compactMap(\.authorization).sorted() == ["Bearer default-token", "Bearer work-token"])
        #expect(usage.allSatisfy { $0.userAgent == ClaudeAccountQuota.userAgent && $0.beta == "oauth-2025-04-20" })
        let cloud = calls.filter { $0.url.contains("cloudcode-pa.googleapis.com") }
        #expect(cloud.count == 2)
        #expect(cloud.allSatisfy { $0.authorization == "Bearer agy-token" })
        #expect(calls.allSatisfy { !($0.userAgent ?? "").contains("LocalUsage") })
    }

    @Test("Hidden limits send nothing and keep the saved sign-in for when they're shown again")
    func hiddenLimitsKeepTheSignIn() async {
        let store = MemoryLogins(["agy:cli": login("agy-token", expiresIn: 60)])
        let log = RenewLog()
        let http = HTTPLog(handler: unitedStates())
        let hidden = await AccountQuotaLoader.load(
            sources: [source("agy:cli", .antigravity, showsLimits: false)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(store, log: log)
        )
        #expect(!hidden.blocked)
        #expect(hidden.quotas.isEmpty)
        #expect(await http.recorded().isEmpty)
        #expect(await log.refreshTokens.isEmpty)
        #expect(store.load(sourceID: "agy:cli")?.accessToken == "agy-token")

        let shown = await AccountQuotaLoader.load(
            sources: [source("agy:cli", .antigravity)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(store, log: log) { $0 }
        )
        #expect(shown.quotas.map(\.windows.count) == [1])
        #expect(await http.recorded().contains { $0.authorization == "Bearer agy-token" })
    }

    @Test("Limits are opt-in, including for sources saved before the setting existed")
    func limitsAreOptIn() throws {
        let legacy = #"{"id":"agy:antigravity","provider":"antigravity","displayName":"AGY","path":"/tmp/a","isEnabled":true,"isAutoDiscovered":true}"#
        let decoded = try JSONDecoder().decode(TrackedSource.self, from: Data(legacy.utf8))
        #expect(!decoded.showsAccountLimits)
        #expect(!decoded.readsAccountLimits)
        #expect(!TrackedSource(id: "c", provider: .claude, displayName: "c", path: "/tmp/c").readsAccountLimits)

        var shown = decoded
        shown.showsAccountLimits = true
        let roundTrip = try JSONDecoder().decode(TrackedSource.self, from: JSONEncoder().encode(shown))
        #expect(roundTrip == shown)
        #expect(roundTrip.readsAccountLimits)
    }

    @Test("Token renewals carry the provider's client User-Agent")
    func renewalsUseClientUserAgent() async throws {
        let http = HTTPLog { _ in Self.ok(#"{"access_token":"a2","expires_in":3600}"#) }
        _ = try await ClaudeAccountQuota.renew("r1") { await http.send($0) }
        _ = try await AntigravityAccountQuota.renew(
            "r1",
            client: .init(id: "test-client-id", secret: "test-client-secret")
        ) { await http.send($0) }
        let agents = await http.recorded().map(\.userAgent)
        #expect(agents == [ClaudeAccountQuota.userAgent, AntigravityAccountQuota.userAgent])
    }

    @Test("AGY OAuth client resolves from Info.plist or environment and refuses incomplete pairs")
    func agyOAuthClientResolutionAndFallback() async throws {
        typealias Client = AntigravityAccountQuota.OAuthClient
        let plist: [String: Any] = [
            Client.idPlistKey: " plist-id ",
            Client.secretPlistKey: "plist-secret\n"
        ]
        #expect(Client.resolve(infoDictionary: plist, environment: [:]) == Client(id: "plist-id", secret: "plist-secret"))
        #expect(Client.resolve(infoDictionary: plist, environment: [
            Client.idEnvKey: "env-id",
            Client.secretEnvKey: "env-secret"
        ]) == Client(id: "env-id", secret: "env-secret"))
        // Blank env strings fall back to Info.plist; a partial env pair never mixes with Info.plist.
        #expect(Client.resolve(infoDictionary: plist, environment: [
            Client.idEnvKey: "   ",
            Client.secretEnvKey: ""
        ]) == Client(id: "plist-id", secret: "plist-secret"))
        #expect(Client.resolve(infoDictionary: plist, environment: [Client.idEnvKey: "env-id"]) == nil)
        #expect(Client.resolve(infoDictionary: [Client.idPlistKey: "plist-id"], environment: [:]) == nil)
        #expect(Client.resolve(infoDictionary: nil, environment: [:]) == nil)

        let http = HTTPLog { _ in Self.ok("{}") }
        await #expect(throws: OAuthLoginError.notConfigured) {
            _ = try await AntigravityAccountQuota.signIn(client: nil, open: { _ in
                Issue.record("Should not open browser when OAuth client is not configured")
            }, send: { await http.send($0) })
        }
        await #expect(throws: LoginRenewalError.failed) {
            _ = try await AntigravityAccountQuota.renew("r1", client: nil) { await http.send($0) }
        }
        #expect(await http.recorded().isEmpty)
    }

    @Test("A source without a sign-in sends nothing and asks to sign in")
    func signedOutSendsNothing() async {
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(MemoryLogins())
        )
        #expect(result.quotas.map(\.note) == [.signedOut])
        #expect(result.quotas.first?.isSignedIn == false)
        #expect(!(await http.recorded()).contains { $0.authorization != nil })
    }

    @Test("A token about to expire is renewed first and the rotated refresh token is kept")
    func renewsBeforeExpiry() async {
        let store = MemoryLogins(["claude:default": login("old-token", refresh: "refresh-1", expiresIn: 60)])
        let log = RenewLog()
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(store, log: log) { old in
                AccountLogin(accessToken: "new-token", refreshToken: "refresh-2", expiresAt: self.now.addingTimeInterval(3_600), email: old.email)
            }
        )
        #expect(result.quotas.first?.note == nil)
        #expect(await log.refreshTokens == ["refresh-1"])
        #expect(store.load(sourceID: "claude:default")?.refreshToken == "refresh-2")
        let usage = await http.recorded().filter { $0.url == ClaudeAccountQuota.usageURL.absoluteString }
        #expect(usage.map(\.authorization) == ["Bearer new-token"])
    }

    @Test("A refused token is renewed once and the read retried")
    func renewsAfterUnauthorized() async {
        let store = MemoryLogins(["claude:default": login("revoked-token")])
        let http = HTTPLog(handler: unitedStates(usage: { call in
            call.authorization == "Bearer revoked-token"
                ? QuotaHTTPResponse(statusCode: 401, body: Data())
                : Self.ok(#"{"five_hour":{"utilization":20}}"#)
        }))
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(store) { _ in self.login("fresh-token", refresh: "refresh-2") }
        )
        #expect(result.quotas.first?.note == nil)
        #expect(result.quotas.first?.windows.map(\.id) == ["five_hour"])
        let usage = await http.recorded().filter { $0.url == ClaudeAccountQuota.usageURL.absoluteString }
        #expect(usage.map(\.authorization) == ["Bearer revoked-token", "Bearer fresh-token"])
    }

    @Test("A refused renewal ends the sign-in; a failed one keeps a still-valid token")
    func renewalOutcomes() async {
        let refused = MemoryLogins(["claude:default": login("t", expiresIn: 60)])
        let refusedResult = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await HTTPLog(handler: self.unitedStates()).send($0) },
            sessions: sessions(refused) { _ in throw LoginRenewalError.refused }
        )
        #expect(refusedResult.quotas.map(\.note) == [.expired])
        #expect(refusedResult.quotas.first?.isSignedIn == true)

        let outage = MemoryLogins(["claude:default": login("still-good", expiresIn: 60)])
        let http = HTTPLog(handler: unitedStates())
        let outageResult = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(outage) { _ in throw LoginRenewalError.failed }
        )
        #expect(outageResult.quotas.first?.note == nil)
        let usage = await http.recorded().filter { $0.url == ClaudeAccountQuota.usageURL.absoluteString }
        #expect(usage.map(\.authorization) == ["Bearer still-good"])

        let lapsed = MemoryLogins(["claude:default": login("lapsed", expiresIn: -60)])
        let lapsedResult = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude)],
            now: now,
            send: { await HTTPLog(handler: self.unitedStates()).send($0) },
            sessions: sessions(lapsed) { _ in throw LoginRenewalError.failed }
        )
        #expect(lapsedResult.quotas.map(\.note) == [.requestFailed])
    }

    @Test("Renewal answers: rotated or kept refresh token, refusal codes, and outages")
    func parsesRenewalAnswers() async throws {
        let request = URLRequest(url: ClaudeAccountQuota.tokenURL)
        let rotated = try await OAuthTokenResponse.renewal(request) { _ in
            Self.ok(#"{"access_token":"a2","refresh_token":"r2","expires_in":3600}"#)
        }
        let rotatedLogin = rotated.login(now: now, keepingRefreshToken: "r1", email: "x")
        #expect(rotatedLogin.refreshToken == "r2")
        #expect(rotatedLogin.expiresAt == now.addingTimeInterval(3_600))

        let google = try await OAuthTokenResponse.renewal(request) { _ in
            Self.ok(#"{"access_token":"g2","expires_in":3599}"#)
        }
        #expect(google.login(now: now, keepingRefreshToken: "r1", email: nil).refreshToken == "r1")

        await #expect(throws: LoginRenewalError.refused) {
            _ = try await OAuthTokenResponse.renewal(request) { _ in
                QuotaHTTPResponse(statusCode: 400, body: Data(#"{"error":"invalid_grant"}"#.utf8))
            }
        }
        await #expect(throws: LoginRenewalError.failed) {
            _ = try await OAuthTokenResponse.renewal(request) { _ in
                QuotaHTTPResponse(statusCode: 429, body: Data(#"{"error":"rate_limited"}"#.utf8))
            }
        }
        await #expect(throws: LoginRenewalError.failed) {
            _ = try await OAuthTokenResponse.renewal(request) { _ in Self.ok("not json") }
        }
    }

    @Test("The loopback callback only accepts its own path and state")
    func readsCallbackRequests() throws {
        func outcome(_ line: String) -> (Int, String?) {
            let result = LoopbackCallbackServer.outcome(forRequestHead: line + "\r\nHost: localhost", path: "/callback", state: "s1")
            return (result.status, try? result.result?.get())
        }
        #expect(outcome("GET /callback?code=abc&state=s1 HTTP/1.1") == (200, "abc"))
        #expect(outcome("GET /callback?code=abc&state=other HTTP/1.1").0 == 400)
        #expect(outcome("GET /favicon.ico HTTP/1.1").0 == 404)
        #expect(outcome("POST /callback?code=abc&state=s1 HTTP/1.1").0 == 405)
        let denied = LoopbackCallbackServer.outcome(forRequestHead: "GET /callback?error=access_denied&state=s1 HTTP/1.1", path: "/callback", state: "s1")
        #expect(denied.status == 400)
        #expect(throws: OAuthLoginError.authorizationFailed("access_denied")) { try denied.result?.get() }
    }

    @Test("PKCE challenge is the S256 of the verifier")
    func pkceChallenge() {
        let pkce = PKCE()
        #expect(pkce.verifier.count == 43)
        #expect(!pkce.challenge.contains { "+/=".contains($0) })
        #expect(pkce.challenge != pkce.verifier)
    }

    @Test("Saving a login sends the secret as hex on stdin and refuses unquotable ids")
    func buildsKeychainSaveCommand() throws {
        let command = try #require(KeychainAccountLoginStore.saveCommand(Data("{}".utf8), sourceID: "claude:work"))
        #expect(String(decoding: command, as: UTF8.self)
            == "add-generic-password -U -s \"LocalUsage-account-login\" -a \"claude:work\" -X 7b7d\n")
        #expect(KeychainAccountLoginStore.saveCommand(Data(), sourceID: "bad\"id") == nil)
        #expect(KeychainAccountLoginStore.saveCommand(Data(), sourceID: "") == nil)
    }

    @Test("Cursor alone does not ask where the IP is")
    func ignoresProvidersWithoutRemoteLimits() async {
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("cursor:default", .cursor)],
            now: now,
            send: { await http.send($0) },
            sessions: sessions(MemoryLogins())
        )
        #expect(!result.blocked)
        #expect(result.quotas.isEmpty)
        #expect(await http.recorded().isEmpty)
    }

    @Test("Claude windows keep 5-hour, weekly, Sonnet, and scoped rows")
    func parsesClaudeWindows() {
        let body = """
        {
          "five_hour": {"utilization": 40, "resets_at": "2026-12-06T03:00:00Z"},
          "seven_day": {"utilization": 12.5, "resets_at": "2026-12-10T03:00:00Z"},
          "seven_day_sonnet": {"utilization": 3, "resets_at": "2026-12-10T03:00:00Z"},
          "limits": [
            {"kind": "weekly_scoped", "percent": 8, "resets_at": "2026-12-10T03:00:00Z",
             "scope": {"model": {"display_name": "Fable"}}}
          ]
        }
        """.data(using: .utf8)!
        let windows = ClaudeAccountQuota.parseUsage(body)
        #expect(windows.map(\.id) == ["five_hour", "seven_day", "seven_day_sonnet", "weekly_scoped:Fable"])
        #expect(windows.map(\.usedFraction) == [0.4, 0.125, 0.03, 0.08])
        #expect(windows.allSatisfy { $0.resetsAt != nil })

        let ultra = #"{"seven_day":{"utilization":250}}"#.data(using: .utf8)!
        let ultraWindows = ClaudeAccountQuota.parseUsage(ultra)
        #expect(ultraWindows.map(\.id) == ["seven_day"])
        #expect(ultraWindows.first?.usedFraction == 1)
    }

    @Test("Claude's saved resets count what is left of each running grant, soonest expiry first")
    func parsesClaudeResetCredits() {
        let body = Data("""
        {"cedar_ember":{"eligible":true,"grants":[
          {"id":"a","resets_left":2,"starts_at":"2027-01-01T00:00:00Z","ends_at":"2027-02-20T00:00:00+00:00","paused":false},
          {"id":"b","resets_left":1,"starts_at":null,"ends_at":"2027-02-01T00:00:00Z","usable_now":false},
          {"id":"open-ended","resets_left":1,"ends_at":null},
          {"id":"spent","resets_left":0,"ends_at":"2027-02-01T00:00:00Z"},
          {"id":"paused","resets_left":1,"ends_at":"2027-02-01T00:00:00Z","paused":true},
          {"id":"upcoming","resets_left":1,"starts_at":"2027-01-20T00:00:00Z","ends_at":"2027-02-01T00:00:00Z"}]}}
        """.utf8)
        let february = DateUtils.parseISOTimestamp("2027-02-01T00:00:00Z")!
        let credits = ClaudeAccountQuota.parseResetCredits(body, now: now)
        #expect(credits == [
            ResetCredit(count: 1, expiresAt: february),
            ResetCredit(count: 2, expiresAt: DateUtils.parseISOTimestamp("2027-02-20T00:00:00Z")),
            ResetCredit(count: 1, expiresAt: nil)
        ])
        #expect(credits?.unexpired(at: february).map(\.count) == [2, 1])

        let ineligible = #"{"cedar_ember":{"eligible":false,"ineligible_reason":"no_grant"}}"#
        #expect(ClaudeAccountQuota.parseResetCredits(Data(ineligible.utf8), now: now) == [])
        #expect(ClaudeAccountQuota.parseResetCredits(Data(#"{"cedar_ember":null}"#.utf8), now: now) == nil)
    }

    @Test("Claude's saved resets are asked for hourly, and a failed read keeps the last answer")
    func throttlesClaudeResetCredits() async {
        let answers = HTTPLog { call in
            call.authorization == "Bearer first"
                ? Self.ok(#"{"cedar_ember":{"eligible":true,"grants":[{"resets_left":1}]}}"#)
                : QuotaHTTPResponse(statusCode: 429, body: Data())
        }
        let usage = unitedStates()
        let send: QuotaHTTPSend = { request in
            if request.url == ClaudeAccountQuota.resetCreditsURL { return await answers.send(request) }
            return usage(Call(url: request.url?.absoluteString ?? "", body: ""))
        }
        let store = MemoryLogins(["claude:default": login("first", expiresIn: 86_400)])
        let sessions = sessions(store)
        func credits(after seconds: TimeInterval) async -> [ResetCredit]? {
            await AccountQuotaLoader.load(
                sources: [source("claude:default", .claude)],
                now: now.addingTimeInterval(seconds), send: send, sessions: sessions
            ).quotas.first?.resetCredits
        }
        let one = [ResetCredit(count: 1, expiresAt: nil)]

        #expect(await credits(after: 0) == one)
        #expect(await credits(after: 900) == one)
        #expect(await answers.recorded().count == 1)

        try? store.save(login("second", expiresIn: 86_400), sourceID: "claude:default")
        #expect(await credits(after: 3_600) == one)
        #expect(await credits(after: 4_500) == one)
        #expect(await answers.recorded().count == 2)

        // Another account never inherits them.
        let other = AccountLogin(
            accessToken: "other", refreshToken: nil, expiresAt: now.addingTimeInterval(86_400), email: "other@example.com"
        )
        try? store.save(other, sourceID: "claude:default")
        #expect(await credits(after: 4_600) == [])
    }

    @Test("AGY keeps one Argon weekly row and drops a disabled or ambiguous one")
    func parsesAntigravityArgon() {
        let present = """
        {"groups":[
          {"displayName":"Gemini","buckets":[{"bucketId":"gemini-weekly","remainingFraction":1}]},
          {"displayName":"Gemini 4 Argon","buckets":[
            {"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0.4,"resetTime":"2026-12-10T00:00:00Z"}
          ]}
        ]}
        """.data(using: .utf8)!
        #expect(AntigravityAccountQuota.parseSummary(present).map(\.id) == ["gemini-weekly", "argon-weekly"])

        let disabled = """
        {"groups":[
          {"displayName":"Gemini 4 Argon","buckets":[
            {"bucketId":"gemini-argon-wtu-weekly","window":"weekly","remainingFraction":0.4,"disabled":true}
          ]}
        ]}
        """.data(using: .utf8)!
        #expect(AntigravityAccountQuota.parseSummary(disabled).isEmpty)

        let ambiguous = """
        {"response":{"groups":[
          {"displayName":"Gemini 4 Argon","buckets":[
            {"bucketId":"a","window":"weekly","remainingFraction":0.4},
            {"bucketId":"b","window":"weekly","remainingFraction":0.2}
          ]}
        ]}}
        """.data(using: .utf8)!
        #expect(AntigravityAccountQuota.parseSummary(ambiguous).isEmpty)

        let epochAndDisabled = """
        {"groups":[
          {"displayName":"Gemini","buckets":[
            {"bucketId":"gemini-5h","remainingFraction":1,"resetTime":"1970-01-01T00:00:00Z"},
            {"bucketId":"gemini-weekly","remainingFraction":0.5,"disabled":true,"resetTime":"2026-12-10T00:00:00Z"}
          ]},
          {"displayName":"Claude","buckets":[
            {"bucketId":"3p-5h","remainingFraction":0.5,"resetTime":"2026-12-06T01:00:00Z"},
            {"bucketId":"3p-weekly","remainingFraction":0.5,"resetTime":"2026-12-10T00:00:00Z"}
          ]}
        ]}
        """.data(using: .utf8)!
        let filtered = AntigravityAccountQuota.parseSummary(epochAndDisabled)
        #expect(filtered.map(\.id) == ["gemini-5h"])
        #expect(filtered.first?.resetsAt == nil)
    }

    @Test("KeychainSecretReader maps /usr/bin/security exit codes cleanly")
    func parsesSecurityExitCodes() {
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 0, stdout: Data("abc\n".utf8)) == .value("abc"))
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 0, stdout: Data("  \n".utf8)) == .missing)
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 44, stdout: Data()) == .missing)
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 36, stdout: Data()) == .denied)
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 128, stdout: Data()) == .denied)
    }

    @Test("UsageCacheStore drops any legacy plaintext claude_credentials table on open")
    func dropsLegacyClaudeCredentialsTable() throws {
        let root = try tempHome()
        defer { try? FileManager.default.removeItem(at: root) }
        let dbURL = root.appendingPathComponent("usage_cache.sqlite")

        var rawDB: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &rawDB, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        let setupSQL = """
            CREATE TABLE claude_credentials (service TEXT PRIMARY KEY, payload TEXT NOT NULL);
            INSERT INTO claude_credentials(service, payload) VALUES ('Claude Code-credentials', '{"secret":true}');
            """
        #expect(sqlite3_exec(rawDB, setupSQL, nil, nil, nil) == SQLITE_OK)
        sqlite3_close(rawDB)

        _ = UsageCacheStore(databaseURL: dbURL)

        var verifyDB: OpaquePointer?
        #expect(sqlite3_open_v2(dbURL.path, &verifyDB, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { if let verifyDB { sqlite3_close(verifyDB) } }
        var stmt: OpaquePointer?
        #expect(sqlite3_prepare_v2(verifyDB, "SELECT name FROM sqlite_master WHERE type='table' AND name='claude_credentials';", -1, &stmt, nil) == SQLITE_OK)
        defer { if let stmt { sqlite3_finalize(stmt) } }
        #expect(sqlite3_step(stmt) == SQLITE_DONE)
    }
}
