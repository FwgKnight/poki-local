import XCTest
@testable import Poki

private enum FakeBackendError: Error { case loadFailed, generateFailed }

/// Thread-safe fake backend. It can delay, fail load, cancel and leak allocations.
private final class FakeLifecycleBackend: LocalInferenceBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var loaded = false
    private var activeGenerations = 0
    private var cancelled = false
    private var live = 0

    private(set) var maxConcurrent = 0
    private(set) var loadCalls: [String] = []
    private(set) var unloadCalls = 0
    private(set) var cancelCalls = 0
    private(set) var generateCalls: [String] = []
    private(set) var generateStarts: [Date] = []

    var delayMilliseconds: UInt64 = 0
    var failLoadCount = 0
    var leakOnUnload = false
    var failGenerateAfterStart = false

    var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loaded
    }

    func setDelay(_ milliseconds: UInt64) {
        lock.lock()
        delayMilliseconds = milliseconds
        lock.unlock()
    }

    func setFailLoadCount(_ count: Int) {
        lock.lock()
        failLoadCount = count
        lock.unlock()
    }

    func setLeakOnUnload(_ leak: Bool) {
        lock.lock()
        leakOnUnload = leak
        lock.unlock()
    }

    func clearLeak() {
        lock.lock()
        live = 0
        lock.unlock()
    }

    func liveAllocations() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return live
    }

    private func snapshotDelay() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return delayMilliseconds
    }

    func load(modelID: String, revision: String, profile: String) async throws {
        lock.lock()
        loadCalls.append(modelID)
        if failLoadCount > 0 {
            failLoadCount -= 1
            lock.unlock()
            throw FakeBackendError.loadFailed
        }
        loaded = true
        live = 1
        cancelled = false
        lock.unlock()
    }

    func generate(_ request: LocalGenerationRequest, onText: (@Sendable (String) -> Void)?) async throws -> String {
        lock.lock()
        cancelled = false
        activeGenerations += 1
        maxConcurrent = max(maxConcurrent, activeGenerations)
        generateCalls.append(request.prompt)
        generateStarts.append(Date())
        lock.unlock()

        let delay = snapshotDelay()
        var waited: UInt64 = 0
        var wasCancelled = false
        while waited < delay {
            if Task.isCancelled {
                wasCancelled = true
                break
            }
            lock.lock()
            let cancelledNow = cancelled
            lock.unlock()
            if cancelledNow {
                wasCancelled = true
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
            waited += 5
        }

        lock.lock()
        if wasCancelled {
            activeGenerations -= 1
            lock.unlock()
            throw CancellationError()
        }
        activeGenerations -= 1
        let shouldFail = failGenerateAfterStart
        lock.unlock()
        if shouldFail { throw FakeBackendError.generateFailed }
        onText?("reply")
        return "reply:" + request.prompt
    }

    func cancel() async {
        lock.lock()
        cancelled = true
        cancelCalls += 1
        lock.unlock()
    }

    func unload() async {
        lock.lock()
        loaded = false
        unloadCalls += 1
        if !leakOnUnload { live = 0 }
        lock.unlock()
    }
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date
    init(_ start: Date = Date(timeIntervalSince1970: 10_000)) { current = start }
    func advance(_ seconds: TimeInterval) {
        lock.lock()
        current = current.addingTimeInterval(seconds)
        lock.unlock()
    }
    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }
}

final class LocalInferenceLifecycleTests: XCTestCase {
    private func request(_ prompt: String, model: String = "qwen3", revision: String = "rev1",
                         profile: String = "minimal") -> LocalGenerationRequest {
        LocalGenerationRequest(prompt: prompt, instructions: "Answer briefly.", maxTokens: 16,
                               temperature: 0, modelID: model, revision: revision, profile: profile)
    }

    func testTwoRequestsNeverRunAtOnceAndKeepFIFOOrder() async throws {
        let backend = FakeLifecycleBackend()
        backend.setDelay(40)
        let lifecycle = LocalInferenceLifecycle(backend: backend)
        let first = Task { try await lifecycle.submit(self.request("first")) }
        try await Task.sleep(for: .milliseconds(10))
        let second = Task { try await lifecycle.submit(self.request("second")) }
        let answer1 = try await first.value
        let answer2 = try await second.value
        XCTAssertEqual(answer1, "reply:first")
        XCTAssertEqual(answer2, "reply:second")
        XCTAssertEqual(backend.maxConcurrent, 1, "Two requests must never generate at the same time")
        XCTAssertEqual(backend.generateCalls, ["first", "second"])
        let stats = await lifecycle.completedRequests
        XCTAssertEqual(stats, 2)
        let waiting = await lifecycle.waitingCount
        XCTAssertEqual(waiting, 0)
        let active = await lifecycle.activeRequestID
        XCTAssertNil(active)
    }

