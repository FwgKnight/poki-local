import XCTest
@testable import Poki

final class LocalLearningTests: XCTestCase {
    private func run(_ store: LocalStrategyLearningStore, strategyID: String, version: Int = 1,
                     outcome: AdaptiveTaskOutcome = .success, duration: Double = 10,
                     actions: Int = 4, wasted: Int = 1, wrongTurns: Int = 0,
                     recoveryAttempts: Int = 0, recoverySucceeded: Bool = false,
                     localCalls: Int = 2, cloudCalls: Int = 0,
                     inputTokens: Int = 100, outputTokens: Int = 20,
                     perception: Double = 0.5, skillLookup: Double = 0.1,
                     confidence: Double = 0.9) throws -> AdaptiveTaskRunRecord {
        let record = AdaptiveTaskRunRecord(
            objectiveKey: "generic.open-and-find", strategyID: strategyID, strategyVersion: version,
            outcome: outcome, durationSeconds: duration, actionCount: actions, wastedActions: wasted,
            wrongTurns: wrongTurns, recoveryAttempts: recoveryAttempts,
            recoverySucceeded: recoverySucceeded, localModelCalls: localCalls,
            cloudModelCalls: cloudCalls, inputTokens: inputTokens, outputTokens: outputTokens,
            perceptionSeconds: perception, skillLookupSeconds: skillLookup,
            resources: AdaptiveResourceUsage(batteryPercent: 80, thermalState: "nominal",
                                             memoryBytes: 1_000_000, networkBytes: 0),
            confidence: confidence, evidence: "fake run")
        return try store.recordRun(record)
    }

    func testRecordFinishedTaskCapturesEveryRequiredField() throws {
        let store = LocalStrategyLearningStore()
        try store.registerStrategy(id: "s1", objectiveKey: "generic.open-and-find", name: "Stable",
                                   planSummary: "Read screen, act, verify")
        let stats = try run(store, strategyID: "s1", outcome: .success, duration: 12.5,
                            actions: 6, wasted: 1, wrongTurns: 2, recoveryAttempts: 1,
                            recoverySucceeded: true, localCalls: 3, cloudCalls: 1,
                            inputTokens: 450, outputTokens: 75, perception: 1.2,
                            skillLookup: 0.3, confidence: 0.85)
        XCTAssertEqual(stats.attempts, 1)
        XCTAssertEqual(stats.successes, 1)
        XCTAssertEqual(stats.consecutiveSuccesses, 1)
        XCTAssertEqual(stats.totalDurationSeconds, 12.5)
        XCTAssertEqual(stats.totalActions, 6)
        XCTAssertEqual(stats.totalWastedActions, 1)
        XCTAssertEqual(stats.totalWrongTurns, 2)
        XCTAssertEqual(stats.totalRecoveryAttempts, 1)
        XCTAssertEqual(stats.totalRecoverySuccesses, 1)
        XCTAssertEqual(stats.totalLocalCalls, 3)
        XCTAssertEqual(stats.totalCloudCalls, 1)
        XCTAssertEqual(stats.totalInputTokens, 450)
        XCTAssertEqual(stats.totalOutputTokens, 75)
        XCTAssertEqual(stats.totalPerceptionSeconds, 1.2)
        XCTAssertEqual(stats.totalSkillLookupSeconds, 0.3)
        let saved = try XCTUnwrap(store.runs.first)
        XCTAssertEqual(saved.resources.batteryPercent, 80)
        XCTAssertEqual(saved.resources.memoryBytes, 1_000_000)
        XCTAssertEqual(saved.confidence, 0.85)
        XCTAssertEqual(saved.evidence, "fake run")
    }

