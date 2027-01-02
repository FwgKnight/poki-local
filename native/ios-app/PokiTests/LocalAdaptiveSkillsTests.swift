import XCTest
@testable import Poki

final class LocalAdaptiveSkillsTests: XCTestCase {
    private final class FakeMacroRunner: AdaptiveMacroRunner {
        var calls = 0
        func runMacro(recordID: UUID, check: AdaptiveSkillScreenCheck,
                      environment: AdaptiveSkillEnvironment) throws -> String {
            calls += 1
            return "macro-ok"
        }
    }

    private let environment = AdaptiveSkillEnvironment(
        appBundleID: "com.apple.contacts", appVersion: "27.0", screenID: "contacts.search",
        uiState: .normal, visibleText: "Search", now: Date(timeIntervalSince1970: 1_700_000_000))

    private func makeSkill(recovery: [AdaptiveSkillRecovery] = [],
                           macroID: UUID = UUID()) -> AdaptiveSkill {
        AdaptiveSkill(
            id: "contacts.find-general", name: "Find general by name", version: 3,
            appBundleID: "com.apple.contacts",
            description: "Search a contact by name and open the result",
            preconditions: [AdaptiveSkillPrecondition(appBundleID: "com.apple.contacts",
                                                       requiredScreen: "contacts.search",
                                                       requiredUIState: .normal,
                                                       textContains: "Search")],
            parameters: [AdaptiveSkillParameter(name: "name", type: .string, required: true,
                                                description: "Contact name")],
            steps: [
                AdaptiveSkillStep(id: "type-name", kind: .setText, parameter: "name", note: "Type the name"),
                AdaptiveSkillStep(id: "run-search", kind: .macro, macroRecordID: macroID,
                                  screenCheck: AdaptiveSkillScreenCheck(expectedScreen: "contacts.search",
                                                                        expectedUIState: .normal,
                                                                        textContains: "Search"),
                                  note: "Recorded macro inside the skill"),
            ],
            verification: AdaptiveSkillVerification(expectedText: "Dr Chen", expectedScreen: "contacts.detail",
                                                    expectedUIState: .normal, mustNotContain: "No Results"),
            recovery: recovery,
            compatibility: AdaptiveSkillCompatibility(minimumAppVersion: "26.0", maximumAppVersion: "27.9",
                                                       minimumIOS: "18.0", notes: "Chinese and English UI tested later"),
            confidence: 0.5)
    }

    func testParameterSubstitutionAndTypedValidation() throws {
        XCTAssertEqual(try AdaptiveSkillExecutor.substitute("Find general {{ name }} in Contacts",
                                                             values: ["name": "Dr Chen"]),
                       "Find general Dr Chen in Contacts")
        XCTAssertThrowsError(try AdaptiveSkillExecutor.substitute("Find {{name}}", values: [:])) { error in
            XCTAssertEqual(error as? AdaptiveSkillError, .missingParameter("no value for placeholder name"))
        }
        let macro = FakeMacroRunner()
        let executor = AdaptiveSkillExecutor(
            macroRunner: macro,
            performStep: { _, values, _ in "set:\(values["name"] ?? "")" },
            verifyResult: { _, _, output in output.contains("Dr Chen") })
        var skill = makeSkill()
        let result = try executor.execute(skill: &skill, environment: environment,
                                          parameterValues: ["name": "Dr Chen"])
        XCTAssertTrue(result.output.contains("set:Dr Chen"))
        XCTAssertEqual(result.output.components(separatedBy: "Dr Chen").count - 1, 1,
                       "Parameter value must appear once per use, without extra duplicated text")
        XCTAssertEqual(macro.calls, 1)
    }

