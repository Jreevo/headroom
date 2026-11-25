import AppKit
import SwiftUI

struct PopoverContentView: View {
    @ObservedObject var store: UsageStore
    @State private var showingSettings: Bool = false

    var body: some View {
        Group {
            if showingSettings {
                SettingsView(store: store) {
                    showingSettings = false
                }
                .frame(width: 420, height: 500)
            } else {
                dashboardView
                    .frame(width: 420)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var dashboardView: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Headroom")
                        .font(.system(size: 13.5, weight: .semibold))
                    Text(store.isRefreshing ? "Updating…" : TimeFormatting.relativeUpdated(store.lastUpdated))
                        .font(.system(size: 10, weight: .regular))
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    store.updateConfig { cfg in
                        cfg.metricMode = (cfg.metricMode == .remaining) ? .used : .remaining
                    }
                } label: {
                    Text(store.config.metricMode.label)
                        .font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                }
                .buttonStyle(.plain)
                .help("Switch between % Left and % Used")

                Button {
                    Task { await store.refreshAll(force: true) }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                        .rotationEffect(.degrees(store.isRefreshing ? 360 : 0))
                        .animation(
                            store.isRefreshing
                                ? .linear(duration: 1.0).repeatForever(autoreverses: false)
                                : .default,
                            value: store.isRefreshing
                        )
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .disabled(store.isRefreshing)
                .help("Refresh all accounts now")

                Button {
                    showingSettings = true
                } label: {
                    Image(systemName: "gearshape")
                        .font(.system(size: 11.5, weight: .medium))
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Settings & Accounts")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            // All Provider Cards — full view with no scrolling
            if store.summaries.isEmpty {
                emptyState
            } else {
                VStack(spacing: 7) {
                    ForEach(store.summaries) { summary in
                        ProviderCardView(
                            summary: summary,
                            metricMode: store.config.metricMode,
                            weightedPooling: store.config.weightedPooling
                        )
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
            }

            Divider()

            // Footer
            HStack {
                Text("\(store.enabledAccounts.count) account\(store.enabledAccounts.count == 1 ? "" : "s") monitored")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
                .font(.system(size: 10.5))
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.system(size: 24))
                .foregroundStyle(.secondary)
            Text("No enabled accounts")
                .font(.system(size: 12.5, weight: .semibold))
            Text("Open Settings to turn on discovered accounts or add custom profile paths.")
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 20)
            Button("Open Settings") {
                showingSettings = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 32)
    }
}
