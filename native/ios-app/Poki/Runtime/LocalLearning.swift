import Foundation

// Turn 18, section 13: learning and strategy optimisation (source only, IMPLEMENTED_UNVERIFIED).
// Flags are default off. No preloaded app knowledge; every number comes from recorded runs.

enum LocalLearningFlags {
    static let enabledKey = "poki.local.learning.enabled"
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

enum AdaptiveTaskOutcome: String, Codable, Equatable, Sendable {
    case success
    case failure
    case cancelled
}

struct AdaptiveResourceUsage: Codable, Equatable, Sendable {
    let batteryPercent: Double?
    let thermalState: String?
    let memoryBytes: Int64?
    let networkBytes: Int64?

    init(batteryPercent: Double? = nil, thermalState: String? = nil,
         memoryBytes: Int64? = nil, networkBytes: Int64? = nil) {
        self.batteryPercent = batteryPercent
        self.thermalState = thermalState
        self.memoryBytes = memoryBytes
        self.networkBytes = networkBytes
    }
}

/// One finished task. Every field is measured or recorded; none is inferred from app names.
struct AdaptiveTaskRunRecord: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let objectiveKey: String
    let strategyID: String
    let strategyVersion: Int
    let outcome: AdaptiveTaskOutcome
    let durationSeconds: Double
    let actionCount: Int
    let wastedActions: Int
    let wrongTurns: Int
    let recoveryAttempts: Int
    let recoverySucceeded: Bool
    let localModelCalls: Int
    let cloudModelCalls: Int
    let inputTokens: Int
    let outputTokens: Int
    let perceptionSeconds: Double
    let skillLookupSeconds: Double
    let resources: AdaptiveResourceUsage
    let confidence: Double
    let at: Date
    let evidence: String

    init(id: UUID = UUID(), objectiveKey: String, strategyID: String, strategyVersion: Int,
         outcome: AdaptiveTaskOutcome, durationSeconds: Double, actionCount: Int = 0,
         wastedActions: Int = 0, wrongTurns: Int = 0, recoveryAttempts: Int = 0,
         recoverySucceeded: Bool = false, localModelCalls: Int = 0, cloudModelCalls: Int = 0,
         inputTokens: Int = 0, outputTokens: Int = 0, perceptionSeconds: Double = 0,
         skillLookupSeconds: Double = 0, resources: AdaptiveResourceUsage = AdaptiveResourceUsage(),
         confidence: Double = 0, at: Date = Date(), evidence: String = "") {
        self.id = id
        self.objectiveKey = objectiveKey
        self.strategyID = strategyID
        self.strategyVersion = strategyVersion
        self.outcome = outcome
        self.durationSeconds = max(0, durationSeconds)
        self.actionCount = max(0, actionCount)
        self.wastedActions = max(0, wastedActions)
        self.wrongTurns = max(0, wrongTurns)
        self.recoveryAttempts = max(0, recoveryAttempts)
        self.recoverySucceeded = recoverySucceeded
        self.localModelCalls = max(0, localModelCalls)
        self.cloudModelCalls = max(0, cloudModelCalls)
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.perceptionSeconds = max(0, perceptionSeconds)
        self.skillLookupSeconds = max(0, skillLookupSeconds)
        self.resources = resources
        self.confidence = min(1, max(0, confidence))
        self.at = at
        self.evidence = evidence
    }

    var succeeded: Bool { outcome == .success }
}

struct AdaptiveStrategyStats: Codable, Equatable, Sendable {
    var attempts: Int = 0
    var successes: Int = 0
    var failures: Int = 0
    var cancelled: Int = 0
    var consecutiveSuccesses: Int = 0
    var totalDurationSeconds: Double = 0
    var totalActions: Int = 0
    var totalWastedActions: Int = 0
    var totalWrongTurns: Int = 0
    var totalRecoveryAttempts: Int = 0
    var totalRecoverySuccesses: Int = 0
    var totalLocalCalls: Int = 0
    var totalCloudCalls: Int = 0
    var totalInputTokens: Int = 0
    var totalOutputTokens: Int = 0
    var totalPerceptionSeconds: Double = 0
    var totalSkillLookupSeconds: Double = 0

    var successRate: Double { attempts > 0 ? Double(successes) / Double(attempts) : 0 }
    var averageDurationSeconds: Double { attempts > 0 ? totalDurationSeconds / Double(attempts) : 0 }
    var averageWastedActions: Double { attempts > 0 ? Double(totalWastedActions) / Double(attempts) : 0 }
    var averageWrongTurns: Double { attempts > 0 ? Double(totalWrongTurns) / Double(attempts) : 0 }
    var recoverySuccessRate: Double {
        totalRecoveryAttempts > 0 ? Double(totalRecoverySuccesses) / Double(totalRecoveryAttempts) : 0
    }

