import Foundation

enum KeychainReadOutcome: Equatable, Sendable {
    case value(String)
    case missing
    case denied
}

/// In-memory cache for read-only keychain lookups.
/// Remembers `.value` until invalidated (e.g. token expiry / 401) and remembers `.denied`
/// until the user explicitly requests a retry, while allowing `.missing` items to be discovered
/// automatically after the user signs in later.
final class KeychainReadCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [String: KeychainReadOutcome] = [:]

    func read(key: String, retryDenied: Bool, load: () -> KeychainReadOutcome) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if case .value(let text) = entries[key] {
            return text
        }
        if case .denied = entries[key], !retryDenied {
            return nil
        }
        switch load() {
        case .value(let text):
            entries[key] = .value(text)
            return text
        case .denied:
            entries[key] = .denied
            return nil
        case .missing:
            entries.removeValue(forKey: key)
            return nil
        }
    }

    func invalidate(key: String) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeValue(forKey: key)
    }
}

/// Strictly read-only macOS keychain reader using `/usr/bin/security find-generic-password`.
///
/// External CLI tools (Claude Code, `agy` / `go-keyring`) create their generic-password items via
/// `/usr/bin/security` in the `apple-tool:` partition. Reading through the same Apple-signed tool
/// avoids keychain password prompts across ad-hoc app rebuilds and guarantees LocalUsage can never
/// mutate item ACLs, `partition_id`, or stored secrets.
enum KeychainSecretReader {
    static let securityBinaryPath = "/usr/bin/security"
    static let defaultTimeoutSeconds: TimeInterval = 5
    private static let cache = KeychainReadCache()

    static func read(service: String, account: String? = nil, retryDenied: Bool) -> String? {
        cache.read(key: cacheKey(service: service, account: account), retryDenied: retryDenied) {
            readGenericPassword(service: service, account: account)
        }
    }

    /// Drops the in-memory copy so the next refresh picks up a token refreshed by the owning CLI.
    static func invalidate(service: String, account: String? = nil) {
        cache.invalidate(key: cacheKey(service: service, account: account))
    }

    private static func cacheKey(service: String, account: String?) -> String {
        "\(service)\0\(account ?? "")"
    }

    static func readGenericPassword(
        service: String,
        account: String? = nil,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds
    ) -> KeychainReadOutcome {
        var arguments = ["find-generic-password", "-s", service]
        if let account, !account.isEmpty {
            arguments += ["-a", account]
        }
        arguments.append("-w")

        let process = Process()
        process.executableURL = URL(fileURLWithPath: securityBinaryPath)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return .denied
        }

        let timedOut = LockedFlag()
        let timeoutWork = DispatchWorkItem {
            if process.isRunning {
                timedOut.set()
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(
            deadline: .now() + timeoutSeconds,
            execute: timeoutWork
        )

        let stdout = (try? stdoutPipe.fileHandleForReading.readToEnd()) ?? Data()
        process.waitUntilExit()
        timeoutWork.cancel()

        if timedOut.isSet {
            return .denied
        }
        return parseProcessResult(terminationStatus: process.terminationStatus, stdout: stdout)
    }

    static func parseProcessResult(terminationStatus: Int32, stdout: Data) -> KeychainReadOutcome {
        switch terminationStatus {
        case 0:
            guard let raw = String(data: stdout, encoding: .utf8) else { return .missing }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? .missing : .value(trimmed)
        case 44: // errSecItemNotFound
            return .missing
        default: // 36 (errSecInteractionNotAllowed), 128 (errSecUserCanceled), etc.
            return .denied
        }
    }

    /// Decodes an even-length hex string (used both by `go-keyring-encoded:` and by
    /// `/usr/bin/security find-generic-password -w` when a secret contains non-ASCII or control bytes).
    static func decodeHex(_ text: String) -> Data? {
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
}

private final class LockedFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false

    var isSet: Bool {
        lock.lock()
        defer { lock.unlock() }
        return flag
    }

    func set() {
        lock.lock()
        flag = true
        lock.unlock()
    }
}
