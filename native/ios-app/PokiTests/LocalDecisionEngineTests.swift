import XCTest
@testable import Poki

final class LocalDecisionEngineTests: XCTestCase {
    private final class Counters {
        var light = 0
        var strong = 0
        var cloud = 0
        var outcomes: [DecisionOutcome] = []
    }

    private let screen = RecognizedScreen(appBundleID: "com.apple.contacts", screenID: "contacts.list",
                                          uiState: .normal, visibleText: "Contacts", confidence: 0.95)

    private func engine(counters: Counters, skill: DecisionSkillMatch? = nil,
                        routineOutput: DecisionRoutineOutput? = nil,
                        verify: @escaping (String) -> Bool = { _ in true },
                        light: DecisionModelReply = DecisionModelReply(handled: false, verified: false, text: "", evidence: "light unsure"),
                        strong: DecisionModelReply = DecisionModelReply(handled: false, verified: false, text: "", evidence: "strong unsure"),
                        cloud: DecisionModelReply? = nil) -> LocalDecisionEngine {
        LocalDecisionEngine(
            readAppState: { "foreground com.apple.contacts" },
            recognizeScreen: { _ in self.screen },
            appKnowledge: { _, _ in nil },
            matchVerifiedSkill: { _, _ in skill },
            runRoutine: { _, _, _ in routineOutput ?? DecisionRoutineOutput(succeeded: false, output: "", evidence: "no routine") },
            verifyResult: { output, _ in verify(output) },
            callLocalModel: { tier, _, _ in
                if tier == .light {
                    counters.light += 1
                    return light
                }
                counters.strong += 1
                return strong
            },
            callCloudModel: { _, _, _ in
                counters.cloud += 1
                return cloud ?? DecisionModelReply(handled: false, verified: false, text: "", evidence: "cloud unsure")
            },
            recordOutcome: { counters.outcomes.append($0) },
            now: { Date(timeIntervalSince1970: 1_700_000_000) })
    }

