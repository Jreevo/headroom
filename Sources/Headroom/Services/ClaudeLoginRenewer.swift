import Foundation

/// Renews lapsed Claude logins by briefly running the profile's own Claude Code CLI.
///
/// Access tokens last about 8 hours and only Claude Code renews them, so a profile nobody has opened
/// for a while (e.g. when daily work goes through a proxy with separate credentials) lapses even though
/// its refresh token is still good. Refresh tokens rotate on use, so Headroom leaves the exchange and the
/// Keychain write to Claude Code rather than risk signing the profile out.
actor ClaudeLoginRenewer {
    static let shared = ClaudeLoginRenewer()

    private let binary: @Sendable () -> String?
    private let timeout: TimeInterval
    private let settleDelay: TimeInterval
    private let retryDelay: TimeInterval
    private var inFlight: [String: Task<Bool, Never>] = [:]
    private var retryAfter: [String: Date] = [:]

    init(
        binary: @escaping @Sendable () -> String? = { ClaudeLoginRenewer.resolveClaudeBinary() },
        timeout: TimeInterval = 30,
        settleDelay: TimeInterval = 1,
        retryDelay: TimeInterval = 600
    ) {
        self.binary = binary
        self.timeout = timeout
        self.settleDelay = settleDelay
        self.retryDelay = retryDelay
    }

    /// Returns true once `isFresh` reports a renewed login. After a failure, waits `retryDelay` before
    /// launching the CLI for that profile again.
    func renew(configDir: String, isFresh: @escaping @Sendable () -> Bool) async -> Bool {
        if let running = inFlight[configDir] { return await running.value }
        if let until = retryAfter[configDir], until > Date() { return false }
        guard let claudeBin = binary() else { return false }

        let timeout = timeout
        let settleDelay = settleDelay
        let task = Task {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .utility).async {
                    continuation.resume(returning: Self.run(
                        claudeBin: claudeBin,
                        configDir: configDir,
                        timeout: timeout,
                        settleDelay: settleDelay,
                        isFresh: isFresh
                    ))
                }
            }
        }
        inFlight[configDir] = task
        let renewed = await task.value
        inFlight[configDir] = nil
        retryAfter[configDir] = renewed ? nil : Date().addingTimeInterval(retryDelay)
        return renewed
    }

    private static func run(
        claudeBin: String,
        configDir: String,
        timeout: TimeInterval,
        settleDelay: TimeInterval,
        isFresh: () -> Bool
    ) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: claudeBin)
        // `/usage` is answered locally without a model call, so it spends no quota. The other flags keep
        // the user's hooks, plugins and MCP servers from starting, and keep the run out of their history.
        proc.arguments = [
            "-p", "/usage", "--output-format", "json",
            "--setting-sources", "", "--strict-mcp-config", "--no-session-persistence"
        ]
        proc.environment = environment(configDir: configDir, base: ProcessInfo.processInfo.environment)
        // A stable directory of our own, so Claude never picks up a project's instructions.
        try? FileManager.default.createDirectory(at: AppConfig.configDirectoryURL, withIntermediateDirectories: true)
        proc.currentDirectoryURL = AppConfig.configDirectoryURL
        proc.standardInput = FileHandle.nullDevice
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice

        do {
            try proc.run()
        } catch {
            return false
        }

        // The login renews within seconds, but `/usage` then spends over a minute scanning local
        // transcripts, so stop it as soon as the new login is stored.
        let deadline = Date().addingTimeInterval(timeout)
        var renewed = false
        while !renewed, proc.isRunning, Date() < deadline {
            Thread.sleep(forTimeInterval: 0.5)
            renewed = isFresh()
        }
        if renewed { Thread.sleep(forTimeInterval: settleDelay) }

        if proc.isRunning {
            proc.terminate()
            let killAt = Date().addingTimeInterval(3)
            while proc.isRunning, Date() < killAt { Thread.sleep(forTimeInterval: 0.1) }
            if proc.isRunning { kill(proc.processIdentifier, SIGKILL) }
        }
        return renewed || isFresh()
    }

    /// Passes only the basics, so an inherited proxy URL or API key can't divert the CLI from the profile's login.
    static func environment(configDir: String, base: [String: String]) -> [String: String] {
        var env = base.filter { ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG"].contains($0.key) }
        env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        // Claude Code uses a different Keychain item whenever CLAUDE_CONFIG_DIR is set, even to ~/.claude.
        if !isDefaultConfigDir(configDir) {
            env["CLAUDE_CONFIG_DIR"] = configDir
        }
        return env
    }

    static func isDefaultConfigDir(_ path: String) -> Bool {
        func normalized(_ p: String) -> String {
            URL(fileURLWithPath: KeychainHelper.expandTilde(p)).standardizedFileURL.path
        }
        return normalized(path) == normalized("~/.claude")
    }

    static func resolveClaudeBinary() -> String? {
        ["~/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "~/.claude/local/claude"]
            .map(KeychainHelper.expandTilde)
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}
