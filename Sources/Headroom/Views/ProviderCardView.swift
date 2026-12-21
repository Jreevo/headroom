import SwiftUI

struct ProviderCardView: View {
    let summary: ProviderGroupSummary
    let metricMode: MeterMetricMode
    let weightedPooling: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            headerRow

            if summary.snapshots.count > 1, summary.reportingCount > 0 {
                combinedBanner
            }

            VStack(spacing: 5) {
                ForEach(summary.snapshots) { snap in
                    AccountRowView(
                        snapshot: snap,
                        isBest: snap.id == summary.bestAccountId,
                        metricMode: metricMode,
                        showAccountHeader: summary.snapshots.count > 1 || snap.planBadge != nil
                    )
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor).opacity(0.75))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            Image(systemName: summary.provider.symbolName)
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(summary.provider.accentColor)
                .frame(width: 18, height: 18)
                .background(summary.provider.accentColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5, style: .continuous))

            Text(summary.provider.displayName)
                .font(.system(size: 12.5, weight: .semibold))

            if summary.snapshots.count > 1 {
                Text("\(summary.reportingCount)/\(summary.snapshots.count) active")
                    .font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(0.06), in: Capsule())
            }

            Spacer()

            if let override = summary.displayOverride {
                Text(override)
                    .font(.system(size: 12, weight: .semibold))
                    .monospacedDigit()
                    .foregroundStyle(summary.provider.accentColor)
            } else if let eff = summary.combinedEffectiveRemaining {
                let displayVal = metricMode == .remaining ? eff : (100 - eff)
                HStack(spacing: 4) {
                    Circle()
                        .fill(HeadroomPalette.color(forRemaining: eff))
                        .frame(width: 5.5, height: 5.5)
                    Text("\(Int(displayVal.rounded()))% \(metricMode == .remaining ? "left" : "used")")
                        .font(.system(size: 12, weight: .medium))
                        .monospacedDigit()
                        .foregroundStyle(HeadroomPalette.color(forRemaining: eff))
                }
            }
        }
    }

    private var primaryResetText: String? {
        TimeFormatting.relativeReset(summary.soonestPrimaryReset).map { "↻ \($0)" }
    }

    private var secondaryResetText: String? {
        TimeFormatting.relativeReset(summary.soonestSecondaryReset).map { "↻ \($0)" }
    }

    /// Every reset text shown in the combined banner, so its rows can share one column width.
    private var combinedResetTexts: [String] {
        let windowTexts = summary.combinedMeterWindows.map { window in
            TimeFormatting.relativeReset(window.resetsAt).map { "↻ \($0)" }
        }
        return ([primaryResetText, secondaryResetText] + windowTexts).compactMap { $0 }
    }

    private var combinedBanner: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(weightedPooling ? "COMBINED POOL (WEIGHTED)" : "COMBINED POOL")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if summary.totalPoolUnits > 0 {
                    Text(String(format: "%.1f / %.0f pools", summary.availablePoolUnits, summary.totalPoolUnits))
                        .font(.system(size: 9.5, weight: .regular))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }

            if let pRem = summary.combinedPrimaryRemaining {
                CompactMeterRow(
                    label: summary.primaryWindowLabel,
                    remainingPercent: pRem,
                    metricMode: metricMode,
                    resetText: primaryResetText,
                    resetColumnTexts: combinedResetTexts,
                    prominent: true
                )
            }

            if let sRem = summary.combinedSecondaryRemaining, let sLabel = summary.secondaryWindowLabel {
                CompactMeterRow(
                    label: sLabel,
                    remainingPercent: sRem,
                    metricMode: metricMode,
                    resetText: secondaryResetText,
                    resetColumnTexts: combinedResetTexts,
                    prominent: true
                )
            }

            ForEach(summary.combinedMeterWindows) { window in
                CompactMeterRow(
                    label: window.label,
                    remainingPercent: window.remainingPercent,
                    metricMode: metricMode,
                    resetText: TimeFormatting.relativeReset(window.resetsAt).map { "↻ \($0)" },
                    resetColumnTexts: combinedResetTexts,
                    prominent: true
                )
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(summary.provider.accentColor.opacity(0.08))
        )
    }
}

struct AccountRowView: View {
    let snapshot: AccountSnapshot
    let isBest: Bool
    let metricMode: MeterMetricMode
    let showAccountHeader: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if showAccountHeader {
                HStack(spacing: 5) {
                    Text(snapshot.account.label)
                        .font(.system(size: 11.5, weight: .semibold))

                    if let badge = snapshot.planBadge {
                        Text(badge)
                            .font(.system(size: 9, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.07), in: Capsule())
                    }

                    if isBest {
                        Text("BEST")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.85), in: Capsule())
                    }

