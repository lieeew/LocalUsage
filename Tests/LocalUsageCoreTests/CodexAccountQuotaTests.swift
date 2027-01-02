import Foundation
import Testing
@testable import LocalUsageCore

@Suite("Codex account limits")
struct CodexAccountQuotaTests {
    private actor Requests {
        private(set) var all: [URLRequest] = []

        func answer(_ request: URLRequest, with body: String, status: Int = 200) -> QuotaHTTPResponse {
            all.append(request)
            return QuotaHTTPResponse(statusCode: status, body: Data(body.utf8))
        }
    }

    /// An unsigned stand-in for OpenAI's access token.
    private static let accessToken: String = {
        let claims = #"{"https://api.openai.com/auth":{"chatgpt_account_id":"acc-1"},"https://api.openai.com/profile":{"email":"me@example.com"}}"#
        return "e30.\(PKCE.base64URL(Data(claims.utf8))).sig"
    }()

    private static func body(of request: URLRequest?) -> String {
        String(decoding: request?.httpBody ?? Data(), as: UTF8.self)
    }

    @Test("Reads the 5-hour and weekly windows of the token's own account")
    func fetchesWindows() async {
        let requests = Requests()
        let usage = """
        {"plan_type":"plus","rate_limit":{"allowed":true,"limit_reached":false,
          "primary_window":{"used_percent":40,"limit_window_seconds":18000,"reset_after_seconds":60,"reset_at":1800000060},
          "secondary_window":{"used_percent":12,"limit_window_seconds":604800,"reset_after_seconds":90,"reset_at":1800000090}},
         "additional_rate_limits":null}
        """
        let quota = await CodexAccountQuota.fetch(accessToken: Self.accessToken) { await requests.answer($0, with: usage) }

        #expect(quota.note == nil)
        #expect(quota.windows == [
            QuotaWindow(id: "five_hour", usedFraction: 0.4, resetsAt: Date(timeIntervalSince1970: 1_800_000_060)),
            QuotaWindow(id: "seven_day", usedFraction: 0.12, resetsAt: Date(timeIntervalSince1970: 1_800_000_090))
        ])
        let request = await requests.all.first
        #expect(request?.url == CodexAccountQuota.usageURL)
        #expect(request?.value(forHTTPHeaderField: "Authorization") == "Bearer \(Self.accessToken)")
        #expect(request?.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "acc-1")
    }

    @Test("A Free plan has one 30-day window; a plan without limits has none")
    func otherPlans() {
        let free = #"{"plan_type":"free","rate_limit":{"primary_window":{"used_percent":5,"limit_window_seconds":2592000,"reset_at":1800000000},"secondary_window":null}}"#
        #expect(CodexAccountQuota.parseUsage(Data(free.utf8))?.map(\.rollingHours) == [720])
        #expect(CodexAccountQuota.parseUsage(Data(#"{"plan_type":"business","rate_limit":null}"#.utf8)) == [])
        #expect(CodexAccountQuota.parseUsage(Data("<html>".utf8)) == nil)
    }

    @Test("Saved resets are grouped by expiry, with the unlisted rest of the total")
    func readsResetCredits() async {
        let requests = Requests()
        let inventory = """
        {"available_count":4,"credits":[
          {"id":"1","status":"available","expires_at":"2027-02-20T00:00:00Z"},
          {"id":"2","status":"available","expires_at":"2027-02-01T00:00:00.123456Z"},
          {"id":"3","status":"available","expires_at":"2027-02-20T00:00:00Z"},
          {"id":"4","status":"redeemed","expires_at":"2027-02-01T00:00:00Z"}]}
        """
        let credits = await CodexAccountQuota.fetchResetCredits(accessToken: Self.accessToken, now: Date()) {
            await requests.answer($0, with: inventory)
        }
        #expect(credits?.map(\.count) == [1, 2, 1])
        #expect(credits?.map { $0.expiresAt == nil } == [false, false, true])
        let request = await requests.all.first
        #expect(request?.url == CodexAccountQuota.resetCreditsURL)
        #expect(request?.value(forHTTPHeaderField: "ChatGPT-Account-Id") == "acc-1")

        #expect(CodexAccountQuota.parseResetCredits(Data(#"{"available_count":0,"credits":[]}"#.utf8)) == [])
        #expect(CodexAccountQuota.parseResetCredits(Data("<html>".utf8)) == nil)
    }

    @Test("Only a 401 ends the sign-in", arguments: [(401, AccountQuotaNote.expired), (403, .requestFailed), (500, .requestFailed)])
    func failures(status: Int, note: AccountQuotaNote) async {
        let requests = Requests()
        let quota = await CodexAccountQuota.fetch(accessToken: "opaque") { await requests.answer($0, with: "{}", status: status) }
        #expect(quota.note == note)
        #expect(await requests.all.first?.value(forHTTPHeaderField: "ChatGPT-Account-Id") == nil)
    }

    @Test("Signs in through the browser, on the fallback port when the first is taken")
    func signsIn() async throws {
        // Fails when something else already holds the port, which serves the test just as well.
        let occupant = try? await LoopbackCallbackServer.start(state: "other", port: CodexAccountQuota.callbackPorts[0])
        defer { occupant?.cancel() }
        let requests = Requests()

        let login = try await CodexAccountQuota.signIn(open: { url in
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
            let value = { (name: String) in query.first { $0.name == name }?.value ?? "" }
            let callback = URL(string: "\(value("redirect_uri"))?code=code-1&state=\(value("state"))")!
            Task { _ = try? await URLSession.shared.data(from: callback) }
        }, send: {
            await requests.answer($0, with: #"{"access_token":"\#(Self.accessToken)","refresh_token":"r1","expires_in":3600}"#)
        })

        #expect(login.email == "me@example.com")
        #expect(login.refreshToken == "r1")
        let exchange = Self.body(of: await requests.all.first)
        #expect(exchange.contains("code=code-1"))
        #expect(exchange.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A1457%2Fauth%2Fcallback"))
    }

    @Test("Renewals send the refresh token to OpenAI's token endpoint")
    func renews() async throws {
        let requests = Requests()
        let token = try await CodexAccountQuota.renew("r1") {
            await requests.answer($0, with: #"{"access_token":"a2","refresh_token":"r2"}"#)
        }
        #expect(token.refreshToken == "r2")
        let request = await requests.all.first
        #expect(request?.url == CodexAccountQuota.tokenURL)
        #expect(request?.value(forHTTPHeaderField: "User-Agent") == CodexAccountQuota.userAgent)
        #expect(Self.body(of: request).contains(#""refresh_token":"r1""#))
    }
}
