import Foundation

// MARK: Feature flags (all default OFF to preserve current behaviour)

enum LocalIntegrationFlags {
    static let memoryKey = "poki.local.integration.memory"
    static let permissionsKey = "poki.local.integration.permissions"
    static let lifecycleKey = "poki.local.integration.lifecycle"

    static func memoryEnabled(in storage: PokiStorage = .live) -> Bool { storage.defaults.bool(forKey: memoryKey) }
    static func setMemoryEnabled(_ enabled: Bool, in storage: PokiStorage = .live) { storage.defaults.set(enabled, forKey: memoryKey) }

    static func permissionsEnabled(in storage: PokiStorage = .live) -> Bool { storage.defaults.bool(forKey: permissionsKey) }
    static func setPermissionsEnabled(_ enabled: Bool, in storage: PokiStorage = .live) { storage.defaults.set(enabled, forKey: permissionsKey) }

    static func lifecycleEnabled(in storage: PokiStorage = .live) -> Bool { storage.defaults.bool(forKey: lifecycleKey) }
    static func setLifecycleEnabled(_ enabled: Bool, in storage: PokiStorage = .live) { storage.defaults.set(enabled, forKey: lifecycleKey) }
}

// MARK: Defaults-backed persistence adapters

final class DefaultsMemoryPersistence: MemoryPersistence {
    static let key = "poki.local.memory.v1"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func load() throws -> Data? { defaults.data(forKey: Self.key) }
    func save(_ data: Data) throws { defaults.set(data, forKey: Self.key) }
}

final class DefaultsPermissionPersistence: PermissionPersistence {
    static let key = "poki.local.permissions.v1"
    private let defaults: UserDefaults
    init(defaults: UserDefaults = .standard) { self.defaults = defaults }
    func load() throws -> Data? { defaults.data(forKey: Self.key) }
    func save(_ data: Data) throws { defaults.set(data, forKey: Self.key) }
}

// MARK: Memory in the chat prompt (only selected records, flag-gated)

enum LocalChatMemory {
    static let promptCharacterLimit = 800
    static let promptRecordLimit = 5

    /// Returns `base` unchanged when the memory flag is OFF. When ON, appends only the records
    /// that `LocalMemoryStore.selectForPrompt` selects (enabled, matching the prompt).
    static func instructions(base: String, prompt: String, storage: PokiStorage = .live) -> String {
        guard LocalIntegrationFlags.memoryEnabled(in: storage) else { return base }
        let store = LocalMemoryStore(persistence: DefaultsMemoryPersistence(defaults: storage.defaults))
        do { try store.reload() } catch { return base }
        let block = store.selectForPrompt(
            query: MemoryQuery(text: prompt, limit: promptRecordLimit),
            characterLimit: promptCharacterLimit)
        guard !block.text.isEmpty else { return base }
        return base + "\n\nMemory (selected records only):\n" + block.text
    }

    @discardableResult
    static func addRecord(kind: LocalMemoryKind, title: String, text: String, tags: [String] = [],
                          storage: PokiStorage = .live) throws -> MemoryRecord {
        let store = LocalMemoryStore(persistence: DefaultsMemoryPersistence(defaults: storage.defaults))
        try store.reload()
        return try store.add(kind: kind, title: title, text: text, tags: tags)
    }
}

// MARK: Tool permission gate (flag-gated)

enum LocalToolGateDecision: Equatable {
    case allowed
    case refused(String)
}

enum LocalToolGate {
    static func requiredPermissions(for tool: String) -> Set<LocalPermissionKind> {
        switch tool {
        case "do": return [.appInteraction, .keyboardMouse]
        case "look", "get_screenshot": return [.screenCapture]
        case "find_app": return [.appInteraction]
        case "finish_task", "ask_user", "report_plan", "status", "skills": return []
        default:
            let lower = tool.lowercased()
            if lower.hasPrefix("web") || lower.contains("connector") || lower.contains("browser") {
                return [.connectors, .network]
            }
            if lower.contains("routine") { return [.routines] }
            if lower.contains("memory") || lower.contains("remember") { return [.memory] }
            if lower.contains("microphone") || lower.contains("voice") || lower.contains("record") { return [.microphone] }
            if lower.contains("file") { return [.files] }
            return [.appInteraction]
        }
    }

