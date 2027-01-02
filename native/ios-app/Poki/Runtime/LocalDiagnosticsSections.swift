import Foundation

/// One diagnostics section. Status words: "recorded" (real value shown), "estimated"
/// (advisory value), "not_instrumented" (no native counter exists yet; shown honestly).
struct LocalDiagnosticSection: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let status: String
    let lines: [String]
}

/// Builds the Advanced Diagnostics Center sections from existing metadata only.
/// It needs no native instrumentation and never includes conversations, prompts, replies,
/// screenshots or credentials.
enum LocalDiagnosticsSections {
    struct Input: Sendable {
        var deviceSummary: String = "unavailable"
        var resources: String = "unavailable"
        var cpuCores: Int = 0
        var physicalMemoryMiB: Int = 0
        var gpuLine: String = "see device summary"
        var battery: String = "unavailable"
        var thermal: String = "unknown"
        var storage: String = "unavailable"
        var appVersion: String = "?"
        var appBuild: String = "?"
        var bundleIdentifier: String = "?"
        var modelName: String = "?"
        var modelRevision: String = "?"
        var modelFiles: String = "unknown"
        var modelComplete: Bool = false
        var route: String = "poki-local-mlx"
        var records: [LocalInferenceRecord] = []
        var validationCount: Int = 0
        var traceLineCount: Int = 0
        var interruptMarkerPresent: Bool = false
        var localOnly: Bool = true
    }

    /// Charter section order: 17 sections.
    static let titles: [String] = [
        "Device", "Application", "Inference engine", "Model", "Memory", "CPU", "GPU",
        "Thermal", "Battery", "Prompt processing", "Token generation", "Tool calling",
        "Automation", "Network", "Storage", "Lifecycle", "Errors"
    ]

    static func build(_ input: Input) -> [LocalDiagnosticSection] {
        let latest = input.records.last
        let succeeded = input.records.filter { $0.outcome == .succeeded }.count
        var errorCounts: [String: Int] = [:]
        for record in input.records where record.outcome != .succeeded && record.outcome != .running {
            let kind = LocalInferenceErrorKind.classify(failureCode: record.failureCode)
            errorCounts[kind.rawValue, default: 0] += 1
        }
        let errorLines = errorCounts.isEmpty
            ? ["No failed, refused, interrupted or cancelled records."]
            : errorCounts.keys.sorted().map { "\($0): \(errorCounts[$0] ?? 0)" }

        return [
            LocalDiagnosticSection(id: "device", title: "Device", status: "recorded", lines: [
                input.deviceSummary,
                "CPU cores: \(input.cpuCores)",
                "Physical RAM: \(input.physicalMemoryMiB) MiB"
            ]),
            LocalDiagnosticSection(id: "application", title: "Application", status: "recorded", lines: [
                "Poki \(input.appVersion) (\(input.appBuild))",
                "Bundle: \(input.bundleIdentifier)",
                "Local-only setting: \(input.localOnly ? "on (UI preference; audit pending)" : "off")"
            ]),
            LocalDiagnosticSection(id: "engine", title: "Inference engine", status: "recorded", lines: [
                "Local route: \(input.route) (in-memory, no URLSession)",
                "Runtime verified on this device: needs iPhone validation",
                "Context profiles: " + LocalContextProfile.allCases.map { "\($0.rawValue)=\($0.inputTokenLimit)" }.joined(separator: ", ")
            ]),
            LocalDiagnosticSection(id: "model", title: "Model", status: "recorded", lines: [
                "Name: \(input.modelName)",
                "Revision: \(input.modelRevision)",
                "Files: \(input.modelFiles); complete: \(input.modelComplete ? "yes" : "no")",
                "File checks are sizes plus marker, not cryptographic hashes"
            ]),
            LocalDiagnosticSection(id: "memory", title: "Memory", status: "recorded", lines: [
                input.resources,
                "Reserve: minimum \(LocalInferencePolicy.minimumHeadroom / 1_048_576) MiB, cold load reserve \(LocalInferencePolicy.loadReserve / 1_048_576) MiB (estimated)",
                latest.map { "Last record lowest headroom: \($0.minimumHeadroomBytes / 1_048_576) MiB" } ?? "No inference record yet"
            ]),
            LocalDiagnosticSection(id: "cpu", title: "CPU", status: "recorded", lines: [
                "Active cores: \(input.cpuCores)",
                "CPU utilization counter: not instrumented"
            ]),
            LocalDiagnosticSection(id: "gpu", title: "GPU", status: "recorded", lines: [
                input.gpuLine,
                "Dedicated VRAM and GPU utilization: not available on iOS"
            ]),
            LocalDiagnosticSection(id: "thermal", title: "Thermal", status: "recorded", lines: [
                "Thermal state: \(input.thermal)",
                "Critical thermal state refuses weight load; no battery cooling profile yet"
            ]),
            LocalDiagnosticSection(id: "battery", title: "Battery", status: "recorded", lines: [
                input.battery,
                "Battery thresholds for workloads: planned"
            ]),
            LocalDiagnosticSection(id: "prompt", title: "Prompt processing", status: "recorded", lines: [
                latest.flatMap { $0.promptTokens }.map { "Last prompt tokens (real tokenizer): \($0)" } ?? "No prompt token record yet",
                latest.flatMap { $0.prefillSeconds }.map { "Last prefill: \(String(format: "%.2f", $0)) s" } ?? "No prefill timing recorded",
                "Token count comes from the tokenizer, never from bytes"
            ]),
            LocalDiagnosticSection(id: "tokens", title: "Token generation", status: "recorded", lines: [
                latest.flatMap { $0.generatedTokens }.map { "Last generated tokens: \($0)" } ?? "No generated token record yet",
                latest.flatMap { $0.tokensPerSecond }.map { "Last decode speed: \(String(format: "%.2f", $0)) tok/s" } ?? "No decode speed recorded",
                latest.flatMap { $0.firstOutputSeconds }.map { "Last first output: \(String(format: "%.2f", $0)) s" } ?? "No first-output timing recorded",
                "Records: \(input.records.count) total, \(succeeded) succeeded"
            ]),
            LocalDiagnosticSection(id: "tools", title: "Tool calling", status: "recorded", lines: [
                "Local tools: " + LocalInferencePolicy.localTools.sorted().joined(separator: ", "),
                "No web or screenshot tool is exposed to the local route",
                "Exact tool-call format is validated before any dispatch"
            ]),
            LocalDiagnosticSection(id: "automation", title: "Automation", status: "not_instrumented", lines: [
                "Local chat and isolation never initialise automation, device discovery or connectors",
                "Automation counters are owned by the upstream runner; no local counter is added"
            ]),
            LocalDiagnosticSection(id: "network", title: "Network", status: "not_instrumented", lines: [
                "Local inference uses the reserved host poki-local.invalid and no socket",
                "No outbound network telemetry is collected here"
            ]),
            LocalDiagnosticSection(id: "storage", title: "Storage", status: "recorded", lines: [
                input.storage,
                "Diagnostics files are excluded from backup; trace limit 600 lines; history limit 100"
            ]),
            LocalDiagnosticSection(id: "lifecycle", title: "Lifecycle", status: "recorded", lines: [
                "Metadata trace lines: \(input.traceLineCount)",
                input.interruptMarkerPresent
                    ? "Interrupted-inference marker present at launch; OS termination cause unknown"
                    : "No active interrupted-inference marker at launch",
                "Validation records saved: \(input.validationCount)"
            ]),
            LocalDiagnosticSection(id: "errors", title: "Errors", status: "recorded", lines: errorLines)
        ]
    }
}
