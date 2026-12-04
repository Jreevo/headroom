import Foundation

/// Polls DeepSeek's prepaid credit balance.
///
/// DeepSeek accounts are wallets, not rolling quota windows, so the snapshot carries a
/// `BalanceInfo` and the optional meter percentage is derived from a user-chosen
/// "full balance" anchor (see `AccountConfig.balanceAnchor`).
public enum DeepSeekAdapter {
    private static let balanceURL = URL(string: "https://api.deepseek.com/user/balance")!
    public static let defaultKeychainService = "headroom-deepseek-api-key"

    /// T3 Code's provider id and environment variable that hold the DeepSeek API key.
    static let t3ProviderId = "claudeAgent_deepseek"
    static let t3EnvName = "ANTHROPIC_AUTH_TOKEN"

    private struct BalanceResponse: Decodable {
        struct BalanceEntry: Decodable {
            let currency: String
            let total_balance: String
            let granted_balance: String?
            let topped_up_balance: String?
        }
        let is_available: Bool?
        let balance_infos: [BalanceEntry]
    }

    // MARK: - Discovery

    public static func hasDiscoverableCredential() -> Bool {
        if t3StoredKey() != nil { return true }
        if let env = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"], !env.isEmpty { return true }
        return KeychainHelper.genericPasswordExists(service: defaultKeychainService)
    }

    public static func defaultAccount() -> AccountConfig {
        AccountConfig(
            id: "deepseek:default",
            provider: .deepseek,
            label: "DeepSeek",
            configPath: "t3:deepseek",
            weight: 1.0,
            enabled: true,
            subtitle: hasT3Key ? "Key from T3 Code" : nil
        )
    }

    static var hasT3Key: Bool { t3StoredKey() != nil }

    /// T3 Code stores provider env secrets as `provider-env-<b64(providerId)>-<b64(envName)>.bin`.
    static func t3SecretFileName() -> String {
        "provider-env-\(base64URL(t3ProviderId))-\(base64URL(t3EnvName)).bin"
    }

    static func base64URL(_ input: String) -> String {
        Data(input.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func t3StoredKey() -> String? {
        let fm = FileManager.default
        let file = fm.homeDirectoryForCurrentUser
            .appendingPathComponent(".t3", isDirectory: true)
            .appendingPathComponent("userdata", isDirectory: true)
            .appendingPathComponent("secrets", isDirectory: true)
            .appendingPathComponent(t3SecretFileName(), isDirectory: false)
        guard let data = try? Data(contentsOf: file) else { return nil }
        let raw = String(decoding: data, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    /// Resolution order: explicit Keychain item in `configPath`, then T3's stored key,
    /// then the `DEEPSEEK_API_KEY` environment variable, then Headroom's own Keychain item.
    public static func resolveAPIKey(account: AccountConfig) -> String? {
        if let path = account.configPath, path.hasPrefix("keychain:") {
            let service = String(path.dropFirst("keychain:".count))
            return KeychainHelper.readGenericPassword(service: service)
        }
        if let key = t3StoredKey() { return key }
        if let env = ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"], !env.isEmpty { return env }
        return KeychainHelper.readGenericPassword(service: defaultKeychainService)
    }

    // MARK: - Fetch

    public static func fetch(account: AccountConfig) async -> AccountSnapshot {
        guard let key = resolveAPIKey(account: account) else {
            return AccountSnapshot(
                account: account,
                status: .needsAuth("No DeepSeek API key — add one in Settings or set up DeepSeek in T3"),
                email: account.subtitle
            )
        }

        var request = URLRequest(url: balanceURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return AccountSnapshot(account: account, status: .error("Invalid HTTP response"), email: account.subtitle)
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return AccountSnapshot(
                    account: account,
                    status: .needsAuth("DeepSeek rejected the API key (HTTP \(http.statusCode))"),
                    email: account.subtitle
                )
            }
            if http.statusCode == 429 {
                return AccountSnapshot(
                    account: account,
                    status: .rateLimited(retryAfter: Date().addingTimeInterval(180)),
                    email: account.subtitle
                )
            }
            guard (200..<300).contains(http.statusCode) else {
                return AccountSnapshot(account: account, status: .error("HTTP \(http.statusCode)"), email: account.subtitle)
            }

            let decoded = try JSONDecoder().decode(BalanceResponse.self, from: data)
            guard let balance = parseBalance(decoded) else {
                return AccountSnapshot(
                    account: account,
                    status: .error("DeepSeek returned no balance information"),
                    email: account.subtitle
                )
            }
            return snapshot(account: account, balance: balance, isAvailable: decoded.is_available ?? true)
        } catch {
            return AccountSnapshot(
                account: account,
                status: .error(error.localizedDescription),
                email: account.subtitle
            )
        }
    }

    public static func parseBalance(_ data: Data) -> BalanceInfo? {
        guard let decoded = try? JSONDecoder().decode(BalanceResponse.self, from: data) else { return nil }
        return parseBalance(decoded)
    }

    private static func parseBalance(_ decoded: BalanceResponse) -> BalanceInfo? {
        // Accounts hold a single currency; if several are reported, use the first.
        guard let entry = decoded.balance_infos.first else { return nil }
        let amount = Double(entry.total_balance) ?? 0
        let granted = Double(entry.granted_balance ?? "") ?? 0
        let toppedUp = Double(entry.topped_up_balance ?? "") ?? 0
        return BalanceInfo(
            amount: amount,
            currency: entry.currency,
            granted: granted,
            toppedUp: toppedUp,
            isAvailable: decoded.is_available ?? true
        )
    }

    public static func snapshot(account: AccountConfig, balance: BalanceInfo, isAvailable: Bool? = nil) -> AccountSnapshot {
        let available = isAvailable ?? balance.isAvailable

        var primary: QuotaWindow?
        if let anchor = account.balanceAnchor, anchor > 0 {
            let remaining = max(0, min(100, balance.amount / anchor * 100.0))
            primary = QuotaWindow(
                id: "balance",
                label: "Credit",
                usedPercent: 100.0 - remaining,
                detail: balance.formatted
            )
        }

        var note: String?
        if !available {
            note = "No available balance — top up at platform.deepseek.com"
        } else if balance.granted > 0 {
            note = "incl. \(BalanceInfo.format(balance.granted, currency: balance.currency)) granted"
        }

        return AccountSnapshot(
            account: account,
            status: .ok,
            email: account.subtitle,
            primaryWindow: primary,
            footerNote: note,
            fetchedAt: Date(),
            stale: false,
            balance: balance
        )
    }
}
