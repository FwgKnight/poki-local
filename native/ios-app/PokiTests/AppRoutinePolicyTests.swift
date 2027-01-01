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
}
