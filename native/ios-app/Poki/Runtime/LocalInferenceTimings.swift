import Foundation

// First-token latency breakdown (turn 11). Status: IMPLEMENTED_UNVERIFIED.
// Extra timing marks are recorded only when the flag `poki.local.timing.splitFirstToken` is on;
// the working chat path and its existing marks are unchanged.

enum LocalTimingStage: String, Codable, CaseIterable, Sendable {
    case modelLoadStart = "model_load_start"
    case modelLoadEnd = "model_load_end"
    case tokenizerLoadStart = "tokenizer_load_start"
    case tokenizerLoadEnd = "tokenizer_load_end"
    case weightLoadStart = "weight_load_start"
    case weightLoadEnd = "weight_load_end"
    case backendInitStart = "backend_init_start"
    case backendInitEnd = "backend_init_end"
    case warmupStart = "warmup_start"
    case warmupEnd = "warmup_end"
    case templateRenderStart = "template_render_start"
    case templateRenderEnd = "template_render_end"
    case prefillStart = "prefill_start"
    case prefillEnd = "prefill_end"
    case firstToken = "first_token"
    case generationEnd = "generation_end"
}

struct LocalTimingMark: Codable, Equatable, Sendable {
    let stage: LocalTimingStage
    let secondsSinceStart: Double
}

/// One run's timing summary. Each stage is separate, so a large prefill can be told apart from
/// first-run weight loading, backend setup and template work.
struct LocalTimingSummary: Codable, Equatable, Sendable {
    let cold: Bool
    let marks: [LocalTimingMark]
    let infoPrefillSeconds: Double?

    func timestamp(_ stage: LocalTimingStage) -> Double? {
        marks.first { $0.stage == stage }?.secondsSinceStart
    }

    func duration(from start: LocalTimingStage, to end: LocalTimingStage) -> Double? {
        guard let a = timestamp(start), let b = timestamp(end), b >= a else { return nil }
        return b - a
    }

    var modelLoadSeconds: Double? { duration(from: .modelLoadStart, to: .modelLoadEnd) }
    var tokenizerLoadSeconds: Double? { duration(from: .tokenizerLoadStart, to: .tokenizerLoadEnd) }
    var weightLoadSeconds: Double? { duration(from: .weightLoadStart, to: .weightLoadEnd) }
    var backendInitSeconds: Double? { duration(from: .backendInitStart, to: .backendInitEnd) }
    var warmupSeconds: Double? { duration(from: .warmupStart, to: .warmupEnd) }
    var templateRenderSeconds: Double? { duration(from: .templateRenderStart, to: .templateRenderEnd) }
    var prefillSeconds: Double? {
        if let measured = duration(from: .prefillStart, to: .prefillEnd) { return measured }
        return infoPrefillSeconds
    }
    /// Time from the first request mark to the first token, including cold loading.
    var timeToFirstTokenSeconds: Double? {
        guard let first = marks.first?.secondsSinceStart, let token = timestamp(.firstToken), token >= first else { return nil }
        return token - first
    }
    /// Time from the start of generation work (template or prefill) to the first token, excluding loading.
    var generationToFirstTokenSeconds: Double? {
        guard let token = timestamp(.firstToken) else { return nil }
        guard let start = timestamp(.templateRenderStart) ?? timestamp(.prefillStart) else { return nil }
        return token >= start ? token - start : nil
    }
    var generationSeconds: Double? {
        guard let token = timestamp(.firstToken), let end = timestamp(.generationEnd), end >= token else { return nil }
        return end - token
    }

    /// Seconds not yet covered by a known stage, mainly prefill and first-token wait.
    var prefillAndFirstTokenSeconds: Double? {
        guard let prefill = prefillSeconds else { return nil }
        guard let t = timestamp(.firstToken), let s = timestamp(.templateRenderStart) ?? timestamp(.prefillStart) else { return prefill }
        let window = t >= s ? t - s : prefill
        return max(prefill, window - (templateRenderSeconds ?? 0))
    }

    var line: String {
        func value(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "n/a" }
        return "cold=\(cold) modelLoad=\(value(modelLoadSeconds))s weightLoad=\(value(weightLoadSeconds))s tokenizerLoad=\(value(tokenizerLoadSeconds))s backendInit=\(value(backendInitSeconds))s warmup=\(value(warmupSeconds))s templateRender=\(value(templateRenderSeconds))s prefill=\(value(prefillSeconds))s ttft=\(value(timeToFirstTokenSeconds))s generationToFirstToken=\(value(generationToFirstTokenSeconds))s generation=\(value(generationSeconds))s"
    }
}

struct LocalColdWarmReport: Codable, Equatable, Sendable {
    let cold: LocalTimingSummary
    let warm: LocalTimingSummary

    private func delta(_ a: Double?, _ b: Double?) -> Double? {
        guard let a, let b else { return nil }
        return b - a
    }

    var modelLoadDeltaSeconds: Double? { delta(cold.modelLoadSeconds, warm.modelLoadSeconds) }
    var weightLoadDeltaSeconds: Double? { delta(cold.weightLoadSeconds, warm.weightLoadSeconds) }
    var prefillDeltaSeconds: Double? { delta(cold.prefillSeconds, warm.prefillSeconds) }
    var firstTokenDeltaSeconds: Double? { delta(cold.timeToFirstTokenSeconds, warm.timeToFirstTokenSeconds) }
    var generationDeltaSeconds: Double? { delta(cold.generationSeconds, warm.generationSeconds) }

