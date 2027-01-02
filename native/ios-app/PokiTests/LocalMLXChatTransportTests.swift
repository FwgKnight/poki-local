import XCTest
import PiSwiftAI
import PokiCore
#if canImport(MLXLMCommon)
import MLXLMCommon
#endif
@testable import Poki

final class LocalMLXChatTransportTests: XCTestCase {
    func testExactValidationToolCandidate() {
        let expected = ["name": "Calculator"]
        XCTAssertTrue(LocalMLXChatTransport.exactToolCandidate(#"{"tool":"find_app","arguments":{"name":"Calculator"}}"#, name: "find_app", arguments: expected))
        for invalid in [
            #"{"reply":"find_app Calculator"}"#,
            #"{"tool":"find_app","arguments":{"name":"Clock"}}"#,
            #"{"tool":"find_app","arguments":{"name":"Calculator","extra":"value"}}"#,
            #"{"tool":"look","arguments":{"name":"Calculator"}}"#,
            #"{"tool":"find_app","arguments":{"name":true}}"#
        ] {
            XCTAssertFalse(LocalMLXChatTransport.exactToolCandidate(invalid, name: "find_app", arguments: expected))
        }
    }

    func testLocalToolSchemaRejectsMissingOrWrongNestedFields() throws {
        let schema: [String: Any] = [
            "type": "object", "required": ["actions"], "additionalProperties": false,
            "properties": ["actions": ["type": "array", "items": [
                "type": "object", "required": ["x"], "additionalProperties": false,
                "properties": ["x": ["type": "integer"], "enabled": ["type": "boolean"]]
            ]]]
        ]
        let valid = #"{"tool":"do","arguments":{"actions":[{"x":3,"enabled":true}]}}"#
        XCTAssertNoThrow(try LocalMLXChatTransport.response(valid, allowed: ["do"], model: "local", schemas: ["do": schema]))
        for invalid in [
            #"{"tool":"do","arguments":{}}"#,
            #"{"tool":"do","arguments":{"actions":[{"x":true}]}}"#,
            #"{"tool":"do","arguments":{"actions":[{"x":1.5}]}}"#,
            #"{"tool":"do","arguments":{"actions":[{"x":1,"enabled":1}]}}"#,
            #"{"tool":"do","arguments":{"actions":[{"y":1}]}}"#,
            #"{"tool":"do","arguments":{"actions":[{"x":1,"extra":0}]}}"#
        ] {
            XCTAssertThrowsError(try LocalMLXChatTransport.response(invalid, allowed: ["do"], model: "local", schemas: ["do": schema]))
        }
    }

    func testModelFileAuditRejectsStaleMarkerAndInvalidManifest() {
        let files = ["config.json", "weights.safetensors"]
        let sizes: [Int64] = [10, 20]
        let good = LocalModelFileAudit.inspect(files: files, sizes: sizes, markerPresent: true) { $0 == files[0] ? 10 : 20 }
        XCTAssertTrue(good.complete)
        XCTAssertEqual(good.matchingBytes, 30)
        XCTAssertFalse(LocalModelFileAudit.inspect(files: files, sizes: sizes, markerPresent: false) { $0 == files[0] ? 10 : 20 }.complete)
        XCTAssertFalse(LocalModelFileAudit.inspect(files: files, sizes: sizes, markerPresent: true) { $0 == files[0] ? 10 : nil }.complete)
        XCTAssertFalse(LocalModelFileAudit.inspect(files: files, sizes: sizes, markerPresent: true) { _ in 10 }.complete)
        XCTAssertFalse(LocalModelFileAudit.inspect(files: ["../config"], sizes: [10], markerPresent: true) { _ in 10 }.complete)
        XCTAssertFalse(LocalModelFileAudit.inspect(files: ["same", "same"], sizes: sizes, markerPresent: true) { _ in 10 }.complete)
        XCTAssertFalse(LocalModelFileAudit.inspect(files: files, sizes: [Int64.max, 1], markerPresent: true) { _ in nil }.complete)
    }

    func testInferenceHistoryRoundTripAndInterruptedStage() throws {
        let start = Date(timeIntervalSince1970: 100)
        var history = LocalInferenceHistory()
        var record = LocalInferenceRecord(model: "qwen35", revision: "pinned", build: "5", route: "text", headroom: 1000, thermal: 0, now: start)
        record.stage = .preparingTemplate
        record.sample(headroom: 500, thermal: 2, peakMLXBytes: 200)
        record.sample(headroom: 800, thermal: 1, peakMLXBytes: 100)
        history.retain(record)
        history.retain(record)
        XCTAssertEqual(history.records.count, 1)
        var recovered = try LocalInferenceHistory.read(history.export())
        recovered.recover(at: start.addingTimeInterval(3))
        let result = try XCTUnwrap(recovered.records.first)
        XCTAssertEqual(result.outcome, .interrupted)
        XCTAssertEqual(result.stage, .preparingTemplate)
        XCTAssertEqual(result.failureCode, "process_exit_unknown")
        XCTAssertEqual(result.elapsedSeconds, 3)
        XCTAssertEqual(result.minimumHeadroomBytes, 500)
        XCTAssertEqual(result.peakMLXBytes, 200)
        XCTAssertEqual(result.maximumThermalState, 2)
    }

    func testInferenceHistoryBoundedAndFinalOutcomeImmutable() {
        var history = LocalInferenceHistory()
        for i in 0...LocalInferenceHistory.limit {
            var record = LocalInferenceRecord(model: "qwen3", revision: "pinned", build: "\(i)", route: "agent", headroom: 1000, thermal: 0)
            record.stage = .loading
            record.finish(.refused, code: "pressure")
            record.finish(.succeeded)
            history.retain(record)
        }
        XCTAssertEqual(history.records.count, LocalInferenceHistory.limit)
        XCTAssertEqual(history.records.first?.build, "1")
        XCTAssertEqual(history.records.last?.outcome, .refused)
        XCTAssertEqual(history.records.last?.stage, .loading)
    }

    func testLightweightRoutesAndOverrides() {
        for prompt in ["1+1", "What is 2 + 2?", "Hello", "Explain gravity", "/chat open Calculator"] {
            XCTAssertNotNil(LocalInferencePolicy.plainRequest(prompt), prompt)
        }
        for prompt in ["Open Calculator", "Can you open Calculator?", "Check the phone screen", "/act what is 1+1", "Do it again"] {
            XCTAssertNil(LocalInferencePolicy.plainRequest(prompt), prompt)
        }
        XCTAssertTrue(LocalMLXChatTransport.requiresPhoneAction("/act check Calculator"))
        XCTAssertTrue(LocalMLXChatTransport.requiresPhoneAction("Can you open Calculator?"))
    }

    func testMemoryReserveBoundaries() {
        let reserve = LocalInferencePolicy.loadReserve
        XCTAssertFalse(LocalInferencePolicy.canLoad(headroom: reserve + 999, weightBytes: 1000, alreadyLoaded: false))
        XCTAssertTrue(LocalInferencePolicy.canLoad(headroom: reserve + 1000, weightBytes: 1000, alreadyLoaded: false))
        XCTAssertFalse(LocalInferencePolicy.canLoad(headroom: LocalInferencePolicy.minimumHeadroom - 1, weightBytes: 1000, alreadyLoaded: true))
        XCTAssertFalse(LocalInferencePolicy.canLoad(headroom: UInt64.max, weightBytes: -1, alreadyLoaded: false))
    }

    func testStreamingSuppressesIncompleteThinkingTags() {
        XCTAssertEqual(LocalInferencePolicy.visibleReply("<thi"), "")
        XCTAssertEqual(LocalInferencePolicy.visibleReply("<think>unfinished"), "")
        XCTAssertEqual(LocalInferencePolicy.visibleReply("<think>private</think> 2"), "2")
        XCTAssertEqual(LocalInferencePolicy.visibleReply("Answer <thi"), "Answer ")
    }

    func testLocalToolListNoWebOrScreenshot() {
        XCTAssertTrue(LocalInferencePolicy.localTools.isSuperset(of: ["do", "look", "find_app", "finish_task"]))
        XCTAssertFalse(LocalInferencePolicy.localTools.contains("web_open"))
        XCTAssertFalse(LocalInferencePolicy.localTools.contains("get_screenshot"))
    }

    func testPlainReplyProducesCompletion() throws {
        let data = try LocalMLXChatTransport.response(#"{"reply":"Hello"}"#, allowed: [], model: "local")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("Hello"))
        XCTAssertTrue(text.contains("[DONE]"))
        XCTAssertTrue(text.contains("stop"))
    }

    func testValidToolUsesToolCallFinish() throws {
        let data = try LocalMLXChatTransport.response(#"{"tool":"look","arguments":{}}"#, allowed: ["look"], model: "local")
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains("tool_calls"))
        XCTAssertTrue(text.contains("look"))
        XCTAssertTrue(text.contains("[DONE]"))
    }

    func testExactQwenToolWrapperAndJSONFence() throws {
        let call = #"<tool_call>{"name":"look","arguments":{"full":true}}</tool_call>"#
        let output = try LocalMLXChatTransport.response(call, allowed: ["look"], model: "local")
        XCTAssertTrue(String(decoding: output, as: UTF8.self).contains("tool_calls"))
        let fence = "```json\n" + #"{"reply":"hello"}"# + "\n```"
        XCTAssertNoThrow(try LocalMLXChatTransport.response(fence, allowed: [], model: "local"))
        XCTAssertThrowsError(try LocalMLXChatTransport.response(call, allowed: [], model: "local"))
        XCTAssertThrowsError(try LocalMLXChatTransport.response(call + call, allowed: ["look"], model: "local"))
    }

    func testToolSchemaPreserved() throws {
        let body = Data(#"{"messages":[{"role":"system","content":"Keep approvals."}],"tools":[{"type":"function","function":{"name":"do","description":"Act with approval","parameters":{"type":"object","properties":{"actions":{"type":"array"}}}}}]}"#.utf8)
        let (prompt, allowed) = try LocalMLXChatTransport.prompt(body)
        XCTAssertEqual(allowed, ["do"])
        XCTAssertTrue(prompt.contains("actions"))
        XCTAssertTrue(prompt.contains("Keep approvals."))
        XCTAssertTrue(prompt.contains("Act with approval"))
    }

    func testInvalidOutputFailsClosed() {
        for output in ["not JSON", #"{"tool":"unknown","arguments":{}}"#, #"{"tool":"look","arguments":[]}"#, #"{"tool":"look","arguments":{},"reply":"extra"}"#] {
            XCTAssertThrowsError(try LocalMLXChatTransport.response(output, allowed: ["look"], model: "local"))
        }
    }

    func testImageDataExcludedFromPrompt() throws {
        let body = Data(#"{"messages":[{"role":"user","content":[{"type":"text","text":"read"},{"type":"image_url","image_url":{"url":"data:image/png;base64,SECRET"}}]}],"tools":[{"type":"function","function":{"name":"look"}}]}"#.utf8)
        let (prompt, names) = try LocalMLXChatTransport.prompt(body)
        XCTAssertFalse(prompt.contains("SECRET"))
        XCTAssertTrue(prompt.contains("read"))
        XCTAssertEqual(names, ["look"])
    }

    func testContextCapRejectsRatherThanTruncating() throws {
        let body = try JSONSerialization.data(withJSONObject: ["messages": [["role": "user", "content": String(repeating: "a", count: 70_000)]]])
        XCTAssertThrowsError(try LocalMLXChatTransport.prompt(body))
    }

    func testTransportNeverAcceptsRemoteAddress() async throws {
        let transport = LocalMLXChatTransport(choice: "qwen35") { _, _ in XCTFail("Unexpected inference"); return nil }
        var request = URLRequest(url: URL(string: "https://example.com/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"messages":[]}"#.utf8)
        do { _ = try await transport.send(request); XCTFail("Remote destination accepted") }
        catch { XCTAssertEqual(error.localizedDescription, "Invalid local chat request.") }
    }

    func testTransportUsesInjectedModelWithoutNetwork() async throws {
        let transport = LocalMLXChatTransport(choice: "qwen35") { _, _ in #"{"reply":"offline"}"# }
        var request = URLRequest(url: URL(string: "https://poki-local.invalid/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"messages":[{"role":"user","content":"Hello"}]}"#.utf8)
        let response = try await transport.send(request)
        XCTAssertEqual(response.statusCode, 200)
        var text = ""
        for try await bytes in response.body { text += String(decoding: bytes, as: UTF8.self) }
        XCTAssertTrue(text.contains("offline"))
    }

    func testUnavailableModelFailsWithoutFallback() async throws {
        let transport = LocalMLXChatTransport(choice: "qwen35") { _, _ in nil }
        var request = URLRequest(url: URL(string: "https://poki-local.invalid/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"messages":[]}"#.utf8)
        do { _ = try await transport.send(request); XCTFail("Unavailable model returned success") }
        catch { XCTAssertTrue(error.localizedDescription.contains("no cloud fallback")) }
    }

    func testNativeToolDeclarationsAndBridge() throws {
        let data = Data(#"{"messages":[{"role":"user","content":"Open Calculator"}],"tools":[{"function":{"name":"do","parameters":{"type":"object","required":["actions"],"additionalProperties":false}}}]}"#.utf8)
        let (prompt, _) = try LocalMLXChatTransport.prompt(data)
        let native = try LocalMLXChatTransport.nativeRequest(prompt)
        XCTAssertEqual(native.tools.count, 1)
        let function = try XCTUnwrap(native.tools.first?["function"] as? [String: any Sendable])
        XCTAssertEqual(function["name"] as? String, "do")
        let parameters = try XCTUnwrap(function["parameters"] as? [String: any Sendable])
        XCTAssertEqual(parameters["additionalProperties"] as? Bool, false)
        XCTAssertFalse(native.prompt.contains("additionalProperties"))
        let event = #"{"name":"do","arguments":{"actions":[]}}"#
        let combined = LocalMLXChatTransport.combineNativeOutput(text: "<think>private</think>\n", calls: [event], rejected: false)
        XCTAssertNoThrow(try LocalMLXChatTransport.response(combined, allowed: ["do"], model: "local"))
        XCTAssertEqual(LocalMLXChatTransport.combineNativeOutput(text: "", calls: [event, event], rejected: false), "")
        XCTAssertEqual(LocalMLXChatTransport.combineNativeOutput(text: "", calls: [event], rejected: true), "")
        XCTAssertEqual(LocalMLXChatTransport.combineNativeOutput(text: "unrelated text", calls: [event], rejected: false), "")
        XCTAssertEqual(LocalMLXChatTransport.combineNativeOutput(text: #"{"reply":"hello"}"#, calls: [], rejected: false), #"{"reply":"hello"}"#)
    }

    #if canImport(MLXLMCommon)
    func testPinnedQwen35NativeXMLAndJSONParsersBridgeToPi() throws {
        let data = Data(#"{"messages":[],"tools":[{"function":{"name":"find_app","description":"Find an installed app","parameters":{"type":"object","properties":{"name":{"type":"string"}},"required":["name"]}}}]}"#.utf8)
        let (prompt, _) = try LocalMLXChatTransport.prompt(data)
        let native = try LocalMLXChatTransport.nativeRequest(prompt)
        let parser = Qwen35ToolCallParser(startTag: "<tool_call>", endTag: "</tool_call>")
        for encoded in [
            "<tool_call><function=find_app><parameter=name>Calculator</parameter></function></tool_call>",
            #"<tool_call>{"name":"find_app","arguments":{"name":"Calculator"}}</tool_call>"#
        ] {
            let parsed = try XCTUnwrap(parser.parse(content: encoded, tools: native.tools))
            let event = String(decoding: try JSONEncoder().encode(parsed.function), as: UTF8.self)
            let output = LocalMLXChatTransport.combineNativeOutput(text: "", calls: [event], rejected: false)
            let completion = try LocalMLXChatTransport.response(output, allowed: ["find_app"], model: "local")
            XCTAssertTrue(String(decoding: completion, as: UTF8.self).contains("Calculator"))
        }
        XCTAssertNil(parser.parse(content: #"<tool_call>{"name":"not_granted","arguments":{}}</tool_call>"#, tools: native.tools))
    }
    #endif

    func testRepairRejectsReplyForExplicitActionAndThenCallsTool() async throws {
        let model = ScriptedLocalInference([#"{"reply":"I opened it"}"#, #"{"tool":"do","arguments":{"intent":"Open Calculator","actions":[{"launch":"com.apple.calculator"}]}}"#])
        let transport = LocalMLXChatTransport(choice: "qwen35") { prompt, instructions in
            await model.next(prompt, instructions)
        }
        var request = URLRequest(url: URL(string: "https://poki-local.invalid/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"messages":[{"role":"user","content":"Open Calculator"}],"tools":[{"type":"function","function":{"name":"do"}}]}"#.utf8)
        let response = try await transport.send(request)
        var text = ""
        for try await bytes in response.body { text += String(decoding: bytes, as: UTF8.self) }
        XCTAssertTrue(text.contains("tool_calls"))
        XCTAssertFalse(text.contains("I opened it"))
        let count = await model.count
        XCTAssertEqual(count, 2)
    }

    func testRepeatedMalformedOutputStopsWithoutDispatch() async throws {
        let model = ScriptedLocalInference([#"{"tool":"unknown","arguments":{}}"#, #"{"tool":"unknown","arguments":{}}"#])
        let transport = LocalMLXChatTransport(choice: "qwen35") { prompt, instructions in
            await model.next(prompt, instructions)
        }
        var request = URLRequest(url: URL(string: "https://poki-local.invalid/v1/chat/completions")!)
        request.httpMethod = "POST"
        request.httpBody = Data(#"{"messages":[],"tools":[{"function":{"name":"look"}}]}"#.utf8)
        do {
            _ = try await transport.send(request)
            XCTFail("Ungrantable calls must not produce a completion")
        } catch { XCTAssertTrue(error.localizedDescription.contains("No action was dispatched")) }
        let count = await model.count
        XCTAssertEqual(count, 2)
    }

    func testOldObservationsBoundedWhileLatestRemainsExact() throws {
        let older = String(repeating: "old screen element ", count: 2500)
        let messages: [[String: Any]] = [
            ["role": "system", "content": "Keep all approvals"],
            ["role": "user", "content": "Read the screen"],
            ["role": "tool", "tool_call_id": "old", "content": older],
            ["role": "tool", "tool_call_id": "current", "content": "Current element 74"]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["messages": messages, "tools": []])
        let (prompt, _) = try LocalMLXChatTransport.prompt(data)
        XCTAssertTrue(prompt.contains("Older observation abbreviated"))
        XCTAssertTrue(prompt.contains("Current element 74"))
        XCTAssertTrue(prompt.contains("Keep all approvals"))
        XCTAssertTrue(prompt.contains("tool_call_id"))
        XCTAssertLessThan(prompt.utf8.count, 40_000)
    }

    @MainActor
    func testRealAgentDispatchesLocalToolSequenceAndFeedsResultsBack() async throws {
        let inference = ScriptedLocalInference([
            #"{"tool":"find_app","arguments":{"name":"Calculator"}}"#,
            #"{"tool":"do","arguments":{"intent":"Open Calculator","actions":[{"launch":"com.apple.calculator"}]}}"#,
            #"{"tool":"look","arguments":{"full":true}}"#,
            #"{"tool":"finish_task","arguments":{"success":true,"summary":"Calculator verified","details":[],"answer":{"kind":"action"}}}"#,
            #"{"reply":"Calculator verified."}"#
        ])
        let model = try XCTUnwrap(LocalChatRoute.model(LocalChatRoute.modelID("qwen35")))
        var calls = [String]()
        let loop = PiLoop(provider: .custom, model: model, sessionID: "local-tool-contract",
                          tools: Harness.phoneTools + [Harness.findApp, Harness.finishTask],
                          localGenerate: { prompt, instructions in await inference.next(prompt, instructions) }) { call in
            calls.append(call.name)
            switch call.name {
            case "find_app":
                XCTAssertTrue(call.arguments.contains("Calculator"))
                return .init(text: "Installed: com.apple.calculator", jpeg: nil, isError: false)
            case "do":
                XCTAssertTrue(call.arguments.contains("com.apple.calculator"))
                XCTAssertTrue(call.arguments.contains("intent"))
                return .init(text: "sent; foreground Calculator", jpeg: nil, isError: false)
            case "look":
                return .init(text: "Calculator current screen verified; element 7", jpeg: nil, isError: false)
            case "finish_task":
                XCTAssertTrue(call.arguments.contains("success"))
                return .init(text: "Task result recorded.", jpeg: nil, isError: false)
            default:
                XCTFail("Unexpected tool: \(call.name)")
                return .init(text: "unexpected", jpeg: nil, isError: true)
            }
        }
        var reply = ""
        let outcome = await loop.run("Open Calculator", instructions: "Use the tools and verify.", maxTurns: 8,
                                     includeMemoryAttribution: false, resultCardMode: .none) { reply += $0 }
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(calls, ["find_app", "do", "look", "finish_task"])
        XCTAssertTrue(reply.contains("Calculator verified"))
        let prompts = await inference.prompts
        XCTAssertEqual(prompts.count, 5)
        guard prompts.count == 5 else { return }
        XCTAssertTrue(prompts[1].contains("Installed: com.apple.calculator"))
        XCTAssertTrue(prompts[2].contains("foreground Calculator"))
        XCTAssertTrue(prompts[3].contains("current screen verified"))
        XCTAssertTrue(prompts[4].contains("Task result recorded."))
    }

    @MainActor
    func testRealAgentRejectsInvalidSchemaAndReceivesToolFailure() async throws {
        let inference = ScriptedLocalInference([
            #"{"tool":"do","arguments":{"intent":"Open Calculator"}}"#,
            #"{"tool":"do","arguments":{"intent":"Open Calculator","actions":[{"launch":"com.apple.calculator"}]}}"#,
            #"{"tool":"look","arguments":{"full":true}}"#,
            #"{"reply":"The app could not be opened."}"#
        ])
        let model = try XCTUnwrap(LocalChatRoute.model(LocalChatRoute.modelID("qwen35")))
        var calls = [String]()
        let loop = PiLoop(provider: .custom, model: model, sessionID: "local-invalid-arguments",
                          tools: Harness.phoneTools,
                          localGenerate: { prompt, instructions in await inference.next(prompt, instructions) }) { call in
            calls.append(call.name)
            if call.name == "do" {
                return .init(text: "not_sent: launch failed", jpeg: nil, isError: true)
            }
            return .init(text: "Home Screen remains foreground", jpeg: nil, isError: false)
        }
        let outcome = await loop.run("Open Calculator", instructions: "Never claim a failed action succeeded.", maxTurns: 6) { _ in }
        XCTAssertEqual(outcome, .done)
        XCTAssertEqual(calls, ["do", "look"], "Missing required actions must never reach the phone")
        let prompts = await inference.prompts
        XCTAssertEqual(prompts.count, 4)
        if prompts.count == 4 {
            XCTAssertTrue(prompts[2].contains("not_sent: launch failed"))
            XCTAssertTrue(prompts[3].contains("Home Screen remains foreground"))
        }
    }

    @MainActor
    func testRealAgentStopsWhenOwnerDeclinesAutomation() async throws {
        let inference = ScriptedLocalInference([
            #"{"tool":"do","arguments":{"intent":"Open Calculator","actions":[{"launch":"com.apple.calculator"}]}}"#,
            #"{"tool":"look","arguments":{}}"#
        ])
        let model = try XCTUnwrap(LocalChatRoute.model(LocalChatRoute.modelID("qwen35")))
        var calls = [String]()
        let loop = PiLoop(provider: .custom, model: model, sessionID: "local-denied",
                          tools: Harness.phoneTools,
                          localGenerate: { prompt, instructions in await inference.next(prompt, instructions) }) { call in
            calls.append(call.name)
            return .init(text: "Owner declined", jpeg: nil, isError: true, automationAuthorizationDeclined: true)
        }
        let outcome = await loop.run("Open Calculator", instructions: "Respect owner authorization.", maxTurns: 4) { _ in }
        XCTAssertEqual(outcome, .authorizationDeclined)
        XCTAssertEqual(calls, ["do"])
    }
}

private actor ScriptedLocalInference {
    private var replies: [String]
    private(set) var prompts: [String] = []
    var count: Int { prompts.count }

    init(_ replies: [String]) { self.replies = replies }

    func next(_ prompt: String, _ instructions: String) -> String? {
        prompts.append(prompt)
        return replies.isEmpty ? nil : replies.removeFirst()
    }
}
