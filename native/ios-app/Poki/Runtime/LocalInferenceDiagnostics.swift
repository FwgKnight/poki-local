import Foundation

/// Metadata only: no user input, generated text, screen content, or tool arguments.
struct LocalInferenceRecord: Codable, Identifiable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        case preflight, loading, weightsLoaded, preparingTemplate, firstOutput, decoding, draining, finished
    }
    enum Outcome: String, Codable, Sendable {
        case running, succeeded, emptyOutput, refused, cancelled, failed, interrupted
    }
    let id: UUID
    let model: String
    let revision: String
    let build: String
    let route: String
    let started: Date
    var stage: Stage = .preflight
    var outcome: Outcome = .running
    var ended: Date?
    var failureCode: String?
    var firstOutputSeconds: Double?
    var promptTokens: Int?
    var generatedTokens: Int?
    var prefillSeconds: Double?
    var decodeSeconds: Double?
    var tokensPerSecond: Double?
    var minimumHeadroomBytes: UInt64
    var peakMLXBytes: Int?
    var maximumThermalState: Int
    var contextProfile: String?
    var recoverySteps: [String]?

    init(model: String, revision: String, build: String, route: String,
         headroom: UInt64, thermal: Int, now: Date = Date(), id: UUID = UUID()) {
        self.id = id; self.model = model; self.revision = revision
        self.build = build; self.route = route; self.started = now
        self.minimumHeadroomBytes = headroom; self.maximumThermalState = thermal
    }

    mutating func sample(headroom: UInt64, thermal: Int, peakMLXBytes: Int?) {
        minimumHeadroomBytes = min(minimumHeadroomBytes, headroom)
        maximumThermalState = max(maximumThermalState, thermal)
        if let peakMLXBytes { self.peakMLXBytes = max(self.peakMLXBytes ?? 0, peakMLXBytes) }
    }

    mutating func finish(_ result: Outcome, code: String? = nil, at: Date = Date()) {
        guard outcome == .running else { return }
        outcome = result; failureCode = code; ended = at
        if result == .succeeded { stage = .finished }
    }

    var elapsedSeconds: Double? { ended.map { max(0, $0.timeIntervalSince(started)) } }
}

/// Versioned, bounded and portable. The interrupted record preserves its last known stage.
struct LocalInferenceHistory: Codable, Equatable, Sendable {
    static let limit = 100
    var schemaVersion = 1
    private(set) var records: [LocalInferenceRecord] = []

    mutating func retain(_ record: LocalInferenceRecord) {
        records.removeAll { $0.id == record.id }
        records.append(record)
        if records.count > Self.limit { records.removeFirst(records.count - Self.limit) }
    }

    mutating func recover(at: Date = Date()) {
        for index in records.indices where records[index].outcome == .running {
            records[index].finish(.interrupted, code: "process_exit_unknown", at: at)
        }
    }

    static func read(_ data: Data) throws -> Self {
        let decoded = try JSONDecoder().decode(Self.self, from: data)
        guard decoded.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        var bounded = Self()
        for record in decoded.records.suffix(Self.limit) { bounded.retain(record) }
        return bounded
    }

    func export() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

struct LocalModelFileAudit: Equatable, Sendable {
    let totalFiles: Int
    let matchingFiles: Int
    let expectedBytes: Int64
    let matchingBytes: Int64
    let markerPresent: Bool
    var complete: Bool { markerPresent && totalFiles > 0 && totalFiles == matchingFiles }

    static func inspect(files: [String], sizes: [Int64], markerPresent: Bool,
                        actualSize: (String) -> Int64?) -> Self {
        var matching = 0
        var bytes: Int64 = 0
        let valid = files.count == sizes.count && !files.isEmpty &&
            Set(files).count == files.count &&
            files.allSatisfy { !$0.isEmpty && !$0.contains("/") && !$0.contains("\\") && $0 != "." && $0 != ".." } &&
            sizes.allSatisfy { $0 > 0 }
        var expected: Int64 = 0
        if valid {
            for (name, size) in zip(files, sizes) {
                let (sum, overflow) = expected.addingReportingOverflow(size)
                if overflow { return Self(totalFiles: files.count, matchingFiles: 0, expectedBytes: 0, matchingBytes: 0, markerPresent: false) }
                expected = sum
                if actualSize(name) == size { matching += 1; bytes += size }
            }
        }
        return Self(totalFiles: files.count, matchingFiles: matching, expectedBytes: expected,
                    matchingBytes: bytes, markerPresent: markerPresent && valid)
    }
}

/// Compares two inference records for model, quantization, context, backend or build differences.
/// It reports measurable differences only and does not claim causation.
struct LocalInferenceComparison: Equatable, Sendable {
    let firstID: UUID
    let secondID: UUID
    let outcomeChanged: Bool
    let stageChanged: Bool
    let elapsedDeltaSeconds: Double?
    let firstOutputDeltaSeconds: Double?
    let prefillDeltaSeconds: Double?
    let tokensPerSecondDelta: Double?
    let minimumHeadroomDeltaBytes: Double?
    let first: LocalInferenceRecord
    let second: LocalInferenceRecord

