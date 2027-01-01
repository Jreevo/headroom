import Foundation
import SwiftUI

public enum ProviderKind: String, Codable, CaseIterable, Identifiable, Sendable {
    case claude
    case codex
    case grok
    case cursor
    case antigravity
    case deepseek

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .claude: return "Claude"
        case .codex: return "Codex"
        case .grok: return "Grok Build"
        case .cursor: return "Cursor (legacy)"
        case .antigravity: return "Antigravity"
        case .deepseek: return "DeepSeek"
        }
    }

    public var shortCode: String {
        switch self {
        case .claude: return "CL"
        case .codex: return "CX"
        case .grok: return "GB"
        case .cursor: return "CR"
        case .antigravity: return "AG"
        case .deepseek: return "DS"
        }
    }

    public var symbolName: String {
        switch self {
        case .claude: return "sparkles"
        case .codex: return "terminal"
        case .grok, .cursor: return "cursorarrow.rays"
        case .antigravity: return "atom"
        case .deepseek: return "fish"
        }
    }

    public var accentColor: Color {
        switch self {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(red: 0.16, green: 0.68, blue: 0.56)
        case .grok, .cursor: return Color(red: 0.38, green: 0.52, blue: 0.96)
        case .antigravity: return Color(red: 0.60, green: 0.44, blue: 0.92)
        case .deepseek: return Color(red: 0.30, green: 0.42, blue: 0.996)
        }
    }

    /// Providers whose "headroom" is a prepaid cash balance rather than a percentage allotment.
    public var isBalanceBased: Bool {
        self == .deepseek
    }
}

public struct AccountConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var provider: ProviderKind
    public var label: String
    /// Early Grok builds saved the explicit Grok login under the old provider ID.
    /// Preserve that file on disk while routing and displaying it as Grok.
    public var usageProvider: ProviderKind {
        if provider == .cursor, let configPath,
           KeychainHelper.expandTilde(configPath) == KeychainHelper.expandTilde(GrokUsage.path) {
            return .grok
        }
        return provider
    }

    /// Directory path for Claude (`CLAUDE_CONFIG_DIR`) or Codex (`CODEX_HOME`), or optional credential file path for Grok Build / Antigravity.
    public var configPath: String?
    /// Relative capacity weight used when combining multiple accounts (e.g. 1 = Pro, 5 = Max 5x, 20 = Max 20x).
    public var weight: Double
    public var enabled: Bool
    /// Optional email or account hint discovered from local metadata.
    public var subtitle: String?
    /// For balance-based providers (DeepSeek): the balance amount that counts as "full",
    /// used to express the wallet as a meter percentage. Nil means show the dollar figure only.
    public var balanceAnchor: Double?

    public init(
        id: String,
        provider: ProviderKind,
        label: String,
        configPath: String? = nil,
        weight: Double = 1.0,
        enabled: Bool = true,
        subtitle: String? = nil,
        balanceAnchor: Double? = nil
    ) {
        self.id = id
        self.provider = provider
        self.label = label
        self.configPath = configPath
        self.weight = weight
        self.enabled = enabled
        self.subtitle = subtitle
        self.balanceAnchor = balanceAnchor
    }
}

public enum MenuBarDisplayMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case compactSummary
    case lowestProvider
    case iconOnly

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .compactSummary: return "Per-Provider %"
        case .lowestProvider: return "Lowest Headroom"
        case .iconOnly: return "Icon Only"
        }
    }
}

public enum MeterMetricMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case remaining
    case used

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .remaining: return "% Left"
        case .used: return "% Used"
        }
    }
}

public struct QuotaWindow: Identifiable, Equatable, Sendable {
    public var id: String
    public var label: String
    /// 0.0 ... 100.0
    public var usedPercent: Double
    public var resetsAt: Date?
    public var detail: String?
    /// Shown as a full meter row (with reset time) and pooled across accounts, rather than as a small text chip.
    /// Used for per-model weekly limits such as Claude's Fable cap.
    public var showsAsMeter: Bool

    public var remainingPercent: Double {
        max(0, min(100, 100.0 - usedPercent))
    }

    public init(
        id: String,
        label: String,
        usedPercent: Double,
        resetsAt: Date? = nil,
        detail: String? = nil,
        showsAsMeter: Bool = false
    ) {
        self.id = id
        self.label = label
        self.usedPercent = max(0, min(100, usedPercent))
        self.resetsAt = resetsAt
        self.detail = detail
        self.showsAsMeter = showsAsMeter
    }
}

public enum AccountStatus: Equatable, Sendable {
    case loading
    case ok
    case rateLimited(retryAfter: Date?)
    case needsAuth(String)
    case error(String)

    public var isHealthy: Bool {
        if case .ok = self { return true }
        return false
    }
}

/// Prepaid wallet state for balance-based providers (DeepSeek).
public struct BalanceInfo: Equatable, Sendable {
    public var amount: Double
    /// ISO currency code as reported by the provider, e.g. "USD" or "CNY".
    public var currency: String
    public var granted: Double
    public var toppedUp: Double
    public var isAvailable: Bool

    public init(amount: Double, currency: String, granted: Double = 0, toppedUp: Double = 0, isAvailable: Bool = true) {
        self.amount = amount
        self.currency = currency
        self.granted = granted
        self.toppedUp = toppedUp
        self.isAvailable = isAvailable
    }

    public var formatted: String {
        Self.format(amount, currency: currency)
    }

