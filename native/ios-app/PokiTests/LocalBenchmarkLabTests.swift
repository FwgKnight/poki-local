import XCTest
@testable import Poki

final class LocalBenchmarkLabTests: XCTestCase {
    private let fixedSample = BenchmarkSample(
        loadTimeSeconds: 0, promptTokens: 30, prefillSeconds: 1.0, firstTokenSeconds: 0.8,
        generatedTokens: 20, generationSeconds: 2.0, peakMemoryBytes: 1_700_000_000,
        headroomBytes: 400_000_000, failed: false)

    private func backend(sample: BenchmarkSample? = nil, loadSeconds: Double = 1.5,
                         failIterations: Set<Int> = []) -> FixedBenchmarkBackend {
        FixedBenchmarkBackend(loadSeconds: loadSeconds, sample: sample ?? fixedSample, failIterations: failIterations)
    }

    private func record(profile: LocalBenchmarkProfile = .quick, modelID: String = "qwen3-1.7b",
                        sample: BenchmarkSample? = nil, id: String = "run-1") throws -> BenchmarkRecord {
        try BenchmarkRunner.run(profile: profile, modelID: modelID, revision: "rev-1",
                                backend: backend(sample: sample), now: Date(timeIntervalSince1970: 1_800_000_000), id: id)
    }

    func testAllProfilesHaveDistinctDeterministicWorkloads() {
        XCTAssertEqual(LocalBenchmarkProfile.allCases.count, 7)
        XCTAssertEqual(Set(LocalBenchmarkProfile.allCases.map(\.workload.digest)).count, 7)
        for profile in LocalBenchmarkProfile.allCases {
            XCTAssertEqual(profile.workload.profile, profile)
            XCTAssertEqual(profile.workload.digest, profile.workload.digest)
            XCTAssertGreaterThan(profile.workload.promptCount, 0)
            XCTAssertGreaterThan(profile.workload.maxTokens, 0)
        }
        XCTAssertLessThan(LocalBenchmarkProfile.quick.workload.promptCount, LocalBenchmarkProfile.extended.workload.promptCount)
        XCTAssertLessThan(LocalBenchmarkProfile.standard.workload.promptCount, LocalBenchmarkProfile.sustained.workload.promptCount)
    }

    func testFixedBackendProducesExactCheckableNumbers() throws {
        let result = try BenchmarkRunner.run(profile: .quick, modelID: "qwen3-1.7b", revision: "rev-1",
                                             backend: backend(), appVersion: "0.5.0", deviceClass: "iPhone17,2",
                                             now: Date(timeIntervalSince1970: 1_800_000_000), id: "fixed-1")
        XCTAssertEqual(result.schemaVersion, 1)
        XCTAssertEqual(result.id, "fixed-1")
        XCTAssertEqual(result.modelID, "qwen3-1.7b")
        XCTAssertEqual(result.revision, "rev-1")
        XCTAssertEqual(result.backend, "fixed-backend")
        XCTAssertEqual(result.profile, .quick)
        XCTAssertEqual(result.workloadDigest, LocalBenchmarkProfile.quick.workload.digest)
        XCTAssertEqual(result.requests, 1)
        XCTAssertEqual(result.failures, 0)
        XCTAssertEqual(try XCTUnwrap(result.loadTimeSeconds), 1.5, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(result.prefillTokensPerSecond), 30.0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(result.timeToFirstTokenSeconds), 0.8, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(result.generationTokensPerSecond), 10.0, accuracy: 1e-12)
        XCTAssertEqual(result.generatedTokens, 20)
        XCTAssertEqual(result.peakMemoryBytes, 1_700_000_000)
        XCTAssertEqual(result.headroomBytes, 400_000_000)
        XCTAssertEqual(result.failureRate, 0.0, accuracy: 1e-12)
        XCTAssertEqual(result.outcome, "completed")
        XCTAssertEqual(result.capturedAt, "2027-01-15T08:00:00Z")
        XCTAssertNoThrow(try result.validate())
    }

    func testFailuresAreCountedInFailureRateAndOutcome() throws {
        let result = try BenchmarkRunner.run(profile: .standard, modelID: "qwen3-1.7b", revision: "rev-1",
                                             backend: backend(failIterations: [1]), id: "partial-1")
        XCTAssertEqual(result.requests, 3)
        XCTAssertEqual(result.failures, 1)
        XCTAssertEqual(result.failureRate, 1.0 / 3.0, accuracy: 1e-12)
        XCTAssertEqual(result.outcome, "partial")
        // Two successful requests: 60 prompt tokens in 2 s, 40 generated tokens in 4 s.
        XCTAssertEqual(try XCTUnwrap(result.prefillTokensPerSecond), 30.0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(result.generationTokensPerSecond), 10.0, accuracy: 1e-12)
        XCTAssertEqual(result.generatedTokens, 40)

        let allFailed = try BenchmarkRunner.run(profile: .standard, modelID: "qwen3-1.7b", revision: "rev-1",
                                                backend: backend(failIterations: [0, 1, 2]), id: "failed-1")
        XCTAssertEqual(allFailed.failures, 3)
        XCTAssertEqual(allFailed.failureRate, 1.0, accuracy: 1e-12)
        XCTAssertEqual(allFailed.outcome, "failed")
        XCTAssertEqual(allFailed.generatedTokens, 0)
        XCTAssertNil(allFailed.prefillTokensPerSecond)
        XCTAssertNil(allFailed.generationTokensPerSecond)
        XCTAssertNil(allFailed.timeToFirstTokenSeconds)
    }