    func testCancelledActiveRequestDrainsAndReleasesSlot() async throws {
        let backend = FakeLifecycleBackend()
        backend.setDelay(2_000)
        let lifecycle = LocalInferenceLifecycle(backend: backend)
        let running = Task { try await lifecycle.submit(self.request("long")) }
        try await Task.sleep(for: .milliseconds(30))
        await lifecycle.cancelActive()
        do {
            _ = try await running.value
            XCTFail("Cancelled request must not return an answer")
        } catch let error as LocalLifecycleError {
            XCTAssertEqual(error, .cancelled)
        }
        // Slot is free again: the next request runs and succeeds.
        backend.setDelay(0)
        let answer = try await lifecycle.submit(self.request("short"))
        XCTAssertEqual(answer, "reply:short")
        XCTAssertEqual(backend.generateCalls, ["long", "short"])
        XCTAssertEqual(backend.maxConcurrent, 1)
        let cancelled = await lifecycle.cancelledRequests
        XCTAssertEqual(cancelled, 1)
        let failures = await lifecycle.reclamationFailures
        XCTAssertEqual(failures, 0)
        XCTAssertGreaterThanOrEqual(backend.unloadCalls, 1)
        let active = await lifecycle.activeRequestID
        XCTAssertNil(active)
    }

    func testCancelledWaitingRequestNeverRuns() async throws {
        let backend = FakeLifecycleBackend()
        backend.setDelay(80)
        let lifecycle = LocalInferenceLifecycle(backend: backend)
        let first = Task { try await lifecycle.submit(self.request("first")) }
        try await Task.sleep(for: .milliseconds(10))
        let waiting = Task { try await lifecycle.submit(self.request("second")) }
        try await Task.sleep(for: .milliseconds(10))
        waiting.cancel()
        do {
            _ = try await waiting.value
            XCTFail("Cancelled waiter must not run")
        } catch is CancellationError {
            // Task cancellation surfaces as CancellationError from the await.
        } catch let error as LocalLifecycleError {
            XCTAssertEqual(error, .cancelled)
        }
        let answer1 = try await first.value
        XCTAssertEqual(answer1, "reply:first")
        let third = try await lifecycle.submit(self.request("third"))
        XCTAssertEqual(third, "reply:third")
        XCTAssertEqual(backend.generateCalls, ["first", "third"])
        XCTAssertEqual(backend.maxConcurrent, 1)
    }

    func testQueueDepthLimitRefusesExcessRequests() async throws {
        let backend = FakeLifecycleBackend()
        backend.setDelay(120)
        let lifecycle = LocalInferenceLifecycle(backend: backend,
                                                policy: .init(warmModelRetentionSeconds: 60, maximumQueuedRequests: 1))
        let first = Task { try await lifecycle.submit(self.request("first")) }
        try await Task.sleep(for: .milliseconds(10))
        let second = Task { try await lifecycle.submit(self.request("second")) }
        try await Task.sleep(for: .milliseconds(10))
        do {
            _ = try await lifecycle.submit(self.request("third"))
            XCTFail("Queue over the limit must be refused")
        } catch let error as LocalLifecycleError {
            XCTAssertEqual(error, .queueFull)
        }
        _ = try await first.value
        _ = try await second.value
        XCTAssertEqual(backend.maxConcurrent, 1)
        XCTAssertEqual(backend.generateCalls, ["first", "second"])
    }

    func testIdleUnloadUsesConfigurableWarmTimer() async throws {
        let backend = FakeLifecycleBackend()
        let clock = TestClock()
        let lifecycle = LocalInferenceLifecycle(backend: backend,
                                                policy: .init(warmModelRetentionSeconds: 60),
                                                now: { clock.now() })
        _ = try await lifecycle.submit(request("warm"))
        clock.advance(59)
        let early = await lifecycle.idleUnloadIfNeeded()
        XCTAssertFalse(early)
        XCTAssertTrue(backend.isLoaded)
        clock.advance(2)
        let unloaded = await lifecycle.idleUnloadIfNeeded()
        XCTAssertTrue(unloaded)
        XCTAssertFalse(backend.isLoaded)
        XCTAssertEqual(backend.unloadCalls, 1)
        XCTAssertEqual(backend.liveAllocations(), 0)

        // A shorter configurable timer applies to the next warm model.
        await lifecycle.updatePolicy(.init(warmModelRetentionSeconds: 10))
        _ = try await lifecycle.submit(request("warm2"))
        clock.advance(11)
        let unloadedAgain = await lifecycle.idleUnloadIfNeeded()
        XCTAssertTrue(unloadedAgain)
        XCTAssertEqual(backend.unloadCalls, 2)
        let policy = await lifecycle.currentPolicy()
        XCTAssertEqual(policy.warmModelRetentionSeconds, 10)
    }

