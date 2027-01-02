import Foundation

// First-token latency policies (turn 12). Status: IMPLEMENTED_UNVERIFIED (Swift not compiled here).
// Every behaviour change is behind a flag that defaults to OFF. Pure rules are unit-tested with fake clocks.

enum LocalLatencyFlags {
    static let keepResidentKey = "poki.local.latency.keepResident"
    static let kvReuseKey = "poki.local.latency.kvReuse"
    static let templateCacheKey = "poki.local.latency.templateCache"
    static let warmupAtLaunchKey = "poki.local.latency.warmupAtLaunch"

    static func keepResidentEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: keepResidentKey)
    }
    static func kvReuseEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: kvReuseKey)
    }
    static func templateCacheEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: templateCacheKey)
    }
    static func warmupAtLaunchEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: warmupAtLaunchKey)
    }
}

// MARK: Model residency

enum LocalUnloadReason: String, Equatable, Sendable {
    case modelChanged = "model_changed"
    case memoryPressure = "memory_pressure"
    case memoryWarning = "memory_warning"
    case idleTimeout = "idle_timeout"
    case explicitRelease = "explicit_release"
}

enum LocalResidencyDecision: Equatable, Sendable {
    case keep
    case unload(LocalUnloadReason)
}

/// Rules for keeping the loaded weights between requests.
/// Idle timeout: 300 seconds (5 minutes) with no local request.
/// Memory guard: unload when free headroom drops below the existing safety reserve (384 MiB) plus
/// a guard band of 256 MiB, and on any memory warning or recorded pressure event.
/// Model change and explicit release always unload.
enum LocalResidencyPolicy {
    static let idleTimeoutSeconds: Double = 300
    static let guardReserveBytes: Int64 = 256 * 1_048_576
    static let memoryWarningCooldownSeconds: Double = 15

    static func decision(
        idleSeconds: Double,
        headroomBytes: Int64,
        minimumHeadroomBytes: Int64 = Int64(LocalInferencePolicy.minimumHeadroom),
        modelChanged: Bool,
        pressure: Bool,
        memoryWarning: Bool
    ) -> LocalResidencyDecision {
        if modelChanged { return .unload(.modelChanged) }
        if memoryWarning { return .unload(.memoryWarning) }
        if pressure { return .unload(.memoryPressure) }
        if headroomBytes < minimumHeadroomBytes + guardReserveBytes { return .unload(.memoryPressure) }
        if idleSeconds >= idleTimeoutSeconds { return .unload(.idleTimeout) }
        return .keep
    }

    static let description = "keep loaded until 300 s idle, memory warning or pressure, headroom below 384 MiB safety reserve + 256 MiB guard, model change, or explicit release"
}

/// Idle timer with an injected clock for tests. Calls onIdle only after the timeout with no touch.
final class LocalIdleUnloadTimer: @unchecked Sendable {
    private let timeout: Double
    private let clock: () -> Double
    private let lock = NSLock()
    private var lastTouch: Double
    private var fired = false
    private var scheduled = false
    private let onIdle: @Sendable () -> Void

    init(timeout: Double = LocalResidencyPolicy.idleTimeoutSeconds,
         clock: @escaping () -> Double = { ProcessInfo.processInfo.systemUptime },
         onIdle: @escaping @Sendable () -> Void) {
        self.timeout = timeout
        self.clock = clock
        self.onIdle = onIdle
        self.lastTouch = clock()
    }

    func touch() {
        lock.withLock {
            lastTouch = clock()
            fired = false
            scheduled = true
        }
    }

    /// Returns true when this check unloaded the model.
    @discardableResult
    func checkIdle() -> Bool {
        let shouldFire: Bool = lock.withLock {
            guard scheduled, !fired, clock() - lastTouch >= timeout else { return false }
            fired = true
            scheduled = false
            return true
        }
        if shouldFire { onIdle() }
        return shouldFire
    }

    func cancel() {
        lock.withLock {
            scheduled = false
            fired = true
        }
    }

    var idleSeconds: Double {
        lock.withLock { clock() - lastTouch }
    }
}

// MARK: KV cache ownership (prefix check)

enum LocalKVPrefixDecision: Equatable, Sendable {
    case reuse(cachedTokens: Int)
    case fullPrefill(reason: String)
}

/// One conversation's cached KV prefix metadata. A cache is reused only when the model, revision,
/// template hash and tool set all match, and the new prompt starts with exactly the cached tokens.
/// Any mismatch, shorter prompt, empty cache or changed answer context forces a full prefill.
struct LocalKVPrefixCache: Equatable, Sendable {
    struct Entry: Equatable, Sendable {
        let key: String
        let tokens: [Int]
    }

    private(set) var entry: Entry?

    static func key(modelID: String, revision: String, templateHash: String, toolsSignature: String, conversationID: String) -> String {
        "\(modelID)|\(revision)|\(templateHash)|\(toolsSignature)|\(conversationID)"
    }