    mutating func record(_ run: AdaptiveTaskRunRecord) {
        attempts += 1
        switch run.outcome {
        case .success:
            successes += 1
            consecutiveSuccesses += 1
        case .failure:
            failures += 1
            consecutiveSuccesses = 0
        case .cancelled:
            cancelled += 1
            consecutiveSuccesses = 0
        }
        totalDurationSeconds += run.durationSeconds
        totalActions += run.actionCount
        totalWastedActions += run.wastedActions
        totalWrongTurns += run.wrongTurns
        totalRecoveryAttempts += run.recoveryAttempts
        if run.recoverySucceeded { totalRecoverySuccesses += 1 }
        totalLocalCalls += run.localModelCalls
        totalCloudCalls += run.cloudModelCalls
        totalInputTokens += run.inputTokens
        totalOutputTokens += run.outputTokens
        totalPerceptionSeconds += run.perceptionSeconds
        totalSkillLookupSeconds += run.skillLookupSeconds
    }
}

struct AdaptiveStrategyVersion: Codable, Equatable, Sendable {
    let version: Int
    let planSummary: String
    /// Risk score 0...1; lower is safer. Recorded from review or tests, not guessed from app names.
    let riskScore: Double
    let createdAt: Date
    let note: String

    init(version: Int, planSummary: String, riskScore: Double = 0.5,
         createdAt: Date = Date(), note: String = "") {
        self.version = version
        self.planSummary = planSummary
        self.riskScore = min(1, max(0, riskScore))
        self.createdAt = createdAt
        self.note = note
    }
}

struct AdaptiveStrategyRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let objectiveKey: String
    let name: String
    var versions: [AdaptiveStrategyVersion]
    var activeVersion: Int?
    /// The reliable previous or alternative version kept for rollback and comparison.
    var backupVersion: Int?
    var statsByVersion: [String: AdaptiveStrategyStats]
    var runIDs: [UUID]

    init(id: String, objectiveKey: String, name: String,
         versions: [AdaptiveStrategyVersion] = [], activeVersion: Int? = nil,
         backupVersion: Int? = nil, statsByVersion: [String: AdaptiveStrategyStats] = [:],
         runIDs: [UUID] = []) {
        self.id = id
        self.objectiveKey = objectiveKey
        self.name = name
        self.versions = versions
        self.activeVersion = activeVersion
        self.backupVersion = backupVersion
        self.statsByVersion = statsByVersion
        self.runIDs = runIDs
    }

    func version(_ number: Int) -> AdaptiveStrategyVersion? {
        versions.first { $0.version == number }
    }

    func stats(for version: Int) -> AdaptiveStrategyStats {
        statsByVersion[String(version)] ?? AdaptiveStrategyStats()
    }
}

struct StrategyCostWeights: Codable, Equatable, Sendable {
    var lightLocalCall: Double = 1
    var cloudCall: Double = 10
    var inputToken: Double = 0.0001
    var outputToken: Double = 0.0002
    var action: Double = 0.01
    var wastedAction: Double = 0.05
}

struct StrategyComparison: Codable, Equatable, Sendable {
    let strategyID: String
    let strategyName: String
    let version: Int
    let attempts: Int
    let successRate: Double
    let medianDurationSeconds: Double
    let averageDurationSeconds: Double
    let averageWastedActions: Double
    let averageWrongTurns: Double
    let recoverySuccessRate: Double
    let localModelCalls: Int
    let cloudModelCalls: Int
    let inputTokens: Int
    let outputTokens: Int
    let estimatedCostUnits: Double
    let riskScore: Double
    let active: Bool
}

enum StrategyComparator {
    /// Reliability comes first. A faster but less reliable strategy loses.
    /// Then speed, lower cost, lower risk and fewer wasted actions break ties.
    static func isBetter(_ a: StrategyComparison, than b: StrategyComparison) -> Bool {
        if a.successRate != b.successRate { return a.successRate > b.successRate }
        if a.medianDurationSeconds != b.medianDurationSeconds { return a.medianDurationSeconds < b.medianDurationSeconds }
        if a.estimatedCostUnits != b.estimatedCostUnits { return a.estimatedCostUnits < b.estimatedCostUnits }
        if a.riskScore != b.riskScore { return a.riskScore < b.riskScore }
        if a.averageWastedActions != b.averageWastedActions { return a.averageWastedActions < b.averageWastedActions }
        return a.version > b.version
    }
}

