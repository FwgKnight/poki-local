import Foundation

// Turn 18, sections 14 and 15: universal benchmark harness (source only, IMPLEMENTED_UNVERIFIED).
// No app-specific knowledge is shipped here. No app-specific rules, selectors or answers.
// Flags are default off. No default chat or model path changes.

enum LocalBenchmarkFlags {
    static let enabledKey = "poki.local.benchmark.enabled"
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

struct BenchmarkFrame: Codable, Equatable, Sendable {
    let timestampSeconds: Double
    let screenID: String
    let uiState: LocalUIStateClass
    let ocrText: String
    let fingerprint: String

    init(timestampSeconds: Double, screenID: String = "", uiState: LocalUIStateClass = .unknown,
         ocrText: String = "", fingerprint: String = "") {
        self.timestampSeconds = timestampSeconds
        self.screenID = screenID
        self.uiState = uiState
        self.ocrText = ocrText
        self.fingerprint = fingerprint
    }
}

struct BenchmarkObjective: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let targetApp: String
    let objectiveText: String
    let frames: [BenchmarkFrame]
    let expectedOutcome: String?
    let maxDurationSeconds: Double?

    init(id: String, targetApp: String, objectiveText: String, frames: [BenchmarkFrame] = [],
         expectedOutcome: String? = nil, maxDurationSeconds: Double? = nil) {
        self.id = id
        self.targetApp = targetApp
        self.objectiveText = objectiveText
        self.frames = frames
        self.expectedOutcome = expectedOutcome
        self.maxDurationSeconds = maxDurationSeconds
    }
}

struct BenchmarkReplayInput: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let version: Int
    let targetApp: String
    let objectives: [BenchmarkObjective]
    let note: String

    init(id: String, version: Int = 1, targetApp: String, objectives: [BenchmarkObjective], note: String = "") {
        self.id = id
        self.version = version
        self.targetApp = targetApp
        self.objectives = objectives
        self.note = note
    }
}

enum BenchmarkKnowledgeMode: String, Codable, Equatable, CaseIterable, Sendable {
    case cleanSlate
    case learned
}

enum BenchmarkInferenceMode: String, Codable, Equatable, CaseIterable, Sendable {
    case localOnly
    case hybrid
}

enum BenchmarkThermalMode: String, Codable, Equatable, CaseIterable, Sendable {
    case cold
    case warm
}

enum BenchmarkExecutionMode: String, Codable, Equatable, CaseIterable, Sendable {
    case offlineReplay
    case live
}

struct BenchmarkConfiguration: Codable, Equatable, Sendable {
    let buildName: String
    let modelName: String
    let executionMode: BenchmarkExecutionMode
    let knowledgeMode: BenchmarkKnowledgeMode
    let inferenceMode: BenchmarkInferenceMode
    let thermalMode: BenchmarkThermalMode
    let strategyID: String?

    init(buildName: String, modelName: String, executionMode: BenchmarkExecutionMode = .offlineReplay,
         knowledgeMode: BenchmarkKnowledgeMode = .cleanSlate,
         inferenceMode: BenchmarkInferenceMode = .localOnly,
         thermalMode: BenchmarkThermalMode = .cold, strategyID: String? = nil) {
        self.buildName = buildName
        self.modelName = modelName
        self.executionMode = executionMode
        self.knowledgeMode = knowledgeMode
        self.inferenceMode = inferenceMode
        self.thermalMode = thermalMode
        self.strategyID = strategyID
    }
}

struct BenchmarkAttempt: Codable, Equatable, Sendable {
    let objectiveID: String
    let categoryKey: String
    let succeeded: Bool
    let durationSeconds: Double
    let errorMessage: String?
    let recoveryAttempted: Bool
    let recoverySucceeded: Bool
    let inferenceCalls: Int
    let cloudCalls: Int
    let actionCount: Int
    let wastedActions: Int
    let wrongTurns: Int
    let framesSeen: Int
    let notes: String

