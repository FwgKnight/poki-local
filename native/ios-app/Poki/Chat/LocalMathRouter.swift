import Foundation

// Math routing, the small internal math tool and the math benchmark (turn 10).
// Status: IMPLEMENTED_UNVERIFIED. Pure logic, no network, no model needed for the answer.

enum LocalMathRoute: Equatable {
    case math(MathResult)
    case automation
    case chat
}

enum LocalMathRouter {
    private static let automationStarts = ["open ", "launch ", "start ", "tap ", "swipe ", "type ", "press ", "click ", "scroll ", "send ", "search ", "play ", "install ", "delete ", "buy ", "order ", "call ", "turn on ", "turn off "]

    static func looksLikeAppAutomation(_ raw: String) -> Bool {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.hasPrefix("/act ") { return true }
        let body = lower.hasPrefix("/chat ") ? String(lower.dropFirst(6)) : lower
        if body.contains("calculator app") { return true }
        for start in automationStarts where body.hasPrefix(start) {
            // "open Calculator" is automation. A bare sum such as "14 x 93" never starts like this.
            return true
        }
        if body.contains("open calculator") || body.contains("launch calculator") { return true }
        return false
    }

    /// Automatic-first routing:
    /// 1. Explicit app automation ("/act", "open Calculator") stays automation.
    /// 2. Any other short calculation, with or without "/chat" or "?", answers from the engine.
    /// 3. Everything else stays ordinary chat/agent routing.
    static func route(request raw: String) -> LocalMathRoute {
        if looksLikeAppAutomation(raw) { return .automation }
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.lowercased().hasPrefix("/chat ") { text = String(text.dropFirst(6)) }
        switch LocalMathEngine.solve(text) {
        case .success(let result):
            return .math(result)
        case .failure:
            return .chat
        }
    }

    static func primaryValue(_ result: MathResult) -> String {
        if result.kind == .algebra { return result.exactValue }
        if result.kind == .unit { return result.decimalValue }
        if result.exactValue == result.decimalValue { return result.exactValue }
        if result.exact, result.exactValue.contains("/") {
            return "\(result.exactValue) (\(result.decimalValue))"
        }
        return result.decimalValue.isEmpty ? result.exactValue : result.decimalValue
    }

    static func answer(for result: MathResult) -> String {
        var lines = [primaryValue(result), "", "Working:"]
        lines.append(contentsOf: result.working)
        lines.append("Source: built-in math engine (no model arithmetic, no network).")
        return lines.joined(separator: "\n")
    }
}

/// Small internal tool exposed to local models. It calls the same engine, needs no agent prompt
/// and costs a few dozen input tokens.
enum LocalMathTool {
    static let name = "math"
    static let schema: [String: Any] = [
        "type": "function",
        "function": [
            "name": name,
            "description": "Exact offline calculation: arithmetic, percent, fractions, powers, roots, unit conversion, simple algebra. Use this for any number work.",
            "parameters": [
                "type": "object",
                "properties": ["expression": ["type": "string"]],
                "required": ["expression"],
                "additionalProperties": false,
            ],
        ],
    ]

    static func execute(expression: String) -> String {
        switch LocalMathEngine.solve(expression) {
        case .success(let result):
            return "\(LocalMathRouter.primaryValue(result))\nWorking: \(result.working.joined(separator: " | "))"
        case .failure(let error):
            return "Math error: \(error.message)"
        }
    }

    static func execute(argumentsJSON: String) -> String {
        guard let data = argumentsJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let expression = object["expression"] as? String, !expression.isEmpty else {
            return "Math error: \(MathEngineError.badInput.message)"
        }
        return execute(expression: expression)
    }
}

struct MathAccuracyReport: Equatable, Sendable {
    var rawCorrect: Int
    var rawTotal: Int
    var assistedCorrect: Int
    var assistedTotal: Int

    var rawAccuracy: String { rawTotal == 0 ? "0/0" : "\(rawCorrect)/\(rawTotal)" }
    var assistedAccuracy: String { assistedTotal == 0 ? "0/0" : "\(assistedCorrect)/\(assistedTotal)" }
    var summary: String {
        "raw model accuracy \(rawAccuracy); tool-assisted accuracy \(assistedAccuracy)"
    }
}

/// Math benchmark cases for the validation suite. Raw model answers and engine-assisted answers
/// are scored in separate fields so the engine never hides the model's arithmetic errors.
struct LocalMathBenchmark {
    struct Case: Equatable, Sendable {
        let input: String
        let expected: String
    }

