import Foundation
import XCTest
@testable import Headroom

final class DeepSeekTests: XCTestCase {
    private let sampleResponse = Data(#"""
    {
      "is_available": true,
      "balance_infos": [
        {
          "currency": "USD",
          "total_balance": "471.22",
          "granted_balance": "0.00",
          "topped_up_balance": "471.22"
        }
      ]
    }
    """#.utf8)

    func testT3SecretFileNameMatchesT3Layout() {
        XCTAssertEqual(DeepSeekAdapter.base64URL("claudeAgent_deepseek"), "Y2xhdWRlQWdlbnRfZGVlcHNlZWs")
        XCTAssertEqual(DeepSeekAdapter.base64URL("ANTHROPIC_AUTH_TOKEN"), "QU5USFJPUElDX0FVVEhfVE9LRU4")
        XCTAssertEqual(
            DeepSeekAdapter.t3SecretFileName(),
            "provider-env-Y2xhdWRlQWdlbnRfZGVlcHNlZWs-QU5USFJPUElDX0FVVEhfVE9LRU4.bin"
        )
    }

    func testParseBalanceResponse() throws {
        let balance = try XCTUnwrap(DeepSeekAdapter.parseBalance(sampleResponse))
        XCTAssertEqual(balance.amount, 471.22, accuracy: 0.001)
        XCTAssertEqual(balance.currency, "USD")
        XCTAssertEqual(balance.granted, 0)
        XCTAssertEqual(balance.toppedUp, 471.22, accuracy: 0.001)
        XCTAssertTrue(balance.isAvailable)
        XCTAssertEqual(balance.formatted, "$471.22")
    }

    func testSnapshotWithoutAnchorHasNoMeterButCarriesBalance() {
        let account = AccountConfig(id: "deepseek:default", provider: .deepseek, label: "DeepSeek")
        let balance = BalanceInfo(amount: 471.22, currency: "USD", toppedUp: 471.22)
        let snapshot = DeepSeekAdapter.snapshot(account: account, balance: balance)

        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertNil(snapshot.primaryWindow)
        XCTAssertEqual(snapshot.balance?.formatted, "$471.22")
    }

    func testSnapshotWithAnchorComputesMeterPercent() throws {
        let account = AccountConfig(
            id: "deepseek:default",
            provider: .deepseek,
            label: "DeepSeek",
            balanceAnchor: 500
        )
        let balance = BalanceInfo(amount: 471.22, currency: "USD")
        let snapshot = DeepSeekAdapter.snapshot(account: account, balance: balance)

        let window = try XCTUnwrap(snapshot.primaryWindow)
        XCTAssertEqual(window.remainingPercent, 94.244, accuracy: 0.01)
        XCTAssertEqual(window.usedPercent, 5.756, accuracy: 0.01)
        XCTAssertEqual(window.detail, "$471.22")
    }

    func testAnchorAboveBalanceClampsToFull() throws {
        let account = AccountConfig(
            id: "deepseek:default",
            provider: .deepseek,
            label: "DeepSeek",
            balanceAnchor: 100
        )
        let snapshot = DeepSeekAdapter.snapshot(account: account, balance: BalanceInfo(amount: 250, currency: "USD"))
        XCTAssertEqual(try XCTUnwrap(snapshot.primaryWindow).remainingPercent, 100, accuracy: 0.001)
    }

    func testUnavailableBalanceAddsWarningNote() throws {
        let account = AccountConfig(id: "deepseek:default", provider: .deepseek, label: "DeepSeek")
        let snapshot = DeepSeekAdapter.snapshot(
            account: account,
            balance: BalanceInfo(amount: 0, currency: "USD", isAvailable: false)
        )
        XCTAssertEqual(snapshot.status, .ok)
        XCTAssertEqual(snapshot.balance?.amount, 0)
        XCTAssertNotNil(snapshot.footerNote)
    }

    func testCNYFormatting() {
        XCTAssertEqual(BalanceInfo.format(110, currency: "CNY"), "¥110.00")
    }

    func testAggregatorSurfacesBalanceAsDisplayOverride() {
        let account = AccountConfig(id: "deepseek:default", provider: .deepseek, label: "DeepSeek")
        let snapshot = DeepSeekAdapter.snapshot(
            account: account,
            balance: BalanceInfo(amount: 471.22, currency: "USD")
        )

        let summary = UsageAggregator.summarizeGroup(provider: .deepseek, snapshots: [snapshot], weightedPooling: true)
        XCTAssertEqual(summary.displayOverride, "$471.22")
        XCTAssertNil(summary.combinedEffectiveRemaining)
    }

    func testAggregatorPrefersDisplayOverrideAcrossSnapshots() {
        let a = AccountConfig(id: "deepseek:a", provider: .deepseek, label: "A")
        let b = AccountConfig(id: "deepseek:b", provider: .deepseek, label: "B")
        let snaps = [
            DeepSeekAdapter.snapshot(account: a, balance: BalanceInfo(amount: 100, currency: "USD")),
            DeepSeekAdapter.snapshot(account: b, balance: BalanceInfo(amount: 21.5, currency: "USD"))
        ]

        let summary = UsageAggregator.summarizeGroup(provider: .deepseek, snapshots: snaps, weightedPooling: false)
        XCTAssertEqual(summary.displayOverride, "$121.50")
    }
}