    init(objectiveID: String, categoryKey: String = "", succeeded: Bool, durationSeconds: Double,
         errorMessage: String? = nil, recoveryAttempted: Bool = false, recoverySucceeded: Bool = false,
         inferenceCalls: Int = 0, cloudCalls: Int = 0, actionCount: Int = 0,
         wastedActions: Int = 0, wrongTurns: Int = 0, framesSeen: Int = 0, notes: String = "") {
        self.objectiveID = objectiveID
        self.categoryKey = categoryKey
        self.succeeded = succeeded
        self.durationSeconds = max(0, durationSeconds)
        self.errorMessage = errorMessage
        self.recoveryAttempted = recoveryAttempted
        self.recoverySucceeded = recoverySucceeded
        self.inferenceCalls = max(0, inferenceCalls)
        self.cloudCalls = max(0, cloudCalls)
        self.actionCount = max(0, actionCount)
        self.wastedActions = max(0, wastedActions)
        self.wrongTurns = max(0, wrongTurns)
        self.framesSeen = max(0, framesSeen)
        self.notes = notes
    }
}

/// Injected replay or live runner. Tests use a fake runner with fixed outcomes.
protocol UniversalBenchmarkRunner {
    func run(objective: BenchmarkObjective, configuration: BenchmarkConfiguration) throws -> BenchmarkAttempt
}

// MARK: Generic live classification

enum BenchmarkObjectiveType: String, Codable, Equatable, CaseIterable, Sendable {
    case navigation
    case dataEntry
    case search
    case settings
    case communication
    case verification
    case mixed
    case unknown
}

enum BenchmarkComplexity: String, Codable, Equatable, CaseIterable, Sendable {
    case low
    case medium
    case high
}

enum BenchmarkFamiliarity: String, Codable, Equatable, CaseIterable, Sendable {
    case unseen
    case seenOnce
    case familiar
}

enum BenchmarkNavigation: String, Codable, Equatable, CaseIterable, Sendable {
    case none
    case shallow
    case deep
    case crossApp
}

enum UniversalBenchmarkWorkload: String, Codable, Equatable, CaseIterable, Sendable {
    case light
    case medium
    case heavy
}

struct BenchmarkClassification: Codable, Equatable, Sendable {
    let type: BenchmarkObjectiveType
    let complexity: BenchmarkComplexity
    let familiarity: BenchmarkFamiliarity
    let navigation: BenchmarkNavigation
    let workload: UniversalBenchmarkWorkload

    var categoryKey: String {
        [type.rawValue, complexity.rawValue, familiarity.rawValue,
         navigation.rawValue, workload.rawValue].joined(separator: "|")
    }
}

/// Generic, app-independent text rules. No target app names or app-specific knowledge are used.
enum BenchmarkClassifier {
    static func classify(_ objective: BenchmarkObjective, familiarity: BenchmarkFamiliarity = .unseen) -> BenchmarkClassification {
        let text = objective.objectiveText.lowercased()
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let type: BenchmarkObjectiveType
        if words.contains(where: { ["open", "go", "navigate", "back", "page", "tab"].contains($0) }) {
            type = .navigation
        } else if words.contains(where: { ["type", "enter", "fill", "write", "input"].contains($0) }) {
            type = .dataEntry
        } else if words.contains(where: { ["find", "search", "look", "query"].contains($0) }) {
            type = .search
        } else if words.contains(where: { ["set", "toggle", "enable", "disable", "change"].contains($0) }) {
            type = .settings
        } else if words.contains(where: { ["send", "message", "call", "reply", "share"].contains($0) }) {
            type = .communication
        } else if words.contains(where: { ["check", "verify", "confirm", "see"].contains($0) }) {
            type = .verification
        } else if objective.objectiveText.isEmpty {
            type = .unknown
        } else {
            type = .mixed
        }
        let wordCount = words.count
        let complexity: BenchmarkComplexity = wordCount > 18 ? .high : (wordCount > 6 ? .medium : .low)
        let navigation: BenchmarkNavigation
        if objective.frames.count >= 12 || wordCount > 24 {
            navigation = .deep
        } else if objective.frames.count >= 4 || wordCount > 10 {
            navigation = .shallow
        } else {
            navigation = .none
        }
        let workload: UniversalBenchmarkWorkload = objective.frames.count > 20 ? .heavy
            : (objective.frames.count > 6 ? .medium : .light)
        return BenchmarkClassification(type: type, complexity: complexity, familiarity: familiarity,
                                       navigation: navigation, workload: workload)
    }
}

// MARK: Metrics and reports

