import Foundation

public struct CursorCSVRow: Codable, Hashable, Sendable {
    public let date: String // YYYY-MM-DD
    public let model: String
    public let inputCacheWrite: Int64
    public let inputNoCache: Int64
    public let cacheRead: Int64
    public let outputTokens: Int64
    public let totalTokens: Int64
    public let costUSD: Double
    /// Raw date cell preserved for deduplicating re-imports of overlapping CSV exports.
    public let rawTimestamp: String

    public init(
        date: String,
        model: String,
        inputCacheWrite: Int64,
        inputNoCache: Int64,
        cacheRead: Int64,
        outputTokens: Int64,
        totalTokens: Int64,
        costUSD: Double,
        rawTimestamp: String
    ) {
        self.date = date
        self.model = model
        self.inputCacheWrite = inputCacheWrite
        self.inputNoCache = inputNoCache
        self.cacheRead = cacheRead
        self.outputTokens = outputTokens
        self.totalTokens = totalTokens
        self.costUSD = costUSD
        self.rawTimestamp = rawTimestamp
    }
}

public enum CursorCSVImportError: LocalizedError, Sendable {
    case emptyFile
    case missingColumn(String)

    public var errorDescription: String? {
        localizedMessage(language: .systemDefault())
    }

    public func localizedMessage(language: AppLanguage) -> String {
        switch (self, language) {
        case (.emptyFile, .zhHans):
            return "CSV 文件为空或无法读取。"
        case (.emptyFile, .en):
            return "The CSV file is empty or unreadable."
        case (.missingColumn(let col), .zhHans):
            return "CSV 缺少必需列：\(col)。请确认是从 Cursor Dashboard 导出的 Usage Events CSV。"
        case (.missingColumn(let col), .en):
            return "CSV is missing required column: \(col). Please make sure it was exported from Cursor Dashboard Usage Events."
        }
    }
}

public enum CursorCSVImporter {
    private static let requiredHeaders = [
        "Date",
        "Model",
        "Input (w/ Cache Write)",
        "Input (w/o Cache Write)",
        "Cache Read",
        "Output Tokens",
        "Total Tokens",
        "Cost"
    ]