    func testPreconditionRefusalSaysWhyAndRecordsNoAttempt() {
        let executor = AdaptiveSkillExecutor(
            macroRunner: FakeMacroRunner(), performStep: { _, _, _ in "ok" },
            verifyResult: { _, _, _ in true })
        var skill = makeSkill()
        let wrongApp = AdaptiveSkillEnvironment(appBundleID: "com.apple.maps", screenID: "contacts.search",
                                                 visibleText: "Search")
        XCTAssertThrowsError(try executor.execute(skill: &skill, environment: wrongApp,
                                                  parameterValues: ["name": "Dr Chen"])) { error in
            guard case .preconditionRefused(let reason)? = error as? AdaptiveSkillError else {
                return XCTFail("Expected precondition refusal, got \(error)")
            }
            XCTAssertTrue(reason.contains("com.apple.maps"))
            XCTAssertTrue(reason.contains("com.apple.contacts"))
        }
        XCTAssertThrowsError(try executor.execute(skill: &skill, environment: environment,
                                                  parameterValues: [:])) { error in
            XCTAssertEqual(error as? AdaptiveSkillError, .missingParameter("missing required parameter name"))
        }
        XCTAssertEqual(skill.stats.attempts, 0)
    }

    func testMacroScreenCheckRefusesBeforeMacroRuns() {
        let macro = FakeMacroRunner()
        let executor = AdaptiveSkillExecutor(
            macroRunner: macro,
            performStep: { _, values, _ in "set:\(values["name"] ?? "")" },
            verifyResult: { _, _, _ in true })
        var skill = makeSkill()
        skill = AdaptiveSkill(
            schemaVersion: skill.schemaVersion, id: skill.id, name: skill.name, version: skill.version,
            appBundleID: skill.appBundleID, description: skill.description,
            preconditions: skill.preconditions, parameters: skill.parameters,
            steps: [AdaptiveSkillStep(id: "bad-macro", kind: .macro, macroRecordID: UUID(),
                                      screenCheck: AdaptiveSkillScreenCheck(expectedScreen: "other.screen",
                                                                            expectedUIState: .normal, textContains: nil))],
            alternatePaths: [], verification: skill.verification, recovery: [],
            knownFailures: [], compatibility: skill.compatibility, confidence: 0.5)
        XCTAssertThrowsError(try executor.execute(skill: &skill, environment: environment,
                                                  parameterValues: ["name": "Dr Chen"])) { error in
            guard case .verificationFailed(let reason)? = error as? AdaptiveSkillError else {
                return XCTFail("Expected failed verification, got \(error)")
            }
            XCTAssertTrue(reason.contains("macroScreenCheckRefused"))
        }
        XCTAssertEqual(macro.calls, 0, "Macro must not run when its screen check fails")
        XCTAssertEqual(skill.stats.failures, 1)
    }

    func testFailedVerificationRefusesAndRecordsFailure() {
        let executor = AdaptiveSkillExecutor(
            macroRunner: FakeMacroRunner(), performStep: { _, values, _ in "set:\(values["name"] ?? "")" },
            verifyResult: { _, _, _ in false })
        var skill = makeSkill()
        XCTAssertThrowsError(try executor.execute(skill: &skill, environment: environment,
                                                  parameterValues: ["name": "Dr Chen"])) { error in
            guard case .verificationFailed(let reason)? = error as? AdaptiveSkillError else {
                return XCTFail("Expected verification failure, got \(error)")
            }
            XCTAssertTrue(reason.contains("verification failed"))
            XCTAssertTrue(reason.contains("Dr Chen"))
        }
        XCTAssertEqual(skill.stats.attempts, 1)
        XCTAssertEqual(skill.stats.failures, 1)
        XCTAssertEqual(skill.stats.successes, 0)
        XCTAssertEqual(skill.stats.successRate, 0)
    }