struct BenchmarkMetrics: Codable, Equatable, Sendable {
    let objectiveCount: Int
    let completed: Int
    let failed: Int
    let completionRate: Double
    let medianDurationSeconds: Double
    /// 90th percentile of run times; slow cases are shown without hiding them.
    let slowCaseDurationSeconds: Double
    let errorCount: Int
    let recoveryAttempts: Int
    let recoverySuccesses: Int
    let recoverySuccessRate: Double
    let totalInferenceCalls: Int
    let averageInferenceCalls: Double
    let totalCloudCalls: Int
    let averageCloudCalls: Double
    let averageActions: Double
    let averageWastedActions: Double
}

enum BenchmarkMath {
    static func median(_ values: [Double]) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 { return sorted[middle] }
        return (sorted[middle - 1] + sorted[middle]) / 2
    }

    static func percentile(_ values: [Double], fraction: Double) -> Double {
        let sorted = values.sorted()
        guard !sorted.isEmpty else { return 0 }
        let clamped = min(1, max(0, fraction))
        let index = Int((Double(sorted.count - 1) * clamped).rounded())
        return sorted[index]
    }
}

struct BenchmarkReport: Codable, Equatable, Sendable {
    let id: UUID
    let datasetID: String
    let datasetVersion: Int
    let targetApp: String
    let configuration: BenchmarkConfiguration
    let generatedAt: Date
    let metrics: BenchmarkMetrics
    let categoryMetrics: [String: BenchmarkMetrics]
    let attempts: [BenchmarkAttempt]
    let archiveSchemaVersion: Int

    init(id: UUID = UUID(), datasetID: String, datasetVersion: Int, targetApp: String,
         configuration: BenchmarkConfiguration, generatedAt: Date = Date(),
         metrics: BenchmarkMetrics, categoryMetrics: [String: BenchmarkMetrics],
         attempts: [BenchmarkAttempt], archiveSchemaVersion: Int = BenchmarkArchive.currentSchemaVersion) {
        self.id = id
        self.datasetID = datasetID
        self.datasetVersion = datasetVersion
        self.targetApp = targetApp
        self.configuration = configuration
        self.generatedAt = generatedAt
        self.metrics = metrics
        self.categoryMetrics = categoryMetrics
        self.attempts = attempts
        self.archiveSchemaVersion = archiveSchemaVersion
    }
}

enum BenchmarkMetricsCalculator {
    static func metrics(for attempts: [BenchmarkAttempt]) -> BenchmarkMetrics {
        let total = attempts.count
        let completed = attempts.filter { $0.succeeded }.count
        let durations = attempts.map { $0.durationSeconds }
        let errors = attempts.filter { !$0.succeeded }.count
        let recoveryAttempts = attempts.filter { $0.recoveryAttempted }.count
        let recoverySuccesses = attempts.filter { $0.recoveryAttempted && $0.recoverySucceeded }.count
        let inference = attempts.reduce(0) { $0 + $1.inferenceCalls }
        let cloud = attempts.reduce(0) { $0 + $1.cloudCalls }
        let actions = attempts.reduce(0) { $0 + $1.actionCount }
        let wasted = attempts.reduce(0) { $0 + $1.wastedActions }
        let divisor = Double(max(1, total))
        return BenchmarkMetrics(
            objectiveCount: total, completed: completed, failed: total - completed,
            completionRate: total > 0 ? Double(completed) / Double(total) : 0,
            medianDurationSeconds: BenchmarkMath.median(durations),
            slowCaseDurationSeconds: BenchmarkMath.percentile(durations, fraction: 0.9),
            errorCount: errors,
            recoveryAttempts: recoveryAttempts, recoverySuccesses: recoverySuccesses,
            recoverySuccessRate: recoveryAttempts > 0 ? Double(recoverySuccesses) / Double(recoveryAttempts) : 0,
            totalInferenceCalls: inference, averageInferenceCalls: Double(inference) / divisor,
            totalCloudCalls: cloud, averageCloudCalls: Double(cloud) / divisor,
            averageActions: Double(actions) / divisor, averageWastedActions: Double(wasted) / divisor)
    }
}

// MARK: Harness

struct BenchmarkHarnessRun {
    let dataset: BenchmarkReplayInput
    let configuration: BenchmarkConfiguration
    let runner: UniversalBenchmarkRunner
    let familiarity: (BenchmarkObjective) -> BenchmarkFamiliarity

    init(dataset: BenchmarkReplayInput, configuration: BenchmarkConfiguration, runner: UniversalBenchmarkRunner,
         familiarity: @escaping (BenchmarkObjective) -> BenchmarkFamiliarity = { _ in .unseen }) {
        self.dataset = dataset
        self.configuration = configuration
        self.runner = runner
        self.familiarity = familiarity
    }

