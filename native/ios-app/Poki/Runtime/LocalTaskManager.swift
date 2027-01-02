import Foundation

// Task manager and repeating routines (charter Phase 17). Status: IMPLEMENTED_UNVERIFIED.
// Pure logic with injected persistence, clock and background policy. No real iOS background
// scheduling exists here. iPhone evidence is required for anything that runs on device.

enum LocalTaskState: String, Codable, CaseIterable, Sendable {
    case active, queued, paused, completed, failed, cancelled
}

enum TaskCompletionCondition: Equatable, Codable, Sendable {
    case manual
    case onSuccess
    case afterRuns(Int)
}

/// Repeat rule for a routine task. Nil fields mean "no limit from this rule".
struct RepeatRule: Equatable, Codable, Sendable {
    var startAt: Date?
    var stopAt: Date?
    var maxRuns: Int?
    var maxDurationSeconds: TimeInterval?
    var maxConsecutiveFailures: Int?
    var cooldownSeconds: TimeInterval
    var completion: TaskCompletionCondition

    init(startAt: Date? = nil, stopAt: Date? = nil, maxRuns: Int? = nil, maxDurationSeconds: TimeInterval? = nil, maxConsecutiveFailures: Int? = nil, cooldownSeconds: TimeInterval = 0, completion: TaskCompletionCondition = .manual) {
        self.startAt = startAt
        self.stopAt = stopAt
        self.maxRuns = maxRuns
        self.maxDurationSeconds = maxDurationSeconds
        self.maxConsecutiveFailures = maxConsecutiveFailures
        self.cooldownSeconds = max(0, cooldownSeconds)
        self.completion = completion
    }
}

/// Saved position of a task. Survives an app restart through `TaskCheckpointPersistence`.
struct LocalTaskCheckpoint: Codable, Equatable, Sendable {
    var schemaVersion: Int = 1
    var taskID: UUID
    var savedAt: Date
    var step: Int
    var note: String
    var maxAgeSeconds: TimeInterval
}

enum CheckpointRevalidation: Equatable, Sendable {
    case valid
    case wrongTask
    case unsupportedVersion(Int)
    case futureTimestamp
    case expired(ageSeconds: TimeInterval)

    var isValid: Bool { self == .valid }

    var reason: String {
        switch self {
        case .valid: return "valid"
        case .wrongTask: return "checkpoint belongs to another task"
        case .unsupportedVersion(let version): return "checkpoint version \(version) is not supported"
        case .futureTimestamp: return "checkpoint time is in the future"
        case .expired(let age): return "checkpoint expired after \(Int(age)) seconds; it needs revalidation"
        }
    }
}

extension LocalTaskCheckpoint {
    /// Revalidation before a task is resumed after a restart or a pause.
    func revalidate(for taskID: UUID, at now: Date) -> CheckpointRevalidation {
        if schemaVersion != 1 { return .unsupportedVersion(schemaVersion) }
        if self.taskID != taskID { return .wrongTask }
        if savedAt > now { return .futureTimestamp }
        let age = now.timeIntervalSince(savedAt)
        if age > maxAgeSeconds { return .expired(ageSeconds: age) }
        return .valid
    }
}

struct LocalTaskRecord: Codable, Equatable, Identifiable, Sendable {
    var id: UUID = UUID()
    var title: String
    var state: LocalTaskState
    var createdAt: Date
    var startedAt: Date?
    var finishedAt: Date?
    var runs: Int = 0
    var consecutiveFailures: Int = 0
    var lastFinishedAt: Date?
    var nextRunAt: Date?
    var checkpoint: LocalTaskCheckpoint?
    var note: String?
    var routine: RepeatRule?
}

protocol TaskCheckpointPersistence {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

final class InMemoryTaskCheckpointPersistence: TaskCheckpointPersistence {
    private var stored: Data?
    init(initial: Data? = nil) { stored = initial }
    func load() throws -> Data? { stored }
    func save(_ data: Data) throws { stored = data }
}

/// Honest background limit. The app can run work only while iOS lets it run: in the foreground
/// or during the short background grace period (about 30 seconds on current iOS). Poki does not
/// promise unattended or overnight runs.
protocol TaskBackgroundPolicy {
    /// True only when the app may start routine work right now.
    func allowsBackgroundWork() -> Bool
    /// Seconds iOS grants before the app is suspended.
    var maximumBackgroundSeconds: TimeInterval { get }
}

struct FakeBackgroundPolicy: TaskBackgroundPolicy {
    var allowed: Bool = true
    var maximumBackgroundSeconds: TimeInterval = 30
    func allowsBackgroundWork() -> Bool { allowed }
}

/// Caller reports the real app state. In the background the policy says no, because iOS gives
/// only a short grace period and does not guarantee execution.
struct SystemBackgroundPolicy: TaskBackgroundPolicy {
    let isForegroundActive: Bool
    let maximumBackgroundSeconds: TimeInterval = 30
    func allowsBackgroundWork() -> Bool { isForegroundActive }
}

final class LocalTaskManager {
    static let limitationsNote = "iOS limits background execution: routines start only while the app is active or during the short background grace period (about 30 seconds). Poki does not promise unattended runs; a routine that is due while the app is suspended waits until the app is active again."