    func testIdleUnloadDoesNotUnloadDuringActiveRequest() async throws {
        let backend = FakeLifecycleBackend()
        backend.setDelay(100)
        let clock = TestClock()
        let lifecycle = LocalInferenceLifecycle(backend: backend,
                                                policy: .init(warmModelRetentionSeconds: 1),
                                                now: { clock.now() })
        let running = Task { try await lifecycle.submit(self.request("busy")) }
        try await Task.sleep(for: .milliseconds(20))
        clock.advance(600)
        let unloaded = await lifecycle.idleUnloadIfNeeded()
        XCTAssertFalse(unloaded, "An active request must keep the model loaded")
        _ = try await running.value
        XCTAssertEqual(backend.unloadCalls, 0)
    }

    func testSafeModelSwitchUnloadsOldThenLoadsNew() async throws {
        let backend = FakeLifecycleBackend()
        let lifecycle = LocalInferenceLifecycle(backend: backend)
        let a = try await lifecycle.submit(request("a", model: "qwen3"))
        let b = try await lifecycle.submit(request("b", model: "qwen35"))
        XCTAssertEqual(a, "reply:a")
        XCTAssertEqual(b, "reply:b")
        XCTAssertEqual(backend.loadCalls, ["qwen3", "qwen35"])
        XCTAssertEqual(backend.unloadCalls, 1)
        XCTAssertEqual(backend.liveAllocations(), 1, "Only the new model stays resident")
        XCTAssertEqual(backend.maxConcurrent, 1)
    }

    func testFailedLoadIsRecordedAndNextRequestRecovers() async throws {
        let backend = FakeLifecycleBackend()
        backend.setFailLoadCount(1)
        let lifecycle = LocalInferenceLifecycle(backend: backend)
        do {
            _ = try await lifecycle.submit(request("first"))
            XCTFail("Failed load must not return an answer")
        } catch let error as LocalLifecycleError {
            if case .modelLoadFailed = error {} else { XCTFail("Expected modelLoadFailed, got \(error)") }
        }
        let failures = await lifecycle.loadFailures
        XCTAssertEqual(failures, 1)
        let answer = try await lifecycle.submit(request("second"))
        XCTAssertEqual(answer, "reply:second")
        XCTAssertEqual(backend.loadCalls, ["qwen3", "qwen3"])
        let completed = await lifecycle.completedRequests
        XCTAssertEqual(completed, 1)
        let active = await lifecycle.activeRequestID
        XCTAssertNil(active)
    }

    func testReclamationFailureIsReportedAndBlocksFurtherLoadsUntilReleased() async throws {
        let backend = FakeLifecycleBackend()
        let lifecycle = LocalInferenceLifecycle(backend: backend)
        _ = try await lifecycle.submit(request("a", model: "qwen3"))
        backend.setLeakOnUnload(true)
        do {
            _ = try await lifecycle.submit(request("b", model: "qwen35"))
            XCTFail("Leaked old model must block the switch")
        } catch let error as LocalLifecycleError {
            if case .reclamationFailed(let live) = error {
                XCTAssertEqual(live, 1)
            } else {
                XCTFail("Expected reclamationFailed, got \(error)")
            }
        }
        let failures = await lifecycle.reclamationFailures
        XCTAssertEqual(failures, 1)
        let activeAfterFailure = await lifecycle.activeRequestID
        XCTAssertNil(activeAfterFailure)
        // Still leaking: another request is refused and does not load a second model.
        do {
            _ = try await lifecycle.submit(request("c", model: "qwen35"))
            XCTFail("Pending leak must refuse loads")
        } catch let error as LocalLifecycleError {
            if case .reclamationFailed = error {} else { XCTFail("Expected reclamationFailed, got \(error)") }
        }
        XCTAssertEqual(backend.loadCalls, ["qwen3"])
        // Once allocations are released, the next request loads and succeeds.
        backend.setLeakOnUnload(false)
        backend.clearLeak()
        let answer = try await lifecycle.submit(request("d", model: "qwen35"))
        XCTAssertEqual(answer, "reply:d")
        XCTAssertEqual(backend.loadCalls, ["qwen3", "qwen35"])
    }

    func testShutdownUnloadsAndVerifiesReclamation() async throws {
        let backend = FakeLifecycleBackend()
        let lifecycle = LocalInferenceLifecycle(backend: backend)
        _ = try await lifecycle.submit(request("a"))
        let ok = await lifecycle.shutdown()
        XCTAssertTrue(ok)
        XCTAssertFalse(backend.isLoaded)
        XCTAssertEqual(backend.liveAllocations(), 0)
        XCTAssertEqual(backend.unloadCalls, 1)
        let failures = await lifecycle.reclamationFailures
        XCTAssertEqual(failures, 0)
    }
}