    func execute() throws -> BenchmarkReport {
        var attempts: [BenchmarkAttempt] = []
        var categorized: [String: [BenchmarkAttempt]] = [:]
        for objective in dataset.objectives {
            let classification = BenchmarkClassifier.classify(objective, familiarity: familiarity(objective))
            var attempt = try runner.run(objective: objective, configuration: configuration)
            attempt = BenchmarkAttempt(objectiveID: attempt.objectiveID, categoryKey: classification.categoryKey,
                                       succeeded: attempt.succeeded &&
                                        (objective.maxDurationSeconds.map { attempt.durationSeconds <= $0 } ?? true),
                                       durationSeconds: attempt.durationSeconds,
                                       errorMessage: attempt.errorMessage,
                                       recoveryAttempted: attempt.recoveryAttempted,
                                       recoverySucceeded: attempt.recoverySucceeded,
                                       inferenceCalls: attempt.inferenceCalls, cloudCalls: attempt.cloudCalls,
                                       actionCount: attempt.actionCount, wastedActions: attempt.wastedActions,
                                       wrongTurns: attempt.wrongTurns, framesSeen: attempt.framesSeen,
                                       notes: attempt.notes)
            attempts.append(attempt)
            categorized[classification.categoryKey, default: []].append(attempt)
        }
        let allMetrics = BenchmarkMetricsCalculator.metrics(for: attempts)
        var categoryMetrics: [String: BenchmarkMetrics] = [:]
        for (key, list) in categorized {
            categoryMetrics[key] = BenchmarkMetricsCalculator.metrics(for: list)
        }
        return BenchmarkReport(datasetID: dataset.id, datasetVersion: dataset.version,
                               targetApp: dataset.targetApp, configuration: configuration,
                               metrics: allMetrics, categoryMetrics: categoryMetrics, attempts: attempts)
    }
}

// MARK: Comparisons

struct UniversalBenchmarkComparison: Equatable, Sendable {
    let name: String
    let leftConfiguration: BenchmarkConfiguration
    let rightConfiguration: BenchmarkConfiguration
    let leftMetrics: BenchmarkMetrics
    let rightMetrics: BenchmarkMetrics
    let completionRateDelta: Double
    let medianTimeDeltaSeconds: Double
    let slowCaseDeltaSeconds: Double
    let errorDelta: Int
    let recoveryRateDelta: Double
    let inferenceCallsDelta: Int
    let cloudCallsDelta: Int

    /// Positive means the right side is better on that metric.
    var rightCompletesMore: Bool { completionRateDelta > 0 }
    var rightIsFaster: Bool { medianTimeDeltaSeconds < 0 }
    var rightUsesFewerErrors: Bool { errorDelta < 0 }
}

enum LocalUniversalBenchmarkComparisons {
    static func compare(left: BenchmarkReport, right: BenchmarkReport, name: String) -> UniversalBenchmarkComparison {
        UniversalBenchmarkComparison(
            name: name, leftConfiguration: left.configuration, rightConfiguration: right.configuration,
            leftMetrics: left.metrics, rightMetrics: right.metrics,
            completionRateDelta: right.metrics.completionRate - left.metrics.completionRate,
            medianTimeDeltaSeconds: right.metrics.medianDurationSeconds - left.metrics.medianDurationSeconds,
            slowCaseDeltaSeconds: right.metrics.slowCaseDurationSeconds - left.metrics.slowCaseDurationSeconds,
            errorDelta: right.metrics.errorCount - left.metrics.errorCount,
            recoveryRateDelta: right.metrics.recoverySuccessRate - left.metrics.recoverySuccessRate,
            inferenceCallsDelta: right.metrics.totalInferenceCalls - left.metrics.totalInferenceCalls,
            cloudCallsDelta: right.metrics.totalCloudCalls - left.metrics.totalCloudCalls)
    }

