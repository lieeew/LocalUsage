import CryptoKit
import Foundation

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

enum ClaudeAccountQuota {
    static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!
    static let userAgent = "claude-cli/2.1.294 (external, cli)"

    /// Strictly read-only: never refreshes OAuth tokens (Anthropic rotates refresh tokens on use)
    /// and never writes back to macOS Keychain or `.credentials.json`.
    static func fetch(
        directory: URL,
        homeDirectory: URL,
        now: Date,
        send: QuotaHTTPSend,
        readKeychain: @Sendable (String) -> String?,
        invalidateKeychain: @Sendable (String) -> Void = { _ in }
    ) async -> FetchedAccountQuota {
        let service = ClaudeConfigIdentity.keychainService(configDirectory: directory, homeDirectory: homeDirectory)
        var candidates: [Credential] = []
        if let text = readKeychain(service), let credential = Credential.parse(text, source: .keychain(service)) {
            candidates.append(credential)
        }
        let fileURL = directory.appendingPathComponent(".credentials.json")
        if let data = try? Data(contentsOf: fileURL),
           let text = String(data: data, encoding: .utf8),
           let credential = Credential.parse(text, source: .file) {
            candidates.append(credential)
        }

        var sawExpired = false
        var sawFailure = false
        for candidate in candidates where candidate.canReadUsage {
            var attempt = await attemptUsage(candidate, now: now, send: send)
            if case .expired = attempt, case .keychain(let svc) = candidate.source {
                invalidateKeychain(svc)
                if let freshText = readKeychain(svc),
                   let fresh = Credential.parse(freshText, source: .keychain(svc)),
                   fresh.canReadUsage,
                   fresh.accessToken != candidate.accessToken {
                    attempt = await attemptUsage(fresh, now: now, send: send)
                }
            }
            switch attempt {
            case .windows(let windows):
                return FetchedAccountQuota(windows: windows, note: nil)
            case .expired:
                sawExpired = true
            case .failed:
                sawFailure = true
            }
        }
        if sawExpired { return FetchedAccountQuota(windows: [], note: .expired) }
        if sawFailure { return FetchedAccountQuota(windows: [], note: .requestFailed) }
        return FetchedAccountQuota(windows: [], note: .signedOut)
    }

    private static func attemptUsage(_ credential: Credential, now: Date, send: QuotaHTTPSend) async -> UsageAttempt {
        if credential.isExpired(at: now) {
            return .expired
        }
        return await readUsage(credential, send: send)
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

private enum UsageAttempt {
    case windows([QuotaWindow])
    case expired
    case failed
}

private struct Credential {
    var accessToken: String
    var expiresAt: Double?
    var scopes: [String]?
    var source: Source

    enum Source {
        case file
        case keychain(String)
    }

    var canReadUsage: Bool {
        guard !accessToken.isEmpty else { return false }
        guard let scopes, !scopes.isEmpty else { return true }
        return scopes.contains("user:profile")
    }

    func isExpired(at now: Date) -> Bool {
        guard let expiresAt else { return false }
        return expiresAt <= now.timeIntervalSince1970 * 1000
    }

    static func parse(_ text: String, source: Source) -> Credential? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let object = QuotaJSON.object(Data(trimmed.utf8))
            ?? KeychainSecretReader.decodeHex(trimmed).flatMap(QuotaJSON.object)
        guard let object,
              let oauth = object["claudeAiOauth"] as? [String: Any],
              let accessToken = oauth["accessToken"] as? String,
              !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        let scopes = (oauth["scopes"] as? [Any])?.compactMap { $0 as? String }
        return Credential(
            accessToken: accessToken,
            expiresAt: QuotaJSON.number(oauth["expiresAt"]),
            scopes: scopes,
            source: source
        )
    }
}
