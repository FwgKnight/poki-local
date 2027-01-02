import XCTest
@testable import Poki

final class LocalIntegrationTests: XCTestCase {
    private func freshStorage() -> (PokiStorage, UserDefaults) {
        let name = "poki.integration.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defaults.removePersistentDomain(forName: name)
        let storage = PokiStorage(defaults: defaults, appGroupDefaults: defaults,
                                  keychainService: "test.keychain", codexService: "test.codex",
                                  codexHome: URL(fileURLWithPath: "/tmp/poki-codex-test"),
                                  pairingFileURL: URL(fileURLWithPath: "/tmp/poki-pairing-test.plist"))
        return (storage, defaults)
    }

    func testFlagsDefaultOffAndTogglePerStorage() {
        let (storage, defaults) = freshStorage()
        XCTAssertFalse(LocalIntegrationFlags.memoryEnabled(in: storage))
        XCTAssertFalse(LocalIntegrationFlags.permissionsEnabled(in: storage))
        XCTAssertFalse(LocalIntegrationFlags.lifecycleEnabled(in: storage))
        LocalIntegrationFlags.setMemoryEnabled(true, in: storage)
        LocalIntegrationFlags.setPermissionsEnabled(true, in: storage)
        LocalIntegrationFlags.setLifecycleEnabled(true, in: storage)
        XCTAssertTrue(LocalIntegrationFlags.memoryEnabled(in: storage))
        XCTAssertTrue(LocalIntegrationFlags.permissionsEnabled(in: storage))
        XCTAssertTrue(LocalIntegrationFlags.lifecycleEnabled(in: storage))
        XCTAssertEqual(defaults.bool(forKey: LocalIntegrationFlags.memoryKey), true)
        LocalIntegrationFlags.setLifecycleEnabled(false, in: storage)
        XCTAssertFalse(LocalIntegrationFlags.lifecycleEnabled(in: storage))
    }

    func testMemoryInstructionsUnchangedWhenFlagOff() throws {
        let (storage, _) = freshStorage()
        _ = try LocalChatMemory.addRecord(kind: .userNote, title: "Coffee", text: "owner likes oat latte", storage: storage)
        let base = "Base instructions."
        XCTAssertEqual(LocalChatMemory.instructions(base: base, prompt: "What coffee do I like?", storage: storage), base)
    }

    func testMemoryInstructionsIncludeOnlySelectedRecordsWhenFlagOn() throws {
        let (storage, _) = freshStorage()
        _ = try LocalChatMemory.addRecord(kind: .userNote, title: "Coffee", text: "owner likes oat latte", storage: storage)
        _ = try LocalChatMemory.addRecord(kind: .userNote, title: "Music", text: "owner likes jazz", storage: storage)
        LocalIntegrationFlags.setMemoryEnabled(true, in: storage)
        let result = LocalChatMemory.instructions(base: "Base.", prompt: "coffee preference", storage: storage)
        XCTAssertTrue(result.hasPrefix("Base.\n\nMemory (selected records only):\n"))
        XCTAssertTrue(result.contains("owner likes oat latte"))
        XCTAssertFalse(result.contains("jazz"))
        XCTAssertFalse(result.contains("Music"))
        // No matching record: base is unchanged.
        XCTAssertEqual(LocalChatMemory.instructions(base: "Base.", prompt: "zzzz", storage: storage), "Base.")
        // Disabled records never enter the prompt.
        let store = LocalMemoryStore(persistence: DefaultsMemoryPersistence(defaults: storage.defaults))
        try store.reload()
        let coffee = try XCTUnwrap(store.records.first { $0.title == "Coffee" })
        try store.setDisabled(id: coffee.id, disabled: true)
        XCTAssertEqual(LocalChatMemory.instructions(base: "Base.", prompt: "coffee preference", storage: storage), "Base.")
    }