enum StrategyPromotionRule {
    static let minimumAttempts = 3
    static let minimumSuccessRate = 0.8
    static let minimumConsecutiveSuccesses = 2

    static func refusalReason(for stats: AdaptiveStrategyStats) -> String? {
        if stats.attempts < minimumAttempts {
            return "needs \(minimumAttempts) attempts, has \(stats.attempts)"
        }
        if stats.successRate < minimumSuccessRate {
            return "success rate \(stats.successRate) is below \(minimumSuccessRate)"
        }
        if stats.consecutiveSuccesses < minimumConsecutiveSuccesses {
            return "needs \(minimumConsecutiveSuccesses) consecutive successes, has \(stats.consecutiveSuccesses)"
        }
        return nil
    }

    static func canPromote(_ stats: AdaptiveStrategyStats) -> Bool {
        refusalReason(for: stats) == nil
    }
}

enum StrategyLearningError: Error, Equatable {
    case strategyNotFound(String)
    case versionNotFound(strategyID: String, version: Int)
    case duplicateVersion(strategyID: String, version: Int)
    case promotionRefused(String)
    case rollbackUnavailable(String)
    case objectiveMismatch
}

final class LocalStrategyLearningStore {
    private(set) var strategies: [String: AdaptiveStrategyRecord] = [:]
    private(set) var runs: [AdaptiveTaskRunRecord] = []
    let costWeights: StrategyCostWeights

    init(costWeights: StrategyCostWeights = StrategyCostWeights()) {
        self.costWeights = costWeights
    }

    @discardableResult
    func registerStrategy(id: String, objectiveKey: String, name: String,
                          version: Int = 1, planSummary: String, riskScore: Double = 0.5,
                          createdAt: Date = Date()) throws -> AdaptiveStrategyRecord {
        var record = strategies[id] ?? AdaptiveStrategyRecord(id: id, objectiveKey: objectiveKey, name: name)
        guard record.objectiveKey == objectiveKey else { throw StrategyLearningError.objectiveMismatch }
        if record.version(version) != nil {
            throw StrategyLearningError.duplicateVersion(strategyID: id, version: version)
        }
        record.versions.append(AdaptiveStrategyVersion(version: version, planSummary: planSummary,
                                                       riskScore: riskScore, createdAt: createdAt))
        record.versions.sort { $0.version < $1.version }
        if record.activeVersion == nil { record.activeVersion = version }
        strategies[id] = record
        return record
    }

    @discardableResult
    func addVersion(strategyID: String, planSummary: String, riskScore: Double = 0.5,
                    note: String = "", createdAt: Date = Date()) throws -> AdaptiveStrategyVersion {
        guard var record = strategies[strategyID] else {
            throw StrategyLearningError.strategyNotFound(strategyID)
        }
        let next = (record.versions.map { $0.version }.max() ?? 0) + 1
        let version = AdaptiveStrategyVersion(version: next, planSummary: planSummary,
                                              riskScore: riskScore, createdAt: createdAt, note: note)
        record.versions.append(version)
        strategies[strategyID] = record
        return version
    }

    @discardableResult
    func recordRun(_ run: AdaptiveTaskRunRecord) throws -> AdaptiveStrategyStats {
        guard var record = strategies[run.strategyID] else {
            throw StrategyLearningError.strategyNotFound(run.strategyID)
        }
        guard record.objectiveKey == run.objectiveKey else { throw StrategyLearningError.objectiveMismatch }
        guard record.version(run.strategyVersion) != nil else {
            throw StrategyLearningError.versionNotFound(strategyID: run.strategyID, version: run.strategyVersion)
        }
        runs.append(run)
        var stats = record.stats(for: run.strategyVersion)
        stats.record(run)
        record.statsByVersion[String(run.strategyVersion)] = stats
        record.runIDs.append(run.id)
        strategies[run.strategyID] = record
        return stats
    }

