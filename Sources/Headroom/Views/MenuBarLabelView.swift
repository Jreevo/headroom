import AppKit
import SwiftUI

struct MenuBarLabelView: View {
    @ObservedObject var store: UsageStore

    var body: some View {
        switch store.config.menuBarMode {
        case .iconOnly:
            Image(systemName: gaugeSymbol)
                .symbolRenderingMode(.hierarchical)
        case .lowestProvider, .compactSummary:
            if let image = renderedMenuBarImage {
                Image(nsImage: image)
            } else {
                Image(systemName: gaugeSymbol)
                    .symbolRenderingMode(.hierarchical)
            }
        }
    }

    private var gaugeSymbol: String {
        guard let lowest = store.lowestProviderSummary?.combinedEffectiveRemaining else {
            return "gauge.with.dots.needle.50percent"
        }
        switch lowest {
        case 80...: return "gauge.with.dots.needle.100percent"
        case 50..<80: return "gauge.with.dots.needle.67percent"
        case 20..<50: return "gauge.with.dots.needle.33percent"
        default: return "gauge.with.dots.needle.0percent"
        }
    }

    private var metricPairs: [(label: String, value: String)] {
        switch store.config.menuBarMode {
        case .iconOnly:
            return []
        case .lowestProvider:
            guard let lowest = store.lowestProviderSummary,
                  let rem = lowest.combinedEffectiveRemaining else {
                return store.isRefreshing ? [("HR", "…")] : []
            }
            let val = store.config.metricMode == .remaining ? rem : (100 - rem)
            return [(lowest.provider.shortCode, "\(Int(val.rounded()))%")]
        case .compactSummary:
            let pairs: [(String, String)] = store.summaries.compactMap { summary in
                if let override = summary.displayOverride {
                    return (summary.provider.shortCode, override)
                }
                guard let rem = summary.combinedEffectiveRemaining else { return nil }
                let val = store.config.metricMode == .remaining ? rem : (100 - rem)
                return (summary.provider.shortCode, "\(Int(val.rounded()))%")
            }
            if pairs.isEmpty {
                return store.isRefreshing ? [("HR", "…")] : []
            }
            return Array(pairs.prefix(5))
        }
    }

    private var renderedMenuBarImage: NSImage? {
        let pairs = metricPairs
        guard !pairs.isEmpty else { return nil }
        return PulseStyleMenuBarRenderer.render(pairs: pairs)
    }
}

/// Renders menu bar metrics in the same SF Pro typography as Pulse:
/// small muted uppercase label (8.5pt Semibold @ 55% alpha) paired with crisp regular tabular digits (13pt Regular @ 100% alpha).
enum PulseStyleMenuBarRenderer {
    static func render(pairs: [(label: String, value: String)]) -> NSImage {
        let labelFont = NSFont.systemFont(ofSize: 8.5, weight: .semibold)
        let valueFont = NSFont.monospacedDigitSystemFont(ofSize: 13.0, weight: .regular)

        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: labelFont,
            .foregroundColor: NSColor.black.withAlphaComponent(0.55)
        ]
        let valueAttrs: [NSAttributedString.Key: Any] = [
            .font: valueFont,
            .foregroundColor: NSColor.black
        ]

        let labelValueGap: CGFloat = 3.5
        let pairGap: CGFloat = 10.0
        let height: CGFloat = 22.0

        var runs: [(label: NSAttributedString, value: NSAttributedString, labelSize: NSSize, valueSize: NSSize)] = []
        var totalWidth: CGFloat = 2.0

        for (idx, pair) in pairs.enumerated() {
            let lStr = NSAttributedString(string: pair.label, attributes: labelAttrs)
            let vStr = NSAttributedString(string: pair.value, attributes: valueAttrs)
            let lSize = lStr.size()
            let vSize = vStr.size()
            runs.append((lStr, vStr, lSize, vSize))
            totalWidth += ceil(lSize.width) + labelValueGap + ceil(vSize.width)
            if idx < pairs.count - 1 {
                totalWidth += pairGap
            }
        }
        totalWidth += 2.0

        let size = NSSize(width: ceil(totalWidth), height: height)
        let image = NSImage(size: size, flipped: false) { _ in
            var x: CGFloat = 2.0
            let valueBaselineY = floor((height - valueFont.capHeight) / 2.0)

            for (idx, run) in runs.enumerated() {
                // Align label baseline to the value baseline (matching Pulse's CPU 15% layout)
                let labelDrawY = valueBaselineY + labelFont.descender
                let valueDrawY = valueBaselineY + valueFont.descender

                run.label.draw(at: NSPoint(x: x, y: labelDrawY))
                x += ceil(run.labelSize.width) + labelValueGap

                run.value.draw(at: NSPoint(x: x, y: valueDrawY))
                x += ceil(run.valueSize.width)

                if idx < runs.count - 1 {
                    x += pairGap
                }
            }
            return true
        }
        image.isTemplate = true
        return image
    }
}
