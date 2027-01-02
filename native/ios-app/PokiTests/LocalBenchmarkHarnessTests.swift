import Foundation
import XCTest
@testable import Poki

final class LocalBenchmarkHarnessTests: XCTestCase {
    private final class FakeUniversalBenchmarkRunner: UniversalBenchmarkRunner {
        let outcomes: [String: BenchmarkAttempt]
        private(set) var calls: [(objectiveID: String, configuration: BenchmarkConfiguration)] = []

        init(outcomes: [String: BenchmarkAttempt]) {
            self.outcomes = outcomes
        }

        func run(objective: BenchmarkObjective, configuration: BenchmarkConfiguration) throws -> BenchmarkAttempt {
            calls.append((objective.id, configuration))
            if let attempt = outcomes[objective.id] {
                return BenchmarkAttempt(objectiveID: objective.id, succeeded: attempt.succeeded,
                                        durationSeconds: attempt.durationSeconds,
                                        errorMessage: attempt.errorMessage,
                                        recoveryAttempted: attempt.recoveryAttempted,
                                        recoverySucceeded: attempt.recoverySucceeded,
                                        inferenceCalls: attempt.inferenceCalls,
                                        cloudCalls: attempt.cloudCalls, actionCount: attempt.actionCount,
                                        wastedActions: attempt.wastedActions, wrongTurns: attempt.wrongTurns,
                                        framesSeen: attempt.framesSeen, notes: attempt.notes)
            }
            return BenchmarkAttempt(objectiveID: objective.id, succeeded: false, durationSeconds: 0,
                                    errorMessage: "no fake outcome")
        }
    }

    private func makeDataset() -> BenchmarkReplayInput {
        let frames = (0..<8).map { BenchmarkFrame(timestampSeconds: Double($0), screenID: "f\($0)") }
        return BenchmarkReplayInput(
            id: "generic-dataset", version: 1, targetApp: "com.example.generic",
            objectives: [
                BenchmarkObjective(id: "o1", targetApp: "com.example.generic",
                                   objectiveText: "Open the page", frames: Array(frames.prefix(2)),
                                   maxDurationSeconds: 20),
                BenchmarkObjective(id: "o2", targetApp: "com.example.generic",
                                   objectiveText: "Search and find the item with a longer generic instruction text here",
                                   frames: frames, expectedOutcome: "item visible"),
                BenchmarkObjective(id: "o3", targetApp: "com.example.generic",
                                   objectiveText: "Type the name and verify it", frames: Array(frames.prefix(5))),
                BenchmarkObjective(id: "o4", targetApp: "com.example.generic",
                                   objectiveText: "Set the option", frames: Array(frames.prefix(1))),
            ])
    }

    func testGenericClassificationUsesNoAppKnowledge() {
        let nav = BenchmarkObjective(id: "n", targetApp: "any", objectiveText: "Open the page",
                                     frames: [BenchmarkFrame(timestampSeconds: 1)])
        let navClass = BenchmarkClassifier.classify(nav, familiarity: .seenOnce)
        XCTAssertEqual(navClass.type, .navigation)
        XCTAssertEqual(navClass.familiarity, .seenOnce)
        XCTAssertEqual(navClass.complexity, .low)
        XCTAssertEqual(navClass.workload, .light)

        let entry = BenchmarkObjective(id: "e", targetApp: "any",
                                       objectiveText: "Type the first field and fill the second field on this screen now",
                                       frames: Array(repeating: BenchmarkFrame(timestampSeconds: 1), count: 7))
        let entryClass = BenchmarkClassifier.classify(entry, familiarity: .familiar)
        XCTAssertEqual(entryClass.type, .dataEntry)
        XCTAssertEqual(entryClass.complexity, .medium)
        XCTAssertEqual(entryClass.navigation, .shallow)
        XCTAssertEqual(entryClass.workload, .medium)
        XCTAssertTrue(entryClass.categoryKey.contains("dataEntry|medium|familiar|shallow|medium"))
        XCTAssertEqual(BenchmarkClassifier.classify(BenchmarkObjective(id: "blank", targetApp: "any", objectiveText: "")).type, .unknown)
    }

