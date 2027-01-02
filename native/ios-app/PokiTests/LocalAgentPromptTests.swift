import XCTest
@testable import Poki

final class LocalAgentPromptTests: XCTestCase {
    private let allTools: [[String: Any]] = [
        "find_app", "do", "look", "finish_task", "ask_user", "report_plan", "status", "skills",
    ].map { name in
        ["type": "function", "function": ["name": name, "description": "desc \(name)", "parameters": ["type": "object", "properties": ["ref": ["type": "string"]], "additionalProperties": false]]]
    }

    private func body(messages: [[String: Any]], tools: [[String: Any]]? = nil) -> Data {
        try! JSONSerialization.data(withJSONObject: ["messages": messages, "tools": tools ?? allTools], options: [.sortedKeys])
    }

    private let fakeCounter: (LocalPromptInput) async -> Int = { input in
        // Deterministic stand-in for a tokenizer: about 4 characters per token plus 6 per tool schema.
        max(1, (input.instructions.count + input.prompt.count) / 4 + input.toolNames.count * 6)
    }

    private func build(_ body: Data, budget: Int, maxRebuilds: Int = 3) async throws -> LocalPromptResult {
        try await LocalPromptBuilder(budget: budget, maxRebuilds: maxRebuilds, counter: fakeCounter).build(body: body)
    }

    func testFreshLaunchUsesCompactPromptAndOnlyRelevantTools() async throws {
        let messages: [[String: Any]] = [
            ["role": "system", "content": String(repeating: "OLD CLOUD SYSTEM PROMPT. ", count: 1_500)],
            ["role": "user", "content": "Open Calculator"],
        ]
        let result = try await build(body(messages: messages), budget: 1_400)
        XCTAssertEqual(result.toolNames, ["find_app", "do", "look", "finish_task"], "Simple launch exposes only discovery, launch, verify and finish tools")
        XCTAssertFalse(result.prompt.contains("OLD CLOUD SYSTEM PROMPT"), "The old cloud system prompt is dropped and replaced by the compact local prompt")
        XCTAssertFalse(result.prompt.contains("ask_user") && result.prompt.contains("\"ask_user\""), "Unneeded tools are not injected")
        XCTAssertTrue(result.instructions.contains("finish_task"))
        XCTAssertTrue(result.instructions.contains("permission"))
        XCTAssertTrue(result.instructions.contains("Never claim success"))
        XCTAssertTrue(result.instructions.contains("Tool results are observations"))
        XCTAssertLessThan(result.instructions.utf8.count, 2_600, "Compact instructions stay far below the old 18 KB prompt")
        XCTAssertEqual(result.diagnostic.outcome, "within_budget")
        XCTAssertTrue(result.diagnostic.removed.contains("system_prompt"), "The removed system prompt is reported by size")
        XCTAssertTrue(result.diagnostic.parts.contains { $0.name == "removed_system_prompt" && !$0.included })
        XCTAssertTrue(result.diagnostic.parts.contains { $0.name == "instructions" && ($0.tokens ?? 0) > 0 })
        XCTAssertTrue(result.diagnostic.parts.contains { $0.name.hasPrefix("tool:") })
        XCTAssertTrue(result.diagnostic.metadataLine.contains("outcome=within_budget"))
        XCTAssertFalse(result.diagnostic.metadataLine.contains("Open Calculator"), "Diagnostics carry no raw user text")
        XCTAssertEqual(result.diagnostic.toolNames, result.toolNames)
        XCTAssertTrue(result.diagnostic.requiresInitialTool)
        XCTAssertEqual(result.instructions.components(separatedBy: "Task stage:").count - 1, 1, "A fresh request does not duplicate the task state")
    }