    func testPromotionThresholdsNeedThreeAttemptsSuccessRateAndTwoInRow() throws {
        let store = LocalStrategyLearningStore()
        try store.registerStrategy(id: "s1", objectiveKey: "obj", name: "One", planSummary: "A")
        try run(store, strategyID: "s1")
        try run(store, strategyID: "s1")
        XCTAssertEqual(try store.promotionRefusal(strategyID: "s1", version: 1),
                       "needs 3 attempts, has 2")
        // Three attempts, only two successes: rate 0.667 is below 0.8.
        try store.registerStrategy(id: "s2", objectiveKey: "obj", name: "Two", planSummary: "B")
        try run(store, strategyID: "s2", outcome: .success)
        try run(store, strategyID: "s2", outcome: .success)
        try run(store, strategyID: "s2", outcome: .failure)
        let lowRate = try store.promotionRefusal(strategyID: "s2", version: 1)
        XCTAssertTrue(lowRate?.contains("below") == true)
        XCTAssertThrowsError(try store.promote(strategyID: "s2", version: 1))
        // Four attempts, three successes (0.75) still below 0.8.
        try run(store, strategyID: "s2", outcome: .success)
        XCTAssertNotNil(try store.promotionRefusal(strategyID: "s2", version: 1))
        // Five attempts, four successes (0.8) with two successes in a row passes.
        try run(store, strategyID: "s2", outcome: .success)
        XCTAssertNil(try store.promotionRefusal(strategyID: "s2", version: 1))
        let promoted = try store.promote(strategyID: "s2", version: 1)
        XCTAssertEqual(promoted.activeVersion, 1)
        // Three successes in a row also passes.
        try store.registerStrategy(id: "s3", objectiveKey: "obj", name: "Three", planSummary: "C")
        try run(store, strategyID: "s3")
        try run(store, strategyID: "s3")
        try run(store, strategyID: "s3")
        XCTAssertNil(try store.promotionRefusal(strategyID: "s3", version: 1))
        // A cancelled attempt breaks the consecutive success count.
        try store.registerStrategy(id: "s4", objectiveKey: "obj", name: "Four", planSummary: "D")
        try run(store, strategyID: "s4")
        try run(store, strategyID: "s4")
        try run(store, strategyID: "s4")
        try run(store, strategyID: "s4", outcome: .cancelled)
        XCTAssertEqual(try store.strategies["s4"]?.stats(for: 1).consecutiveSuccesses, 0)
        XCTAssertNotNil(try store.promotionRefusal(strategyID: "s4", version: 1))
    }

    func testFasterButLessReliableStrategyLosesComparison() throws {
        let store = LocalStrategyLearningStore()
        try store.registerStrategy(id: "reliable", objectiveKey: "obj", name: "Reliable", planSummary: "Slow but sure")
        try store.registerStrategy(id: "fast", objectiveKey: "obj", name: "Fast", planSummary: "Fast but flaky")
        for _ in 0..<3 {
            try run(store, strategyID: "reliable", duration: 10, localCalls: 2)
        }
        try run(store, strategyID: "fast", outcome: .success, duration: 2, localCalls: 0)
        try run(store, strategyID: "fast", outcome: .success, duration: 2, localCalls: 0)
        try run(store, strategyID: "fast", outcome: .failure, duration: 2, localCalls: 0)
        let ranked = store.rankedComparisons(objectiveKey: "obj")
        XCTAssertEqual(ranked.map { $0.strategyID }, ["reliable", "fast"])
        XCTAssertGreaterThan(ranked[0].successRate, ranked[1].successRate)
        XCTAssertLessThan(ranked[1].medianDurationSeconds, ranked[0].medianDurationSeconds,
                          "The faster strategy must be measurably faster")
        XCTAssertTrue(StrategyComparator.isBetter(ranked[0], than: ranked[1]))
        XCTAssertFalse(StrategyComparator.isBetter(ranked[1], than: ranked[0]))
        let reliable = try store.comparison(strategyID: "reliable", version: 1)
        let fast = try store.comparison(strategyID: "fast", version: 1)
        XCTAssertEqual(reliable.successRate, 1)
        XCTAssertEqual(fast.successRate, 2.0 / 3.0, accuracy: 0.0001)
        XCTAssertEqual(reliable.medianDurationSeconds, 10)
        XCTAssertEqual(fast.medianDurationSeconds, 2)
        XCTAssertEqual(reliable.localModelCalls, 6)
        XCTAssertLessThan(fast.estimatedCostUnits, reliable.estimatedCostUnits)
    }

    func testVersioningPromotionKeepsReliableAlternativeAndRollback() throws {
        let store = LocalStrategyLearningStore()
        try store.registerStrategy(id: "s1", objectiveKey: "obj", name: "Adaptive",
                                   version: 1, planSummary: "First plan", riskScore: 0.4)
        for _ in 0..<3 { try run(store, strategyID: "s1", version: 1, duration: 12) }
        let v2 = try store.addVersion(strategyID: "s1", planSummary: "Second plan", riskScore: 0.2)
        XCTAssertEqual(v2.version, 2)
        XCTAssertEqual(store.strategies["s1"]?.activeVersion, 1, "A new version waits for promotion")
        // Promotion before thresholds fails.
        XCTAssertThrowsError(try store.promote(strategyID: "s1", version: 2))
        for _ in 0..<3 { try run(store, strategyID: "s1", version: 2, duration: 6) }
        let promoted = try store.promote(strategyID: "s1", version: 2)
        XCTAssertEqual(promoted.activeVersion, 2)
        XCTAssertEqual(promoted.backupVersion, 1, "Previous reliable version is kept")
        let alternative = try store.reliableAlternative(strategyID: "s1", excludingVersion: 2)
        XCTAssertEqual(alternative?.version, 1)
        XCTAssertEqual(alternative?.successRate, 1)
        let rolledBack = try store.rollback(strategyID: "s1")
        XCTAssertEqual(rolledBack.activeVersion, 1)
        XCTAssertEqual(rolledBack.backupVersion, 2)
        XCTAssertEqual(rolledBack.version(2)?.planSummary, "Second plan")
    }
}
