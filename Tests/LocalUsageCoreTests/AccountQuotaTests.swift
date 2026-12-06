import CryptoKit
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

    private final class KeychainBox: @unchecked Sendable {
        private let lock = NSLock()
        private var reads: [String] = []
        var values: [String: String] = [:]

        func read(_ service: String) -> String? {
            lock.lock()
            defer { lock.unlock() }
            reads.append(service)
            return values[service]
        }

        func servicesRead() -> [String] {
            lock.lock()
            defer { lock.unlock() }
            return reads
        }
    }

    private func tempHome() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalUsage-Quota-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func source(_ id: String, _ provider: ProviderKind, _ path: URL) -> TrackedSource {
        TrackedSource(id: id, provider: provider, displayName: id, path: path.path, isEnabled: true, isAutoDiscovered: true)
    }

    private func claudeCredentials(token: String, refresh: String = "refresh-token", expiresAt: Double) -> String {
        """
        {"claudeAiOauth":{"accessToken":"\(token)","refreshToken":"\(refresh)","expiresAt":\(expiresAt),"scopes":["user:profile"]},"keep":true}
        """
    }

    private func unitedStates(_ country: String = "US", ip: String = "8.8.8.8") -> @Sendable (Call) -> QuotaHTTPResponse {
        { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("\(ip)\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                let body = #"{"ip":"\#(ip)","country":"\#(country)"}"#
                return QuotaHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            if call.url == ClaudeAccountQuota.usageURL.absoluteString {
                let body = #"{"seven_day":{"utilization":10,"resets_at":"2026-12-10T00:00:00Z"}}"#
                return QuotaHTTPResponse(statusCode: 200, body: Data(body.utf8))
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
    }

    @Test("A non-US IP stops the quota requests")
    func blocksOutsideTheUnitedStates() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let far = Date().timeIntervalSince1970 * 1000 + 3_600_000
        try claudeCredentials(token: "secret-token", expiresAt: far)
            .write(to: claude.appendingPathComponent(".credentials.json"), atomically: true, encoding: .utf8)

        let http = HTTPLog(handler: unitedStates("CN", ip: "1.2.3.4"))
        let keychain = KeychainBox()
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude, claude)],
            homeDirectory: home,
            send: { await http.send($0) },
            readKeychain: { keychain.read($0) }
        )

        #expect(result.blocked)
        #expect(result.quotas.isEmpty)
        let calls = await http.recorded()
        #expect(calls.map(\.url) == [
            QuotaRegionGate.addressURL.absoluteString,
            QuotaRegionGate.locationURL.absoluteString
        ])
        #expect(calls.allSatisfy { $0.authorization == nil })
        #expect(keychain.servicesRead().isEmpty)
    }

    @Test("The address and the location lookup have to be the same IP")
    func blocksMismatchedAddress() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let http = HTTPLog { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("1.1.1.1\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"ip":"8.8.8.8","country":"US"}"#.utf8))
            }
            return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"seven_day":{"utilization":1}}"#.utf8))
        }
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude, home.appendingPathComponent(".claude"))],
            homeDirectory: home,
            send: { await http.send($0) }
        )
        #expect(result.blocked)
        let calls = await http.recorded()
        #expect(!calls.contains { $0.url.contains("api.anthropic.com") })
    }

    @Test("A US IP requests each Claude account with its own credential")
    func separatesClaudeAccounts() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        let work = home.appendingPathComponent(".claude-work")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let far = 9_000_000_000_000.0
        try claudeCredentials(token: "work-token", expiresAt: far)
            .write(to: work.appendingPathComponent(".credentials.json"), atomically: true, encoding: .utf8)

        let keychain = KeychainBox()
        keychain.values[ClaudeConfigIdentity.baseService] = claudeCredentials(token: "default-token", expiresAt: far)
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [
                source("claude:default", .claude, claude),
                source("claude:work", .claude, work)
            ],
            homeDirectory: home,
            send: { await http.send($0) },
            readKeychain: { keychain.read($0) }
        )

        #expect(!result.blocked)
        let byID = Dictionary(uniqueKeysWithValues: result.quotas.map { ($0.sourceID, $0) })
        #expect(byID["claude:default"]?.windows.map(\.id) == ["seven_day"])
        #expect(byID["claude:work"]?.windows.map(\.id) == ["seven_day"])
        #expect(byID["claude:default"]?.note == nil)
        #expect(byID["claude:work"]?.note == nil)

        let usage = await http.recorded().filter { $0.url == ClaudeAccountQuota.usageURL.absoluteString }
        #expect(usage.compactMap(\.authorization).sorted() == ["Bearer default-token", "Bearer work-token"])
        #expect(usage.allSatisfy {
            $0.userAgent == ClaudeAccountQuota.userAgent && $0.beta == "oauth-2025-04-20" && $0.authorization != nil
        })
        let reads = keychain.servicesRead()
        #expect(reads.filter { $0 == ClaudeConfigIdentity.baseService }.count == 1)
        let scoped = ClaudeConfigIdentity.keychainService(configDirectory: work, homeDirectory: home)
        #expect(scoped != ClaudeConfigIdentity.baseService)
        #expect(reads.filter { $0 == scoped }.count == 1)
        #expect(reads.allSatisfy { $0 == ClaudeConfigIdentity.baseService || $0 == scoped })
    }

    @Test("A non-default Claude directory does not borrow the default keychain item")
    func workAccountDoesNotUseDefaultKeychain() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let work = home.appendingPathComponent(".claude-work")
        let keychain = KeychainBox()
        let far = 9_000_000_000_000.0
        keychain.values[ClaudeConfigIdentity.baseService] = claudeCredentials(token: "default-token", expiresAt: far)
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:work", .claude, work)],
            homeDirectory: home,
            send: { await http.send($0) },
            readKeychain: { keychain.read($0) }
        )

        #expect(!result.blocked)
        #expect(result.quotas.map(\.note) == [.signedOut])
        let scoped = ClaudeConfigIdentity.keychainService(configDirectory: work, homeDirectory: home)
        #expect(keychain.servicesRead() == [scoped])
        let digest = SHA256.hash(data: Data(work.standardizedFileURL.path.precomposedStringWithCanonicalMapping.utf8))
        let suffix = digest.prefix(4).map { String(format: "%02x", $0) }.joined()
        #expect(scoped == "Claude Code-credentials-\(suffix)")
        let calls = await http.recorded()
        #expect(!calls.contains { $0.url.contains("api.anthropic.com") })
    }

    @Test("Claude credentials are strictly read-only: never refreshed and never written back")
    func doesNotRefreshOrMutateClaudeCredentials() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: claude, withIntermediateDirectories: true)
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. Token expiring within 5 minutes is still valid: use it directly without calling /v1/oauth/token.
        let nearExpiry = now.timeIntervalSince1970 * 1000 + 60_000
        let fileURL = claude.appendingPathComponent(".credentials.json")
        let nearPayload = claudeCredentials(token: "soon-token", refresh: "old-refresh", expiresAt: nearExpiry)
        try nearPayload.write(to: fileURL, atomically: true, encoding: .utf8)

        let httpNear = HTTPLog { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("8.8.8.8\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"ip":"8.8.8.8","country":"US"}"#.utf8))
            }
            if call.url == ClaudeAccountQuota.usageURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"five_hour":{"utilization":20}}"#.utf8))
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
        let nearResult = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude, claude)],
            homeDirectory: home,
            now: now,
            send: { await httpNear.send($0) },
            readKeychain: { _ in nil }
        )

        #expect(nearResult.quotas.first?.windows.map(\.id) == ["five_hour"])
        let nearCalls = await httpNear.recorded()
        #expect(!nearCalls.contains { $0.url.contains("oauth/token") })
        #expect(nearCalls.contains { $0.url == ClaudeAccountQuota.usageURL.absoluteString && $0.authorization == "Bearer soon-token" })
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == nearPayload)

        // 2. Already-expired token skips the usage request, never refreshes, and never modifies the file.
        let expiredPayload = claudeCredentials(token: "expired-token", refresh: "old-refresh", expiresAt: now.timeIntervalSince1970 * 1000 - 1_000)
        try expiredPayload.write(to: fileURL, atomically: true, encoding: .utf8)

        let httpExpired = HTTPLog(handler: unitedStates())
        let expiredResult = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude, claude)],
            homeDirectory: home,
            now: now,
            send: { await httpExpired.send($0) },
            readKeychain: { _ in nil }
        )

        #expect(expiredResult.quotas.map(\.note) == [.expired])
        let expiredCalls = await httpExpired.recorded()
        #expect(!expiredCalls.contains { $0.url.contains("oauth/token") })
        #expect(!expiredCalls.contains { $0.url == ClaudeAccountQuota.usageURL.absoluteString })
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == expiredPayload)
    }

    @Test("Hex-encoded Claude keychain payload from /usr/bin/security -w parses cleanly")
    func parsesHexEncodedClaudeKeychainPayload() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        let far = 9_000_000_000_000.0
        let json = #"{"claudeAiOauth":{"accessToken":"hex-token","expiresAt":\#(far),"scopes":["user:profile"]},"org":"测试"}"#
        let hexPayload = Data(json.utf8).map { String(format: "%02x", $0) }.joined()

        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude, claude)],
            homeDirectory: home,
            send: { await http.send($0) },
            readKeychain: { _ in hexPayload }
        )
        #expect(result.quotas.first?.note == nil)
        #expect(result.quotas.first?.windows.map(\.id) == ["seven_day"])
        let usage = await http.recorded().filter { $0.url == ClaudeAccountQuota.usageURL.absoluteString }
        #expect(usage.map(\.authorization) == ["Bearer hex-token"])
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

    @Test("Each AGY directory uses only its own token file")
    func separatesAntigravityAccounts() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent("antigravity-cli")
        let desktop = home.appendingPathComponent("antigravity")
        try FileManager.default.createDirectory(at: cli, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        let token = """
        {"token":{"access_token":"agy-token","token_type":"Bearer","refresh_token":"r","expiry":"2099-01-01T00:00:00Z"}}
        """
        try token.write(to: cli.appendingPathComponent("antigravity-oauth-token"), atomically: true, encoding: .utf8)

        let summary = """
        {"groups":[
          {"displayName":"Gemini","buckets":[
            {"bucketId":"gemini-5h","remainingFraction":0.8,"resetTime":"2026-12-06T00:00:00Z"},
            {"bucketId":"gemini-weekly","remainingFraction":0.25,"resetTime":"2026-12-10T00:00:00Z"}
          ]},
          {"displayName":"Claude","buckets":[
            {"bucketId":"3p-5h","remainingFraction":0.5,"resetTime":"2026-12-06T01:00:00Z"},
            {"bucketId":"3p-weekly","remainingFraction":0}
          ]}
        ]}
        """
        let http = HTTPLog { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("8.8.8.8\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"ip":"8.8.8.8","country":"us"}"#.utf8))
            }
            if call.url == AntigravityAccountQuota.loadURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"proj-1"}"#.utf8))
            }
            if call.url == AntigravityAccountQuota.summaryURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(summary.utf8))
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
        let result = await AccountQuotaLoader.load(
            sources: [
                source("agy:antigravity-cli", .antigravity, cli),
                source("agy:antigravity", .antigravity, desktop)
            ],
            homeDirectory: home,
            send: { await http.send($0) }
        )

        let byID = Dictionary(uniqueKeysWithValues: result.quotas.map { ($0.sourceID, $0) })
        #expect(byID["agy:antigravity"]?.note == .signedOut)
        #expect(byID["agy:antigravity"]?.windows.isEmpty == true)
        #expect(byID["agy:antigravity-cli"]?.note == nil)
        let windows = byID["agy:antigravity-cli"]?.windows ?? []
        #expect(windows.map(\.id) == ["gemini-5h", "gemini-weekly"])
        let expected = [0.2, 0.75]
        #expect(windows.count == expected.count)
        for pair in zip(windows.map(\.usedFraction), expected) {
            #expect(abs(pair.0 - pair.1) < 0.000_001)
        }

        let cloud = await http.recorded().filter { $0.url.contains("daily-cloudcode-pa.googleapis.com") }
        #expect(cloud.count == 2)
        #expect(cloud.allSatisfy { $0.authorization == "Bearer agy-token" })
        let summaryCall = cloud.first { $0.url == AntigravityAccountQuota.summaryURL.absoluteString }
        #expect(summaryCall?.body.contains("proj-1") == true)
        #expect(cloud.allSatisfy {
            $0.userAgent?.contains("antigravity/") == true && $0.userAgent?.contains("cl=") == true
        })
    }

    @Test("An AGY directory without a token file uses the shared keychain login")
    func antigravityKeychainFillsAMissingTokenFile() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent("antigravity-cli")
        let desktop = home.appendingPathComponent("antigravity")
        try FileManager.default.createDirectory(at: cli, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        let fileToken = #"{"token":{"access_token":"file-token","expiry":"2099-01-01T00:00:00Z"}}"#
        try fileToken.write(to: cli.appendingPathComponent("antigravity-oauth-token"), atomically: true, encoding: .utf8)
        let keychainJSON = #"{"token":{"access_token":"keychain-token","expiry":"2099-01-01T00:00:00Z"}}"#
        let stored = "go-keyring-base64:" + Data(keychainJSON.utf8).base64EncodedString()

        let http = HTTPLog { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("8.8.8.8\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"ip":"8.8.8.8","country":"us"}"#.utf8))
            }
            if call.url == AntigravityAccountQuota.loadURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"p"}"#.utf8))
            }
            if call.url == AntigravityAccountQuota.summaryURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"groups":[{"buckets":[{"bucketId":"gemini-5h","remainingFraction":1}]}]}"#.utf8))
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
        let result = await AccountQuotaLoader.load(
            sources: [
                source("agy:antigravity-cli", .antigravity, cli),
                source("agy:antigravity", .antigravity, desktop)
            ],
            homeDirectory: home,
            send: { await http.send($0) },
            readAntigravityKeychain: { stored }
        )

        let byID = Dictionary(uniqueKeysWithValues: result.quotas.map { ($0.sourceID, $0) })
        #expect(byID["agy:antigravity-cli"]?.note == nil)
        #expect(byID["agy:antigravity-cli"]?.windows.map(\.id) == ["gemini-5h"])
        #expect(byID["agy:antigravity"]?.note == nil)
        #expect(byID["agy:antigravity"]?.windows.map(\.id) == ["gemini-5h"])
        let cloud = await http.recorded().filter { $0.url.contains("cloudcode-pa.googleapis.com") }
        #expect(cloud.filter { $0.authorization == "Bearer file-token" }.count == 2)
        #expect(cloud.filter { $0.authorization == "Bearer keychain-token" }.count == 2)
    }

    @Test("AGY keychain text unwraps go-keyring storage")
    func unwrapsAntigravityKeychainStorage() {
        let json = Data(#"{"token":{"access_token":"t"}}"#.utf8)
        let raw = String(decoding: json, as: UTF8.self)
        #expect(AntigravityAccountQuota.tokenData(from: raw) == json)
        #expect(AntigravityAccountQuota.tokenData(from: "go-keyring-base64:" + json.base64EncodedString()) == json)
        let hex = json.map { String(format: "%02x", $0) }.joined()
        #expect(AntigravityAccountQuota.tokenData(from: "go-keyring-encoded:" + hex) == json)
        #expect(AntigravityAccountQuota.tokenData(from: "go-keyring-base64:!!!") == nil)
        #expect(AntigravityAccountQuota.tokenData(from: "  ") == nil)
    }

    @Test("An expired AGY token is not sent")
    func expiredAntigravityTokenSkipsTheRequest() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let cli = home.appendingPathComponent("antigravity-cli")
        try FileManager.default.createDirectory(at: cli, withIntermediateDirectories: true)
        let token = #"{"token":{"access_token":"agy-token","expiry":"2000-01-01T00:00:00Z"}}"#
        try token.write(to: cli.appendingPathComponent("antigravity-oauth-token"), atomically: true, encoding: .utf8)
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("agy:cli", .antigravity, cli)],
            homeDirectory: home,
            send: { await http.send($0) }
        )
        #expect(result.quotas.map(\.note) == [.expired])
        let calls = await http.recorded()
        #expect(!calls.contains { $0.url.contains("cloudcode-pa.googleapis.com") })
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

    @Test("Cursor alone does not ask where the IP is")
    func ignoresProvidersWithoutRemoteLimits() async throws {
        let http = HTTPLog(handler: unitedStates())
        let result = await AccountQuotaLoader.load(
            sources: [source("cursor:default", .cursor, URL(fileURLWithPath: "/tmp/cursor"))],
            send: { await http.send($0) }
        )
        #expect(!result.blocked)
        #expect(result.quotas.isEmpty)
        #expect(await http.recorded().isEmpty)
    }

    @Test("Keychain read cache reuses values, suppresses denied until retry, and allows missing items to appear later")
    func remembersKeychainReadAnswers() {
        let cache = KeychainReadCache()
        var loads = 0
        let first = cache.read(key: "svc", retryDenied: false) {
            loads += 1
            return .value("secret")
        }
        let second = cache.read(key: "svc", retryDenied: true) {
            loads += 1
            return .value("other")
        }
        #expect(first == "secret")
        #expect(second == "secret")
        #expect(loads == 1)

        // Invalidation clears only the in-memory value so the next read fetches a fresh token.
        cache.invalidate(key: "svc")
        let afterInvalidate = cache.read(key: "svc", retryDenied: false) {
            loads += 1
            return .value("fresh")
        }
        #expect(afterInvalidate == "fresh")
        #expect(loads == 2)

        // Denied reads stay suppressed until an explicit user retry.
        var deniedLoads = 0
        #expect(cache.read(key: "locked", retryDenied: false) {
            deniedLoads += 1
            return .denied
        } == nil)
        #expect(cache.read(key: "locked", retryDenied: false) {
            deniedLoads += 1
            return .value("late")
        } == nil)
        #expect(cache.read(key: "locked", retryDenied: true) {
            deniedLoads += 1
            return .value("late")
        } == "late")
        #expect(deniedLoads == 2)

        // Missing items (errSecItemNotFound) are rechecked so signing in later works automatically.
        var missingLoads = 0
        #expect(cache.read(key: "soon", retryDenied: false) {
            missingLoads += 1
            return .missing
        } == nil)
        #expect(cache.read(key: "soon", retryDenied: false) {
            missingLoads += 1
            return .value("now")
        } == "now")
        #expect(missingLoads == 2)
    }

    @Test("Overlapping reads of one keychain item ask only once")
    func overlappingKeychainReadAsksOnce() {
        let cache = KeychainReadCache()
        let state = KeychainReadState()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let done = DispatchSemaphore(value: 0)

        DispatchQueue.global().async {
            let value = cache.read(key: "svc", retryDenied: false) {
                entered.signal()
                release.wait()
                state.increment()
                return .value("secret")
            }
            state.setFirst(value)
            done.signal()
        }
        #expect(entered.wait(timeout: .now() + 2) == .success)

        DispatchQueue.global().async {
            let value = cache.read(key: "svc", retryDenied: false) {
                state.increment()
                return .value("other")
            }
            state.setSecond(value)
            done.signal()
        }
        Thread.sleep(forTimeInterval: 0.05)
        release.signal()
        #expect(done.wait(timeout: .now() + 2) == .success)
        #expect(done.wait(timeout: .now() + 2) == .success)
        #expect(state.count == 1)
        #expect(state.first == "secret")
        #expect(state.second == "secret")
    }

    @Test("KeychainSecretReader maps /usr/bin/security exit codes cleanly")
    func parsesSecurityExitCodes() {
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 0, stdout: Data("abc\n".utf8)) == .value("abc"))
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 0, stdout: Data("  \n".utf8)) == .missing)
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 44, stdout: Data()) == .missing)
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 36, stdout: Data()) == .denied)
        #expect(KeychainSecretReader.parseProcessResult(terminationStatus: 128, stdout: Data()) == .denied)
    }

    @Test("Rejected or expired Claude keychain login invalidates memory cache and recovers once if refreshed externally")
    func recoversWhenClaudeKeychainRefreshedExternally() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let claude = home.appendingPathComponent(".claude")
        let far = Date().timeIntervalSince1970 * 1000 + 3_600_000
        let invalidated = DiscardedServices()
        let cache = KeychainReadCache()
        let rotated = RotatedSecret(
            first: claudeCredentials(token: "old-token", expiresAt: far),
            second: claudeCredentials(token: "new-token", expiresAt: far)
        )
        let http = HTTPLog { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("8.8.8.8\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"ip":"8.8.8.8","country":"US"}"#.utf8))
            }
            if call.url == ClaudeAccountQuota.usageURL.absoluteString {
                if call.authorization == "Bearer new-token" {
                    return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"seven_day":{"utilization":15}}"#.utf8))
                }
                return QuotaHTTPResponse(statusCode: 401, body: Data())
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
        let result = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude, claude)],
            homeDirectory: home,
            send: { await http.send($0) },
            readKeychain: { svc in cache.read(key: svc, retryDenied: false) { .value(rotated.next()) } },
            invalidateKeychain: { svc in
                invalidated.add(svc)
                cache.invalidate(key: svc)
            }
        )
        #expect(result.quotas.first?.note == nil)
        #expect(result.quotas.first?.windows.map(\.id) == ["seven_day"])
        #expect(invalidated.values == [ClaudeConfigIdentity.baseService])

        // If keychain still has the exact same rejected token, stop after one check without looping.
        let sameInvalidated = DiscardedServices()
        let sameCache = KeychainReadCache()
        let sameHTTP = HTTPLog { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("8.8.8.8\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"ip":"8.8.8.8","country":"US"}"#.utf8))
            }
            if call.url == ClaudeAccountQuota.usageURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 401, body: Data())
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }
        let sameResult = await AccountQuotaLoader.load(
            sources: [source("claude:default", .claude, claude)],
            homeDirectory: home,
            send: { await sameHTTP.send($0) },
            readKeychain: { svc in sameCache.read(key: svc, retryDenied: false) { .value(claudeCredentials(token: "stuck-token", expiresAt: far)) } },
            invalidateKeychain: { svc in
                sameInvalidated.add(svc)
                sameCache.invalidate(key: svc)
            }
        )
        #expect(sameResult.quotas.map(\.note) == [.expired])
        #expect(sameInvalidated.values == [ClaudeConfigIdentity.baseService])
        let usageCalls = await sameHTTP.recorded().filter { $0.url == ClaudeAccountQuota.usageURL.absoluteString }
        #expect(usageCalls.count == 1)
    }

    @Test("Expired AGY keychain login invalidates memory cache and recovers once if refreshed externally")
    func recoversWhenAntigravityKeychainRefreshedExternally() async throws {
        let home = try tempHome()
        defer { try? FileManager.default.removeItem(at: home) }
        let desktop = home.appendingPathComponent("antigravity")
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)

        let expired = "go-keyring-base64:" + Data(#"{"token":{"access_token":"old-agy","expiry":"2000-01-01T00:00:00Z"}}"#.utf8).base64EncodedString()
        let fresh = "go-keyring-base64:" + Data(#"{"token":{"access_token":"new-agy","expiry":"2099-01-01T00:00:00Z"}}"#.utf8).base64EncodedString()
        let rotated = RotatedSecret(first: expired, second: fresh)
        let cache = KeychainReadCache()
        let invalidated = DiscardedServices()

        let http = HTTPLog { call in
            if call.url == QuotaRegionGate.addressURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data("8.8.8.8\n".utf8))
            }
            if call.url == QuotaRegionGate.locationURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"ip":"8.8.8.8","country":"US"}"#.utf8))
            }
            if call.url == AntigravityAccountQuota.loadURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"cloudaicompanionProject":"p"}"#.utf8))
            }
            if call.url == AntigravityAccountQuota.summaryURL.absoluteString {
                return QuotaHTTPResponse(statusCode: 200, body: Data(#"{"groups":[{"buckets":[{"bucketId":"gemini-5h","remainingFraction":0.9}]}]}"#.utf8))
            }
            return QuotaHTTPResponse(statusCode: 599, body: Data())
        }

        let result = await AccountQuotaLoader.load(
            sources: [source("agy:antigravity", .antigravity, desktop)],
            homeDirectory: home,
            send: { await http.send($0) },
            readAntigravityKeychain: { cache.read(key: "agy", retryDenied: false) { .value(rotated.next()) } },
            invalidateAntigravityKeychain: {
                invalidated.add("agy")
                cache.invalidate(key: "agy")
            }
        )
        #expect(result.quotas.first?.note == nil)
        #expect(result.quotas.first?.windows.map(\.id) == ["gemini-5h"])
        #expect(invalidated.values == ["agy"])
        let cloud = await http.recorded().filter { $0.url.contains("cloudcode-pa.googleapis.com") }
        #expect(cloud.allSatisfy { $0.authorization == "Bearer new-agy" })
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

private final class RotatedSecret: @unchecked Sendable {
    private let lock = NSLock()
    private let first: String
    private let second: String
    private var reads = 0

    init(first: String, second: String) {
        self.first = first
        self.second = second
    }

    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        reads += 1
        return reads == 1 ? first : second
    }
}

private final class DiscardedServices: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []

    var values: [String] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func add(_ service: String) {
        lock.lock()
        stored.append(service)
        lock.unlock()
    }
}

private final class KeychainReadState: @unchecked Sendable {
    private let lock = NSLock()
    private var storedCount = 0
    private var storedFirst: String?
    private var storedSecond: String?

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return storedCount
    }

    var first: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedFirst
    }

    var second: String? {
        lock.lock()
        defer { lock.unlock() }
        return storedSecond
    }

    func increment() {
        lock.lock()
        storedCount += 1
        lock.unlock()
    }

    func setFirst(_ value: String?) {
        lock.lock()
        storedFirst = value
        lock.unlock()
    }

    func setSecond(_ value: String?) {
        lock.lock()
        storedSecond = value
        lock.unlock()
    }
}
