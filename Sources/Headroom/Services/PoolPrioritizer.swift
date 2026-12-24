import Foundation

/// Points a local CLIProxyAPI pool at the Claude account whose weekly limit resets soonest, so allowance
/// that is about to expire gets used first.
///
/// CLIProxyAPI sends each new session to the available credential with the highest `priority` in its auth
/// file, falls back to the next tier when that one is cooling down, and reloads changed files while running.
/// Sessions it has already bound to a credential stay there.
struct PoolPrioritizer {
    struct Login: Equatable {
        var file: URL
        var email: String
        var priority: Int?
    }

    struct Entry: Equatable {
        var login: Login
        var label: String
        var priority: Int
    }

    struct Plan: Equatable {
        /// Highest priority first.
        var entries: [Entry]
        /// Emails set aside because they are nearly out of allowance.
        var held: Set<String>
        /// Earliest upcoming weekly reset, when the order needs another look.
        var nextReset: Date?

        var summary: String { entries.map(\.label).joined(separator: " → ") }
    }

    static let checkInterval: TimeInterval = 15 * 60
    static let defaultDirectory = URL(fileURLWithPath: KeychainHelper.expandTilde("~/.cli-proxy-api"))

    // An account is set aside below `hold` and returns above `release`; the gap stops it flapping.
    // The weekly bar is lower because spending expiring weekly allowance is the whole point.
    private static let fiveHour = (hold: 10.0, release: 20.0)
    private static let weekly = (hold: 3.0, release: 5.0)
    private static let heldPriority = 1
    private static let unknownPriority = 2

    var directory: URL = defaultDirectory

    // MARK: Planning

    /// Returns nil when there is nothing to order: fewer than two logins, or no usage data at all.
    static func plan(logins: [Login], snapshots: [AccountSnapshot], held: Set<String>, now: Date = Date()) -> Plan? {
        guard logins.count > 1 else { return nil }

        var usage: [String: AccountSnapshot] = [:]
        for snap in snapshots where snap.account.provider == .claude && hasUsage(snap) {
            if let email = snap.email?.lowercased() { usage[email] = snap }
        }

        var ranked: [(login: Login, label: String, reset: Date)] = []
        var unknown: [Login] = []
        var setAside: [(login: Login, label: String)] = []
        var nowHeld: Set<String> = []
        var nextReset: Date?

        for login in logins {
            guard let snap = usage[login.email] else {
                unknown.append(login)
                continue
            }
            // No upcoming reset means the week hasn't started, so the account has the longest to go.
            let upcoming = snap.secondaryWindow?.resetsAt.flatMap { $0 > now ? $0 : nil }
            if let upcoming { nextReset = min(nextReset ?? upcoming, upcoming) }

            let wasHeld = held.contains(login.email)
            if isLow(snap.primaryWindow, fiveHour, wasHeld, now) || isLow(snap.secondaryWindow, weekly, wasHeld, now) {
                nowHeld.insert(login.email)
                setAside.append((login, snap.account.label))
            } else {
                ranked.append((login, snap.account.label, upcoming ?? now.addingTimeInterval(7 * 86400)))
            }
        }
        guard !(ranked.isEmpty && setAside.isEmpty) else { return nil }

        // Compare in 10-minute steps so jitter in reported times can't reorder accounts.
        func step(_ date: Date) -> Int { Int((date.timeIntervalSince1970 / 600).rounded()) }
        ranked.sort { (step($0.reset), $0.login.email) < (step($1.reset), $1.login.email) }

        var entries = ranked.enumerated().map { index, item in
            Entry(login: item.login, label: item.label, priority: unknownPriority + ranked.count - index)
        }
        entries += unknown.map { Entry(login: $0, label: $0.email, priority: unknownPriority) }
        entries += setAside.map { Entry(login: $0.login, label: $0.label, priority: heldPriority) }
        return Plan(entries: entries, held: nowHeld, nextReset: nextReset)
    }

    private static func hasUsage(_ snap: AccountSnapshot) -> Bool {
        switch snap.status {
        case .ok: return true
        case .rateLimited: return snap.primaryWindow != nil || snap.secondaryWindow != nil
        case .loading, .needsAuth, .error: return false
        }
    }

    private static func isLow(_ window: QuotaWindow?, _ limit: (hold: Double, release: Double), _ wasHeld: Bool, _ now: Date) -> Bool {
        guard let window else { return false }
        if let reset = window.resetsAt, reset <= now { return false }
        return window.remainingPercent < (wasHeld ? limit.release : limit.hold)
    }

    // MARK: Pool files

    /// Enabled Claude logins in the pool, in a stable order.
    func logins() -> [Login] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { file in
                guard let data = try? Data(contentsOf: file),
                      let json = Self.object(data),
                      json["type"] as? String == "claude",
                      json["disabled"] as? Bool != true,
                      let email = json["email"] as? String, !email.isEmpty else { return nil }
                return Login(file: file, email: email.lowercased(), priority: json["priority"] as? Int)
            }
    }

    /// Writes only the logins whose priority differs. Returns how many changed.
    @discardableResult
    func apply(_ plan: Plan) throws -> Int {
        var changed = 0
        for entry in plan.entries where entry.login.priority != entry.priority {
            if try setPriority(entry.priority, in: entry.login.file) { changed += 1 }
        }
        return changed
    }

    /// Returns the pool to even rotation.
    func clear() throws {
        for login in logins() where login.priority != nil {
            try setPriority(nil, in: login.file)
        }
    }

    @discardableResult
    private func setPriority(_ priority: Int?, in file: URL) throws -> Bool {
        let fm = FileManager.default
        for _ in 0..<3 {
            let original = try Data(contentsOf: file)
            guard var json = Self.object(original) else { throw CocoaError(.fileReadCorruptFile) }
            if json["priority"] as? Int == priority { return false }
            json["priority"] = priority
            let updated = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])

            // Not a .json name, so the pool never mistakes the temporary copy for another login.
            let temp = directory.appendingPathComponent(".headroom-\(UUID().uuidString).tmp")
            guard fm.createFile(atPath: temp.path, contents: updated, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            // The pool saves these files too. Never replace a version we haven't seen.
            if try Data(contentsOf: file) == original, rename(temp.path, file.path) == 0 { return true }
            try? fm.removeItem(at: temp)
        }
        throw CocoaError(.fileWriteUnknown)
    }

    private static func object(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }
}