    private let persistence: TaskCheckpointPersistence
    private let backgroundPolicy: TaskBackgroundPolicy
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private(set) var tasks: [LocalTaskRecord] = []
    private(set) var lastSkipReason: String?
    private(set) var lastBackgroundDecision: Bool = true

    init(persistence: TaskCheckpointPersistence, backgroundPolicy: TaskBackgroundPolicy) {
        self.persistence = persistence
        self.backgroundPolicy = backgroundPolicy
    }

    /// Reloads persisted tasks after an app restart and revalidates every saved checkpoint.
    /// A task that was active with an invalid checkpoint is paused with the reason, never
    /// resumed silently.
    func reload(now: Date) throws {
        guard let data = try persistence.load() else {
            tasks = []
            return
        }
        var loaded = try decoder.decode([LocalTaskRecord].self, from: data)
        for index in loaded.indices {
            guard loaded[index].state == .active || loaded[index].state == .paused else { continue }
            if let checkpoint = loaded[index].checkpoint {
                let result = checkpoint.revalidate(for: loaded[index].id, at: now)
                if !result.isValid {
                    loaded[index].state = .paused
                    loaded[index].note = "checkpoint needs revalidation: \(result.reason)"
                }
            }
        }
        tasks = loaded
        try persist()
    }

    private func persist() throws {
        try persistence.save(try encoder.encode(tasks))
    }

    private func index(of id: UUID) -> Int? {
        tasks.firstIndex { $0.id == id }
    }

    @discardableResult
    func add(title: String, routine: RepeatRule? = nil, now: Date) throws -> LocalTaskRecord {
        let finished = routine?.completion == .afterRuns(0)
        let record = LocalTaskRecord(
            title: title, state: finished ? .completed : .queued, createdAt: now,
            note: finished ? "completion condition already met (0 runs)" : nil, routine: routine)
        tasks.append(record)
        try persist()
        return record
    }

    /// Starts the first eligible queued task if the background policy allows work now.
    @discardableResult
    func startNext(now: Date) throws -> LocalTaskRecord? {
        lastBackgroundDecision = backgroundPolicy.allowsBackgroundWork()
        guard lastBackgroundDecision else {
            lastSkipReason = "background work is not allowed now (iOS gives only a short grace period; wait until the app is active)"
            return nil
        }
        guard let index = tasks.firstIndex(where: { $0.state == .queued && ($0.nextRunAt ?? .distantPast) <= now }) else {
            lastSkipReason = "no eligible queued task"
            return nil
        }
        if let rule = tasks[index].routine {
            if let startAt = rule.startAt, now < startAt {
                lastSkipReason = "routine has not reached its start time"
                return nil
            }
            if let stopAt = rule.stopAt, now >= stopAt {
                tasks[index].state = .completed
                tasks[index].finishedAt = now
                tasks[index].note = "stop time reached"
                try persist()
                lastSkipReason = "routine stop time reached"
                return nil
            }
            if let maxRuns = rule.maxRuns, tasks[index].runs >= maxRuns {
                tasks[index].state = .completed
                tasks[index].finishedAt = now
                tasks[index].note = "maximum run count reached"
                try persist()
                lastSkipReason = "routine maximum run count reached"
                return nil
            }
        }
        tasks[index].state = .active
        tasks[index].startedAt = now
        tasks[index].runs += 1
        tasks[index].note = nil
        lastSkipReason = nil
        try persist()
        return tasks[index]
    }

    func saveCheckpoint(id: UUID, step: Int, note: String = "", now: Date) throws {
        guard let index = index(of: id) else { throw TaskManagerError.unknownTask(id) }
        let maxAge = max(60, backgroundPolicy.maximumBackgroundSeconds * 120)
        tasks[index].checkpoint = LocalTaskCheckpoint(
            taskID: id, savedAt: now, step: step, note: note, maxAgeSeconds: maxAge)
        try persist()
    }

    func pause(id: UUID, now: Date) throws {
        guard let index = index(of: id), tasks[index].state == .active || tasks[index].state == .queued else {
            throw TaskManagerError.invalidTransition("only an active or queued task can pause")
        }
        tasks[index].state = .paused
        tasks[index].note = "paused by owner"
        try persist()
    }

