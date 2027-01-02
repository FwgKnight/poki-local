import Foundation

// Turn 16, section 10: hierarchical decision engine (source only, IMPLEMENTED_UNVERIFIED).
// Flags are default off. No default chat or model path changes.

enum LocalDecisionFlags {
    static let enabledKey = "poki.local.decision.engine.enabled"
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

enum DecisionMode: String, Codable, Equatable, Sendable {
    case localOnly
    case localWithCloudFallback

    var allowsCloud: Bool { self == .localWithCloudFallback }
}

enum DecisionModelTier: String, Codable, Equatable, Sendable {
    case light
    case strong
}

enum DecisionLevel: String, Codable, Equatable, Sendable {
    case readAppState
    case recognizeScreen
    case appKnowledge
    case matchVerifiedSkill
    case runRoutine
    case verifyResult
    case lightLocalModel
    case strongLocalModel
    case cloudModel
    case recordOutcome
}

struct DecisionStepEvidence: Equatable, Sendable {
    let level: DecisionLevel
    let handled: Bool
    let durationMs: Double
    let evidence: String
}

struct RecognizedScreen: Equatable, Sendable {
    let appBundleID: String
    let screenID: String
    let uiState: LocalUIStateClass
    let visibleText: String
    let confidence: Double
}

struct DecisionSkillMatch: Equatable, Sendable {
    let skillID: String
    let name: String
    let verified: Bool
    let adaptive: Bool
    let expectedOutcome: String
}

struct DecisionRoutineOutput: Equatable, Sendable {
    let succeeded: Bool
    let output: String
    let evidence: String
}

struct DecisionKnowledgeAnswer: Equatable, Sendable {
    let output: String
    let verified: Bool
    let evidence: String
}

struct DecisionModelReply: Equatable, Sendable {
    let handled: Bool
    let verified: Bool
    let text: String
    let evidence: String
}

struct DecisionContext: Equatable, Sendable {
    let mode: DecisionMode
    let userRequest: String
    let appBundleID: String?
    let screenID: String?
    let cloudIsWorthIt: Bool
    let allowAdaptiveRoutine: Bool
}

struct DecisionOutcome: Equatable, Sendable {
    let request: String
    let handledBy: DecisionLevel?
    let succeeded: Bool
    let modelCalls: Int
    let usedCloud: Bool
    let evidence: [DecisionStepEvidence]
    let reason: String
}

struct DecisionResult: Equatable, Sendable {
    let handledBy: DecisionLevel?
    let succeeded: Bool
    let output: String
    let modelCalls: Int
    let usedCloud: Bool
    let evidence: [DecisionStepEvidence]
    let reason: String
}

/// Ordered, injectable step runner. Model closures are only called when all
/// cheaper levels fail to cover the case, so a verified routine gives zero model calls.
struct LocalDecisionEngine {
    let readAppState: () -> String?
    let recognizeScreen: (String?) -> RecognizedScreen?
    let appKnowledge: (RecognizedScreen, String) -> DecisionKnowledgeAnswer?
    let matchVerifiedSkill: (RecognizedScreen, String) -> DecisionSkillMatch?
    let runRoutine: (DecisionSkillMatch, RecognizedScreen, String) throws -> DecisionRoutineOutput
    let verifyResult: (String, RecognizedScreen) -> Bool
    let callLocalModel: (DecisionModelTier, DecisionContext, RecognizedScreen?) -> DecisionModelReply
    let callCloudModel: ((DecisionContext, RecognizedScreen?, String) -> DecisionModelReply)?
    let recordOutcome: (DecisionOutcome) -> Void
    let now: () -> Date

    init(readAppState: @escaping () -> String?,
         recognizeScreen: @escaping (String?) -> RecognizedScreen?,
         appKnowledge: @escaping (RecognizedScreen, String) -> DecisionKnowledgeAnswer?,
         matchVerifiedSkill: @escaping (RecognizedScreen, String) -> DecisionSkillMatch?,
         runRoutine: @escaping (DecisionSkillMatch, RecognizedScreen, String) throws -> DecisionRoutineOutput,
         verifyResult: @escaping (String, RecognizedScreen) -> Bool,
         callLocalModel: @escaping (DecisionModelTier, DecisionContext, RecognizedScreen?) -> DecisionModelReply,
         callCloudModel: ((DecisionContext, RecognizedScreen?, String) -> DecisionModelReply)? = nil,
         recordOutcome: @escaping (DecisionOutcome) -> Void = { _ in },
         now: @escaping () -> Date = { Date() }) {
        self.readAppState = readAppState
        self.recognizeScreen = recognizeScreen
        self.appKnowledge = appKnowledge
        self.matchVerifiedSkill = matchVerifiedSkill
        self.runRoutine = runRoutine
        self.verifyResult = verifyResult
        self.callLocalModel = callLocalModel
        self.callCloudModel = callCloudModel
        self.recordOutcome = recordOutcome
        self.now = now
    }

    private func milliseconds(from start: Date) -> Double {
        max(0, now().timeIntervalSince(start) * 1_000)
    }