    func testRecoveryPathTakenWhenPrimaryFails() throws {
        let recoveryStep = AdaptiveSkillStep(id: "recovery-reopen", kind: .custom, literal: "recover")
        let recovery = AdaptiveSkillRecovery(id: "reopen-search", trigger: "primary failed",
                                              steps: [recoveryStep])
        let executor = AdaptiveSkillExecutor(
            macroRunner: FakeMacroRunner(),
            performStep: { step, _, _ in
                if step.id == "type-name" { throw AdaptiveSkillError.stepFailed("tap missed") }
                return "recovered"
            },
            verifyResult: { _, _, output in output.contains("recovered") },
            now: { Date(timeIntervalSince1970: 1_700_000_010) })
        var skill = makeSkill(recovery: [recovery])
        let result = try executor.execute(skill: &skill, environment: environment,
                                          parameterValues: ["name": "Dr Chen"])
        XCTAssertTrue(result.usedRecovery)
        XCTAssertTrue(result.output.contains("recovered"))
        XCTAssertEqual(skill.stats.successes, 1)
        XCTAssertEqual(skill.stats.attempts, 1)
        XCTAssertEqual(skill.history.last?.usedRecovery, true)
    }

    func testSuccessRateUpdatesAndSingleSuccessDoesNotPromote() throws {
        var verifyOutput = true
        let executor = AdaptiveSkillExecutor(
            macroRunner: FakeMacroRunner(),
            performStep: { _, values, _ in "set:\(values["name"] ?? "") Dr Chen" },
            verifyResult: { _, _, _ in verifyOutput },
            now: { Date(timeIntervalSince1970: 1_700_000_000) })
        var skill = makeSkill()
        for _ in 0..<1 {
            _ = try executor.execute(skill: &skill, environment: environment,
                                     parameterValues: ["name": "Dr Chen"])
        }
        XCTAssertEqual(skill.stats.attempts, 1)
        XCTAssertEqual(skill.stats.successRate, 1.0)
        XCTAssertFalse(AdaptiveSkillPromotionRule.canPromote(skill), "One success never promotes a skill")
        for _ in 0..<2 {
            _ = try executor.execute(skill: &skill, environment: environment,
                                     parameterValues: ["name": "Dr Chen"])
        }
        XCTAssertEqual(skill.stats.attempts, 3)
        XCTAssertEqual(skill.stats.successRate, 1.0)
        XCTAssertTrue(AdaptiveSkillPromotionRule.canPromote(skill))
        verifyOutput = false
        XCTAssertThrowsError(try executor.execute(skill: &skill, environment: environment,
                                                  parameterValues: ["name": "Dr Chen"]))
        XCTAssertEqual(skill.stats.attempts, 4)
        XCTAssertEqual(skill.stats.successes, 3)
        XCTAssertEqual(skill.stats.failures, 1)
        XCTAssertEqual(skill.stats.successRate, 0.75, accuracy: 0.0001)
        XCTAssertEqual(skill.confidence, 0.75, accuracy: 0.0001)
        XCTAssertEqual(skill.stats.consecutiveSuccesses, 0)
        XCTAssertFalse(AdaptiveSkillPromotionRule.canPromote(skill))
        XCTAssertEqual(skill.history.count, 4)
    }

    func testInvalidSkillAndCompatibilityRefusal() {
        let executor = AdaptiveSkillExecutor(
            macroRunner: FakeMacroRunner(), performStep: { _, _, _ in "ok" },
            verifyResult: { _, _, _ in true })
        var skill = makeSkill()
        let future = AdaptiveSkillEnvironment(appBundleID: "com.apple.contacts", appVersion: "28.0",
                                               screenID: "contacts.search", visibleText: "Search")
        XCTAssertThrowsError(try executor.execute(skill: &skill, environment: future,
                                                  parameterValues: ["name": "Dr Chen"])) { error in
            guard case .preconditionRefused(let reason)? = error as? AdaptiveSkillError else {
                return XCTFail("Expected compatibility refusal, got \(error)")
            }
            XCTAssertTrue(reason.contains("outside skill compatibility"))
        }
        XCTAssertFalse(LocalAdaptiveSkillFlags.enabled(in: UserDefaults(suiteName: "LocalAdaptiveSkillsTests-\(UUID().uuidString)")!))
    }

