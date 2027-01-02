import Foundation

// Turn 13 local UI and diagnostics support (source only, IMPLEMENTED_UNVERIFIED).
// Pure data builders are tested without UIKit; SwiftUI views live in LocalAIView.swift.

enum LocalUIFlags {
    /// New optional confirmation sheet in chat. Default off, so today's approval card is unchanged.
    static let confirmSheetKey = "poki.local.ui.confirmSheet"
    /// Show the engine answer and the model text in separate labelled blocks. Default off.
    static let mathSplitAnswerKey = "poki.local.math.splitAnswer"

    static func confirmSheetEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: confirmSheetKey)
    }
    static func mathSplitAnswerEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: mathSplitAnswerKey)
    }
}

/// One row of the Local AI flag list on the settings screen.
struct LocalFlagRow: Identifiable, Equatable, Sendable {
    let id: String
    let title: String
    let detail: String
    let isOn: Bool
    let isNew: Bool
}

enum LocalFlagList {
    static let rows: [(key: String, title: String, detail: String)] = [
        (LocalLatencyFlags.keepResidentKey, "Keep model loaded", "Reuse loaded weights between requests; unload after 300 s idle or memory pressure."),
        (LocalLatencyFlags.kvReuseKey, "KV prefix check", "Check whether the conversation prefix can be reused; fall back to full prefill."),
        (LocalLatencyFlags.templateCacheKey, "Template cache", "Cache rendered chat templates for the same model and tool set."),
        (LocalLatencyFlags.warmupAtLaunchKey, "Warm up at launch", "Run one tiny request at launch so the first ask is warm. Uses more memory and start time."),
        (LocalInferenceTimelineRecorder.flagKey, "Detailed timing marks", "Record tokenizer, backend, warmup, template, prefill and first-token marks."),
        ("poki.local.context.setting", "Context capacity", "Automatic by default; manual sizes are listed on the Local AI screen."),
        (LocalUIFlags.confirmSheetKey, "Confirmation sheet", "Review a pending tool action in a sheet with the exact action and arguments."),
        (LocalUIFlags.mathSplitAnswerKey, "Split math answer", "Show the engine answer and the model text in separate labelled blocks."),
        (LocalKnowledgeFlags.enabledKey, "Knowledge backup", "Show the knowledge backup screen with Files export and import. Default off."),
    ]

    static func current(in defaults: UserDefaults = .standard) -> [LocalFlagRow] {
        var rows = Self.rows.map { item in
            LocalFlagRow(id: item.key, title: item.title, detail: item.detail,
                         isOn: flagOn(key: item.key, defaults: defaults),
                         isNew: item.key != "poki.local.context.setting")
        }
        rows.append(LocalFlagRow(id: "math.route", title: "Math route (built-in)",
                                 detail: "Calculations are answered by the built-in engine. Always on.",
                                 isOn: true, isNew: false))
        return rows
    }

    static func flagOn(key: String, defaults: UserDefaults = .standard) -> Bool {
        if key == "poki.local.context.setting" {
            return LocalContextSetting.load(from: defaults).isManual
        }
        return defaults.bool(forKey: key)
    }
}

/// Snapshot for the Local AI settings screen.
struct LocalAISettingsStatus: Equatable, Sendable {
    let contextTitle: String
    let contextSummary: String
    let contextReason: String
    let modelName: String
    let modelRevision: String
    let storageUsedBytes: Int64
    let storageText: String
    let modelReady: Bool
    let deviceOnlyLine: String
    let flags: [LocalFlagRow]
}

enum LocalAISettings {
    static let deviceOnlyLine = "Runs on this device only. Nothing you type is sent to a network."

    static func storageText(bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func status(defaults: UserDefaults = .standard,
                       choiceName: String = "—",
                       choiceRevision: String = "",
                       choiceBytes: Int64 = 0,
                       ready: Bool = false,
                       storedBytes: Int64? = nil,
                       decision: LocalCapacityDecision? = nil) -> LocalAISettingsStatus {
        let setting = LocalContextSetting.load(from: defaults)
        let plan = decision ?? LocalContextPlanner.plan(
            setting: setting,
            headroomBytes: UInt64(ProcessInfo.processInfo.physicalMemory),
            alreadyLoaded: ready,
            defaults: defaults)
        let used = storedBytes ?? (ready ? choiceBytes : 0)
        let summary = "Total \(plan.limits.totalCapacity) tokens, input \(plan.limits.maxInputTokens), output reserve \(plan.limits.reservedOutputTokens)"
        return LocalAISettingsStatus(
            contextTitle: setting.title,
            contextSummary: summary,
            contextReason: plan.reason,
            modelName: choiceName,
            modelRevision: choiceRevision,
            storageUsedBytes: used,
            storageText: storageText(bytes: used),
            modelReady: ready,
            deviceOnlyLine: deviceOnlyLine,
            flags: LocalFlagList.current(in: defaults))
    }
}

/// Confirmation sheet content for a pending tool approval. Shows the exact action, its arguments
/// (the reason text, which carries the request details) and approve or refuse.
struct LocalApprovalConfirmation: Equatable, Sendable {
    let id: String
    let app: String
    let action: String
    let arguments: String
    let reason: String
    let expires: Date?

