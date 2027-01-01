import Foundation
import SQLite3

public enum CursorAdapter {
    private static let usageURL = URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/GetCurrentPeriodUsage")!
    private static let planURL = URL(string: "https://api2.cursor.sh/aiserver.v1.DashboardService/GetPlanInfo")!

    private struct PeriodUsageResponse: Decodable {
        struct PlanUsage: Decodable {
            let totalSpend: Double?
            let includedSpend: Double?
            let remaining: Double?
            let limit: Double?
            let autoPercentUsed: Double?
            let apiPercentUsed: Double?
            let totalPercentUsed: Double?
        }
        struct SpendLimitUsage: Decodable {
            let totalSpend: Double?
            let pooledLimit: Double?
            let pooledUsed: Double?
            let pooledRemaining: Double?
            let individualLimit: Double?
            let individualUsed: Double?
            let individualRemaining: Double?
        }
        let billingCycleStart: String?
        let billingCycleEnd: String?
        let planUsage: PlanUsage?
        let spendLimitUsage: SpendLimitUsage?
        let enabled: Bool?
    }

    private struct PlanInfoResponse: Decodable {
        struct PlanInfo: Decodable {
            let planName: String?
        }
        let planInfo: PlanInfo?
    }

    public static func fetch(account: AccountConfig) async -> AccountSnapshot {
        if account.configPath.map(KeychainHelper.expandTilde) == KeychainHelper.expandTilde(GrokUsage.path) {
            return await GrokUsage.fetch(account: account)
        }
        let auth = loadCursorAuth(configPath: account.configPath)
        guard let token = auth.accessToken, !token.isEmpty else {
            return AccountSnapshot(
                account: account,
                status: .needsAuth("No Cursor access token found — sign in via Cursor or `agent login`"),
                email: auth.email ?? account.subtitle
            )
        }

        var request = URLRequest(url: usageURL)
        request.httpMethod = "POST"
        request.timeoutInterval = 15
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data("{}".utf8)

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return AccountSnapshot(account: account, status: .error("Invalid HTTP response"), email: auth.email)
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return AccountSnapshot(
                    account: account,
                    status: .needsAuth("Cursor token expired (HTTP \(http.statusCode)) — run `agent login`"),
                    email: auth.email
                )
            }
            if http.statusCode == 429 {
                return AccountSnapshot(
                    account: account,
                    status: .rateLimited(retryAfter: Date().addingTimeInterval(180)),
                    email: auth.email
                )
            }
            guard (200..<300).contains(http.statusCode) else {
                return AccountSnapshot(account: account, status: .error("HTTP \(http.statusCode)"), email: auth.email)
            }

            let decoded = try JSONDecoder().decode(PeriodUsageResponse.self, from: data)
            let planName = await fetchPlanName(token: token)
            let resetDate = parseTimestamp(decoded.billingCycleEnd)

            var primary: QuotaWindow?
            var secondary: QuotaWindow?
            var extras: [QuotaWindow] = []
            var notes: [String] = []

            if let plan = decoded.planUsage {
                let usedPct: Double
                if let totalPct = plan.totalPercentUsed {
                    usedPct = totalPct
                } else if let limit = plan.limit, limit > 0 {
                    let spent = plan.includedSpend ?? plan.totalSpend ?? 0
                    usedPct = (spent / limit) * 100.0
                } else {
                    usedPct = 0
                }

                var detail: String?
                if let limit = plan.limit, limit > 0 {
                    let spent = (plan.includedSpend ?? plan.totalSpend ?? 0) / 100.0
                    detail = String(format: "$%.2f / $%.0f", spent, limit / 100.0)
                }

                primary = QuotaWindow(
                    id: "cycle",
                    label: "Cycle",
                    usedPercent: usedPct,
                    resetsAt: resetDate,
                    detail: detail
                )

                if let autoPct = plan.autoPercentUsed, autoPct > 0 {
                    extras.append(QuotaWindow(id: "auto", label: "Auto", usedPercent: autoPct, resetsAt: resetDate))
                }
                if let apiPct = plan.apiPercentUsed, apiPct > 0 {
                    extras.append(QuotaWindow(id: "api", label: "API", usedPercent: apiPct, resetsAt: resetDate))
                }
            }

