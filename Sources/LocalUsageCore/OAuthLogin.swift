import CryptoKit
import Foundation
import Network

/// What LocalUsage needs from a provider whose account limits it reads: a browser sign-in, its
/// renewal, and the limits read itself.
protocol AccountLimitsClient {
    static func signIn(open: @escaping @Sendable (URL) -> Void, send: QuotaHTTPSend) async throws -> AccountLogin
    /// Throws `LoginRenewalError`.
    static func renew(_ refreshToken: String, send: QuotaHTTPSend) async throws -> OAuthTokenResponse
    static func fetch(accessToken: String, send: QuotaHTTPSend) async -> FetchedAccountQuota
    /// How long a read of the saved resets is kept before asking again.
    static var resetCreditsInterval: TimeInterval { get }
    /// The account's saved resets, or `nil` when they couldn't be read.
    static func fetchResetCredits(accessToken: String, now: Date, send: QuotaHTTPSend) async -> [ResetCredit]?
}

extension ProviderKind {
    var accountLimitsClient: AccountLimitsClient.Type? {
        switch self {
        case .claude: ClaudeAccountQuota.self
        case .antigravity: AntigravityAccountQuota.self
        case .codex: CodexAccountQuota.self
        case .opencode, .cursor: nil
        }
    }

    /// Claude, Codex and AGY accounts have 5-hour / weekly limits read with a LocalUsage sign-in.
    public var hasAccountLimits: Bool { accountLimitsClient != nil }
}

extension TrackedSource {
    /// Whether LocalUsage shows and reads this source's account limits, renewing its sign-in as needed.
    public var readsAccountLimits: Bool { isEnabled && showsAccountLimits && provider.hasAccountLimits }
}

/// Browser sign-in for the providers whose limits LocalUsage reads: OAuth authorization code with
/// PKCE, answered on a one-shot loopback listener.
public enum AccountSignIn {
    /// Opens the provider's sign-in page through `open` and returns the new login once the browser
    /// comes back. Cancelling the calling task stops the wait.
    public static func run(provider: ProviderKind, open: @escaping @Sendable (URL) -> Void) async throws -> AccountLogin {
        guard let client = provider.accountLimitsClient else { throw OAuthLoginError.unsupported }
        return try await client.signIn(open: open, send: QuotaHTTP.live)
    }

    static func renew(_ login: AccountLogin, with client: AccountLimitsClient.Type, now: Date, send: QuotaHTTPSend) async throws -> AccountLogin {
        guard let refreshToken = login.refreshToken else { throw LoginRenewalError.refused }
        return try await client.renew(refreshToken, send: send)
            .login(now: now, keepingRefreshToken: refreshToken, email: login.email)
    }
}

public enum OAuthLoginError: LocalizedError, Equatable {
    case unsupported
    case notConfigured
    case cancelled
    case listenerFailed
    case authorizationFailed(String)
    case requestFailed(Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .unsupported: "This provider has no sign-in."
        case .notConfigured: "Sign-in isn't configured in this build."
        case .cancelled: "Sign-in was cancelled."
        case .listenerFailed: "Couldn't start the local sign-in callback."
        case .authorizationFailed(let reason): "Sign-in was refused: \(reason)"
        case .requestFailed(let status): "Sign-in failed with HTTP \(status)."
        case .invalidResponse: "The sign-in service returned an invalid response."
        }
    }
}

