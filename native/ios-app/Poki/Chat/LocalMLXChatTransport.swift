import Foundation
import CoreFoundation
import PiSwiftAI
import OSLog

/// Experimental fork-local route. The sentinel is never a real endpoint or a credential.
enum LocalChatRoute {
    static let preference = "pokiLocal.chatModel"
    static let provider = "poki-local-mlx"
    static let prefix = "poki-local:"
    static let address = "https://poki-local.invalid/v1"

    static func selection(in storage: PokiStorage = .live) -> String? {
        storage.defaults.string(forKey: preference)
    }
    static var active: Bool { selection() != nil }
    static func select(_ id: String?, in storage: PokiStorage = .live) {
        if let id { storage.defaults.set(id, forKey: preference) }
        else { storage.defaults.removeObject(forKey: preference) }
        ModelKeys.saved += 1
    }
    static func modelID(_ id: String) -> String { prefix + id }
    static func choiceID(_ id: String) -> String? {
        guard id.hasPrefix(prefix) else { return nil }
        let choice = String(id.dropFirst(prefix.count))
        return ["qwen3", "qwen35"].contains(choice) ? choice : nil
    }
    static func model(_ id: String) -> Model? {
        guard choiceID(id) != nil else { return nil }
        return Model(id: id, name: id, api: .openAICompletions, provider: provider,
                     baseUrl: address, reasoning: false, input: [.text],
                     cost: ModelCost(input: 0, output: 0, cacheRead: 0, cacheWrite: 0),
                     contextWindow: 4_608, maxTokens: 512, thinkingLevelMap: nil)
    }
}

/// An in-memory PiSwift transport: no URLSession, HTTP listener, API key, or remote fallback.
/// The model gets text/tool schemas, emits exactly one JSON reply or call, and PiSwift validates
/// and dispatches calls through the existing permission-gated Harness. Images are not sent to MLX.
struct LocalMLXChatTransport: ProviderHTTPClient {
    typealias Generate = @Sendable (String, String) async -> String?
    let choice: String
    let generate: Generate
    private let realInference: Bool
    private static let log = Logger(subsystem: "nz.zheha.poki", category: "local-chat")

    init(choice: String, generate: @escaping Generate) {
        self.choice = choice
        self.generate = generate
        self.realInference = false
    }

    init(choice: String) {
        self.choice = choice
        self.realInference = true
        self.generate = { prompt, instructions in
            await Self.infer(choice: choice, prompt: prompt, instructions: instructions)
        }
    }

    @MainActor private static func infer(choice: String, prompt: String, instructions: String) async -> String? {
        let model = BacktapeModel.shared
        guard model.ready, model.choice.id == choice, BacktapeModel.supported else {
            AppLog.shared.trace("Local route: selected weights not ready, wrong model, or unsupported device")
            return nil
        }
        // Supply the real tool schema to Qwen's native chat template; keep only the names in
        // the transcript envelope so schemas are not duplicated in the KV cache.
        guard let request = try? nativeRequest(prompt) else {
            AppLog.shared.trace("Local route: could not prepare native tool declarations")
            return ""
        }
        return await model.respond(to: request.prompt, instructions: instructions, maxTokens: 512, temperature: 0,
                                   trace: true, nativeTools: request.tools)
    }