    func testToolGateAllowsEverythingWhenFlagOff() {
        let (storage, _) = freshStorage()
        XCTAssertEqual(LocalToolGate.authorize(toolName: "do", arguments: #"{"intent":"Delete"}"#, storage: storage), .allowed)
        XCTAssertEqual(LocalToolGate.authorize(toolName: "get_screenshot", arguments: "{}", storage: storage), .allowed)
        XCTAssertEqual(LocalToolGate.authorize(toolName: "unknown_tool", arguments: "{}", storage: storage), .allowed)
    }

    func testToolGateRefusesMissingPermissionWhenFlagOn() throws {
        let (storage, _) = freshStorage()
        LocalIntegrationFlags.setPermissionsEnabled(true, in: storage)
        let refused = LocalToolGate.authorize(toolName: "do", arguments: #"{"intent":"Open Calculator"}"#, storage: storage)
        guard case .refused(let message) = refused else { return XCTFail("Expected refusal") }
        XCTAssertTrue(message.hasPrefix("not_sent: missing permission:"))
        XCTAssertTrue(message.contains("app_interaction"))
        XCTAssertTrue(message.contains("Nothing was sent."))

        try LocalToolGate.grant(.appInteraction, storage: storage)
        guard case .refused(let stillMissing) = LocalToolGate.authorize(toolName: "do", arguments: #"{"intent":"Open Calculator"}"#, storage: storage) else {
            return XCTFail("keyboard_mouse is still missing")
        }
        XCTAssertTrue(stillMissing.contains("keyboard_mouse"))
        try LocalToolGate.grant(.keyboardMouse, storage: storage)
        XCTAssertEqual(LocalToolGate.authorize(toolName: "do", arguments: #"{"intent":"Open Calculator"}"#, storage: storage), .allowed)

        // Screenshot needs screen_capture; read-only tools need nothing.
        guard case .refused(let screenshot) = LocalToolGate.authorize(toolName: "get_screenshot", arguments: "{}", storage: storage) else {
            return XCTFail("Expected screenshot refusal")
        }
        XCTAssertTrue(screenshot.contains("screen_capture"))
        XCTAssertEqual(LocalToolGate.authorize(toolName: "status", arguments: "{}", storage: storage), .allowed)
        XCTAssertEqual(LocalToolGate.authorize(toolName: "finish_task", arguments: "{}", storage: storage), .allowed)

        // Revoking blocks the tool again; grants persist in the same defaults.
        try LocalToolGate.revoke(.keyboardMouse, storage: storage)
        guard case .refused(let revoked) = LocalToolGate.authorize(toolName: "do", arguments: #"{"intent":"Open Calculator"}"#, storage: storage) else {
            return XCTFail("Expected refusal after revoke")
        }
        XCTAssertTrue(revoked.contains("keyboard_mouse"))
    }

    func testToolGateConsequentialActionNeedsConfirmationWhenFlagOn() throws {
        let (storage, _) = freshStorage()
        LocalIntegrationFlags.setPermissionsEnabled(true, in: storage)
        try LocalToolGate.grant(.appInteraction, storage: storage)
        try LocalToolGate.grant(.keyboardMouse, storage: storage)
        XCTAssertTrue(LocalToolGate.isConsequential(tool: "do", arguments: #"{"intent":"Send a message","actions":["tap send"]}"#))
        guard case .refused(let message) = LocalToolGate.authorize(
            toolName: "do", arguments: #"{"intent":"Send a message","actions":["tap send"]}"#, storage: storage) else {
            return XCTFail("Expected needs_confirmation refusal")
        }
        XCTAssertTrue(message.hasPrefix("not_sent: needs_confirmation:"))
        XCTAssertTrue(message.contains("Nothing was sent."))
        // A routine tool requires the routines permission.
        guard case .refused(let routine) = LocalToolGate.authorize(toolName: "start_routine", arguments: "{}", storage: storage) else {
            return XCTFail("Expected routine refusal")
        }
        XCTAssertTrue(routine.contains("routines"))
    }

    @MainActor
    func testModelListBridgeMatchesTheRealLocalModelList() throws {
        let catalog = LocalModelListBridge.appCatalog()
        XCTAssertEqual(catalog.validate(), [])
        XCTAssertEqual(catalog.entries.count, BacktapeModel.choices.count)
        for entry in catalog.entries {
            let choice = try XCTUnwrap(BacktapeModel.choices.first { $0.id == entry.id })
            XCTAssertEqual(entry.revision, choice.revision, "Revision stays pinned to the real choice")
            XCTAssertEqual(entry.sizeBytes, choice.bytes)
            XCTAssertEqual(entry.files.count, choice.files.count)
            XCTAssertEqual(entry.files.map(\.name), choice.files)
            XCTAssertEqual(entry.files.map(\.sizeBytes), choice.sizes)
            XCTAssertTrue(entry.files.allSatisfy { $0.sha256 == nil })
            XCTAssertEqual(entry.compatibility, .likely)
            XCTAssertFalse(entry.measured)
            let single = try XCTUnwrap(LocalModelListBridge.catalogEntry(for: choice))
            XCTAssertEqual(single, entry)
        }
        // The catalog can drive a LocalModelManager with a fake source and file system.
        let source = EmptySource()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: NoFilesFileSystem(), source: source)
        XCTAssertThrowsError(try manager.run(modelID: "qwen3")) { error in
            XCTAssertEqual(error as? LocalModelManagerError, .unknownModel("qwen3"))
        }
        let job = try manager.enqueue(modelID: "qwen3")
        XCTAssertEqual(job.revision, BacktapeModel.choices[0].revision)
    }

    func testClassifierCoversAllSevenCategoriesDeterministically() {
        let cases: [(String, LocalTaskCategory)] = [
            ("Hello, how are you?", .chat),
            ("What is 2 + 3?", .chat),
            ("Write a Swift function that reverses a string", .coding),
            ("Debug this python code ```print(1)```", .coding),
            ("Return JSON with name and count fields", .structuredOutput),
            ("Format as a table with columns name and size", .structuredOutput),
            ("Open Calculator and tap the equals button", .automation),
            ("/act open settings", .automation),
            ("Why does ice float? Explain why step by step", .reasoning),
            ("How many pens are in 3 boxes of 4 and 7 more? Solve it", .reasoning),
            ("What is on the screen? Take a screenshot", .vision),
            ("Read the screen with OCR", .vision),
            ("Remember that I prefer oat milk", .memory),
            ("What do you remember about my coffee?", .memory),
            ("/chat open the pod bay doors", .chat),
        ]
        for (input, expected) in cases {
            XCTAssertEqual(LocalTaskClassifier.classify(input), expected, input)
            XCTAssertEqual(LocalTaskClassifier.classify(input), expected, "Classifier must be deterministic")
        }
        XCTAssertEqual(Set(LocalTaskCategory.allCases).count, 7)
    }

    func testLocalOnlyGateIsPersistentBlocksCloudAndLeavesLocalWork() throws {
        let (storage, defaults) = freshStorage()
        XCTAssertFalse(LocalOnlyGate.isEnabled(in: storage), "Default OFF preserves account features")
        XCTAssertNil(LocalOnlyGate.refusal(provider: "ChatGPT", storage: storage))
        XCTAssertNoThrow(try LocalOnlyGate.allowsCloudRequest(provider: "ChatGPT", storage: storage))

        LocalOnlyGate.setEnabled(true, in: storage)
        XCTAssertTrue(LocalOnlyGate.isEnabled(in: storage))
        XCTAssertEqual(defaults.object(forKey: LocalOnlyGate.defaultsKey) as? Bool, true)
        let refusal = try XCTUnwrap(LocalOnlyGate.refusal(provider: "ChatGPT", storage: storage))
        XCTAssertTrue(refusal.contains("Local-only mode is on"))
        XCTAssertTrue(refusal.contains("ChatGPT"))
        XCTAssertTrue(refusal.contains("Nothing was sent"))
        XCTAssertThrowsError(try LocalOnlyGate.allowsCloudRequest(provider: "ChatGPT", storage: storage)) { error in
            XCTAssertEqual(error as? LocalOnlyError, .blocked(refusal))
            XCTAssertEqual((error as? LocalOnlyError)?.message, refusal)
        }
        // Every provider name is blocked with its own clear message.
        for provider in ["OpenAI", "Claude", "Gemini", "OpenRouter"] {
            XCTAssertThrowsError(try LocalOnlyGate.allowsCloudRequest(provider: provider, storage: storage))
        }
        XCTAssertTrue(LocalOnlyGate.allowsLocalWork(storage: storage))
        XCTAssertThrowsError(try LocalOnlyGate.route(for: "Hello", cloudProvider: "OpenAI", storage: storage))
        // The setting survives a new storage object on the same defaults.
        let reopened = PokiStorage(defaults: defaults, appGroupDefaults: defaults,
                                   keychainService: "test.keychain", codexService: "test.codex",
                                   codexHome: URL(fileURLWithPath: "/tmp/poki-codex-test"),
                                   pairingFileURL: URL(fileURLWithPath: "/tmp/poki-pairing-test.plist"))
        XCTAssertTrue(LocalOnlyGate.isEnabled(in: reopened))
        LocalOnlyGate.setEnabled(false, in: reopened)
        XCTAssertNil(LocalOnlyGate.refusal(provider: "ChatGPT", storage: reopened))
        XCTAssertEqual(try LocalOnlyGate.route(for: "Open Calculator", cloudProvider: "OpenAI", storage: reopened), .automation)
    }
}

private final class EmptySource: ModelDownloadSource {
    func fetch(entry: LocalModelCatalogEntry, file: LocalModelCatalogFile, offset: Int64) throws -> ModelDownloadChunk {
        throw NSError(domain: "test", code: 1)
    }
}

private final class NoFilesFileSystem: ModelFileSystem {
    func exists(_ path: String) -> Bool { false }
    func isDirectory(_ path: String) -> Bool { false }
    func contentsOfDirectory(_ path: String) -> [String] { [] }
    func fileSize(_ path: String) -> Int64? { nil }
    func readData(_ path: String) throws -> Data { throw NSError(domain: "test", code: 2) }
    func writeData(_ data: Data, to path: String, append: Bool) throws { throw NSError(domain: "test", code: 3) }
    func createDirectory(_ path: String) throws { throw NSError(domain: "test", code: 4) }
    func removeItem(_ path: String) throws {}
    func moveItem(_ from: String, to: String) throws { throw NSError(domain: "test", code: 5) }
    func sha256(_ path: String) throws -> String { throw NSError(domain: "test", code: 6) }
}