    func testOfflineReplayReportsAllMetricsAndCategoryBreakdown() throws {
        let runner = FakeUniversalBenchmarkRunner(outcomes: [
            "o1": BenchmarkAttempt(objectiveID: "o1", succeeded: true, durationSeconds: 2,
                                   inferenceCalls: 1, cloudCalls: 0, actionCount: 2, framesSeen: 2),
            "o2": BenchmarkAttempt(objectiveID: "o2", succeeded: true, durationSeconds: 10,
                                   recoveryAttempted: true, recoverySucceeded: false,
                                   inferenceCalls: 4, cloudCalls: 1, actionCount: 5, wastedActions: 2,
                                   framesSeen: 8),
            "o3": BenchmarkAttempt(objectiveID: "o3", succeeded: false, durationSeconds: 6,
                                   errorMessage: "screen mismatch", recoveryAttempted: true,
                                   recoverySucceeded: true, inferenceCalls: 3, cloudCalls: 2,
                                   actionCount: 4, wastedActions: 1, wrongTurns: 2, framesSeen: 5),
            "o4": BenchmarkAttempt(objectiveID: "o4", succeeded: true, durationSeconds: 4,
                                   inferenceCalls: 2, cloudCalls: 0, actionCount: 1, framesSeen: 1),
        ])
        let config = BenchmarkConfiguration(buildName: "build-a", modelName: "model-a",
                                            executionMode: .offlineReplay, knowledgeMode: .cleanSlate,
                                            inferenceMode: .localOnly, thermalMode: .cold)
        let report = try BenchmarkHarnessRun(dataset: makeDataset(), configuration: config, runner: runner).execute()
        XCTAssertEqual(report.attempts.count, 4)
        XCTAssertEqual(runner.calls.count, 4)
        XCTAssertEqual(report.configuration, config)
        XCTAssertEqual(report.datasetVersion, 1)
        let metrics = report.metrics
        XCTAssertEqual(metrics.objectiveCount, 4)
        XCTAssertEqual(metrics.completed, 3)
        XCTAssertEqual(metrics.failed, 1)
        XCTAssertEqual(metrics.completionRate, 0.75, accuracy: 0.0001)
        XCTAssertEqual(metrics.medianDurationSeconds, 5, accuracy: 0.0001)
        XCTAssertEqual(metrics.slowCaseDurationSeconds, 10, accuracy: 0.0001)
        XCTAssertEqual(metrics.errorCount, 1)
        XCTAssertEqual(metrics.recoveryAttempts, 2)
        XCTAssertEqual(metrics.recoverySuccesses, 1)
        XCTAssertEqual(metrics.recoverySuccessRate, 0.5, accuracy: 0.0001)
        XCTAssertEqual(metrics.totalInferenceCalls, 10)
        XCTAssertEqual(metrics.averageInferenceCalls, 2.5, accuracy: 0.0001)
        XCTAssertEqual(metrics.totalCloudCalls, 3)
        XCTAssertEqual(metrics.averageCloudCalls, 0.75, accuracy: 0.0001)
        XCTAssertEqual(report.categoryMetrics.values.reduce(0) { $0 + $1.objectiveCount }, 4)
        XCTAssertTrue(report.categoryMetrics.keys.allSatisfy { $0.contains("|") })
    }

