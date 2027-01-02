import Foundation

// Configurable and automatic context capacity (turn 9, Job 2). Status: IMPLEMENTED_UNVERIFIED.
// Automatic is the default. It picks a capacity per model, device and task from the model limit,
// the backend limit, memory headroom and past results, and may grow 4K -> 8K -> 16K -> 32K.
// Nothing here calls a cloud service. Benchmarks and real on-device numbers need the iPhone.

enum LocalContextSetting: Equatable, Sendable {
    case automatic
    case tokens4096
    case tokens8192
    case tokens16384
    case tokens32768
    case custom(Int)

    static let defaultsKey = "poki.local.context.setting"

    static let ladder: [Int] = [4_096, 8_192, 16_384, 32_768]

    static func load(from defaults: UserDefaults) -> LocalContextSetting {
        guard let raw = defaults.string(forKey: defaultsKey) else { return .automatic }
        return parse(raw)
    }

    func save(to defaults: UserDefaults) {
        defaults.set(encoded, forKey: Self.defaultsKey)
    }

    var encoded: String {
        switch self {
        case .automatic: return "automatic"
        case .tokens4096: return "4096"
        case .tokens8192: return "8192"
        case .tokens16384: return "16384"
        case .tokens32768: return "32768"
        case .custom(let value): return "custom:\(value)"
        }
    }

    static func parse(_ raw: String) -> LocalContextSetting {
        switch raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "4096": return .tokens4096
        case "8192": return .tokens8192
        case "16384": return .tokens16384
        case "32768": return .tokens32768
        case "custom:":
            return .automatic
        default:
            if raw.hasPrefix("custom:"), let value = Int(raw.dropFirst(7)), value >= 1_024 {
                return .custom(min(value, 131_072))
            }
            return .automatic
        }
    }

    var title: String {
        switch self {
        case .automatic: return "Automatic"
        case .tokens4096: return "4,096"
        case .tokens8192: return "8,192"
        case .tokens16384: return "16,384"
        case .tokens32768: return "32,768"
        case .custom(let value): return "Custom (\(value))"
        }
    }

    var isManual: Bool { self != .automatic }

    var manualCapacity: Int? {
        switch self {
        case .automatic: return nil
        case .tokens4096: return 4_096
        case .tokens8192: return 8_192
        case .tokens16384: return 16_384
        case .tokens32768: return 32_768
        case .custom(let value): return value
        }
    }
}

/// Three separate numbers: total context capacity, maximum input tokens and reserved output.
struct LocalContextLimits: Equatable, Sendable {
    let totalCapacity: Int
    let reservedOutputTokens: Int
    let modelMaxTokens: Int
    let backendMaxTokens: Int
    let isAutomatic: Bool

    var maxInputTokens: Int { max(0, totalCapacity - reservedOutputTokens) }
}

struct LocalCapacityDecision: Equatable, Sendable {
    let limits: LocalContextLimits
    let reason: String
    let changed: Bool
    let settingsTitle: String
    let diagnostic: String
}

struct LocalCapacityRecord: Codable, Equatable, Sendable {
    var hardwareKey: String
    var lastGoodCapacity: Int?
    var fastestTokensPerSecond: Double?
    var lowestHeadroomMiB: Int?
    var pressureEvents: Int = 0
    var failedCapacities: [Int] = []
    var updatedAt: Date?
}

/// A benchmark record for one capacity: memory, prefill time, speed, heat and stability.
struct LocalCapacityBenchmark: Codable, Equatable, Sendable {
    var capacity: Int
    var model: String
    var peakMemoryMiB: Int
    var prefillSeconds: Double
    var tokensPerSecond: Double
    var thermalAtEnd: String
    var stable: Bool
    var date: Date
}

enum LocalCapacityStore {
    static let recordsKey = "poki.local.capacity.records.v1"
    static let benchmarksKey = "poki.local.capacity.benchmarks.v1"

    static func record(for key: String, defaults: UserDefaults) -> LocalCapacityRecord {
        guard let data = defaults.data(forKey: recordsKey),
              let records = try? JSONDecoder().decode([LocalCapacityRecord].self, from: data),
              let found = records.first(where: { $0.hardwareKey == key }) else {
            return LocalCapacityRecord(hardwareKey: key)
        }
        return found
    }

    static func save(_ record: LocalCapacityRecord, defaults: UserDefaults) {
        var records = loadRecords(defaults)
        records.removeAll { $0.hardwareKey == record.hardwareKey }
        records.append(record)
        if let data = try? JSONEncoder().encode(records) { defaults.set(data, forKey: recordsKey) }
    }