    static func from(id: String, app: String, summary: String, reason: String, expires: Date?) -> LocalApprovalConfirmation {
        var detail = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        if detail.isEmpty { detail = "No extra arguments were reported." }
        let cleanedApp = app.trimmingCharacters(in: .whitespacesAndNewlines)
        return LocalApprovalConfirmation(
            id: id,
            app: cleanedApp.isEmpty ? "Unknown app" : cleanedApp,
            action: summary.trimmingCharacters(in: .whitespacesAndNewlines),
            arguments: detail,
            reason: reason,
            expires: expires)
    }

    var lines: [String] {
        [
            "Action: \(action)",
            "App: \(app)",
            "Arguments: \(arguments)",
        ]
    }
}

/// Shows the engine answer and the model text apart when both exist.
struct LocalMathPresentation: Equatable, Sendable {
    let expression: String
    let engineAnswer: String?
    let modelText: String?
    let route: String

    static func engineOnly(expression: String, result: MathResult) -> LocalMathPresentation {
        LocalMathPresentation(expression: expression, engineAnswer: LocalMathRouter.answer(for: result),
                              modelText: nil, route: "engine")
    }

    static func both(expression: String, resultText: String, modelText: String) -> LocalMathPresentation {
        LocalMathPresentation(expression: expression, engineAnswer: resultText,
                              modelText: modelText.isEmpty ? nil : modelText, route: "engine+model")
    }

    var renderedText: String {
        var lines: [String] = ["Math route: \(route)"]
        lines.append("Expression: \(expression)")
        if let engineAnswer {
            lines.append("")
            lines.append("Engine answer:")
            lines.append(engineAnswer)
        } else {
            lines.append("Engine answer: (none)")
        }
        lines.append("")
        if let modelText {
            lines.append("Model text:")
            lines.append(modelText)
        } else {
            lines.append("Model text: (none)")
        }
        return lines.joined(separator: "\n")
    }
}

enum LocalRequestDiagnosticsFlags {
    /// Structured one-record-per-request diagnostics, section 20. Default off.
    static let enabledKey = "poki.local.requestDiagnostics.enabled"
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

struct LocalRequestToolCallDiagnostics: Codable, Equatable, Sendable {
    let name: String
    let argumentsValidated: Bool
    let argumentKeys: [String]
}

struct LocalRequestTimingDiagnostics: Codable, Equatable, Sendable {
    let totalMs: Double?
    let perceptionMs: Double?
    let skillMs: Double?
    let modelMs: Double?
    let toolMs: Double?
}

/// One structured record per request, read by the existing Advanced Diagnostics store.
/// No raw user text field exists here. The four model fields stay separate.
struct LocalRequestDiagnosticsRecord: Codable, Equatable, Sendable {
    let mode: String
    let model: String
    let backend: String
    let whyModelChosen: String
    let appState: String
    let screenState: String
    let memoryIDsUsed: [String]
    let skillID: String?
    let skillConfidence: Double?
    let deterministicOrModel: String
    let localOrCloud: String
    let escalationReason: String?
    let contextUsedTokens: Int
    let contextLimitTokens: Int
    let toolCalls: [LocalRequestToolCallDiagnostics]
    let verificationResult: String
    let recoveries: [String]
    let timings: LocalRequestTimingDiagnostics
    let memoryHeadroomBytes: Int64?
    let heatState: String
    let finalOutcome: String
    let modelSuggestion: String?
    let modelAttempted: String?
    let modelConfirmed: String?
    let modelVerified: String?
}

/// Last local request metadata shown in Advanced Diagnostics. No user prompt text is stored here
/// except the calculation expression and the model's own reply for the math screen.
@MainActor
final class LocalRequestDiagnosticsStore {
    static let shared = LocalRequestDiagnosticsStore()

    private(set) var prompt: LocalPromptDiagnostic?
    private(set) var capacity: LocalCapacityDecision?
    private(set) var timeline: LocalTimingSummary?
    private(set) var math: LocalMathPresentation?
    private(set) var request: LocalRequestDiagnosticsRecord?

    func recordPrompt(_ diagnostic: LocalPromptDiagnostic) { prompt = diagnostic }
    func recordCapacity(_ decision: LocalCapacityDecision) { capacity = decision }
    func recordTimeline(_ summary: LocalTimingSummary) { timeline = summary }
    func recordMath(_ presentation: LocalMathPresentation) { math = presentation }

