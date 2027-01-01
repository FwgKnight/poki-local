import XCTest
import PiSwiftAI
@testable import Poki

final class LocalMLXChatTransportTests: XCTestCase {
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
}
