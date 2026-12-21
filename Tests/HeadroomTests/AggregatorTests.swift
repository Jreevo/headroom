import Foundation
import XCTest
@testable import Headroom

final class AggregatorTests: XCTestCase {
    func testClaudeKeychainHashMatchesStandardFormat() {
        let hash = KeychainHelper.sha256Prefix8("/Users/example/.claude-work")
        XCTAssertEqual(hash, "dd1118a7")
        let personalHash = KeychainHelper.sha256Prefix8("/Users/example/.claude-personal")
        XCTAssertEqual(personalHash, "5034c31c")
    }

    func testWeightedCombinedPoolAndBestAccountSelection() {
        let work = AccountConfig(id: "claude:work", provider: .claude, label: "Work", weight: 5)
        let team = AccountConfig(id: "claude:team", provider: .claude, label: "Team", weight: 20)
        let personal = AccountConfig(id: "claude:personal", provider: .claude, label: "Personal", weight: 5)

        let snaps: [AccountSnapshot] = [
            AccountSnapshot(
                account: work,
                status: .ok,
                primaryWindow: QuotaWindow(id: "5h", label: "5h", usedPercent: 20),
                secondaryWindow: QuotaWindow(id: "7d", label: "7d", usedPercent: 90) // effective = 10%
            ),
            AccountSnapshot(
                account: team,
                status: .ok,
                primaryWindow: QuotaWindow(id: "5h", label: "5h", usedPercent: 50),
                secondaryWindow: QuotaWindow(id: "7d", label: "7d", usedPercent: 30) // effective = 50%
            ),
            AccountSnapshot(
                account: personal,
                status: .ok,
                primaryWindow: QuotaWindow(id: "5h", label: "5h", usedPercent: 10),
                secondaryWindow: QuotaWindow(id: "7d", label: "7d", usedPercent: 15) // effective = 85%
            )
        ]

        let summary = UsageAggregator.summarizeGroup(provider: .claude, snapshots: snaps, weightedPooling: true)
        XCTAssertEqual(summary.bestAccountId, "claude:personal")
        XCTAssertEqual(summary.reportingCount, 3)
        // Weighted primary remaining: (80*5 + 50*20 + 90*5) / 30 = 1850 / 30 = 61.6667
        XCTAssertEqual(summary.combinedPrimaryRemaining ?? 0, 1850.0 / 30.0, accuracy: 0.01)
        // Weighted effective remaining: (10*5 + 50*20 + 85*5) / 30 = 1475 / 30 = 49.1667
        XCTAssertEqual(summary.combinedEffectiveRemaining ?? 0, 1475.0 / 30.0, accuracy: 0.01)
        XCTAssertEqual(summary.totalPoolUnits, 30.0, accuracy: 0.01)
        XCTAssertEqual(summary.availablePoolUnits, 14.75, accuracy: 0.01)
    }

    func testEqualWeightPooling() {
        let a = AccountConfig(id: "a", provider: .claude, label: "A", weight: 20)
        let b = AccountConfig(id: "b", provider: .claude, label: "B", weight: 1)

        let snaps = [
            AccountSnapshot(account: a, status: .ok, primaryWindow: QuotaWindow(id: "5h", label: "5h", usedPercent: 0)),
            AccountSnapshot(account: b, status: .ok, primaryWindow: QuotaWindow(id: "5h", label: "5h", usedPercent: 100))
        ]

        let summary = UsageAggregator.summarizeGroup(provider: .claude, snapshots: snaps, weightedPooling: false)
        XCTAssertEqual(summary.combinedPrimaryRemaining ?? 0, 50.0, accuracy: 0.01)
        XCTAssertEqual(summary.availablePoolUnits, 1.0, accuracy: 0.01)
        XCTAssertEqual(summary.totalPoolUnits, 2.0, accuracy: 0.01)
    }

