import Foundation

public enum AntigravityAdapter {
    public static func fetch(account: AccountConfig) async -> AccountSnapshot {
        // Primary path: run official `agy --print /usage` CLI directly (standalone, zero T3 dependency)
        if let agyBin = resolveAgyBinary() {
            let cliResult = await runAgyUsageCLI(agyBin: agyBin, account: account)
            if cliResult.status.isHealthy {
                return cliResult
            }
            // If CLI explicitly reported not signed in, return that directly unless custom oauth_creds.json exists
            if account.configPath?.hasSuffix(".json") != true {
                return cliResult
            }
        }

        // Fallback: optional custom oauth_creds.json path if configured
        return AccountSnapshot(
            account: account,
            status: .needsAuth("Install `agy` and run `agy` in Terminal to sign in"),
            email: account.subtitle
        )
    }

    private static func runAgyUsageCLI(agyBin: String, account: AccountConfig) async -> AccountSnapshot {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: agyBin)
                proc.arguments = ["--print", "/usage"]

                // Strip harness/T3 overrides so `agy` always reads the user's standalone macOS login
                var env = ProcessInfo.processInfo.environment
                for key in [
                    "AGY_CLI_FORCE_FILE_TOKEN_STORAGE",
                    "AGY_ACP_FORCE_FILE_STORAGE",
                    "ANTIGRAVITY_APP_DATA_DIR",
                    "GEMINI_HOME",
                    "ANTIGRAVITY_LS_ADDRESS",
                    "ANTIGRAVITY_CSRF_TOKEN",
                    "ANTIGRAVITY_AGENT",
                    "ANTIGRAVITY_CONVERSATION_ID"
                ] {
                    env.removeValue(forKey: key)
                }
                proc.environment = env

                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: AccountSnapshot(
                        account: account,
                        status: .error("Failed to launch agy: \(error.localizedDescription)")
                    ))
                    return
                }

                // Guard with 15s timeout
                let timeoutItem = DispatchWorkItem {
                    if proc.isRunning { proc.terminate() }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeoutItem)

                let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                proc.waitUntilExit()
                timeoutItem.cancel()

                let stdout = String(data: outData, encoding: .utf8) ?? ""
                let stderr = String(data: errData, encoding: .utf8) ?? ""
                let combined = stdout + "\n" + stderr

                if combined.localizedCaseInsensitiveContains("please sign in") || combined.localizedCaseInsensitiveContains("not signed in") {
                    continuation.resume(returning: AccountSnapshot(
                        account: account,
                        status: .needsAuth("Run `agy` in Terminal to sign in")
                    ))
                    return
                }

                if let parsed = parseUsageOutput(stdout, account: account) {
                    continuation.resume(returning: parsed)
                } else {
                    let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(returning: AccountSnapshot(
                        account: account,
                        status: .error(msg.isEmpty ? "Could not parse Antigravity usage output" : String(msg.prefix(120)))
                    ))
                }
            }
        }
    }

    public static func parseUsageOutput(_ output: String, account: AccountConfig) -> AccountSnapshot? {
        // Expected format from `agy --print /usage`:
        // Quota:
        // Gemini Models          Weekly Limit Remaining     95%   2026-12-02 00:34 PST
        // Gemini Models          Five Hour Limit Remaining  96%   2026-11-25 17:49 PST
        // Claude and GPT models  Weekly Limit Remaining     100%  1969-12-31 16:00 PST
        // Claude and GPT models  Five Hour Limit Remaining  100%  1969-12-31 16:00 PST
        struct Row {
            let group: String
            let isFiveHour: Bool
            let isWeekly: Bool
            let remainingPercent: Double
            let resetsAt: Date?
        }

        let regex = try? NSRegularExpression(
            pattern: #"^(.+?)\s+(Weekly|Five Hour)\s+Limit\s+Remaining\s+(\d+(?:\.\d+)?)%\s*(.*)$"#,
            options: [.caseInsensitive]
        )

        var rows: [Row] = []
        for rawLine in output.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty,
                  let regex,
                  let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
                  match.numberOfRanges >= 5,
                  let r1 = Range(match.range(at: 1), in: line),
                  let r2 = Range(match.range(at: 2), in: line),
                  let r3 = Range(match.range(at: 3), in: line),
                  let r4 = Range(match.range(at: 4), in: line),
                  let remaining = Double(line[r3]) else {
                continue
            }

            let group = line[r1].trimmingCharacters(in: .whitespaces)
            let windowKind = line[r2].lowercased()
            let dateStr = line[r4].trimmingCharacters(in: .whitespaces)
            let resetDate = parseAgyResetDate(dateStr)

            rows.append(Row(
                group: group,
                isFiveHour: windowKind.contains("five"),
                isWeekly: windowKind.contains("weekly"),
                remainingPercent: max(0, min(100, remaining)),
                resetsAt: resetDate
            ))
        }

        guard !rows.isEmpty else { return nil }

        // Prefer Gemini Models as primary/secondary windows; surface Claude & GPT models as compact extra badges
        let geminiRows = rows.filter { $0.group.localizedCaseInsensitiveContains("gemini") }
        let otherRows = rows.filter { !$0.group.localizedCaseInsensitiveContains("gemini") }
        let mainRows = geminiRows.isEmpty ? rows : geminiRows

        let fiveHour = mainRows.first(where: \.isFiveHour)
        let weekly = mainRows.first(where: \.isWeekly)

        let primary: QuotaWindow? = fiveHour.map {
            QuotaWindow(id: "5h", label: "5h", usedPercent: 100.0 - $0.remainingPercent, resetsAt: $0.resetsAt)
        }
        let secondary: QuotaWindow? = weekly.map {
            QuotaWindow(id: "7d", label: "7d", usedPercent: 100.0 - $0.remainingPercent, resetsAt: $0.resetsAt)
        }

        var extras: [QuotaWindow] = []
        if let other5h = otherRows.first(where: \.isFiveHour) {
            extras.append(QuotaWindow(
                id: "other_5h",
                label: "Claude/GPT 5h",
                usedPercent: 100.0 - other5h.remainingPercent,
                resetsAt: other5h.resetsAt
            ))
        }
        if let other7d = otherRows.first(where: \.isWeekly) {
            extras.append(QuotaWindow(
                id: "other_7d",
                label: "Claude/GPT 7d",
                usedPercent: 100.0 - other7d.remainingPercent,
                resetsAt: other7d.resetsAt
            ))
        }

        return AccountSnapshot(
            account: account,
            status: .ok,
            planBadge: "AI Ultra",
            email: account.subtitle,
            primaryWindow: primary ?? secondary,
            secondaryWindow: (primary != nil) ? secondary : nil,
            extraWindows: extras,
            fetchedAt: Date(),
            stale: false
        )
    }

    private static func parseAgyResetDate(_ raw: String) -> Date? {
        guard !raw.isEmpty else { return nil }
        let formats = [
            "yyyy-MM-dd HH:mm zzz",
            "yyyy-MM-dd HH:mm:ss zzz",
            "yyyy-MM-dd HH:mm"
        ]
        for fmt in formats {
            let df = DateFormatter()
            df.locale = Locale(identifier: "en_US_POSIX")
            df.dateFormat = fmt
            if let date = df.date(from: raw) {
                // Epoch 0 (e.g. 1969-12-31 16:00 PST) means no active countdown window yet
                if date.timeIntervalSince1970 < 946_684_800 { return nil }
                return date
            }
        }
        return nil
    }

    private static func resolveAgyBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let candidates = [
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            (home as NSString).appendingPathComponent(".local/bin/agy"),
            "/usr/bin/agy"
        ]
        for path in candidates where FileManager.default.isExecutableFile(atPath: path) {
            return path
        }
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = String(dir) + "/agy"
                if FileManager.default.isExecutableFile(atPath: candidate) {
                    return candidate
                }
            }
        }
        return nil
    }
}