    static let cases: [Case] = [
        Case(input: "14 x 93", expected: "1302"),
        Case(input: "What is 14 multiplied by 93?", expected: "1302"),
        Case(input: "15 percent of 80", expected: "12"),
        Case(input: "1/4 + 1/3", expected: "7/12"),
        Case(input: "5 km to m", expected: "5000"),
        Case(input: "3x + 5 = 20", expected: "x = 5"),
        Case(input: "2^10", expected: "1024"),
        Case(input: "sqrt(16)", expected: "4"),
    ]

    /// Pulls the final number from a raw model reply (handles "1292", "The answer is 1,292.").
    static func lastNumber(in text: String) -> String? {
        let stripped = text.replacingOccurrences(of: ",", with: "")
        let pattern = #"-?[0-9]+(?:\.[0-9]+)?(?:/[0-9]+)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let matches = regex.matches(in: stripped, range: NSRange(stripped.startIndex..., in: stripped))
        guard let last = matches.last, let range = Range(last.range, in: stripped) else { return nil }
        return String(stripped[range])
    }

    static func matches(modelAnswer: String, expected: String) -> Bool {
        let answer = modelAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
        if answer == expected { return true }
        guard let number = lastNumber(in: answer) else { return false }
        let expectedNumber = lastNumber(in: expected) ?? expected
        return number == expectedNumber
    }

    static func assistedAnswer(for input: String) -> String? {
        switch LocalMathRouter.route(request: input) {
        case .math(let result):
            if result.kind == .algebra { return result.exactValue }
            if result.kind == .unit || (!result.exact && !result.exactValue.contains("/")) { return result.decimalValue }
            return result.exactValue
        default:
            return nil
        }
    }

    static func report(rawModelAnswers: [String: String]) -> MathAccuracyReport {
        var report = MathAccuracyReport(rawCorrect: 0, rawTotal: cases.count, assistedCorrect: 0, assistedTotal: cases.count)
        for testCase in cases {
            if let raw = rawModelAnswers[testCase.input], matches(modelAnswer: raw, expected: testCase.expected) {
                report.rawCorrect += 1
            }
            if let assisted = assistedAnswer(for: testCase.input), matches(modelAnswer: assisted, expected: testCase.expected) {
                report.assistedCorrect += 1
            }
        }
        return report
    }
}


extension LocalMathTool {
    /// Extracts an internal math tool call from raw model output, if present.
    static func mathCall(in output: String) -> String? {
        var trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```json\n"), trimmed.hasSuffix("\n```") { trimmed = String(trimmed.dropFirst(8).dropLast(4)) }
        if trimmed.hasPrefix("<tool_call>"), trimmed.hasSuffix("</tool_call>") { trimmed = String(trimmed.dropFirst(11).dropLast(12)) }
        guard let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let name = object["name"] as? String ?? object["tool"] as? String
        guard name == LocalMathTool.name else { return nil }
        if let args = object["arguments"] as? [String: Any], let expression = args["expression"] as? String {
            return "{\"expression\":\(quoted(expression))}"
        }
        if let args = object["arguments"] as? String, !args.isEmpty { return args }
        return nil
    }

    private static func quoted(_ text: String) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: [text], options: []),
              let array = String(data: data, encoding: .utf8), array.count >= 2 else { return "\"\"" }
        return String(array.dropFirst().dropLast())
    }

    /// Appends the internal math call and its engine result to the prompt envelope, so the model
    /// can explain the number without any automation stack or agent prompt being loaded.
    static func appendingResult(_ result: String, expression: String, to prompt: String) -> String? {
        guard let data = prompt.data(using: .utf8),
              var envelope = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              var messages = envelope["messages"] as? [[String: Any]] else { return nil }
        let id = "local-math-" + UUID().uuidString
        let arguments = "{\"expression\":\(quoted(expression))}"
        messages.append(["role": "assistant", "content": "", "tool_calls": [["id": id, "type": "function", "function": ["name": name, "arguments": arguments]]]])
        messages.append(["role": "tool", "tool_call_id": id, "content": result])
        envelope["messages"] = messages
        guard let encoded = try? JSONSerialization.data(withJSONObject: envelope, options: [.sortedKeys]) else { return nil }
        return String(decoding: encoded, as: UTF8.self)
    }
}
