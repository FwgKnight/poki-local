import Foundation

// Turn 16, section 12: adaptive, versioned skills (source only, IMPLEMENTED_UNVERIFIED).
// Flags are default off. No skill runs unless its preconditions and verification pass.

enum LocalAdaptiveSkillFlags {
    static let enabledKey = "poki.local.adaptive.skills.enabled"
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

enum AdaptiveSkillParameterType: String, Codable, Equatable, Sendable {
    case string
    case number
    case boolean
    case choice
}

struct AdaptiveSkillParameter: Codable, Equatable, Sendable {
    let name: String
    let type: AdaptiveSkillParameterType
    let required: Bool
    let defaultValue: String?
    let choices: [String]
    let description: String

    init(name: String, type: AdaptiveSkillParameterType, required: Bool = true,
         defaultValue: String? = nil, choices: [String] = [], description: String = "") {
        self.name = name
        self.type = type
        self.required = required
        self.defaultValue = defaultValue
        self.choices = choices
        self.description = description
    }
}

struct AdaptiveSkillPrecondition: Codable, Equatable, Sendable {
    let appBundleID: String?
    let requiredScreen: String?
    let requiredUIState: LocalUIStateClass?
    let textContains: String?

    init(appBundleID: String? = nil, requiredScreen: String? = nil,
         requiredUIState: LocalUIStateClass? = nil, textContains: String? = nil) {
        self.appBundleID = appBundleID
        self.requiredScreen = requiredScreen
        self.requiredUIState = requiredUIState
        self.textContains = textContains
    }
}

struct AdaptiveSkillScreenCheck: Codable, Equatable, Sendable {
    let expectedScreen: String?
    let expectedUIState: LocalUIStateClass?
    let textContains: String?
}

struct AdaptiveSkillVerification: Codable, Equatable, Sendable {
    let expectedText: String?
    let expectedScreen: String?
    let expectedUIState: LocalUIStateClass?
    let mustNotContain: String?
}

enum AdaptiveSkillStepKind: String, Codable, Equatable, Sendable {
    case macro
    case setText
    case tapIdentifier
    case wait
    case custom
}

/// A step is either a parameterized action or a recorded macro part.
/// Macro steps always carry a screen check that is evaluated before the macro runs.
struct AdaptiveSkillStep: Codable, Equatable, Sendable {
    let id: String
    let kind: AdaptiveSkillStepKind
    let parameter: String?
    let literal: String?
    let macroRecordID: UUID?
    let screenCheck: AdaptiveSkillScreenCheck?
    let note: String

    init(id: String, kind: AdaptiveSkillStepKind, parameter: String? = nil,
         literal: String? = nil, macroRecordID: UUID? = nil,
         screenCheck: AdaptiveSkillScreenCheck? = nil, note: String = "") {
        self.id = id
        self.kind = kind
        self.parameter = parameter
        self.literal = literal
        self.macroRecordID = macroRecordID
        self.screenCheck = screenCheck
        self.note = note
    }
}

struct AdaptiveSkillAlternatePath: Codable, Equatable, Sendable {
    let id: String
    let condition: String
    let steps: [AdaptiveSkillStep]
}

struct AdaptiveSkillRecovery: Codable, Equatable, Sendable {
    let id: String
    let trigger: String
    let steps: [AdaptiveSkillStep]
}

struct AdaptiveSkillKnownFailure: Codable, Equatable, Sendable {
    let signature: String
    let note: String
    let workaround: String?
}

struct AdaptiveSkillCompatibility: Codable, Equatable, Sendable {
    let minimumAppVersion: String?
    let maximumAppVersion: String?
    let minimumIOS: String?
    /// Screen or locale notes; never fixed device coordinates.
    let notes: String

    init(minimumAppVersion: String? = nil, maximumAppVersion: String? = nil,
         minimumIOS: String? = nil, notes: String = "") {
        self.minimumAppVersion = minimumAppVersion
        self.maximumAppVersion = maximumAppVersion
        self.minimumIOS = minimumIOS
        self.notes = notes
    }

