import XCTest
@testable import Poki

final class LocalValidationLabTests: XCTestCase {
    private static let answers: [String: String] = [
        LocalValidationFixtures.arithmetic[0].prompt: "2",
        LocalValidationFixtures.arithmetic[1].prompt: "5",
        LocalValidationFixtures.arithmetic[2].prompt: "4",
        LocalValidationFixtures.arithmetic[3].prompt: "6",
        LocalValidationFixtures.arithmetic[4].prompt: "4",
        LocalValidationFixtures.arithmetic[5].prompt: "6",
        LocalValidationFixtures.arithmetic[6].prompt: "12",
        LocalValidationFixtures.arithmetic[7].prompt: "3",
        LocalValidationFixtures.instructions[0].prompt: "Hello",
        LocalValidationFixtures.instructions[1].prompt: "7",
        LocalValidationFixtures.instructions[2].prompt: "Paris",
        LocalValidationFixtures.structured[0].prompt: #"{"name":"Poki","count":2}"#,
        LocalValidationFixtures.structured[1].prompt: "[1,2,3]",
        LocalValidationFixtures.structured[2].prompt: #"{"task":{"steps":["open","check"]},"verified":true}"#,
        LocalValidationFixtures.structured[3].prompt: #"{"mode":"chat"}"#,
        LocalValidationFixtures.structured[4].prompt: #"{"score":1.5,"ok":true}"#
    ]

    func testDeterministicGeneratorPassesExtendedProfile() async {
        let answers = Self.answers
        let report = await LocalValidationRunner.run(profile: .extended, model: "qwen3", revision: "rev1",
                                                     generate: { prompt, _ in answers[prompt] })
        XCTAssertEqual(report.outcome, "passed")
        XCTAssertEqual(report.passedCount, report.totalCount)
        XCTAssertEqual(report.totalCount, 8 + 3 + 5 + 8)
        XCTAssertEqual(report.profile, .extended)
        XCTAssertNotNil(report.elapsedSeconds)
    }

    func testWrongAnswersFailByCategory() async {
        let arithmeticFailure = await LocalValidationRunner.run(profile: .quick, model: "qwen3", revision: "rev1",
                                                                generate: { _, _ in "wrong" })
        XCTAssertEqual(arithmeticFailure.outcome, "arithmetic_failed")
        XCTAssertLessThan(arithmeticFailure.passedCount, arithmeticFailure.totalCount)

        let answers = Self.answers
        let structuredOnlyBad = await LocalValidationRunner.run(
            profile: .quick, model: "qwen3", revision: "rev1",
            generate: { prompt, _ in
                if prompt == LocalValidationFixtures.structured[0].prompt { return "{\"name\":\"Poki\"}" }
                return answers[prompt]
            })
        XCTAssertEqual(structuredOnlyBad.outcome, "structured_output_failed")
        XCTAssertEqual(structuredOnlyBad.passedCount, structuredOnlyBad.totalCount - 1)
    }

    func testProfilesGrowCheckCounts() async {
        let counts = await [LocalValidationProfile.quick, .standard, .extended].asyncMap { profile in
            await LocalValidationRunner.run(profile: profile, model: "qwen3", revision: "rev1",
                                            generate: { _, _ in nil }).totalCount
        }
        XCTAssertEqual(counts, [3 + 1 + 1 + 3, 5 + 2 + 3 + 6, 8 + 3 + 5 + 8])
        XCTAssertLessThan(counts[0], counts[1])
        XCTAssertLessThan(counts[1], counts[2])
    }