struct OAuthTokenResponse: Decodable, Equatable {
    var accessToken: String
    var refreshToken: String?
    var expiresIn: Double?

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case expiresIn = "expires_in"
    }

    static let refusedRenewalCodes: Set<String> = [
        "invalid_grant", "refresh_token_expired", "refresh_token_reused", "refresh_token_invalidated"
    ]

    func login(now: Date, keepingRefreshToken previous: String?, email: String?) -> AccountLogin {
        AccountLogin(
            accessToken: accessToken,
            refreshToken: refreshToken ?? previous,
            expiresAt: expiresIn.map { now.addingTimeInterval($0) },
            email: email
        )
    }

    static func exchange(_ request: URLRequest, send: QuotaHTTPSend) async throws -> OAuthTokenResponse {
        let response = try await send(request)
        guard (200...299).contains(response.statusCode) else { throw OAuthLoginError.requestFailed(response.statusCode) }
        return try decode(response.body, orThrow: OAuthLoginError.invalidResponse)
    }

    /// Only a refusal of the refresh token itself ends the sign-in. An outage, a rate limit, or a
    /// malformed answer fails just this renewal, and the next refresh tries again.
    static func renewal(_ request: URLRequest, send: QuotaHTTPSend) async throws -> OAuthTokenResponse {
        guard let response = try? await send(request) else { throw LoginRenewalError.failed }
        if [400, 401, 403].contains(response.statusCode),
           let code = errorCode(response.body), refusedRenewalCodes.contains(code) {
            throw LoginRenewalError.refused
        }
        guard (200...299).contains(response.statusCode) else { throw LoginRenewalError.failed }
        return try decode(response.body, orThrow: LoginRenewalError.failed)
    }

    private static func decode(_ body: Data, orThrow error: Error) throws -> OAuthTokenResponse {
        guard let token = try? JSONDecoder().decode(Self.self, from: body), !token.accessToken.isEmpty else { throw error }
        return token
    }

    /// RFC 6749 sends `error` as a string; some providers nest it as `error.code` or send `code`.
    private static func errorCode(_ body: Data) -> String? {
        let json = QuotaJSON.object(body)
        let error = json?["error"]
        return error as? String ?? (error as? [String: Any])?["code"] as? String ?? json?["code"] as? String
    }
}

enum OAuthRequest {
    static func json(_ url: URL, fields: [String: String], userAgent: String) -> URLRequest {
        var request = post(url, userAgent: userAgent)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: fields, options: .sortedKeys)
        return request
    }

    static func form(_ url: URL, fields: [String: String], userAgent: String) -> URLRequest {
        var request = post(url, userAgent: userAgent)
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let body = fields
            .map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")" }
            .sorted()
            .joined(separator: "&")
        request.httpBody = Data(body.utf8)
        return request
    }

    /// Sign-in traffic carries the provider's own client User-Agent, never the system default.
    private static func post(_ url: URL, userAgent: String) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        return request
    }
}

struct PKCE {
    let verifier: String
    let challenge: String

    init() {
        var bytes = [UInt8](repeating: 0, count: 32)
        for index in bytes.indices { bytes[index] = UInt8.random(in: .min ... .max) }
        verifier = Self.base64URL(Data(bytes))
        challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decodeBase64URL(_ text: String) -> Data? {
        let base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4))
    }
}

func authorizeInBrowser(
    _ authorizeURL: URL,
    clientID: String,
    scopes: String,
    pkce: PKCE,
    state: String,
    server: LoopbackCallbackServer,
    extraQuery: [URLQueryItem],
    open: @Sendable (URL) -> Void
) async throws -> String {
    defer { server.cancel() }
    var components = URLComponents(url: authorizeURL, resolvingAgainstBaseURL: false)!
    components.queryItems = [
        URLQueryItem(name: "client_id", value: clientID),
        URLQueryItem(name: "response_type", value: "code"),
        URLQueryItem(name: "redirect_uri", value: server.redirectURI),
        URLQueryItem(name: "scope", value: scopes),
        URLQueryItem(name: "code_challenge", value: pkce.challenge),
        URLQueryItem(name: "code_challenge_method", value: "S256"),
        URLQueryItem(name: "state", value: state)
    ] + extraQuery
    guard let url = components.url else { throw OAuthLoginError.invalidResponse }
    open(url)
    return try await withTaskCancellationHandler {
        try await server.waitForCode()
    } onCancel: {
        server.cancel()
    }
}

/// Answers the browser's one redirect to `http://<host>:<port><path>` and hands back its `code`.
final class LoopbackCallbackServer: @unchecked Sendable {
    private static let headerLimit = 16_384
    private static let headerTerminator = Data("\r\n\r\n".utf8)

    private let listener: NWListener
    private let queue = DispatchQueue(label: "LocalUsage.oauth-callback")
    private let state: String
    private let path: String
    private let lock = NSLock()
    private var result: Result<String, Error>?
    private var continuation: CheckedContinuation<String, Error>?
    private(set) var redirectURI = ""

    private init(listener: NWListener, state: String, path: String) {
        self.listener = listener
        self.state = state
        self.path = path
    }