    /// Deterministic consequential-action check over the tool name and its arguments.
    static func isConsequential(tool: String, arguments: String) -> Bool {
        let lower = (tool + " " + arguments).lowercased()
        let sensitive: Set<String> = ["send", "buy", "order", "pay", "purchase", "delete", "remove",
                                      "call", "post", "share", "submit", "install", "uninstall", "reset", "erase"]
        let tokens = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return tokens.contains { sensitive.contains($0) }
    }

    /// Tool requests are refused when a required permission is missing. A consequential request
    /// is refused here with `needs_confirmation` because this path has no owner confirmation yet.
    /// When the permissions flag is OFF this returns `.allowed` (old behaviour).
    static func authorize(toolName: String, arguments: String, storage: PokiStorage = .live) -> LocalToolGateDecision {
        guard LocalIntegrationFlags.permissionsEnabled(in: storage) else { return .allowed }
        let center = LocalPermissionCenter(persistence: DefaultsPermissionPersistence(defaults: storage.defaults))
        do {
            try center.reload()
        } catch {
            return .refused("not_sent: the permission file could not be read. Tools are blocked until the owner fixes it. Nothing was sent.")
        }
        let request = PermissionRequest(
            toolName: toolName,
            requiredPermissions: requiredPermissions(for: toolName),
            consequential: isConsequential(tool: toolName, arguments: arguments),
            summary: "tool \(toolName)")
        switch center.authorize(request) {
        case .allowed:
            return .allowed
        case .requiresConfirmation:
            return .refused("not_sent: needs_confirmation: \(toolName) needs owner confirmation before it runs. Nothing was sent.")
        case .denied(let reason):
            return .refused("not_sent: \(reason). Nothing was sent.")
        }
    }

    /// Plain reason shown to the owner for a consequential action that needs confirmation.
    static func confirmationReason(toolName: String, arguments: String) -> String {
        "The call \(toolName) is consequential: its tool name or arguments match a rule such as send, buy, delete or pay. It changes something outside Poki, so it runs only after the owner approves this exact call."
    }

    /// Returns the one-time confirmation token for a consequential call when the permissions
    /// flag is ON. The owner decision is recorded by `LocalConfirmationFlow`; the token is
    /// single-use and bound to the exact request.
    static func confirmationToken(toolName: String, arguments: String, storage: PokiStorage = .live) -> ConsequentialConfirmation? {
        guard LocalIntegrationFlags.permissionsEnabled(in: storage) else { return nil }
        let center = LocalPermissionCenter(persistence: DefaultsPermissionPersistence(defaults: storage.defaults))
        guard (try? center.reload()) != nil else { return nil }
        let request = PermissionRequest(
            toolName: toolName,
            requiredPermissions: requiredPermissions(for: toolName),
            consequential: isConsequential(tool: toolName, arguments: arguments),
            summary: "tool \(toolName)")
        if case .requiresConfirmation(let token) = center.authorize(request) { return token }
        return nil
    }

    /// Second check after the owner approved: passes the one-time confirmation token to the
    /// permission center. Only an approved, unexpired token opens the gate for this call.
    static func authorize(toolName: String, arguments: String, storage: PokiStorage = .live, approvedConfirmation: ConsequentialConfirmation) -> LocalToolGateDecision {
        guard LocalIntegrationFlags.permissionsEnabled(in: storage) else { return .allowed }
        let center = LocalPermissionCenter(persistence: DefaultsPermissionPersistence(defaults: storage.defaults))
        do {
            try center.reload()
        } catch {
            return .refused("not_sent: the permission file could not be read. Tools are blocked until the owner fixes it. Nothing was sent.")
        }
        switch center.confirm(approvedConfirmation, approved: true) {
        case .allowed:
            return .allowed
        case .requiresConfirmation:
            return .refused("not_sent: needs_confirmation: \(toolName) still needs owner confirmation. Nothing was sent.")
        case .denied(let reason):
            return .refused("not_sent: \(reason). Nothing was sent.")
        }
    }

    /// Owner-side grant used by settings; the only way the gate opens.
    static func grant(_ kind: LocalPermissionKind, storage: PokiStorage = .live) throws {
        let center = LocalPermissionCenter(persistence: DefaultsPermissionPersistence(defaults: storage.defaults))
        try center.reload()
        _ = try center.grant(kind, source: .ownerSettings)
    }