    func decide(_ context: DecisionContext) -> DecisionResult {
        var evidence: [DecisionStepEvidence] = []
        var modelCalls = 0
        var usedCloud = false

        func add(_ level: DecisionLevel, handled: Bool, start: Date, note: String) {
            evidence.append(DecisionStepEvidence(level: level, handled: handled,
                                                 durationMs: milliseconds(from: start), evidence: note))
        }

        func finish(handledBy: DecisionLevel?, succeeded: Bool, output: String, reason: String) -> DecisionResult {
            let recordStart = now()
            let outcome = DecisionOutcome(request: context.userRequest, handledBy: handledBy, succeeded: succeeded,
                                          modelCalls: modelCalls, usedCloud: usedCloud,
                                          evidence: evidence, reason: reason)
            recordOutcome(outcome)
            add(.recordOutcome, handled: succeeded, start: recordStart,
                note: succeeded ? "recorded success at \(handledBy?.rawValue ?? "none")" : "recorded failure: \(reason)")
            return DecisionResult(handledBy: handledBy, succeeded: succeeded, output: output,
                                  modelCalls: modelCalls, usedCloud: usedCloud,
                                  evidence: evidence, reason: reason)
        }

        // 1. Read app state.
        let stateStart = now()
        let state = readAppState()
        add(.readAppState, handled: state != nil, start: stateStart,
            note: state.map { "app state: \($0)" } ?? "app state unavailable")

        // 2. Recognize the screen.
        let screenStart = now()
        let screen = recognizeScreen(state)
        add(.recognizeScreen, handled: screen != nil, start: screenStart,
            note: screen.map { "app=\($0.appBundleID) screen=\($0.screenID) ui=\($0.uiState.rawValue)" }
                ?? "screen not recognized")
        guard let screen else {
            return finish(handledBy: nil, succeeded: false, output: "", reason: "screen not recognized")
        }

        // 3. Look up app knowledge.
        let knowledgeStart = now()
        let knowledge = appKnowledge(screen, context.userRequest)
        if let knowledge, knowledge.verified, verifyResult(knowledge.output, screen) {
            add(.appKnowledge, handled: true, start: knowledgeStart, note: knowledge.evidence)
            return finish(handledBy: .appKnowledge, succeeded: true, output: knowledge.output,
                          reason: "verified app knowledge")
        }
        add(.appKnowledge, handled: false, start: knowledgeStart,
            note: knowledge?.evidence ?? "no verified app knowledge")

        // 4. Match a verified skill.
        let matchStart = now()
        let match = matchVerifiedSkill(screen, context.userRequest)
        if let match {
            add(.matchVerifiedSkill, handled: match.verified, start: matchStart,
                note: "\(match.name) verified=\(match.verified) adaptive=\(match.adaptive)")
        } else {
            add(.matchVerifiedSkill, handled: false, start: matchStart, note: "no skill matched")
        }

        // 5. Run a deterministic or adaptive routine, then verify the result.
        if let match, match.verified, !match.adaptive || context.allowAdaptiveRoutine {
            let routineStart = now()
            do {
                let routine = try runRoutine(match, screen, context.userRequest)
                add(.runRoutine, handled: routine.succeeded, start: routineStart, note: routine.evidence)
                if routine.succeeded {
                    let verifyStart = now()
                    let verified = verifyResult(routine.output, screen)
                    add(.verifyResult, handled: verified, start: verifyStart,
                        note: "expected=\(match.expectedOutcome) verified=\(verified)")
                    if verified {
                        return finish(handledBy: .matchVerifiedSkill, succeeded: true,
                                      output: routine.output, reason: "verified routine handled the case")
                    }
                }
            } catch {
                add(.runRoutine, handled: false, start: routineStart,
                    note: "routine failed: \(String(describing: error))")
            }
        }

        // 6. Light local model, only when still unsure.
        let lightStart = now()
        let light = callLocalModel(.light, context, screen)
        modelCalls += 1
        let lightVerified = light.handled && light.verified && verifyResult(light.text, screen)
        add(.lightLocalModel, handled: lightVerified, start: lightStart, note: light.evidence)
        if lightVerified {
            return finish(handledBy: .lightLocalModel, succeeded: true, output: light.text,
                          reason: "light local model handled")
        }

        // 7. Stronger local model.
        let strongStart = now()
        let strong = callLocalModel(.strong, context, screen)
        modelCalls += 1
        let strongVerified = strong.handled && strong.verified && verifyResult(strong.text, screen)
        add(.strongLocalModel, handled: strongVerified, start: strongStart, note: strong.evidence)
        if strongVerified {
            return finish(handledBy: .strongLocalModel, succeeded: true, output: strong.text,
                          reason: "strong local model handled")
        }

        // 8. Cloud only if the mode allows it and it is worth it.
        if context.mode.allowsCloud && context.cloudIsWorthIt, let callCloudModel {
            let cloudStart = now()
            let cloud = callCloudModel(context, screen, context.userRequest)
            usedCloud = true
            let cloudVerified = cloud.handled && cloud.verified && verifyResult(cloud.text, screen)
            add(.cloudModel, handled: cloudVerified, start: cloudStart, note: cloud.evidence)
            if cloudVerified {
                return finish(handledBy: .cloudModel, succeeded: true, output: cloud.text,
                              reason: "cloud allowed and handled")
            }
        } else {
            evidence.append(DecisionStepEvidence(level: .cloudModel, handled: false, durationMs: 0,
                                                 evidence: context.mode.allowsCloud
                                                    ? "cloud skipped: not worth it" : "cloud skipped: mode does not allow"))
        }

        let reason: String
        if context.mode.allowsCloud && !context.cloudIsWorthIt {
            reason = "not handled locally; cloud not worth it"
        } else if !context.mode.allowsCloud {
            reason = "not handled locally; cloud not allowed by mode"
        } else {
            reason = "not handled by any level"
        }
        return finish(handledBy: nil, succeeded: false, output: "", reason: reason)
    }
}
