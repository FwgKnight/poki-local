import XCTest
@testable import Poki

final class LocalContextCapacityTests: XCTestCase {
    private func defaults() -> UserDefaults {
        UserDefaults(suiteName: "LocalContextCapacityTests.\(UUID().uuidString)")!
    }

    private let mib: UInt64 = 1_048_576

    func testAutomaticIsTheDefaultAndPersistsAllSettings() {
        let store = defaults()
        XCTAssertEqual(LocalContextSetting.load(from: store), .automatic, "Automatic is the default on a fresh install")
        let all: [LocalContextSetting] = [.automatic, .tokens4096, .tokens8192, .tokens16384, .tokens32768, .custom(12_000)]
        for setting in all {
            setting.save(to: store)
            XCTAssertEqual(LocalContextSetting.load(from: store), setting, "Round trip for \(setting)")
        }
        XCTAssertEqual(LocalContextSetting.parse("garbage"), .automatic)
        XCTAssertEqual(LocalContextSetting.parse("custom:512"), .automatic, "Custom below 1024 is rejected to Automatic")
        XCTAssertEqual(LocalContextSetting.parse("custom:12000"), .custom(12_000))
        XCTAssertFalse(LocalContextSetting.automatic.isManual)
        XCTAssertTrue(LocalContextSetting.tokens4096.isManual)
    }

    func testAutomaticPicksLargestSafeCapacityAndSplitsTheThreeNumbers() {
        let store = defaults()
        // 2 GiB headroom, model loaded: 4K..32K all fit the memory reserve (384 + 896 MiB).
        let big = LocalContextPlanner.plan(setting: .automatic, headroomBytes: 2_048 * mib, alreadyLoaded: true, defaults: store)
        XCTAssertEqual(big.limits.totalCapacity, 32_768)
        XCTAssertEqual(big.limits.reservedOutputTokens, 1_024)
        XCTAssertEqual(big.limits.maxInputTokens, 32_768 - 1_024)
        XCTAssertTrue(big.limits.isAutomatic)
        XCTAssertTrue(big.diagnostic.contains("context=32768"))
        XCTAssertTrue(big.diagnostic.contains("max_input=31744"))
        XCTAssertTrue(big.diagnostic.contains("reserved_output=1024"))
        XCTAssertTrue(big.diagnostic.contains("reason="))

        // 600 MiB headroom: 8K fits (512), 16K does not (768).
        let medium = LocalContextPlanner.plan(setting: .automatic, headroomBytes: 600 * mib, alreadyLoaded: true, defaults: store)
        XCTAssertEqual(medium.limits.totalCapacity, 8_192)
        XCTAssertEqual(medium.limits.maxInputTokens, 8_192 - 768)
    }

    func testAutomaticExpandsSafelyForOversizedRequestAndRefusesBeyondSafeLimit() {
        let store = defaults()
        // With 600 MiB the automatic choice is 8K; a 9K input cannot grow to 16K (needs 768 MiB).
        let blocked = LocalContextPlanner.plan(setting: .automatic, headroomBytes: 600 * mib, alreadyLoaded: true, requiredInputTokens: 9_000, hardwareKey: "test-blocked", defaults: store)
        XCTAssertEqual(blocked.limits.totalCapacity, 8_192)
        XCTAssertFalse(blocked.changed)
        XCTAssertTrue(blocked.reason.contains("must be compacted"))

        // With 900 MiB the automatic choice is 16K; a 9K input already fits. Force growth baseline 8K
        // by asking with a learned good capacity of 8K.
        LocalCapacityStore.recordSuccess(key: "test-grow", capacity: 8_192, defaults: store)
        XCTAssertEqual(LocalContextPlanner.plan(setting: .automatic, headroomBytes: 900 * mib, alreadyLoaded: true, hardwareKey: "test-grow", defaults: store).limits.totalCapacity, 8_192)
        let grown = LocalContextPlanner.plan(setting: .automatic, headroomBytes: 900 * mib, alreadyLoaded: true, requiredInputTokens: 9_000, hardwareKey: "test-grow", defaults: store)
        XCTAssertEqual(grown.limits.totalCapacity, 16_384)
        XCTAssertTrue(grown.changed)
        XCTAssertTrue(grown.reason.contains("expanded to fit 9000 input tokens"))
    }