    public static func symbol(for currency: String) -> String {
        switch currency.uppercased() {
        case "CNY", "RMB": return "¥"
        case "EUR": return "€"
        default: return "$"
        }
    }

    public static func format(_ amount: Double, currency: String) -> String {
        String(format: "%@%.2f", symbol(for: currency), amount)
    }
}

public struct AccountSnapshot: Identifiable, Equatable, Sendable {
    public var id: String { account.id }
    public var account: AccountConfig
    public var status: AccountStatus
    public var planBadge: String?
    public var email: String?
    public var primaryWindow: QuotaWindow?
    public var secondaryWindow: QuotaWindow?
    public var extraWindows: [QuotaWindow]
    public var footerNote: String?
    public var fetchedAt: Date?
    public var stale: Bool
    /// Prepaid wallet balance for balance-based providers (DeepSeek).
    public var balance: BalanceInfo?

    /// Extra windows shown as full meter rows (e.g. per-model limits).
    public var meterExtraWindows: [QuotaWindow] { extraWindows.filter(\.showsAsMeter) }
    /// Extra windows shown as compact text chips.
    public var chipExtraWindows: [QuotaWindow] { extraWindows.filter { !$0.showsAsMeter } }

    public init(
        account: AccountConfig,
        status: AccountStatus,
        planBadge: String? = nil,
        email: String? = nil,
        primaryWindow: QuotaWindow? = nil,
        secondaryWindow: QuotaWindow? = nil,
        extraWindows: [QuotaWindow] = [],
        footerNote: String? = nil,
        fetchedAt: Date? = nil,
        stale: Bool = false,
        balance: BalanceInfo? = nil
    ) {
        self.account = account
        self.status = status
        self.planBadge = planBadge
        self.email = email
        self.primaryWindow = primaryWindow
        self.secondaryWindow = secondaryWindow
        self.extraWindows = extraWindows
        self.footerNote = footerNote
        self.fetchedAt = fetchedAt
        self.stale = stale
        self.balance = balance
    }

    /// Effective remaining capacity considering both primary and secondary windows (bounded by the tightest active window).
    public var effectiveRemainingPercent: Double? {
        switch (primaryWindow, secondaryWindow) {
        case let (p?, s?):
            return min(p.remainingPercent, s.remainingPercent)
        case let (p?, nil):
            return p.remainingPercent
        case let (nil, s?):
            return s.remainingPercent
        case (nil, nil):
            return nil
        }
    }
}

public struct ProviderGroupSummary: Identifiable, Equatable, Sendable {
    public var id: ProviderKind { provider }
    public var provider: ProviderKind
    public var snapshots: [AccountSnapshot]
    /// Weighted average remaining % of primary windows across reporting accounts.
    public var combinedPrimaryRemaining: Double?
    /// Weighted average remaining % of secondary windows across reporting accounts.
    public var combinedSecondaryRemaining: Double?
    /// Weighted effective remaining % (accounting for both primary & secondary caps per account).
    public var combinedEffectiveRemaining: Double?
    /// Total weight of reporting accounts, and available weighted pool units.
    public var availablePoolUnits: Double
    public var totalPoolUnits: Double
    /// ID of the account with the highest effective remaining headroom.
    public var bestAccountId: String?
    /// Soonest primary-window reset among accounts with non-zero primary usage.
    public var soonestPrimaryReset: Date?
    /// Soonest secondary-window reset among accounts with non-zero secondary usage.
    public var soonestSecondaryReset: Date?
    public var primaryWindowLabel: String
    public var secondaryWindowLabel: String?
    public var reportingCount: Int
    /// Pooled per-model limits (e.g. Fable 7d) across the accounts that report them.
    public var combinedMeterWindows: [QuotaWindow] = []
    /// Human-readable override for balance-based providers, e.g. "$471.22".
    /// Rendered instead of a percentage in the menu bar and card header.
    public var displayOverride: String? = nil

    public var combinedPrimaryUsed: Double? {
        combinedPrimaryRemaining.map { max(0, min(100, 100.0 - $0)) }
    }

    public var combinedSecondaryUsed: Double? {
        combinedSecondaryRemaining.map { max(0, min(100, 100.0 - $0)) }
    }

    public var combinedEffectiveUsed: Double? {
        combinedEffectiveRemaining.map { max(0, min(100, 100.0 - $0)) }
    }
}

public enum TimeFormatting {
    public static func relativeReset(_ date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let seconds = Int(date.timeIntervalSince(now))
        if seconds <= 0 { return "now" }
        let days = seconds / 86400
        let hours = (seconds % 86400) / 3600
        let mins = (seconds % 3600) / 60
        if days > 0 {
            return hours > 0 ? "\(days)d \(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return mins > 0 ? "\(hours)h \(mins)m" : "\(hours)h"
        }
        return "\(max(1, mins))m"
    }

    public static func relativeUpdated(_ date: Date?, now: Date = Date()) -> String {
        guard let date else { return "Never" }
        let seconds = max(0, Int(now.timeIntervalSince(date)))
        if seconds < 10 { return "Just now" }
        if seconds < 60 { return "\(seconds)s ago" }
        let mins = seconds / 60
        if mins < 60 { return "\(mins)m ago" }
        return "\(mins / 60)h ago"
    }

    public static func windowDurationLabel(minutes: Int) -> String {
        if minutes == 300 { return "5h" }
        if minutes == 10080 { return "7d" }
        if minutes % 1440 == 0 { return "\(minutes / 1440)d" }
        if minutes % 60 == 0 { return "\(minutes / 60)h" }
        return "\(minutes)m"
    }
}