    public static func parseCSV(_ text: String) throws -> [CursorCSVRow] {
        let lines = parseCSVRecords(text)
        guard let headerRow = lines.first, !headerRow.isEmpty else {
            throw CursorCSVImportError.emptyFile
        }
        let cleanedHeaders = headerRow.map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "\u{FEFF}"))
        }

        var headerIndex: [String: Int] = [:]
        for (i, h) in cleanedHeaders.enumerated() {
            headerIndex[h] = i
        }
        for req in requiredHeaders where headerIndex[req] == nil {
            throw CursorCSVImportError.missingColumn(req)
        }

        let iDate = headerIndex["Date"]!
        let iModel = headerIndex["Model"]!
        let iInputCW = headerIndex["Input (w/ Cache Write)"]!
        let iInputNoCW = headerIndex["Input (w/o Cache Write)"]!
        let iCacheRead = headerIndex["Cache Read"]!
        let iOutput = headerIndex["Output Tokens"]!
        let iTotal = headerIndex["Total Tokens"]!
        let iCost = headerIndex["Cost"]!

        var rows: [CursorCSVRow] = []
        for record in lines.dropFirst() {
            guard record.count > max(iDate, iModel, iCost) else { continue }
            let rawDate = cell(record, iDate)
            guard let dayKey = normalizeDateToDayKey(rawDate) else { continue }
            let model = cell(record, iModel)
            guard !model.isEmpty else { continue }

            let inputCW = parseInt(cell(record, iInputCW))
            let inputNoCW = parseInt(cell(record, iInputNoCW))
            let cacheRead = parseInt(cell(record, iCacheRead))
            let output = parseInt(cell(record, iOutput))
            let totalRaw = parseInt(cell(record, iTotal))
            let cost = parseCost(cell(record, iCost))

            let summed = inputCW + inputNoCW + cacheRead + output
            if summed == 0 && totalRaw == 0 && cost == 0 {
                continue
            }

            rows.append(CursorCSVRow(
                date: dayKey,
                model: model,
                inputCacheWrite: inputCW,
                inputNoCache: inputNoCW,
                cacheRead: cacheRead,
                outputTokens: output,
                totalTokens: totalRaw > 0 ? totalRaw : summed,
                costUSD: cost,
                rawTimestamp: rawDate
            ))
        }
        return rows
    }

    public static func loadCachedRows(from url: URL = AccountConfigManager.cursorCSVCacheURL()) -> [CursorCSVRow] {
        guard let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode([CursorCSVRow].self, from: data)
        else { return [] }
        return rows
    }

    @discardableResult
    public static func importAndMerge(
        csvURL: URL,
        cacheURL: URL = AccountConfigManager.cursorCSVCacheURL()
    ) throws -> [CursorCSVRow] {
        let text = try String(contentsOf: csvURL, encoding: .utf8)
        let incoming = try parseCSV(text)
        let existing = loadCachedRows(from: cacheURL)
        let merged = mergeUnique(existing: existing, incoming: incoming)
        saveCachedRows(merged, to: cacheURL)
        return merged
    }

    public static func clearCache(at url: URL = AccountConfigManager.cursorCSVCacheURL()) {
        try? FileManager.default.removeItem(at: url)
    }

    public static func saveCachedRows(_ rows: [CursorCSVRow], to url: URL = AccountConfigManager.cursorCSVCacheURL()) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(rows) {
            try? data.write(to: url, options: .atomic)
        }
    }

    public static func mergeUnique(existing: [CursorCSVRow], incoming: [CursorCSVRow]) -> [CursorCSVRow] {
        var seen = Set<CursorCSVRow>()
        var out: [CursorCSVRow] = []
        for row in existing + incoming {
            if seen.insert(row).inserted {
                out.append(row)
            }
        }
        return out.sorted { ($0.date, $0.rawTimestamp) < ($1.date, $1.rawTimestamp) }
    }

    public static func aggregateDaily(rows: [CursorCSVRow], sinceDateKey: String) -> [String: DailyUsageRecord] {
        var byDate: [String: DailyUsageRecord] = [:]
        for row in rows where row.date >= sinceDateKey {
            let tokens = TokenUsage(
                input: row.inputNoCache,
                output: row.outputTokens,
                cacheWrite5m: row.inputCacheWrite,
                cacheWrite1h: 0,
                cacheRead: row.cacheRead,
                isFast: false
            )
            var record = byDate[row.date] ?? DailyUsageRecord(date: row.date)
            record.tokens.add(tokens)
            record.costUSD += row.costUSD
            record.hasCost = true
            record.requestCount += 1

            var modelRec = record.models[row.model] ?? ModelUsageRecord(model: row.model)
            modelRec.tokens.add(tokens)
            modelRec.costUSD += row.costUSD
            modelRec.hasCost = true
            modelRec.isPriced = true
            modelRec.requestCount += 1
            record.models[row.model] = modelRec

            byDate[row.date] = record
        }
        return byDate
    }

    private static func cell(_ row: [String], _ idx: Int) -> String {
        guard idx < row.count else { return "" }
        return row[idx].trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseInt(_ raw: String) -> Int64 {
        let cleaned = raw.replacingOccurrences(of: ",", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        if let val = Int64(cleaned) { return max(0, val) }
        if let d = Double(cleaned), d.isFinite { return max(0, Int64(d)) }
        return 0
    }

    private static func parseCost(_ raw: String) -> Double {
        let cleaned = raw
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let d = Double(cleaned), d.isFinite, d >= 0 else { return 0 }
        return d
    }

    private static func normalizeDateToDayKey(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let date = DateUtils.parseISOTimestamp(trimmed) {
            return DateUtils.localDayKey(from: date)
        }
        // Fallback: YYYY-MM-DD prefix.
        if trimmed.count >= 10 {
            let prefix = String(trimmed.prefix(10))
            if DateUtils.date(fromDayKey: prefix) != nil {
                return prefix
            }
        }
        return nil
    }

    private static func parseCSVRecords(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < chars.count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" {
                    inQuotes = true
                } else if ch == "," {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\r" {
                    if i + 1 < chars.count && chars[i + 1] == "\n" { i += 1 }
                    currentRow.append(currentField)
                    if !currentRow.allSatisfy(\.isEmpty) { rows.append(currentRow) }
                    currentRow = []
                    currentField = ""
                } else if ch == "\n" {
                    currentRow.append(currentField)
                    if !currentRow.allSatisfy(\.isEmpty) { rows.append(currentRow) }
                    currentRow = []
                    currentField = ""
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
            currentRow.append(currentField)
            if !currentRow.allSatisfy(\.isEmpty) { rows.append(currentRow) }
        }
        return rows
    }
}
