import Foundation

/// A Claude, Codex or AGY sign-in made inside LocalUsage, owned by one tracked source.
public struct AccountLogin: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date?
    public var email: String?

    public init(accessToken: String, refreshToken: String?, expiresAt: Date?, email: String?) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.expiresAt = expiresAt
        self.email = email
    }
}

public protocol AccountLoginStore: Sendable {
    func load(sourceID: String) -> AccountLogin?
    func save(_ login: AccountLogin, sourceID: String) throws
    func delete(sourceID: String)
}

public enum AccountLoginStoreError: LocalizedError {
    case writeFailed

    public var errorDescription: String? { "LocalUsage couldn't save the sign-in to the Keychain." }
}

/// One generic-password item per source under LocalUsage's own Keychain service, written and read
/// through `/usr/bin/security` so ad-hoc rebuilds never prompt for the keychain password.
public struct KeychainAccountLoginStore: AccountLoginStore {
    public static let service = "LocalUsage-account-login"

    public init() {}

    public func load(sourceID: String) -> AccountLogin? {
        guard case .value(let text) = KeychainSecretReader.readGenericPassword(service: Self.service, account: sourceID) else {
            return nil
        }
        let decoder = JSONDecoder()
        if let login = try? decoder.decode(AccountLogin.self, from: Data(text.utf8)) { return login }
        return KeychainSecretReader.decodeHex(text).flatMap { try? decoder.decode(AccountLogin.self, from: $0) }
    }

    public func save(_ login: AccountLogin, sourceID: String) throws {
        let data = try JSONEncoder().encode(login)
        guard let command = Self.saveCommand(data, sourceID: sourceID),
              let result = KeychainSecretReader.runSecurity(["-i"], stdin: command),
              result.status == 0
        else { throw AccountLoginStoreError.writeFailed }
    }

    public func delete(sourceID: String) {
        _ = KeychainSecretReader.runSecurity(["delete-generic-password", "-s", Self.service, "-a", sourceID])
    }

    /// The `security -i` line that stores `secret`. It goes in on stdin as hex, so the token never
    /// shows up in a process listing.
    static func saveCommand(_ secret: Data, sourceID: String) -> Data? {
        guard !sourceID.isEmpty, !sourceID.contains(where: { $0 == "\"" || $0 == "\\" || $0.isNewline }) else {
            return nil
        }
        let hex = KeychainSecretReader.encodeHex(secret)
        return Data("add-generic-password -U -s \"\(service)\" -a \"\(sourceID)\" -X \(hex)\n".utf8)
    }
}

enum LoginRenewalError: Error {
    /// The provider refused the refresh token: the user has to sign in again.
    case refused
    /// An outage, rate limit, or unreadable answer. The sign-in itself may still be good.
    case failed
}

typealias LoginRenew = @Sendable (AccountLimitsClient.Type, AccountLogin) async throws -> AccountLogin

enum AccountTokenOutcome: Sendable {
    case token(AccountLogin)
    case signedOut
    case expired
    case failed
}

/// Hands out each source's access token, renewing it shortly before it expires. Renewals of one
/// source never overlap, because Claude and OpenAI rotate the refresh token on every use.
actor AccountSessions {
    static let renewalMargin: TimeInterval = 5 * 60

    private let store: AccountLoginStore
    private let renew: LoginRenew
    private var inFlight: [String: Task<AccountTokenOutcome, Never>] = [:]

    init(store: AccountLoginStore, renew: @escaping LoginRenew) {
        self.store = store
        self.renew = renew
    }

    /// Reads `source`'s limits with its token. A token the provider refuses is renewed once and the
    /// read retried, since a sign-in can be revoked before its stated expiry.
    func quota(
        for source: TrackedSource,
        client: AccountLimitsClient.Type,
        now: Date,
        read: @Sendable (String) async -> FetchedAccountQuota
    ) async -> AccountQuota {
        var outcome = await token(for: source, client: client, now: now, forceRenewal: false)
        if case .token(let login) = outcome {
            let fetched = await read(login.accessToken)
            guard fetched.note == .expired else { return quota(source, fetched, email: login.email) }
            outcome = await token(for: source, client: client, now: now, forceRenewal: true)
        }
        switch outcome {
        case .token(let login): return quota(source, await read(login.accessToken), email: login.email)
        case .signedOut: return AccountQuota(sourceID: source.id, windows: [], note: .signedOut)
        case .expired: return AccountQuota(sourceID: source.id, windows: [], note: .expired)
        case .failed: return AccountQuota(sourceID: source.id, windows: [], note: .requestFailed)
        }
    }

    private func quota(_ source: TrackedSource, _ fetched: FetchedAccountQuota, email: String?) -> AccountQuota {
        AccountQuota(sourceID: source.id, windows: fetched.windows, note: fetched.note, email: email)
    }

    /// `forceRenewal` is for a token the provider just refused even though it had not expired yet.
    private func token(
        for source: TrackedSource,
        client: AccountLimitsClient.Type,
        now: Date,
        forceRenewal: Bool
    ) async -> AccountTokenOutcome {
        while let running = inFlight[source.id] {
            _ = await running.value
        }
        let task = Task { [store, renew] in
            guard let login = store.load(sourceID: source.id) else { return AccountTokenOutcome.signedOut }
            let expiresSoon = login.expiresAt.map { $0.timeIntervalSince(now) <= Self.renewalMargin } ?? false
            guard forceRenewal || expiresSoon else { return .token(login) }
            do {
                let renewed = try await renew(client, login)
                try? store.save(renewed, sourceID: source.id)
                return .token(renewed)
            } catch LoginRenewalError.refused {
                return .expired
            } catch {
                let stillValid = !forceRenewal && (login.expiresAt.map { $0 > now } ?? true)
                return stillValid ? .token(login) : .failed
            }
        }
        inFlight[source.id] = task
        let outcome = await task.value
        if inFlight[source.id] == task { inFlight[source.id] = nil }
        return outcome
    }
}
