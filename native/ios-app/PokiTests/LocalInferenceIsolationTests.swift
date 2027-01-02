import XCTest
@testable import Poki

/// Pure-logic tests for the context profiles, pressure guard, model config check,
/// error taxonomy and diagnostic exports. Runtime inference stages need a real iPhone.
final class LocalInferenceIsolationTests: XCTestCase {
    func testContextProfilesAreOrderedAndReserveOutput() {
        let profiles = LocalContextProfile.allCases
        XCTAssertEqual(profiles.map(\.inputTokenLimit), [512, 1_024, 2_048, 4_096])
        for profile in profiles {
            XCTAssertLessThan(profile.reservedOutputTokens, profile.inputTokenLimit)
        }
        XCTAssertEqual(LocalInferencePolicy.maximumInputTokens, LocalContextProfile.extended.inputTokenLimit)
    }

    func testRecommendedProfileRefusesUnsafeMemoryAndDowngrades() {
        let MiB: UInt64 = 1_048_576
        let weights: Int64 = 1_700 * Int64(MiB)
        // Not enough headroom even to load.
        XCTAssertNil(LocalInferencePolicy.recommendedProfile(headroom: 700 * MiB, weightBytes: weights, alreadyLoaded: false))
        // A cold load needs weights + 768 MiB, so the smallest cold choice is balanced.
        let coldMinimum = UInt64(weights) + LocalInferencePolicy.loadReserve
        XCTAssertEqual(LocalInferencePolicy.recommendedProfile(headroom: coldMinimum, weightBytes: weights, alreadyLoaded: false), .balanced)
        // Already loaded: smaller profiles are reachable when headroom is tight.
        XCTAssertEqual(LocalInferencePolicy.recommendedProfile(headroom: 400 * MiB, weightBytes: weights, alreadyLoaded: true), .minimal)
        XCTAssertEqual(LocalInferencePolicy.recommendedProfile(headroom: 520 * MiB, weightBytes: weights, alreadyLoaded: true), .conservative)
        XCTAssertEqual(LocalInferencePolicy.recommendedProfile(headroom: 900 * MiB, weightBytes: weights, alreadyLoaded: true), .balanced)
        // Plenty of headroom selects the largest profile.
        XCTAssertEqual(LocalInferencePolicy.recommendedProfile(headroom: 5_000 * MiB, weightBytes: weights, alreadyLoaded: true), .extended)
    }

    func testPressureGuardBlocksCooldownAndSameOrLargerProfile() {
        let start = Date(timeIntervalSince1970: 1_000)
        var guardState = LocalPressureGuard()
        XCTAssertNil(guardState.refusal(profile: .balanced, at: start))
        guardState.recordPressure(profile: .balanced, at: start)
        // During cooldown any profile waits.
        XCTAssertNotNil(guardState.refusal(profile: .minimal, at: start.addingTimeInterval(5)))
        // After cooldown, the same or a larger profile stays blocked.
        let later = start.addingTimeInterval(60)
        XCTAssertNotNil(guardState.refusal(profile: .balanced, at: later))
        XCTAssertNotNil(guardState.refusal(profile: .extended, at: later))
        // A smaller profile may run.
        XCTAssertNil(guardState.refusal(profile: .conservative, at: later))
        XCTAssertNil(guardState.refusal(profile: .minimal, at: later))
        // Recording a smaller pressure keeps the smallest blocked profile.
        guardState.recordPressure(profile: .minimal, at: later)
        XCTAssertNotNil(guardState.refusal(profile: .minimal, at: later.addingTimeInterval(60)))
        guardState.reset()
        XCTAssertNil(guardState.refusal(profile: .extended, at: later))
    }

    func testPressureGuardRefusesRepeatOfFailingProfileAfterCooldown() {
        let start = Date(timeIntervalSince1970: 2_000)
        var guardState = LocalPressureGuard()
        guardState.recordPressure(profile: .conservative, at: start)
        // During cooldown even a smaller profile waits with the cooldown message.
        let cooldown = guardState.refusal(profile: .minimal, at: start.addingTimeInterval(5))
        XCTAssertNotNil(cooldown)
        XCTAssertTrue(cooldown?.contains("still recent") ?? false)
        // After cooldown the failed profile stays refused and says why.
        let later = start.addingTimeInterval(60)
        let repeatRefusal = guardState.refusal(profile: .conservative, at: later)
        XCTAssertNotNil(repeatRefusal)
        XCTAssertTrue(repeatRefusal?.contains("caused memory pressure before") ?? false)
        XCTAssertNotNil(guardState.refusal(profile: .extended, at: later))
        // Only a strictly smaller profile is allowed, and it is allowed at once.
        XCTAssertNil(guardState.refusal(profile: .minimal, at: later))
    }

