import CryptoKit
import Foundation
import Security

enum ClaudeConfigIdentity {
    static let baseService = "Claude Code-credentials"

    static func keychainService(configDirectory: URL, homeDirectory: URL) -> String {
        let directory = configDirectory.standardizedFileURL.path
        let defaultDirectory = homeDirectory.appendingPathComponent(".claude").standardizedFileURL.path
        guard directory != defaultDirectory else { return baseService }
        return "\(baseService)-\(hashSuffix(directory))"
    }

    static func hashSuffix(_ value: String) -> String {
        let digest = SHA256.hash(data: Data(value.precomposedStringWithCanonicalMapping.utf8))
        return digest.prefix(4).map { String(format: "%02x", $0) }.joined()
    }
}

/// Remembers one keychain outcome per service. Another `SecItemCopyMatching` opens the password dialog again.
final class ClaudeKeychainCache: @unchecked Sendable {
    enum Outcome: Equatable {
        case value(String)
        case missing
        case later
    }

    private let lock = NSLock()
    private var entries: [String: Outcome] = [:]

    func read(service: String, retryDenied: Bool, load: () -> Outcome) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if case .value(let text) = entries[service] {
            return text
        }
        if case .missing = entries[service], !retryDenied {
            return nil
        }
        switch load() {
        case .value(let text):
            entries[service] = .value(text)
            return text
        case .missing:
            entries[service] = .missing
            return nil
        case .later:
            return nil
        }
    }

    func store(service: String, value: String, save: () -> Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard save() else { return false }
        entries[service] = .value(value)
        return true
    }
}

enum ClaudeKeychain {
    private static let cache = ClaudeKeychainCache()
    private static let store = ClaudeCredentialStore()

    static func read(service: String, retryDenied: Bool) -> String? {
        cache.read(service: service, retryDenied: retryDenied) {
            remembered(
                service: service,
                readStored: { store.read(service: $0) },
                writeStored: { store.write(service: $0, value: $1) },
                lookup: { lookup(service) }
            )
        }
    }

    /// Drops the saved payload after the login is rejected. The in-memory copy remains until this process exits.
    static func discard(service: String) {
        store.delete(service: service)
    }

    static func write(service: String, value: String) -> Bool {
        cache.store(service: service, value: value) {
            let keychainSaved = update(service: service, value: value)
            let stored = store.write(service: service, value: value)
            return keychainSaved || stored
        }
    }

    /// Uses a saved payload when one exists. A new keychain payload is written back.
    static func remembered(
        service: String,
        readStored: (String) -> String?,
        writeStored: (String, String) -> Bool,
        lookup: () -> ClaudeKeychainCache.Outcome
    ) -> ClaudeKeychainCache.Outcome {
        if let saved = readStored(service) {
            return .value(saved)
        }
        let outcome = lookup()
        if case .value(let text) = outcome {
            _ = writeStored(service, text)
        }
        return outcome
    }

    private static func update(service: String, value: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8)
        ]
        return SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess
    }

    private static func lookup(_ service: String) -> ClaudeKeychainCache.Outcome {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess else {
            switch status {
            case errSecInteractionNotAllowed, errSecNotAvailable:
                return .later
            default:
                return .missing
            }
        }
        guard let data = item as? Data, let text = String(data: data, encoding: .utf8) else {
            return .missing
        }
        return .value(text)
    }
}

enum ClaudeAccountQuota {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let refreshURL = URL(string: "https://platform.claude.com/v1/oauth/token")!
    static let oauthClientID = "9d1c250a-e61b-44d9-88ed-5944d1962f5e"
    static let userAgent = "claude-cli/2.1.294 (external, cli)"
    static let refreshLeewayMs: Double = 5 * 60 * 1000

    static func fetch(
        directory: URL,
        homeDirectory: URL,
        now: Date,
        send: QuotaHTTPSend,
        readKeychain: @Sendable (String) -> String?,
        writeKeychain: @Sendable (String, String) -> Bool,
        discardKeychain: @Sendable (String) -> Void = { _ in }
    ) async -> FetchedAccountQuota {
        let service = ClaudeConfigIdentity.keychainService(configDirectory: directory, homeDirectory: homeDirectory)
        var candidates: [Credential] = []
        if let text = readKeychain(service), let credential = Credential.parse(text, store: .keychain(service)) {
            candidates.append(credential)
        }
        let fileURL = directory.appendingPathComponent(".credentials.json")
        if let data = try? Data(contentsOf: fileURL),
           let text = String(data: data, encoding: .utf8),
           let credential = Credential.parse(text, store: .file(fileURL)) {
            candidates.append(credential)
        }

        var sawExpired = false
        var sawFailure = false
        for candidate in candidates where candidate.canReadUsage {
            switch await refreshed(candidate, now: now, send: send, writeKeychain: writeKeychain) {
            case .expired:
                sawExpired = true
                discardStored(candidate, discardKeychain: discardKeychain)
            case .ready(let credential):
                switch await readUsage(credential, send: send) {
                case .windows(let windows):
                    return FetchedAccountQuota(windows: windows, note: nil)
                case .expired:
                    sawExpired = true
                    discardStored(candidate, discardKeychain: discardKeychain)
                case .failed:
                    sawFailure = true
                }
            }
        }
        if sawExpired { return FetchedAccountQuota(windows: [], note: .expired) }
        if sawFailure { return FetchedAccountQuota(windows: [], note: .requestFailed) }
        return FetchedAccountQuota(windows: [], note: .signedOut)
    }