    func testReplaySameInputComparesTwoBuildsOrModels() throws {
        let dataset = makeDataset()
        let runnerA = FakeUniversalBenchmarkRunner(outcomes: [
            "o1": BenchmarkAttempt(objectiveID: "o1", succeeded: true, durationSeconds: 3, inferenceCalls: 1),
            "o2": BenchmarkAttempt(objectiveID: "o2", succeeded: true, durationSeconds: 8, inferenceCalls: 2),
        ])
        let runnerB = FakeUniversalBenchmarkRunner(outcomes: [
            "o1": BenchmarkAttempt(objectiveID: "o1", succeeded: true, durationSeconds: 2, inferenceCalls: 1),
            "o2": BenchmarkAttempt(objectiveID: "o2", succeeded: true, durationSeconds: 4, inferenceCalls: 2),
        ])
        let buildA = BenchmarkConfiguration(buildName: "build-a", modelName: "model-a")
        let buildB = BenchmarkConfiguration(buildName: "build-b", modelName: "model-a")
        let reportA = try BenchmarkHarnessRun(dataset: dataset, configuration: buildA, runner: runnerA).execute()
        let reportB = try BenchmarkHarnessRun(dataset: dataset, configuration: buildB, runner: runnerB).execute()
        XCTAssertEqual(runnerA.calls.count, dataset.objectives.count)
        XCTAssertEqual(runnerB.calls.count, dataset.objectives.count)
        XCTAssertEqual(reportA.attempts.map { $0.objectiveID }, reportB.attempts.map { $0.objectiveID },
                       "Offline replay must feed the same objectives in the same order")
        let comparison = LocalUniversalBenchmarkComparisons.compare(left: reportA, right: reportB, name: "build-a-vs-build-b")
        XCTAssertLessThan(comparison.medianTimeDeltaSeconds, 0)
        XCTAssertTrue(comparison.rightIsFaster)
        XCTAssertEqual(comparison.inferenceCallsDelta, reportB.metrics.totalInferenceCalls - reportA.metrics.totalInferenceCalls)
        XCTAssertEqual(comparison.cloudCallsDelta, reportB.metrics.totalCloudCalls - reportA.metrics.totalCloudCalls)
    }

    func testStandardComparisonsCoverCleanLearnedLocalHybridModelsColdWarm() {
        let metrics = BenchmarkMetrics(
            objectiveCount: 4, completed: 3, failed: 1, completionRate: 0.75,
            medianDurationSeconds: 5, slowCaseDurationSeconds: 9, errorCount: 1,
            recoveryAttempts: 1, recoverySuccesses: 1, recoverySuccessRate: 1,
            totalInferenceCalls: 8, averageInferenceCalls: 2, totalCloudCalls: 1,
            averageCloudCalls: 0.25, averageActions: 3, averageWastedActions: 0.5)
        func report(_ config: BenchmarkConfiguration) -> BenchmarkReport {
            BenchmarkReport(datasetID: "d", datasetVersion: 1, targetApp: "any",
                            configuration: config, metrics: metrics, categoryMetrics: [:], attempts: [])
        }
        let base = BenchmarkConfiguration(buildName: "b", modelName: "model-a", knowledgeMode: .cleanSlate,
                                          inferenceMode: .localOnly, thermalMode: .cold)
        let learned = BenchmarkConfiguration(buildName: "b", modelName: "model-a", knowledgeMode: .learned,
                                              inferenceMode: .localOnly, thermalMode: .cold)
        let hybrid = BenchmarkConfiguration(buildName: "b", modelName: "model-a", knowledgeMode: .cleanSlate,
                                             inferenceMode: .hybrid, thermalMode: .cold)
        let modelB = BenchmarkConfiguration(buildName: "b", modelName: "model-b", knowledgeMode: .cleanSlate,
                                            inferenceMode: .localOnly, thermalMode: .cold)
        let warm = BenchmarkConfiguration(buildName: "b", modelName: "model-a", knowledgeMode: .cleanSlate,
                                          inferenceMode: .localOnly, thermalMode: .warm)
        let names = LocalUniversalBenchmarkComparisons.standardComparisons(
            from: [report(base), report(learned), report(hybrid), report(modelB), report(warm)]
        ).map { $0.name }
        XCTAssertTrue(names.contains("cleanSlate-vs-learned"))
        XCTAssertTrue(names.contains("local-vs-hybrid"))
        XCTAssertTrue(names.contains("modelA-vs-modelB:model-a-vs-model-b"))
        XCTAssertTrue(names.contains("cold-vs-warm"))
        XCTAssertEqual(LocalUniversalBenchmarkComparisons.compare(left: report(base), right: report(learned),
                                                         name: "cleanSlate-vs-learned").completionRateDelta, 0)
    }

