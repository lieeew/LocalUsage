import Foundation

enum KeychainReadOutcome: Equatable, Sendable {
    case value(String)
    case missing
    case denied
}

/// macOS keychain access through `/usr/bin/security`.
///
/// Items written and read through the same Apple-signed tool live in its `apple-tool:` partition, so
/// LocalUsage's ad-hoc signature changing on every rebuild never triggers a keychain password prompt.
enum KeychainSecretReader {
    static let securityBinaryPath = "/usr/bin/security"
    static let defaultTimeoutSeconds: TimeInterval = 5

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
        guard let result = runSecurity(arguments, timeoutSeconds: timeoutSeconds) else { return .denied }
        return parseProcessResult(terminationStatus: result.status, stdout: result.stdout)
    }

    /// Runs `security` with `arguments`, feeding `stdin` when given. Returns nil when it could not start or timed out.
    static func runSecurity(
        _ arguments: [String],
        stdin: Data? = nil,
        timeoutSeconds: TimeInterval = defaultTimeoutSeconds
    ) -> (status: Int32, stdout: Data)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: securityBinaryPath)
        process.arguments = arguments
        let stdinPipe = stdin.map { _ in Pipe() }
        process.standardInput = stdinPipe ?? FileHandle.nullDevice
        let stdoutPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return nil
        }
        if let stdin, let stdinPipe {
            try? stdinPipe.fileHandleForWriting.write(contentsOf: stdin)
            try? stdinPipe.fileHandleForWriting.close()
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

        return timedOut.isSet ? nil : (process.terminationStatus, stdout)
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

    /// Decodes an even-length hex string (`security find-generic-password -w` prints a secret holding
    /// non-ASCII or control bytes as hex).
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

    static func encodeHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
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