    func testBackendLoadAndUnloadAreCalledOncePerRun() throws {
        let fake = backend()
        _ = try BenchmarkRunner.run(profile: .standard, modelID: "qwen3-1.7b", revision: "rev-1",
                                    backend: fake, id: "calls-1")
        XCTAssertEqual(fake.loadCalls, 1)
        XCTAssertEqual(fake.unloadCalls, 1)
        XCTAssertEqual(fake.runCalls, 3)
    }

    func testRecordValidationRejectsImpossibleValues() throws {
        let good = try record()
        var bad = good
        bad = BenchmarkRecord(schemaVersion: 1, id: "bad", capturedAt: good.capturedAt, modelID: good.modelID,
                              revision: good.revision, backend: good.backend, profile: good.profile,
                              workloadDigest: good.workloadDigest, requests: 1, failures: 0,
                              loadTimeSeconds: -1, prefillTokensPerSecond: good.prefillTokensPerSecond,
                              timeToFirstTokenSeconds: good.timeToFirstTokenSeconds,
                              generationTokensPerSecond: good.generationTokensPerSecond,
                              generatedTokens: good.generatedTokens, peakMemoryBytes: good.peakMemoryBytes,
                              headroomBytes: good.headroomBytes, failureRate: 0, outcome: good.outcome,
                              appVersion: good.appVersion, deviceClass: good.deviceClass)
        XCTAssertThrowsError(try bad.validate()) { error in
            XCTAssertEqual(error as? BenchmarkRecordError, .negative("loadTimeSeconds"))
        }
        let zeroRequests = BenchmarkRecord(schemaVersion: 1, id: "z", capturedAt: good.capturedAt,
                                           modelID: good.modelID, revision: good.revision, backend: good.backend,
                                           profile: .quick, workloadDigest: good.workloadDigest, requests: 0,
                                           failures: 0, loadTimeSeconds: 1, prefillTokensPerSecond: nil,
                                           timeToFirstTokenSeconds: nil, generationTokensPerSecond: nil,
                                           generatedTokens: 0, peakMemoryBytes: 0, headroomBytes: 0,
                                           failureRate: 0, outcome: "completed", appVersion: "0.5.0",
                                           deviceClass: "unknown")
        XCTAssertThrowsError(try zeroRequests.validate()) { error in
            XCTAssertEqual(error as? BenchmarkRecordError, .nonPositive("requests"))
        }
        let wrongRate = BenchmarkRecord(schemaVersion: 1, id: "r", capturedAt: good.capturedAt,
                                        modelID: good.modelID, revision: good.revision, backend: good.backend,
                                        profile: .quick, workloadDigest: good.workloadDigest, requests: 4,
                                        failures: 1, loadTimeSeconds: 1, prefillTokensPerSecond: nil,
                                        timeToFirstTokenSeconds: nil, generationTokensPerSecond: nil,
                                        generatedTokens: 0, peakMemoryBytes: 0, headroomBytes: 0,
                                        failureRate: 0.5, outcome: "partial", appVersion: "0.5.0",
                                        deviceClass: "unknown")
        XCTAssertThrowsError(try wrongRate.validate())
        let future = BenchmarkRecord(schemaVersion: 2, id: "f", capturedAt: good.capturedAt,
                                     modelID: good.modelID, revision: good.revision, backend: good.backend,
                                     profile: .quick, workloadDigest: good.workloadDigest, requests: 1,
                                     failures: 0, loadTimeSeconds: 1, prefillTokensPerSecond: nil,
                                     timeToFirstTokenSeconds: nil, generationTokensPerSecond: nil,
                                     generatedTokens: 0, peakMemoryBytes: 0, headroomBytes: 0,
                                     failureRate: 0, outcome: "completed", appVersion: "0.5.0",
                                     deviceClass: "unknown")
        XCTAssertThrowsError(try future.validate()) { error in
            XCTAssertEqual(error as? BenchmarkRecordError, .unsupportedSchemaVersion(2))
        }
    }

