import XCTest
@testable import Poki

// Turn 13 tests for local UI support logic. Foundation only, no UIKit; not compiled on Linux.
final class LocalAIWiringTests: XCTestCase {

    private func isolatedDefaults(_ name: String = #function) -> (String, UserDefaults) {
        let suite = "LocalAIWiringTests.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (suite, defaults)
    }

    func testNewUIFlagsDefaultOff() {
        let (suite, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(LocalUIFlags.confirmSheetEnabled(in: defaults))
        XCTAssertFalse(LocalUIFlags.mathSplitAnswerEnabled(in: defaults))
        defaults.set(true, forKey: LocalUIFlags.confirmSheetKey)
        XCTAssertTrue(LocalUIFlags.confirmSheetEnabled(in: defaults))
        defaults.set(true, forKey: LocalUIFlags.mathSplitAnswerKey)
        XCTAssertTrue(LocalUIFlags.mathSplitAnswerEnabled(in: defaults))
    }

    func testFlagListShowsEveryFeatureWithDefaultOff() {
        let (suite, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let rows = LocalFlagList.current(in: defaults)
        let ids = Set(rows.map(\.id))
        for key in [LocalLatencyFlags.keepResidentKey, LocalLatencyFlags.kvReuseKey,
                    LocalLatencyFlags.templateCacheKey, LocalLatencyFlags.warmupAtLaunchKey,
                    LocalInferenceTimelineRecorder.flagKey, LocalUIFlags.confirmSheetKey,
                    LocalUIFlags.mathSplitAnswerKey] {
            XCTAssertTrue(ids.contains(key), "missing flag row \(key)")
            let row = rows.first { $0.id == key }
            XCTAssertEqual(row?.isOn, false, "\(key) must show off by default")
        }
        XCTAssertEqual(rows.first { $0.id == "math.route" }?.isOn, true, "existing math route stays visible as on")
        defaults.set(true, forKey: LocalLatencyFlags.keepResidentKey)
        let after = LocalFlagList.current(in: defaults)
        XCTAssertEqual(after.first { $0.id == LocalLatencyFlags.keepResidentKey }?.isOn, true)
    }

    func testSettingsStatusAutomaticDefaultAndManualChoice() {
        let (suite, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let automatic = LocalAISettings.status(defaults: defaults, choiceName: "Qwen 3.5 2B",
                                               choiceRevision: "674aaa7240b9", choiceBytes: 1_722_271_785,
                                               ready: true, storedBytes: 1_722_271_785)
        XCTAssertEqual(automatic.contextTitle, "Automatic")
        XCTAssertTrue(automatic.deviceOnlyLine.contains("Runs on this device only"))
        XCTAssertTrue(automatic.deviceOnlyLine.contains("Nothing you type is sent to a network"))
        XCTAssertEqual(automatic.modelName, "Qwen 3.5 2B")
        XCTAssertEqual(automatic.storageText, LocalAISettings.storageText(bytes: 1_722_271_785))
        XCTAssertTrue(automatic.contextSummary.contains("Total"))
        XCTAssertTrue(automatic.contextReason.contains("automatic"))
        XCTAssertFalse(automatic.flags.first { $0.id == LocalLatencyFlags.warmupAtLaunchKey }?.isOn ?? true)

        LocalContextSetting.tokens8192.save(to: defaults)
        let manual = LocalAISettings.status(defaults: defaults, choiceName: "Qwen 3.5 2B", ready: false)
        XCTAssertEqual(manual.contextTitle, "8,192")
        XCTAssertTrue(manual.contextReason.contains("manual"))
        XCTAssertEqual(LocalContextSetting.load(from: defaults), .tokens8192)
        XCTAssertTrue(LocalFlagList.current(in: defaults).first { $0.id == "poki.local.context.setting" }?.isOn ?? false)
    }

    func testApprovalConfirmationShowsExactActionArgumentsAndChoices() {
        let expiry = Date(timeIntervalSince1970: 1_800_000_000)
        let details = LocalApprovalConfirmation.from(
            id: "a1", app: "Messages",
            summary: "Send “On my way!” to Mom",
            reason: "send message: to=Mom, text=On my way!", expires: expiry)
        XCTAssertEqual(details.action, "Send “On my way!” to Mom")
        XCTAssertEqual(details.app, "Messages")
        XCTAssertEqual(details.arguments, "send message: to=Mom, text=On my way!")
        XCTAssertEqual(details.expires, expiry)
        XCTAssertTrue(details.lines.contains("Action: Send “On my way!” to Mom"))
        XCTAssertTrue(details.lines.contains("Arguments: send message: to=Mom, text=On my way!"))
        let empty = LocalApprovalConfirmation.from(id: "a2", app: "", summary: "Tap “Done”", reason: "  ", expires: nil)
        XCTAssertEqual(empty.app, "Unknown app")
        XCTAssertEqual(empty.arguments, "No extra arguments were reported.")
    }

    func testMathPresentationKeepsEngineAnswerAndModelTextApart() {
        let result = MathResult(input: "14 x 93?", exactValue: "1302", decimalValue: "1302",
                                working: ["14×93 = 1302", "Checked: yes"], verified: true,
                                kind: .arithmetic, exact: true)
        let engineOnly = LocalMathPresentation.engineOnly(expression: "14 x 93?", result: result)
        XCTAssertEqual(engineOnly.route, "engine")
        XCTAssertTrue(engineOnly.engineAnswer?.contains("1302") ?? false)
        XCTAssertNil(engineOnly.modelText)
        XCTAssertTrue(engineOnly.renderedText.contains("Engine answer:"))
        XCTAssertTrue(engineOnly.renderedText.contains("Model text: (none)"))

        let both = LocalMathPresentation.both(expression: "14 x 93?", resultText: "1302", modelText: "The answer is 1292.")
        XCTAssertEqual(both.route, "engine+model")
        let text = both.renderedText
        let engineRange = text.range(of: "Engine answer:")
        let modelRange = text.range(of: "Model text:")
        XCTAssertNotNil(engineRange)
        XCTAssertNotNil(modelRange)
        if let engineRange, let modelRange {
            XCTAssertLessThan(engineRange.lowerBound, modelRange.lowerBound)
            let enginePart = String(text[engineRange.lowerBound..<modelRange.lowerBound])
            XCTAssertTrue(enginePart.contains("1302"))
            XCTAssertFalse(enginePart.contains("1292"), "model text must not be inside the engine block")
            let modelPart = String(text[modelRange.lowerBound...])
            XCTAssertTrue(modelPart.contains("1292"))
            XCTAssertFalse(modelPart.contains("1302"), "engine answer must not be inside the model block")
        }
    }

    @MainActor
    func testDiagnosticsStoreFormatsPromptCapacityTimelineAndMath() {
        let store = LocalRequestDiagnosticsStore()
        XCTAssertTrue(store.promptTokenRows().first?.contains("No prompt token record") ?? false)
        XCTAssertTrue(store.capacityLines().first?.contains("No capacity decision") ?? false)
        XCTAssertTrue(store.timelineLines().first?.contains("No timing record") ?? false)
        XCTAssertTrue(store.mathLines().first?.contains("No math route") ?? false)

        let diagnostic = LocalPromptDiagnostic(
            parts: [LocalPromptPartDiagnostic(name: "instructions", bytes: 120, tokens: 30, included: true),
                    LocalPromptPartDiagnostic(name: "history", bytes: 900, tokens: 220, included: false)],
            totalTokens: 250, budget: 3584, rebuildCount: 1, removed: ["history"],
            outcome: "ok", largestPart: "history", toolNames: ["do", "look"], requiresInitialTool: false)
        store.recordPrompt(diagnostic)
        let rows = store.promptTokenRows()
        XCTAssertTrue(rows.contains("part | bytes | tokens | included"))
        XCTAssertTrue(rows.contains("instructions | 120 | 30 | yes"))
        XCTAssertTrue(rows.contains("history | 900 | 220 | no"))
        XCTAssertTrue(rows.contains("total=250 budget=3584 outcome=ok rebuilds=1"))

        let limits = LocalContextLimits(totalCapacity: 8_192, reservedOutputTokens: 768, modelMaxTokens: 32_768, backendMaxTokens: 32_768, isAutomatic: true)
        let decision = LocalCapacityDecision(limits: limits, reason: "automatic: largest capacity within memory safety",
                                             changed: false, settingsTitle: "Automatic", diagnostic: "context=8192")
        store.recordCapacity(decision)
        XCTAssertTrue(store.capacityLines().contains("Setting: Automatic"))
        XCTAssertTrue(store.capacityLines().contains("Chosen capacity: 8192 tokens (input 7424, output reserve 768)"))
        XCTAssertTrue(store.capacityLines().contains("Why: automatic: largest capacity within memory safety"))

        let marks = [
            LocalTimingMark(stage: .modelLoadStart, secondsSinceStart: 0),
            LocalTimingMark(stage: .backendInitStart, secondsSinceStart: 0.01),
            LocalTimingMark(stage: .backendInitEnd, secondsSinceStart: 0.02),
            LocalTimingMark(stage: .prefillStart, secondsSinceStart: 0.05),
            LocalTimingMark(stage: .firstToken, secondsSinceStart: 0.25),
            LocalTimingMark(stage: .generationEnd, secondsSinceStart: 0.75),
        ]
        store.recordTimeline(LocalTimingSummary(cold: true, marks: marks, infoPrefillSeconds: 0.2))
        let timeline = store.timelineLines()
        XCTAssertTrue(timeline.contains("backendInit: 10.0 ms"))
        XCTAssertTrue(timeline.contains("prefill: 200.0 ms"))
        XCTAssertTrue(timeline.contains("firstToken: 250.0 ms"))
        XCTAssertTrue(timeline.contains("generation: 500.0 ms"))
        XCTAssertTrue(timeline.contains { $0.contains("modelLoad: n/a ms") }, "missing marks stay n/a")

        let math = LocalMathPresentation.engineOnly(expression: "14 x 93?",
            result: MathResult(input: "14 x 93?", exactValue: "1302", decimalValue: "1302",
                               working: ["14×93 = 1302", "Checked: yes"], verified: true,
                               kind: .arithmetic, exact: true))
        store.recordMath(math)
        XCTAssertTrue(store.mathLines().contains("Math route: engine"))
        XCTAssertTrue(store.mathLines().contains("Expression: 14 x 93?"))
        XCTAssertTrue(store.mathLines().contains("Engine answer:"))
        store.clear()
        XCTAssertTrue(store.mathLines().first?.contains("No math route") ?? false)
    }
}