    func supports(appVersion: String?) -> Bool {
        guard let appVersion, !appVersion.isEmpty else {
            return minimumAppVersion == nil && maximumAppVersion == nil
        }
        if let minimum = minimumAppVersion, appVersion.compare(minimum, options: .numeric) == .orderedAscending {
            return false
        }
        if let maximum = maximumAppVersion, appVersion.compare(maximum, options: .numeric) == .orderedDescending {
            return false
        }
        return true
    }
}

struct AdaptiveSkillHistoryEntry: Codable, Equatable, Sendable {
    let at: Date
    let success: Bool
    let durationSeconds: Double
    let usedRecovery: Bool
    let evidence: String
}

struct AdaptiveSkillStats: Codable, Equatable, Sendable {
    var attempts: Int = 0
    var successes: Int = 0
    var failures: Int = 0
    var consecutiveSuccesses: Int = 0
    var totalDurationSeconds: Double = 0
    var lastUsedAt: Date? = nil

    var successRate: Double {
        attempts > 0 ? Double(successes) / Double(attempts) : 0
    }

    var averageDurationSeconds: Double {
        attempts > 0 ? totalDurationSeconds / Double(attempts) : 0
    }
}

struct AdaptiveSkill: Codable, Equatable, Identifiable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let id: String
    let name: String
    let version: Int
    let appBundleID: String
    let description: String
    let preconditions: [AdaptiveSkillPrecondition]
    let parameters: [AdaptiveSkillParameter]
    let steps: [AdaptiveSkillStep]
    let alternatePaths: [AdaptiveSkillAlternatePath]
    let verification: AdaptiveSkillVerification
    let recovery: [AdaptiveSkillRecovery]
    let knownFailures: [AdaptiveSkillKnownFailure]
    let compatibility: AdaptiveSkillCompatibility
    var confidence: Double
    var stats: AdaptiveSkillStats
    var history: [AdaptiveSkillHistoryEntry]

    init(schemaVersion: Int = AdaptiveSkill.currentSchemaVersion,
         id: String, name: String, version: Int = 1, appBundleID: String,
         description: String = "", preconditions: [AdaptiveSkillPrecondition],
         parameters: [AdaptiveSkillParameter] = [], steps: [AdaptiveSkillStep],
         alternatePaths: [AdaptiveSkillAlternatePath] = [],
         verification: AdaptiveSkillVerification,
         recovery: [AdaptiveSkillRecovery] = [],
         knownFailures: [AdaptiveSkillKnownFailure] = [],
         compatibility: AdaptiveSkillCompatibility = AdaptiveSkillCompatibility(),
         confidence: Double = 0.5, stats: AdaptiveSkillStats = AdaptiveSkillStats(),
         history: [AdaptiveSkillHistoryEntry] = []) {
        self.schemaVersion = schemaVersion
        self.id = id
        self.name = name
        self.version = version
        self.appBundleID = appBundleID
        self.description = description
        self.preconditions = preconditions
        self.parameters = parameters
        self.steps = steps
        self.alternatePaths = alternatePaths
        self.verification = verification
        self.recovery = recovery
        self.knownFailures = knownFailures
        self.compatibility = compatibility
        self.confidence = confidence
        self.stats = stats
        self.history = history
    }

    func validate() -> [String] {
        var errors: [String] = []
        if schemaVersion != Self.currentSchemaVersion { errors.append("unsupported skill schemaVersion \(schemaVersion)") }
        if id.isEmpty { errors.append("skill id is empty") }
        if name.isEmpty { errors.append("skill name is empty") }
        if version < 1 { errors.append("skill version must be at least 1") }
        if appBundleID.isEmpty { errors.append("appBundleID is empty") }
        if steps.isEmpty { errors.append("skill has no steps") }
        let parameterNames = parameters.map { $0.name }
        if Set(parameterNames).count != parameterNames.count { errors.append("duplicate parameter names") }
        for parameter in parameters where parameter.name.isEmpty {
            errors.append("empty parameter name")
        }
        for step in steps {
            if step.kind == .macro {
                guard step.macroRecordID != nil else { errors.append("macro step \(step.id) has no macro id"); continue }
                if step.screenCheck == nil { errors.append("macro step \(step.id) needs a screen check") }
            }
            if let name = step.parameter, !parameterNames.contains(name) {
                errors.append("step \(step.id) uses unknown parameter \(name)")
            }
        }
        return errors
    }