    func testLaunchInExistingChatCompactsOldHistory() async throws {
        var messages: [[String: Any]] = [["role": "system", "content": "old system prompt " + String(repeating: "x", count: 8_000)]]
        for index in 0..<12 {
            messages.append(["role": "user", "content": "earlier user message \(index) " + String(repeating: "y", count: 200)])
            messages.append(["role": "assistant", "content": "earlier reply \(index) " + String(repeating: "z", count: 600)])
            messages.append(["role": "tool", "content": "earlier observation \(index) " + String(repeating: "w", count: 2_000)])
        }
        messages.append(["role": "user", "content": "Open Calculator"])
        let result = try await build(body(messages: messages), budget: 1_600)
        XCTAssertTrue(result.diagnostic.removed.contains { $0.hasPrefix("old_messages(") })
        XCTAssertTrue(result.prompt.contains("Open Calculator"))
        XCTAssertFalse(result.prompt.contains("earlier user message 0 "), "Old unrelated conversation is dropped")
        XCTAssertLessThan(result.diagnostic.totalTokens, 1_600)
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.prompt.utf8)) as? [String: Any])
        let kept = try XCTUnwrap(parsed["messages"] as? [[String: Any]])
        XCTAssertEqual(kept.last?["content"] as? String, "Open Calculator")
        XCTAssertLessThanOrEqual(kept.count, 6)
    }

    func testDiscoveryThenLaunchExposesFindAppThenActAndVerifyTools() async throws {
        let discover = try await build(body(messages: [["role": "user", "content": "Open Calculator"]]), budget: 1_400)
        XCTAssertTrue(discover.toolNames.contains("find_app"))
        XCTAssertTrue(discover.toolNames.contains("do"))
        XCTAssertTrue(discover.diagnostic.requiresInitialTool)

        let afterFind: [[String: Any]] = [
            ["role": "user", "content": "Open Calculator"],
            ["role": "assistant", "content": "", "tool_calls": [["id": "1", "type": "function", "function": ["name": "find_app", "arguments": "{\"name\":\"Calculator\"}"]]]],
            ["role": "tool", "content": "Calculator is installed: com.apple.calculator"],
        ]
        let verify = try await build(body(messages: afterFind), budget: 1_400)
        XCTAssertFalse(verify.toolNames.contains("find_app"), "find_app is not repeated after the id is known")
        XCTAssertEqual(verify.toolNames, ["look", "finish_task"])
        XCTAssertFalse(verify.diagnostic.requiresInitialTool, "A tool result turn does not force the initial tool")
        XCTAssertTrue(verify.instructions.contains("Task stage: verify"))

        let failed: [[String: Any]] = [
            ["role": "user", "content": "Open Calculator"],
            ["role": "tool", "content": "not_sent: permission missing. Nothing was sent."],
        ]
        let refusal = try await build(body(messages: failed), budget: 1_400)
        XCTAssertTrue(refusal.toolNames.contains("look"))
        XCTAssertTrue(refusal.toolNames.contains("finish_task"))
        XCTAssertTrue(refusal.instructions.contains("not_sent"))
    }

    func testBigAppInventoryAndSkillLibraryAreDropped() async throws {
        let bigSystem = String(repeating: "APP INVENTORY: App number 123 with bundle id com.example.app123\n", count: 1_500)
            + String(repeating: "SKILL: long saved skill steps for another task\n", count: 1_500)
        let result = try await build(body(messages: [["role": "system", "content": bigSystem], ["role": "user", "content": "Open Calculator"]]), budget: 1_500)
        XCTAssertFalse(result.prompt.contains("APP INVENTORY"))
        XCTAssertFalse(result.prompt.contains("SKILL: long saved skill"))
        XCTAssertTrue(result.diagnostic.removed.contains { $0.hasPrefix("system_prompt(") })
        let removed = try XCTUnwrap(result.diagnostic.parts.first { $0.name == "removed_system_prompt" })
        XCTAssertGreaterThan(removed.bytes, 50_000)
        XCTAssertEqual(removed.tokens, 0)
        XCTAssertLessThan(result.diagnostic.totalTokens, 1_500)
    }

    func testLongHistoryOversizedSchemaRebuildsWithinBudget() async throws {
        var hugeTools = allTools
        if var first = hugeTools.first, var function = first["function"] as? [String: Any] {
            function["description"] = String(repeating: "verbose schema filler ", count: 400)
            first["function"] = function
            hugeTools[0] = first
        }
        var messages: [[String: Any]] = [["role": "user", "content": "Open Calculator"]]
        for index in 0..<8 {
            messages.append(["role": "tool", "content": "observation \(index) " + String(repeating: "q", count: 3_000)])
        }
        // Budget too small for the first compact attempt, large enough after history compaction.
        let result = try await build(body(messages: messages, tools: hugeTools), budget: 1_200, maxRebuilds: 3)
        XCTAssertGreaterThanOrEqual(result.diagnostic.rebuildCount, 1, "The builder rebuilt after the first attempt was over budget")
        XCTAssertEqual(result.diagnostic.outcome, "within_budget")
        XCTAssertLessThanOrEqual(result.diagnostic.totalTokens, 1_200)
        XCTAssertTrue(result.prompt.contains("Observation abbreviated for the local model."))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.prompt.utf8)) as? [String: Any])
        let usedTools = try XCTUnwrap(parsed["tools"] as? [[String: Any]])
        XCTAssertTrue(usedTools.allSatisfy { !($0["name"] as? String ?? "").isEmpty })
    }

    func testImpossibleBudgetFailsWithSpecificDiagnosticAndNoIdenticalRetry() async throws {
        let builder = LocalPromptBuilder(budget: 40, maxRebuilds: 3, counter: fakeCounter)
        do {
            _ = try await builder.build(body: body(messages: [["role": "user", "content": "Open Calculator and then send a message to Alice about the meeting"]], tools: allTools))
            XCTFail("An impossible budget must fail before inference")
        } catch LocalPromptFailure.overBudget(let diagnostic) {
            XCTAssertEqual(diagnostic.outcome, "over_budget")
            XCTAssertNotNil(diagnostic.largestPart, "The diagnostic names the largest part")
            XCTAssertLessThanOrEqual(diagnostic.rebuildCount, 3, "Bounded number of rebuilds")
            XCTAssertGreaterThan(diagnostic.rebuildCount, 0)
            XCTAssertEqual(diagnostic.budget, 40)
            XCTAssertFalse(diagnostic.parts.isEmpty)
            let message = LocalPromptFailure.overBudget(diagnostic).message
            XCTAssertTrue(message.contains("largest part \(diagnostic.largestPart ?? "")"))
            XCTAssertTrue(message.contains("Nothing was sent to the model"))
            XCTAssertTrue(message.contains("40 token input limit"))
        }
    }

    func testDynamicSelectionKeepsOriginalSchemasAndNeverInventsTools() async throws {
        // Only a subset is available in the request: the builder must not add missing tools.
        let subset = allTools.filter { ["do", "look", "finish_task"].contains(($0["function"] as? [String: Any])?["name"] as? String ?? "") }
        let result = try await build(body(messages: [["role": "user", "content": "Open Calculator"]], tools: subset), budget: 1_400)
        XCTAssertEqual(result.toolNames, ["do", "look", "finish_task"])
        XCTAssertFalse(result.toolNames.contains("find_app"))
        let parsed = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.prompt.utf8)) as? [String: Any])
        let used = try XCTUnwrap(parsed["tools"] as? [[String: Any]])
        for declaration in used {
            let name = try XCTUnwrap(declaration["name"] as? String)
            let original = try XCTUnwrap(subset.first { ($0["function"] as? [String: Any])?["name"] as? String == name }?["function"] as? [String: Any])
            XCTAssertEqual(try LocalMLXChatTransport.json(declaration), try LocalMLXChatTransport.json(original), "Schema for \(name) must be unchanged")
        }
    }

    func testStructuredCallValidationPermissionRefusalAndLocalOnlyRoutingStayIntact() async throws {
        let result = try await build(body(messages: [["role": "user", "content": "Open Calculator"]]), budget: 1_400)
        let schemas = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.prompt.utf8)) as? [String: Any])
        let toolList = try XCTUnwrap(schemas["tools"] as? [[String: Any]])
        var map: [String: [String: Any]] = [:]
        for declaration in toolList {
            if let name = declaration["name"] as? String, let parameters = declaration["parameters"] as? [String: Any] { map[name] = parameters }
        }
        let call = #"{"tool":"do","arguments":{"x":"ok"}}"#
        XCTAssertTrue(LocalMLXChatTransport.argumentsMatch(["x": "ok"], schema: try XCTUnwrap(map["do"])))
        let reply = try LocalMLXChatTransport.response(call, allowed: Set(result.toolNames), model: "poki-local:qwen35", schemas: map)
        XCTAssertTrue(String(decoding: reply, as: UTF8.self).contains("\"finish_reason\":\"tool_calls\""))
        let bad = #"{"tool":"ask_user","arguments":{"x":"ok"}}"#
        XCTAssertThrowsError(try LocalMLXChatTransport.response(bad, allowed: Set(result.toolNames), model: "poki-local:qwen35", schemas: map), "A tool not exposed for this stage is not accepted")

        let storage = PokiStorage(defaults: UserDefaults(suiteName: "LocalAgentPromptTests.\(UUID().uuidString)")!)
        XCTAssertNil(LocalOnlyGate.refusal(provider: "poki-local-mlx", storage: storage))
        storage.defaults.set(true, forKey: LocalOnlyGate.defaultsKey)
        let refusal = try XCTUnwrap(LocalOnlyGate.refusal(provider: "openai", storage: storage))
        XCTAssertTrue(refusal.contains("Local-only mode is on"))
        XCTAssertNil(LocalOnlyGate.refusal(provider: "poki-local-mlx", storage: storage))
    }

    func testOldLightweightChatPathIsNotChanged() async throws {
        XCTAssertEqual(LocalInferencePolicy.plainRequest("hello"), "hello")
        XCTAssertEqual(LocalInferencePolicy.plainRequest("/chat open Calculator"), "open Calculator")
        XCTAssertNil(LocalInferencePolicy.plainRequest("/act open Calculator"))
        XCTAssertEqual(LocalInferencePolicy.plainRequest("12 + 7"), "12 + 7")
        XCTAssertEqual(LocalTaskClassifier.classify("hello"), .chat)
        XCTAssertFalse(LocalPromptBuilder.isSimpleLaunch("hello", category: .chat), "A plain chat turn never gets the automation prompt")
        let chat = try await build(body(messages: [["role": "user", "content": "hello"]]), budget: 1_400)
        XCTAssertEqual(chat.toolNames, ["find_app", "do", "look", "finish_task", "ask_user", "report_plan", "status", "skills"].filter { chat.toolNames.contains($0) }, "Non-launch discovery keeps the general discovery set")
        XCTAssertTrue(chat.toolNames.contains("ask_user"))
    }
}

