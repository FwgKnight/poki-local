import Foundation

/// One local generation request for the lifecycle queue.
struct LocalGenerationRequest: Equatable, Sendable {
    let prompt: String
    let instructions: String
    let maxTokens: Int
    let temperature: Float
    let modelID: String
    let revision: String
    let profile: String
}

enum LocalLifecycleError: Error, Equatable, Sendable {
    case cancelled
    case queueFull
    case modelLoadFailed(String)
    case generationFailed(String)
    case reclamationFailed(liveAllocations: Int)
}

/// Small backend boundary. Production code wraps MLX behind it; tests use a fake backend.
/// A backend must never report loaded when no weights are resident.
protocol LocalInferenceBackend: AnyObject, Sendable {
    var isLoaded: Bool { get }
    func load(modelID: String, revision: String, profile: String) async throws
    func generate(_ request: LocalGenerationRequest, onText: (@Sendable (String) -> Void)?) async throws -> String
    func cancel() async
    func unload() async
    func liveAllocations() -> Int
}

/// Serialized local inference lifecycle:
/// - one request runs at a time, the rest wait in FIFO order;
/// - a cancelled active request drains and releases its slot;
/// - a cancelled waiting request never runs;
/// - idle unloading uses a configurable warm-model retention timer;
/// - a model switch unloads the old model and verifies reclamation before loading a new one;
/// - reclamation failures are recorded and block further loads until allocations return to zero.
actor LocalInferenceLifecycle {
    struct Policy: Equatable, Sendable {
        var warmModelRetentionSeconds: TimeInterval = 60
        var maximumQueuedRequests: Int = 8
        var recycleOnCancellation: Bool = true
    }

    private let backend: any LocalInferenceBackend
    private let now: @Sendable () -> Date
    private var policy: Policy
    private var activeID: UUID?
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Bool, Never>)] = []
    private var loadedKey: String?
    private var lastUsed: Date?
    private var pendingLeak = false

    private(set) var reclamationFailures = 0
    private(set) var loadFailures = 0
    private(set) var completedRequests = 0
    private(set) var cancelledRequests = 0
    private(set) var lastError: LocalLifecycleError?

    init(backend: any LocalInferenceBackend, policy: Policy = Policy(),
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.backend = backend
        self.policy = policy
        self.now = now
    }

    func updatePolicy(_ policy: Policy) {
        self.policy = policy
    }

    func currentPolicy() -> Policy { policy }

    var activeRequestID: UUID? { activeID }
    var waitingCount: Int { waiters.count }

    private func key(for request: LocalGenerationRequest) -> String {
        "\(request.modelID)@\(request.revision)#\(request.profile)"
    }

    private func acquire(_ id: UUID) async -> Bool {
        if Task.isCancelled { return false }
        if activeID == nil && waiters.isEmpty {
            activeID = id
            return true
        }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            waiters.append((id, continuation))
        }
    }

    private func cancelWaiting(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        let waiter = waiters.remove(at: index)
        waiter.continuation.resume(returning: false)
    }

    private func releaseSlot(_ id: UUID) {
        guard activeID == id else { return }
        if !waiters.isEmpty {
            let next = waiters.removeFirst()
            activeID = next.id
            next.continuation.resume(returning: true)
        } else {
            activeID = nil
        }
    }

    private func unloadAndVerify() async -> Bool {
        await backend.unload()
        let allocations = backend.liveAllocations()
        loadedKey = nil
        if allocations > 0 {
            pendingLeak = true
            reclamationFailures += 1
            lastError = .reclamationFailed(liveAllocations: allocations)
            return false
        }
        pendingLeak = false
        return true
    }

    private func ensureLoaded(for request: LocalGenerationRequest) async throws {
        if let loadedKey, loadedKey == key(for: request), backend.isLoaded {
            return
        }
        if pendingLeak && backend.liveAllocations() > 0 {
            let error = LocalLifecycleError.reclamationFailed(liveAllocations: backend.liveAllocations())
            lastError = error
            throw error
        }
        if backend.isLoaded || loadedKey != nil {
            let ok = await unloadAndVerify()
            if !ok {
                let error = LocalLifecycleError.reclamationFailed(liveAllocations: backend.liveAllocations())
                lastError = error
                throw error
            }
        }
        do {
            try await backend.load(modelID: request.modelID, revision: request.revision, profile: request.profile)
            guard backend.isLoaded else {
                throw LocalLifecycleError.modelLoadFailed("backend did not report loaded")
            }
            loadedKey = key(for: request)
            lastUsed = now()
        } catch {
            loadFailures += 1
            loadedKey = nil
            let mapped: LocalLifecycleError = (error as? LocalLifecycleError)
                ?? .modelLoadFailed(String(describing: type(of: error)))
            lastError = mapped
            throw mapped
        }
    }

    /// Runs one request. Only one request runs at a time; callers wait in FIFO order.
    func submit(_ request: LocalGenerationRequest,
                onText: (@Sendable (String) -> Void)? = nil) async throws -> String {
        if Task.isCancelled {
            cancelledRequests += 1
            throw LocalLifecycleError.cancelled
        }
        if activeID != nil && waiters.count >= policy.maximumQueuedRequests {
            throw LocalLifecycleError.queueFull
        }
        let id = UUID()
        let acquired = await withTaskCancellationHandler {
            await self.acquire(id)
        } onCancel: {
            Task { await self.cancelWaiting(id) }
        }
        guard acquired else {
            cancelledRequests += 1
            throw LocalLifecycleError.cancelled
        }

        do {
            if Task.isCancelled { throw LocalLifecycleError.cancelled }
            try await ensureLoaded(for: request)
            if Task.isCancelled { throw LocalLifecycleError.cancelled }
            let answer = try await backend.generate(request, onText: onText)
            if Task.isCancelled { throw LocalLifecycleError.cancelled }
            lastUsed = now()
            completedRequests += 1
            releaseSlot(id)
            return answer
        } catch {
            let mapped: LocalLifecycleError
            if error is CancellationError {
                mapped = .cancelled
            } else if let lifecycleError = error as? LocalLifecycleError {
                mapped = lifecycleError
            } else {
                mapped = .generationFailed(String(describing: type(of: error)))
            }
            if mapped == .cancelled {
                cancelledRequests += 1
                await backend.cancel()
                if policy.recycleOnCancellation {
                    _ = await unloadAndVerify()
                }
            }
            lastError = mapped
            releaseSlot(id)
            throw mapped
        }
    }

    /// Cancels the active generation. The active request drains and releases its slot in `submit`.
    func cancelActive() async {
        guard activeID != nil else { return }
        await backend.cancel()
    }

    /// Unloads an idle warm model after the configured retention time. Returns true when unloaded.
    @discardableResult
    func idleUnloadIfNeeded(at date: Date? = nil) async -> Bool {
        guard activeID == nil else { return false }
        guard backend.isLoaded || loadedKey != nil else { return false }
        let current = date ?? now()
        guard let lastUsed, current.timeIntervalSince(lastUsed) >= policy.warmModelRetentionSeconds else {
            return false
        }
        return await unloadAndVerify()
    }

    /// Explicit shutdown: waits for no request and releases the loaded model.
    @discardableResult
    func shutdown() async -> Bool {
        await unloadAndVerify()
    }
}
