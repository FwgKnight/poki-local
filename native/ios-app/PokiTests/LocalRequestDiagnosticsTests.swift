import Foundation
import XCTest
@testable import Poki

final class LocalRequestDiagnosticsTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let suite = "LocalRequestDiagnosticsTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func makeRecord() -> LocalRequestDiagnosticsRecord {
        LocalRequestDiagnosticsRecord(
            mode: "Local Only", model: "qwen3-1.7b", backend: "mlx",
            whyModelChosen: "verified local match", appState: "active", screenState: "normal",
            memoryIDsUsed: ["mem-1"], skillID: "skill-1", skillConfidence: 0.9,
            deterministicOrModel: "deterministic", localOrCloud: "local",
            escalationReason: nil, contextUsedTokens: 512, contextLimitTokens: 4096,
            toolCalls: [LocalRequestToolCallDiagnostics(name: "tap", argumentsValidated: true,
                                                        argumentKeys: ["x", "y"])],
            verificationResult: "passed", recoveries: ["one retry"],
            timings: LocalRequestTimingDiagnostics(totalMs: 120, perceptionMs: 10, skillMs: 4, modelMs: 100, toolMs: 10),
            memoryHeadroomBytes: 900_000_000, heatState: "nominal", finalOutcome: "success",
            modelSuggestion: "qwen3-1.7b", modelAttempted: "qwen3-1.7b",
            modelConfirmed: "qwen3-1.7b", modelVerified: "qwen3-1.7b")
    }

    @MainActor
    func testRequestDiagnosticsFlagDefaultsOffAndUsesExistingStore() {
        let defaults = freshDefaults()
        XCTAssertFalse(LocalRequestDiagnosticsFlags.enabled(in: defaults))
        let store = LocalRequestDiagnosticsStore()
        let record = makeRecord()
        XCTAssertFalse(store.recordRequest(record, defaults: defaults))
        XCTAssertNil(store.request, "nothing is recorded while the flag is off")
        defaults.set(true, forKey: LocalRequestDiagnosticsFlags.enabledKey)
        XCTAssertTrue(store.recordRequest(record, defaults: defaults))
        XCTAssertEqual(store.request, record)
        let lines = store.requestLines()
        XCTAssertTrue(lines.contains("model_suggestion: qwen3-1.7b"))
        XCTAssertTrue(lines.contains("model_attempted: qwen3-1.7b"))
        XCTAssertTrue(lines.contains("model_confirmed: qwen3-1.7b"))
        XCTAssertTrue(lines.contains("model_verified: qwen3-1.7b"))
        XCTAssertTrue(lines.contains("path: deterministic route: local"))
        XCTAssertTrue(lines.contains("tool_calls: tap(validated=true, keys=x,y)"))
        XCTAssertTrue(lines.contains("timings_ms: total=120.0 perception=10.0 skill=4.0 model=100.0 tool=10.0"))
        store.clear()
        XCTAssertNil(store.request)
    }

    func testStructuredRecordHasAllFieldsFourModelFieldsAndNoRawUserTextField() throws {
        let record = makeRecord()
        XCTAssertEqual(record.modelSuggestion, "qwen3-1.7b")
        XCTAssertEqual(record.modelAttempted, "qwen3-1.7b")
        XCTAssertEqual(record.modelConfirmed, "qwen3-1.7b")
        XCTAssertEqual(record.modelVerified, "qwen3-1.7b")
        let data = try JSONEncoder().encode(record)
        let json = String(data: data, encoding: .utf8) ?? ""
        for key in ["modelSuggestion", "modelAttempted", "modelConfirmed", "modelVerified",
                    "mode", "backend", "whyModelChosen", "appState", "screenState",
                    "memoryIDsUsed", "skillID", "skillConfidence", "deterministicOrModel",
                    "localOrCloud", "escalationReason", "contextUsedTokens", "contextLimitTokens",
                    "toolCalls", "argumentsValidated", "verificationResult", "recoveries",
                    "timings", "perceptionMs", "skillMs", "memoryHeadroomBytes", "heatState", "finalOutcome"] {
            XCTAssertTrue(json.contains("\"\(key)\""), "missing \(key)")
        }
        XCTAssertFalse(json.lowercased().contains("usertext"))
        XCTAssertFalse(json.lowercased().contains("raw_user_text"))
        XCTAssertFalse(json.lowercased().contains("prompt_text"))
        let decoded = try JSONDecoder().decode(LocalRequestDiagnosticsRecord.self, from: data)
        XCTAssertEqual(decoded, record)
    }
}