    func testHistoryVersioningLimitJSONAndCSV() throws {
        var history = BenchmarkHistory(limit: 2)
        XCTAssertEqual(history.schemaVersion, 1)
        try history.append(try record(id: "one"))
        try history.append(try record(id: "two"))
        try history.append(try record(id: "three"))
        XCTAssertEqual(history.records.map(\.id), ["two", "three"], "History keeps the newest records up to the limit")

        let data = try history.jsonData()
        let loaded = try BenchmarkHistory.load(from: data)
        XCTAssertEqual(loaded, history)
        XCTAssertEqual(loaded.schemaVersion, 1)

        let csv = history.csv()
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], BenchmarkHistory.csvHeader)
        XCTAssertTrue(lines[0].contains("workloadDigest"))
        XCTAssertTrue(lines[0].contains("timeToFirstTokenSeconds"))
        XCTAssertTrue(lines[0].contains("failureRate"))
        let columns = lines[1].split(separator: ",", omittingEmptySubsequences: false)
        XCTAssertEqual(columns.count, 21)
        XCTAssertEqual(columns[1], "two")
        XCTAssertEqual(String(columns[7]), LocalBenchmarkProfile.quick.workload.digest)

        // CSV quoting for fields with commas and quotes.
        XCTAssertEqual(BenchmarkHistory.csvField("a,b"), "\"a,b\"")
        XCTAssertEqual(BenchmarkHistory.csvField("a\"b"), "\"a\"\"b\"")
        XCTAssertEqual(BenchmarkHistory.csvField("plain"), "plain")
        XCTAssertEqual(BenchmarkHistory.number(nil), "")
        XCTAssertEqual(BenchmarkHistory.number(1.5), "1.500000")

        // A newer history schema is refused, not silently read.
        let futureHistory = Data(#"{"schemaVersion":2,"records":[],"limit":100}"#.utf8)
        XCTAssertThrowsError(try BenchmarkHistory.load(from: futureHistory)) { error in
            XCTAssertEqual(error as? BenchmarkRecordError, .unsupportedSchemaVersion(2))
        }
        XCTAssertEqual(history.filtered(profile: .quick).count, 2)
        XCTAssertEqual(history.filtered(profile: .coding).count, 0)
    }

    func testComparisonGuardRefusesDifferentWorkloads() throws {
        let base = try record(id: "base")
        let fasterSample = BenchmarkSample(loadTimeSeconds: 0, promptTokens: 30, prefillSeconds: 1.0,
                                           firstTokenSeconds: 0.6, generatedTokens: 25, generationSeconds: 2.0,
                                           peakMemoryBytes: 1_500_000_000, headroomBytes: 500_000_000, failed: false)
        let candidate = try record(sample: fasterSample, id: "candidate")
        let comparison = try BenchmarkComparisonGuard.compare(base, candidate)
        XCTAssertEqual(comparison.baseID, "base")
        XCTAssertEqual(comparison.candidateID, "candidate")
        XCTAssertEqual(comparison.workloadDigest, LocalBenchmarkProfile.quick.workload.digest)

        let generation = try XCTUnwrap(comparison.delta("generationTokensPerSecond"))
        XCTAssertEqual(try XCTUnwrap(generation.base), 10.0, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(generation.candidate), 12.5, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(generation.delta), 2.5, accuracy: 1e-12)
        XCTAssertEqual(try XCTUnwrap(generation.percentChange), 25.0, accuracy: 1e-12)
        let load = try XCTUnwrap(comparison.delta("loadTimeSeconds"))
        XCTAssertEqual(try XCTUnwrap(load.delta), 0.0, accuracy: 1e-12)
        let ttft = try XCTUnwrap(comparison.delta("timeToFirstTokenSeconds"))
        XCTAssertEqual(try XCTUnwrap(ttft.delta), -0.2, accuracy: 1e-12)
        let memory = try XCTUnwrap(comparison.delta("peakMemoryBytes"))
        XCTAssertEqual(try XCTUnwrap(memory.delta), -200_000_000, accuracy: 1e-6)

        // Different profiles (different workloads) are refused outright.
        let otherWorkload = try record(profile: .standard, id: "other")
        XCTAssertThrowsError(try BenchmarkComparisonGuard.compare(base, otherWorkload)) { error in
            XCTAssertEqual(error as? BenchmarkRecordError, .incompatibleWorkload(
                expected: LocalBenchmarkProfile.quick.workload.digest,
                got: LocalBenchmarkProfile.standard.workload.digest))
        }
        // Different models on the same workload may be compared.
        let otherModel = try record(modelID: "qwen35-2b", id: "other-model")
        XCTAssertNoThrow(try BenchmarkComparisonGuard.compare(base, otherModel))
        // Missing metrics on one side produce nil deltas, not zeros.
        let allFailed = try BenchmarkRunner.run(profile: .quick, modelID: "qwen3-1.7b", revision: "rev-1",
                                                backend: backend(failIterations: [0]), id: "no-metrics")
        let emptyComparison = try BenchmarkComparisonGuard.compare(base, allFailed)
        let prefill = try XCTUnwrap(emptyComparison.delta("prefillTokensPerSecond"))
        XCTAssertNotNil(prefill.base)
        XCTAssertNil(prefill.candidate)
        XCTAssertNil(prefill.delta)
        XCTAssertNil(prefill.percentChange)
    }
}