    func testMaxDurationTurnsSlowSuccessIntoFailure() throws {
        let dataset = BenchmarkReplayInput(id: "d", targetApp: "any", objectives: [
            BenchmarkObjective(id: "slow", targetApp: "any", objectiveText: "Open the page",
                               frames: [], maxDurationSeconds: 5),
        ])
        let runner = FakeUniversalBenchmarkRunner(outcomes: [
            "slow": BenchmarkAttempt(objectiveID: "slow", succeeded: true, durationSeconds: 8),
        ])
        let report = try BenchmarkHarnessRun(
            dataset: dataset, configuration: BenchmarkConfiguration(buildName: "b", modelName: "m"),
            runner: runner).execute()
        XCTAssertEqual(report.metrics.completed, 0)
        XCTAssertEqual(report.metrics.failed, 1)
        XCTAssertEqual(report.metrics.completionRate, 0)
        XCTAssertEqual(report.attempts.first?.succeeded, false)
    }

    func testArchivePersistsDatasetsAndResultsAcrossReloadAndRefusesFutureSchema() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("poki-benchmark-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let store = BenchmarkArchiveStore(url: url)
        let dataset = makeDataset()
        let runner = FakeUniversalBenchmarkRunner(outcomes: [
            "o1": BenchmarkAttempt(objectiveID: "o1", succeeded: true, durationSeconds: 2),
        ])
        let report = try BenchmarkHarnessRun(
            dataset: dataset, configuration: BenchmarkConfiguration(buildName: "b", modelName: "m"),
            runner: runner).execute()
        var archive = try store.load()
        archive = try store.saveDataset(dataset, archive: &archive)
        archive = try store.appendReport(report, archive: &archive)
        let reloaded = try BenchmarkArchiveStore(url: url).load()
        XCTAssertEqual(reloaded.schemaVersion, BenchmarkArchive.currentSchemaVersion)
        XCTAssertEqual(reloaded.datasets, [dataset])
        XCTAssertEqual(reloaded.reports, [report])

        let future = BenchmarkArchive(schemaVersion: BenchmarkArchive.currentSchemaVersion + 1,
                                      datasets: [], reports: [])
        let data = try JSONEncoder().encode(future)
        XCTAssertThrowsError(try BenchmarkArchive.migrated(from: data)) { error in
            XCTAssertEqual(error as? BenchmarkArchiveError,
                           .unsupportedSchema(BenchmarkArchive.currentSchemaVersion + 1))
        }
        let legacy = try JSONEncoder().encode([dataset])
        let migrated = try BenchmarkArchive.migrated(from: legacy)
        XCTAssertEqual(migrated.datasets, [dataset])
        XCTAssertTrue(migrated.reports.isEmpty)
    }

    func testFlagsDefaultOff() {
        let suite = UserDefaults(suiteName: "LocalBenchmarkHarnessTests-\(UUID().uuidString)")!
        defer { suite.removePersistentDomain(forName: suite.description) }
        XCTAssertFalse(LocalLearningFlags.enabled(in: suite))
        XCTAssertFalse(LocalBenchmarkFlags.enabled(in: suite))
        suite.set(true, forKey: LocalLearningFlags.enabledKey)
        suite.set(true, forKey: LocalBenchmarkFlags.enabledKey)
        XCTAssertTrue(LocalLearningFlags.enabled(in: suite))
        XCTAssertTrue(LocalBenchmarkFlags.enabled(in: suite))
    }
}