    private func copySkill(_ skill: AdaptiveSkill, version: Int, name: String? = nil) -> AdaptiveSkill {
        AdaptiveSkill(schemaVersion: skill.schemaVersion, id: skill.id, name: name ?? skill.name,
                      version: version, appBundleID: skill.appBundleID, description: skill.description,
                      preconditions: skill.preconditions, parameters: skill.parameters, steps: skill.steps,
                      alternatePaths: skill.alternatePaths, verification: skill.verification,
                      recovery: skill.recovery, knownFailures: skill.knownFailures,
                      compatibility: skill.compatibility, confidence: skill.confidence,
                      stats: skill.stats, history: skill.history)
    }

    func testAdaptiveSkillSaveLoadVersionBumpAndRollbackSurviveRestart() throws {
        let persistence = InMemoryMemoryPersistence()
        let fixed = Date(timeIntervalSince1970: 1_700_000_000)
        let store = LocalMemoryStore(persistence: persistence, now: { fixed })
        try store.reload()
        let skillStore = LocalAdaptiveSkillStore(store: store, now: { fixed })
        let v3 = makeSkill()
        let saved = try skillStore.save(v3)
        XCTAssertEqual(saved.format, AdaptiveSkillStoredPayload.currentFormat)
        XCTAssertEqual(saved.compatibility.maximumAppVersion, "27.9")
        XCTAssertEqual(try skillStore.load(id: v3.id)?.version, 3)
        XCTAssertEqual(try skillStore.loadAll().map(\.version), [3])
        XCTAssertEqual(store.records.filter { $0.kind == .skill }.count, 1)
        XCTAssertTrue(store.records[0].tags.contains(LocalAdaptiveSkillStore.adaptiveTag))

        // Restart: a new store object reads the same versioned knowledge data.
        try store.reload()
        let afterRestart = LocalAdaptiveSkillStore(store: store, now: { fixed })
        let loaded = try afterRestart.load(id: v3.id)
        XCTAssertEqual(loaded?.version, 3)
        XCTAssertEqual(loaded?.compatibility.minimumAppVersion, "26.0")
        XCTAssertEqual(loaded?.compatibility.maximumAppVersion, "27.9")
        XCTAssertEqual(loaded?.compatibility.minimumIOS, "18.0")

        // Version bump keeps the older version in the skill's own record history.
        let v4 = copySkill(v3, version: 4, name: "Find general by name v4")
        try afterRestart.save(v4, reason: "new screen label")
        try store.reload()
        let afterBump = LocalAdaptiveSkillStore(store: store, now: { fixed })
        XCTAssertEqual(try afterBump.load(id: v3.id)?.version, 4)
        XCTAssertTrue(try afterBump.revisions(id: v3.id).contains { revision in
            revision.version == 3 && revision.compatibility.maximumAppVersion == "27.9"
        })
        XCTAssertEqual(store.records.filter { $0.kind == .skill }.count, 1)

        // Rollback restores version 3 and keeps version 4 in history. Nothing is dropped.
        let rolledBack = try afterBump.rollback(id: v3.id, toVersion: 3, reason: "label was wrong")
        XCTAssertEqual(rolledBack.version, 3)
        try store.reload()
        let afterRollback = LocalAdaptiveSkillStore(store: store, now: { fixed })
        XCTAssertEqual(try afterRollback.load(id: v3.id)?.version, 3)
        XCTAssertTrue(try afterRollback.revisions(id: v3.id).contains { $0.version == 4 })
        XCTAssertEqual(store.records.count, 1)
        XCTAssertThrowsError(try afterRollback.rollback(id: v3.id, toVersion: 1)) { error in
            XCTAssertEqual(error as? AdaptiveSkillStoreError,
                           .versionNotFound(skillID: v3.id, version: 1))
        }
        XCTAssertNil(try afterRollback.load(id: "missing-skill"))
    }
}
