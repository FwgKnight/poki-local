import XCTest
@testable import Poki

// Turn 11 tests: metadata-only cloud request diagnostics and first-token timing breakdown.
final class LocalInferenceTimingsTests: XCTestCase {

    private func summary(cold: Bool, marks: [(LocalTimingStage, Double)], prefill: Double? = nil) -> LocalTimingSummary {
        LocalTimingSummary(cold: cold, marks: marks.map { LocalTimingMark(stage: $0.0, secondsSinceStart: $0.1) }, infoPrefillSeconds: prefill)
    }

    func testEveryRequiredStageIsDistinct() {
        let names = Set(LocalTimingStage.allCases.map(\.rawValue))
        for required in ["model_load_start", "model_load_end", "tokenizer_load_start", "tokenizer_load_end",
                         "weight_load_start", "weight_load_end", "backend_init_start", "backend_init_end",
                         "warmup_start", "warmup_end", "template_render_start", "template_render_end",
                         "prefill_start", "prefill_end", "first_token", "generation_end"] {
            XCTAssertTrue(names.contains(required), "missing timing stage \(required)")
        }
        XCTAssertEqual(LocalTimingStage.allCases.count, 16)
    }

    func testRecorderSeparatesPrefillFromFirstRunLoad() {
        var now = 0.0
        let recorder = LocalInferenceTimelineRecorder(cold: true, clock: { now })
        recorder.mark(.modelLoadStart); now = 12.0
        recorder.mark(.weightLoadStart); now = 22.0
        recorder.mark(.weightLoadEnd); now = 22.1
        recorder.mark(.modelLoadEnd); now = 22.2
        recorder.mark(.templateRenderStart); now = 22.4
        recorder.mark(.prefillStart); now = 40.0
        recorder.mark(.firstToken); now = 40.2
        recorder.mark(.generationEnd)
        recorder.notePrefill(seconds: 17.69)
        let result = recorder.summary()
        XCTAssertTrue(result.cold)
        XCTAssertEqual(result.modelLoadSeconds ?? -1, 22.2, accuracy: 0.001)
        XCTAssertEqual(result.weightLoadSeconds ?? -1, 10.0, accuracy: 0.001)
        XCTAssertEqual(result.prefillSeconds ?? -1, 17.69, accuracy: 0.001, "info prefill stays separate from loading")
        XCTAssertEqual(result.timeToFirstTokenSeconds ?? -1, 40.2, accuracy: 0.001)
        XCTAssertEqual(result.generationToFirstTokenSeconds ?? -1, 17.8, accuracy: 0.001)
        XCTAssertEqual(result.generationSeconds ?? -1, 0.0, accuracy: 0.001)
        XCTAssertTrue(result.line.contains("prefill=17.690s"))
        XCTAssertTrue(result.line.contains("weightLoad=10.000s"))
    }

    func testMissingMarksAreReportedAsNotAvailable() {
        let partial = summary(cold: true, marks: [(.modelLoadStart, 0), (.weightLoadStart, 2), (.weightLoadEnd, 9), (.modelLoadEnd, 9.5), (.firstToken, 12)])
        XCTAssertNil(partial.tokenizerLoadSeconds)
        XCTAssertNil(partial.backendInitSeconds)
        XCTAssertNil(partial.warmupSeconds)
        XCTAssertNil(partial.prefillSeconds)
        XCTAssertNil(partial.generationSeconds)
        XCTAssertTrue(partial.line.contains("tokenizerLoad=n/a"))
    }

    func testColdWarmComparisonReportsBothRunsAndDeltas() {
        let cold = summary(cold: true, marks: [
            (.modelLoadStart, 0), (.weightLoadStart, 3), (.weightLoadEnd, 13), (.modelLoadEnd, 13.5),
            (.templateRenderStart, 13.6), (.prefillStart, 13.8), (.firstToken, 31.5), (.generationEnd, 33.5),
        ], prefill: 17.69)
        let warm = summary(cold: false, marks: [
            (.modelLoadStart, 0), (.modelLoadEnd, 0.2), (.templateRenderStart, 0.22),
            (.prefillStart, 0.25), (.firstToken, 0.65), (.generationEnd, 2.65),
        ], prefill: 0.38)
        let report = LocalFirstTokenBenchmark.compare(cold: cold, warm: warm)
        XCTAssertEqual(report.cold, cold)
        XCTAssertEqual(report.warm, warm)
        XCTAssertEqual(report.prefillDeltaSeconds ?? 0, -17.31, accuracy: 0.001)
        XCTAssertEqual(report.firstTokenDeltaSeconds ?? 0, -30.85, accuracy: 0.001)
        XCTAssertEqual(report.generationDeltaSeconds ?? 0, 0.0, accuracy: 0.01)
        XCTAssertNil(report.weightLoadDeltaSeconds, "warm run has no weight load mark")
        XCTAssertTrue(report.summaryText.contains("cold vs warm"))
        XCTAssertTrue(report.summaryText.contains("cold="))
        XCTAssertTrue(report.summaryText.contains("warm="))
    }

