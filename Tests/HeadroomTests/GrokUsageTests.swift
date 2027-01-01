import Foundation
import XCTest
@testable import Headroom

final class GrokUsageTests: XCTestCase {
    private let account = AccountConfig(id: "cursor:default", provider: .cursor, label: "Grok Build", configPath: GrokUsage.path)

    func testWeeklyAllowanceUsesSharedTotalAndCurrentReset() throws {
        let data = Data(#"""
        {"config":{"creditUsagePercent":38.5,"productUsage":[{"product":"GrokBot","usagePercent":12}],
          "currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"2030-01-01T00:00:00.123+00:00"},
          "billingPeriodEnd":"2030-02-01T00:00:00Z"}}
        """#.utf8)
        let snapshot = GrokUsage.snapshot(account: account, data: data, status: 200)
        XCTAssertEqual(snapshot.status, .ok)
        let meter = try XCTUnwrap(snapshot.primaryWindow)
        XCTAssertEqual(meter.label, "Weekly")
        XCTAssertEqual(meter.usedPercent, 38.5)
        XCTAssertEqual(try XCTUnwrap(meter.resetsAt).timeIntervalSince1970, 1893456000.123, accuracy: 0.001)
        let summary = try XCTUnwrap(UsageAggregator.summarize(snapshots: [snapshot], weightedPooling: true).first)
        XCTAssertEqual(summary.combinedEffectiveRemaining, 61.5)
        XCTAssertEqual(summary.provider.displayName, "Grok Build")
        XCTAssertEqual(summary.provider.shortCode, "GB")
    }

    func testMonthlyAndZeroUsage() {
        let data = Data(#"{"config":{"creditUsagePercent":0,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_MONTHLY"},"billingPeriodEnd":"2030-01-01T00:00:00Z"}}"#.utf8)
        let snapshot = GrokUsage.snapshot(account: account, data: data, status: 200)
        XCTAssertEqual(snapshot.primaryWindow?.remainingPercent, 100)
        XCTAssertEqual(snapshot.primaryWindow?.label, "Month")
        XCTAssertNil(snapshot.primaryWindow?.resetsAt)
    }

    func testIncompleteOrInvalidUsageNeverLooksFull() {
        for json in ["{}", #"{"config":{"creditUsagePercent":-1}}"#, #"{"config":{"creditUsagePercent":101}}"#, #"{"config":{"prepaidBalance":{"val":500}}}"#] {
            let snapshot = GrokUsage.snapshot(account: account, data: Data(json.utf8), status: 200)
            XCTAssertFalse(snapshot.status.isHealthy)
            XCTAssertNil(snapshot.primaryWindow)
        }
    }

    func testErrorsDoNotSubstituteAnotherAccount() {
        for code in [401, 403] {
            XCTAssertEqual(GrokUsage.snapshot(account: account, data: Data(), status: code).status, .needsAuth(GrokUsage.signIn))
        }
        guard case .rateLimited = GrokUsage.snapshot(account: account, data: Data(), status: 429).status else {
            return XCTFail("Missing rate limit")
        }
        XCTAssertNil(GrokUsage.snapshot(account: account, data: Data(), status: 503).primaryWindow)
    }

    func testSelectOneFirstPartyLoginOnly() {
        let login = #"{"auth_mode":"oidc","oidc_issuer":"https://auth.x.ai","key":"example"}"#
        let other = #"{"auth_mode":"oidc","oidc_issuer":"https://example.org","key":"other"}"#
        XCTAssertNotNil(GrokUsage.login(from: Data(#"{"a":\#(login),"b":\#(other)}"#.utf8)))
        XCTAssertNil(GrokUsage.login(from: Data(#"{"a":\#(login),"b":\#(login)}"#.utf8)))
        XCTAssertNil(GrokUsage.login(from: Data(#"{"b":\#(other)}"#.utf8)))
    }

    func testLegacyConfigurationStillDecodes() throws {
        let json = #"{"id":"cursor:default","provider":"cursor","label":"Work","weight":2,"enabled":false,"configPath":"keychain:cursor-access-token"}"#
        let old = try JSONDecoder().decode(AccountConfig.self, from: Data(json.utf8))
        XCTAssertEqual(old.provider, .cursor)
        XCTAssertEqual(old.label, "Work")
        XCTAssertEqual(old.weight, 2)
        XCTAssertFalse(old.enabled)
        XCTAssertEqual(old.configPath, "keychain:cursor-access-token")
    }

    func testWeeklyResetNeverUsesBillingDate() {
        let data = Data(#"{"config":{"creditUsagePercent":30,"currentPeriod":{"type":"USAGE_PERIOD_TYPE_WEEKLY","end":"bad"},"billingPeriodEnd":"2030-01-01T00:00:00Z"}}"#.utf8)
        let meter = GrokUsage.snapshot(account: account, data: data, status: 200).primaryWindow
        XCTAssertEqual(meter?.remainingPercent, 70)
        XCTAssertNil(meter?.resetsAt)
    }

    func testRescanKeepsLegacyAndGrokSeparateAndDeduplicatesOldGrokRow() {
        let legacy = AccountConfig(id: "cursor:default", provider: .cursor, label: "Work", configPath: "keychain:cursor-access-token")
        let discovered = [GrokUsage.defaultAccount]
        let both = AccountDiscovery.merge(discovered, into: [legacy])
        XCTAssertEqual(both, [legacy, GrokUsage.defaultAccount])
        XCTAssertEqual(AccountDiscovery.merge(discovered, into: [account]), [account])
        XCTAssertEqual(account.usageProvider, .grok)
        let snapshots = both.map {
            AccountSnapshot(account: $0, status: .ok, primaryWindow: QuotaWindow(
                id: "cycle", label: "Cycle", usedPercent: $0.usageProvider == .grok ? 10 : 80))
        }
        let groups = UsageAggregator.summarize(snapshots: snapshots, weightedPooling: true)
        XCTAssertEqual(groups.count, 2)
        XCTAssertEqual(groups.first { $0.provider == .grok }?.combinedEffectiveRemaining, 90)
        XCTAssertEqual(groups.first { $0.provider == .cursor }?.combinedEffectiveRemaining, 20)
    }

    @MainActor func testCustomGrokPathDoesNotFallBackToCursor() async {
        let missing = AccountConfig(id: "custom", provider: .grok, label: "Work", configPath: "/nonexistent/grok/auth.json")
        let result = await UsageStore.fetchSnapshot(for: missing)
        XCTAssertEqual(result.status, .needsAuth(GrokUsage.signIn))
        XCTAssertNil(result.primaryWindow)
    }

    func testStandaloneCLIRenewalDiscovery() {
        let home = URL(fileURLWithPath: "/Users/test")
        for path in ["/Users/test/.local/bin/grok", "/Users/test/.grok/bin/grok", "/opt/homebrew/bin/grok", "/usr/local/bin/grok"] {
            XCTAssertEqual(GrokUsage.candidates(home: home) { $0 == path }.first?.path, path)
        }
        XCTAssertTrue(GrokUsage.candidates(home: home) { _ in false }.isEmpty)
        let candidates = GrokUsage.candidates(home: home) { _ in true }
        XCTAssertEqual(candidates.first?.path, "/Users/test/.t3/tools/grok-subscription/grok")
        XCTAssertEqual(candidates.dropFirst().first?.path, "/Users/test/.local/bin/grok")
    }

    func testDifferentPeriodsKeepTheirOwnResetDates() {
        let weekly = AccountSnapshot(account: account, status: .ok,
            primaryWindow: QuotaWindow(id: "cycle", label: "Weekly", usedPercent: 70))
        let monthly = AccountSnapshot(account: AccountConfig(id: "work", provider: .grok, label: "Work"), status: .ok,
            primaryWindow: QuotaWindow(id: "cycle", label: "Month", usedPercent: 40, resetsAt: .distantFuture))
        for items in [[weekly, monthly], [monthly, weekly]] {
            let summary = UsageAggregator.summarize(snapshots: items, weightedPooling: true).first
            XCTAssertEqual(summary?.primaryWindowLabel, "Mixed")
            XCTAssertNil(summary?.soonestPrimaryReset)
            XCTAssertEqual(summary?.combinedPrimaryRemaining, 45)
        }
    }

    func testRescanCanRestoreCursorBesideAnEarlyGrokConfiguration() {
        let legacy = AccountConfig(id: "cursor:default", provider: .cursor, label: "Cursor", configPath: "keychain:cursor-access-token")
        let discovered = [GrokUsage.defaultAccount, legacy]
        let merged = AccountDiscovery.merge(discovered, into: [account])
        XCTAssertEqual(merged.map(\.usageProvider), [.grok, .cursor])
        XCTAssertEqual(Set(merged.map(\.id)).count, 2)
        XCTAssertEqual(merged.first, account)
        XCTAssertEqual(AccountDiscovery.merge(discovered, into: merged), merged)
    }
}
