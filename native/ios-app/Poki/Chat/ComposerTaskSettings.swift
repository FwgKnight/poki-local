import SwiftUI

private extension VerticalAlignment {
    private enum ApprovalTitleCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions[VerticalAlignment.center]
        }
    }

    static let approvalTitleCenter = VerticalAlignment(ApprovalTitleCenter.self)
}

/// The model button under the message opens this sheet: the models of every account set up, grouped by
/// account, then how Poki asks before it acts. It uses the same settings as Poki's profile and Settings.
struct ComposerTaskSettings: View {
    enum Kind: String, Identifiable {
        case model

        var id: Self { self }

        var title: LocalizedStringResource { "Model" }

        static var simulatorPreview: Self? {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-pokiShowComposerModelSheet") { return .model }
            #endif
            return nil
        }
    }

    struct ModelSelection: Equatable {
        let provider: ModelProvider
        let id: String

        static var simulatorPreview: Self? {
            #if DEBUG && targetEnvironment(simulator)
            if ProcessInfo.processInfo.arguments.contains("-pokiComposerModelPreview"),
               let first = ModelProvider.chatgpt.models.first {
                return Self(provider: .chatgpt, id: first.id)
            }
            #endif
            return nil
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("pokiLocal.debugTrace") private var diagnosticMode = false
    @State private var showingDiagnostics = false
    @State private var contentHeight: CGFloat?
    @State private var modelVersion = ModelKeys.saved
    @ScaledMetric(relativeTo: .body) private var approvalIconSize = 22.0
    let kind: Kind
    @Binding var previewSelection: ModelSelection?
    let openModelSetup: () -> Void

    var body: some View {
        NavigationStack {
            List {
                modelOptions
                approvalOptions
                diagnosticOptions
            }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                ceil(geometry.contentSize.height + geometry.contentInsets.top)
            } action: { _, height in
                if height > 0 { contentHeight = height }
            }
            .environment(\.defaultMinListRowHeight, 44)
            .settingsPage()
            .navigationTitle(AppLocalization.text(kind.title))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .accessibilityIdentifier("composer.settings.close")
                }
            }
        }
        .presentationDetents([contentHeight.map { .height($0) } ?? .medium])
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $showingDiagnostics) { ChatTraceView() }
        .onReceive(NotificationCenter.default.publisher(for: ModelKeys.changed)) { _ in
            modelVersion = ModelKeys.saved
        }
    }

    private var diagnosticOptions: some View {
        Section {
            Toggle("Debug mode", isOn: $diagnosticMode)
                .accessibilityIdentifier("composer.debug.toggle")
            Button("View chat diagnostics", systemImage: "list.bullet.rectangle") {
                showingDiagnostics = true
            }
        } header: {
            Text("Diagnostics").settingsHeader()
        } footer: {
            Text("Critical local inference events are always recorded. Debug mode adds detailed task and tool events. No prompts, raw reasoning, typed text or screenshots are included in this trace.").settingsFooter()
        }
    }

    private var approvalOptions: some View {
        Section {
            ForEach(ApprovalClassifier.Mode.allCases) { mode in
                let selected = model.approvalMode == mode
                Button {
                    model.approvalMode = mode
                    dismiss()
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(alignment: .approvalTitleCenter, spacing: 12) {
                            mode.composerIcon(size: approvalIconSize)
                                .frame(minWidth: approvalIconSize + 2)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: mode.title)
                                    .alignmentGuide(.approvalTitleCenter) { $0[VerticalAlignment.center] }
                                if !typeSize.isAccessibilitySize {
                                    approvalDescription(for: mode)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            selectionMark(selected)
                        }
                        if typeSize.isAccessibilitySize {
                            approvalDescription(for: mode)
                        }
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("composer.approval.\(mode.rawValue)")
            }
        } header: {
            Text("Approvals").settingsHeader()
        } footer: {
            Text(ApprovalCopy.alwaysConfirm).settingsFooter()
        }
        .sensoryFeedback(.selection, trigger: model.approvalMode)
    }

    private func approvalDescription(for mode: ApprovalClassifier.Mode) -> some View {
        Text(mode.composerDescription)
            .font(.allo(.subheadline))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private var modelOptions: some View {
        let _ = modelVersion
        let storage = model.storage
        let localChoices = LocalModels.available(for: .chat)
        let providers = ModelProvider.allCases.filter {
            ModelAccounts.isSetUp($0, storage: storage) && ModelAccounts.canChat($0)
        }
        if previewSelection == nil { localModels(localChoices, storage: storage) }
        #if DEBUG && targetEnvironment(simulator)
        if previewSelection != nil {
            modelGroup(AppLocalization.text(LocalizedStringResource("ChatGPT Subscription")),
                       provider: .chatgpt, choices: ModelProvider.chatgpt.models)
            modelGroup("DeepSeek API", provider: .deepseek, choices: ModelProvider.deepseek.models)
        } else {
            configuredModels(providers, storage: storage)
        }
        #else
        configuredModels(providers, storage: storage)
        #endif
        Section {
            Button(action: openModelSetup) {
                Label("Add Model", systemImage: "plus")
                    .labelStyle(.titleAndIcon)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("composer.model.setup")
        } footer: {
            if providers.isEmpty, localChoices.isEmpty, previewSelection == nil {
                Text("Choose a downloaded local model or add a model account before Poki can reply.")
                    .settingsFooter()
            }
        }
    }

    /// The composer and Settings use the same route selection. A visible but unavailable
    /// download never changes the active model or silently replaces its weights.
    @ViewBuilder private func localModels(_ available: [LocalModel], storage: PokiStorage) -> some View {
        if BacktapeModel.offered {
            Section {
                ForEach(BacktapeModel.choices) { choice in
                    let pick = LocalModel.downloaded(choice.id)
                    let ready = available.contains(pick)
                    let selected = ModelPicks.current(.chat, storage: storage) == .local(pick)
                    let downloaded = BacktapeModel.shared.ready && BacktapeModel.shared.choice.id == choice.id
                    Button {
                        if ready {
                            ModelPicks.pick(.local(pick), for: .chat, storage: storage)
                            dismiss()
                        } else {
                            openModelSetup()
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: choice.name)
                                if ready {
                                    Text("Downloaded · On this iPhone").font(.caption).foregroundStyle(.secondary)
                                } else if downloaded {
                                    Text("Enable for Chat in Models").font(.caption).foregroundStyle(.secondary)
                                } else {
                                    Text("Not downloaded").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 8)
                            selectionMark(selected)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("composer.model.local.\(choice.id)")
                }
            } header: {
                Text("Local").settingsHeader()
            }
        }
    }

    private func configuredModels(_ providers: [ModelProvider], storage: PokiStorage) -> some View {
        ForEach(providers) { provider in
            let choices = ModelCatalog.available(provider, storage: storage)
            if provider == .custom {
                ForEach(CustomProviders.all(in: storage)) { custom in
                    let entries = choices.compactMap { choice -> ChatModelChoice? in
                        guard let selection = CustomProviders.parse(choice.id), selection.provider == custom.id else { return nil }
                        return ChatModelChoice(id: choice.id, name: selection.model, shortName: choice.shortName)
                    }
                    modelGroup(custom.displayName, provider: provider, choices: entries)
                }
            } else {
                modelGroup(provider.name, provider: provider, choices: choices)
            }
        }
    }

    @ViewBuilder private func modelGroup(_ title: String, provider: ModelProvider, choices: [ChatModelChoice]) -> some View {
        if !choices.isEmpty {
            let storage = model.storage
            let current = previewSelection ?? ModelSelection(
                provider: ModelKeys.selectedProvider(in: storage), id: ModelKeys.selectedModel(in: storage)
            )
            Section {
                ForEach(choices) { choice in
                    let selection = ModelSelection(provider: provider, id: choice.id)
                    let selected = selection == current
                    Button {
                        guard !selected else { return }
                        if previewSelection != nil {
                            previewSelection = selection
                        } else {
                            ModelPicks.pick(.account(provider, choice.id), for: .chat, storage: storage)
                        }
                        dismiss()
                    } label: {
                        HStack {
                            Text(verbatim: choice.shortName)
                            Spacer(minLength: 8)
                            selectionMark(selected)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("composer.model.\(provider.rawValue).\(choice.id)")
                }
            } header: {
                Text(verbatim: title).settingsHeader()
            }
        }
    }

    private func selectionMark(_ selected: Bool) -> some View {
        Image(systemName: "checkmark")
            .font(.body.weight(.semibold))
            .foregroundStyle(Tint.blueText)
            .opacity(selected ? 1 : 0)
            .accessibilityHidden(true)
    }
}

extension ApprovalClassifier.Mode {
    @ViewBuilder func composerIcon(size: CGFloat) -> some View {
        switch self {
        case .reply:
            Image(systemName: "hand.raised")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.secondary)
        case .confirm:
            Image(systemName: "checkmark.circle")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(.secondary)
        case .off:
            Image(systemName: "exclamationmark.shield")
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(Tint.red)
        }
    }

    fileprivate var composerDescription: LocalizedStringKey {
        switch self {
        case .reply: "Poki asks in the chat and proceeds after you reply."
        case .confirm: "Tap Allow or Don’t Allow in the Live Activity, a notification, or Poki."
        case .off: "Optional steps run automatically without asking."
        }
    }
}


/// Read-only, live view of the trace; the existing AppLog persists the last events across launches.
private struct ChatTraceView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var log = AppLog.shared
    @State private var validation: Task<Void, Never>?
    @State private var isolation: Task<Void, Never>?
    @State private var isolationStage = "all"
    @State private var isolationResult = "Not run this session"
    @State private var validationResult = "Not tested this session"
    @State private var repetitions = 1
    @State private var confirmClearMetrics = false

    var body: some View {
        NavigationStack {
            List {
                Section("Device information") {
                    Text(BacktapeModel.deviceSummary).font(.caption.monospaced())
                    Text(BacktapeModel.resources).font(.caption.monospaced())
                }
                Section("Local inference") {
                    Text("Model: \(BacktapeModel.shared.choice.name)")
                    Text("Revision: \(BacktapeModel.shared.choice.revision)").font(.caption.monospaced())
                    let audit = BacktapeModel.shared.fileAudit
                    Text("Files: \(audit.matchingFiles)/\(audit.totalFiles) size-checked")
                    Text(audit.complete ? "Download complete; inference compatibility requires testing." : "Download incomplete or unavailable.")
                        .font(.caption)
                    Picker("Math checks", selection: $repetitions) {
                        Text("Quick (1)").tag(1)
                        Text("Repeat (3)").tag(3)
                        Text("Repeat (5)").tag(5)
                    }.disabled(validation != nil)
                    Text(validationResult).foregroundStyle(.secondary)
                    if let last = log.validations.last(where: { $0.model == BacktapeModel.shared.choice.id }) {
                        Text("Saved test: \(last.passedChecks)/\(last.requestedChecks) math • tool: \(last.toolCheck) • \(last.outcome)")
                        Text("Revision: \(last.revision) • build \(last.build)").font(.caption)
                        Text(last.date, style: .date).font(.caption)
                    }
                    if validation != nil {
                        Button("Cancel validation", role: .cancel) { validation?.cancel() }
                    } else {
                        Button("Validate downloaded model") {
                            validationResult = "Testing locally…"
                            let count = repetitions
                            validation = Task { @MainActor in
                                validationResult = await BacktapeModel.shared.validateLocalModel(repetitions: count)
                                validation = nil
                            }
                        }.disabled(!BacktapeModel.shared.ready)
                    }
                    Text("Use /chat for lightweight conversation or /act for phone tasks. Validation tests chat and tool-call format without executing a tool.").font(.caption)
                }
                Section("Inference isolation") {
                    Text("Runs the 12 diagnostic stages in order, or one stage alone: config, tokenizer, real token count, weights, allocation, prefill, single token, multi token, GPU sync, decode, streaming, unload. No tools or network.").font(.caption)
                    Picker("Isolation stage", selection: $isolationStage) {
                        Text("All stages").tag("all")
                        ForEach(LocalInferenceIsolationStage.allCases, id: \.rawValue) { stage in
                            Text(stage.rawValue).tag(stage.rawValue)
                        }
                    }.disabled(isolation != nil)
                    if isolation != nil {
                        Button("Cancel isolation", role: .cancel) { isolation?.cancel() }
                    } else {
                        Button(isolationStage == "all" ? "Run inference isolation" : "Run stage \(isolationStage)") {
                            isolationResult = "Testing locally…"
                            let stage = isolationStage == "all" ? nil : LocalInferenceIsolationStage(rawValue: isolationStage)
                            isolation = Task { @MainActor in
                                isolationResult = await BacktapeModel.shared.isolationReport(stage: stage)
                                isolation = nil
                            }
                        }.disabled(!BacktapeModel.shared.ready)
                    }
                    Text(isolationResult).font(.caption.monospaced()).textSelection(.enabled)
                }
                Section("Inference history") {
                    if log.historyStorageError { Text("Diagnostics storage failed. Export available records before closing.").foregroundStyle(.red) }
                    if log.inferenceRecords.isEmpty { Text("No inference records yet.").foregroundStyle(.secondary) }
                    ForEach(Array(log.inferenceRecords.reversed().prefix(10))) { record in
                        VStack(alignment: .leading, spacing: 4) {
                            Text("\(record.model) • \(record.route) • \(record.outcome.rawValue)")
                            Text(record.started, style: .time)
                            Text("Last stage: \(record.stage.rawValue) • build \(record.build)")
                            if let code = record.failureCode { Text("Code: \(code)") }
                            Text("Lowest sampled headroom: \(record.minimumHeadroomBytes / 1_048_576) MiB • thermal: \(record.maximumThermalState)")
                            if let peak = record.peakMLXBytes { Text("MLX peak: \(peak / 1_048_576) MiB") }
                            if let prompt = record.promptTokens, let output = record.generatedTokens {
                                Text("Tokens: \(prompt) input / \(output) output")
                            }
                            if let first = record.firstOutputSeconds { Text("First output: \(first, specifier: "%.2f") s") }
                            if let speed = record.tokensPerSecond { Text("Decode: \(speed, specifier: "%.2f") tok/s") }
                            if let elapsed = record.elapsedSeconds { Text("Elapsed: \(elapsed, specifier: "%.2f") s") }
                        }.font(.caption.monospaced()).textSelection(.enabled)
                    }
                    ShareLink(item: log.inferenceHistoryJSON) { Label("Export inference metrics (JSON)", systemImage: "square.and.arrow.up") }
                        .disabled(log.inferenceRecords.isEmpty)
                    ShareLink(item: log.inferenceHistoryCSV) { Label("Export inference metrics (CSV)", systemImage: "square.and.arrow.up") }
                        .disabled(log.inferenceRecords.isEmpty)
                    ShareLink(item: log.inferenceReportText) { Label("Export diagnostics report (TXT)", systemImage: "square.and.arrow.up") }
                        .disabled(log.inferenceRecords.isEmpty)
                    Button("Clear inference history", role: .destructive) { confirmClearMetrics = true }
                        .disabled(log.inferenceRecords.isEmpty)
                    Text("Inference success does not prove a phone action succeeded. An interrupted record does not identify the OS termination reason.").font(.caption)
                }
                Section {
                    if log.traceLines.isEmpty {
                        Text("No events yet. Enable Debug mode, then send a task.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(Array(log.traceLines.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                    }
                } footer: {
                    Text("If Poki closed unexpectedly, the last saved event may identify the stage where it stopped. An unfinished task does not prove a crash.")
                }
            }
            .confirmationDialog("Clear saved inference metrics?", isPresented: $confirmClearMetrics, titleVisibility: .visible) {
                Button("Clear saved metrics", role: .destructive) { log.clearInferenceHistory() }
                Button("Cancel", role: .cancel) {}
            }
            .onDisappear { validation?.cancel(); isolation?.cancel() }
            .navigationTitle("Chat diagnostics")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItemGroup(placement: .primaryAction) {
                    ShareLink(item: log.traceLines.joined(separator: "\n")) {
                        Label("Share trace", systemImage: "square.and.arrow.up")
                    }.disabled(log.traceLines.isEmpty)
                    Button("Clear", role: .destructive) { log.clearTrace() }
                        .disabled(log.traceLines.isEmpty)
                }
            }
        }
    }
}
