import Foundation

public enum CodexAdapter {
    private struct RPCResponse: Decodable {
        struct Result: Decodable {
            struct LimitWindow: Decodable {
                let usedPercent: Double?
                let windowDurationMins: Int?
                let resetsAt: Double?
            }
            struct Credits: Decodable {
                let hasCredits: Bool?
                let unlimited: Bool?
                let balance: String?
            }
            struct RateLimits: Decodable {
                let primary: LimitWindow?
                let secondary: LimitWindow?
                let credits: Credits?
                let planType: String?
            }
            struct ResetCredits: Decodable {
                let availableCount: Int?
            }
            let rateLimits: RateLimits?
            let rateLimitResetCredits: ResetCredits?
        }
        let id: Int?
        let result: Result?
    }

    public static func fetch(account: AccountConfig) async -> AccountSnapshot {
        guard let codexBin = resolveCodexBinary() else {
            return AccountSnapshot(
                account: account,
                status: .needsAuth("`codex` CLI not found in PATH or ~/.local/bin")
            )
        }

        let codexHome = KeychainHelper.expandTilde(account.configPath ?? "~/.codex")
        let authFile = (codexHome as NSString).appendingPathComponent("auth.json")
        guard FileManager.default.fileExists(atPath: authFile) else {
            return AccountSnapshot(
                account: account,
                status: .needsAuth("Not signed in — run `codex login`")
            )
        }

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let snapshot = runAppServerProbe(codexBin: codexBin, codexHome: codexHome, account: account)
                continuation.resume(returning: snapshot)
            }
        }
    }

    private static func runAppServerProbe(codexBin: String, codexHome: String, account: AccountConfig) -> AccountSnapshot {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: codexBin)
        proc.arguments = ["app-server"]

        var env = ProcessInfo.processInfo.environment
        env["CODEX_HOME"] = codexHome
        proc.environment = env

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        do {
            try proc.run()
        } catch {
            return AccountSnapshot(account: account, status: .error("Failed to launch codex: \(error.localizedDescription)"))
        }

        defer {
            try? stdinPipe.fileHandleForWriting.close()
            if proc.isRunning {
                proc.terminate()
            }
        }

        let messages = [
            #"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"clientInfo":{"name":"headroom","version":"1.0.0"}}}"#,
            #"{"jsonrpc":"2.0","method":"initialized"}"#,
            #"{"jsonrpc":"2.0","id":2,"method":"account/rateLimits/read","params":{}}"#
        ]
        for msg in messages {
            if let data = (msg + "\n").data(using: .utf8) {
                stdinPipe.fileHandleForWriting.write(data)
            }
        }

        // Read lines until we find id == 2 or timeout (8s)
        let fd = stdoutPipe.fileHandleForReading.fileDescriptor
        var buffer = Data()
        let deadline = Date().addingTimeInterval(8.0)

        while Date() < deadline {
            var readSet = fd_set()
            fdZero(&readSet)
            fdSet(fd, &readSet)

            var tv = timeval(tv_sec: 0, tv_usec: 250_000)
            let ready = select(fd + 1, &readSet, nil, nil, &tv)
            if ready > 0 {
                var chunk = [UInt8](repeating: 0, count: 4096)
                let count = read(fd, &chunk, chunk.count)
                if count <= 0 { break }
                buffer.append(contentsOf: chunk[0..<count])

                while let nl = buffer.firstIndex(of: UInt8(ascii: "\n")) {
                    let lineData = buffer.subdata(in: buffer.startIndex..<nl)
                    buffer.removeSubrange(buffer.startIndex...nl)

                    if let decoded = try? JSONDecoder().decode(RPCResponse.self, from: lineData),
                       decoded.id == 2,
                       let result = decoded.result {
                        return buildSnapshot(account: account, result: result)
                    }
                }
            } else if ready < 0 {
                break
            }
        }

        return AccountSnapshot(account: account, status: .error("Timed out reading Codex rate limits"))
    }

    private static func buildSnapshot(account: AccountConfig, result: RPCResponse.Result) -> AccountSnapshot {
        let rl = result.rateLimits

        let primary: QuotaWindow? = rl?.primary.flatMap { w in
            guard let pct = w.usedPercent else { return nil }
            let label = TimeFormatting.windowDurationLabel(minutes: w.windowDurationMins ?? 300)
            let reset = w.resetsAt.map { Date(timeIntervalSince1970: $0) }
            return QuotaWindow(id: "primary", label: label, usedPercent: pct, resetsAt: reset)
        }

        let secondary: QuotaWindow? = rl?.secondary.flatMap { w in
            guard let pct = w.usedPercent else { return nil }
            let label = TimeFormatting.windowDurationLabel(minutes: w.windowDurationMins ?? 10080)
            let reset = w.resetsAt.map { Date(timeIntervalSince1970: $0) }
            return QuotaWindow(id: "secondary", label: label, usedPercent: pct, resetsAt: reset)
        }

        let planBadge = formatPlanType(rl?.planType)

        var notes: [String] = []
        if let resets = result.rateLimitResetCredits?.availableCount, resets > 0 {
            notes.append("\(resets) reset credit\(resets == 1 ? "" : "s")")
        }
        if let credits = rl?.credits, credits.hasCredits == true {
            if credits.unlimited == true {
                notes.append("Unlimited credits")
            } else if let balStr = credits.balance, let bal = Double(balStr) {
                notes.append(String(format: "%.0f credits", bal))
            }
        }

        return AccountSnapshot(
            account: account,
            status: .ok,
            planBadge: planBadge,
            email: account.subtitle,
            primaryWindow: primary,
            secondaryWindow: secondary,
            extraWindows: [],
            footerNote: notes.isEmpty ? nil : notes.joined(separator: " · "),
            fetchedAt: Date(),
            stale: false
        )
    }

    private static func formatPlanType(_ raw: String?) -> String? {
        guard let raw, !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "promax": return "Pro Max"
        case "pro": return "Pro"
        case "plus": return "Plus"
        case "team": return "Team"
        case "enterprise": return "Enterprise"
        default: return raw.capitalized
        }
    }

    private static func resolveCodexBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            (home as NSString).appendingPathComponent(".local/bin/codex"),
            "/opt/homebrew/bin/codex",
            "/usr/local/bin/codex",
            "/usr/bin/codex"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = String(dir) + "/codex"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }

    // Minimal fd_set helpers for POSIX select()
    private static func fdZero(_ set: inout fd_set) {
        set.fds_bits = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
                        0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    }

    private static func fdSet(_ fd: Int32, _ set: inout fd_set) {
        let intOffset = Int(fd / 32)
        let bitOffset = Int(fd % 32)
        let mask: Int32 = 1 << bitOffset
        withUnsafeMutablePointer(to: &set.fds_bits) { ptr in
            ptr.withMemoryRebound(to: Int32.self, capacity: 32) { bits in
                if intOffset >= 0 && intOffset < 32 {
                    bits[intOffset] |= mask
                }
            }
        }
    }
}