    /// Only records when the default-off flag is on. The same store the UI reads is used.
    @discardableResult
    func recordRequest(_ record: LocalRequestDiagnosticsRecord,
                       defaults: UserDefaults = .standard) -> Bool {
        guard LocalRequestDiagnosticsFlags.enabled(in: defaults) else { return false }
        request = record
        return true
    }

    func clear() { prompt = nil; capacity = nil; timeline = nil; math = nil; request = nil }

    func promptTokenRows() -> [String] {
        guard let prompt else { return ["No prompt token record yet."] }
        var lines = ["part | bytes | tokens | included"]
        for part in prompt.parts {
            let tokens = part.tokens.map(String.init) ?? "n/a"
            lines.append("\(part.name) | \(part.bytes) | \(tokens) | \(part.included ? "yes" : "no")")
        }
        lines.append("total=\(prompt.totalTokens) budget=\(prompt.budget) outcome=\(prompt.outcome) rebuilds=\(prompt.rebuildCount)")
        if !prompt.removed.isEmpty { lines.append("removed=\(prompt.removed.joined(separator: ","))") }
        return lines
    }

    func capacityLines() -> [String] {
        guard let capacity else { return ["No capacity decision recorded yet."] }
        return [
            "Setting: \(capacity.settingsTitle)",
            "Chosen capacity: \(capacity.limits.totalCapacity) tokens (input \(capacity.limits.maxInputTokens), output reserve \(capacity.limits.reservedOutputTokens))",
            "Why: \(capacity.reason)",
            "Model limit: \(capacity.limits.modelMaxTokens), backend limit: \(capacity.limits.backendMaxTokens)",
        ]
    }

    func timelineLines() -> [String] {
        guard let timeline else { return ["No timing record yet. Turn on the detailed timing flag and run one local request."] }
        func ms(_ value: Double?) -> String { value.map { String(format: "%.1f", $0 * 1000) } ?? "n/a" }
        let rows: [(String, Double?)] = [
            ("modelLoad", timeline.modelLoadSeconds),
            ("tokenizerLoad", timeline.tokenizerLoadSeconds),
            ("weightLoad", timeline.weightLoadSeconds),
            ("backendInit", timeline.backendInitSeconds),
            ("warmup", timeline.warmupSeconds),
            ("templateRender", timeline.templateRenderSeconds),
            ("prefill", timeline.prefillSeconds),
            ("firstToken", timeline.timeToFirstTokenSeconds),
            ("generation", timeline.generationSeconds),
        ]
        var lines = ["cold=\(timeline.cold)   stage_ms"]
        for (name, value) in rows { lines.append("\(name): \(ms(value)) ms") }
        return lines
    }

    func mathLines() -> [String] {
        guard let math else { return ["No math route recorded yet."] }
        return math.renderedText.components(separatedBy: "\n")
    }

    func requestLines() -> [String] {
        guard let request else { return ["No structured request record yet."] }
        func number(_ value: Double?) -> String { value.map { String(format: "%.1f", $0) } ?? "n/a" }
        let toolText = request.toolCalls.isEmpty ? "none" : request.toolCalls.map { call in
            "\(call.name)(validated=\(call.argumentsValidated), keys=\(call.argumentKeys.joined(separator: ",")))"
        }.joined(separator: "; ")
        return [
            "mode: \(request.mode)",
            "model: \(request.model) backend: \(request.backend)",
            "why_model_chosen: \(request.whyModelChosen)",
            "app_state: \(request.appState) screen_state: \(request.screenState)",
            "memory_ids: \(request.memoryIDsUsed.joined(separator: ","))\(request.memoryIDsUsed.isEmpty ? "none" : "")",
            "skill: \(request.skillID ?? "none") confidence: \(number(request.skillConfidence))",
            "path: \(request.deterministicOrModel) route: \(request.localOrCloud)",
            "escalation_reason: \(request.escalationReason ?? "none")",
            "context: \(request.contextUsedTokens)/\(request.contextLimitTokens) tokens",
            "tool_calls: \(toolText)",
            "verification: \(request.verificationResult)",
            "recoveries: \(request.recoveries.isEmpty ? "none" : request.recoveries.joined(separator: "; "))",
            "timings_ms: total=\(number(request.timings.totalMs)) perception=\(number(request.timings.perceptionMs)) skill=\(number(request.timings.skillMs)) model=\(number(request.timings.modelMs)) tool=\(number(request.timings.toolMs))",
            "memory_headroom_bytes: \(request.memoryHeadroomBytes.map(String.init) ?? "n/a") heat: \(request.heatState)",
            "outcome: \(request.finalOutcome)",
            "model_suggestion: \(request.modelSuggestion ?? "none")",
            "model_attempted: \(request.modelAttempted ?? "none")",
            "model_confirmed: \(request.modelConfirmed ?? "none")",
            "model_verified: \(request.modelVerified ?? "none")",
        ]
    }
}