    func testStructuredOutputSchemaValidationCases() {
        let objectSchema = LocalValidationFixtures.structured[0].schema
        XCTAssertTrue(LocalJSONSchemaValidator.validate(jsonText: #"{"name":"Poki","count":2}"#, schemaText: objectSchema))
        XCTAssertTrue(LocalJSONSchemaValidator.validate(jsonText: "```json\n{\"name\":\"Poki\",\"count\":2}\n```", schemaText: objectSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"name":"Poki"}"#, schemaText: objectSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"name":"Poki","count":2,"extra":1}"#, schemaText: objectSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"name":"Poki","count":1.5}"#, schemaText: objectSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"name":"Poki","count":true}"#, schemaText: objectSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: "not json", schemaText: objectSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"name":"Poki""#, schemaText: objectSchema))

        let arraySchema = LocalValidationFixtures.structured[1].schema
        XCTAssertTrue(LocalJSONSchemaValidator.validate(jsonText: "[1,2,3]", schemaText: arraySchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: "[1,\"two\"]", schemaText: arraySchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"a":1}"#, schemaText: arraySchema))

        let nestedSchema = LocalValidationFixtures.structured[2].schema
        XCTAssertTrue(LocalJSONSchemaValidator.validate(jsonText: #"{"task":{"steps":["open","check"]},"verified":true}"#, schemaText: nestedSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"task":{"steps":"open"},"verified":true}"#, schemaText: nestedSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"verified":true}"#, schemaText: nestedSchema))

        let enumSchema = LocalValidationFixtures.structured[3].schema
        XCTAssertTrue(LocalJSONSchemaValidator.validate(jsonText: #"{"mode":"act"}"#, schemaText: enumSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"mode":"other"}"#, schemaText: enumSchema))

        let typeSchema = LocalValidationFixtures.structured[4].schema
        XCTAssertTrue(LocalJSONSchemaValidator.validate(jsonText: #"{"score":1.5,"ok":false}"#, schemaText: typeSchema))
        XCTAssertFalse(LocalJSONSchemaValidator.validate(jsonText: #"{"score":1,"ok":"yes"}"#, schemaText: typeSchema))
    }

    func testMockToolCasesCoverEveryRequiredScenario() {
        XCTAssertEqual(LocalMockToolCase.all.count, 8)
        XCTAssertEqual(Set(LocalMockToolCase.all.map(\.id)), [
            "single_call", "sequential_calls", "invalid_name", "missing_argument",
            "malformed_argument", "permission_denied", "cancelled", "failed_execution"
        ])
        for testCase in LocalMockToolCase.all {
            let result = testCase.run()
            XCTAssertTrue(result.passed, "\(testCase.id): \(result.detail)")
        }
    }

    func testMockSingleCallExecutesOnce() {
        let result = LocalMockToolCase.all.first { $0.id == "single_call" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockSequentialCallsKeepOrder() {
        let result = LocalMockToolCase.all.first { $0.id == "sequential_calls" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockInvalidNameIsRejected() {
        let result = LocalMockToolCase.all.first { $0.id == "invalid_name" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockMissingArgumentIsRejected() {
        let result = LocalMockToolCase.all.first { $0.id == "missing_argument" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockMalformedArgumentIsRejected() {
        let result = LocalMockToolCase.all.first { $0.id == "malformed_argument" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockPermissionDeniedStopsExecution() {
        let result = LocalMockToolCase.all.first { $0.id == "permission_denied" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockCancelledDispatchesNothing() {
        let result = LocalMockToolCase.all.first { $0.id == "cancelled" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockFailedExecutionIsReported() {
        let result = LocalMockToolCase.all.first { $0.id == "failed_execution" }!.run()
        XCTAssertTrue(result.passed)
    }

    func testMockHarnessAdditionalNegativeCases() {
        let harness = LocalMockToolHarness(
            allowed: ["find_app"],
            schemas: ["find_app": ["type": "object", "required": ["name"],
                                   "properties": ["name": ["type": "string"]]]],
            handlers: ["find_app": { _ in LocalMockToolResult(output: "ok", isError: false) }])
        // Wrong argument type is rejected by schema validation.
        XCTAssertEqual(harness.dispatch(.init(name: "find_app", argumentsJSON: #"{"name":3}"#)),
                       .invalidRequest("invalid_argument"))
        // A tool in schemas but not in the allowlist is rejected.
        let notAllowed = LocalMockToolHarness(
            allowed: [],
            schemas: ["find_app": ["type": "object", "required": ["name"],
                                   "properties": ["name": ["type": "string"]]]],
            handlers: ["find_app": { _ in LocalMockToolResult(output: "ok", isError: false) }])
        XCTAssertEqual(notAllowed.dispatch(.init(name: "find_app", argumentsJSON: #"{"name":"X"}"#)),
                       .invalidRequest("unknown_tool"))
        // No handler is an explicit failure, never a fake success.
        let noHandler = LocalMockToolHarness(
            allowed: ["find_app"],
            schemas: ["find_app": ["type": "object", "required": ["name"],
                                   "properties": ["name": ["type": "string"]]]],
            handlers: [:])
        XCTAssertEqual(noHandler.dispatch(.init(name: "find_app", argumentsJSON: #"{"name":"X"}"#)),
                       .failed("no_mock_handler"))
    }

    func testCompatibilityLevelsOrderAndCoreOverall() {
        XCTAssertTrue(LocalCompatibilityLevel.unsupported < .theoreticallySupported)
        XCTAssertTrue(LocalCompatibilityLevel.theoreticallySupported < .sourceCompatible)
        XCTAssertTrue(LocalCompatibilityLevel.sourceCompatible < .compiled)
        XCTAssertTrue(LocalCompatibilityLevel.compiled < .runtimeVerified)
        XCTAssertTrue(LocalCompatibilityLevel.runtimeVerified < .hardwareVerified)
        XCTAssertEqual(LocalCompatibilityLevel.allCases.count, 6)

        var record = ModelCompatibilityRecord(model: "qwen3", revision: "rev1", backend: "mlx",
                                              quantization: "4bit", updatedAt: Date(timeIntervalSince1970: 1))
        XCTAssertEqual(record.coreOverall, .unsupported)
        XCTAssertEqual(record.inconsistencies, [])
        record.set(.sourceCompatible, for: .loading)
        record.set(.runtimeVerified, for: .basicInference)
        record.set(.runtimeVerified, for: .streaming)
        XCTAssertEqual(record.coreOverall, .sourceCompatible, "Lowest core level wins")
        record.set(.sourceCompatible, for: .loading)
        record.set(.runtimeVerified, for: .loading)
        XCTAssertEqual(record.coreOverall, .runtimeVerified)
        XCTAssertEqual(record.inconsistencies, [])

        var broken = record
        broken.set(.compiled, for: .coding)
        broken.set(.hardwareVerified, for: .coding)
        XCTAssertFalse(broken.inconsistencies.isEmpty)
        broken.set(.runtimeVerified, for: .basicInference)
        XCTAssertFalse(broken.inconsistencies.isEmpty, "hardwareVerified above basic inference runtime evidence")
        broken.set(.hardwareVerified, for: .basicInference)
        broken.set(.sourceCompatible, for: .loading)
        broken.set(.runtimeVerified, for: .loading)
        broken.set(.runtimeVerified, for: .streaming)
        broken.set(.hardwareVerified, for: .loading)
        broken.set(.hardwareVerified, for: .streaming)
        XCTAssertEqual(broken.inconsistencies, [])

        var visionBroken = ModelCompatibilityRecord(model: "qwen3", revision: "rev1", backend: "mlx",
                                                    quantization: "4bit", updatedAt: Date(timeIntervalSince1970: 1))
        visionBroken.set(.sourceCompatible, for: .vision)
        XCTAssertTrue(visionBroken.inconsistencies.contains { $0.hasPrefix("vision") })
    }

    func testCompatibilityRecordCodableRoundTrip() throws {
        var record = ModelCompatibilityRecord(model: "qwen35", revision: "674aaa", backend: "mlx",
                                              quantization: "4bit", updatedAt: Date(timeIntervalSince1970: 123))
        record.set(.sourceCompatible, for: .loading)
        record.set(.unsupported, for: .vision)
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(ModelCompatibilityRecord.self, from: data)
        XCTAssertEqual(decoded, record)
        XCTAssertEqual(decoded.level(for: .vision), .unsupported)
        XCTAssertEqual(decoded.level(for: .loading), .sourceCompatible)
    }
}

private extension Array where Element == LocalValidationProfile {
    func asyncMap<T>(_ transform: (LocalValidationProfile) async -> T) async -> [T] {
        var results: [T] = []
        for element in self {
            results.append(await transform(element))
        }
        return results
    }
}
