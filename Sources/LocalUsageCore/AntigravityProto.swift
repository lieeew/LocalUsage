import Foundation

public struct AntigravityGenerationEvent: Sendable, Equatable {
    public static let unknownModel = "Unknown Antigravity Model"

    public let generationUUID: String?
    public let model: String
    public let inputTokens: Int64
    public let outputTokens: Int64
    public let cacheReadTokens: Int64
    public let timestampSeconds: Int64?

    public init(
        generationUUID: String?,
        model: String,
        inputTokens: Int64,
        outputTokens: Int64,
        cacheReadTokens: Int64,
        timestampSeconds: Int64?
    ) {
        self.generationUUID = generationUUID
        self.model = model
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.cacheReadTokens = cacheReadTokens
        self.timestampSeconds = timestampSeconds
    }
}

public enum AntigravityProto {
    private enum WireValue {
        case varint(UInt64)
        case bytes(Data)
    }

    public static func decodeVarint(_ data: Data, offset: Int) -> (UInt64, Int)? {
        guard offset < data.count else { return nil }
        var value: UInt64 = 0
        for byteIndex in 0..<10 {
            let pos = offset + byteIndex
            guard pos < data.count else { return nil }
            let byte = data[pos]
            let payload = UInt64(byte & 0x7F)
            if byteIndex == 9 && payload > 1 { return nil }
            value |= payload << (byteIndex * 7)
            if (byte & 0x80) == 0 {
                return (value, pos + 1)
            }
        }
        return nil
    }

    private static func field(_ requested: UInt32, in data: Data) -> WireValue? {
        var offset = 0
        let count = data.count
        while offset < count {
            guard let (tag, next) = decodeVarint(data, offset: offset) else { return nil }
            let number = UInt32(truncatingIfNeeded: tag >> 3)
            if number == 0 { return nil }
            switch tag & 0x7 {
            case 0:
                guard let (val, after) = decodeVarint(data, offset: next) else { return nil }
                if number == requested { return .varint(val) }
                offset = after
            case 2:
                guard let (len, start) = decodeVarint(data, offset: next) else { return nil }
                let remaining = count - start
                guard len <= UInt64(remaining) else { return nil }
                let end = start + Int(len)
                if number == requested {
                    return .bytes(data.subdata(in: start..<end))
                }
                offset = end
            case 1:
                guard count - next >= 8 else { return nil }
                offset = next + 8
            case 5:
                guard count - next >= 4 else { return nil }
                offset = next + 4
            default:
                return nil
            }
        }
        return nil
    }

    private static func bytesField(_ number: UInt32, in data: Data) -> Data? {
        guard case .bytes(let b) = field(number, in: data) else { return nil }
        return b
    }

    private static func varintField(_ number: UInt32, in data: Data) -> UInt64? {
        guard case .varint(let v) = field(number, in: data) else { return nil }
        return v
    }

    /// Decodes a `gen_metadata.data` protobuf blob.
    /// Supports both legacy embedded timestamp (`f1 -> f9 -> f4 -> f1`) and newer Antigravity DBs
    /// where timestamp is stored in `steps.metadata` linked by top-level `f4` generation UUID.
    public static func decodeGenerationEvent(_ blob: Data) -> AntigravityGenerationEvent? {
        let generationUUID = bytesField(4, in: blob)
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }

        guard let wrapped = bytesField(1, in: blob) else { return nil }

        let decodedModel = bytesField(19, in: wrapped)
            .flatMap { String(data: $0, encoding: .utf8) }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : $0 }
        let model = decodedModel ?? AntigravityGenerationEvent.unknownModel

        guard let usage = bytesField(4, in: wrapped) else { return nil }
        let systemPrompt = safeInt64(varintField(1, in: usage) ?? 0)
        let input = safeInt64(varintField(2, in: usage) ?? 0)
        let output = safeInt64(varintField(3, in: usage) ?? 0)
        let cacheRead = safeInt64(varintField(5, in: usage) ?? 0)
        let billableInput = systemPrompt + input
        guard billableInput > 0 || output > 0 || cacheRead > 0 else { return nil }

        var timestampSeconds: Int64?
        if let timing = bytesField(9, in: wrapped),
           let wallClock = bytesField(4, in: timing),
           let tsRaw = varintField(1, in: wallClock),
           tsRaw > 0 {
            let ts = safeInt64(tsRaw)
            if ts > 1_500_000_000 && ts < 4_000_000_000 {
                timestampSeconds = ts
            }
        }

        return AntigravityGenerationEvent(
            generationUUID: generationUUID,
            model: model,
            inputTokens: billableInput,
            outputTokens: output,
            cacheReadTokens: cacheRead,
            timestampSeconds: timestampSeconds
        )
    }

    /// Extracts the step timestamp (`field 1 -> field 1`, Unix epoch seconds) from `steps.metadata`.
    public static func decodeStepTimestamp(_ metadata: Data) -> Int64? {
        guard let tsMsg = bytesField(1, in: metadata),
              let seconds = varintField(1, in: tsMsg)
        else { return nil }
        let ts = safeInt64(seconds)
        guard ts > 1_500_000_000 && ts < 4_000_000_000 else { return nil }
        return ts
    }

    private static func safeInt64(_ raw: UInt64) -> Int64 {
        raw > UInt64(Int64.max) ? 0 : Int64(raw)
    }

    // MARK: - Test helpers (wire encoder)

    public static func encodeVarint(_ value: UInt64) -> Data {
        var v = value
        var out = Data()
        repeat {
            var byte = UInt8(v & 0x7F)
            v >>= 7
            if v != 0 { byte |= 0x80 }
            out.append(byte)
        } while v != 0
        return out
    }

    public static func encodeVarintField(_ number: UInt32, value: UInt64) -> Data {
        var out = encodeVarint(UInt64(number) << 3)
        out.append(encodeVarint(value))
        return out
    }

    public static func encodeBytesField(_ number: UInt32, payload: Data) -> Data {
        var out = encodeVarint((UInt64(number) << 3) | 2)
        out.append(encodeVarint(UInt64(payload.count)))
        out.append(payload)
        return out
    }
}
