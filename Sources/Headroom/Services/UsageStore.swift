import Foundation
import SwiftUI

@MainActor
public final class UsageStore: ObservableObject {
    @Published public var config: AppConfig
    @Published public private(set) var snapshotsById: [String: AccountSnapshot] = [:]
    @Published public private(set) var isRefreshing: Bool = false
    @Published public private(set) var lastUpdated: Date?
    /// Current pool order, or why it couldn't be set. Nil while the setting is off.
    @Published private(set) var poolStatus: String?

    private var timerTask: Task<Void, Never>?
    private var rateLimitBackoffUntil: [String: Date] = [:]
    private let poolPrioritizer = PoolPrioritizer()
    private var poolHeld: Set<String> = []
    private var nextPoolCheck: Date = .distantPast

    public init(config: AppConfig = AppConfig.loadOrDiscover()) {
        self.config = config
        seedInitialSnapshots()
    }

    public var enabledAccounts: [AccountConfig] {
        config.accounts.filter(\.enabled)
    }

    public var summaries: [ProviderGroupSummary] {
        let snaps = enabledAccounts.map { acct in
            snapshotsById[acct.id] ?? AccountSnapshot(account: acct, status: .loading)
        }
        return UsageAggregator.summarize(snapshots: snaps, weightedPooling: config.weightedPooling)
    }

    public var lowestProviderSummary: ProviderGroupSummary? {
        summaries
            .filter { $0.combinedEffectiveRemaining != nil }
            .min { ($0.combinedEffectiveRemaining ?? 101) < ($1.combinedEffectiveRemaining ?? 101) }
    }

    public func start() {
        timerTask?.cancel()
        timerTask = Task { [weak self] in
            guard let self else { return }
            await self.refreshAll(force: false)
            while !Task.isCancelled {
                let interval = max(30, self.config.refreshIntervalSeconds)
                try? await Task.sleep(for: .seconds(interval))
                guard !Task.isCancelled else { break }
                await self.refreshAll(force: false)
            }
        }
    }

    public func refreshAll(force: Bool = true) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }

        let accounts = enabledAccounts
        let now = Date()

        await withTaskGroup(of: (String, AccountSnapshot).self) { group in
            for acct in accounts {
                if !force, let backoffUntil = rateLimitBackoffUntil[acct.id], backoffUntil > now {
                    continue
                }
                group.addTask {
                    let snap = await Self.fetchSnapshot(for: acct)
                    return (acct.id, snap)
                }
            }

            for await (id, fresh) in group {
                if case let .rateLimited(retryAfter) = fresh.status {
                    rateLimitBackoffUntil[id] = retryAfter ?? Date().addingTimeInterval(180)
                    if var existing = snapshotsById[id], existing.primaryWindow != nil {
                        existing.stale = true
                        existing.status = fresh.status
                        snapshotsById[id] = existing
                        continue
                    }
                } else if fresh.status.isHealthy {
                    rateLimitBackoffUntil.removeValue(forKey: id)
                }
                snapshotsById[id] = fresh
            }
        }

        lastUpdated = Date()
        updatePoolPriorityIfDue()
    }

    public func setPoolPrioritization(_ enabled: Bool) {
        updateConfig { $0.prioritizePoolByReset = enabled }
        poolHeld = []
        nextPoolCheck = .distantPast
        if enabled {
            poolStatus = nil
            updatePoolPriorityIfDue()
        } else {
            do {
                try poolPrioritizer.clear()
                poolStatus = nil
            } catch {
                poolStatus = "Couldn't reset the pool order: \(error.localizedDescription)"
            }
        }
    }

    /// Runs on usage data already fetched: every 15 minutes, and on the first refresh after a weekly reset.
    private func updatePoolPriorityIfDue(now: Date = Date()) {
        guard config.prioritizePoolByReset == true, now >= nextPoolCheck else { return }
        let snapshots = enabledAccounts.compactMap { snapshotsById[$0.id] }
        guard let plan = PoolPrioritizer.plan(
            logins: poolPrioritizer.logins(), snapshots: snapshots, held: poolHeld, now: now
        ) else {
            poolStatus = "Waiting for usage data"
            return
        }
        poolHeld = plan.held
        nextPoolCheck = min(now.addingTimeInterval(PoolPrioritizer.checkInterval), plan.nextReset ?? .distantFuture)
        do {
            try poolPrioritizer.apply(plan)
            poolStatus = plan.summary
        } catch {
            poolStatus = "Couldn't update the pool: \(error.localizedDescription)"
        }
    }

    public func updateConfig(_ mutate: (inout AppConfig) -> Void, triggerRefresh: Bool = false) {
        mutate(&config)
        config.save()
        seedInitialSnapshots()
        if triggerRefresh {
            Task { await refreshAll(force: true) }
        }
    }

    public func rescanLocalAccounts() {
        updateConfig({ cfg in
            cfg.accounts = AccountDiscovery.mergeDiscovered(into: cfg.accounts)
        }, triggerRefresh: true)
    }

    public func restartTimer() {
        start()
    }

    private func seedInitialSnapshots() {
        for acct in config.accounts {
            if var existing = snapshotsById[acct.id] {
                existing.account = acct
                snapshotsById[acct.id] = existing
            } else {
                snapshotsById[acct.id] = AccountSnapshot(account: acct, status: .loading)
            }
        }
    }

    nonisolated public static func fetchSnapshot(for account: AccountConfig) async -> AccountSnapshot {
        switch account.provider {
        case .claude:
            return await ClaudeAdapter.fetch(account: account)
        case .codex:
            return await CodexAdapter.fetch(account: account)
        case .cursor:
            return await CursorAdapter.fetch(account: account)
        case .antigravity:
            return await AntigravityAdapter.fetch(account: account)
        case .deepseek:
            return await DeepSeekAdapter.fetch(account: account)
        }
    }
}
