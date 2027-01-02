import Foundation
import XCTest
@testable import Poki

final class LocalOperatingModeTests: XCTestCase {
    private func freshDefaults() -> UserDefaults {
        let suite = "LocalOperatingModeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    private func expected() -> [LocalOperatingMode: (Bool, LocalModelChoicePreference, Int, Bool, Bool, Bool, LocalVerificationLevel)] {
        [
            .automatic: (true, .balanced, 4096, false, false, false, .standard),
            .localOnly: (false, .localFirst, 4096, false, false, true, .standard),
            .hybrid: (true, .localFirst, 4096, false, false, false, .standard),
            .cloudPreferred: (true, .cloudFirst, 4096, false, false, false, .standard),
            .maximumSpeed: (true, .fastest, 2048, false, false, false, .low),
            .maximumAccuracy: (true, .mostAccurate, 8192, false, false, true, .strict),
            .batterySaver: (false, .smallestLocal, 2048, false, false, true, .standard),
            .learning: (true, .balanced, 4096, true, false, false, .standard),
            .benchmark: (true, .balanced, 4096, false, true, true, .strict),
            .experimental: (false, .localFirst, 4096, true, true, false, .standard),
            .cleanSlate: (false, .localFirst, 2048, false, false, true, .standard),
        ]
    }

    func testDefaultModeIsAutomaticAndFlagDefaultsOff() {
        let defaults = freshDefaults()
        XCTAssertFalse(LocalOperatingModesFlags.enabled(in: defaults))
        XCTAssertEqual(LocalOperatingModeStore.currentMode(in: defaults), .automatic)
        let policy = LocalOperatingModeStore.policy(in: defaults)
        XCTAssertEqual(policy.mode, .automatic)
        XCTAssertTrue(policy.cloudAllowed)
        XCTAssertEqual(policy.modelPreference, .balanced)
        XCTAssertEqual(policy.contextCeiling, 4096)
        XCTAssertFalse(policy.learningEnabled)
        XCTAssertFalse(policy.benchmarkEnabled)
        XCTAssertFalse(policy.deterministicFirst)
        XCTAssertEqual(policy.verification, .standard)
        // A stored mode stays inactive while the flag is off.
        LocalOperatingModeStore.setMode(.localOnly, in: defaults)
        XCTAssertEqual(LocalOperatingModeStore.currentMode(in: defaults), .automatic)
        defaults.set(true, forKey: LocalOperatingModesFlags.enabledKey)
        XCTAssertEqual(LocalOperatingModeStore.currentMode(in: defaults), .localOnly)
    }

    func testEveryModeMapsAllControlledSettings() {
        XCTAssertEqual(LocalOperatingMode.allCases.count, 12)
        XCTAssertEqual(Set(LocalOperatingMode.allCases.map { $0.displayName }).count, 12)
        let table = expected()
        XCTAssertEqual(table.count, 11, "Custom is tested with explicit overrides below")
        for mode in LocalOperatingMode.allCases where mode != .custom {
            let policy = LocalOperatingModePolicy.policy(for: mode)
            guard let row = table[mode] else { return XCTFail("missing expected row for \(mode)") }
            XCTAssertEqual(policy.mode, mode)
            XCTAssertEqual(policy.cloudAllowed, row.0, "cloud flag for \(mode)")
            XCTAssertEqual(policy.modelPreference, row.1, "model preference for \(mode)")
            XCTAssertEqual(policy.contextCeiling, row.2, "context ceiling for \(mode)")
            XCTAssertEqual(policy.learningEnabled, row.3, "learning for \(mode)")
            XCTAssertEqual(policy.benchmarkEnabled, row.4, "benchmark for \(mode)")
            XCTAssertEqual(policy.deterministicFirst, row.5, "deterministic-first for \(mode)")
            XCTAssertEqual(policy.verification, row.6, "verification for \(mode)")
        }
        // Storing each mode round-trips one single value.
        let defaults = freshDefaults()
        defaults.set(true, forKey: LocalOperatingModesFlags.enabledKey)
        for mode in LocalOperatingMode.allCases {
            LocalOperatingModeStore.setMode(mode, in: defaults)
            XCTAssertEqual(LocalOperatingModeStore.currentMode(in: defaults), mode)
            XCTAssertEqual(defaults.string(forKey: LocalOperatingModesFlags.modeKey), mode.rawValue)
        }
    }