    mutating func recordOutcome(success: Bool, durationSeconds: Double, at: Date = Date(),
                                usedRecovery: Bool = false, evidence: String = "") {
        stats.attempts += 1
        if success {
            stats.successes += 1
            stats.consecutiveSuccesses += 1
        } else {
            stats.failures += 1
            stats.consecutiveSuccesses = 0
        }
        stats.totalDurationSeconds += max(0, durationSeconds)
        stats.lastUsedAt = at
        // Confidence is the measured success rate from real recorded runs, not a guess.
        confidence = stats.successRate
        history.append(AdaptiveSkillHistoryEntry(at: at, success: success,
                                                  durationSeconds: max(0, durationSeconds),
                                                  usedRecovery: usedRecovery, evidence: evidence))
        if history.count > 50 { history.removeFirst(history.count - 50) }
    }
}

enum AdaptiveSkillPromotionRule {
    static let minimumAttempts = 3
    static let minimumSuccessRate = 0.8
    static let minimumConsecutiveSuccesses = 2

    /// A single success never promotes a skill. Repeated measured success is required.
    static func canPromote(_ skill: AdaptiveSkill) -> Bool {
        skill.validate().isEmpty
            && skill.stats.attempts >= minimumAttempts
            && skill.stats.successRate >= minimumSuccessRate
            && skill.stats.consecutiveSuccesses >= minimumConsecutiveSuccesses
    }
}

enum AdaptiveSkillError: Error, Equatable {
    case invalidSkill(String)
    case missingParameter(String)
    case invalidParameter(String)
    case preconditionRefused(String)
    case macroScreenCheckRefused(String)
    case verificationFailed(String)
    case stepFailed(String)
}

struct AdaptiveSkillEnvironment: Equatable, Sendable {
    let appBundleID: String
    let appVersion: String?
    let screenID: String
    let uiState: LocalUIStateClass
    let visibleText: String
    let now: Date

    init(appBundleID: String, appVersion: String? = nil, screenID: String,
         uiState: LocalUIStateClass = .normal, visibleText: String = "", now: Date = Date()) {
        self.appBundleID = appBundleID
        self.appVersion = appVersion
        self.screenID = screenID
        self.uiState = uiState
        self.visibleText = visibleText
        self.now = now
    }

    func matches(_ check: AdaptiveSkillScreenCheck) -> (Bool, String) {
        if let expected = check.expectedScreen, expected != screenID {
            return (false, "screen is \(screenID), expected \(expected)")
        }
        if let expected = check.expectedUIState, expected != uiState {
            return (false, "UI state is \(uiState.rawValue), expected \(expected.rawValue)")
        }
        if let text = check.textContains, !visibleText.contains(text) {
            return (false, "screen text does not contain \(text)")
        }
        return (true, "screen check passed")
    }
}

protocol AdaptiveMacroRunner {
    func runMacro(recordID: UUID, check: AdaptiveSkillScreenCheck, environment: AdaptiveSkillEnvironment) throws -> String
}

struct AdaptiveSkillExecutionResult: Equatable, Sendable {
    let skillID: String
    let output: String
    let usedAlternatePath: String?
    let usedRecovery: Bool
    let durationSeconds: Double
    let evidence: [String]
}

/// Executes one skill record with typed parameter substitution and strict refusal.
final class AdaptiveSkillExecutor {
    let macroRunner: AdaptiveMacroRunner
    let performStep: (AdaptiveSkillStep, [String: String], AdaptiveSkillEnvironment) throws -> String
    let verifyResult: (AdaptiveSkillVerification, AdaptiveSkillEnvironment, String) -> Bool
    let alternatePathApplies: (AdaptiveSkillAlternatePath, AdaptiveSkillEnvironment) -> Bool
    let now: () -> Date

    init(macroRunner: AdaptiveMacroRunner,
         performStep: @escaping (AdaptiveSkillStep, [String: String], AdaptiveSkillEnvironment) throws -> String,
         verifyResult: @escaping (AdaptiveSkillVerification, AdaptiveSkillEnvironment, String) -> Bool,
         alternatePathApplies: @escaping (AdaptiveSkillAlternatePath, AdaptiveSkillEnvironment) -> Bool = { _, _ in false },
         now: @escaping () -> Date = { Date() }) {
        self.macroRunner = macroRunner
        self.performStep = performStep
        self.verifyResult = verifyResult
        self.alternatePathApplies = alternatePathApplies
        self.now = now
    }