    static func compare(_ first: LocalInferenceRecord, _ second: LocalInferenceRecord) -> Self {
        func delta(_ a: Double?, _ b: Double?) -> Double? {
            guard let a, let b, a.isFinite, b.isFinite else { return nil }
            return b - a
        }
        return Self(
            firstID: first.id, secondID: second.id,
            outcomeChanged: first.outcome != second.outcome,
            stageChanged: first.stage != second.stage,
            elapsedDeltaSeconds: delta(first.elapsedSeconds, second.elapsedSeconds),
            firstOutputDeltaSeconds: delta(first.firstOutputSeconds, second.firstOutputSeconds),
            prefillDeltaSeconds: delta(first.prefillSeconds, second.prefillSeconds),
            tokensPerSecondDelta: delta(first.tokensPerSecond, second.tokensPerSecond),
            minimumHeadroomDeltaBytes: Double(second.minimumHeadroomBytes) - Double(first.minimumHeadroomBytes),
            first: first, second: second
        )
    }

    private static func signed(_ value: Double?, unit: String = "") -> String {
        guard let value, value.isFinite else { return "not recorded" }
        return String(format: "%+.2f%@", value, unit)
    }

    /// Plain words with sign and units; missing values say so instead of guessing.
    var summary: String {
        var lines: [String] = []
        lines.append("First:  \(first.model) rev \(first.revision.prefix(12)) build \(first.build) \(first.route) \(first.outcome.rawValue) stage \(first.stage.rawValue)")
        lines.append("Second: \(second.model) rev \(second.revision.prefix(12)) build \(second.build) \(second.route) \(second.outcome.rawValue) stage \(second.stage.rawValue)")
        lines.append("Outcome changed: \(outcomeChanged ? "yes" : "no")")
        lines.append("Stage changed: \(stageChanged ? "yes" : "no")")
        lines.append("Elapsed: \(Self.signed(elapsedDeltaSeconds, unit: " s"))")
        lines.append("First output: \(Self.signed(firstOutputDeltaSeconds, unit: " s"))")
        lines.append("Prefill: \(Self.signed(prefillDeltaSeconds, unit: " s"))")
        lines.append("Speed: \(Self.signed(tokensPerSecondDelta, unit: " tok/s"))")
        lines.append("Lowest headroom: \(Self.signed(minimumHeadroomDeltaBytes / 1_048_576, unit: " MiB"))")
        if let profile1 = first.contextProfile, let profile2 = second.contextProfile, profile1 != profile2 {
            lines.append("Context profile: \(profile1) -> \(profile2)")
        }
        lines.append("Differences are measurements, not proof of cause.")
        return lines.joined(separator: "\n")
    }
}

/// Metadata-only diagnostics bundle. Conversations, prompts, replies, screenshots, screen text,
/// tool arguments and credentials are not parameters of this function, so they cannot be included
/// by default or by accident.
struct LocalDiagnosticsBundle: Equatable, Sendable {
    static let formatVersion = 1