    func comparison(strategyID: String, version: Int) throws -> StrategyComparison {
        guard let record = strategies[strategyID] else {
            throw StrategyLearningError.strategyNotFound(strategyID)
        }
        guard let versionRecord = record.version(version) else {
            throw StrategyLearningError.versionNotFound(strategyID: strategyID, version: version)
        }
        let stats = record.stats(for: version)
        let matchingRuns = runs.filter { $0.strategyID == strategyID && $0.strategyVersion == version }
        let durations = matchingRuns.map { $0.durationSeconds }.sorted()
        let median: Double
        if durations.isEmpty {
            median = 0
        } else if durations.count % 2 == 1 {
            median = durations[durations.count / 2]
        } else {
            median = (durations[durations.count / 2 - 1] + durations[durations.count / 2]) / 2
        }
        let cost = Double(stats.totalLocalCalls) * costWeights.lightLocalCall
            + Double(stats.totalCloudCalls) * costWeights.cloudCall
            + Double(stats.totalInputTokens) * costWeights.inputToken
            + Double(stats.totalOutputTokens) * costWeights.outputToken
            + Double(stats.totalActions) * costWeights.action
            + Double(stats.totalWastedActions) * costWeights.wastedAction
        return StrategyComparison(
            strategyID: strategyID, strategyName: record.name, version: version,
            attempts: stats.attempts, successRate: stats.successRate,
            medianDurationSeconds: median, averageDurationSeconds: stats.averageDurationSeconds,
            averageWastedActions: stats.averageWastedActions,
            averageWrongTurns: stats.averageWrongTurns,
            recoverySuccessRate: stats.recoverySuccessRate,
            localModelCalls: stats.totalLocalCalls, cloudModelCalls: stats.totalCloudCalls,
            inputTokens: stats.totalInputTokens, outputTokens: stats.totalOutputTokens,
            estimatedCostUnits: cost, riskScore: versionRecord.riskScore,
            active: record.activeVersion == version)
    }

    /// All strategies for one objective, best first. Reliability is the first rule.
    func rankedComparisons(objectiveKey: String) -> [StrategyComparison] {
        let items = strategies.values.filter { $0.objectiveKey == objectiveKey }
            .flatMap { record in record.versions.compactMap { try? comparison(strategyID: record.id, version: $0.version) } }
        return items.sorted { lhs, rhs in
            if lhs.successRate != rhs.successRate || lhs.attempts > 0 || rhs.attempts > 0 {
                if StrategyComparator.isBetter(lhs, than: rhs) { return true }
                if StrategyComparator.isBetter(rhs, than: lhs) { return false }
            }
            return lhs.strategyID < rhs.strategyID
        }
    }

    /// Best compared strategy that is not `activeVersion` and has real attempts.
    func reliableAlternative(strategyID: String, excludingVersion: Int) throws -> StrategyComparison? {
        guard let record = strategies[strategyID] else {
            throw StrategyLearningError.strategyNotFound(strategyID)
        }
        let candidates = record.versions
            .filter { $0.version != excludingVersion }
            .compactMap { try? comparison(strategyID: strategyID, version: $0.version) }
            .filter { $0.attempts > 0 }
            .sorted { StrategyComparator.isBetter($0, than: $1) }
        return candidates.first
    }

    func promotionRefusal(strategyID: String, version: Int) throws -> String? {
        guard let record = strategies[strategyID] else {
            throw StrategyLearningError.strategyNotFound(strategyID)
        }
        guard record.version(version) != nil else {
            throw StrategyLearningError.versionNotFound(strategyID: strategyID, version: version)
        }
        return StrategyPromotionRule.refusalReason(for: record.stats(for: version))
    }

    /// Promote a version after thresholds pass. The previous active version is kept as backup.
    @discardableResult
    func promote(strategyID: String, version: Int) throws -> AdaptiveStrategyRecord {
        guard var record = strategies[strategyID] else {
            throw StrategyLearningError.strategyNotFound(strategyID)
        }
        guard record.version(version) != nil else {
            throw StrategyLearningError.versionNotFound(strategyID: strategyID, version: version)
        }
        if let reason = StrategyPromotionRule.refusalReason(for: record.stats(for: version)) {
            throw StrategyLearningError.promotionRefused(reason)
        }
        if let previous = record.activeVersion, previous != version {
            record.backupVersion = previous
        } else if record.backupVersion == nil {
            record.backupVersion = try reliableAlternative(strategyID: strategyID, excludingVersion: version)?.version
        }
        record.activeVersion = version
        strategies[strategyID] = record
        return record
    }

    /// Roll back the active version to the kept backup version, and keep the old active as backup.
    @discardableResult
    func rollback(strategyID: String) throws -> AdaptiveStrategyRecord {
        guard var record = strategies[strategyID] else {
            throw StrategyLearningError.strategyNotFound(strategyID)
        }
        guard let backup = record.backupVersion, backup != record.activeVersion,
              record.version(backup) != nil else {
            throw StrategyLearningError.rollbackUnavailable("no different backup version for \(strategyID)")
        }
        let oldActive = record.activeVersion
        record.activeVersion = backup
        record.backupVersion = oldActive
        strategies[strategyID] = record
        return record
    }
}
