import Foundation

public enum ClaudeAdapter {
    private static let usageURL = URL(string: "https://api.anthropic.com/api/oauth/usage")!

    private struct StoredCredentials: Decodable {
        struct OAuth: Decodable {
            let accessToken: String?
            let refreshToken: String?
            let expiresAt: Double?
            let subscriptionType: String?
            let rateLimitTier: String?

            var isFresh: Bool {
                guard let accessToken, !accessToken.isEmpty else { return false }
                guard let expiresAt else { return true }
                return Date(timeIntervalSince1970: expiresAt / 1000.0) > Date().addingTimeInterval(15)
            }
        }
        let claudeAiOauth: OAuth?
    }

    private struct UsageResponse: Decodable {
        struct Window: Decodable {
            let utilization: Double?
            let resets_at: String?
        }
        struct ExtraUsage: Decodable {
            let is_enabled: Bool?
            let monthly_limit: Double?
            let used_credits: Double?
            let utilization: Double?
        }
        struct ScopedLimit: Decodable {
            struct Scope: Decodable {
                struct Model: Decodable {
                    let display_name: String?
                }
                let model: Model?
            }
            let kind: String?
            let group: String?
            let percent: Double?
            let percent_precise: Double?
            let resets_at: String?
            let scope: Scope?
        }
        let five_hour: Window?
        let seven_day: Window?
        let seven_day_opus: Window?
        let seven_day_sonnet: Window?
        let extra_usage: ExtraUsage?
        let limits: [ScopedLimit]?
    }

    public static func fetch(account: AccountConfig) async -> AccountSnapshot {
        await fetch(account: account, renewer: .shared)
    }

