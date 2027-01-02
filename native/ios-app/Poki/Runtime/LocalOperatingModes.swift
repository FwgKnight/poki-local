import Foundation

// Turn 19, section 4: operating modes (source only, IMPLEMENTED_UNVERIFIED).
// Flags are default off. No working chat path is changed here.

enum LocalOperatingModesFlags {
    static let enabledKey = "poki.local.operating.modes.enabled"
    static let modeKey = "poki.local.operating.mode"
    static let customKey = "poki.local.operating.custom"

    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

enum LocalOperatingMode: String, Codable, Equatable, CaseIterable, Sendable {
    case automatic
    case localOnly = "local_only"
    case hybrid
    case cloudPreferred = "cloud_preferred"
    case maximumSpeed = "maximum_speed"
    case maximumAccuracy = "maximum_accuracy"
    case batterySaver = "battery_saver"
    case learning
    case benchmark
    case experimental
    case cleanSlate = "clean_slate"
    case custom

    var displayName: String {
        switch self {
        case .automatic: return "Automatic"
        case .localOnly: return "Local Only"
        case .hybrid: return "Hybrid"
        case .cloudPreferred: return "Cloud Preferred"
        case .maximumSpeed: return "Maximum Speed"
        case .maximumAccuracy: return "Maximum Accuracy"
        case .batterySaver: return "Battery Saver"
        case .learning: return "Learning"
        case .benchmark: return "Benchmark"
        case .experimental: return "Experimental"
        case .cleanSlate: return "Clean Slate"
        case .custom: return "Custom"
        }
    }
}

enum LocalModelChoicePreference: String, Codable, Equatable, CaseIterable, Sendable {
    case balanced
    case localFirst = "local_first"
    case cloudFirst = "cloud_first"
    case fastest
    case mostAccurate = "most_accurate"
    case smallestLocal = "smallest_local"
}

enum LocalVerificationLevel: String, Codable, Equatable, CaseIterable, Sendable {
    case none
    case low
    case standard
    case strict
}

struct LocalOperatingModeOverrides: Codable, Equatable, Sendable {
    var cloudAllowed: Bool
    var modelPreference: LocalModelChoicePreference
    var contextCeiling: Int
    var learningEnabled: Bool
    var benchmarkEnabled: Bool
    var deterministicFirst: Bool
    var verification: LocalVerificationLevel

    init(cloudAllowed: Bool = false, modelPreference: LocalModelChoicePreference = .localFirst,
         contextCeiling: Int = 4096, learningEnabled: Bool = false,
         benchmarkEnabled: Bool = false, deterministicFirst: Bool = true,
         verification: LocalVerificationLevel = .standard) {
        self.cloudAllowed = cloudAllowed
        self.modelPreference = modelPreference
        self.contextCeiling = max(512, contextCeiling)
        self.learningEnabled = learningEnabled
        self.benchmarkEnabled = benchmarkEnabled
        self.deterministicFirst = deterministicFirst
        self.verification = verification
    }
}

enum LocalCloudDecision: Equatable, Sendable {
    case allowed
    case refused(String)

    var refusedReason: String? {
        if case .refused(let reason) = self { return reason }
        return nil
    }
}

/// All settings one mode controls. The mode is the single selected value; each policy is pure
/// data so callers cannot drift from the mapping.
struct LocalOperatingModePolicy: Codable, Equatable, Sendable {
    let mode: LocalOperatingMode
    let cloudAllowed: Bool
    let modelPreference: LocalModelChoicePreference
    let contextCeiling: Int
    let learningEnabled: Bool
    let benchmarkEnabled: Bool
    let deterministicFirst: Bool
    let verification: LocalVerificationLevel

    func cloudDecision(provider: String) -> LocalCloudDecision {
        if cloudAllowed { return .allowed }
        let name = provider.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "cloud" : provider
        return .refused("\(mode.displayName) does not allow cloud models. Cloud path \(name) was refused. Nothing was sent.")
    }

