import AppKit
import SwiftUI

struct HeadroomApp: App {
    @StateObject private var store: UsageStore

    init() {
        let store = UsageStore()
        _store = StateObject(wrappedValue: store)
        store.start()
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverContentView(store: store)
        } label: {
            MenuBarLabelView(store: store)
        }
        .menuBarExtraStyle(.window)
    }
}

enum HeadroomProbeCLI {
    static func runProbe() async {
        let config = AppConfig.loadOrDiscover()
        let enabled = config.accounts.filter(\.enabled)
        print("Headroom CLI Probe — \(enabled.count) enabled account(s) (of \(config.accounts.count) configured)")
        print("Config: \(AppConfig.configFileURL.path)")
        print("")

        var snapshots: [AccountSnapshot] = []
        await withTaskGroup(of: AccountSnapshot.self) { group in
            for acct in enabled {
                group.addTask {
                    await UsageStore.fetchSnapshot(for: acct)
                }
            }
            for await snap in group {
                snapshots.append(snap)
            }
        }

        let summaries = UsageAggregator.summarize(snapshots: snapshots, weightedPooling: config.weightedPooling)
        for summary in summaries {
            let combinedStr: String
            if let eff = summary.combinedEffectiveRemaining {
                combinedStr = String(format: "%.0f%% left (%.1f/%.1f pools)", eff, summary.availablePoolUnits, summary.totalPoolUnits)
            } else {
                combinedStr = "no live quota"
            }
            let modelStr = summary.combinedMeterWindows
                .map { " | \($0.label): \(Int($0.remainingPercent.rounded()))% left" }
                .joined()
            print("[\(summary.provider.displayName)] Combined: \(combinedStr)\(modelStr)")
            for snap in summary.snapshots {
                let bestTag = (snap.id == summary.bestAccountId) ? " [BEST]" : ""
                let planTag = snap.planBadge.map { " (\($0))" } ?? ""
                switch snap.status {
                case .ok:
                    var parts: [String] = []
                    if let p = snap.primaryWindow {
                        let reset = TimeFormatting.relativeReset(p.resetsAt).map { " resets \($0)" } ?? ""
                        parts.append("\(p.label): \(Int(p.remainingPercent.rounded()))% left\(reset)")
                    }
                    if let s = snap.secondaryWindow {
                        let reset = TimeFormatting.relativeReset(s.resetsAt).map { " resets \($0)" } ?? ""
                        parts.append("\(s.label): \(Int(s.remainingPercent.rounded()))% left\(reset)")
                    }
                    for m in snap.meterExtraWindows {
                        let reset = TimeFormatting.relativeReset(m.resetsAt).map { " resets \($0)" } ?? ""
                        parts.append("\(m.label): \(Int(m.remainingPercent.rounded()))% left\(reset)")
                    }
                    if let balance = snap.balance {
                        parts.append("balance \(balance.formatted)")
                    }
                    if let note = snap.footerNote {
                        parts.append(note)
                    }
                    print("  • \(snap.account.label)\(planTag)\(bestTag) — \(parts.joined(separator: " | "))")
                case let .rateLimited(retry):
                    print("  • \(snap.account.label)\(planTag) — rate limited (retry \(TimeFormatting.relativeReset(retry) ?? "soon"))")
                case let .needsAuth(msg):
                    print("  • \(snap.account.label)\(planTag) — needs auth: \(msg)")
                case let .error(msg):
                    print("  • \(snap.account.label)\(planTag) — error: \(msg)")
                case .loading:
                    print("  • \(snap.account.label)\(planTag) — loading")
                }
            }
            print("")
        }

        // Preview only: the probe never writes to the pool.
        if let plan = PoolPrioritizer.plan(logins: PoolPrioritizer().logins(), snapshots: snapshots, held: []) {
            print("Claude pool order by weekly reset: \(plan.summary)")
        }
    }
}

if CommandLine.arguments.contains("--probe") {
    let semaphore = DispatchSemaphore(value: 0)
    Task.detached {
        await HeadroomProbeCLI.runProbe()
        fflush(stdout)
        semaphore.signal()
    }
    semaphore.wait()
    exit(0)
} else {
    HeadroomApp.main()
}
