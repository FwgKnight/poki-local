import SwiftUI

// Turn 13 UI wiring (source only, IMPLEMENTED_UNVERIFIED). New screens are additive; every new
// flag defaults off, so today's screens behave as before.

/// Settings › Models › Local › Local AI.
struct LocalAISettingsView: View {
    @State private var status: LocalAISettingsStatus
    @State private var setting: LocalContextSetting
    @State private var customText: String
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let loaded = LocalContextSetting.load(from: defaults)
        _setting = State(initialValue: loaded)
        if case .custom(let value) = loaded { _customText = State(initialValue: String(value)) }
        else { _customText = State(initialValue: "4096") }
        _status = State(initialValue: LocalAISettings.status(defaults: defaults))
    }

    private static let manualOptions: [LocalContextSetting] = [
        .automatic, .tokens4096, .tokens8192, .tokens16384, .tokens32768,
    ]

    private static func tag(_ setting: LocalContextSetting) -> String {
        if case .custom = setting { return "custom" }
        return setting.encoded
    }

    var body: some View {
        Form {
            Section {
                Picker("Context capacity", selection: Binding(
                    get: { Self.tag(setting) },
                    set: { raw in
                        if raw == "custom" {
                            if let value = Int(customText), value >= 1_024 {
                                setting = .custom(min(value, 131_072))
                            } else {
                                setting = .custom(4_096)
                            }
                        } else {
                            setting = LocalContextSetting.parse(raw)
                        }
                        setting.save(to: defaults)
                        refresh()
                    })) {
                    ForEach(Self.manualOptions, id: \.encoded) { option in
                        Text(option.title).tag(option.encoded)
                    }
                    Text("Custom").tag("custom")
                }
                .accessibilityIdentifier("local.ai.context")

                if case .custom = setting {
                    HStack {
                        TextField("Custom tokens", text: $customText)
                            .keyboardType(.numberPad)
                        Button("Apply") {
                            if let value = Int(customText), value >= 1_024 {
                                setting = .custom(min(value, 131_072))
                            } else {
                                setting = .custom(4_096)
                            }
                            setting.save(to: defaults)
                            refresh()
                        }
                    }
                }

                LabeledContent("Chosen capacity", value: status.contextTitle)
                Text(status.contextSummary).font(.footnote).foregroundStyle(.secondary)
                Text("Why: \(status.contextReason)").font(.footnote).foregroundStyle(.secondary)
            } header: {
                Text("Context capacity")
            } footer: {
                Text("Automatic picks a safe size from the model and memory. Manual sizes are 4,096, 8,192, 16,384 and 32,768 tokens.")
            }

            Section {
                LabeledContent("Model", value: status.modelName)
                if !status.modelRevision.isEmpty {
                    LabeledContent("Revision", value: String(status.modelRevision.prefix(12)))
                }
                LabeledContent("Model storage used", value: status.storageText)
                LabeledContent("Status", value: status.modelReady ? "Downloaded" : "Not downloaded")
            } header: {
                Text("Model storage")
            }

            Section {
                ForEach(status.flags) { flag in
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: flag.isOn ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(flag.isOn ? Color.green : Color.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(flag.title).font(.body)
                            Text(flag.detail).font(.caption).foregroundStyle(.secondary)
                            Text(flag.id).font(.caption2.monospaced()).foregroundStyle(.tertiary)
                        }
                        Spacer()
                        Text(flag.isOn ? "On" : "Off").font(.caption).foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Local features")
            } footer: {
                Text("New features are off by default. The rows show each stored preference and whether it is on now.")
            }

            if LocalKnowledgeFlags.enabled() {
                Section {
                    NavigationLink { LocalKnowledgeBackupView() } label: {
                        Label("Knowledge Backup", systemImage: "archivebox")
                    }
                    .accessibilityIdentifier("local.ai.knowledge")
                } header: {
                    Text("Knowledge")
                } footer: {
                    Text("Export to the Files app, import, and restore checkpoints. Secrets are refused.")
                }
            }

            Section {
                Label(status.deviceOnlyLine, systemImage: "lock.iphone")
                    .font(.footnote)
            } footer: {
                Text(status.deviceOnlyLine)
            }
        }
        .navigationTitle("Local AI")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refresh() }
    }

    private func refresh() {
        let model = BacktapeModel.shared
        let decision = model.currentContextPlan()
        status = LocalAISettings.status(
            defaults: defaults,
            choiceName: model.choice.name,
            choiceRevision: model.choice.revision,
            choiceBytes: model.choice.bytes,
            ready: model.ready,
            decision: decision)
    }
}

/// Confirmation sheet shown from chat when a tool needs the owner's answer. Shows the exact
/// action, the arguments and approve or refuse.
struct LocalApprovalConfirmationSheet: View {
    let details: LocalApprovalConfirmation
    let approve: () -> Void
    let refuse: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Action") {
                    Text(details.action)
                        .font(.body)
                }
                Section("App") {
                    Text(details.app)
                }
                Section("Arguments") {
                    Text(details.arguments)
                        .font(.footnote.monospaced())
                        .textSelection(.enabled)
                }
                if let expires = details.expires {
                    Section("Expires") {
                        Text(expires, style: .time)
                    }
                }
                Section {
                    Button("Approve") { approve(); dismiss() }
                        .accessibilityIdentifier("local.confirm.approve")
                    Button("Refuse", role: .destructive) { refuse(); dismiss() }
                        .accessibilityIdentifier("local.confirm.refuse")
                }
            }
            .navigationTitle("Confirm Tool Action")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
            }
        }
    }
}

/// One labelled math block, used to keep the engine answer and the model text apart.
struct LocalMathBlockView: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(text).font(.footnote.monospaced()).textSelection(.enabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