    func testFlagDefaultsOffAndBenchmarkLabExposesColdWarm() {
        let suite = "LocalInferenceTimingsTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(LocalInferenceTimelineRecorder.flagEnabled(in: defaults), "extra timing marks must stay off by default")
        defaults.set(true, forKey: LocalInferenceTimelineRecorder.flagKey)
        XCTAssertTrue(LocalInferenceTimelineRecorder.flagEnabled(in: defaults))
        let marks = [LocalTimingMark(stage: .modelLoadStart, secondsSinceStart: 0),
                     LocalTimingMark(stage: .firstToken, secondsSinceStart: 1)]
        let cold = LocalTimingSummary(cold: true, marks: marks, infoPrefillSeconds: nil)
        let warm = LocalTimingSummary(cold: false, marks: marks, infoPrefillSeconds: nil)
        let report = LocalBenchmarkLab.coldWarm(input: ColdWarmBenchmarkInput(cold: cold, warm: warm))
        XCTAssertEqual(report.cold.cold, true)
        XCTAssertEqual(report.warm.cold, false)
    }
}

final class CloudRequestDiagnosticsTests: XCTestCase {

    func testReportRecordsRequestedAndServedModelReasoningAndUsage() {
        let response: [String: Any] = [
            "model": "gpt-6.2-sol-2026-12-01",
            "usage": [
                "input_tokens": 120,
                "output_tokens": 34,
                "total_tokens": 154,
                "input_tokens_details": ["cached_tokens": 50],
            ],
        ]
        let report = CloudRequestDiagnostics.report(provider: "chatgpt", requestedModel: "gpt-6.2-sol",
                                                    reasoningSetting: "low", response: response)
        XCTAssertEqual(report.provider, "chatgpt")
        XCTAssertEqual(report.requestedModel, "gpt-6.2-sol")
        XCTAssertEqual(report.servedModel, "gpt-6.2-sol-2026-12-01")
        XCTAssertEqual(report.reasoningSetting, "low")
        XCTAssertEqual(report.usage?.inputTokens, 120)
        XCTAssertEqual(report.usage?.outputTokens, 34)
        XCTAssertEqual(report.usage?.totalTokens, 154)
        XCTAssertEqual(report.usage?.cachedInputTokens, 50)
        let line = report.line
        XCTAssertTrue(line.contains("requested=gpt-6.2-sol"))
        XCTAssertTrue(line.contains("served=gpt-6.2-sol-2026-12-01"))
        XCTAssertTrue(line.contains("reasoning=low"))
        XCTAssertTrue(line.contains("input=120"))
        XCTAssertTrue(line.contains("cached=50"))
    }

    func testMissingServedModelAndUsageFallBackHonestly() {
        let report = CloudRequestDiagnostics.report(provider: "OpenAI (API key)", requestedModel: "gpt-6.2-sol",
                                                    reasoningSetting: "none", response: ["id": "resp_1"])
        XCTAssertEqual(report.servedModel, "gpt-6.2-sol", "falls back to requested model when provider does not report one")
        XCTAssertNil(report.usage)
        XCTAssertTrue(report.line.contains("served=gpt-6.2-sol"))
        XCTAssertTrue(report.line.contains("usage=[not reported]"))
        let noUsage = CloudRequestDiagnostics.report(provider: "chatgpt", requestedModel: "gpt-6.2-sol",
                                                     reasoningSetting: "off", response: ["model": "gpt-6.2-sol", "usage": [String: Any]()])
        XCTAssertNil(noUsage.usage)
    }