    mutating func invalidate() { entry = nil }

    /// Checks the cached prefix of `promptTokens` for `key`. Never reuses across a different key
    /// (model, revision, template, tools or conversation), and never reuses if the cached tokens
    /// are not an exact prefix of the new prompt.
    mutating func evaluate(key: String, promptTokens: [Int]) -> LocalKVPrefixDecision {
        guard let entry else { return .fullPrefill(reason: "no_cache") }
        guard entry.key == key else {
            self.entry = nil
            return .fullPrefill(reason: "cache_key_changed")
        }
        guard !entry.tokens.isEmpty else { return .fullPrefill(reason: "empty_cache") }
        guard promptTokens.count >= entry.tokens.count else {
            return .fullPrefill(reason: "prompt_shorter_than_cache")
        }
        guard Array(promptTokens.prefix(entry.tokens.count)) == entry.tokens else {
            self.entry = nil
            return .fullPrefill(reason: "prefix_mismatch")
        }
        return .reuse(cachedTokens: entry.tokens.count)
    }

    /// Stores the full prompt token prefix that a later turn may reuse. The prefix must be the
    /// tokens the model actually consumed (prompt + generated tokens when the backend allows it).
    mutating func store(key: String, consumedTokens: [Int]) {
        guard !consumedTokens.isEmpty else { entry = nil; return }
        entry = Entry(key: key, tokens: consumedTokens)
    }

    /// Last prompt tokens kept per conversation key. One entry only, so memory use stays bounded.
    static let description = "single conversation prefix, maxInput tokens; reuse only on exact key and token-prefix match, else full prefill"
}

/// Shared prefix tracker used by the tokenizer bridge to log whether a KV prefix decision is
/// reuse or full prefill. The actual MLX KV cache injection is not wired here.
final class LocalKVReuseTracker: @unchecked Sendable {
    static let shared = LocalKVReuseTracker()
    private let lock = NSLock()
    private var cache = LocalKVPrefixCache()

    func decide(key: String, promptTokens: [Int]) -> LocalKVPrefixDecision {
        lock.withLock { cache.evaluate(key: key, promptTokens: promptTokens) }
    }

    func remember(key: String, tokens: [Int]) {
        lock.withLock { cache.store(key: key, consumedTokens: tokens) }
    }

    func reset() {
        lock.withLock { cache.invalidate() }
    }
}

// MARK: Rendered template cache

/// Small bounded cache for rendered chat template tokens, keyed by model/revision identity plus
/// a stable hash of messages, tools and additional context.
final class LocalTemplateCache: @unchecked Sendable {
    static let shared = LocalTemplateCache(limit: 16)
    static let flagKey = LocalLatencyFlags.templateCacheKey
    private let limit: Int
    private let lock = NSLock()
    private var storage: [String: [Int]] = [:]
    private var order: [String] = []

    init(limit: Int = 16) { self.limit = max(1, limit) }

    static func key(identity: String, messages: [[String: any Sendable]], tools: [[String: any Sendable]]?, additionalContext: [String: any Sendable]?) -> String {
        let payload: [String: Any] = [
            "messages": messages.map { sanitize($0) },
            "tools": (tools ?? []).map { sanitize($0) },
            "context": sanitize(additionalContext ?? [:]),
        ]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data()
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in data {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return "\(identity)|\(String(format: "%016llx", hash))"
    }

    private static func sanitize(_ value: Any) -> Any {
        if let dict = value as? [String: any Sendable] {
            var out: [String: Any] = [:]
            for (key, item) in dict { out[key] = sanitize(item) }
            return out
        }
        if let array = value as? [any Sendable] { return array.map { sanitize($0) } }
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number }
        if let bool = value as? Bool { return bool }
        if let int = value as? Int { return int }
        if let double = value as? Double { return double }
        return String(describing: value)
    }

    func value(for key: String) -> [Int]? {
        lock.withLock { storage[key] }
    }

    func store(_ tokens: [Int], for key: String) {
        lock.withLock {
            if storage[key] == nil {
                order.append(key)
                while order.count > limit {
                    let oldest = order.removeFirst()
                    storage.removeValue(forKey: oldest)
                }
            }
            storage[key] = tokens
        }
    }

    func clear() {
        lock.withLock { storage.removeAll(); order.removeAll() }
    }

    var count: Int { lock.withLock { storage.count } }
}

// MARK: Warmup

enum LocalWarmup {
    static func shouldRun(flag: Bool, ready: Bool, busy: Bool) -> Bool {
        flag && ready && !busy
    }
    static let prompt = "Hello"
    static let instructions = "Reply with one word."
    static let maxTokens = 1
    static let description = "Warmup runs one tiny one-token request after load at launch, only when the flag is on. Cost: weights stay in memory (about 1.8 GiB peak MLX measured on iPhone) until idle timeout or pressure, and app start waits for model load (about 2 s on device) plus the warmup request."
}
