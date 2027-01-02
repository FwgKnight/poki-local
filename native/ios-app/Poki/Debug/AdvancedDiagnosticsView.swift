import SwiftUI

/// Advanced Diagnostics Center, first sections. These sections use existing metadata only:
/// device summary, app build, model audit, error taxonomy, record filter, comparison and a
/// metadata-only bundle export. Live graphs, native GPU/CPU counters and crash bundles are
/// still planned and need native instrumentation.
struct AdvancedDiagnosticsView: View {
    @State private var log = AppLog.shared
    @State private var outcomeFilter = "all"
    @State private var firstID = ""
    @State private var secondID = ""

    private let outcomes = ["all", "succeeded", "emptyOutput", "refused", "cancelled", "failed", "interrupted", "running"]

    private var allRecords: [LocalInferenceRecord] { Array(log.inferenceRecords.reversed()) }
    private var records: [LocalInferenceRecord] {
        allRecords.filter { outcomeFilter == "all" || $0.outcome.rawValue == outcomeFilter }
    }
    private var first: LocalInferenceRecord? {
        allRecords.first { $0.id.uuidString == firstID } ?? allRecords.first
    }
    private var second: LocalInferenceRecord? {
        allRecords.first { $0.id.uuidString == secondID } ?? allRecords.dropFirst().first
    }

    var body: some View {
        List {
            Section("Application and device") {
                Text(deviceInfo).font(.caption.monospaced()).textSelection(.enabled)
                Text(BacktapeModel.deviceSummary).font(.caption.monospaced()).textSelection(.enabled)
                Text(BacktapeModel.resources).font(.caption.monospaced()).textSelection(.enabled)
            }
            Section("Local model and profiles") {
                let model = BacktapeModel.shared
                let audit = model.fileAudit
                Text("Model: \(model.choice.name)").font(.caption)
                Text("Revision: \(model.choice.revision)").font(.caption.monospaced()).textSelection(.enabled)
                Text("Files: \(audit.matchingFiles)/\(audit.totalFiles) size-checked, complete: \(audit.complete ? "yes" : "no")").font(.caption)
                Text("Context profiles: " + LocalContextProfile.allCases.map { "\($0.rawValue) \($0.inputTokenLimit)" }.joined(separator: ", ")).font(.caption)
                Text("Use Chat diagnostics to run validation or the inference isolation stages.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Diagnostics bundle") {
                ShareLink(item: log.diagnosticsBundleText) {
                    Label("Export diagnostics bundle (TXT)", systemImage: "square.and.arrow.up")
                }
                Text("Includes app build, device, model audit, error summary, telemetry CSV/JSON, validations and metadata trace. Leaves out conversations, prompts, replies, screenshots and credentials by default.").font(.caption).foregroundStyle(.secondary)
            }
            Section("Error taxonomy") {
                ForEach(LocalInferenceErrorKind.allCases, id: \.rawValue) { kind in
                    DisclosureGroup(kind.rawValue) {
                        Text(kind.troubleshooting).font(.caption).foregroundStyle(.secondary)
                    }.font(.caption.monospaced())
                }
            }
            Section("Inference records") {
                Picker("Outcome", selection: $outcomeFilter) {
                    ForEach(outcomes, id: \.self) { Text($0).tag($0) }
                }
                if records.isEmpty {
                    Text("No matching records.").foregroundStyle(.secondary)
                }
                ForEach(records) { record in
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(record.model) • \(record.route) • \(record.outcome.rawValue) • \(record.stage.rawValue)").font(.caption.monospaced())
                        Text(record.started, style: .time).font(.caption)
                        if let code = record.failureCode {
                            let kind = LocalInferenceErrorKind.classify(failureCode: code)
                            Text("Code: \(code) → \(kind.rawValue)").font(.caption.monospaced())
                            Text(kind.troubleshooting).font(.caption).foregroundStyle(.secondary)
                        }
                        if let elapsed = record.elapsedSeconds { Text("Elapsed: \(elapsed, specifier: "%.2f") s").font(.caption) }
                        if let speed = record.tokensPerSecond { Text("Speed: \(speed, specifier: "%.2f") tok/s").font(.caption) }
                        if let profile = record.contextProfile { Text("Profile: \(profile)").font(.caption) }
                    }
                    .textSelection(.enabled)
                }
            }
            Section("Compare two records") {
                if allRecords.count < 2 {
                    Text("Need at least two inference records to compare.").foregroundStyle(.secondary)
                } else {
                    Picker("First record", selection: $firstID) {
                        ForEach(allRecords) { record in Text(label(record)).tag(record.id.uuidString) }
                    }
                    Picker("Second record", selection: $secondID) {
                        ForEach(allRecords) { record in Text(label(record)).tag(record.id.uuidString) }
                    }
                    if let first, let second {
                        Text(LocalInferenceComparison.compare(first, second).summary)
                            .font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
            }
        }
        .navigationTitle("Advanced Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if firstID.isEmpty { firstID = allRecords.first?.id.uuidString ?? "" }
            if secondID.isEmpty { secondID = allRecords.dropFirst().first?.id.uuidString ?? "" }
        }
    }

    private var deviceInfo: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let build = info["CFBundleVersion"] as? String ?? "?"
        return "Poki \(version) (\(build))"
    }

    private func label(_ record: LocalInferenceRecord) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return "\(formatter.string(from: record.started)) \(record.model) \(record.outcome.rawValue)"
    }
}
