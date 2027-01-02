import XCTest
@testable import Poki

// Turn 12 tests: residency rules, idle timer, KV prefix mismatch fallback, template cache keying,
// warmup flag off/on, and cold/warm/warm-again timing output. Fake clocks and fake timelines only.
final class LocalLatencyPolicyTests: XCTestCase {

    private func isolatedDefaults(_ name: String = #function) -> (String, UserDefaults) {
        let suite = "LocalLatencyPolicyTests.\(name).\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return (suite, defaults)
    }

    func testAllLatencyFlagsDefaultOff() {
        let (suite, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertFalse(LocalLatencyFlags.keepResidentEnabled(in: defaults))
        XCTAssertFalse(LocalLatencyFlags.kvReuseEnabled(in: defaults))
        XCTAssertFalse(LocalLatencyFlags.templateCacheEnabled(in: defaults))
        XCTAssertFalse(LocalLatencyFlags.warmupAtLaunchEnabled(in: defaults))
        defaults.set(true, forKey: LocalLatencyFlags.keepResidentKey)
        XCTAssertTrue(LocalLatencyFlags.keepResidentEnabled(in: defaults))
        defaults.set(true, forKey: LocalLatencyFlags.warmupAtLaunchKey)
        XCTAssertTrue(LocalLatencyFlags.warmupAtLaunchEnabled(in: defaults))
    }

    func testResidencyRulesKeepAndUnloadReasons() {
        let minimum = Int64(LocalInferencePolicy.minimumHeadroom)
        let safe = minimum + LocalResidencyPolicy.guardReserveBytes + 1
        XCTAssertEqual(LocalResidencyPolicy.idleTimeoutSeconds, 300)
        XCTAssertEqual(LocalResidencyPolicy.guardReserveBytes, 256 * 1_048_576)
        func decide(idle: Double = 0, headroom: Int64? = nil, changed: Bool = false, pressure: Bool = false, warning: Bool = false) -> LocalResidencyDecision {
            LocalResidencyPolicy.decision(idleSeconds: idle, headroomBytes: headroom ?? safe, minimumHeadroomBytes: minimum,
                                          modelChanged: changed, pressure: pressure, memoryWarning: warning)
        }
        XCTAssertEqual(decide(), .keep)
        XCTAssertEqual(decide(idle: 299.9), .keep)
        XCTAssertEqual(decide(idle: 300), .unload(.idleTimeout))
        XCTAssertEqual(decide(changed: true), .unload(.modelChanged))
        XCTAssertEqual(decide(pressure: true), .unload(.memoryPressure))
        XCTAssertEqual(decide(warning: true), .unload(.memoryWarning))
        XCTAssertEqual(decide(headroom: minimum + LocalResidencyPolicy.guardReserveBytes - 1), .unload(.memoryPressure))
        XCTAssertEqual(decide(headroom: minimum + LocalResidencyPolicy.guardReserveBytes), .keep)
        // Model change wins over everything else.
        XCTAssertEqual(decide(idle: 1000, changed: true, pressure: true, warning: true), .unload(.modelChanged))
    }

    func testIdleTimerUsesInjectedClockAndResetsOnTouch() {
        var now = 0.0
        var unloaded = 0
        let timer = LocalIdleUnloadTimer(timeout: 300, clock: { now }, onIdle: { unloaded += 1 })
        timer.touch()
        now = 200
        XCTAssertFalse(timer.checkIdle())
        timer.touch()
        now = 450 // 250 s since touch: still kept
        XCTAssertFalse(timer.checkIdle())
        now = 501 // 301 s since touch: unload once
        XCTAssertTrue(timer.checkIdle())
        XCTAssertEqual(unloaded, 1)
        now = 900
        XCTAssertFalse(timer.checkIdle(), "idle timer must not fire twice")
        timer.touch()
        now = 1201
        XCTAssertTrue(timer.checkIdle())
        XCTAssertEqual(unloaded, 2)
        timer.cancel()
        now = 2000
        XCTAssertFalse(timer.checkIdle(), "cancel stops idle unload")
    }

    func testKVPrefixReuseOnlyOnExactKeyAndPrefixMatch() {
        var cache = LocalKVPrefixCache()
        let key = LocalKVPrefixCache.key(modelID: "qwen35", revision: "r1", templateHash: "t1", toolsSignature: "none", conversationID: "chat-A")
        XCTAssertEqual(cache.evaluate(key: key, promptTokens: [1, 2, 3]), .fullPrefill(reason: "no_cache"))
        cache.store(key: key, consumedTokens: [1, 2, 3])
        XCTAssertEqual(cache.evaluate(key: key, promptTokens: [1, 2, 3, 4, 5]), .reuse(cachedTokens: 3))
        // Prefix mismatch: falls back to full prefill and drops the stale cache.
        XCTAssertEqual(cache.evaluate(key: key, promptTokens: [1, 2, 9, 4]), .fullPrefill(reason: "prefix_mismatch"))
        XCTAssertEqual(cache.evaluate(key: key, promptTokens: [1, 2, 3, 4]), .fullPrefill(reason: "no_cache"))
        cache.store(key: key, consumedTokens: [1, 2, 3])
        // Shorter prompt never reuses.
        XCTAssertEqual(cache.evaluate(key: key, promptTokens: [1, 2]), .fullPrefill(reason: "prompt_shorter_than_cache"))
        // Different model, revision, template, tools or conversation never reuses.
        for other in [
            LocalKVPrefixCache.key(modelID: "qwen3", revision: "r1", templateHash: "t1", toolsSignature: "none", conversationID: "chat-A"),
            LocalKVPrefixCache.key(modelID: "qwen35", revision: "r2", templateHash: "t1", toolsSignature: "none", conversationID: "chat-A"),
            LocalKVPrefixCache.key(modelID: "qwen35", revision: "r1", templateHash: "t2", toolsSignature: "none", conversationID: "chat-A"),
            LocalKVPrefixCache.key(modelID: "qwen35", revision: "r1", templateHash: "t1", toolsSignature: "tools", conversationID: "chat-A"),
            LocalKVPrefixCache.key(modelID: "qwen35", revision: "r1", templateHash: "t1", toolsSignature: "none", conversationID: "chat-B"),
        ] {
            cache.store(key: key, consumedTokens: [1, 2, 3])
            XCTAssertEqual(cache.evaluate(key: other, promptTokens: [1, 2, 3, 4]), .fullPrefill(reason: "cache_key_changed"))
        }
        cache.store(key: key, consumedTokens: [])
        XCTAssertEqual(cache.evaluate(key: key, promptTokens: [1]), .fullPrefill(reason: "no_cache"))
        cache.store(key: key, consumedTokens: [1, 2])
        cache.invalidate()
        XCTAssertEqual(cache.evaluate(key: key, promptTokens: [1, 2, 3]), .fullPrefill(reason: "no_cache"))
    }

    func testTemplateCacheKeyingAndBoundedEviction() {
        let messages: [[String: any Sendable]] = [["role": "user", "content": "What is 2 + 3?"]]
        let toolsA: [[String: any Sendable]] = [["name": "do"], ["name": "look"]]
        let toolsB: [[String: any Sendable]] = [["name": "do"]]
        let context: [String: any Sendable] = ["enable_thinking": false]
        let k1 = LocalTemplateCache.key(identity: "qwen35@r1", messages: messages, tools: toolsA, additionalContext: context)
        let k1again = LocalTemplateCache.key(identity: "qwen35@r1", messages: messages, tools: toolsA, additionalContext: context)
        XCTAssertEqual(k1, k1again, "same model, messages, tools and context give the same key")
        XCTAssertNotEqual(k1, LocalTemplateCache.key(identity: "qwen35@r1", messages: messages, tools: toolsB, additionalContext: context), "different tool set changes the key")
        XCTAssertNotEqual(k1, LocalTemplateCache.key(identity: "qwen3@r2", messages: messages, tools: toolsA, additionalContext: context), "different model or revision changes the key")
        let changed: [[String: any Sendable]] = [["role": "user", "content": "What is 2 + 4?"]]
        XCTAssertNotEqual(k1, LocalTemplateCache.key(identity: "qwen35@r1", messages: changed, tools: toolsA, additionalContext: context), "different text changes the key")
        XCTAssertNotEqual(k1, LocalTemplateCache.key(identity: "qwen35@r1", messages: messages, tools: toolsA, additionalContext: ["enable_thinking": true]), "different context changes the key")

        let cache = LocalTemplateCache(limit: 2)
        cache.store([1, 2, 3], for: k1)
        XCTAssertEqual(cache.value(for: k1), [1, 2, 3])
        cache.store([4], for: "b")
        cache.store([5], for: "c")
        XCTAssertNil(cache.value(for: k1), "oldest entry evicted past the limit")
        XCTAssertEqual(cache.value(for: "b"), [4])
        XCTAssertEqual(cache.count, 2)
        cache.store([9], for: "b")
        XCTAssertEqual(cache.value(for: "b"), [9], "storing an existing key replaces its value")
        cache.clear()
        XCTAssertEqual(cache.count, 0)
    }

    func testWarmupFlagOffAndOnDecision() {
        XCTAssertFalse(LocalWarmup.shouldRun(flag: false, ready: true, busy: false), "warmup stays off by default")
        XCTAssertTrue(LocalWarmup.shouldRun(flag: true, ready: true, busy: false))
        XCTAssertFalse(LocalWarmup.shouldRun(flag: true, ready: false, busy: false), "no warmup before the model is ready")
        XCTAssertFalse(LocalWarmup.shouldRun(flag: true, ready: true, busy: true), "no warmup while a local run is active")
        XCTAssertEqual(LocalWarmup.maxTokens, 1)
        XCTAssertTrue(LocalWarmup.description.contains("flag is on"))
        let (suite, defaults) = isolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set(true, forKey: LocalLatencyFlags.warmupAtLaunchKey)
        XCTAssertTrue(LocalWarmup.shouldRun(flag: LocalLatencyFlags.warmupAtLaunchEnabled(in: defaults), ready: true, busy: false))
    }

    func testColdWarmWarmAgainBenchmarkPrintsStagesInMillisecondsWithDeltas() {
        func timeline(cold: Bool, load: Double, prefill: Double, firstToken: Double, generation: Double) -> LocalTimingSummary {
            let marks: [LocalTimingMark] = [
                LocalTimingMark(stage: .modelLoadStart, secondsSinceStart: 0),
                LocalTimingMark(stage: .weightLoadStart, secondsSinceStart: 0.1),
                LocalTimingMark(stage: .weightLoadEnd, secondsSinceStart: 0.1 + load),
                LocalTimingMark(stage: .modelLoadEnd, secondsSinceStart: 0.1 + load),
                LocalTimingMark(stage: .templateRenderStart, secondsSinceStart: 0.1 + load),
                LocalTimingMark(stage: .prefillStart, secondsSinceStart: 0.1 + load),
                LocalTimingMark(stage: .firstToken, secondsSinceStart: 0.1 + load + prefill + firstToken),
                LocalTimingMark(stage: .generationEnd, secondsSinceStart: 0.1 + load + prefill + firstToken + generation),
            ]
            return LocalTimingSummary(cold: cold, marks: marks, infoPrefillSeconds: prefill)
        }
        let cold = timeline(cold: true, load: 2.0, prefill: 17.69, firstToken: 0.18, generation: 0.5)
        let warm = timeline(cold: false, load: 0.0, prefill: 0.40, firstToken: 0.03, generation: 0.5)
        let warmAgain = timeline(cold: false, load: 0.0, prefill: 0.38, firstToken: 0.03, generation: 0.5)
        let text = LocalBenchmarkLab.coldWarmSequence(input: ColdWarmSequenceInput(cold: cold, warm: warm, warmAgain: warmAgain))
        let lines = text.components(separatedBy: "\n")
        XCTAssertTrue(lines[0].contains("stage_ms"))
        XCTAssertTrue(lines[0].contains("cold"))
        XCTAssertTrue(lines[0].contains("warm2"))
        XCTAssertTrue(lines[0].contains("d(warm-cold)"))
        let prefillLine = lines.first { $0.hasPrefix("prefill") } ?? ""
        XCTAssertTrue(prefillLine.contains("17690.0"), "cold prefill in ms")
        XCTAssertTrue(prefillLine.contains("400.0"), "warm prefill in ms")
        XCTAssertTrue(prefillLine.contains("380.0"), "warm-again prefill in ms")
        XCTAssertTrue(prefillLine.contains("-17290.0"), "warm minus cold delta in ms")
        XCTAssertTrue(prefillLine.contains("-20.0"), "warm-again minus warm delta in ms")
        let modelLine = lines.first { $0.hasPrefix("modelLoad") } ?? ""
        XCTAssertTrue(modelLine.contains("2100.0"), "cold model load in ms")
        XCTAssertTrue(modelLine.contains("-2100.0"), "warm model load delta in ms")
        let missing = LocalTimingSummary(cold: true, marks: [LocalTimingMark(stage: .modelLoadStart, secondsSinceStart: 0)], infoPrefillSeconds: nil)
        let missingText = LocalBenchmarkLab.coldWarmSequence(input: ColdWarmSequenceInput(cold: missing, warm: missing, warmAgain: missing))
        XCTAssertTrue(missingText.contains("n/a"), "missing marks are printed as not available, never invented")
        XCTAssertFalse(missingText.contains("0.0"), "missing values are never shown as zero")
    }
}