    func testModelConfigInspectionAcceptsQwenStyleConfigAndRejectsInvalid() {
        let good = #"{"model_type":"qwen3","hidden_size":2048,"num_hidden_layers":28,"quantization":{"bits":4,"group_size":64}}"#
        let check = LocalModelConfigCheck.inspect(Data(good.utf8))
        XCTAssertTrue(check.valid)
        XCTAssertEqual(check.modelType, "qwen3")
        XCTAssertEqual(check.hiddenSize, 2_048)
        XCTAssertEqual(check.numLayers, 28)
        XCTAssertTrue(check.quantized)

        let plain = #"{"model_type":"qwen3","hidden_size":2048,"num_hidden_layers":28}"#
        let plainCheck = LocalModelConfigCheck.inspect(Data(plain.utf8))
        XCTAssertTrue(plainCheck.valid)
        XCTAssertFalse(plainCheck.quantized)

        for bad in ["[]", "{", #"{"hidden_size":2048,"num_hidden_layers":28}"#,
                    #"{"model_type":"qwen3","hidden_size":0,"num_hidden_layers":28}"#,
                    #"{"model_type":"qwen3","hidden_size":2048}"#,
                    #"{"model_type":"qwen3","hidden_size":2048,"num_hidden_layers":28,"quantization":{}}"#] {
            XCTAssertFalse(LocalModelConfigCheck.inspect(Data(bad.utf8)).valid, bad)
        }
    }

    func testInferenceHistoryCSVAndTextReportContainOnlyMetadata() throws {
        var history = LocalInferenceHistory()
        var record = LocalInferenceRecord(model: "qwen35", revision: "674aaa7240b9", build: "5",
                                          route: "text", headroom: 1_000, thermal: 0,
                                          now: Date(timeIntervalSince1970: 100))
        record.stage = .decoding
        record.sample(headroom: 500, thermal: 1, peakMLXBytes: 200)
        record.promptTokens = 12
        record.generatedTokens = 3
        record.contextProfile = "minimal"
        record.recoverySteps = ["cancel_generation", "unload_model"]
        record.finish(.succeeded)
        history.retain(record)

        let csv = history.csv()
        let lines = csv.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2)
        XCTAssertTrue(lines[0].hasPrefix("id,model,revision,build,route,stage,outcome,failure_code,context_profile"))
        XCTAssertTrue(lines[1].contains("minimal"))
        XCTAssertTrue(lines[1].contains("cancel_generation;unload_model"))

        let text = history.textReport(device: "test-device", appBuild: "5",
                                      now: Date(timeIntervalSince1970: 200))
        XCTAssertTrue(text.contains("profile=minimal"))
        XCTAssertTrue(text.contains("in=12"))
        XCTAssertTrue(text.contains("out=3"))
        XCTAssertTrue(text.contains("recovery=cancel_generation+unload_model"))
    }

    func testCSVQuotesFieldsWithCommas() {
        var history = LocalInferenceHistory()
        var record = LocalInferenceRecord(model: "qwen3", revision: "rev", build: "1",
                                          route: "text", headroom: 10, thermal: 0)
        record.failureCode = "has,comma"
        record.finish(.failed, code: "has,comma")
        history.retain(record)
        XCTAssertTrue(history.csv().contains("\"has,comma\""))
    }

    func testErrorTaxonomyCoversStoredCodesWithoutGuessing() {
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: "incomplete_model"), .modelIncomplete)
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: "pressure_guard"), .memoryPressureCancellation)
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: "caller_cancelled"), .userCancellation)
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: "process_exit_unknown"), .suspectedTermination)
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: "something_new"), .unknownFailure)
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: nil), .unknownFailure)
        for kind in LocalInferenceErrorKind.allCases {
            XCTAssertFalse(kind.troubleshooting.isEmpty, kind.rawValue)
        }
    }

    func testIsolationStagesListAllTwelveInOrder() {
        XCTAssertEqual(LocalInferenceIsolationStage.allCases.map(\.rawValue), [
            "configParse", "tokenizerLoad", "tokenization", "weightLoad", "tensorAllocation",
            "prefill", "singleToken", "multiToken", "gpuSync", "decode", "streaming", "unload"
        ])
        let checks = [
            LocalInferenceCheck(stage: .configParse, status: .passed, detail: "ok", elapsedSeconds: 0.1, headroomBytes: nil, peakMLXBytes: nil),
            LocalInferenceCheck(stage: .weightLoad, status: .failed, detail: "oom", elapsedSeconds: 0.2, headroomBytes: nil, peakMLXBytes: nil),
            LocalInferenceCheck(stage: .prefill, status: .skipped, detail: "skipped", elapsedSeconds: 0, headroomBytes: nil, peakMLXBytes: nil)
        ]
        let report = LocalInferenceIsolation.reportText(checks)
        XCTAssertTrue(report.contains("First failing stage: weightLoad"))
        XCTAssertTrue(LocalInferenceIsolation.reportText([]).contains("No isolation stages ran"))
    }

    func testInterruptedRecordStillDecodesWithoutNewOptionalFields() throws {
        // Old records written before contextProfile and recoverySteps existed must load.
        let legacy = #"{"schemaVersion":1,"records":[{"id":"11111111-1111-1111-1111-111111111111","model":"qwen3","revision":"rev","build":"1","route":"text","started":100,"stage":"loading","outcome":"running","minimumHeadroomBytes":1000,"maximumThermalState":0}]}"#
        var history = try LocalInferenceHistory.read(Data(legacy.utf8))
        history.recover(at: Date(timeIntervalSince1970: 110))
        let record = try XCTUnwrap(history.records.first)
        XCTAssertEqual(record.outcome, .interrupted)
        XCTAssertNil(record.contextProfile)
        XCTAssertNil(record.recoverySteps)
    }
}