    /// Resumes a paused task after revalidating its checkpoint. An invalid checkpoint keeps the
    /// task paused and records why.
    @discardableResult
    func resume(id: UUID, now: Date) throws -> Bool {
        guard let index = index(of: id), tasks[index].state == .paused else {
            throw TaskManagerError.invalidTransition("only a paused task can resume")
        }
        if let checkpoint = tasks[index].checkpoint {
            let result = checkpoint.revalidate(for: id, at: now)
            guard result.isValid else {
                tasks[index].note = "checkpoint needs revalidation: \(result.reason)"
                try persist()
                return false
            }
        }
        tasks[index].state = .active
        tasks[index].note = "resumed after checkpoint revalidation"
        try persist()
        return true
    }

    func cancel(id: UUID, now: Date) throws {
        guard let index = index(of: id) else { throw TaskManagerError.unknownTask(id) }
        tasks[index].state = .cancelled
        tasks[index].finishedAt = now
        tasks[index].note = "cancelled by owner"
        try persist()
    }

    /// Completes or fails an active task. For a routine, the repeat rule decides whether the
    /// task goes back to the queue after its cooldown, pauses at the failure threshold, or ends.
    func finish(id: UUID, success: Bool, now: Date) throws {
        guard let index = index(of: id), tasks[index].state == .active else {
            throw TaskManagerError.invalidTransition("only an active task can finish")
        }
        tasks[index].lastFinishedAt = now
        if success {
            tasks[index].consecutiveFailures = 0
        } else {
            tasks[index].consecutiveFailures += 1
        }
        guard let rule = tasks[index].routine else {
            tasks[index].state = success ? .completed : .failed
            tasks[index].finishedAt = now
            tasks[index].note = success ? "completed" : "failed"
            try persist()
            return
        }
        if !success, let threshold = rule.maxConsecutiveFailures, tasks[index].consecutiveFailures >= max(1, threshold) {
            tasks[index].state = .paused
            tasks[index].note = "failure threshold reached (\(tasks[index].consecutiveFailures) consecutive failures); routine paused"
            try persist()
            return
        }
        if let stopAt = rule.stopAt, now >= stopAt {
            tasks[index].state = .completed
            tasks[index].finishedAt = now
            tasks[index].note = "stop time reached"
        } else if let maxRuns = rule.maxRuns, tasks[index].runs >= maxRuns {
            tasks[index].state = .completed
            tasks[index].finishedAt = now
            tasks[index].note = "maximum run count reached"
        } else if rule.completion == .onSuccess && success {
            tasks[index].state = .completed
            tasks[index].finishedAt = now
            tasks[index].note = "completion condition reached (success)"
        } else if case .afterRuns(let count) = rule.completion, tasks[index].runs >= max(1, count) {
            tasks[index].state = .completed
            tasks[index].finishedAt = now
            tasks[index].note = "completion condition reached (\(count) runs)"
        } else {
            tasks[index].state = .queued
            tasks[index].nextRunAt = now.addingTimeInterval(rule.cooldownSeconds)
            tasks[index].note = success ? "queued for next run after cooldown" : "failed; queued for retry after cooldown"
        }
        try persist()
    }

    /// Applies duration limits, due times and the background policy to routine tasks.
    /// Returns how many tasks changed state.
    @discardableResult
    func tick(now: Date) throws -> Int {
        lastBackgroundDecision = backgroundPolicy.allowsBackgroundWork()
        var changes = 0
        for index in tasks.indices where tasks[index].routine != nil {
            switch tasks[index].state {
            case .active:
                if let maxDuration = tasks[index].routine?.maxDurationSeconds,
                   let startedAt = tasks[index].startedAt,
                   now.timeIntervalSince(startedAt) >= maxDuration {
                    tasks[index].state = .completed
                    tasks[index].finishedAt = now
                    tasks[index].note = "maximum duration reached"
                    changes += 1
                }
            case .queued:
                if let stopAt = tasks[index].routine?.stopAt, now >= stopAt {
                    tasks[index].state = .completed
                    tasks[index].finishedAt = now
                    tasks[index].note = "stop time reached"
                    changes += 1
                } else if !lastBackgroundDecision {
                    lastSkipReason = "background work is not allowed now; routine waits until the app is active"
                } else if tasks[index].nextRunAt == nil || (tasks[index].nextRunAt ?? .distantPast) <= now {
                    if tasks[index].runs > 0 || tasks[index].startedAt == nil {
                        if let started = try startNext(now: now), started.id == tasks[index].id { changes += 1 }
                    }
                }
            default:
                break
            }
        }
        if changes > 0 { try persist() }
        return changes
    }
}

enum TaskManagerError: Error, Equatable {
    case unknownTask(UUID)
    case invalidTransition(String)
}