    static func revoke(_ kind: LocalPermissionKind, storage: PokiStorage = .live) throws {
        let center = LocalPermissionCenter(persistence: DefaultsPermissionPersistence(defaults: storage.defaults))
        try center.reload()
        _ = try center.revoke(kind, source: .ownerSettings)
    }
}

// MARK: Model list bridge (real BacktapeModel.choices -> catalog / manager)

enum LocalModelListBridge {
    static func catalogEntries(from choices: [BacktapeModel.Choice]) -> [LocalModelCatalogEntry] {
        choices.map { choice in
            let files = zip(choice.files, choice.sizes).map { name, size in
                LocalModelCatalogFile(name: name, sizeBytes: size, sha256: nil)
            }
            return LocalModelCatalogEntry(
                schemaVersion: 1, id: choice.id, family: choice.name, revision: choice.revision,
                format: "mlx", quantization: "4bit", parameters: nil, license: "Apache-2.0",
                source: choice.repo, sizeBytes: choice.bytes, contextLimit: 4_096,
                roles: ["chat", "decisions"], compatibility: .likely, measured: false, files: files)
        }
    }

    static func catalog(from choices: [BacktapeModel.Choice]) -> LocalModelCatalogRecord {
        LocalModelCatalogRecord(schemaVersion: 1, version: "backtape-choices", generatedAt: "2026-11-15",
                     entries: catalogEntries(from: choices))
    }

    /// The catalog built from the real local model list the app shows today.
    @MainActor
    static func appCatalog() -> LocalModelCatalogRecord { catalog(from: BacktapeModel.choices) }

    @MainActor
    static func catalogEntry(for choice: BacktapeModel.Choice) -> LocalModelCatalogEntry? {
        catalogEntries(from: [choice]).first
    }
}

// MARK: Lifecycle queue wired to the existing inference entry point (flag-gated)

/// Backend adapter around `BacktapeModel`. It uses only the existing public entry points
/// (`ready`, `choice`, `respond`, `cancel`). Byte-level MLX reclamation still happens inside
/// `BacktapeModel`; this adapter reports resident state, not MLX byte counters.
final class BacktapeLifecycleBackend: LocalInferenceBackend, @unchecked Sendable {
    private let lock = NSLock()
    private var loadedFlag = false

    var isLoaded: Bool {
        lock.lock()
        defer { lock.unlock() }
        return loadedFlag
    }

    func load(modelID: String, revision: String, profile: String) async throws {
        let ready = await MainActor.run {
            BacktapeModel.shared.choice.id == modelID
                && BacktapeModel.shared.choice.revision == revision
                && BacktapeModel.shared.ready
        }
        guard ready else {
            throw LocalLifecycleError.modelLoadFailed("Download the selected local model first. No cloud fallback.")
        }
        lock.lock()
        loadedFlag = true
        lock.unlock()
    }

    func generate(_ request: LocalGenerationRequest, onText: (@Sendable (String) -> Void)?) async throws -> String {
        let callback: (@MainActor @Sendable (String) -> Void)? = onText.map { sendable in { text in sendable(text) } }
        let task = Task { @MainActor in
            await BacktapeModel.shared.respond(
                to: request.prompt, instructions: request.instructions,
                maxTokens: request.maxTokens, temperature: request.temperature,
                trace: false, onText: callback)
        }
        guard let answer = await task.value, !answer.isEmpty else {
            throw LocalLifecycleError.generationFailed("Local model returned no answer.")
        }
        return answer
    }

    func cancel() async {
        await MainActor.run { BacktapeModel.shared.cancel() }
    }

    func unload() async {
        await MainActor.run { BacktapeModel.shared.cancel() }
        lock.lock()
        loadedFlag = false
        lock.unlock()
    }

    func liveAllocations() -> Int { isLoaded ? 1 : 0 }
}

enum LocalLifecycleEntry {
    private static let lifecycle = LocalInferenceLifecycle(backend: BacktapeLifecycleBackend())