    var summaryText: String {
        func value(_ v: Double?) -> String { v.map { String(format: "%.3f", $0) } ?? "n/a" }
        return "cold vs warm: modelLoadDelta=\(value(modelLoadDeltaSeconds))s weightLoadDelta=\(value(weightLoadDeltaSeconds))s prefillDelta=\(value(prefillDeltaSeconds))s ttftDelta=\(value(firstTokenDeltaSeconds))s generationDelta=\(value(generationDeltaSeconds))s\ncold: \(cold.line)\nwarm: \(warm.line)"
    }
}

enum LocalFirstTokenBenchmark {
    /// Compares one cold run with one warm run of the same workload. Both timelines are reported
    /// in full; no value is estimated when a mark is missing.
    static func compare(cold: LocalTimingSummary, warm: LocalTimingSummary) -> LocalColdWarmReport {
        LocalColdWarmReport(cold: cold, warm: warm)
    }

    /// Same prompt: cold, then warm, then one more warm run in a row. Every stage is printed in
    /// milliseconds with the delta warm-cold and warm-again-warm. Missing marks print "n/a".
    static func sequence(cold: LocalTimingSummary, warm: LocalTimingSummary, warmAgain: LocalTimingSummary) -> String {
        func ms(_ value: Double?) -> String {
            value.map { String(format: "%.1f", $0 * 1000) } ?? "n/a"
        }
        func delta(_ a: Double?, _ b: Double?) -> String {
            guard let a, let b else { return "n/a" }
            return String(format: "%+.1f", (b - a) * 1000)
        }
        let rows: [(String, Double?, Double?, Double?)] = [
            ("modelLoad", cold.modelLoadSeconds, warm.modelLoadSeconds, warmAgain.modelLoadSeconds),
            ("tokenizerLoad", cold.tokenizerLoadSeconds, warm.tokenizerLoadSeconds, warmAgain.tokenizerLoadSeconds),
            ("weightLoad", cold.weightLoadSeconds, warm.weightLoadSeconds, warmAgain.weightLoadSeconds),
            ("backendInit", cold.backendInitSeconds, warm.backendInitSeconds, warmAgain.backendInitSeconds),
            ("warmup", cold.warmupSeconds, warm.warmupSeconds, warmAgain.warmupSeconds),
            ("templateRender", cold.templateRenderSeconds, warm.templateRenderSeconds, warmAgain.templateRenderSeconds),
            ("prefill", cold.prefillSeconds, warm.prefillSeconds, warmAgain.prefillSeconds),
            ("firstToken", cold.timeToFirstTokenSeconds, warm.timeToFirstTokenSeconds, warmAgain.timeToFirstTokenSeconds),
            ("generation", cold.generationSeconds, warm.generationSeconds, warmAgain.generationSeconds),
        ]
        var lines = ["stage_ms          cold     warm     warm2    d(warm-cold) d(warm2-warm)"]
        for (name, c, w, w2) in rows {
            let padded = name.padding(toLength: 15, withPad: " ", startingAt: 0)
            lines.append("\(padded) \(ms(c).padding(toLength: 8, withPad: " ", startingAt: 0)) \(ms(w).padding(toLength: 8, withPad: " ", startingAt: 0)) \(ms(w2).padding(toLength: 8, withPad: " ", startingAt: 0)) \(delta(c, w).padding(toLength: 12, withPad: " ", startingAt: 0)) \(delta(w, w2))")
        }
        return lines.joined(separator: "\n")
    }
}

/// Input for the cold, warm, warm-again benchmark on the same prompt.
struct ColdWarmSequenceInput: Equatable, Sendable {
    let cold: LocalTimingSummary
    let warm: LocalTimingSummary
    let warmAgain: LocalTimingSummary
}

final class LocalInferenceTimelineRecorder: @unchecked Sendable {
    static let flagKey = "poki.local.timing.splitFirstToken"
    static let infoPrefillKey = "poki.local.timing.infoPrefillSeconds"

    private let cold: Bool
    private let clock: () -> Double
    private let lock = NSLock()
    private var startTime: Double
    private var marks: [LocalTimingMark] = []
    private var infoPrefill: Double?

    init(cold: Bool, clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime }) {
        self.cold = cold
        self.clock = clock
        self.startTime = clock()
    }

    static func flagEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: flagKey)
    }

    func mark(_ stage: LocalTimingStage) {
        lock.withLock {
            let elapsed = max(0, clock() - startTime)
            marks.append(LocalTimingMark(stage: stage, secondsSinceStart: elapsed))
        }
    }

    func notePrefill(seconds: Double) {
        lock.withLock { infoPrefill = seconds.isFinite && seconds >= 0 ? seconds : nil }
    }

    func summary(infoPrefillSeconds: Double? = nil) -> LocalTimingSummary {
        lock.withLock {
            LocalTimingSummary(cold: cold, marks: marks, infoPrefillSeconds: infoPrefillSeconds ?? infoPrefill)
        }
    }
}

// MARK: Benchmark lab cold vs warm comparison

/// A cold (first run, weights not loaded) and a warm (weights already loaded) timeline.
struct ColdWarmBenchmarkInput: Equatable, Sendable {
    let cold: LocalTimingSummary
    let warm: LocalTimingSummary
}

extension LocalBenchmarkLab {
    /// Reports cold and warm runs side by side for the first-token breakdown.
    static func coldWarm(input: ColdWarmBenchmarkInput) -> LocalColdWarmReport {
        LocalFirstTokenBenchmark.compare(cold: input.cold, warm: input.warm)
    }

    /// Cold, warm, then warm again on the same prompt; prints each stage in ms with deltas.
    static func coldWarmSequence(input: ColdWarmSequenceInput) -> String {
        LocalFirstTokenBenchmark.sequence(cold: input.cold, warm: input.warm, warmAgain: input.warmAgain)
    }
}

enum LocalBenchmarkLab {
    static let splitFirstTokenFlagKey = LocalInferenceTimelineRecorder.flagKey
}
