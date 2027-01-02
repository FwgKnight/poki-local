import XCTest
@testable import Poki

final class LocalTaskManagerTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeManager(persistence: InMemoryTaskCheckpointPersistence = InMemoryTaskCheckpointPersistence(), policy: FakeBackgroundPolicy = FakeBackgroundPolicy()) -> LocalTaskManager {
        LocalTaskManager(persistence: persistence, backgroundPolicy: policy)
    }

    func testTaskLifecycleStatesAndTransitions() throws {
        let manager = makeManager()
        let task = try manager.add(title: "Download report", now: t0)
        XCTAssertEqual(task.state, .queued)
        XCTAssertEqual(task.runs, 0)

        let started = try manager.startNext(now: t0.addingTimeInterval(1))
        XCTAssertEqual(started?.id, task.id)
        XCTAssertEqual(started?.state, .active)
        XCTAssertEqual(started?.runs, 1)

        try manager.finish(id: task.id, success: true, now: t0.addingTimeInterval(2))
        XCTAssertEqual(manager.tasks[0].state, .completed)

        let failing = try manager.add(title: "Failing job", now: t0)
        _ = try manager.startNext(now: t0)
        try manager.finish(id: failing.id, success: false, now: t0.addingTimeInterval(1))
        XCTAssertEqual(manager.tasks.first { $0.id == failing.id }?.state, .failed)

        let cancelled = try manager.add(title: "Cancel me", now: t0)
        try manager.cancel(id: cancelled.id, now: t0.addingTimeInterval(1))
        XCTAssertEqual(manager.tasks.first { $0.id == cancelled.id }?.state, .cancelled)

        let paused = try manager.add(title: "Pause me", now: t0)
        _ = try manager.startNext(now: t0)
        try manager.pause(id: paused.id, now: t0.addingTimeInterval(1))
        XCTAssertEqual(manager.tasks.first { $0.id == paused.id }?.state, .paused)
    }

    func testPauseResumeRevalidatesCheckpoint() throws {
        let manager = makeManager()
        let task = try manager.add(title: "Long job", now: t0)
        _ = try manager.startNext(now: t0)
        try manager.saveCheckpoint(id: task.id, step: 3, note: "halfway", now: t0)
        try manager.pause(id: task.id, now: t0.addingTimeInterval(1))
        XCTAssertTrue(try manager.resume(id: task.id, now: t0.addingTimeInterval(10)))
        XCTAssertEqual(manager.tasks[0].state, .active)

        // Checkpoint max age is 3600 seconds with the fake 30 s policy; at 5000 s it is expired.
        try manager.pause(id: task.id, now: t0.addingTimeInterval(2))
        XCTAssertFalse(try manager.resume(id: task.id, now: t0.addingTimeInterval(5000)))
        XCTAssertEqual(manager.tasks[0].state, .paused)
        XCTAssertTrue(manager.tasks[0].note?.contains("needs revalidation") == true)
    }

    func testCheckpointSurvivesRestartAndStaleCheckpointPauses() throws {
        let persistence = InMemoryTaskCheckpointPersistence()
        let first = makeManager(persistence: persistence)
        let task = try first.add(title: "Restart job", now: t0)
        _ = try first.startNext(now: t0)
        try first.saveCheckpoint(id: task.id, step: 7, note: "saved", now: t0)

        let second = makeManager(persistence: persistence)
        try second.reload(now: t0.addingTimeInterval(60))
        XCTAssertEqual(second.tasks.count, 1)
        XCTAssertEqual(second.tasks[0].state, .active)
        XCTAssertEqual(second.tasks[0].checkpoint?.step, 7)

        let third = makeManager(persistence: persistence)
        try third.reload(now: t0.addingTimeInterval(5000))
        XCTAssertEqual(third.tasks[0].state, .paused)
        XCTAssertTrue(third.tasks[0].note?.contains("checkpoint needs revalidation") == true)
    }

    func testCheckpointRevalidationRejectsWrongTaskFutureAndVersion() {
        let taskID = UUID()
        let checkpoint = LocalTaskCheckpoint(taskID: taskID, savedAt: t0, step: 1, note: "", maxAgeSeconds: 300)
        XCTAssertEqual(checkpoint.revalidate(for: taskID, at: t0.addingTimeInterval(10)), .valid)
        XCTAssertEqual(checkpoint.revalidate(for: UUID(), at: t0), .wrongTask)
        XCTAssertEqual(checkpoint.revalidate(for: taskID, at: t0.addingTimeInterval(-1)), .futureTimestamp)
        var badVersion = checkpoint
        badVersion.schemaVersion = 2
        XCTAssertEqual(badVersion.revalidate(for: taskID, at: t0), .unsupportedVersion(2))
        XCTAssertEqual(checkpoint.revalidate(for: taskID, at: t0.addingTimeInterval(301)), .expired(ageSeconds: 301))
    }

    func testRepeatRuleCountStartStopCompletionCooldownAndDuration() throws {
        let rule = RepeatRule(startAt: t0.addingTimeInterval(100), stopAt: t0.addingTimeInterval(1000), maxRuns: 3, maxDurationSeconds: 50, cooldownSeconds: 20, completion: .afterRuns(2))
        let manager = makeManager()
        let routine = try manager.add(title: "Routine", routine: rule, now: t0)
        XCTAssertEqual(routine.state, .queued)

        // Before startAt nothing starts.
        XCTAssertNil(try manager.startNext(now: t0.addingTimeInterval(50)))
        XCTAssertEqual(manager.lastSkipReason, "routine has not reached its start time")

        // First run starts at startAt.
        XCTAssertEqual(try manager.startNext(now: t0.addingTimeInterval(100))?.id, routine.id)
        XCTAssertEqual(manager.tasks[0].runs, 1)
        // After success the routine is queued again after cooldown.
        try manager.finish(id: routine.id, success: true, now: t0.addingTimeInterval(110))
        XCTAssertEqual(manager.tasks[0].state, .queued)
        XCTAssertNil(try manager.startNext(now: t0.addingTimeInterval(120)), "Cooldown blocks the next start")
        XCTAssertEqual(try manager.startNext(now: t0.addingTimeInterval(130))?.id, routine.id)
        XCTAssertEqual(manager.tasks[0].runs, 2)

        // Completion condition afterRuns(2) ends the routine.
        try manager.finish(id: routine.id, success: true, now: t0.addingTimeInterval(140))
        XCTAssertEqual(manager.tasks[0].state, .completed)
        XCTAssertTrue(manager.tasks[0].note?.contains("completion condition reached") == true)

        // Stop time and max duration end a running routine.
        let stopRule = RepeatRule(startAt: t0, stopAt: t0.addingTimeInterval(300), cooldownSeconds: 0)
        let stopped = try manager.add(title: "Stop routine", routine: stopRule, now: t0)
        _ = try manager.startNext(now: t0)
        try manager.finish(id: stopped.id, success: true, now: t0.addingTimeInterval(300))
        XCTAssertEqual(manager.tasks.first { $0.id == stopped.id }?.state, .completed)
        XCTAssertEqual(manager.tasks.first { $0.id == stopped.id }?.note, "stop time reached")

        let maxCountRule = RepeatRule(startAt: t0, maxRuns: 2, cooldownSeconds: 0)
        let limited = try manager.add(title: "Count routine", routine: maxCountRule, now: t0)
        _ = try manager.startNext(now: t0)
        try manager.finish(id: limited.id, success: true, now: t0.addingTimeInterval(1))
        _ = try manager.startNext(now: t0.addingTimeInterval(1))
        XCTAssertEqual(manager.tasks.first { $0.id == limited.id }?.runs, 2)
        try manager.finish(id: limited.id, success: true, now: t0.addingTimeInterval(2))
        XCTAssertEqual(manager.tasks.first { $0.id == limited.id }?.state, .completed)
        XCTAssertEqual(manager.tasks.first { $0.id == limited.id }?.note, "maximum run count reached")

        let durationRule = RepeatRule(startAt: t0, maxDurationSeconds: 60, cooldownSeconds: 0)
        let timed = try manager.add(title: "Duration routine", routine: durationRule, now: t0)
        _ = try manager.startNext(now: t0)
        XCTAssertEqual(try manager.tick(now: t0.addingTimeInterval(61)), 1)
        XCTAssertEqual(manager.tasks.first { $0.id == timed.id }?.state, .completed)
        XCTAssertEqual(manager.tasks.first { $0.id == timed.id }?.note, "maximum duration reached")
    }

    func testFailureThresholdPausesRoutine() throws {
        let rule = RepeatRule(startAt: t0, maxConsecutiveFailures: 2, cooldownSeconds: 0)
        let manager = makeManager()
        let routine = try manager.add(title: "Flaky routine", routine: rule, now: t0)
        _ = try manager.startNext(now: t0)
        try manager.finish(id: routine.id, success: false, now: t0.addingTimeInterval(1))
        XCTAssertEqual(manager.tasks[0].state, .queued)
        XCTAssertEqual(manager.tasks[0].consecutiveFailures, 1)
        _ = try manager.startNext(now: t0.addingTimeInterval(1))
        try manager.finish(id: routine.id, success: false, now: t0.addingTimeInterval(2))
        XCTAssertEqual(manager.tasks[0].state, .paused)
        XCTAssertTrue(manager.tasks[0].note?.contains("failure threshold reached") == true)
        XCTAssertNil(try manager.startNext(now: t0.addingTimeInterval(3)))
    }

    func testBackgroundPolicyFalseSkipsRoutineAndSaysWhy() throws {
        let rule = RepeatRule(startAt: t0, cooldownSeconds: 0)
        let manager = makeManager(policy: FakeBackgroundPolicy(allowed: false, maximumBackgroundSeconds: 30))
        let routine = try manager.add(title: "Background routine", routine: rule, now: t0)
        XCTAssertNil(try manager.startNext(now: t0))
        XCTAssertTrue(manager.lastSkipReason?.contains("background work is not allowed") == true)
        XCTAssertEqual(try manager.tick(now: t0.addingTimeInterval(5)), 0)
        XCTAssertEqual(manager.tasks[0].state, .queued)
        XCTAssertEqual(manager.tasks[0].id, routine.id)
        XCTAssertTrue(LocalTaskManager.limitationsNote.contains("iOS limits background execution"))
        XCTAssertTrue(LocalTaskManager.limitationsNote.contains("does not promise unattended runs"))
    }

    func testRoutineTickStartsDueQueuedRoutineWhenAllowed() throws {
        let rule = RepeatRule(startAt: t0, cooldownSeconds: 10)
        let manager = makeManager(policy: FakeBackgroundPolicy(allowed: true))
        let routine = try manager.add(title: "Due routine", routine: rule, now: t0)
        XCTAssertEqual(try manager.tick(now: t0), 1)
        XCTAssertEqual(manager.tasks[0].state, .active)
        XCTAssertEqual(manager.tasks[0].id, routine.id)
    }
}