                    if snapshot.stale {
                        Text("STALE")
                            .font(.system(size: 8.5, weight: .bold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.orange.opacity(0.15), in: Capsule())
                    }

                    Spacer()

                    if let email = snapshot.email {
                        Text(email)
                            .font(.system(size: 9.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } else if let note = snapshot.footerNote {
                        Text(note)
                            .font(.system(size: 9.5))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            switch snapshot.status {
            case .loading:
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.mini)
                    Text("Checking usage…")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                }

            case .ok, .rateLimited:
                if let balance = snapshot.balance {
                    BalanceRowView(
                        balance: balance,
                        remainingPercent: snapshot.primaryWindow?.remainingPercent,
                        note: snapshot.footerNote
                    )
                } else if let p = snapshot.primaryWindow {
                    CompactMeterRow(
                        label: p.label,
                        remainingPercent: p.remainingPercent,
                        metricMode: metricMode,
                        resetText: meterRightText(for: p),
                        resetColumnTexts: meterResetTexts,
                        prominent: false
                    )
                }
                if snapshot.balance == nil, let s = snapshot.secondaryWindow {
                    CompactMeterRow(
                        label: s.label,
                        remainingPercent: s.remainingPercent,
                        metricMode: metricMode,
                        resetText: meterRightText(for: s),
                        resetColumnTexts: meterResetTexts,
                        prominent: false
                    )
                }
                ForEach(snapshot.meterExtraWindows) { window in
                    CompactMeterRow(
                        label: window.label,
                        remainingPercent: window.remainingPercent,
                        metricMode: metricMode,
                        resetText: meterRightText(for: window),
                        resetColumnTexts: meterResetTexts,
                        prominent: false
                    )
                }
                if snapshot.balance == nil,
                   !snapshot.chipExtraWindows.isEmpty || (snapshot.email != nil && snapshot.footerNote != nil) {
                    HStack(spacing: 8) {
                        ForEach(snapshot.chipExtraWindows) { extra in
                            let val = metricMode == .remaining ? extra.remainingPercent : extra.usedPercent
                            Text("\(extra.label) \(Int(val.rounded()))%")
                                .font(.system(size: 9.5))
                                .monospacedDigit()
                                .foregroundStyle(.secondary)
                        }
                        if snapshot.email != nil, let note = snapshot.footerNote {
                            Text(note)
                                .font(.system(size: 9.5))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if case let .rateLimited(retryAfter) = snapshot.status {
                    let retryStr = TimeFormatting.relativeReset(retryAfter) ?? "soon"
                    Text("Rate limited — retrying in \(retryStr)")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                }

            case let .needsAuth(message):
                HStack(spacing: 5) {
                    Image(systemName: "key.slash")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.orange)
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

            case let .error(message):
                HStack(spacing: 5) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
            }
        }
        .padding(.vertical, showAccountHeader ? 4 : 0)
        .padding(.horizontal, showAccountHeader ? 6 : 0)
        .background(
            showAccountHeader
                ? RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.03))
                : nil
        )
    }

    /// Every right-hand text shown in this account's meter rows, so they can share one column width.
    private var meterResetTexts: [String] {
        ([snapshot.primaryWindow, snapshot.secondaryWindow].compactMap { $0 } + snapshot.meterExtraWindows)
            .compactMap { meterRightText(for: $0) }
    }

    private func meterRightText(for window: QuotaWindow) -> String? {
        var parts: [String] = []
        if let detail = window.detail {
            parts.append(detail)
        }
        if let reset = TimeFormatting.relativeReset(window.resetsAt) {
            parts.append("↻ \(reset)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

struct BalanceRowView: View {
    let balance: BalanceInfo
    /// Present when the account has a "full balance" anchor configured.
    let remainingPercent: Double?
    let note: String?

    var body: some View {
        HStack(spacing: 7) {
            Text("BALANCE")
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)

            if let remainingPercent {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.primary.opacity(0.10))
                        Capsule()
                            .fill(HeadroomPalette.color(forRemaining: remainingPercent).gradient)
                            .frame(width: max(4, geo.size.width * max(0, min(1, remainingPercent / 100.0))))
                    }
                }
                .frame(height: 5)
            } else {
                Spacer(minLength: 4)
            }

            Text(balance.formatted)
                .font(.system(size: 11.5, weight: .semibold))
                .monospacedDigit()
                .foregroundStyle(.primary)

            if let note {
                Text(note)
                    .font(.system(size: 9.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

struct CompactMeterRow: View {
    let label: String
    let remainingPercent: Double
    let metricMode: MeterMetricMode
    let resetText: String?
    /// Reset texts of all rows in the same group. The column is sized to the widest one, even on
    /// rows without a reset text, so every bar in the group has the same length.
    let resetColumnTexts: [String]
    let prominent: Bool

    private var fillFraction: Double {
        let value = metricMode == .remaining ? remainingPercent : (100.0 - remainingPercent)
        return max(0, min(1, value / 100.0))
    }

    private var barColor: Color {
        HeadroomPalette.color(forRemaining: remainingPercent)
    }

    var body: some View {
        HStack(spacing: 7) {
            Text(label.uppercased())
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(width: 40, alignment: .leading)

            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.primary.opacity(0.10))
                    Capsule()
                        .fill(barColor.gradient)
                        .frame(width: max(4, geo.size.width * fillFraction))
                }
            }
            .frame(height: prominent ? 6.5 : 5)

            let displayVal = metricMode == .remaining ? remainingPercent : (100.0 - remainingPercent)
            Text("\(Int(displayVal.rounded()))%")
                .font(.system(size: prominent ? 11.5 : 11, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(barColor)
                .lineLimit(1)
                .fixedSize()
                .frame(width: 38, alignment: .trailing)

            if !resetColumnTexts.isEmpty {
                ZStack(alignment: .trailing) {
                    ForEach(Array(resetColumnTexts.enumerated()), id: \.offset) { _, text in
                        Text(text).hidden()
                    }
                    Text(resetText ?? "")
                }
                .font(.system(size: 9.5, weight: .regular))
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .frame(minWidth: 58, alignment: .trailing)
            }
        }
    }
}

enum HeadroomPalette {
    static func color(forRemaining remaining: Double) -> Color {
        switch remaining {
        case 50...: return .green
        case 20..<50: return .orange
        default: return .red
        }
    }
}
