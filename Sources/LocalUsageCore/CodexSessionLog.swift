import Foundation

/// Token usage and account limits read from one Codex rollout file (`rollout-*.jsonl`).
struct CodexSessionLog {
    private(set) var entries: [UsageCacheStore.CachedLogEntry] = []
    private(set) var limits: RecordedAccountLimits?

    // Settings announced by earlier lines that apply to the usage lines after them.
    private var model: String?
    private var isFast = false

    /// Current Codex versions log one `token_usage_record` per response, followed by a `token_count`
    /// event for the same response. Older versions only log `token_count`, so that is the fallback
    /// until the first usage record shows up.
    private var hasUsageRecords = false
    private var lastSessionTotal: TokenCounts?

    init(data: Data) {
        let decoder = JSONDecoder()
        Self.forEachRelevantLine(in: data) { lineData in
            guard let line = try? decoder.decode(Line.self, from: lineData) else { return }
            consume(line)
        }
    }

    private mutating func consume(_ line: Line) {
        let payload = line.payload
        switch payload.type ?? line.type {
        case "turn_context":
            model = payload.model
        case "thread_settings_applied":
            isFast = payload.thread_settings?.service_tier == "priority"
        case "token_usage_record":
            guard let usage = payload.usage, let responseId = payload.response_id else { return }
            hasUsageRecords = true
            append(usage, key: responseId, timestamp: line.timestamp)
        case "token_count":
            consumeTokenCount(payload, timestamp: line.timestamp)
        default:
            break
        }
    }

    private mutating func consumeTokenCount(_ payload: Payload, timestamp: String) {
        if let recorded = payload.rate_limits?.recorded(at: timestamp) {
            limits = recorded
        }
        // Codex repeats the event with an unchanged session total when only the limits moved.
        guard !hasUsageRecords, let info = payload.info, info.total_token_usage != lastSessionTotal else { return }
        lastSessionTotal = info.total_token_usage
        append(
            info.last_token_usage,
            key: "token_count:\(timestamp):\(info.total_token_usage.total_tokens)",
            timestamp: timestamp
        )
    }

    private mutating func append(_ usage: TokenCounts, key: String, timestamp: String) {
        guard let date = DateUtils.parseISOTimestamp(timestamp) else { return }
        entries.append(UsageCacheStore.CachedLogEntry(
            timestampMs: UsageCacheStore.timestampMs(from: date),
            tokens: usage.tokenUsage(isFast: isFast),
            messageId: key,
            requestId: nil,
            isSidechain: false,
            hasSpeed: isFast,
            costUSD: nil,
            model: model
        ))
    }
}

// MARK: - Line Filtering

private extension CodexSessionLog {
    static let relevantMarkers = ["token_usage_record", "token_count", "turn_context", "thread_settings_applied"]
        .map { Data("\"type\":\"\($0)\"".utf8) }

    /// Codex writes `timestamp`, `ordinal` and both `type` fields before any content, so looking at the
    /// start of a line is enough to skip the (often huge) prompt and tool output lines.
    static let markerWindowBytes = 256

    static func forEachRelevantLine(in data: Data, _ body: (Data) -> Void) {
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let lineEnd = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            let head = data[lineStart..<min(lineEnd, lineStart + markerWindowBytes)]
            if relevantMarkers.contains(where: { head.range(of: $0) != nil }) {
                body(data[lineStart..<lineEnd])
            }
            lineStart = lineEnd + 1
        }
    }
}

// MARK: - Log Format

private extension CodexSessionLog {
    struct Line: Decodable {
        let timestamp: String
        let type: String
        let payload: Payload
    }

    struct Payload: Decodable {
        let type: String?
        let model: String?
        let thread_settings: ThreadSettings?
        let response_id: String?
        let usage: TokenCounts?
        let info: TokenCountInfo?
        let rate_limits: RateLimits?
    }

    struct ThreadSettings: Decodable {
        let service_tier: String?
    }

    struct TokenCountInfo: Decodable {
        let total_token_usage: TokenCounts
        let last_token_usage: TokenCounts
    }

    struct TokenCounts: Decodable, Equatable {
        let input_tokens: Int64
        let cached_input_tokens: Int64?
        let cache_write_input_tokens: Int64?
        let output_tokens: Int64
        let total_tokens: Int64

        /// OpenAI counts cached tokens inside `input_tokens` and reasoning inside `output_tokens`;
        /// `TokenUsage` keeps uncached input and cache traffic apart.
        func tokenUsage(isFast: Bool) -> TokenUsage {
            let cacheRead = cached_input_tokens ?? 0
            let cacheWrite = cache_write_input_tokens ?? 0
            return TokenUsage(
                input: input_tokens - cacheRead - cacheWrite,
                output: output_tokens,
                cacheWrite5m: cacheWrite,
                cacheRead: cacheRead,
                isFast: isFast
            )
        }
    }

    struct RateLimits: Decodable {
        let limit_id: String?
        let primary: Window?
        let secondary: Window?

        struct Window: Decodable {
            let used_percent: Double
            let window_minutes: Int?
            let resets_at: Double?

            var quotaWindow: QuotaWindow? {
                guard let window_minutes else { return nil }
                return QuotaWindow(
                    id: QuotaWindow.id(minutes: window_minutes),
                    usedFraction: min(1, max(0, used_percent / 100)),
                    resetsAt: resets_at.map(Date.init(timeIntervalSince1970:))
                )
            }
        }

        /// Only the account-wide `codex` limit; other ids cover single models or add-ons.
        func recorded(at timestamp: String) -> RecordedAccountLimits? {
            guard limit_id == nil || limit_id == "codex",
                  let date = DateUtils.parseISOTimestamp(timestamp)
            else { return nil }
            let windows = [primary, secondary].compactMap { $0?.quotaWindow }
            return windows.isEmpty ? nil : RecordedAccountLimits(windows: windows, recordedAt: date)
        }
    }
}
