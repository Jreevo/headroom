import Foundation
import XCTest
@testable import Headroom

/// Uses a stand-in `claude` script and temp profiles; never touches real logins.
final class ClaudeLoginRenewerTests: XCTestCase {
    private var dir: URL!
    private var credentials: URL { dir.appendingPathComponent(".credentials.json") }
    private var launches: URL { dir.appendingPathComponent("launches") }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: dir)
    }

    private func json(expiresIn seconds: TimeInterval) -> String {
        let ms = Int((Date().timeIntervalSince1970 + seconds) * 1000)
        return #"{"claudeAiOauth":{"accessToken":"t","refreshToken":"r","expiresAt":\#(ms)}}"#
    }

    private func renewer(script: String, timeout: TimeInterval = 10) throws -> ClaudeLoginRenewer {
        let bin = dir.appendingPathComponent("claude")
        try "#!/bin/sh\necho \"$$\" >> \"$CLAUDE_CONFIG_DIR/launches\"\n\(script)\n"
            .write(to: bin, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        let path = bin.path
        return ClaudeLoginRenewer(binary: { path }, timeout: timeout, settleDelay: 0)
    }

    private func isFresh() -> @Sendable () -> Bool {
        let path = dir.path
        return { ClaudeAdapter.inspectLocalProfile(configDir: path).hasActiveToken }
    }

    private func launchPIDs() throws -> [Int32] {
        try String(contentsOf: launches, encoding: .utf8).split(separator: "\n").compactMap { Int32($0) }
    }

    func testRenewsLapsedLoginAndStopsTheCLIEarly() async throws {
        try json(expiresIn: -60).write(to: credentials, atomically: true, encoding: .utf8)
        let renewer = try renewer(script: """
        echo '\(json(expiresIn: 3600))' > "$CLAUDE_CONFIG_DIR/.credentials.json"
        exec sleep 60
        """)
        let start = Date()
        let fresh = isFresh()
        let path = dir.path
        // Overlapping refreshes must share one launch: refresh tokens are single use.
        async let first = renewer.renew(configDir: path, isFresh: fresh)
        async let second = renewer.renew(configDir: path, isFresh: fresh)
        let results = await [first, second]

        XCTAssertEqual(results, [true, true])
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
        let pids = try launchPIDs()
        XCTAssertEqual(pids.count, 1)
        XCTAssertEqual(kill(pids[0], 0), -1, "stand-in CLI should have been stopped")
    }

    func testFailedRenewalReportsLapsedLoginAndBacksOff() async throws {
        try json(expiresIn: -60).write(to: credentials, atomically: true, encoding: .utf8)
        let renewer = try renewer(script: "exit 1")
        let account = AccountConfig(id: "claude:t", provider: .claude, label: "T", configPath: dir.path)

        for _ in 0..<2 {
            let snapshot = await ClaudeAdapter.fetch(account: account, renewer: renewer)
            guard case let .needsAuth(message) = snapshot.status else {
                return XCTFail("expected needsAuth, got \(snapshot.status)")
            }
            XCTAssertEqual(message, ClaudeAdapter.expiredMessage(configPath: dir.path))
        }
        XCTAssertEqual(try launchPIDs().count, 1)
    }

    func testGivesUpAtTimeout() async throws {
        try json(expiresIn: -60).write(to: credentials, atomically: true, encoding: .utf8)
        let renewer = try renewer(script: "exec sleep 60", timeout: 1)
        let start = Date()
        let renewed = await renewer.renew(configDir: dir.path, isFresh: isFresh())
        XCTAssertFalse(renewed)
        XCTAssertLessThan(Date().timeIntervalSince(start), 8)
    }

    func testEnvironmentIsolatesTheProfile() {
        let base = ["HOME": "/h", "ANTHROPIC_BASE_URL": "http://proxy", "ANTHROPIC_AUTH_TOKEN": "x", "CLAUDE_CONFIG_DIR": "/other"]
        let named = ClaudeLoginRenewer.environment(configDir: "/h/.claude-work", base: base)
        XCTAssertEqual(named["CLAUDE_CONFIG_DIR"], "/h/.claude-work")
        XCTAssertEqual(named["HOME"], "/h")
        XCTAssertNil(named["ANTHROPIC_BASE_URL"])
        XCTAssertNil(named["ANTHROPIC_AUTH_TOKEN"])

        // Naming ~/.claude explicitly would point Claude Code at a different Keychain item.
        let standard = ClaudeLoginRenewer.environment(configDir: KeychainHelper.expandTilde("~/.claude"), base: base)
        XCTAssertNil(standard["CLAUDE_CONFIG_DIR"])
    }

    func testExpiredMessageCommand() {
        XCTAssertTrue(ClaudeAdapter.expiredMessage(configPath: "~/.claude").contains("run `claude`"))
        XCTAssertTrue(ClaudeAdapter.expiredMessage(configPath: "~/.claude-vp").contains("`CLAUDE_CONFIG_DIR=~/.claude-vp claude`"))
    }
}
