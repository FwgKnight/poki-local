import SwiftUI
import UIKit

/// Advanced Diagnostics Center, sections that need no native instrumentation.
/// Data comes from existing metadata only; unavailable counters say so plainly.
struct AdvancedDiagnosticsView: View {
    @State private var log = AppLog.shared
    @State private var outcomeFilter = "all"
    @State private var firstID = ""
    @State private var secondID = ""
    @State private var zipURL: URL?
    @State private var zipError = false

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
            Section("Cloud inference") {
                NavigationLink {
                    CloudInferenceDiagnosticsView()
                } label: {
                    Label("Cloud inference diagnostics", systemImage: "cloud")
                }
                Text("Shows auth method, requested and serving model, reasoning, metering status (verified only from server data), latency, routing and fallbacks. Never labels low as Instant.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Local AI request") {
                DisclosureGroup("Structured request record") {
                    ForEach(LocalRequestDiagnosticsStore.shared.requestLines(), id: \.self) { line in
                        Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                DisclosureGroup("Prompt token table") {
                    ForEach(LocalRequestDiagnosticsStore.shared.promptTokenRows(), id: \.self) { line in
                        Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                DisclosureGroup("Context capacity and why") {
                    ForEach(LocalRequestDiagnosticsStore.shared.capacityLines(), id: \.self) { line in
                        Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                DisclosureGroup("Timing timeline (ms per stage)") {
                    ForEach(LocalRequestDiagnosticsStore.shared.timelineLines(), id: \.self) { line in
                        Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                }
                DisclosureGroup("Math route for the last request") {
                    ForEach(LocalRequestDiagnosticsStore.shared.mathLines(), id: \.self) { line in
                        Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    if let math = LocalRequestDiagnosticsStore.shared.math {
                        LocalMathBlockView(title: "Engine answer", text: math.engineAnswer ?? "(none)")
                        LocalMathBlockView(title: "Model text", text: math.modelText ?? "(none)")
                    }
                }
            }
            Section("Diagnostics sections") {
                ForEach(LocalDiagnosticsSections.build(sectionInput)) { section in
                    DisclosureGroup {
                        ForEach(section.lines, id: \.self) { line in
                            Text(verbatim: line).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    } label: {
                        HStack {
                            Text(section.title)
                            Spacer()
                            Text(section.status).font(.caption2.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Section("Diagnostic exports") {
                ShareLink(item: log.diagnosticsBundleText) {
                    Label("Export diagnostics report (TXT)", systemImage: "doc.text")
                }
                Button("Prepare diagnostics ZIP bundle") {
                    if let url = log.writeDiagnosticsZip() {
                        zipURL = url
                        zipError = false
                    } else {
                        zipURL = nil
                        zipError = true
                    }
                }
                if let zipURL {
                    ShareLink(item: zipURL) {
                        Label("Share diagnostics ZIP", systemImage: "square.and.arrow.up")
                    }
                }
                if zipError {
                    Text("Could not write the ZIP bundle to temporary storage.").foregroundStyle(.red).font(.caption)
                }
                Text("Both exports include app build, device, model audit, error summary, telemetry CSV/JSON, validations and a scrubbed metadata trace. Conversations, prompts, replies, screenshots, screen text, tool arguments and credentials are excluded by default.").font(.caption).foregroundStyle(.secondary)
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

    private var sectionInput: LocalDiagnosticsSections.Input {
        let info = Bundle.main.infoDictionary ?? [:]
        let process = ProcessInfo.processInfo
        let model = BacktapeModel.shared
        let audit = model.fileAudit
        let summary = BacktapeModel.deviceSummary
        let gpu = summary.split(separator: "\n").first { $0.hasPrefix("Metal:") }.map(String.init) ?? "Metal line unavailable"
        let thermal: String = switch process.thermalState {
        case .nominal: "nominal"
        case .fair: "fair"
        case .serious: "serious"
        case .critical: "critical"
        @unknown default: "unknown"
        }
        var input = LocalDiagnosticsSections.Input()
        input.deviceSummary = summary
        input.resources = BacktapeModel.resources
        input.cpuCores = process.activeProcessorCount
        input.physicalMemoryMiB = Int(process.physicalMemory / 1_048_576)
        input.gpuLine = gpu
        input.battery = batteryText
        input.thermal = thermal
        input.storage = storageText
        input.appVersion = info["CFBundleShortVersionString"] as? String ?? "?"
        input.appBuild = info["CFBundleVersion"] as? String ?? "?"
        input.bundleIdentifier = Bundle.main.bundleIdentifier ?? "?"
        input.modelName = model.choice.name
        input.modelRevision = model.choice.revision
        input.modelFiles = "\(audit.matchingFiles)/\(audit.totalFiles) size-checked"
        input.modelComplete = audit.complete
        input.records = log.inferenceRecords
        input.validationCount = log.validations.count
        input.traceLineCount = log.traceLines.count
        input.interruptMarkerPresent = log.interruptedMarkerAtLaunch
        input.localOnly = LocalChatRoute.active
        return input
    }

    private var batteryText: String {
        let device = UIDevice.current
        let level = device.batteryLevel
        let levelText = level >= 0 ? "\(Int(level * 100))%" : "level unavailable"
        let state: String = switch device.batteryState {
        case .charging: "charging"
        case .full: "full"
        case .unplugged: "unplugged"
        case .unknown: "state unknown"
        @unknown default: "state unknown"
        }
        return "\(levelText), \(state)"
    }

    private var storageText: String {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        if let free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage {
            return "Available storage: \(free / 1_048_576) MiB"
        }
        return "Available storage: unavailable"
    }

    private func label(_ record: LocalInferenceRecord) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .medium
        formatter.dateStyle = .none
        return "\(formatter.string(from: record.started)) \(record.model) \(record.outcome.rawValue)"
    }
}