    /// The single local chat entry point. With the flag OFF the old `BacktapeModel.respond` path
    /// runs unchanged. With the flag ON requests pass through the serialized lifecycle queue,
    /// using the pinned revision from the real local model list.
    @MainActor
    static func respond(model: BacktapeModel, prompt: String, instructions: String,
                        maxTokens: Int, temperature: Float, storage: PokiStorage = .live) async -> String? {
        guard LocalIntegrationFlags.lifecycleEnabled(in: storage) else {
            return await model.respond(to: prompt, instructions: instructions,
                                       maxTokens: maxTokens, temperature: temperature, trace: true)
        }
        guard let entry = LocalModelListBridge.catalogEntry(for: model.choice) else { return nil }
        let request = LocalGenerationRequest(prompt: prompt, instructions: instructions,
                                             maxTokens: maxTokens, temperature: temperature,
                                             modelID: entry.id, revision: entry.revision, profile: "minimal")
        do {
            return try await lifecycle.submit(request)
        } catch {
            return nil
        }
    }
}

// MARK: Routing classifier and persistent local-only gate (Phase 10)

enum LocalTaskCategory: String, CaseIterable, Codable, Sendable {
    case chat
    case coding
    case reasoning
    case structuredOutput = "structured_output"
    case automation
    case vision
    case memory
}

/// Deterministic keyword classifier. No model, no network, same input always gives same category.
enum LocalTaskClassifier {
    static func classify(_ input: String) -> LocalTaskCategory {
        let lower = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return .chat }
        if lower.hasPrefix("/act ") { return .automation }
        if lower.hasPrefix("/chat ") { return .chat }
        func hasAny(_ phrases: [String]) -> Bool { phrases.contains { lower.contains($0) } }

        if lower.hasPrefix("remember") || lower.hasPrefix("forget") || lower.hasPrefix("note that")
            || hasAny(["my preference", "i prefer", "save this", "what do you remember"]) {
            return .memory
        }
        if hasAny(["screenshot", "screen capture", "what is on the screen", "what's on the screen",
                   "this image", "this photo", "ocr", "read the screen"]) {
            return .vision
        }
        if hasAny(["swift function", "python", "javascript", "sql", "regex", "compile", "debug",
                   "refactor", "write a function", "write code", "code that"]) || lower.contains("```") {
            return .coding
        }
        if hasAny(["json", "schema", "csv", "yaml", "xml", "table with columns", "structured output",
                   "format as a table"]) {
            return .structuredOutput
        }
        if hasAny(["open ", "launch ", "tap ", "swipe ", "click ", "scroll ", "install ", "uninstall ",
                   "find app", "navigate to", "settings app", "send a message", "call "]) {
            return .automation
        }
        if hasAny(["why ", "prove", "explain why", "step by step", "logic puzzle", "calculate", "solve",
                   "how many", "trade-off"]) {
            return .reasoning
        }
        return .chat
    }
}

enum LocalOnlyError: Error, Equatable {
    case blocked(String)

    var message: String {
        switch self {
        case .blocked(let message): return message
        }
    }
}

/// Persistent local-only switch. When ON, every cloud or account path is refused with a clear
/// message. Default is OFF so existing account features keep working until the owner turns it on.
enum LocalOnlyGate {
    static let defaultsKey = "poki.local.only"

    static func isEnabled(in storage: PokiStorage = .live) -> Bool {
        storage.defaults.bool(forKey: defaultsKey)
    }

    static func setEnabled(_ enabled: Bool, in storage: PokiStorage = .live) {
        storage.defaults.set(enabled, forKey: defaultsKey)
    }

    /// A refusal message for a cloud/account provider, or nil when local-only is OFF.
    static func refusal(provider: String, storage: PokiStorage = .live) -> String? {
        guard isEnabled(in: storage) else { return nil }
        return "Local-only mode is on. \(provider) is a cloud or account path and is blocked. Nothing was sent. Turn off Local-only in Settings to use \(provider)."
    }

    /// Local work stays allowed in local-only mode; cloud requests throw a clear refusal.
    static func allowsCloudRequest(provider: String, storage: PokiStorage = .live) throws {
        if let refusal = refusal(provider: provider, storage: storage) {
            throw LocalOnlyError.blocked(refusal)
        }
    }

    static func allowsLocalWork(storage: PokiStorage = .live) -> Bool { true }

    /// Category route: local categories stay local; no category silently escalates to cloud.
    static func route(for input: String, cloudProvider: String, storage: PokiStorage = .live) throws -> LocalTaskCategory {
        let category = LocalTaskClassifier.classify(input)
        try allowsCloudRequest(provider: cloudProvider, storage: storage)
        return category
    }
}
