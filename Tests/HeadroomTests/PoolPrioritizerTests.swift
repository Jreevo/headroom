import Foundation
import XCTest
@testable import Headroom

final class PoolPrioritizerTests: XCTestCase {
    private var dir: URL!
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("headroom-pool-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: dir)
    }

    private func login(_ name: String) -> PoolPrioritizer.Login {
        .init(file: dir.appendingPathComponent("claude-\(name).json"), email: "\(name)@x.com", priority: nil)
    }

    private func snap(
        _ name: String, resetsIn hours: Double?, weeklyLeft: Double = 80, fiveHourLeft: Double = 80,
        status: AccountStatus = .ok
    ) -> AccountSnapshot {
        AccountSnapshot(
            account: AccountConfig(id: "claude:\(name)", provider: .claude, label: name),
            status: status,
            email: "\(name.uppercased())@x.com",
            primaryWindow: QuotaWindow(id: "5h", label: "5h", usedPercent: 100 - fiveHourLeft, resetsAt: now.addingTimeInterval(3600)),
            secondaryWindow: QuotaWindow(id: "7d", label: "7d", usedPercent: 100 - weeklyLeft, resetsAt: hours.map { now.addingTimeInterval($0 * 3600) })
        )
    }

    private func plan(_ snaps: [AccountSnapshot], held: Set<String> = []) -> PoolPrioritizer.Plan? {
        PoolPrioritizer.plan(logins: ["a", "b", "c"].map(login), snapshots: snaps, held: held, now: now)
    }

    func testSoonestResetGoesFirst() throws {
        let plan = try XCTUnwrap(plan([snap("a", resetsIn: 71), snap("b", resetsIn: 14), snap("c", resetsIn: 12)]))
        XCTAssertEqual(plan.summary, "c → b → a")
        XCTAssertEqual(plan.entries.map(\.priority), [5, 4, 3])
        XCTAssertEqual(plan.nextReset, now.addingTimeInterval(12 * 3600))
    }

    func testJustResetAccountGoesLast() throws {
        // Reported reset is either missing or already past until the account is used again.
        XCTAssertEqual(plan([snap("a", resetsIn: 71), snap("b", resetsIn: 14), snap("c", resetsIn: nil)])?.summary, "b → a → c")
        XCTAssertEqual(plan([snap("a", resetsIn: 71), snap("b", resetsIn: 14), snap("c", resetsIn: -0.1)])?.summary, "b → a → c")
    }

    func testNearlyEmptyAccountIsSetAsideUntilItRecovers() throws {
        func order(fiveHourLeft: Double, held: Set<String>) -> PoolPrioritizer.Plan? {
            plan([snap("a", resetsIn: 71), snap("b", resetsIn: 14), snap("c", resetsIn: 12, fiveHourLeft: fiveHourLeft)], held: held)
        }
        let low = try XCTUnwrap(order(fiveHourLeft: 9, held: []))
        XCTAssertEqual(low.summary, "b → a → c")
        XCTAssertEqual(low.held, ["c@x.com"])
        // Between the two thresholds, each state holds.
        XCTAssertEqual(order(fiveHourLeft: 15, held: low.held)?.summary, "b → a → c")
        XCTAssertEqual(order(fiveHourLeft: 15, held: [])?.summary, "c → b → a")
        XCTAssertEqual(order(fiveHourLeft: 21, held: low.held)?.summary, "c → b → a")
    }

    func testExpiringWeeklyAllowanceIsUsedAlmostToTheEnd() {
        let others = [snap("a", resetsIn: 71), snap("b", resetsIn: 14)]
        XCTAssertEqual(plan(others + [snap("c", resetsIn: 12, weeklyLeft: 4)])?.summary, "c → b → a")
        XCTAssertEqual(plan(others + [snap("c", resetsIn: 12, weeklyLeft: 2)])?.summary, "b → a → c")
    }

    func testUnreadableAccountSitsBetweenRankedAndSetAside() throws {
        let plan = try XCTUnwrap(plan([
            snap("a", resetsIn: 71, fiveHourLeft: 1), snap("b", resetsIn: 14), snap("c", resetsIn: 12, status: .needsAuth("x"))
        ]))
        XCTAssertEqual(plan.entries.map(\.login.email), ["b@x.com", "c@x.com", "a@x.com"])
        XCTAssertEqual(plan.entries.map(\.priority), [3, 2, 1])
    }

    func testNoUsageDataLeavesThePoolAlone() {
        XCTAssertNil(plan([]))
        XCTAssertNil(plan([snap("a", resetsIn: 1, status: .error("offline"))]))
    }

    func testApplyWritesOnlyChangesAndClearUndoesThem() throws {
        let pool = PoolPrioritizer(directory: dir)
        for name in ["a", "b", "c"] {
            let body = #"{"type":"claude","email":"\#(name)@x.com","access_token":"tok/\#(name)","is_setup_token":true,"disabled":false,"claude_device_ids":["d"]}"#
            XCTAssertTrue(FileManager.default.createFile(atPath: login(name).file.path, contents: Data(body.utf8), attributes: [.posixPermissions: 0o600]))
        }
        try #"{"type":"codex","email":"a@x.com"}"#.write(to: dir.appendingPathComponent("codex-a.json"), atomically: true, encoding: .utf8)
        try #"{"type":"claude","email":"d@x.com","disabled":true}"#.write(to: dir.appendingPathComponent("claude-d.json"), atomically: true, encoding: .utf8)
        let before = try JSONSerialization.jsonObject(with: Data(contentsOf: login("a").file)) as? NSDictionary

        let snaps = [snap("a", resetsIn: 71), snap("b", resetsIn: 14), snap("c", resetsIn: 12)]
        func replan() throws -> PoolPrioritizer.Plan {
            try XCTUnwrap(PoolPrioritizer.plan(logins: pool.logins(), snapshots: snaps, held: [], now: now))
        }
        XCTAssertEqual(try pool.apply(replan()), 3)
        XCTAssertEqual(pool.logins().map(\.priority), [3, 4, 5])
        XCTAssertEqual(try pool.apply(replan()), 0, "an unchanged order must not touch the files")

        let mode = try FileManager.default.attributesOfItem(atPath: login("a").file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).count, 5, "no temporary files left behind")

        try pool.clear()
        let after = try JSONSerialization.jsonObject(with: Data(contentsOf: login("a").file)) as? NSDictionary
        XCTAssertEqual(after, before)
    }

    func testConfigWithoutTheSettingStillLoads() throws {
        let saved = #"{"accounts":[],"refreshIntervalSeconds":180,"menuBarMode":"compactSummary","metricMode":"remaining","weightedPooling":true}"#
        XCTAssertNil(try JSONDecoder().decode(AppConfig.self, from: Data(saved.utf8)).prioritizePoolByReset)
    }

    func testDefaultProfileEmailIsReadFromBesideTheProfile() throws {
        let profile = dir.appendingPathComponent(".claude")
        try FileManager.default.createDirectory(at: profile, withIntermediateDirectories: true)
        try "{}".write(to: profile.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        try #"{"oauthAccount":{"emailAddress":"me@x.com"}}"#
            .write(to: dir.appendingPathComponent(".claude.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(ClaudeAdapter.readProfileEmail(configDir: profile.path, home: dir.path), "me@x.com")
    }
}
