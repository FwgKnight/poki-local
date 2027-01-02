import XCTest
@testable import Poki

/// Pure-logic tests for the Advanced Diagnostics Center data functions:
/// record comparison, error summary and the metadata-only diagnostic bundle.
final class AdvancedDiagnosticsTests: XCTestCase {
    private func record(_ model: String = "qwen3",
                        outcome: LocalInferenceRecord.Outcome = .succeeded,
                        stage: LocalInferenceRecord.Stage = .finished,
                        headroom: UInt64 = 400 * 1_048_576,
                        elapsed: Double? = nil,
                        speed: Double? = nil) -> LocalInferenceRecord {
        var record = LocalInferenceRecord(model: model, revision: "revision123456", build: "5",
                                          route: "text", headroom: headroom, thermal: 0,
                                          now: Date(timeIntervalSince1970: 100))
        record.stage = stage
        record.minimumHeadroomBytes = headroom
        if let elapsed { record.ended = record.started.addingTimeInterval(elapsed) }
        record.tokensPerSecond = speed
        record.outcome = outcome
        return record
    }

    func testComparisonComputesSignedDeltasAndChanges() {
        var first = record("qwen3", headroom: 400 * 1_048_576, elapsed: 2.0, speed: 10.0)
        first.firstOutputSeconds = 0.5
        first.prefillSeconds = 0.2
        first.contextProfile = "minimal"
        var second = record("qwen35", headroom: 500 * 1_048_576, elapsed: 3.5, speed: 12.5)
        second.firstOutputSeconds = 0.8
        second.prefillSeconds = 0.3
        second.contextProfile = "balanced"

        let comparison = LocalInferenceComparison.compare(first, second)
        XCTAssertEqual(comparison.firstID, first.id)
        XCTAssertEqual(comparison.secondID, second.id)
        XCTAssertFalse(comparison.outcomeChanged)
        XCTAssertEqual(comparison.elapsedDeltaSeconds ?? 0, 1.5, accuracy: 0.0001)
        XCTAssertEqual(comparison.firstOutputDeltaSeconds ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertEqual(comparison.prefillDeltaSeconds ?? 0, 0.1, accuracy: 0.0001)
        XCTAssertEqual(comparison.tokensPerSecondDelta ?? 0, 2.5, accuracy: 0.0001)
        XCTAssertEqual((comparison.minimumHeadroomDeltaBytes ?? 0) / 1_048_576, 100, accuracy: 0.0001)

        let summary = comparison.summary
        XCTAssertTrue(summary.contains("Outcome changed: no"))
        XCTAssertTrue(summary.contains("+2.50 tok/s"))
        XCTAssertTrue(summary.contains("Context profile: minimal -> balanced"))
        XCTAssertTrue(summary.contains("not proof of cause"))
    }

    func testComparisonReportsMissingValuesAndOutcomeChange() {
        let first = record(outcome: .failed, stage: .loading, elapsed: nil, speed: nil)
        let second = record("qwen35", outcome: .succeeded, stage: .finished, elapsed: 1.0, speed: 8.0)
        let comparison = LocalInferenceComparison.compare(first, second)
        XCTAssertTrue(comparison.outcomeChanged)
        XCTAssertTrue(comparison.stageChanged)
        XCTAssertNil(comparison.elapsedDeltaSeconds)
        XCTAssertNil(comparison.firstOutputDeltaSeconds)
        XCTAssertTrue(comparison.summary.contains("Outcome changed: yes"))
        XCTAssertTrue(comparison.summary.contains("Elapsed: +1.00 s"))
        XCTAssertTrue(comparison.summary.contains("First output: not recorded"))
    }

    func testBundleIncludesSectionsAndErrorSummary() throws {
        var history = LocalInferenceHistory()
        var passed = record("qwen3")
        passed.contextProfile = "minimal"
        var failed = record("qwen35", outcome: .refused, stage: .preflight)
        failed.failureCode = "memory_or_thermal_preflight"
        var interrupted = record("qwen3", outcome: .interrupted, stage: .decoding)
        interrupted.failureCode = "process_exit_unknown"
        history.retain(passed)
        history.retain(failed)
        history.retain(interrupted)

        let audit = LocalModelFileAudit.inspect(files: ["config.json", "model.safetensors"],
                                                sizes: [10, 20], markerPresent: true) { _ in 10 }
        let validation = LocalModelValidationRecord(model: "qwen3", revision: "revision123456",
                                                    build: "5", date: Date(timeIntervalSince1970: 100),
                                                    requestedChecks: 1)
        let bundle = LocalDiagnosticsBundle.text(device: "iPhone test", appBuild: "0.5.7 (9)",
                                                 model: "Qwen 3 1.7B", revision: "revision123456",
                                                 fileAudit: audit, history: history,
                                                 validations: [validation],
                                                 trace: ["2027-01-02T00:00:00Z [chat-trace] MLX: preflight passed"],
                                                 now: Date(timeIntervalSince1970: 200))
        XCTAssertTrue(bundle.contains("Poki diagnostics bundle"))
        XCTAssertTrue(bundle.contains("Format: 1"))
        XCTAssertTrue(bundle.contains("App build: 0.5.7 (9)"))
        XCTAssertTrue(bundle.contains("iPhone test"))
        XCTAssertTrue(bundle.contains("filesComplete=false"))
        XCTAssertTrue(bundle.contains("== Error summary =="))
        XCTAssertTrue(bundle.contains("insufficient_memory: 1"))
        XCTAssertTrue(bundle.contains("suspected_termination: 1"))
        XCTAssertTrue(bundle.contains("== Inference telemetry (CSV) =="))
        XCTAssertTrue(bundle.contains("== Inference records (JSON) =="))
        XCTAssertTrue(bundle.contains("== Trace (metadata only) =="))
        XCTAssertTrue(bundle.contains("preflight passed"))
        XCTAssertTrue(bundle.contains("Excluded by default: conversations"))
    }

    func testBundleWithNoRecordsAndNoTraceStaysExplicit() {
        let audit = LocalModelFileAudit.inspect(files: ["config.json"], sizes: [10], markerPresent: false) { _ in nil }
        let bundle = LocalDiagnosticsBundle.text(device: "test", appBuild: "1 (1)",
                                                 model: "Qwen", revision: "rev", fileAudit: audit,
                                                 history: LocalInferenceHistory(), validations: [],
                                                 trace: [], now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(bundle.contains("No failed, refused, interrupted or cancelled records."))
        XCTAssertTrue(bundle.contains("Model validations ==\nNone"))
        XCTAssertTrue(bundle.contains("No trace events."))
    }

    func testBundleDoesNotTakeConversationOrCredentialInput() {
        // The function signature has no conversation, prompt, reply or credential parameter.
        // This test fixes the default contract: the footer states what is excluded.
        let audit = LocalModelFileAudit.inspect(files: [], sizes: [], markerPresent: false) { _ in nil }
        let bundle = LocalDiagnosticsBundle.text(device: "d", appBuild: "b", model: "m",
                                                 revision: "r", fileAudit: audit,
                                                 history: LocalInferenceHistory(), validations: [],
                                                 trace: [], now: Date(timeIntervalSince1970: 0))
        XCTAssertTrue(bundle.contains("Excluded by default: conversations, prompts, replies, screenshots, screen text, tool arguments, credentials."))
    }

    func testErrorTaxonomyCoversEveryCaseWithTroubleshooting() {
        let kinds = LocalInferenceErrorKind.allCases
        XCTAssertGreaterThanOrEqual(kinds.count, 20)
        XCTAssertEqual(Set(kinds.map(\.rawValue)).count, kinds.count)
        for kind in kinds {
            XCTAssertFalse(kind.troubleshooting.isEmpty)
        }
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: "thermal_preflight"), .unknownFailure)
        XCTAssertEqual(LocalInferenceErrorKind.classify(failureCode: "pressure_cooldown"), .memoryPressureCancellation)
    }
}