    func testSSEParserExtractsCompletedResponseMetadataAndIgnoresContent() {
        let sse = """
        data: {"type":"response.output_text.delta","delta":"secret user reply text"}

        data: {"type":"response.completed","response":{"id":"resp_2","model":"gpt-6.2-sol","usage":{"input_tokens":10,"output_tokens":5,"total_tokens":15}}}

        data: [DONE]

        """
        let report = CloudRequestDiagnostics.report(provider: "ChatGPT (Codex sign-in)", requestedModel: "gpt-6.2-sol",
                                                    reasoningSetting: "none", streamData: Data(sse.utf8))
        XCTAssertEqual(report?.servedModel, "gpt-6.2-sol")
        XCTAssertEqual(report?.usage?.totalTokens, 15)
        XCTAssertEqual(report?.reasoningSetting, "none")
        XCTAssertFalse(report?.line.contains("secret user reply text") ?? true, "diagnostics must never store reply text")
    }

    func testStreamWithoutMetadataProducesNoReport() {
        let sse = "data: {\"type\":\"response.output_text.delta\",\"delta\":\"hi\"}\n\ndata: [DONE]\n\n"
        XCTAssertNil(CloudRequestDiagnostics.report(provider: "chatgpt", requestedModel: "gpt-6.2-sol",
                                                     reasoningSetting: "low", streamData: Data(sse.utf8)))
    }

    func testLocalOnlyModeStillBlocksEveryCloudProvider() {
        for provider in ModelProvider.allCases where provider != .custom {
            let suite = "CloudRequestDiagnosticsTests.\(UUID().uuidString)"
            let defaults = UserDefaults(suiteName: suite)!
            defer { defaults.removePersistentDomain(forName: suite) }
            let storage = PokiStorage(defaults: defaults, appGroupDefaults: defaults, keychainService: suite,
                                      codexService: suite, codexHome: FileManager.default.temporaryDirectory.appendingPathComponent(suite),
                                      pairingFileURL: FileManager.default.temporaryDirectory.appendingPathComponent("\(suite).plist"))
            LocalOnlyGate.setEnabled(true, in: storage)
            XCTAssertNotNil(LocalOnlyGate.refusal(provider: provider.rawValue, storage: storage), "local-only mode must not block only some cloud paths")
            LocalOnlyGate.setEnabled(false, in: storage)
            XCTAssertNil(LocalOnlyGate.refusal(provider: provider.rawValue, storage: storage), "cloud paths stay unchanged when local-only is off")
        }
    }

    func testReasoningSettingReflectsFastNoThinkingAndDefault() {
        func model(_ id: String, provider: String, reasoning: Bool) -> Model {
            Model(id: id, name: id, api: .openAIResponses, provider: provider,
                  baseUrl: "https://api.openai.com/v1", reasoning: reasoning, input: [.text],
                  cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
                  contextWindow: 128_000, maxTokens: 8_192)
        }
        XCTAssertEqual(PiLoop.reasoningSetting(for: model("gpt-6.1-terra", provider: "openai", reasoning: false), thinkingLevel: .off), "none")
        XCTAssertEqual(PiLoop.reasoningSetting(for: model("gpt-6.2-sol", provider: "openai-codex", reasoning: true), thinkingLevel: .low), "low")
        XCTAssertEqual(PiLoop.reasoningSetting(for: model("gpt-6.2-sol", provider: "openai-codex", reasoning: true), thinkingLevel: .off), "off")
    }

    // Turn 22: cloud routing and usage audit diagnostics. Source only; not compiled on Linux.
    func testReportSeparatesVerifiedServerFieldsFromInferredFieldsAndNeverClaimsUnmetered() {
        let response: [String: Any] = [
            "model": "gpt-6.2-sol-2026-12-01",
            "reasoning": ["effort": "low"],
            "usage": ["input_tokens": 10, "output_tokens": 4, "total_tokens": 14],
        ]
        let report = CloudRequestDiagnostics.report(
            provider: "ChatGPT (Codex sign-in)", requestedModel: "gpt-6.2-sol",
            reasoningSetting: "low", response: response, authenticationMethod: "ChatGPT sign-in (Codex OAuth)",
            latencyMs: 812, routingDecision: "Requested gpt-6.2-sol with reasoning low. No automatic model escalation by Poki."
        )
        XCTAssertTrue(report.servedModelVerified)
        XCTAssertTrue(report.confirmedReasoningEffortVerified)
        XCTAssertEqual(report.confirmedReasoningEffort, "low")
        XCTAssertEqual(report.executionLocation, "cloud")
        XCTAssertEqual(report.requestedReasoningEffort, "low")
        XCTAssertEqual(report.authenticationMethod, "ChatGPT sign-in (Codex OAuth)")
        XCTAssertEqual(report.latencyMs, 812)
        XCTAssertTrue(report.verifiedFields.contains("servedModel"))
        XCTAssertTrue(report.verifiedFields.contains("confirmedReasoningEffort"))
        XCTAssertTrue(report.verifiedFields.contains("usage"))
        XCTAssertTrue(report.inferredOrUnavailableFields.contains("meteringStatus"))
        XCTAssertTrue(report.meteringStatus.contains("not verified"))
        XCTAssertTrue(report.usageAllowanceImpact.contains("not reported"))
        XCTAssertTrue(report.routingDecision.contains("No automatic model escalation"))
        XCTAssertTrue(report.escalationHistory.isEmpty)
        XCTAssertTrue(report.fallbackHistory.isEmpty)
        let text = report.detailLines.joined(separator: "\n").lowercased()
        XCTAssertFalse(text.contains("unlimited"))
        XCTAssertFalse(text.contains("instant"))
        XCTAssertFalse(text.contains("unmetered"))
    }