    func testVerifiedSkillCoversCaseWithZeroModelCalls() {
        let counters = Counters()
        let match = DecisionSkillMatch(skillID: "find-contact", name: "Find contact by name",
                                       verified: true, adaptive: false, expectedOutcome: "Found Dr Chen")
        let engine = engine(counters: counters, skill: match,
                            routineOutput: DecisionRoutineOutput(succeeded: true, output: "Found Dr Chen",
                                                                 evidence: "verified routine ran"))
        let result = engine.decide(DecisionContext(mode: .localWithCloudFallback, userRequest: "Find Dr Chen",
                                                    appBundleID: "com.apple.contacts", screenID: "contacts.list",
                                                    cloudIsWorthIt: true, allowAdaptiveRoutine: true))
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.handledBy, .matchVerifiedSkill)
        XCTAssertEqual(result.modelCalls, 0, "Verified routine must skip every model call")
        XCTAssertEqual(counters.light + counters.strong + counters.cloud, 0)
        XCTAssertFalse(result.usedCloud)
        let levels = result.evidence.map { $0.level }
        XCTAssertTrue(levels.contains(.readAppState))
        XCTAssertTrue(levels.contains(.recognizeScreen))
        XCTAssertTrue(levels.contains(.matchVerifiedSkill))
        XCTAssertTrue(levels.contains(.runRoutine))
        XCTAssertTrue(levels.contains(.verifyResult))
        XCTAssertEqual(levels.last, .recordOutcome)
        XCTAssertTrue(result.evidence.allSatisfy { $0.durationMs >= 0 })
        XCTAssertEqual(counters.outcomes.count, 1)
    }

    func testUnverifiedSkillDoesNotRun() {
        let counters = Counters()
        let match = DecisionSkillMatch(skillID: "unverified", name: "Unverified skill",
                                       verified: false, adaptive: false, expectedOutcome: "anything")
        let engine = engine(counters: counters, skill: match,
                            light: DecisionModelReply(handled: true, verified: true, text: "light ok", evidence: "light handled"))
        let result = engine.decide(DecisionContext(mode: .localOnly, userRequest: "do it", appBundleID: nil,
                                                    screenID: nil, cloudIsWorthIt: false, allowAdaptiveRoutine: true))
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.handledBy, .lightLocalModel)
        XCTAssertEqual(result.modelCalls, 1)
        XCTAssertEqual(counters.light, 1)
        XCTAssertEqual(counters.strong, 0)
    }

    func testLightThenStrongLocalModelOrderAndEvidence() {
        let counters = Counters()
        let engine = engine(counters: counters,
                            light: DecisionModelReply(handled: false, verified: false, text: "", evidence: "light unsure"),
                            strong: DecisionModelReply(handled: true, verified: true, text: "strong ok", evidence: "strong handled"))
        let result = engine.decide(DecisionContext(mode: .localOnly, userRequest: "hard case", appBundleID: nil,
                                                    screenID: nil, cloudIsWorthIt: true, allowAdaptiveRoutine: true))
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.handledBy, .strongLocalModel)
        XCTAssertEqual(result.modelCalls, 2)
        XCTAssertEqual(counters.light, 1)
        XCTAssertEqual(counters.strong, 1)
        XCTAssertEqual(counters.cloud, 0)
        XCTAssertTrue(result.evidence.contains { $0.level == .lightLocalModel && !$0.handled })
        XCTAssertTrue(result.evidence.contains { $0.level == .strongLocalModel && $0.handled })
    }

    func testCloudRefusedWhenModeDoesNotAllowOrNotWorthIt() {
        let counters = Counters()
        let engine = engine(counters: counters,
                            cloud: DecisionModelReply(handled: true, verified: true, text: "cloud ok", evidence: "cloud handled"))
        let localOnly = engine.decide(DecisionContext(mode: .localOnly, userRequest: "unsure", appBundleID: nil,
                                                       screenID: nil, cloudIsWorthIt: true, allowAdaptiveRoutine: true))
        XCTAssertFalse(localOnly.succeeded)
        XCTAssertNil(localOnly.handledBy)
        XCTAssertEqual(counters.cloud, 0)
        XCTAssertFalse(localOnly.usedCloud)
        XCTAssertEqual(localOnly.modelCalls, 2)
        XCTAssertTrue(localOnly.reason.contains("cloud not allowed by mode"))

        let notWorth = engine.decide(DecisionContext(mode: .localWithCloudFallback, userRequest: "unsure", appBundleID: nil,
                                                      screenID: nil, cloudIsWorthIt: false, allowAdaptiveRoutine: true))
        XCTAssertFalse(notWorth.succeeded)
        XCTAssertEqual(counters.cloud, 0)
        XCTAssertTrue(notWorth.reason.contains("cloud not worth it"))
    }

    func testCloudAllowedAndWorthItHandlesCase() {
        let counters = Counters()
        let engine = engine(counters: counters,
                            cloud: DecisionModelReply(handled: true, verified: true, text: "cloud ok", evidence: "cloud handled"))
        let result = engine.decide(DecisionContext(mode: .localWithCloudFallback, userRequest: "unsure",
                                                    appBundleID: nil, screenID: nil, cloudIsWorthIt: true,
                                                    allowAdaptiveRoutine: true))
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.handledBy, .cloudModel)
        XCTAssertTrue(result.usedCloud)
        XCTAssertEqual(counters.cloud, 1)
        XCTAssertEqual(result.modelCalls, 2, "Only local model attempts count in modelCalls; cloud is tracked separately")
    }

    func testUnknownScreenStopsWithReason() {
        let counters = Counters()
        let engine = LocalDecisionEngine(
            readAppState: { nil }, recognizeScreen: { _ in nil }, appKnowledge: { _, _ in nil },
            matchVerifiedSkill: { _, _ in nil },
            runRoutine: { _, _, _ in DecisionRoutineOutput(succeeded: false, output: "", evidence: "") },
            verifyResult: { _, _ in false },
            callLocalModel: { _, _, _ in counters.light += 1; return DecisionModelReply(handled: false, verified: false, text: "", evidence: "") },
            recordOutcome: { counters.outcomes.append($0) })
        let result = engine.decide(DecisionContext(mode: .localOnly, userRequest: "x", appBundleID: nil,
                                                    screenID: nil, cloudIsWorthIt: false, allowAdaptiveRoutine: true))
        XCTAssertFalse(result.succeeded)
        XCTAssertEqual(result.reason, "screen not recognized")
        XCTAssertEqual(counters.light, 0)
    }
}
