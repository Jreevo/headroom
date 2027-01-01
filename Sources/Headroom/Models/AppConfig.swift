import Foundation

public struct AppConfig: Codable, Equatable, Sendable {
    public var accounts: [AccountConfig]
    public var refreshIntervalSeconds: Int
    public var menuBarMode: MenuBarDisplayMode
    public var metricMode: MeterMetricMode
    public var weightedPooling: Bool

    public init(
        accounts: [AccountConfig],
        refreshIntervalSeconds: Int = 180,
        menuBarMode: MenuBarDisplayMode = .compactSummary,
        metricMode: MeterMetricMode = .remaining,
        weightedPooling: Bool = true
    ) {
        self.accounts = accounts
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.menuBarMode = menuBarMode
        self.metricMode = metricMode
        self.weightedPooling = weightedPooling
    }

    public static var configDirectoryURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config", isDirectory: true)
            .appendingPathComponent("headroom", isDirectory: true)
    }

    public static var configFileURL: URL {
        configDirectoryURL.appendingPathComponent("config.json", isDirectory: false)
    }

    public static func loadOrDiscover() -> AppConfig {
        if let data = try? Data(contentsOf: configFileURL),
           let decoded = try? JSONDecoder().decode(AppConfig.self, from: data),
           !decoded.accounts.isEmpty {
            var config = decoded
            // DeepSeek is balance-based and has no local sign-in file of its own; add it once a
            // credential becomes discoverable (T3 Code key, env var, or Headroom's Keychain item).
            if !config.accounts.contains(where: { $0.provider == .deepseek }),
               DeepSeekAdapter.hasDiscoverableCredential() {
                config.accounts.append(DeepSeekAdapter.defaultAccount())
                config.save()
            }
            return config
        }
        let discovered = AppConfig(accounts: AccountDiscovery.discoverLocalAccounts())
        discovered.save()
        return discovered
    }

    public func save() {
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.configDirectoryURL, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? encoder.encode(self) {
            try? data.write(to: Self.configFileURL, options: .atomic)
        }
    }
}

public enum AccountDiscovery {
    private static let ignoredSuffixes = ["backup", "bak", "tmp", "swap"]

    public static func discoverLocalAccounts() -> [AccountConfig] {
        var result: [AccountConfig] = []
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let fm = FileManager.default

        // 1. Discover Claude CLAUDE_CONFIG_DIR profiles (~/.claude-* and ~/.claude)
        if let entries = try? fm.contentsOfDirectory(atPath: home) {
            let claudeDirs = entries
                .filter { $0 == ".claude" || $0.hasPrefix(".claude-") }
                .filter { name in
                    let lower = name.lowercased()
                    return !ignoredSuffixes.contains(where: { lower.contains($0) })
                }
                .sorted { lhs, rhs in
                    // Put named profiles ahead of default ~/.claude
                    if lhs == ".claude" { return false }
                    if rhs == ".claude" { return true }
                    return lhs.localizedCaseInsensitiveCompare(rhs) == .orderedAscending
                }

            for name in claudeDirs {
                let fullPath = (home as NSString).appendingPathComponent(name)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: fullPath, isDirectory: &isDir), isDir.boolValue else { continue }

                let hasCreds = KeychainHelper.claudeCredentialsExist(forConfigDir: fullPath)
                let meta = readClaudeProfileMetadata(configDir: fullPath)
                guard hasCreds || meta.email != nil else { continue }

                let profileInfo = ClaudeAdapter.inspectLocalProfile(configDir: fullPath)

                let label: String
                if name == ".claude" {
                    label = "Default"
                } else {
                    let suffix = String(name.dropFirst(".claude-".count))
                    label = suffix.count <= 3 ? suffix.uppercased() : suffix.capitalized
                }

                let id = "claude:\(name)"
                let acct = AccountConfig(
                    id: id,
                    provider: .claude,
                    label: label,
                    configPath: "~/\(name)",
                    weight: profileInfo.weight,
                    enabled: profileInfo.hasActiveToken,
                    subtitle: meta.email
                )
                result.append(acct)
            }
        }