    private static func discardStored(_ credential: Credential, discardKeychain: (String) -> Void) {
        if case .keychain(let service) = credential.store {
            discardKeychain(service)
        }
    }

    private static func refreshed(
        _ credential: Credential,
        now: Date,
        send: QuotaHTTPSend,
        writeKeychain: @Sendable (String, String) -> Bool
    ) async -> CredentialAttempt {
        let nowMs = now.timeIntervalSince1970 * 1000
        guard let expiresAt = credential.expiresAt, expiresAt - nowMs <= refreshLeewayMs else {
            return .ready(credential)
        }
        guard let refreshToken = credential.refreshToken, !refreshToken.isEmpty else {
            return expiresAt <= nowMs ? .expired : .ready(credential)
        }
        var request = URLRequest(url: refreshURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "grant_type": "refresh_token",
            "refresh_token": refreshToken,
            "client_id": oauthClientID,
            "scope": "user:profile"
        ])
        guard let response = try? await send(request),
              (200...299).contains(response.statusCode),
              let object = QuotaJSON.object(response.body),
              let accessToken = object["access_token"] as? String,
              !accessToken.isEmpty
        else {
            return expiresAt <= nowMs ? .expired : .ready(credential)
        }
        var updated = credential
        updated.accessToken = accessToken
        if let nextRefresh = object["refresh_token"] as? String, !nextRefresh.isEmpty {
            updated.refreshToken = nextRefresh
        }
        if let expiresIn = QuotaJSON.number(object["expires_in"]) {
            updated.expiresAt = (now.timeIntervalSince1970 + expiresIn) * 1000
        }
        if let document = updated.mergedDocument() {
            updated.document = document
            switch updated.store {
            case .file(let url):
                try? document.write(to: url, options: .atomic)
            case .keychain(let service):
                if let text = String(data: document, encoding: .utf8) {
                    _ = writeKeychain(service, text)
                }
            }
        }
        return .ready(updated)
    }

    private static func readUsage(_ credential: Credential, send: QuotaHTTPSend) async -> UsageAttempt {
        var request = URLRequest(url: usageURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "GET"
        request.setValue("Bearer \(credential.accessToken)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let response = try? await send(request) else {
            return .failed
        }
        if response.statusCode == 401 || response.statusCode == 403 { return .expired }
        guard (200...299).contains(response.statusCode), QuotaJSON.object(response.body) != nil else { return .failed }
        return .windows(parseUsage(response.body))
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

private enum CredentialAttempt {
    case ready(Credential)
    case expired
}

private enum UsageAttempt {
    case windows([QuotaWindow])
    case expired
    case failed
}

private struct Credential {
    var accessToken: String
    var refreshToken: String?
    var expiresAt: Double?
    var scopes: [String]?
    var document: Data
    var store: Store

    enum Store {
        case file(URL)
        case keychain(String)
    }

    var canReadUsage: Bool {
        guard !accessToken.isEmpty else { return false }
        guard let scopes, !scopes.isEmpty else { return true }
        return scopes.contains("user:profile")
    }

    static func parse(_ text: String, store: Store) -> Credential? {
        guard let document = text.data(using: .utf8),
              let object = QuotaJSON.object(document),
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let accessToken = oauth["accessToken"] as? String,
              !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let scopes = (oauth["scopes"] as? [Any])?.compactMap { $0 as? String }
        return Credential(
            accessToken: accessToken,
            refreshToken: oauth["refreshToken"] as? String,
            expiresAt: QuotaJSON.number(oauth["expiresAt"]),
            scopes: scopes,
            document: document,
            store: store
        )
    }

    func mergedDocument() -> Data? {
        guard var object = QuotaJSON.object(document),
              var oauth = object["claudeAiOauth"] as? [String: Any]
        else { return nil }
        oauth["accessToken"] = accessToken
        if let refreshToken { oauth["refreshToken"] = refreshToken }
        if let expiresAt { oauth["expiresAt"] = expiresAt }
        object["claudeAiOauth"] = oauth
        return try? JSONSerialization.data(withJSONObject: object)
    }
}