    private func resolveParameters(skill: AdaptiveSkill, values: [String: String]) throws -> [String: String] {
        var resolved: [String: String] = [:]
        for parameter in skill.parameters {
            var value = values[parameter.name] ?? parameter.defaultValue
            if let candidate = value {
                switch parameter.type {
                case .number:
                    if Double(candidate) == nil { throw AdaptiveSkillError.invalidParameter("parameter \(parameter.name) is not a number") }
                case .boolean:
                    if candidate != "true" && candidate != "false" { throw AdaptiveSkillError.invalidParameter("parameter \(parameter.name) is not a boolean") }
                case .choice:
                    if !parameter.choices.isEmpty && !parameter.choices.contains(candidate) {
                        throw AdaptiveSkillError.invalidParameter("parameter \(parameter.name) is not one of the choices")
                    }
                case .string:
                    break
                }
            }
            if value == nil || (value?.isEmpty ?? true) {
                if parameter.required { throw AdaptiveSkillError.missingParameter("missing required parameter \(parameter.name)") }
                value = ""
            }
            resolved[parameter.name] = value
        }
        return resolved
    }

    static func substitute(_ text: String, values: [String: String]) throws -> String {
        var result = text
        var searchStart = result.startIndex
        while let open = result[searchStart...].range(of: "{{") {
            guard let close = result[open.upperBound...].range(of: "}}") else {
                throw AdaptiveSkillError.invalidParameter("unclosed parameter placeholder")
            }
            let name = String(result[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespaces)
            guard let value = values[name] else {
                throw AdaptiveSkillError.missingParameter("no value for placeholder \(name)")
            }
            result.replaceSubrange(open.lowerBound..<close.upperBound, with: value)
            searchStart = result.index(open.lowerBound, offsetBy: value.count)
        }
        return result
    }

    private func checkPreconditions(skill: AdaptiveSkill, environment: AdaptiveSkillEnvironment) throws {
        if !skill.validate().isEmpty {
            throw AdaptiveSkillError.invalidSkill(skill.validate().joined(separator: "; "))
        }
        guard environment.appBundleID == skill.appBundleID else {
            throw AdaptiveSkillError.preconditionRefused("app is \(environment.appBundleID), skill needs \(skill.appBundleID)")
        }
        guard skill.compatibility.supports(appVersion: environment.appVersion) else {
            throw AdaptiveSkillError.preconditionRefused("app version \(environment.appVersion ?? "unknown") is outside skill compatibility")
        }
        for precondition in skill.preconditions {
            if let expected = precondition.appBundleID, expected != environment.appBundleID {
                throw AdaptiveSkillError.preconditionRefused("precondition app \(expected) does not match \(environment.appBundleID)")
            }
            if let expected = precondition.requiredScreen, expected != environment.screenID {
                throw AdaptiveSkillError.preconditionRefused("precondition screen is \(environment.screenID), expected \(expected)")
            }
            if let expected = precondition.requiredUIState, expected != environment.uiState {
                throw AdaptiveSkillError.preconditionRefused("precondition UI state is \(environment.uiState.rawValue), expected \(expected.rawValue)")
            }
            if let text = precondition.textContains, !environment.visibleText.contains(text) {
                throw AdaptiveSkillError.preconditionRefused("precondition text not visible: \(text)")
            }
        }
        for failure in skill.knownFailures where !failure.signature.isEmpty {
            if environment.visibleText.contains(failure.signature) && failure.workaround == nil {
                throw AdaptiveSkillError.preconditionRefused("known failure present: \(failure.signature) - \(failure.note)")
            }
        }
    }

    private func runStep(_ step: AdaptiveSkillStep, values: [String: String],
                         environment: AdaptiveSkillEnvironment) throws -> String {
        switch step.kind {
        case .macro:
            guard let recordID = step.macroRecordID, let check = step.screenCheck else {
                throw AdaptiveSkillError.invalidSkill("macro step \(step.id) lacks macro id or screen check")
            }
            let (passed, reason) = environment.matches(check)
            guard passed else {
                throw AdaptiveSkillError.macroScreenCheckRefused("macro \(recordID.uuidString) refused: \(reason)")
            }
            return try macroRunner.runMacro(recordID: recordID, check: check, environment: environment)
        case .setText:
            if let parameter = step.parameter {
                guard let value = values[parameter] else {
                    throw AdaptiveSkillError.missingParameter("step \(step.id) needs parameter \(parameter)")
                }
                let text = try Self.substitute(value, values: values)
                return try performStep(step, values, environment) + text
            }
            let rendered = try Self.substitute(step.literal ?? "", values: values)
            return try performStep(step, values, environment) + rendered
        case .tapIdentifier, .wait, .custom:
            return try performStep(step, values, environment)
        }
    }

    /// Runs the skill. Refuses with a reason when a precondition or verification fails.
    func execute(skill: inout AdaptiveSkill, environment: AdaptiveSkillEnvironment,
                 parameterValues: [String: String] = [:]) throws -> AdaptiveSkillExecutionResult {
        let start = now()
        try checkPreconditions(skill: skill, environment: environment)
        let values = try resolveParameters(skill: skill, values: parameterValues)
        var evidence: [String] = ["preconditions passed"]
        var output = ""
        var usedAlternate: String? = nil
        var usedRecovery = false
        var stepsToRun = skill.steps
        if let alternate = skill.alternatePaths.first(where: { alternatePathApplies($0, environment) }) {
            stepsToRun = alternate.steps
            usedAlternate = alternate.id
            evidence.append("alternate path \(alternate.id): \(alternate.condition)")
        }
        var primaryError: String? = nil
        do {
            for step in stepsToRun {
                let result = try runStep(step, values: values, environment: environment)
                output += result
                evidence.append("step \(step.id) ok")
            }
        } catch {
            primaryError = String(describing: error)
            evidence.append("primary path failed: \(primaryError ?? "")")
        }

        var verified = primaryError == nil && verifyResult(skill.verification, environment, output)
        if let primaryError, !skill.recovery.isEmpty {
            evidence.append("recovery triggered: \(primaryError)")
            for recovery in skill.recovery {
                do {
                    for step in recovery.steps {
                        let result = try runStep(step, values: values, environment: environment)
                        output += result
                        evidence.append("recovery \(recovery.id) step \(step.id) ok")
                    }
                    usedRecovery = true
                    verified = verifyResult(skill.verification, environment, output)
                    if verified { break }
                } catch {
                    evidence.append("recovery \(recovery.id) failed: \(String(describing: error))")
                }
            }
        } else if !verified && skill.steps.isEmpty == false && primaryError == nil && !skill.recovery.isEmpty {
            evidence.append("verification failed; trying recovery")
            for recovery in skill.recovery {
                do {
                    for step in recovery.steps {
                        let result = try runStep(step, values: values, environment: environment)
                        output += result
                        evidence.append("recovery \(recovery.id) step \(step.id) ok")
                    }
                    usedRecovery = true
                    verified = verifyResult(skill.verification, environment, output)
                    if verified { break }
                } catch {
                    evidence.append("recovery \(recovery.id) failed: \(String(describing: error))")
                }
            }
        }

        let duration = max(0, now().timeIntervalSince(start))
        if verified {
            skill.recordOutcome(success: true, durationSeconds: duration, at: environment.now,
                                usedRecovery: usedRecovery, evidence: evidence.joined(separator: " | "))
            return AdaptiveSkillExecutionResult(skillID: skill.id, output: output,
                                                usedAlternatePath: usedAlternate, usedRecovery: usedRecovery,
                                                durationSeconds: duration, evidence: evidence)
        }
        let reason: String
        if let primaryError {
            reason = "primary path failed and recovery did not verify: \(primaryError)"
        } else {
            reason = "verification failed: expected \(skill.verification.expectedText ?? skill.verification.expectedScreen ?? "documented outcome")"
        }
        skill.recordOutcome(success: false, durationSeconds: duration, at: environment.now,
                            usedRecovery: usedRecovery, evidence: evidence.joined(separator: " | ") + " | " + reason)
        throw AdaptiveSkillError.verificationFailed(reason)
    }
}