        // 2. Discover Codex profiles (~/.codex and ~/.codex-*)
        if let entries = try? fm.contentsOfDirectory(atPath: home) {
            let codexDirs = entries
                .filter { $0 == ".codex" || $0.hasPrefix(".codex-") }
                .filter { name in
                    let lower = name.lowercased()
                    return !ignoredSuffixes.contains(where: { lower.contains($0) })
                }
                .sorted()

            for name in codexDirs {
                let fullPath = (home as NSString).appendingPathComponent(name)
                let authPath = (fullPath as NSString).appendingPathComponent("auth.json")
                guard fm.fileExists(atPath: authPath) else { continue }

                let label = name == ".codex"
                    ? "Codex"
                    : String(name.dropFirst(".codex-".count)).capitalized
                result.append(AccountConfig(
                    id: "codex:\(name)",
                    provider: .codex,
                    label: label,
                    configPath: "~/\(name)",
                    weight: 1.0,
                    enabled: true,
                    subtitle: nil
                ))
            }
        }

        // 3. Discover Grok Build and legacy Cursor accounts independently.
        let cursorStateDB = (home as NSString).appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        let hasCursorCLI = KeychainHelper.genericPasswordExists(service: "cursor-access-token")
        let hasCursorIDE = fm.fileExists(atPath: cursorStateDB)
        if GrokUsage.currentLogin() != nil {
            result.append(GrokUsage.defaultAccount)
        }
        if hasCursorCLI || hasCursorIDE {
            result.append(AccountConfig(
                id: "cursor:default",
                provider: .cursor,
                label: "Cursor",
                configPath: hasCursorCLI ? "keychain:cursor-access-token" : "~/Library/Application Support/Cursor/User/globalStorage/state.vscdb",
                weight: 1.0,
                enabled: true,
                subtitle: nil
            ))
        }

        // 4. Discover Antigravity (~/.gemini/antigravity or ~/.gemini/oauth_creds.json or ~/.codexbar/antigravity/oauth_creds.json)
        let agCandidates = [
            "~/.gemini/antigravity/oauth_creds.json",
            "~/.gemini/oauth_creds.json",
            "~/.codexbar/antigravity/oauth_creds.json",
            "~/.gemini/antigravity"
        ]
        if let found = agCandidates.first(where: { fm.fileExists(atPath: KeychainHelper.expandTilde($0)) }) {
            result.append(AccountConfig(
                id: "antigravity:default",
                provider: .antigravity,
                label: "Antigravity",
                configPath: found,
                weight: 1.0,
                enabled: true,
                subtitle: nil
            ))
        }

        // 5. Discover DeepSeek (T3 Code's stored provider key, env var, or Headroom's Keychain item)
        if DeepSeekAdapter.hasDiscoverableCredential() {
            result.append(DeepSeekAdapter.defaultAccount())
        }

        return result
    }

    public static func mergeDiscovered(into existing: [AccountConfig]) -> [AccountConfig] {
        merge(discoverLocalAccounts(), into: existing)
    }

    static func merge(_ discovered: [AccountConfig], into existing: [AccountConfig]) -> [AccountConfig] {
        var merged = existing
        let existingIds = Set(existing.map(\.id))
        let existingPaths = Set(existing.compactMap { $0.configPath.map(KeychainHelper.expandTilde) })
        for var acct in discovered {
            // The first Grok build reused cursor:default. Preserve that saved
            // row and give a separately discovered legacy login its own ID.
            if acct.provider == .cursor, existing.contains(where: { $0.id == acct.id && $0.usageProvider == .grok }) {
                acct.id = "cursor:legacy"
            }
            let expanded = acct.configPath.map(KeychainHelper.expandTilde)
            if !existingIds.contains(acct.id) && (expanded == nil || !existingPaths.contains(expanded!)) {
                merged.append(acct)
            }
        }
        return merged
    }

    private struct ClaudeMetadata {
        let email: String?
        let organization: String?
    }

    private static func readClaudeProfileMetadata(configDir: String) -> ClaudeMetadata {
        let path = (configDir as NSString).appendingPathComponent(".claude.json")
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let oauth = json["oauthAccount"] as? [String: Any] else {
            return ClaudeMetadata(email: nil, organization: nil)
        }
        return ClaudeMetadata(
            email: oauth["emailAddress"] as? String,
            organization: oauth["organizationName"] as? String
        )
    }
}
