import Foundation

public enum AccountConfigManager {
    public static func appSupportDirectory() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("LocalUsage", isDirectory: true)
    }

    public static func configFileURL() -> URL {
        appSupportDirectory().appendingPathComponent("config.json")
    }

    public static func cursorCSVCacheURL() -> URL {
        appSupportDirectory().appendingPathComponent("cursor_csv_usage.json")
    }

    public static func cachedPricingSnapshotURL() -> URL {
        appSupportDirectory().appendingPathComponent("pricing_snapshot_cache.json")
    }

    public static func cachedPricingSupplementURL() -> URL {
        appSupportDirectory().appendingPathComponent("pricing_supplement_cache.json")
    }

    public static func usageCacheDBURL() -> URL {
        appSupportDirectory().appendingPathComponent("usage_cache.sqlite")
    }

    public static func loadOrDiscover(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> AppConfig {
        let url = configFileURL()
        if let data = try? Data(contentsOf: url),
           var config = try? JSONDecoder().decode(AppConfig.self, from: data),
           !config.sources.isEmpty {
            // Merge any newly created auto-discovered sources without clobbering user edits.
            let discovered = discoverDefaultSources(homeDirectory: homeDirectory)
            let knownPaths = Set(config.sources.map { standardizedPath($0.path) })
            for item in discovered where !knownPaths.contains(standardizedPath(item.path)) {
                config.sources.append(item)
            }
            return config
        }
        let initial = AppConfig(sources: discoverDefaultSources(homeDirectory: homeDirectory))
        save(initial)
        return initial
    }

    public static func save(_ config: AppConfig) {
        let dir = appSupportDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(config) {
            try? data.write(to: configFileURL(), options: .atomic)
        }
    }

    public static func discoverDefaultSources(homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser) -> [TrackedSource] {
        let fm = FileManager.default
        var sources: [TrackedSource] = []
        var seenPaths = Set<String>()

        func appendUnique(_ source: TrackedSource) {
            let std = standardizedPath(source.path)
            if seenPaths.insert(std).inserted {
                sources.append(source)
            }
        }

        // 1. Claude directories: ~/.claude, ~/.claude-*, ~/.config/claude
        let defaultClaude = homeDirectory.appendingPathComponent(".claude")
        if hasProjectsDir(defaultClaude, fm: fm) {
            appendUnique(TrackedSource(
                id: "claude:default",
                provider: .claude,
                displayName: "Claude (Default)",
                path: defaultClaude.path,
                isEnabled: true,
                isAutoDiscovered: true
            ))
        }

        if let homeEntries = try? fm.contentsOfDirectory(at: homeDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
            let extraClaudeDirs = homeEntries
                .filter { $0.lastPathComponent.hasPrefix(".claude-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for dir in extraClaudeDirs where hasProjectsDir(dir, fm: fm) {
                let rawSuffix = String(dir.lastPathComponent.dropFirst(".claude-".count))
                let pretty = prettifyLabel(rawSuffix)
                appendUnique(TrackedSource(
                    id: "claude:\(rawSuffix.lowercased())",
                    provider: .claude,
                    displayName: "Claude (\(pretty))",
                    path: dir.path,
                    isEnabled: true,
                    isAutoDiscovered: true
                ))
            }
        }

        let xdgClaude = homeDirectory.appendingPathComponent(".config/claude")
        if hasProjectsDir(xdgClaude, fm: fm) {
            appendUnique(TrackedSource(
                id: "claude:xdg",
                provider: .claude,
                displayName: "Claude (.config)",
                path: xdgClaude.path,
                isEnabled: true,
                isAutoDiscovered: true
            ))
        }

        // 2. Antigravity / AGY directories under ~/.gemini/antigravity*
        let geminiDir = homeDirectory.appendingPathComponent(".gemini")
        if let geminiEntries = try? fm.contentsOfDirectory(at: geminiDir, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
            let agyDirs = geminiEntries
                .filter { $0.lastPathComponent.hasPrefix("antigravity") }
                .sorted { agySortRank($0.lastPathComponent) < agySortRank($1.lastPathComponent) }
            for dir in agyDirs {
                let convDir = dir.appendingPathComponent("conversations")
                guard hasAtLeastOneDB(convDir, fm: fm) else { continue }
                let folderName = dir.lastPathComponent
                let displayName: String
                switch folderName {
                case "antigravity": displayName = "AGY (Desktop)"
                case "antigravity-cli": displayName = "AGY (CLI)"
                case "antigravity-ide": displayName = "AGY (IDE)"
                default:
                    let suffix = folderName.replacingOccurrences(of: "antigravity-", with: "")
                    displayName = "AGY (\(prettifyLabel(suffix)))"
                }
                appendUnique(TrackedSource(
                    id: "agy:\(folderName)",
                    provider: .antigravity,
                    displayName: displayName,
                    path: dir.path,
                    isEnabled: true,
                    isAutoDiscovered: true
                ))
            }
        }

        // 3. Grok homes: ~/.grok, ~/.grok-*
        let defaultGrok = homeDirectory.appendingPathComponent(".grok")
        if hasSessionsDir(defaultGrok, fm: fm) {
            appendUnique(TrackedSource(
                id: "grok:default",
                provider: .grok,
                displayName: "Grok",
                path: defaultGrok.path,
                isEnabled: true,
                isAutoDiscovered: true
            ))
        }

        if let homeEntries = try? fm.contentsOfDirectory(at: homeDirectory, includingPropertiesForKeys: [.isDirectoryKey], options: []) {
            let extraGrokDirs = homeEntries
                .filter { $0.lastPathComponent.hasPrefix(".grok-") }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            for dir in extraGrokDirs where hasSessionsDir(dir, fm: fm) {
                let rawSuffix = String(dir.lastPathComponent.dropFirst(".grok-".count))
                appendUnique(TrackedSource(
                    id: "grok:\(rawSuffix.lowercased())",
                    provider: .grok,
                    displayName: "Grok (\(prettifyLabel(rawSuffix)))",
                    path: dir.path,
                    isEnabled: true,
                    isAutoDiscovered: true
                ))
            }
        }

        // 4. Cursor standard local directory
        let cursorDir = homeDirectory.appendingPathComponent(".cursor")
        let cursorStateDB = homeDirectory.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        if fm.fileExists(atPath: cursorDir.path) || fm.fileExists(atPath: cursorStateDB.path) {
            appendUnique(TrackedSource(
                id: "cursor:default",
                provider: .cursor,
                displayName: "Cursor",
                path: cursorDir.path,
                isEnabled: true,
                isAutoDiscovered: true
            ))
        }

        return sources
    }

    private static func hasSessionsDir(_ dir: URL, fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        let sessions = dir.appendingPathComponent("agent-host/sessions")
        return fm.fileExists(atPath: sessions.path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func hasProjectsDir(_ dir: URL, fm: FileManager) -> Bool {
        var isDir: ObjCBool = false
        return fm.fileExists(atPath: dir.appendingPathComponent("projects").path, isDirectory: &isDir) && isDir.boolValue
    }

    private static func hasAtLeastOneDB(_ dir: URL, fm: FileManager) -> Bool {
        guard let items = try? fm.contentsOfDirectory(atPath: dir.path) else { return false }
        return items.contains { $0.hasSuffix(".db") }
    }

    private static func agySortRank(_ name: String) -> (Int, String) {
        switch name {
        case "antigravity-cli": return (0, name)
        case "antigravity": return (1, name)
        case "antigravity-ide": return (2, name)
        default: return (3, name)
        }
    }

    private static func prettifyLabel(_ raw: String) -> String {
        raw.split(whereSeparator: { $0 == "-" || $0 == "_" })
            .map { part in
                let s = String(part)
                if s.count <= 3 { return s.uppercased() }
                return s.prefix(1).uppercased() + s.dropFirst()
            }
            .joined(separator: " ")
    }

    private static func standardizedPath(_ path: String) -> String {
        URL(fileURLWithPath: DateUtils.expandTilde(path)).standardizedFileURL.path
    }
}
