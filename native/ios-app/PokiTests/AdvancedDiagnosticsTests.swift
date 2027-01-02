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

    func testRedactorScrubsCredentialsAndKeepsMetadata() {
        let scrubbed = LocalDiagnosticsRedactor.scrub("Authorization: Bearer abcdef123456 token=xyz999 api_key=key123 https://x.test/?token=urlsecret bob@example.com sk-abcdefghijkl")
        for secret in ["abcdef123456", "xyz999", "key123", "urlsecret", "bob@example.com", "sk-abcdefghijkl"] {
            XCTAssertFalse(scrubbed.contains(secret), secret)
        }
        XCTAssertTrue(scrubbed.contains("[redacted]"))
        XCTAssertTrue(scrubbed.contains("[redacted email]"))
        let pem = "-----BEGIN PRIVATE KEY-----\nMIIBVQIBADANBg\n-----END PRIVATE KEY-----"
        XCTAssertFalse(LocalDiagnosticsRedactor.scrub(pem).contains("MIIBVQIBADANBg"))
        XCTAssertEqual(LocalDiagnosticsRedactor.scrub("MLX: preflight passed; headroom=300 MiB"),
                       "MLX: preflight passed; headroom=300 MiB")
    }

    func testZipBundleContainsOnlyMetadataFilesAndScrubsTrace() throws {
        var history = LocalInferenceHistory()
        var failed = record("qwen3", outcome: .failed, stage: .loading)
        failed.failureCode = "inference_error"
        history.retain(failed)
        let audit = LocalModelFileAudit.inspect(files: ["config.json"], sizes: [10], markerPresent: true) { _ in 10 }
        let data = LocalDiagnosticsZip.bundle(device: "iPhone test", appBuild: "0.5.7 (9)",
                                              model: "Qwen 3 1.7B", revision: "revision123456",
                                              fileAudit: audit, history: history, validations: [],
                                              trace: ["MLX: started Bearer topsecret123", "token=hidden999", "MLX: preflight passed"],
                                              now: Date(timeIntervalSince1970: 500))
        let text = String(decoding: data, as: UTF8.self)
        for name in ["manifest.json", "diagnostics-report.txt", "inference-history.json", "inference-telemetry.csv", "validations.json", "trace.txt", "error-summary.txt"] {
            XCTAssertTrue(text.contains(name), name)
        }
        XCTAssertFalse(text.contains("topsecret123"))
        XCTAssertFalse(text.contains("hidden999"))
        XCTAssertTrue(text.contains("[redacted]"))
        XCTAssertTrue(text.contains("excludedByDefault"))
        XCTAssertTrue(text.contains("conversations"))
        XCTAssertTrue(text.contains("generation_failure"))
    }

    func testZipArchiveWritesValidLocalAndCentralHeaders() throws {
        let entries: [(name: String, data: Data)] = [
            ("a.txt", Data("hello".utf8)),
            ("dir/b.json", Data("{\"x\":1}".utf8))
        ]
        let archive = LocalZipArchive.build(entries: entries)
        XCTAssertEqual(Array(archive.prefix(4)), [0x50, 0x4B, 0x03, 0x04])
        // End of central directory signature is present near the end with the entry count.
        let bytes = Array(archive)
        let end = bytes.count - 22
        XCTAssertEqual(Array(bytes[end..<(end + 4)]), [0x50, 0x4B, 0x05, 0x06])
        XCTAssertEqual(bytes[end + 8], 2)
        XCTAssertEqual(bytes[end + 10], 2)
        // Names appear in the local headers and the data bytes are stored uncompressed.
        let text = String(decoding: archive, as: UTF8.self)
        XCTAssertTrue(text.contains("a.txt"))
        XCTAssertTrue(text.contains("dir/b.json"))
        XCTAssertTrue(text.contains("hello"))
        XCTAssertEqual(LocalZipArchive.crc32(Data("hello".utf8)), 0x3610_A686)
    }

    func testDiagnosticsSectionsCoverAllCharterSections() {
        var input = LocalDiagnosticsSections.Input()
        input.deviceSummary = "iPhone17,2"
        input.resources = "headroom=300 MiB"
        input.cpuCores = 6
        input.physicalMemoryMiB = 8192
        input.gpuLine = "Metal: Apple A18 Pro"
        input.battery = "80%, unplugged"
        input.thermal = "nominal"
        input.storage = "Available storage: 20000 MiB"
        input.appVersion = "0.5.7"
        input.appBuild = "9"
        input.modelName = "Qwen 3 1.7B"
        input.modelRevision = "rev1234567890"
        input.modelFiles = "9/9 size-checked"
        input.modelComplete = true
        var failed = record("qwen3", outcome: .refused, stage: .preflight)
        failed.failureCode = "memory_or_thermal_preflight"
        var latest = record("qwen3")
        latest.promptTokens = 14
        latest.generatedTokens = 2
        input.records = [failed, latest]
        input.traceLineCount = 4
        input.interruptMarkerPresent = true

        let sections = LocalDiagnosticsSections.build(input)
        XCTAssertEqual(sections.count, 17)
        XCTAssertEqual(sections.map(\.title), LocalDiagnosticsSections.titles)
        XCTAssertEqual(sections.first { $0.id == "automation" }?.status, "not_instrumented")
        XCTAssertEqual(sections.first { $0.id == "network" }?.status, "not_instrumented")
        XCTAssertTrue(sections.first { $0.id == "model" }?.lines.contains("Name: Qwen 3 1.7B") ?? false)
        XCTAssertTrue(sections.first { $0.id == "prompt" }?.lines.contains("Last prompt tokens (real tokenizer): 14") ?? false)
        XCTAssertTrue(sections.first { $0.id == "errors" }?.lines.contains("insufficient_memory: 1") ?? false)
        XCTAssertTrue(sections.first { $0.id == "lifecycle" }?.lines.contains { $0.contains("Interrupted-inference marker present") } ?? false)
        // Secrets never enter sections through the inputs used here.
        let joined = sections.flatMap(\.lines).joined(separator: "\n")
        XCTAssertFalse(joined.contains("Bearer"))
    }

    func testIsolationSummaryPicksEarliestStageByCanonicalOrder() {
        let loadingFailure = LocalInferenceCheck(stage: .weightLoad, status: .failed, detail: "oom", elapsedSeconds: 1.5, headroomBytes: 300 * 1_048_576, peakMLXBytes: nil)
        let prefillFailure = LocalInferenceCheck(stage: .prefill, status: .failed, detail: "stalled", elapsedSeconds: 2.0, headroomBytes: 200 * 1_048_576, peakMLXBytes: nil)
        let passed = LocalInferenceCheck(stage: .configParse, status: .passed, detail: "ok", elapsedSeconds: 0.1, headroomBytes: 500 * 1_048_576, peakMLXBytes: nil)
        let skipped = LocalInferenceCheck(stage: .streaming, status: .skipped, detail: "skipped", elapsedSeconds: 0, headroomBytes: nil, peakMLXBytes: nil)
        let report = LocalInferenceIsolation.summarize([prefillFailure, passed, skipped, loadingFailure])
        XCTAssertEqual(report.firstFailure, .weightLoad)
        XCTAssertEqual(report.passed, 1)
        XCTAssertEqual(report.failed, 2)
        XCTAssertEqual(report.skipped, 1)
        XCTAssertEqual(report.totalSeconds, 3.6, accuracy: 0.0001)
        XCTAssertEqual(report.minimumHeadroomBytes, 200 * 1_048_576)
        let text = LocalInferenceIsolation.reportText([passed, loadingFailure])
        XCTAssertTrue(text.contains("First failing stage: weightLoad"))
        XCTAssertTrue(text.contains("Passed 1/2; failed 1; skipped 0"))
        XCTAssertTrue(text.contains("headroom 300 MiB"))
        XCTAssertEqual(LocalInferenceIsolation.summarize([passed]).firstFailure, nil)
        XCTAssertTrue(LocalInferenceIsolation.reportText([passed]).contains("No stage failed."))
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