    static func policy(for mode: LocalOperatingMode,
                       overrides: LocalOperatingModeOverrides? = nil) -> LocalOperatingModePolicy {
        switch mode {
        case .automatic:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: true, modelPreference: .balanced,
                                            contextCeiling: 4096, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: false,
                                            verification: .standard)
        case .localOnly:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: false, modelPreference: .localFirst,
                                            contextCeiling: 4096, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: true,
                                            verification: .standard)
        case .hybrid:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: true, modelPreference: .localFirst,
                                            contextCeiling: 4096, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: false,
                                            verification: .standard)
        case .cloudPreferred:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: true, modelPreference: .cloudFirst,
                                            contextCeiling: 4096, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: false,
                                            verification: .standard)
        case .maximumSpeed:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: true, modelPreference: .fastest,
                                            contextCeiling: 2048, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: false,
                                            verification: .low)
        case .maximumAccuracy:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: true, modelPreference: .mostAccurate,
                                            contextCeiling: 8192, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: true,
                                            verification: .strict)
        case .batterySaver:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: false, modelPreference: .smallestLocal,
                                            contextCeiling: 2048, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: true,
                                            verification: .standard)
        case .learning:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: true, modelPreference: .balanced,
                                            contextCeiling: 4096, learningEnabled: true,
                                            benchmarkEnabled: false, deterministicFirst: false,
                                            verification: .standard)
        case .benchmark:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: true, modelPreference: .balanced,
                                            contextCeiling: 4096, learningEnabled: false,
                                            benchmarkEnabled: true, deterministicFirst: true,
                                            verification: .strict)
        case .experimental:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: false, modelPreference: .localFirst,
                                            contextCeiling: 4096, learningEnabled: true,
                                            benchmarkEnabled: true, deterministicFirst: false,
                                            verification: .standard)
        case .cleanSlate:
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: false, modelPreference: .localFirst,
                                            contextCeiling: 2048, learningEnabled: false,
                                            benchmarkEnabled: false, deterministicFirst: true,
                                            verification: .standard)
        case .custom:
            let values = overrides ?? LocalOperatingModeOverrides()
            return LocalOperatingModePolicy(mode: mode, cloudAllowed: values.cloudAllowed,
                                            modelPreference: values.modelPreference,
                                            contextCeiling: values.contextCeiling,
                                            learningEnabled: values.learningEnabled,
                                            benchmarkEnabled: values.benchmarkEnabled,
                                            deterministicFirst: values.deterministicFirst,
                                            verification: values.verification)
        }
    }
}

enum LocalOperatingModeStore {
    static func currentMode(in defaults: UserDefaults = .standard) -> LocalOperatingMode {
        guard LocalOperatingModesFlags.enabled(in: defaults) else { return .automatic }
        guard let raw = defaults.string(forKey: LocalOperatingModesFlags.modeKey),
              let mode = LocalOperatingMode(rawValue: raw) else { return .automatic }
        return mode
    }

    static func setMode(_ mode: LocalOperatingMode, in defaults: UserDefaults = .standard) {
        defaults.set(mode.rawValue, forKey: LocalOperatingModesFlags.modeKey)
    }

    static func overrides(in defaults: UserDefaults = .standard) -> LocalOperatingModeOverrides? {
        guard let data = defaults.data(forKey: LocalOperatingModesFlags.customKey) else { return nil }
        return try? JSONDecoder().decode(LocalOperatingModeOverrides.self, from: data)
    }

    static func setOverrides(_ values: LocalOperatingModeOverrides, in defaults: UserDefaults = .standard) {
        defaults.set(try? JSONEncoder().encode(values), forKey: LocalOperatingModesFlags.customKey)
    }

    static func policy(in defaults: UserDefaults = .standard) -> LocalOperatingModePolicy {
        let mode = currentMode(in: defaults)
        return LocalOperatingModePolicy.policy(for: mode, overrides: overrides(in: defaults))
    }

    /// One gate for every cloud path. Local Only returns a plain refusal and sends nothing.
    static func cloudDecision(provider: String, in defaults: UserDefaults = .standard) -> LocalCloudDecision {
        policy(in: defaults).cloudDecision(provider: provider)
    }
}