    func testMissingServerFieldsAreMarkedInferredAndFallbackModelIsNotVerified() {
        let report = CloudRequestDiagnostics.report(
            provider: "chatgpt", requestedModel: "gpt-6.2-sol", reasoningSetting: "low",
            response: ["id": "resp_1"], latencyMs: nil
        )
        XCTAssertEqual(report.servedModel, "gpt-6.2-sol", "fallback display keeps the requested model")
        XCTAssertFalse(report.servedModelVerified, "fallback must not be marked verified")
        XCTAssertNil(report.confirmedReasoningEffort)
        XCTAssertFalse(report.confirmedReasoningEffortVerified)
        XCTAssertTrue(report.inferredOrUnavailableFields.contains("servedModel(fallbackToRequested)"))
        XCTAssertTrue(report.inferredOrUnavailableFields.contains("confirmedReasoningEffort"))
        XCTAssertTrue(report.inferredOrUnavailableFields.contains("meteringStatus"))
        XCTAssertEqual(report.meteringStatus, "not verified; provider response does not report billing or allowance")
    }

    func testSubscriptionErrorGuidanceCoversAllDocumentedCodesWithoutBillingSwitch() {
        let cases: [(String, String)] = [
            ("subscription_sharing_usage_limit_exceeded", "429"),
            ("subscription_sharing_usage_unavailable", "503"),
            ("subscription_sharing_unsupported_capability", "400"),
            ("subscription_sharing_route_not_supported", "403"),
            ("subscription_sharing_user_not_eligible", "403"),
        ]
        for (code, status) in cases {
            let guidance = CloudRequestDiagnostics.errorGuidance(code: code)
            XCTAssertTrue(guidance.contains(status), code)
            XCTAssertFalse(guidance.lowercased().contains("instant"), code)
        }
        XCTAssertTrue(CloudRequestDiagnostics.errorGuidance(code: "subscription_sharing_unsupported_capability").contains("error.param"))
        XCTAssertTrue(CloudRequestDiagnostics.errorGuidance(code: "subscription_sharing_usage_limit_exceeded").contains("Usage"))
        XCTAssertTrue(CloudRequestDiagnostics.errorGuidance(code: "subscription_sharing_usage_unavailable").contains("bounded"))
    }

    func testCloudDiagnosticsLogStoresOnlyMetadataAndIgnoresReplyText() {
        let sse = """
        data: {"type":"response.output_text.delta","delta":"private reply text must not appear"}

        data: {"type":"response.completed","response":{"id":"resp_3","model":"gpt-6.2-sol","usage":{"total_tokens":9}}}

        data: [DONE]

        """
        let report = CloudRequestDiagnostics.report(
            provider: "ChatGPT (Codex sign-in)", requestedModel: "gpt-6.1-terra",
            reasoningSetting: "none", streamData: Data(sse.utf8)
        )!
        CloudDiagnosticsLog.shared.clear()
        CloudDiagnosticsLog.shared.append(report)
        let lines = CloudDiagnosticsLog.shared.reportLines()
        XCTAssertEqual(CloudDiagnosticsLog.shared.reports().count, 1)
        XCTAssertTrue(lines.joined(separator: "\n").contains("servedModelVerified=yes"))
        XCTAssertFalse(lines.joined(separator: "\n").contains("private reply text"))
        XCTAssertFalse(lines.joined(separator: "\n").lowercased().contains("unlimited"))
        CloudDiagnosticsLog.shared.clear()
    }
}