    static func text(device: String, appBuild: String,
                     model: String, revision: String, fileAudit: LocalModelFileAudit,
                     history: LocalInferenceHistory,
                     validations: [LocalModelValidationRecord],
                     trace: [String], now: Date = Date()) -> String {
        let iso = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("Poki diagnostics bundle")
        lines.append("Format: \(formatVersion)")
        lines.append("Generated: \(iso.string(from: now))")
        lines.append("App build: \(appBuild)")
        lines.append("Device: \(device)")
        lines.append("Model: \(model) revision=\(revision) filesComplete=\(fileAudit.complete) matchingFiles=\(fileAudit.matchingFiles)/\(fileAudit.totalFiles)")
        lines.append("Context profiles: " + LocalContextProfile.allCases.map { "\($0.rawValue)=\($0.inputTokenLimit)" }.joined(separator: ", "))
        lines.append("")
        lines.append("== Error summary ==")
        var counts: [String: Int] = [:]
        for record in history.records where record.outcome != .succeeded && record.outcome != .running {
            let kind = LocalInferenceErrorKind.classify(failureCode: record.failureCode)
            counts[kind.rawValue, default: 0] += 1
        }
        if counts.isEmpty {
            lines.append("No failed, refused, interrupted or cancelled records.")
        } else {
            for key in counts.keys.sorted() {
                lines.append("\(key): \(counts[key] ?? 0)")
            }
        }
        lines.append("")
        lines.append("== Inference telemetry (CSV) ==")
        lines.append(history.csv())
        lines.append("== Inference records (JSON) ==")
        if let json = try? history.export(), let text = String(data: json, encoding: .utf8) {
            lines.append(text)
        }
        lines.append("")
        lines.append("== Model validations ==")
        if validations.isEmpty { lines.append("None") }
        for validation in validations {
            lines.append("\(iso.string(from: validation.date)) model=\(validation.model) rev=\(validation.revision.prefix(12)) build=\(validation.build) checks=\(validation.passedChecks)/\(validation.requestedChecks) tool=\(validation.toolCheck) outcome=\(validation.outcome)")
        }
        lines.append("")
        lines.append("== Trace (metadata only) ==")
        lines.append(trace.isEmpty ? "No trace events." : trace.joined(separator: "\n"))
        lines.append("")
        lines.append("Excluded by default: conversations, prompts, replies, screenshots, screen text, tool arguments, credentials.")
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Bounded CSV export of numerical inference telemetry. Metadata only.
extension LocalInferenceHistory {
    static let csvHeader = "id,model,revision,build,route,stage,outcome,failure_code,context_profile,started,elapsed_seconds,first_output_seconds,prompt_tokens,generated_tokens,prefill_seconds,decode_seconds,tokens_per_second,minimum_headroom_bytes,peak_mlx_bytes,maximum_thermal_state,recovery_steps"

    private static func csvField(_ value: String) -> String {
        let needsQuotes = value.contains(",") || value.contains("\"") || value.contains("\n")
        return needsQuotes ? "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : value
    }

    private static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.4f", value)
    }

    func csv() -> String {
        var rows = [Self.csvHeader]
        let formatter = ISO8601DateFormatter()
        for record in records {
            let fields: [String] = [
                record.id.uuidString, record.model, record.revision, record.build, record.route,
                record.stage.rawValue, record.outcome.rawValue, record.failureCode ?? "",
                record.contextProfile ?? "", formatter.string(from: record.started),
                Self.number(record.elapsedSeconds), Self.number(record.firstOutputSeconds),
                record.promptTokens.map(String.init) ?? "", record.generatedTokens.map(String.init) ?? "",
                Self.number(record.prefillSeconds), Self.number(record.decodeSeconds),
                Self.number(record.tokensPerSecond), String(record.minimumHeadroomBytes),
                record.peakMLXBytes.map(String.init) ?? "", String(record.maximumThermalState),
                (record.recoverySteps ?? []).joined(separator: ";")
            ]
            rows.append(fields.map(Self.csvField).joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    /// Human-readable summary that never includes prompts, replies, screen text, or credentials.
    func textReport(device: String, appBuild: String, now: Date = Date()) -> String {
        var lines = [
            "Poki local inference diagnostics",
            "Generated: \(ISO8601DateFormatter().string(from: now))",
            "Build: \(appBuild)",
            "Device: \(device)",
            "Records: \(records.count) (limit \(Self.limit))"
        ]
        for record in records {
            var line = "\(ISO8601DateFormatter().string(from: record.started)) model=\(record.model) rev=\(record.revision.prefix(12)) route=\(record.route) stage=\(record.stage.rawValue) outcome=\(record.outcome.rawValue)"
            if let code = record.failureCode { line += " code=\(code)" }
            if let profile = record.contextProfile { line += " profile=\(profile)" }
            if let elapsed = record.elapsedSeconds { line += " elapsed=\(String(format: "%.2f", elapsed))s" }
            if let prompt = record.promptTokens { line += " in=\(prompt)" }
            if let generated = record.generatedTokens { line += " out=\(generated)" }
            if let speed = record.tokensPerSecond { line += " tok/s=\(String(format: "%.2f", speed))" }
            line += " minHeadroom=\(record.minimumHeadroomBytes / 1_048_576)MiB thermalMax=\(record.maximumThermalState)"
            if let steps = record.recoverySteps, !steps.isEmpty { line += " recovery=\(steps.joined(separator: "+"))" }
            lines.append(line)
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Error taxonomy with suggested troubleshooting steps. Never claims a cause not in the evidence.
enum LocalInferenceErrorKind: String, CaseIterable, Sendable {
    case modelMissing = "model_missing"
    case modelIncomplete = "model_incomplete"
    case modelCorrupt = "model_corrupt"
    case unsupportedArchitecture = "unsupported_architecture"
    case tokenizerFailure = "tokenizer_failure"
    case templateFailure = "template_failure"
    case backendInitializationFailure = "backend_initialization_failure"
    case insufficientMemory = "insufficient_memory"
    case memoryPressureCancellation = "memory_pressure_cancellation"
    case gpuAllocationFailure = "gpu_allocation_failure"
    case gpuExecutionFailure = "gpu_execution_failure"
    case promptProcessingFailure = "prompt_processing_failure"
    case generationFailure = "generation_failure"
    case invalidStructuredOutput = "invalid_structured_output"
    case invalidToolCall = "invalid_tool_call"
    case toolPermissionDenied = "tool_permission_denied"
    case toolExecutionFailure = "tool_execution_failure"
    case automationVerificationFailure = "automation_verification_failure"
    case thermalRestriction = "thermal_restriction"
    case storageFailure = "storage_failure"
    case userCancellation = "user_cancellation"
    case suspectedTermination = "suspected_termination"
    case unknownFailure = "unknown_failure"

    var troubleshooting: String {
        switch self {
        case .modelMissing: "Download the selected model in Settings. No cloud fallback is used."
        case .modelIncomplete, .modelCorrupt: "Verify the model file sizes and download the model again."
        case .unsupportedArchitecture: "Choose a model listed as compatible for this device."
        case .tokenizerFailure, .templateFailure: "Check the model folder for its tokenizer and chat template files."
        case .backendInitializationFailure: "Restart Poki and retry; export diagnostics if it repeats."
        case .insufficientMemory, .memoryPressureCancellation: "Use a smaller context profile or smaller model, then retry after memory recovers."
        case .gpuAllocationFailure, .gpuExecutionFailure: "Close other apps, use a smaller model, and export diagnostics."
        case .promptProcessingFailure: "Start a new chat to reduce input size. Do not repeat the same large prompt."
        case .generationFailure: "Retry once with a shorter request; export diagnostics if it repeats."
        case .invalidStructuredOutput, .invalidToolCall: "Retry the turn. No action is dispatched from invalid output."
        case .toolPermissionDenied: "Approve the action in Poki or use a different task."
        case .toolExecutionFailure, .automationVerificationFailure: "Check the phone screen and app state before retrying."
        case .thermalRestriction: "Let the phone cool, then retry with a smaller workload."
        case .storageFailure: "Free storage space and check diagnostics storage."
        case .userCancellation: "The owner cancelled the request. Retry when ready."
        case .suspectedTermination: "Open the trace and iOS Analytics Data; the OS termination cause is not confirmed."
        case .unknownFailure: "Export diagnostics and inspect the last recorded stage."
        }
    }

    /// Maps the stored failure codes to the taxonomy. Never guesses a cause that is not recorded.
    static func classify(failureCode: String?) -> Self {
        switch failureCode {
        case nil: return .unknownFailure
        case "incomplete_model": return .modelIncomplete
        case "pressure_cooldown", "pressure_guard": return .memoryPressureCancellation
        case "memory_or_thermal_preflight": return .insufficientMemory
        case "post_load_headroom": return .insufficientMemory
        case "caller_cancelled": return .userCancellation
        case "resource_cancelled": return .memoryPressureCancellation
        case "input_token_limit": return .promptProcessingFailure
        case "empty_visible_output": return .generationFailure
        case "process_exit_unknown": return .suspectedTermination
        case "model_changed": return .userCancellation
        case "inference_error": return .generationFailure
        case "invalid_reply", "invalid_structured_output": return .invalidStructuredOutput
        default: return .unknownFailure
        }
    }
}

struct LocalModelValidationRecord: Codable, Equatable, Sendable {
    let model: String
    let revision: String
    let build: String
    let date: Date
    let requestedChecks: Int
    var passedChecks = 0
    var toolCheck = "not_run"
    var outcome = "interrupted"
    var elapsedSeconds: Double?
}
