import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    let onClose: () -> Void

    @State private var newProvider: ProviderKind = .claude
    @State private var newLabel: String = ""
    @State private var newPath: String = "~/.claude-"
    @State private var newWeight: Double = 1.0
    @State private var showAddForm: Bool = false

    private let refreshChoices = [60, 120, 180, 300, 600]
    private let weightChoices: [Double] = [1, 5, 20]

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack {
                Button(action: onClose) {
                    Label("Back", systemImage: "chevron.left")
                        .font(.system(size: 12, weight: .medium))
                }
                .buttonStyle(.plain)
                Spacer()
                Text("Settings")
                    .font(.system(size: 13, weight: .semibold))
                Spacer()
                Button("Rescan") {
                    store.rescanLocalAccounts()
                }
                .font(.system(size: 11, weight: .medium))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // Display Section
                    VStack(alignment: .leading, spacing: 8) {
                        Text("DISPLAY")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)

                        HStack {
                            Text("Menu Bar")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.config.menuBarMode },
                                set: { val in store.updateConfig { $0.menuBarMode = val } }
                            )) {
                                ForEach(MenuBarDisplayMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 150)
                        }

                        HStack {
                            Text("Metric")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.config.metricMode },
                                set: { val in store.updateConfig { $0.metricMode = val } }
                            )) {
                                ForEach(MeterMetricMode.allCases) { mode in
                                    Text(mode.label).tag(mode)
                                }
                            }
                            .pickerStyle(.segmented)
                            .frame(width: 150)
                        }

                        HStack {
                            Text("Refresh Every")
                                .font(.system(size: 12))
                            Spacer()
                            Picker("", selection: Binding(
                                get: { store.config.refreshIntervalSeconds },
                                set: { val in
                                    store.updateConfig { $0.refreshIntervalSeconds = val }
                                    store.restartTimer()
                                }
                            )) {
                                ForEach(refreshChoices, id: \.self) { secs in
                                    Text("\(secs / 60)m").tag(secs)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 90)
                        }

                        Toggle(isOn: Binding(
                            get: { store.config.weightedPooling },
                            set: { val in store.updateConfig { $0.weightedPooling = val } }
                        )) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Weight combined pool by plan tier")
                                    .font(.system(size: 12))
                                Text("e.g., Max 20x counts 4× a Max 5x account")
                                    .font(.system(size: 10))
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .toggleStyle(.switch)
                        .controlSize(.small)
                    }
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10))

                    // Accounts Section
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("ACCOUNTS (\(store.config.accounts.count))")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button {
                                showAddForm.toggle()
                            } label: {
                                Label(showAddForm ? "Cancel" : "Add", systemImage: showAddForm ? "xmark" : "plus")
                                    .font(.system(size: 11, weight: .medium))
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        if showAddForm {
                            addAccountForm
                        }

                        ForEach(Array(store.config.accounts.enumerated()), id: \.element.id) { index, acct in
                            HStack(spacing: 8) {
                                Toggle("", isOn: Binding(
                                    get: { store.config.accounts[index].enabled },
                                    set: { val in
                                        store.updateConfig({ $0.accounts[index].enabled = val }, triggerRefresh: val)
                                    }
                                ))
                                .labelsHidden()
                                .toggleStyle(.checkbox)

                                VStack(alignment: .leading, spacing: 1) {
                                    HStack(spacing: 5) {
                                        Text(acct.provider.displayName)
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(acct.provider.accentColor)
                                        Text(acct.label)
                                            .font(.system(size: 12, weight: .medium))
                                    }
                                    Text(acct.subtitle ?? acct.configPath ?? "")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer()

                                if acct.provider == .claude || acct.provider == .codex {
                                    Picker("", selection: Binding(
                                        get: { store.config.accounts[index].weight },
                                        set: { val in store.updateConfig { $0.accounts[index].weight = val } }
                                    )) {
                                        ForEach(weightChoices, id: \.self) { w in
                                            Text("\(Int(w))×").tag(w)
                                        }
                                    }
                                    .labelsHidden()
                                    .frame(width: 58)
                                }

                                Button {
                                    store.updateConfig { $0.accounts.remove(at: index) }
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.vertical, 3)
                        }
                    }
                    .padding(10)
                    .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10))

                    // Config file button
                    HStack {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([AppConfig.configFileURL])
                        } label: {
                            Label("Reveal config.json", systemImage: "folder")
                                .font(.system(size: 11))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)

                        Spacer()

                        Text("~/.config/headroom/config.json")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(12)
            }
        }
    }

    private var addAccountForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Picker("Provider", selection: $newProvider) {
                    ForEach(ProviderKind.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }
                .labelsHidden()
                .onChange(of: newProvider) { _, next in
                    switch next {
                    case .claude: newPath = "~/.claude-"
                    case .codex: newPath = "~/.codex-"
                    case .cursor: newPath = "keychain:cursor-access-token"
                    case .antigravity: newPath = "~/.gemini/antigravity/oauth_creds.json"
                    }
                }

                TextField("Label (e.g. Work)", text: $newLabel)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11))
            }

            HStack {
                TextField("Profile directory or credentials path", text: $newPath)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 11, design: .monospaced))

                Button("Save") {
                    let cleanLabel = newLabel.trimmingCharacters(in: .whitespacesAndNewlines)
                    let cleanPath = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanLabel.isEmpty, !cleanPath.isEmpty else { return }
                    let newAccount = AccountConfig(
                        id: "\(newProvider.rawValue):\(UUID().uuidString.prefix(8))",
                        provider: newProvider,
                        label: cleanLabel,
                        configPath: cleanPath,
                        weight: newWeight,
                        enabled: true
                    )
                    store.updateConfig({ $0.accounts.append(newAccount) }, triggerRefresh: true)
                    newLabel = ""
                    showAddForm = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}