    static func fetch(account: AccountConfig, renewer: ClaudeLoginRenewer) async -> AccountSnapshot {
        let configDir = KeychainHelper.expandTilde(account.configPath ?? "~/.claude")
        let email = account.subtitle ?? readProfileEmail(configDir: configDir)

        var creds = loadCredentials(configDir: configDir)
        if let oauth = creds?.claudeAiOauth, !oauth.isFresh, oauth.refreshToken?.isEmpty == false {
            _ = await renewer.renew(configDir: configDir) {
                loadCredentials(configDir: configDir)?.claudeAiOauth?.isFresh == true
            }
            creds = loadCredentials(configDir: configDir)
        }

        guard let oauth = creds?.claudeAiOauth,
              let token = oauth.accessToken,
              !token.isEmpty else {
            return AccountSnapshot(
                account: account,
                status: .needsAuth("No Claude OAuth credentials found for \(account.configPath ?? "~/.claude")"),
                email: email
            )
        }

        let planBadge = formatPlanBadge(subscriptionType: oauth.subscriptionType, rateLimitTier: oauth.rateLimitTier)

        guard oauth.isFresh else {
            return AccountSnapshot(
                account: account,
                status: .needsAuth(expiredMessage(configPath: account.configPath)),
                planBadge: planBadge,
                email: email
            )
        }

        var request = URLRequest(url: usageURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("oauth-2025-04-20", forHTTPHeaderField: "anthropic-beta")
        request.setValue("claude-code/2.1.0", forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return AccountSnapshot(account: account, status: .error("Invalid HTTP response"), planBadge: planBadge, email: email)
            }

            if http.statusCode == 401 || http.statusCode == 403 {
                return AccountSnapshot(
                    account: account,
                    status: .needsAuth("Auth rejected (HTTP \(http.statusCode)) — refresh Claude login"),
                    planBadge: planBadge,
                    email: email
                )
            }

            if http.statusCode == 429 {
                let retrySeconds = http.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init) ?? 180
                return AccountSnapshot(
                    account: account,
                    status: .rateLimited(retryAfter: Date().addingTimeInterval(max(60, retrySeconds))),
                    planBadge: planBadge,
                    email: email
                )
            }

            guard (200..<300).contains(http.statusCode) else {
                return AccountSnapshot(
                    account: account,
                    status: .error("HTTP \(http.statusCode)"),
                    planBadge: planBadge,
                    email: email
                )
            }

            let decoded = try JSONDecoder().decode(UsageResponse.self, from: data)
            let primary: QuotaWindow? = decoded.five_hour.flatMap { w in
                guard let u = w.utilization else { return nil }
                return QuotaWindow(id: "5h", label: "5h", usedPercent: u, resetsAt: parseISO8601(w.resets_at))
            }
            let secondary: QuotaWindow? = decoded.seven_day.flatMap { w in
                guard let u = w.utilization else { return nil }
                return QuotaWindow(id: "7d", label: "7d", usedPercent: u, resetsAt: parseISO8601(w.resets_at))
            }

            var extras: [QuotaWindow] = []
            if let opus = decoded.seven_day_opus, let u = opus.utilization {
                extras.append(QuotaWindow(id: "7d_opus", label: "Opus", usedPercent: u, resetsAt: parseISO8601(opus.resets_at), showsAsMeter: true))
            }
            if let sonnet = decoded.seven_day_sonnet, let u = sonnet.utilization {
                extras.append(QuotaWindow(id: "7d_sonnet", label: "Sonnet", usedPercent: u, resetsAt: parseISO8601(sonnet.resets_at), showsAsMeter: true))
            }
            if let limits = decoded.limits {
                for lim in limits where lim.kind == "weekly_scoped" {
                    guard let pct = lim.percent_precise ?? lim.percent,
                          let modelName = lim.scope?.model?.display_name, !modelName.isEmpty else { continue }
                    // Legacy per-model fields (seven_day_opus / seven_day_sonnet) use the same model ids.
                    let id = "7d_\(modelName.lowercased())"
                    if !extras.contains(where: { $0.id == id }) {
                        extras.append(QuotaWindow(
                            id: id,
                            label: modelName,
                            usedPercent: pct,
                            resetsAt: parseISO8601(lim.resets_at),
                            showsAsMeter: true
                        ))
                    }
                }
            }

            var note: String?
            if let extra = decoded.extra_usage, extra.is_enabled == true {
                let used = (extra.used_credits ?? 0) / 100.0
                if let limit = extra.monthly_limit, limit > 0 {
                    note = String(format: "Extra usage: $%.2f / $%.0f", used, limit / 100.0)
                } else if used > 0 {
                    note = String(format: "Extra usage: $%.2f", used)
                }
            }

            return AccountSnapshot(
                account: account,
                status: .ok,
                planBadge: planBadge,
                email: email,
                primaryWindow: primary,
                secondaryWindow: secondary,
                extraWindows: extras,
                footerNote: note,
                fetchedAt: Date(),
                stale: false
            )
        } catch {
            return AccountSnapshot(
                account: account,
                status: .error(error.localizedDescription),
                planBadge: planBadge,
                email: email
            )
        }
    }

    public static func inspectLocalProfile(configDir: String) -> (hasActiveToken: Bool, weight: Double) {
        guard let creds = loadCredentials(configDir: configDir),
              let oauth = creds.claudeAiOauth,
              oauth.accessToken?.isEmpty == false else {
            return (false, 1.0)
        }
        return (oauth.isFresh, inferredWeight(rateLimitTier: oauth.rateLimitTier, subscriptionType: oauth.subscriptionType))
    }

    static func expiredMessage(configPath: String?) -> String {
        let path = configPath ?? "~/.claude"
        let command = ClaudeLoginRenewer.isDefaultConfigDir(path) ? "claude" : "CLAUDE_CONFIG_DIR=\(path) claude"
        return "Login lapsed, auto-renew failed — run `\(command)`"
    }

    public static func inferredWeight(rateLimitTier: String?, subscriptionType: String?) -> Double {
        let combined = "\(rateLimitTier ?? "") \(subscriptionType ?? "")".lowercased()
        if combined.contains("20x") { return 20.0 }
        if combined.contains("5x") { return 5.0 }
        if combined.contains("max") { return 5.0 }
        return 1.0
    }

    private static func formatPlanBadge(subscriptionType: String?, rateLimitTier: String?) -> String? {
        let tier = (rateLimitTier ?? "").lowercased()
        let sub = (subscriptionType ?? "").lowercased()
        if tier.contains("20x") { return "Max 20x" }
        if tier.contains("5x") { return "Max 5x" }
        if sub.contains("max") { return "Max" }
        if sub.contains("pro") { return "Pro" }
        if sub.contains("team") { return "Team" }
        if sub.contains("enterprise") { return "Enterprise" }
        return subscriptionType?.capitalized
    }

    private static func loadCredentials(configDir: String) -> StoredCredentials? {
        let credPath = (configDir as NSString).appendingPathComponent(".credentials.json")
        if let data = try? Data(contentsOf: URL(fileURLWithPath: credPath)),
           let decoded = try? JSONDecoder().decode(StoredCredentials.self, from: data),
           decoded.claudeAiOauth?.accessToken != nil {
            return decoded
        }

        for service in KeychainHelper.claudeKeychainServiceNames(forConfigDir: configDir) {
            if let raw = KeychainHelper.readGenericPassword(service: service),
               let data = raw.data(using: .utf8),
               let decoded = try? JSONDecoder().decode(StoredCredentials.self, from: data),
               decoded.claudeAiOauth?.accessToken != nil {
                return decoded
            }
        }
        return nil
    }

    static func readProfileEmail(configDir: String, home: String = NSHomeDirectory()) -> String? {
        var paths = [(configDir as NSString).appendingPathComponent(".claude.json")]
        // The default profile keeps its account details beside ~/.claude; a copy inside it may lack them.
        if configDir == (home as NSString).appendingPathComponent(".claude") {
            paths.insert((home as NSString).appendingPathComponent(".claude.json"), at: 0)
        }
        for path in paths {
            if let data = try? Data(contentsOf: URL(fileURLWithPath: path)),
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let oauth = json["oauthAccount"] as? [String: Any],
               let email = oauth["emailAddress"] as? String {
                return email
            }
        }
        return nil
    }

    private static func parseISO8601(_ str: String?) -> Date? {
        guard let str, !str.isEmpty else { return nil }
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: str) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: str)
    }
}