    /// Finds standard comparison pairs in a report set: clean slate vs learned, local vs hybrid,
    /// model A vs B, and cold vs warm, holding the other configuration fields the same.
    static func standardComparisons(from reports: [BenchmarkReport]) -> [UniversalBenchmarkComparison] {
        var output: [UniversalBenchmarkComparison] = []
        var seen = Set<String>()
        for left in reports {
            for right in reports where left.id != right.id {
                let a = left.configuration
                let b = right.configuration
                let sameBuild = a.buildName == b.buildName
                let sameModel = a.modelName == b.modelName
                let sameKnowledge = a.knowledgeMode == b.knowledgeMode
                let sameInference = a.inferenceMode == b.inferenceMode
                let sameThermal = a.thermalMode == b.thermalMode
                var name: String? = nil
                if sameBuild && sameModel && sameInference && sameThermal && a.knowledgeMode != b.knowledgeMode {
                    name = "cleanSlate-vs-learned"
                } else if sameBuild && sameModel && sameKnowledge && sameThermal && a.inferenceMode != b.inferenceMode {
                    name = "local-vs-hybrid"
                } else if sameBuild && sameKnowledge && sameInference && sameThermal && !sameModel {
                    name = "modelA-vs-modelB:\(a.modelName)-vs-\(b.modelName)"
                } else if sameBuild && sameModel && sameKnowledge && sameInference && a.thermalMode != b.thermalMode {
                    name = "cold-vs-warm"
                }
                guard let name else { continue }
                let key = "\(name)|\(left.id.uuidString)|\(right.id.uuidString)"
                if seen.insert(key).inserted {
                    output.append(compare(left: left, right: right, name: name))
                }
            }
        }
        return output
    }
}

// MARK: Persistent archive across app upgrades

struct BenchmarkArchive: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    var schemaVersion: Int
    var datasets: [BenchmarkReplayInput]
    var reports: [BenchmarkReport]
    var updatedAt: Date

    init(schemaVersion: Int = BenchmarkArchive.currentSchemaVersion,
         datasets: [BenchmarkReplayInput] = [], reports: [BenchmarkReport] = [],
         updatedAt: Date = Date()) {
        self.schemaVersion = schemaVersion
        self.datasets = datasets
        self.reports = reports
        self.updatedAt = updatedAt
    }

    /// Version 0 is a bare dataset list; newer schemas are refused instead of silently changed.
    static func migrated(from data: Data, decoder: JSONDecoder = JSONDecoder()) throws -> BenchmarkArchive {
        if let archive = try? decoder.decode(BenchmarkArchive.self, from: data) {
            guard archive.schemaVersion <= currentSchemaVersion else {
                throw BenchmarkArchiveError.unsupportedSchema(archive.schemaVersion)
            }
            return archive
        }
        if let legacy = try? decoder.decode([BenchmarkReplayInput].self, from: data) {
            return BenchmarkArchive(schemaVersion: currentSchemaVersion, datasets: legacy, reports: [])
        }
        throw BenchmarkArchiveError.invalidArchive
    }
}

enum BenchmarkArchiveError: Error, Equatable {
    case unsupportedSchema(Int)
    case invalidArchive
    case fileIO(String)
}

/// Stores datasets and reports in one versioned JSON file so they survive app upgrades.
final class BenchmarkArchiveStore {
    let url: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(url: URL) {
        self.url = url
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    func load() throws -> BenchmarkArchive {
        guard FileManager.default.fileExists(atPath: url.path) else { return BenchmarkArchive() }
        do {
            let data = try Data(contentsOf: url)
            if data.isEmpty { return BenchmarkArchive() }
            return try BenchmarkArchive.migrated(from: data, decoder: decoder)
        } catch let error as BenchmarkArchiveError {
            throw error
        } catch {
            throw BenchmarkArchiveError.fileIO(String(describing: error))
        }
    }

    @discardableResult
    func save(_ archive: inout BenchmarkArchive) throws -> BenchmarkArchive {
        guard archive.schemaVersion <= BenchmarkArchive.currentSchemaVersion else {
            throw BenchmarkArchiveError.unsupportedSchema(archive.schemaVersion)
        }
        archive.updatedAt = Date()
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try encoder.encode(archive)
            try data.write(to: url, options: .atomic)
            return archive
        } catch {
            throw BenchmarkArchiveError.fileIO(String(describing: error))
        }
    }

    @discardableResult
    func saveDataset(_ dataset: BenchmarkReplayInput, archive: inout BenchmarkArchive) throws -> BenchmarkArchive {
        archive.datasets.removeAll { $0.id == dataset.id && $0.version == dataset.version }
        archive.datasets.append(dataset)
        return try save(&archive)
    }

    @discardableResult
    func appendReport(_ report: BenchmarkReport, archive: inout BenchmarkArchive) throws -> BenchmarkArchive {
        archive.reports.append(report)
        return try save(&archive)
    }
}