    static func loadRecords(_ defaults: UserDefaults) -> [LocalCapacityRecord] {
        guard let data = defaults.data(forKey: recordsKey),
              let records = try? JSONDecoder().decode([LocalCapacityRecord].self, from: data) else { return [] }
        return records
    }

    static func benchmarks(defaults: UserDefaults) -> [LocalCapacityBenchmark] {
        guard let data = defaults.data(forKey: benchmarksKey),
              let list = try? JSONDecoder().decode([LocalCapacityBenchmark].self, from: data) else { return [] }
        return list
    }

    static func saveBenchmark(_ benchmark: LocalCapacityBenchmark, defaults: UserDefaults) {
        var list = benchmarks(defaults: defaults)
        list.append(benchmark)
        if let data = try? JSONEncoder().encode(list) { defaults.set(data, forKey: benchmarksKey) }
    }

    static func recordPressure(key: String, capacity: Int, now: Date = Date(), defaults: UserDefaults) {
        var record = record(for: key, defaults: defaults)
        record.pressureEvents += 1
        if !record.failedCapacities.contains(capacity) { record.failedCapacities.append(capacity) }
        record.failedCapacities.sort()
        if record.lastGoodCapacity == capacity { record.lastGoodCapacity = nil }
        record.updatedAt = now
        save(record, defaults: defaults)
    }

    static func recordSuccess(key: String, capacity: Int, tokensPerSecond: Double? = nil, headroomMiB: Int? = nil, now: Date = Date(), defaults: UserDefaults) {
        var record = record(for: key, defaults: defaults)
        record.lastGoodCapacity = capacity
        if let tokensPerSecond { record.fastestTokensPerSecond = max(record.fastestTokensPerSecond ?? 0, tokensPerSecond) }
        if let headroomMiB { record.lowestHeadroomMiB = min(record.lowestHeadroomMiB ?? headroomMiB, headroomMiB) }
        record.updatedAt = now
        save(record, defaults: defaults)
    }
}

enum LocalContextPlanner {
    /// Qwen 3.5 2B model limit. The model file's own limit is the ceiling; this default is only
    /// used when the caller has no model metadata.
    static let defaultModelMaxTokens = 32_768
    static let defaultBackendMaxTokens = 32_768

    static func reservedOutput(for capacity: Int) -> Int {
        switch capacity {
        case ..<8_192: return 512
        case ..<16_384: return 768
        default: return 1_024
        }
    }

    static func workingReserveMiB(for capacity: Int) -> Int {
        switch capacity {
        case ..<8_192: return 0
        case ..<16_384: return 128
        case ..<32_768: return 384
        default: return 896
        }
    }

