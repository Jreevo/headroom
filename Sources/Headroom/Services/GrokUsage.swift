import Foundation

/// Grok Build shares its allowance with the other Grok apps.
enum GrokUsage {
    static let path = "~/.grok/auth.json"
    static let defaultAccount = AccountConfig(id: "grok:default", provider: .grok, label: "Grok Build", configPath: path)
    static let signIn = "Sign in to Grok Build with “grok login”."

    struct Login {
        let key: String
        let expiresAt: String?
        let email: String?
    }

    static func login(from data: Data) -> Login? {
        // Only the first-party CLI session belongs at the Grok billing service.
        guard let entries = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let matches = entries.values.compactMap { value -> Login? in
            guard let item = value as? [String: Any],
                  item["auth_mode"] as? String == "oidc",
                  item["oidc_issuer"] as? String == "https://auth.x.ai",
                  let key = item["key"] as? String, !key.isEmpty else { return nil }
            return Login(key: key, expiresAt: item["expires_at"] as? String, email: item["email"] as? String)
        }
        return matches.count == 1 ? matches.first : nil
    }

    static func currentLogin(at source: String = path) -> Login? {
        let url = URL(fileURLWithPath: KeychainHelper.expandTilde(source))
        guard let data = try? Data(contentsOf: url) else { return nil }
        return login(from: data)
    }

    private static func date(_ raw: String?) -> Date? {
        guard let raw else { return nil }
        let iso = ISO8601DateFormatter()
        iso.formatOptions.insert(.withFractionalSeconds)
        return iso.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
    }

    private struct Billing: Decodable {
        struct Config: Decodable {
            struct Period: Decodable {
                let type: String?
                let end: String?
            }
            let creditUsagePercent: Double
            let currentPeriod: Period?
            let billingPeriodEnd: String?
        }
        let config: Config
    }

    static func snapshot(account: AccountConfig, data: Data, status: Int, email: String? = nil) -> AccountSnapshot {
        switch status {
        case 401, 403:
            return AccountSnapshot(account: account, status: .needsAuth(signIn))
        case 429:
            return AccountSnapshot(account: account, status: .rateLimited(retryAfter: Date().addingTimeInterval(180)))
        case 200...299:
            break
        default:
            return AccountSnapshot(account: account, status: .error("Grok usage unavailable (HTTP \(status))."))
        }

        guard let usage = try? JSONDecoder().decode(Billing.self, from: data).config,
              (0...100).contains(usage.creditUsagePercent) else {
            return AccountSnapshot(account: account, status: .error("Grok did not report a usage percentage."))
        }
        let label = switch usage.currentPeriod?.type {
        case "USAGE_PERIOD_TYPE_WEEKLY": "Weekly"
        case "USAGE_PERIOD_TYPE_MONTHLY": "Month"
        default: "Cycle"
        }
        let window = QuotaWindow(
            id: "cycle", label: label, usedPercent: usage.creditUsagePercent,
            resetsAt: usage.currentPeriod == nil ? date(usage.billingPeriodEnd) : date(usage.currentPeriod?.end)
        )
        return AccountSnapshot(account: account, status: .ok, email: email, primaryWindow: window, fetchedAt: Date())
    }

    static func fetch(account: AccountConfig) async -> AccountSnapshot {
        let source = account.configPath ?? path
        guard var login = currentLogin(at: source) else { return AccountSnapshot(account: account, status: .needsAuth(signIn)) }
        if let expiry = date(login.expiresAt), expiry <= Date() {
            await renewLogin(source: source)
            guard let fresh = currentLogin(at: source), (date(fresh.expiresAt) ?? .distantPast) > Date() else {
                return AccountSnapshot(account: account, status: .needsAuth(signIn))
            }
            login = fresh
        }

        let endpoint = URL(string: "https://cli-chat-proxy.grok.com/v1/billing?format=credits")!
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer \(login.key)", forHTTPHeaderField: "Authorization")
        request.setValue("xai-grok-cli", forHTTPHeaderField: "x-xai-token-auth")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(for: request, delegate: NoRedirect())
            return snapshot(account: account, data: data, status: (response as? HTTPURLResponse)?.statusCode ?? 0,
                            email: login.email)
        } catch {
            return AccountSnapshot(account: account, status: .error("Could not reach Grok."))
        }
    }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    static func candidates(home: URL, executable: (String) -> Bool) -> [URL] {
        let candidates = [
            home.appendingPathComponent(".t3/tools/grok-subscription/grok"),
            home.appendingPathComponent(".local/bin/grok"),
            home.appendingPathComponent(".grok/bin/grok"),
            URL(fileURLWithPath: "/opt/homebrew/bin/grok"),
            URL(fileURLWithPath: "/usr/local/bin/grok")
        ]
        // T3 uses a separate profile even if its executable is a symlink
        // to the standalone installation. Deduplicate only standalone paths.
        var seen = Set<URL>()
        return candidates.filter { binary in
            executable(binary.path) && (binary == candidates.first || seen.insert(binary.resolvingSymlinksInPath()).inserted)
        }
    }

    // Let the signed-in CLI handle its own expired login. Listing models
    // sends no prompt and leaves the user's active agent sessions alone.
    private static func renewLogin(source: String) async {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let binaries = candidates(home: home, executable: FileManager.default.isExecutableFile(atPath:))
        for binary in binaries {
            guard !Task.isCancelled else { return }
            await listModels(binary: binary, home: home, source: source)
            guard let login = currentLogin(at: source), let expiry = date(login.expiresAt), expiry <= Date() else { return }
        }
    }

    private static func listModels(binary: URL, home: URL, source: String) async {
        let directory = home.appendingPathComponent(".t3/tools/grok-subscription")
        let profile = binary.path == directory.appendingPathComponent("grok").path
            ? directory.appendingPathComponent("profile") : home.appendingPathComponent(".grok")
        let process = Process()
        process.executableURL = binary
        process.arguments = ["models"]
        process.currentDirectoryURL = home
        process.environment = [
            "HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
            "GROK_HOME": profile.path,
            "GROK_AUTH_PATH": KeychainHelper.expandTilde(source),
            "GROK_TELEMETRY_ENABLED": "false", "GROK_FEEDBACK_ENABLED": "false",
            "GROK_TELEMETRY_TRACE_UPLOAD": "false", "GROK_EXTERNAL_OTEL": "0"
        ]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            for _ in 0..<60 where process.isRunning {
                try await Task.sleep(for: .milliseconds(250))
            }
        } catch { }
        if process.isRunning { process.terminate() }
    }
}