    func testCustomModeUsesExplicitOverrides() {
        let values = LocalOperatingModeOverrides(
            cloudAllowed: true, modelPreference: .mostAccurate, contextCeiling: 16384,
            learningEnabled: true, benchmarkEnabled: true, deterministicFirst: true, verification: .strict)
        let policy = LocalOperatingModePolicy.policy(for: .custom, overrides: values)
        XCTAssertEqual(policy.mode, .custom)
        XCTAssertEqual(policy.cloudAllowed, true)
        XCTAssertEqual(policy.modelPreference, .mostAccurate)
        XCTAssertEqual(policy.contextCeiling, 16384)
        XCTAssertEqual(policy.learningEnabled, true)
        XCTAssertEqual(policy.benchmarkEnabled, true)
        XCTAssertEqual(policy.deterministicFirst, true)
        XCTAssertEqual(policy.verification, .strict)
        // Defaults are conservative and still refuse cloud.
        let fallback = LocalOperatingModePolicy.policy(for: .custom)
        XCTAssertFalse(fallback.cloudAllowed)
        XCTAssertEqual(fallback.cloudDecision(provider: "openai").refusedReason?.contains("Nothing was sent."), true)
        let defaults = freshDefaults()
        defaults.set(true, forKey: LocalOperatingModesFlags.enabledKey)
        LocalOperatingModeStore.setMode(.custom, in: defaults)
        LocalOperatingModeStore.setOverrides(values, in: defaults)
        XCTAssertEqual(LocalOperatingModeStore.policy(in: defaults), policy)
    }

    func testLocalOnlyRefusesEveryCloudPathWithPlainMessage() {
        let defaults = freshDefaults()
        defaults.set(true, forKey: LocalOperatingModesFlags.enabledKey)
        LocalOperatingModeStore.setMode(.localOnly, in: defaults)
        let policy = LocalOperatingModeStore.policy(in: defaults)
        XCTAssertFalse(policy.cloudAllowed)
        for provider in ["openai", "chatgpt", "codex", "anthropic", "gemini", "custom", "openai-compatible", "remote"] {
            let decision = LocalOperatingModeStore.cloudDecision(provider: provider, in: defaults)
            guard case .refused(let message) = decision else {
                return XCTFail("Local Only must refuse \(provider)")
            }
            XCTAssertTrue(message.contains("Local Only"), "plain mode name for \(provider): \(message)")
            XCTAssertTrue(message.lowercased().contains("cloud"), "plain cloud word for \(provider)")
            XCTAssertTrue(message.contains("refused"), "plain refusal for \(provider)")
            XCTAssertTrue(message.contains("Nothing was sent."), "reassurance for \(provider)")
            XCTAssertFalse(message.contains("http"), "no technical detail for \(provider)")
        }
        // Other modes that disable cloud also refuse through the same gate.
        for mode in [LocalOperatingMode.batterySaver, .experimental, .cleanSlate] {
            LocalOperatingModeStore.setMode(mode, in: defaults)
            guard case .refused(let message) = LocalOperatingModeStore.cloudDecision(provider: "chatgpt", in: defaults) else {
                return XCTFail("\(mode) must refuse cloud")
            }
            XCTAssertTrue(message.contains(mode.displayName))
            XCTAssertTrue(message.contains("Nothing was sent."))
        }
        // Automatic allows cloud; this test does not send anything.
        LocalOperatingModeStore.setMode(.automatic, in: defaults)
        XCTAssertEqual(LocalOperatingModeStore.cloudDecision(provider: "openai", in: defaults), .allowed)
    }
}