    /// Plans the limits for a run. Automatic grows one step when the required input needs it and
    /// the memory plus past results allow it; it steps down after a pressure event. Manual uses
    /// the chosen capacity, but never exceeds the model or backend limit.
    static func plan(setting: LocalContextSetting,
                     modelMaxTokens: Int = defaultModelMaxTokens,
                     backendMaxTokens: Int = defaultBackendMaxTokens,
                     headroomBytes: UInt64,
                     weightBytes: Int64 = 0,
                     alreadyLoaded: Bool = true,
                     requiredInputTokens: Int = 0,
                     hardwareKey: String = "generic",
                     defaults: UserDefaults? = nil) -> LocalCapacityDecision {
        let ceiling = max(1_024, min(modelMaxTokens, backendMaxTokens))
        let headroomMiB = Int(headroomBytes / 1_048_576)
        let weightMiB = Int(max(0, weightBytes) / 1_048_576)
        let record = defaults.map { LocalCapacityStore.record(for: hardwareKey, defaults: $0) } ?? LocalCapacityRecord(hardwareKey: hardwareKey)
        let availableMiB = alreadyLoaded ? headroomMiB : max(0, headroomMiB - weightMiB)

        func fitsMemory(_ capacity: Int) -> Bool {
            // Keep the same minimum safety headroom as the inference policy (384 MiB).
            return availableMiB >= 384 + workingReserveMiB(for: capacity)
        }
        func limits(_ capacity: Int, automatic: Bool, reason: String, changed: Bool) -> LocalCapacityDecision {
            let bounded = max(512, min(capacity, ceiling))
            let reserved = min(reservedOutput(for: bounded), max(1, bounded / 4))
            let value = LocalContextLimits(totalCapacity: bounded, reservedOutputTokens: reserved, modelMaxTokens: modelMaxTokens, backendMaxTokens: backendMaxTokens, isAutomatic: automatic)
            let diagnostic = "context=\(bounded) max_input=\(value.maxInputTokens) reserved_output=\(reserved) setting=\(setting.title) reason=\(reason)"
            return LocalCapacityDecision(limits: value, reason: reason, changed: changed, settingsTitle: setting.title, diagnostic: diagnostic)
        }

        if let manual = setting.manualCapacity {
            if manual > ceiling {
                return limits(ceiling, automatic: false, reason: "manual \(manual) exceeds model/backend limit \(ceiling); using \(ceiling), nothing higher", changed: true)
            }
            let reason = fitsMemory(manual) ? "manual choice" : "manual choice; memory headroom is below the safe working reserve and preflight may refuse"
            return limits(manual, automatic: false, reason: reason, changed: false)
        }

        // Automatic.
        let allowed = LocalContextSetting.ladder.filter { $0 <= ceiling }
        guard var chosen = allowed.last else {
            return limits(ceiling, automatic: true, reason: "below the 4K ladder; using model/backend limit \(ceiling)", changed: false)
        }
        var reason = "automatic: largest capacity within memory safety"
        if let good = record.lastGoodCapacity, allowed.contains(good), fitsMemory(good), !record.failedCapacities.contains(good) {
            chosen = good
            reason = "automatic: learned good capacity for this hardware"
        } else {
            chosen = allowed.last(where: { fitsMemory($0) && !record.failedCapacities.contains($0) }) ?? allowed.first ?? ceiling
        }
        // Failed capacities step down: never repeat a capacity that caused pressure.
        while record.failedCapacities.contains(chosen), let lower = allowed.last(where: { $0 < chosen && !record.failedCapacities.contains($0) }) {
            chosen = lower
            reason = "automatic: stepped down from a capacity that caused pressure before"
        }
        // Safe expansion for an oversized request: grow one ladder step at a time.
        var changed = false
        while requiredInputTokens > max(0, chosen - reservedOutput(for: chosen)) {
            guard let next = allowed.first(where: { $0 > chosen }), fitsMemory(next), !record.failedCapacities.contains(next) else { break }
            chosen = next
            changed = true
            reason = "automatic: expanded to fit \(requiredInputTokens) input tokens within memory and stability limits"
        }
        if requiredInputTokens > max(0, chosen - reservedOutput(for: chosen)) {
            reason = "automatic: requested \(requiredInputTokens) input tokens exceeds the largest safe capacity \(chosen); request must be compacted"
        }
        return limits(chosen, automatic: true, reason: reason, changed: changed)
    }

    /// Convenience bridge used by `BacktapeModel` before loading weights: the input limit passed
    /// to the tokenizer loader, clamped to the model/backend ceiling.
    static func inputLimitForRun(profile: LocalContextProfile, defaults: UserDefaults, modelID: String, headroomBytes: UInt64, weightBytes: Int64, alreadyLoaded: Bool) -> LocalCapacityDecision {
        let setting = LocalContextSetting.load(from: defaults)
        let key = "ios-\(modelID)-mlx"
        let base: Int
        if setting.isManual {
            base = setting.manualCapacity ?? profile.inputTokenLimit
        } else {
            // Start from the safe capacity the existing memory profile already selected.
            base = max(profile.inputTokenLimit, 4_096)
        }
        let planned = plan(setting: setting.isManual ? setting : .automatic,
                          modelMaxTokens: defaultModelMaxTokens,
                          backendMaxTokens: defaultBackendMaxTokens,
                          headroomBytes: headroomBytes,
                          weightBytes: weightBytes,
                          alreadyLoaded: alreadyLoaded,
                          requiredInputTokens: 0,
                          hardwareKey: key,
                          defaults: defaults)
        if planned.limits.totalCapacity >= base || planned.limits.isAutomatic { return planned }
        return LocalContextDecisionHelper.clamp(planned, to: base, setting: setting)
    }
}

private enum LocalContextDecisionHelper {
    static func clamp(_ decision: LocalCapacityDecision, to capacity: Int, setting: LocalContextSetting) -> LocalCapacityDecision {
        let bounded = max(512, min(capacity, decision.limits.modelMaxTokens, decision.limits.backendMaxTokens))
        let reserved = min(LocalContextPlanner.reservedOutput(for: bounded), max(1, bounded / 4))
        let limits = LocalContextLimits(totalCapacity: bounded, reservedOutputTokens: reserved, modelMaxTokens: decision.limits.modelMaxTokens, backendMaxTokens: decision.limits.backendMaxTokens, isAutomatic: decision.limits.isAutomatic)
        return LocalCapacityDecision(
            limits: limits,
            reason: decision.reason + "; kept at least the memory-profile capacity",
            changed: true,
            settingsTitle: decision.settingsTitle,
            diagnostic: "context=\(bounded) max_input=\(limits.maxInputTokens) reserved_output=\(reserved) setting=\(setting.title) reason=\(decision.reason + "; kept at least the memory-profile capacity")")
    }
}
