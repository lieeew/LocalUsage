import Foundation
import Security

enum AntigravityAccountQuota {
    static let loadURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:loadCodeAssist")!
    static let summaryURL = URL(string: "https://cloudcode-pa.googleapis.com/v1internal:retrieveUserQuotaSummary")!
    static let tokenFileName = "antigravity-oauth-token"
    static let loadPayload = Data(
        #"{"metadata":{"ideType":"ANTIGRAVITY","platform":"PLATFORM_UNSPECIFIED","pluginType":"GEMINI"}}"#.utf8
    )
    static let windowOrder = ["gemini-5h", "gemini-weekly", "3p-5h", "3p-weekly"]
    static let argonGroupName = "Gemini 4 Argon"

    static var userAgent: String {
        #if arch(arm64)
        let arch = "arm64"
        #else
        let arch = "amd64"
        #endif
        return "antigravity/2.24.0 (aidev_client; os_type=darwin; arch=\(arch))"
    }

    static func fetch(
        directory: URL,
        now: Date,
        send: QuotaHTTPSend,
        keychainToken: String? = nil
    ) async -> FetchedAccountQuota {
        guard let token = storedToken(directory: directory, keychainToken: keychainToken) else {
            return FetchedAccountQuota(windows: [], note: .signedOut)
        }
        if let expiry = token.expiry, expiry <= now {
            return FetchedAccountQuota(windows: [], note: .expired)
        }

        guard let projectResponse = try? await send(cloudRequest(url: loadURL, token: token.accessToken, body: loadPayload)) else {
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
              let summary = try? await send(cloudRequest(url: summaryURL, token: token.accessToken, body: payload))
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

    /// A directory token file is that account. Otherwise the shared keychain login is used.
    private static func storedToken(directory: URL, keychainToken: String?) -> TokenFile? {
        let fileURL = directory.appendingPathComponent(tokenFileName)
        if FileManager.default.fileExists(atPath: fileURL.path) {
            guard let data = try? Data(contentsOf: fileURL) else { return nil }
            return TokenFile(data: data)
        }
        guard let keychainToken, let data = tokenData(from: keychainToken) else { return nil }
        return TokenFile(data: data)
    }

    /// go-keyring stores macOS passwords as `go-keyring-base64:` or the older `go-keyring-encoded:` hex form.
    static func tokenData(from stored: String) -> Data? {
        let text = stored.trimmingCharacters(in: .whitespacesAndNewlines)
        if let encoded = suffix(of: text, after: "go-keyring-base64:") {
            return base64(encoded)
        }
        if let encoded = suffix(of: text, after: "go-keyring-encoded:") {
            return hex(encoded)
        }
        let data = Data(text.utf8)
        return data.isEmpty ? nil : data
    }

    private static func suffix(of text: String, after prefix: String) -> String? {
        guard text.hasPrefix(prefix) else { return nil }
        return String(text.dropFirst(prefix.count))
    }

    private static func base64(_ text: String) -> Data? {
        var padded = text
        let remainder = padded.count % 4
        if remainder != 0 {
            padded.append(String(repeating: "=", count: 4 - remainder))
        }
        return Data(base64Encoded: padded)
    }

    private static func hex(_ text: String) -> Data? {
        guard !text.isEmpty, text.count.isMultiple(of: 2) else { return nil }
        var data = Data(capacity: text.count / 2)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            guard let byte = UInt8(text[index..<next], radix: 16) else { return nil }
            data.append(byte)
            index = next
        }
        return data
    }

    static func parseSummary(_ data: Data) -> [QuotaWindow] {
        let groups = summaryGroups(data)
        let standard = groups.filter { $0["displayName"] as? String != argonGroupName }
        var byID: [String: QuotaWindow] = [:]
        for bucket in standard.flatMap(buckets(in:)) {
            guard let id = bucket["bucketId"] as? String, windowOrder.contains(id), byID[id] == nil else { continue }
            guard let fraction = remainingUsed(bucket) else { continue }
            byID[id] = QuotaWindow(id: id, usedFraction: fraction, resetsAt: QuotaJSON.isoDate(bucket["resetTime"]))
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
        return QuotaWindow(id: "argon-weekly", usedFraction: fraction, resetsAt: QuotaJSON.isoDate(bucket["resetTime"]))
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

/// `agy` and Antigravity.app share one login: keychain service `gemini`, account `antigravity`.
enum AntigravityKeychain {
    static let service = "gemini"
    static let account = "antigravity"
    private static let cache = ClaudeKeychainCache()

    static func read(retryDenied: Bool) -> String? {
        cache.read(service: service, retryDenied: retryDenied) { lookup() }
    }

    private static func lookup() -> ClaudeKeychainCache.Outcome {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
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
        guard let data = item as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty else {
            return .missing
        }
        return .value(text)
    }
}

private struct TokenFile {
    var accessToken: String
    var expiry: Date?

    init?(data: Data) {
        guard let object = QuotaJSON.object(data),
              let token = object["token"] as? [String: Any],
              let accessToken = token["access_token"] as? String,
              !accessToken.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        self.accessToken = accessToken
        if let expiry = token["expiry"] as? String {
            self.expiry = DateUtils.parseISOTimestamp(expiry)
        } else {
            self.expiry = nil
        }
    }
}