    func testRelativeResetFormatting() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        XCTAssertEqual(TimeFormatting.relativeReset(now.addingTimeInterval(3 * 3600 + 15 * 60), now: now), "3h 15m")
        XCTAssertEqual(TimeFormatting.relativeReset(now.addingTimeInterval(2 * 86400 + 4 * 3600), now: now), "2d 4h")
        XCTAssertEqual(TimeFormatting.relativeReset(now.addingTimeInterval(90), now: now), "1m")
    }

    func testAntigravityCLIUsageParsing() {
        let sample = """
        Quota:
        Gemini Models          Weekly Limit Remaining     95%   2026-12-02 00:34 PST
        Gemini Models          Five Hour Limit Remaining  96%   2026-11-25 17:49 PST
        Claude and GPT models  Weekly Limit Remaining     100%  1969-12-31 16:00 PST
        Claude and GPT models  Five Hour Limit Remaining  100%  1969-12-31 16:00 PST
        """
        let acct = AccountConfig(id: "antigravity:default", provider: .antigravity, label: "Antigravity")
        let snap = AntigravityAdapter.parseUsageOutput(sample, account: acct)
        XCTAssertNotNil(snap)
        XCTAssertEqual(snap?.primaryWindow?.label, "5h")
        XCTAssertEqual(snap?.primaryWindow?.remainingPercent ?? 0, 96.0, accuracy: 0.01)
        XCTAssertNotNil(snap?.primaryWindow?.resetsAt)
        XCTAssertEqual(snap?.secondaryWindow?.label, "7d")
        XCTAssertEqual(snap?.secondaryWindow?.remainingPercent ?? 0, 95.0, accuracy: 0.01)
        XCTAssertEqual(snap?.extraWindows.count, 2)
        XCTAssertNil(snap?.extraWindows.first?.resetsAt) // 1969 epoch-zero ignored
    }

    func testModelLimitsArePooledAcrossAccounts() {
        let a = AccountConfig(id: "claude:a", provider: .claude, label: "A", weight: 20)
        let b = AccountConfig(id: "claude:b", provider: .claude, label: "B", weight: 20)
        let soon = Date().addingTimeInterval(3600)
        let later = Date().addingTimeInterval(7200)
        let snaps = [
            AccountSnapshot(
                account: a, status: .ok,
                secondaryWindow: QuotaWindow(id: "7d", label: "7d", usedPercent: 50),
                extraWindows: [QuotaWindow(id: "7d_fable", label: "Fable", usedPercent: 100, resetsAt: later, showsAsMeter: true)]
            ),
            AccountSnapshot(
                account: b, status: .ok,
                secondaryWindow: QuotaWindow(id: "7d", label: "7d", usedPercent: 50),
                extraWindows: [
                    QuotaWindow(id: "7d_fable", label: "Fable", usedPercent: 60, resetsAt: soon, showsAsMeter: true),
                    QuotaWindow(id: "chip", label: "Chip", usedPercent: 10)
                ]
            )
        ]
        let summary = UsageAggregator.summarizeGroup(provider: .claude, snapshots: snaps, weightedPooling: true)
        XCTAssertEqual(summary.combinedMeterWindows.count, 1)
        let fable = summary.combinedMeterWindows[0]
        XCTAssertEqual(fable.label, "Fable")
        XCTAssertEqual(fable.remainingPercent, 20, accuracy: 0.01)
        XCTAssertEqual(fable.resetsAt, soon)
        XCTAssertEqual(snaps[1].meterExtraWindows.count, 1)
        XCTAssertEqual(snaps[1].chipExtraWindows.map(\.id), ["chip"])
    }

    func testCombinedResetsTrackEachWindowSeparately() {
        let now = Date()
        func snap(_ id: String, primary: QuotaWindow?, weekUsed: Double, weekReset: TimeInterval) -> AccountSnapshot {
            AccountSnapshot(
                account: AccountConfig(id: id, provider: .claude, label: id),
                status: .ok,
                primaryWindow: primary,
                secondaryWindow: QuotaWindow(id: "7d", label: "7d", usedPercent: weekUsed, resetsAt: now.addingTimeInterval(weekReset))
            )
        }
        let fiveHour = QuotaWindow(id: "5h", label: "5h", usedPercent: 10, resetsAt: now.addingTimeInterval(9000))
        let summary = UsageAggregator.summarizeGroup(provider: .claude, snapshots: [
            snap("a", primary: fiveHour, weekUsed: 40, weekReset: 300_000),
            snap("b", primary: fiveHour, weekUsed: 20, weekReset: 200_000),
            snap("unused", primary: fiveHour, weekUsed: 0, weekReset: 100_000),
            // Weekly-only account resetting before the 5h window must not affect the 5h countdown.
            snap("weekly-only", primary: nil, weekUsed: 50, weekReset: 5000)
        ], weightedPooling: true)
        XCTAssertEqual(summary.soonestPrimaryReset, now.addingTimeInterval(9000))
        XCTAssertEqual(summary.soonestSecondaryReset, now.addingTimeInterval(5000))

        let withoutWeeklyOnly = UsageAggregator.summarizeGroup(
            provider: .claude, snapshots: summary.snapshots.filter { $0.id != "weekly-only" }, weightedPooling: true)
        XCTAssertEqual(withoutWeeklyOnly.soonestSecondaryReset, now.addingTimeInterval(200_000))
    }
}
