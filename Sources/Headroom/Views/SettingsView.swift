import AppKit
import SwiftUI

struct SettingsView: View {
    @ObservedObject var store: UsageStore
    let onClose: () -> Void

    @State private var newProvider: ProviderKind = .claude
    @State private var newLabel: String = ""
    @State private var newPath: String = "~/.claude-"
    @State private var newWeight: Double = 1.0
    @State private var newAPIKey: String = ""
    @State private var newBalanceAnchor: String = ""
    @State private var showAddForm: Bool = false

    @State private var hasClaudePool = false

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

                    if hasClaudePool {
                        VStack(alignment: .leading, spacing: 8) {
                            Text("CLAUDE POOL")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(.secondary)

                            Toggle(isOn: Binding(
                                get: { store.config.prioritizePoolByReset == true },
                                set: { store.setPoolPrioritization($0) }
                            )) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("Use the account that resets soonest")
                                        .font(.system(size: 12))
                                    Text(store.poolStatus ?? "New threads only; active threads stay put")
                                        .font(.system(size: 10))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .toggleStyle(.switch)
                            .controlSize(.small)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 10))
                    }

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

                                if acct.provider.isBalanceBased {
                                    TextField("Full", text: anchorBinding(index))
                                        .textFieldStyle(.roundedBorder)
                                        .font(.system(size: 10, design: .monospaced))
                                        .frame(width: 56)
                                        .help("Balance that counts as a full meter (e.g. your usual top-up)")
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
        .onAppear { hasClaudePool = PoolPrioritizer().logins().count > 1 }
    }

    private func anchorBinding(_ index: Int) -> Binding<String> {
        Binding(
            get: {
                guard store.config.accounts.indices.contains(index),
                      let anchor = store.config.accounts[index].balanceAnchor else { return "" }
                return String(format: "%.0f", anchor)
            },
            set: { raw in
                guard store.config.accounts.indices.contains(index) else { return }
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                let value = Double(trimmed)
                store.updateConfig {
                    $0.accounts[index].balanceAnchor = (value ?? 0) > 0 ? value : nil
                }
            }
        )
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
                    case .deepseek: newPath = "t3:deepseek"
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
                    var cleanPath = newPath.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !cleanLabel.isEmpty, !cleanPath.isEmpty else { return }

                    // A pasted DeepSeek key goes to the macOS Keychain, never to config.json.
                    let pastedKey = newAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
                    if newProvider == .deepseek, !pastedKey.isEmpty {
                        KeychainHelper.saveGenericPassword(
                            service: DeepSeekAdapter.defaultKeychainService,
                            value: pastedKey
                        )
                        cleanPath = "keychain:\(DeepSeekAdapter.defaultKeychainService)"
                    }

                    let anchor = Double(newBalanceAnchor.trimmingCharacters(in: .whitespacesAndNewlines))

                    let newAccount = AccountConfig(
                        id: "\(newProvider.rawValue):\(UUID().uuidString.prefix(8))",
                        provider: newProvider,
                        label: cleanLabel,
                        configPath: cleanPath,
                        weight: newWeight,
                        enabled: true,
                        balanceAnchor: newProvider.isBalanceBased ? ((anchor ?? 0) > 0 ? anchor : nil) : nil
                    )
                    store.updateConfig({ $0.accounts.append(newAccount) }, triggerRefresh: true)
                    newLabel = ""
                    newAPIKey = ""
                    newBalanceAnchor = ""
                    showAddForm = false
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }

            if newProvider == .deepseek {
                HStack {
                    SecureField("DeepSeek API key (leave empty to use T3's key)", text: $newAPIKey)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))

                    TextField("Full balance", text: $newBalanceAnchor)
                        .textFieldStyle(.roundedBorder)
                        .font(.system(size: 11, design: .monospaced))
                        .frame(width: 90)
                        .help("Optional: balance that counts as 100% for the meter")
                }
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 8))
    }
}
