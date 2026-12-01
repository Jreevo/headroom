import Foundation

public enum UsageAggregator {
    public static func summarize(
        snapshots: [AccountSnapshot],
        weightedPooling: Bool
    ) -> [ProviderGroupSummary] {
        ProviderKind.allCases.compactMap { provider in
            let group = snapshots.filter { $0.account.provider == provider && $0.account.enabled }
            guard !group.isEmpty else { return nil }
            return summarizeGroup(provider: provider, snapshots: group, weightedPooling: weightedPooling)
        }
    }

    public static func summarizeGroup(
        provider: ProviderKind,
        snapshots: [AccountSnapshot],
        weightedPooling: Bool
    ) -> ProviderGroupSummary {
        var primaryWeightedSum = 0.0
        var primaryWeightTotal = 0.0
        var secondaryWeightedSum = 0.0
        var secondaryWeightTotal = 0.0
        var effectiveWeightedSum = 0.0
        var effectiveWeightTotal = 0.0

        var bestId: String?
        var bestEffective = -1.0
        var bestSecondary = -1.0
        var soonestReset: Date?
        var primaryLabel = "Primary"
        var secondaryLabel: String?
        var reportingCount = 0

        var balanceTotal = 0.0
        var balanceCurrency: String?
        var sawBalance = false

        for snap in snapshots {
            let weight = weightedPooling ? max(0.1, snap.account.weight) : 1.0
            let hasAnyWindow = snap.primaryWindow != nil || snap.secondaryWindow != nil
            if hasAnyWindow {
                reportingCount += 1
            }

            if let balance = snap.balance {
                sawBalance = true
                if let currency = balanceCurrency {
                    if currency == balance.currency {
                        balanceTotal += balance.amount
                    }
                } else {
                    balanceCurrency = balance.currency
                    balanceTotal = balance.amount
                }
            }

            if let p = snap.primaryWindow {
                primaryLabel = p.label
                primaryWeightedSum += p.remainingPercent * weight
                primaryWeightTotal += weight
                if p.usedPercent > 0, let reset = p.resetsAt {
                    if soonestReset == nil || reset < soonestReset! {
                        soonestReset = reset
                    }
                }
            }

            if let s = snap.secondaryWindow {
                secondaryLabel = s.label
                secondaryWeightedSum += s.remainingPercent * weight
                secondaryWeightTotal += weight
                if snap.primaryWindow == nil, s.usedPercent > 0, let reset = s.resetsAt {
                    if soonestReset == nil || reset < soonestReset! {
                        soonestReset = reset
                    }
                }
            }

            if let eff = snap.effectiveRemainingPercent {
                effectiveWeightedSum += eff * weight
                effectiveWeightTotal += weight

                let sec = snap.secondaryWindow?.remainingPercent ?? eff
                if eff > bestEffective || (abs(eff - bestEffective) < 0.01 && sec > bestSecondary) {
                    bestEffective = eff
                    bestSecondary = sec
                    bestId = snap.id
                }
            }
        }

        let combinedPrimary = primaryWeightTotal > 0 ? (primaryWeightedSum / primaryWeightTotal) : nil
        let combinedSecondary = secondaryWeightTotal > 0 ? (secondaryWeightedSum / secondaryWeightTotal) : nil
        let combinedEffective = effectiveWeightTotal > 0 ? (effectiveWeightedSum / effectiveWeightTotal) : nil

        let availableUnits = effectiveWeightTotal > 0 ? (effectiveWeightedSum / 100.0) : 0.0
        let totalUnits = effectiveWeightTotal

        // Sort accounts: reporting accounts by highest effective remaining %, errors/needsAuth at bottom
        let sorted = snapshots.sorted { lhs, rhs in
            let lEff = lhs.effectiveRemainingPercent ?? -1
            let rEff = rhs.effectiveRemainingPercent ?? -1
            if abs(lEff - rEff) > 0.01 { return lEff > rEff }
            return lhs.account.label.localizedCaseInsensitiveCompare(rhs.account.label) == .orderedAscending
        }

        return ProviderGroupSummary(
            provider: provider,
            snapshots: sorted,
            combinedPrimaryRemaining: combinedPrimary,
            combinedSecondaryRemaining: combinedSecondary,
            combinedEffectiveRemaining: combinedEffective,
            availablePoolUnits: availableUnits,
            totalPoolUnits: totalUnits,
            bestAccountId: snapshots.count > 1 ? bestId : nil,
            soonestReset: soonestReset,
            primaryWindowLabel: primaryLabel,
            secondaryWindowLabel: secondaryLabel,
            reportingCount: reportingCount,
            displayOverride: sawBalance
                ? BalanceInfo.format(balanceTotal, currency: balanceCurrency ?? "USD")
                : nil
        )
    }
}