    func testLearnedHardwareRecordSkipsFailedCapacityAndRemembersGoodOne() {
        let store = defaults()
        let key = "ios-qwen35-iphone16promax"
        LocalCapacityStore.recordSuccess(key: key, capacity: 16_384, tokensPerSecond: 41.5, headroomMiB: 4_900, defaults: store)
        let learned = LocalContextPlanner.plan(setting: .automatic, headroomBytes: 2_048 * mib, alreadyLoaded: true, hardwareKey: key, defaults: store)
        XCTAssertEqual(learned.limits.totalCapacity, 16_384, "Automatic uses the learned good capacity for this hardware")
        XCTAssertTrue(learned.reason.contains("learned good capacity"))
        let saved = LocalCapacityStore.record(for: key, defaults: store)
        XCTAssertEqual(saved.fastestTokensPerSecond, 41.5)
        XCTAssertEqual(saved.lowestHeadroomMiB, 4_900)

        LocalCapacityStore.recordPressure(key: key, capacity: 16_384, defaults: store)
        let stepped = LocalContextPlanner.plan(setting: .automatic, headroomBytes: 2_048 * mib, alreadyLoaded: true, hardwareKey: key, defaults: store)
        XCTAssertEqual(stepped.limits.totalCapacity, 32_768, "A failed capacity is not chosen again; the next good safe capacity is used")
        XCTAssertFalse(stepped.limits.totalCapacity == 16_384)
    }

    func testEachManualSettingAndModelBackendCeilings() {
        let store = defaults()
        let expected: [(LocalContextSetting, Int, Int)] = [
            (.tokens4096, 4_096, 512),
            (.tokens8192, 8_192, 768),
            (.tokens16384, 16_384, 768),
            (.tokens32768, 32_768, 1_024),
            (.custom(12_000), 12_000, 1_024),
        ]
        for (setting, capacity, reserved) in expected {
            let decision = LocalContextPlanner.plan(setting: setting, headroomBytes: 4_096 * mib, alreadyLoaded: true, defaults: store)
            XCTAssertEqual(decision.limits.totalCapacity, capacity, "\(setting)")
            XCTAssertEqual(decision.limits.reservedOutputTokens, reserved, "\(setting)")
            XCTAssertEqual(decision.limits.maxInputTokens, capacity - reserved, "\(setting)")
            XCTAssertFalse(decision.limits.isAutomatic)
            XCTAssertEqual(decision.reason, "manual choice")
        }
        // Manual choice above the model/backend ceiling is clamped, never raised.
        let clamped = LocalContextPlanner.plan(setting: .custom(131_072), modelMaxTokens: 16_384, backendMaxTokens: 32_768, headroomBytes: 4_096 * mib, alreadyLoaded: true)
        XCTAssertEqual(clamped.limits.totalCapacity, 16_384)
        XCTAssertTrue(clamped.reason.contains("exceeds model/backend limit 16384"))
        // Automatic respects the smaller of model and backend limits.
        let limited = LocalContextPlanner.plan(setting: .automatic, modelMaxTokens: 8_192, backendMaxTokens: 32_768, headroomBytes: 4_096 * mib, alreadyLoaded: true)
        XCTAssertEqual(limited.limits.totalCapacity, 8_192)
        let backendLimited = LocalContextPlanner.plan(setting: .automatic, modelMaxTokens: 32_768, backendMaxTokens: 4_096, headroomBytes: 4_096 * mib, alreadyLoaded: true)
        XCTAssertEqual(backendLimited.limits.totalCapacity, 4_096)
    }

    func testBenchmarkRecordsMemoryPrefillSpeedHeatAndStability() {
        let store = defaults()
        let record = LocalCapacityBenchmark(capacity: 16_384, model: "qwen35", peakMemoryMiB: 1_787, prefillSeconds: 0.425, tokensPerSecond: 42.0, thermalAtEnd: "nominal", stable: true, date: Date(timeIntervalSince1970: 1_800_000_000))
        LocalCapacityStore.saveBenchmark(record, defaults: store)
        XCTAssertEqual(LocalCapacityStore.benchmarks(defaults: store), [record])
        XCTAssertEqual(LocalCapacityStore.benchmarks(defaults: store).first?.peakMemoryMiB, 1_787)
        XCTAssertTrue(LocalCapacityStore.benchmarks(defaults: store).first?.stable == true)
    }

    func testBridgeForModelManagerSupportsAutomaticAndManual() {
        let store = defaults()
        let automatic = LocalContextPlanner.inputLimitForRun(profile: .extended, defaults: store, modelID: "qwen35", headroomBytes: 4_900 * mib, weightBytes: 1_722_271_785, alreadyLoaded: true)
        XCTAssertTrue(automatic.limits.isAutomatic)
        XCTAssertGreaterThanOrEqual(automatic.limits.maxInputTokens, 3_584)
        store.set("16384", forKey: LocalContextSetting.defaultsKey)
        let manual = LocalContextPlanner.inputLimitForRun(profile: .extended, defaults: store, modelID: "qwen35", headroomBytes: 4_900 * mib, weightBytes: 1_722_271_785, alreadyLoaded: true)
        XCTAssertEqual(manual.limits.totalCapacity, 16_384)
        XCTAssertEqual(manual.limits.maxInputTokens, 16_384 - 768)
        XCTAssertFalse(manual.limits.isAutomatic)
    }
}