    /// For clients that only accept fixed callback ports, any of which may be taken.
    static func start(
        state: String, firstFreeOf ports: [UInt16], host: String, path: String
    ) async throws -> LoopbackCallbackServer {
        for port in ports {
            if let server = try? await start(state: state, port: port, host: host, path: path) { return server }
        }
        throw OAuthLoginError.listenerFailed
    }

    /// `host` is how the redirect names this Mac; it has to match what the client registered.
    static func start(
        state: String, port: UInt16? = nil, host: String = "localhost", path: String = "/callback"
    ) async throws -> LoopbackCallbackServer {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(
            host: .ipv4(.loopback),
            port: port.flatMap(NWEndpoint.Port.init(rawValue:)) ?? .any
        )
        guard let listener = try? NWListener(using: parameters) else { throw OAuthLoginError.listenerFailed }
        let server = LoopbackCallbackServer(listener: listener, state: state, path: path)
        listener.newConnectionHandler = { [weak server] in server?.accept($0) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            listener.stateUpdateHandler = { listenerState in
                switch listenerState {
                case .ready:
                    listener.stateUpdateHandler = nil
                    guard let port = listener.port?.rawValue else {
                        continuation.resume(throwing: OAuthLoginError.listenerFailed)
                        return
                    }
                    server.redirectURI = "http://\(host):\(port)\(path)"
                    continuation.resume()
                case .failed, .cancelled:
                    listener.stateUpdateHandler = nil
                    continuation.resume(throwing: OAuthLoginError.listenerFailed)
                default:
                    break
                }
            }
            listener.start(queue: server.queue)
        }
        return server
    }

    func waitForCode() async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            lock.lock()
            if let result {
                lock.unlock()
                continuation.resume(with: result)
            } else {
                self.continuation = continuation
                lock.unlock()
            }
        }
    }

    func cancel() {
        finish(.failure(OAuthLoginError.cancelled))
        listener.cancel()
    }

    /// Reads the request line out of a raw HTTP request head. Pure, so tests can drive it.
    static func outcome(forRequestHead head: String, path: String, state: String) -> (status: Int, result: Result<String, Error>?) {
        guard let line = head.components(separatedBy: "\r\n").first, line.hasPrefix("GET "),
              let target = line.split(separator: " ").dropFirst().first
        else { return (405, nil) }
        guard let url = URL(string: "http://localhost\(target)"), url.path == path else { return (404, nil) }
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let value = { (name: String) in query.first { $0.name == name }?.value }
        guard value("state") == state else { return (400, nil) }
        if let error = value("error") { return (400, .failure(OAuthLoginError.authorizationFailed(error))) }
        guard let code = value("code"), !code.isEmpty else { return (400, .failure(OAuthLoginError.invalidResponse)) }
        return (200, .success(code))
    }

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffered: Data())
    }

    /// The browser may send the head in pieces, so it's parsed once the blank line arrives.
    private func receive(_ connection: NWConnection, buffered: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.headerLimit - buffered.count) { [weak self] data, _, isComplete, error in
            guard let self else { connection.cancel(); return }
            let buffered = buffered + (data ?? Data())
            if let end = buffered.range(of: Self.headerTerminator) {
                let head = String(decoding: buffered[..<end.lowerBound], as: UTF8.self)
                let outcome = Self.outcome(forRequestHead: head, path: self.path, state: self.state)
                self.reply(connection, status: outcome.status, result: outcome.result)
            } else if error == nil, !isComplete, buffered.count < Self.headerLimit {
                self.receive(connection, buffered: buffered)
            } else {
                self.reply(connection, status: 400, result: nil)
            }
        }
    }

    private func reply(_ connection: NWConnection, status: Int, result: Result<String, Error>?) {
        if let result { finish(result) }
        let message = status == 200 ? "Signed in. You can close this page and return to LocalUsage." : "Sign-in failed."
        let body = Data("<!doctype html><meta charset=utf-8><title>LocalUsage</title><p>\(message)</p>".utf8)
        let head = "HTTP/1.1 \(status) \(status == 200 ? "OK" : "Error")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { [listener] _ in
            connection.cancel()
            if result != nil { listener.cancel() }
        })
    }

    private func finish(_ result: Result<String, Error>) {
        lock.lock()
        guard self.result == nil else { lock.unlock(); return }
        self.result = result
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(with: result)
    }
}