    /// The pinned MLX ChatSession accepts [String: any Sendable] JSON tool schemas.
    /// No tool handler is installed in MLX; PiSwift remains the sole executor.
    static func nativeRequest(_ prompt: String) throws -> (prompt: String, tools: [[String: any Sendable]]) {
        guard var object = try JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any],
              let schemas = object.removeValue(forKey: "tools") as? [[String: Any]] else { throw Failure.invalidRequest }
        let tools: [[String: any Sendable]] = try schemas.map { schema in
            ["type": "function", "function": try schema.mapValues(sendableJSON)]
        }
        object["available_tool_names"] = schemas.compactMap { $0["name"] as? String }
        return (try json(object), tools)
    }

    private static func sendableJSON(_ value: Any) throws -> any Sendable {
        if let object = value as? [String: Any] { return try object.mapValues(sendableJSON) }
        if let array = value as? [Any] { return try array.map(sendableJSON) }
        if let string = value as? String { return string }
        // JSONSerialization represents both booleans and numbers as NSNumber; preserve the type.
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue }
            let type = String(cString: number.objCType)
            if type == "f" || type == "d" { return number.doubleValue }
            return number.int64Value
        }
        if value is NSNull { return NSNull() }
        throw Failure.invalidRequest
    }

    /// MLX consumes native tool tags itself. Forward exactly one complete native event, or
    /// the text-only response. Never turn mixed, multiple, or rejected events into actions.
    static func combineNativeOutput(text: String, calls: [String], rejected: Bool) -> String {
        guard !rejected, calls.count <= 1 else { return "" }
        var remaining = text
        if remaining.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<think>"),
           let end = remaining.range(of: "</think>") {
            remaining = String(remaining[end.upperBound...])
        } else if remaining.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("</think>"),
                let end = remaining.range(of: "</think>") {
            remaining = String(remaining[end.upperBound...])
        }
        if let call = calls.first {
            guard remaining.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return "" }
            return "<tool_call>" + call + "</tool_call>"
        }
        return remaining
    }

    enum Failure: LocalizedError {
        case invalidRequest, contextTooLarge, unavailable, invalidReply, toolRequired, inferenceStopped(String)
        var errorDescription: String? {
            switch self {
            case .invalidRequest: "Invalid local chat request."
            case .contextTooLarge: "Local chat context is too large. Start a fresh conversation."
            case .unavailable: "Local model is unavailable. Download the selected model; no cloud fallback was used."
            case .invalidReply: "Local model did not return a valid reply or tool call. No action was dispatched for this turn."
            case .toolRequired: "The local model replied without calling a required phone tool. No action was dispatched for this turn."
            case .inferenceStopped(let reason): reason
            }
        }
    }

    static func json(_ value: Any) throws -> String {
        String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
    }

    /// The first request of an unambiguous phone task must actually call a tool.
    /// Never apply this to a tool result or a general question; the model may need to ask for confirmation.
    static func requiresInitialTool(_ messages: [[String: Any]], allowed: Set<String>) -> Bool {
        guard allowed.contains("do"),
              let last = messages.last(where: { ($0["role"] as? String) != "system" }),
              last["role"] as? String == "user",
              let request = last["content"] as? String else { return false }
        return requiresPhoneAction(request)
    }

    static func requiresPhoneAction(_ request: String) -> Bool {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasPrefix("/act ") { return true }
        return ["open ", "launch ", "tap ", "swipe ", "press ", "click ", "scroll ", "can you open ", "please open "].contains { text.hasPrefix($0) }
    }

    // Limit data without silently truncating tool schemas or instructions.
    static func prompt(_ body: Data) throws -> (String, Set<String>) {
        guard let request = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = request["messages"] as? [[String: Any]] else { throw Failure.invalidRequest }
        let tools = request["tools"] as? [[String: Any]] ?? []
        let names = Set(tools.compactMap { ($0["function"] as? [String: Any])?["name"] as? String })
        // Only text, never base64 image data. Tool calls/results and roles remain structured.
        var cleaned = messages.map { message -> [String: Any] in
            var message = message
            if let parts = message["content"] as? [[String: Any]] {
                message["content"] = parts.compactMap { part -> String? in
                    if part["type"] as? String == "text", let text = part["text"] as? String { return text }
                    return "[Image omitted: local text model]"
                }.joined(separator: "\n")
            }
            // Present historical call arguments as objects instead of nested escaped JSON strings.
            if var calls = message["tool_calls"] as? [[String: Any]] {
                for index in calls.indices {
                    guard var function = calls[index]["function"] as? [String: Any],
                          let encoded = function["arguments"] as? String,
                          let args = try? JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any] else { continue }
                    function["arguments"] = args
                    calls[index]["function"] = function
                }
                message["tool_calls"] = calls
            }
            return message
        }
        let schemas = tools.compactMap { $0["function"] }
        let needsTool = requiresInitialTool(cleaned, allowed: names)
        func encode() throws -> String {
            try json(["messages": cleaned, "tools": schemas, "requires_initial_tool": needsTool])
        }
        var value = try encode()
        // Only abbreviate OLD tool observations, never user's messages, system rules, schemas,
        // call IDs, or the most recent observation. The real agent transcript remains untouched.
        if value.utf8.count > 16_000 {
            let observations = cleaned.indices.filter { cleaned[$0]["role"] as? String == "tool" }
            for index in observations.dropLast() {
                guard let content = cleaned[index]["content"] as? String, content.count > 1000 else { continue }
                cleaned[index]["content"] = String(content.prefix(650)) + "\n[Older observation abbreviated; use the latest read for actions.]\n" + String(content.suffix(250))
                value = try encode()
                if value.utf8.count <= 16_000 { break }
            }
        }
        guard value.utf8.count <= 32_000 else { throw Failure.contextTooLarge }
        return (value, names)
    }

    private static func replyObject(_ output: String) throws -> [String: Any] {
        guard output.utf8.count <= 32_000 else { throw Failure.invalidReply }
        var trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        // Accept one exact wrapper, never search arbitrary prose for executable JSON.
        if trimmed.hasPrefix("```json\n"), trimmed.hasSuffix("\n```") {
            trimmed = String(trimmed.dropFirst(8).dropLast(4))
        }
        let qwenTool = trimmed.hasPrefix("<tool_call>") && trimmed.hasSuffix("</tool_call>")
        if qwenTool { trimmed = String(trimmed.dropFirst(11).dropLast(12)) }
        guard let data = trimmed.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Failure.invalidReply
        }
        if qwenTool {
            guard Set(object.keys) == ["name", "arguments"], let name = object["name"] as? String,
                  let args = object["arguments"] as? [String: Any] else { throw Failure.invalidReply }
            object = ["tool": name, "arguments": args]
        }
        return object
    }

    /// Validates the exact name and fields of a real inference result, without dispatching it.
    static func exactToolCandidate(_ output: String, name: String, arguments: [String: String]) -> Bool {
        guard let object = try? replyObject(output), Set(object.keys) == ["tool", "arguments"],
              object["tool"] as? String == name,
              let actual = object["arguments"] as? [String: String] else { return false }
        return actual == arguments
    }

    /// Check the well-supported JSON schema subset before handing a local call to the
    /// existing permission-gated Pi dispatcher. Complex schema combinators are left to
    /// the existing typed tool decoder; this check cannot authorize a tool or action.
    static func argumentsMatch(_ value: Any, schema: [String: Any], depth: Int = 0) -> Bool {
        guard depth <= 32 else { return false }
        if let type = schema["type"] as? String {
            switch type {
            case "object": guard value is [String: Any] else { return false }
            case "array": guard value is [Any] else { return false }
            case "string": guard value is String else { return false }
            case "boolean":
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else { return false }
            case "number", "integer":
                guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return false }
                if type == "integer", n.doubleValue.rounded(.towardZero) != n.doubleValue { return false }
            case "null": guard value is NSNull else { return false }
            default: break
            }
        }
        if let object = value as? [String: Any] {
            let required = schema["required"] as? [String] ?? []
            guard required.allSatisfy({ object[$0] != nil }) else { return false }
            let properties = schema["properties"] as? [String: [String: Any]] ?? [:]
            if schema["additionalProperties"] as? Bool == false,
               !Set(object.keys).isSubset(of: Set(properties.keys)) { return false }
            for (key, field) in object {
                if let fieldSchema = properties[key] ?? (schema["additionalProperties"] as? [String: Any]),
                   !argumentsMatch(field, schema: fieldSchema, depth: depth + 1) { return false }
            }
        }
        if let array = value as? [Any], let items = schema["items"] as? [String: Any],
           !array.allSatisfy({ argumentsMatch($0, schema: items, depth: depth + 1) }) { return false }
        return true
    }

    static func response(_ output: String, allowed: Set<String>, model: String,
                         schemas: [String: [String: Any]] = [:]) throws -> Data {
        let object = try replyObject(output)
        let delta: [String: Any]
        let finish: String
        if Set(object.keys) == ["reply"], let reply = object["reply"] as? String, !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            delta = ["role": "assistant", "content": reply]
            finish = "stop"
        } else if Set(object.keys) == ["tool", "arguments"], let name = object["tool"] as? String,
                  allowed.contains(name), let args = object["arguments"] as? [String: Any] {
            if let schema = schemas[name], !argumentsMatch(args, schema: schema) { throw Failure.invalidReply }
            delta = ["role": "assistant", "tool_calls": [["index": 0, "id": "local-" + UUID().uuidString,
                       "type": "function", "function": ["name": name, "arguments": try json(args)]]]]
            finish = "tool_calls"
        } else { throw Failure.invalidReply }
        let id = "local-" + UUID().uuidString
        func chunk(_ delta: [String: Any], _ reason: Any) throws -> String {
            "data: " + (try json(["id": id, "object": "chat.completion.chunk", "created": 0,
                                 "model": model, "choices": [["index": 0, "delta": delta, "finish_reason": reason]]])) + "\n\n"
        }
        return Data((try chunk(delta, NSNull()) + chunk([:], finish) + "data: [DONE]\n\n").utf8)
    }

    func send(_ request: URLRequest) async throws -> ProviderHTTPResponse {
        guard request.url?.host == "poki-local.invalid", request.httpMethod == "POST",
              let body = request.httpBody else { throw Failure.invalidRequest }
        let plan = await MainActor.run { BacktapeModel.shared.currentContextPlan() }
        await MainActor.run { LocalRequestDiagnosticsStore.shared.recordCapacity(plan) }
        let builder = LocalPromptBuilder(budget: plan.limits.maxInputTokens) { input in
            await BacktapeModel.shared.countTemplatedTokens(instructions: input.instructions, prompt: input.prompt)
        }
        let built: LocalPromptResult
        do { built = try await builder.build(body: body) }
        catch {
            if case LocalPromptFailure.overBudget(let diagnostic) = error {
                await MainActor.run { AppLog.shared.localEvent(diagnostic.metadataLine) }
            }
            await MainActor.run { AppLog.shared.trace("Local route: request invalid or over the local token budget; no inference started") }
            throw Failure.inferenceStopped((error as? LocalPromptFailure)?.message ?? Failure.invalidRequest.localizedDescription)
        }
        await MainActor.run {
            LocalRequestDiagnosticsStore.shared.recordPrompt(built.diagnostic)
            AppLog.shared.localEvent(built.diagnostic.metadataLine)
        }
        let prompt = built.prompt
        let tools = Set(built.toolNames)
        let responseInstructions = built.instructions
        await MainActor.run {
            AppLog.shared.trace("Local route: model \(choice), \(prompt.utf8.count) prompt bytes; tools: \(tools.sorted().joined(separator: ", "))")
        }
        let heartbeat = Task {
            for elapsed in [15, 30, 45, 60, 90, 120, 180, 240] {
                let interval = elapsed == 15 ? 15 : (elapsed <= 60 ? 15 : (elapsed <= 120 ? 30 : 60))
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                guard !Task.isCancelled else { return }
                await MainActor.run { AppLog.shared.trace("Local route: still awaiting inference (\(elapsed)s)") }
            }
        }
        defer { heartbeat.cancel() }
        Self.log.info("Local request: \(prompt.utf8.count) bytes, \(tools.count) available tools")
        await MainActor.run { AppLog.shared.add("local-chat", "Request: \(prompt.utf8.count) bytes, \(tools.count) tools; starting inference") }
        try Task.checkCancellation()
        let instructions = responseInstructions
        let envelope = try? JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any]
        let initialTool = envelope?["requires_initial_tool"] as? Bool == true
        var schemas: [String: [String: Any]] = [:]
        for declaration in envelope?["tools"] as? [[String: Any]] ?? [] {
            if let name = declaration["name"] as? String, let parameters = declaration["parameters"] as? [String: Any] {
                schemas[name] = parameters
            }
        }
        let start = Date()
        var output: Data?
        var lastFailure = Failure.invalidReply
        var currentPrompt = prompt
        var formatAttempts = 0
        var mathSteps = 0
        // At most one format correction and at most two internal math tool steps. The math tool
        // runs inside this transport (no Pi dispatch, no automation environment). Nothing is
        // dispatched until a complete response is validated.
        while formatAttempts <= 1 {
            try Task.checkCancellation()
            let correction = formatAttempts == 0 ? "" : "\nYour previous output was rejected before any action was sent. Return one valid JSON object using only a listed tool or a permitted reply. Do not repeat previous text."
            guard let answer = await generate(currentPrompt, instructions + correction) else {
                try Task.checkCancellation()
                await MainActor.run { AppLog.shared.trace("Local route: inference returned no answer; no tool dispatched") }
                if realInference, let reason = await MainActor.run(body: { BacktapeModel.shared.lastInferenceFailure }) {
                    throw Failure.inferenceStopped(reason)
                }
                throw Failure.unavailable
            }
            try Task.checkCancellation()
            do {
                if let arguments = LocalMathTool.mathCall(in: answer), mathSteps < 2 {
                    guard let object = try? JSONSerialization.jsonObject(with: Data(arguments.utf8)) as? [String: Any],
                          let expression = object["expression"] as? String, !expression.isEmpty else { throw Failure.invalidReply }
                    mathSteps += 1
                    let result = LocalMathTool.execute(expression: expression)
                    await MainActor.run {
                        LocalRequestDiagnosticsStore.shared.recordMath(LocalMathPresentation.both(expression: expression, resultText: result, modelText: ""))
                    }
                    guard let next = LocalMathTool.appendingResult(result, expression: expression, to: currentPrompt) else { throw Failure.invalidReply }
                    currentPrompt = next
                    await MainActor.run {
                        AppLog.shared.trace("Local route: internal math tool step \(mathSteps) (engine, no dispatch)")
                    }
                    continue
                }
                if LocalMathTool.mathCall(in: answer) != nil { throw Failure.invalidReply }
                let bytes = try Self.response(answer, allowed: tools, model: LocalChatRoute.modelID(choice), schemas: schemas)
                let isTool = String(decoding: bytes, as: UTF8.self).contains("\"finish_reason\":\"tool_calls\"")
                if initialTool && !isTool { throw Failure.toolRequired }
                if mathSteps > 0, await MainActor.run(body: { LocalUIFlags.mathSplitAnswerEnabled() }) {
                    let modelText = String(decoding: bytes, as: UTF8.self)
                    let engine = await MainActor.run { LocalRequestDiagnosticsStore.shared.math?.engineAnswer ?? "Engine result was added to the model prompt." }
                    let presentation = LocalMathPresentation.both(expression: "internal math tool", resultText: engine, modelText: modelText)
                    await MainActor.run { LocalRequestDiagnosticsStore.shared.recordMath(presentation) }
                }
                output = bytes
                break
            } catch {
                lastFailure = (error as? Failure) ?? .invalidReply
                let retrying = formatAttempts == 0
                formatAttempts += 1
                await MainActor.run { AppLog.shared.trace("Local route: rejected structured response; \(retrying ? "one correction attempt" : "stopping"); no action dispatched") }
            }
        }
        guard let bytes = output else { throw lastFailure }
        try Task.checkCancellation()
        let elapsed = Int(Date().timeIntervalSince(start))
        let kind = String(decoding: bytes, as: UTF8.self).contains("\"finish_reason\":\"tool_calls\"") ? "tool call" : "reply"
        await MainActor.run { AppLog.shared.trace("Local route: validated \(kind) in \(elapsed)s; handing to agent") }
        return ProviderHTTPResponse(statusCode: 200, headers: ["content-type": "text/event-stream"],
                                    body: AsyncThrowingStream { continuation in
            continuation.yield(bytes)
            continuation.finish()
        })
    }
}