            if let onDemand = decoded.spendLimitUsage {
                let limit = onDemand.individualLimit ?? onDemand.pooledLimit ?? 0
                let used = onDemand.individualUsed ?? onDemand.pooledUsed ?? onDemand.totalSpend ?? 0
                if limit > 0 {
                    let pct = (used / limit) * 100.0
                    secondary = QuotaWindow(
                        id: "ondemand",
                        label: "On-Demand",
                        usedPercent: pct,
                        resetsAt: resetDate,
                        detail: String(format: "$%.2f / $%.0f", used / 100.0, limit / 100.0)
                    )
                } else if used > 0 {
                    notes.append(String(format: "On-demand: $%.2f", used / 100.0))
                }
            }

            return AccountSnapshot(
                account: account,
                status: .ok,
                planBadge: planName,
                email: auth.email ?? account.subtitle,
                primaryWindow: primary,
                secondaryWindow: secondary,
                extraWindows: extras,
                footerNote: notes.isEmpty ? nil : notes.joined(separator: " · "),
                fetchedAt: Date(),
                stale: false
            )
        } catch {
            return AccountSnapshot(
                account: account,
                status: .error(error.localizedDescription),
                email: auth.email ?? account.subtitle
            )
        }
    }

    private static func fetchPlanName(token: String) async -> String? {
        var req = URLRequest(url: planURL)
        req.httpMethod = "POST"
        req.timeoutInterval = 8
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data("{}".utf8)
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200..<300).contains(http.statusCode),
              let decoded = try? JSONDecoder().decode(PlanInfoResponse.self, from: data) else {
            return nil
        }
        return decoded.planInfo?.planName
    }

    private struct CursorAuth {
        let accessToken: String?
        let email: String?
    }

    private static func loadCursorAuth(configPath: String?) -> CursorAuth {
        let defaultDB = KeychainHelper.expandTilde("~/Library/Application Support/Cursor/User/globalStorage/state.vscdb")

        if let configPath, configPath.hasPrefix("keychain:") {
            let service = String(configPath.dropFirst("keychain:".count))
            if let token = KeychainHelper.readGenericPassword(service: service) {
                let email = readSQLiteValue(dbPath: defaultDB, key: "cursorAuth/cachedEmail")
                return CursorAuth(accessToken: token, email: email)
            }
        }

        if let configPath, configPath.hasSuffix(".vscdb") {
            let expanded = KeychainHelper.expandTilde(configPath)
            if let token = readSQLiteValue(dbPath: expanded, key: "cursorAuth/accessToken") {
                let email = readSQLiteValue(dbPath: expanded, key: "cursorAuth/cachedEmail")
                return CursorAuth(accessToken: token, email: email)
            }
        }

        if let token = KeychainHelper.readGenericPassword(service: "cursor-access-token") {
            let email = readSQLiteValue(dbPath: defaultDB, key: "cursorAuth/cachedEmail")
            return CursorAuth(accessToken: token, email: email)
        }

        if let token = readSQLiteValue(dbPath: defaultDB, key: "cursorAuth/accessToken") {
            let email = readSQLiteValue(dbPath: defaultDB, key: "cursorAuth/cachedEmail")
            return CursorAuth(accessToken: token, email: email)
        }

        return CursorAuth(accessToken: nil, email: nil)
    }

    private static func readSQLiteValue(dbPath: String, key: String) -> String? {
        guard FileManager.default.fileExists(atPath: dbPath) else { return nil }
        var db: OpaquePointer?
        let flags = SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close(db) }
            return nil
        }
        defer { sqlite3_close(db) }

        var stmt: OpaquePointer?
        let query = "SELECT value FROM ItemTable WHERE key = ? LIMIT 1;"
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return nil
        }
        defer { sqlite3_finalize(stmt) }

        let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(stmt, 1, key, -1, SQLITE_TRANSIENT)

        guard sqlite3_step(stmt) == SQLITE_ROW, let cStr = sqlite3_column_text(stmt, 0) else {
            return nil
        }
        let val = String(cString: cStr).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }

    private static func parseTimestamp(_ raw: String?) -> Date? {
        guard let raw, !raw.isEmpty else { return nil }
        if let num = Double(raw) {
            return num > 1_000_000_000_000
                ? Date(timeIntervalSince1970: num / 1000.0)
                : Date(timeIntervalSince1970: num)
        }
        let iso = ISO8601DateFormatter()
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: raw) { return d }
        iso.formatOptions = [.withInternetDateTime]
        return iso.date(from: raw)
    }
}
