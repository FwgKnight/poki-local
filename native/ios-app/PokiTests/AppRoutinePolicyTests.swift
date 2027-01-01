import XCTest
import PokiCore
@testable import Poki

final class AppRoutinePolicyTests: XCTestCase {
    private func skill(app: String? = "com.example.game",
                       stepApp: String? = "com.example.game",
                       params: [String: String] = [:],
                       failures: Int = 0,
                       secret: Bool = false) -> Skill {
        Skill(name: "Start game", description: "", app: app,
              steps: [SkillStep(action: ["tap": "Continue"], app: stepApp, secret: secret)],
              params: params, expect: [], read: [], runs: 0, ok: 0,
              failuresInARow: failures, lastStop: nil, lastMs: nil,
              savedBy: "owner", created: Date(), updated: Date())
    }

    func testObservedProfilesAreLocalAndDeduplicated() throws {
        let domain = "poki-local-observed-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        XCTAssertTrue(ObservedAppProfiles.ids(defaults: defaults).isEmpty)
        ObservedAppProfiles.record("com.example.game", defaults: defaults)
        ObservedAppProfiles.record("com.example.game", defaults: defaults)
        ObservedAppProfiles.record("com.apple.springboard", defaults: defaults)
        ObservedAppProfiles.record("not a bundle", defaults: defaults)
        XCTAssertEqual(ObservedAppProfiles.ids(defaults: defaults), ["com.example.game"])
        XCTAssertFalse(AppRoutinePolicy.permits("com.example.game", defaults: defaults))
    }

    func testExactAppOnly() {
        XCTAssertTrue(AppRoutinePolicy.eligible(skill(), bundle: "com.example.game"))
        XCTAssertFalse(AppRoutinePolicy.eligible(skill(), bundle: "com.other.game"))
        XCTAssertFalse(AppRoutinePolicy.eligible(skill(app: nil), bundle: "com.example.game"))
        XCTAssertFalse(AppRoutinePolicy.eligible(skill(stepApp: "com.example.other"), bundle: "com.example.game"))
    }

    func testParametersSecretsAndStaleSkillsNeedReview() {
        XCTAssertFalse(AppRoutinePolicy.eligible(skill(params: ["text_1": "example"]), bundle: "com.example.game"))
        XCTAssertFalse(AppRoutinePolicy.eligible(skill(secret: true), bundle: "com.example.game"))
        XCTAssertFalse(AppRoutinePolicy.eligible(skill(failures: 2), bundle: "com.example.game"))
    }

    func testPlaybackIsOptInPerBundle() throws {
        let domain = "poki-local-profile-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        XCTAssertFalse(AppRoutinePolicy.permits("com.example.a", defaults: defaults))
        defaults.set(true, forKey: AppRoutinePolicy.key("com.example.a", "playback"))
        XCTAssertTrue(AppRoutinePolicy.permits("com.example.a", defaults: defaults))
        XCTAssertFalse(AppRoutinePolicy.permits("com.example.b", defaults: defaults))
    }

    func testDeterministicScopeRestoresPreviousValue() async {
        XCTAssertFalse(AppRoutinePolicy.deterministic)
        await AppRoutinePolicy.$deterministic.withValue(true) {
            XCTAssertTrue(AppRoutinePolicy.deterministic)
            XCTAssertNil(QuickFixes.decider)
        }
        XCTAssertFalse(AppRoutinePolicy.deterministic)
    }

    func testWorkflowRecognizesOnlyMatchingAppAndAllMarkers() {
        var workflow = AppWorkflow()
        workflow.stages = [
            .init(title: "Guild", markers: "Guild\nSelect map", skill: "Select map"),
            .init(title: "Report", markers: "Battle report\nContinue", skill: "Close reports")
        ]
        XCTAssertTrue(workflow.valid)
        XCTAssertEqual(workflow.matches(screen: "GUILD Select Map", app: "game", bundle: "game"), [0])
        XCTAssertEqual(workflow.matches(screen: "Guild", app: "game", bundle: "game"), [])
        XCTAssertEqual(workflow.matches(screen: "Battle report Continue", app: "other", bundle: "game"), [])
        XCTAssertEqual(workflow.matches(screen: "Guild Select map Battle report Continue", app: "game", bundle: "game"), [0, 1])
        XCTAssertEqual(workflow.matches(screen: nil, app: "game", bundle: "game"), [])
    }

    func testWorkflowLimitsAndPersistenceArePerApp() throws {
        let domain = "workflow-test-" + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        var workflow = AppWorkflow()
        workflow.stages = [
            .init(title: "Map", markers: "Choose map", skill: "Open map"),
            .init(title: "Results", markers: "Battle report", skill: "Dismiss report")
        ]
        workflow.repeats = 0
        XCTAssertTrue(workflow.valid)
        workflow.save("game-a", defaults: defaults)
        XCTAssertEqual(AppWorkflow.load("game-a", defaults: defaults), workflow)
        XCTAssertFalse(AppWorkflow.load("game-b", defaults: defaults).valid)
        workflow.pollSeconds = 1
        XCTAssertFalse(workflow.valid)
        workflow.pollSeconds = 10
        workflow.maxMinutes = 121
        XCTAssertFalse(workflow.valid)
        workflow.maxMinutes = 30
        workflow.loopStart = 1
        XCTAssertFalse(workflow.valid)
        workflow.loopStart = 0
        workflow.stages[0].markers = " "
        XCTAssertFalse(workflow.valid)
    }
}
