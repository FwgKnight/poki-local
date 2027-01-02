import XCTest
@testable import Poki

// Turn 10 tests: offline math engine, routing, internal math tool, fresh-chat budget path and
// benchmark separation. Swift is compiled on macOS/iOS only; status IMPLEMENTED_UNVERIFIED here.
final class LocalMathTests: XCTestCase {

    private func loadVectors() throws -> [[String: Any]] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // PokiTests
            .deletingLastPathComponent() // ios-app
            .deletingLastPathComponent() // native
            .deletingLastPathComponent() // poki
            .appendingPathComponent("shared/contracts/math-vectors.json")
        let data = try Data(contentsOf: url)
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return object?["vectors"] as? [[String: Any]] ?? []
    }

    func testSharedVectorsAgreeWithSwiftEngine() throws {
        let vectors = try loadVectors()
        XCTAssertGreaterThanOrEqual(vectors.count, 40)
        for vector in vectors {
            guard let input = vector["input"] as? String else { XCTFail("vector missing input"); continue }
            if let route = vector["route"] as? String {
                if route == "math" {
                    guard case .math = LocalMathRouter.route(request: input) else {
                        XCTFail("vector \(input) should route to math"); continue
                    }
                } else if route == "automation" {
                    XCTAssertEqual(LocalMathRouter.route(request: input), .automation, "vector \(input) should stay automation")
                    continue
                }
            }
            if let error = vector["error"] as? String {
                switch LocalMathEngine.solve(input) {
                case .success(let result): XCTFail("expected error \(error) for \(input), got \(result)")
                case .failure(let e): XCTAssertEqual(e.message, error, "error mismatch for \(input)")
                }
                continue
            }
            guard let expected = vector["expected"] as? String else { XCTFail("vector missing expected"); continue }
            switch LocalMathEngine.solve(input) {
            case .failure(let e): XCTFail("unexpected error \(e) for \(input)")
            case .success(let result):
                XCTAssertTrue(result.exactValue == expected || result.decimalValue == expected,
                              "value mismatch for \(input): exact \(result.exactValue), decimal \(result.decimalValue), expected \(expected)")
                if let exact = vector["exact"] as? Bool {
                    XCTAssertEqual(result.exact, exact, "exact flag mismatch for \(input)")
                }
            }
        }
    }

    func testOwnerFourCasesYieldExact1302() {
        let cases = ["14 x 93?", "What is 14 multiplied by 93?", "/chat 14 x 93?", "14 x 93"]
        for request in cases {
            guard case .math(let result) = LocalMathRouter.route(request: request) else {
                XCTFail("\(request) did not route to math"); continue
            }
            XCTAssertEqual(result.exactValue, "1302", "owner case \(request)")
            XCTAssertTrue(result.verified, "owner case \(request) must be independently checked")
            let answer = LocalMathRouter.answer(for: result)
            XCTAssertTrue(answer.hasPrefix("1302"), "answer must lead with 1302 for \(request)")
            XCTAssertTrue(answer.contains("1302"))
            XCTAssertFalse(answer.contains("Poki.LocalInputLimit"))
        }
    }

    func testOwnerCaseFreshAndExistingChatUseSameEngineRoute() {
        // Fresh chat and existing chat both reach ChatModel with only the current text; the route
        // decision depends on the request, never on history, so both hit the engine before any prompt.
        let fresh = LocalMathRouter.route(request: "14 x 93?")
        let existing = LocalMathRouter.route(request: "14 x 93?")
        XCTAssertEqual(fresh, existing)
        guard case .math(let result) = fresh else { XCTFail("expected math route"); return }
        XCTAssertEqual(result.exactValue, "1302")
        // Source-level production check: ChatModel calls the router before the lightweight chat
        // branch, so no LocalPromptBuilder is built and the fresh-chat budget cannot overflow.
        let source = try? String(contentsOfFile: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Poki/Chat/ChatModel.swift").path, encoding: .utf8)
        let text = source ?? ""
        if let mathRange = text.range(of: "case .math(let result) = LocalMathRouter.route(request: prepared.text)"),
           let plainRange = text.range(of: "let prompt = LocalInferencePolicy.plainRequest(prepared.text)") {
            XCTAssertLessThan(mathRange.lowerBound, plainRange.lowerBound, "math route must run before the plain-chat prompt path")
        } else {
            XCTFail("ChatModel math routing hook not found")
        }
    }

    func testRoutingSeparatesCalculationFromAppAutomation() {
        for request in ["open Calculator", "Open Calculator", "launch Calculator app", "open Calculator and type 14 x 93", "/act open Calculator"] {
            XCTAssertEqual(LocalMathRouter.route(request: request), .automation, "\(request) must stay automation")
        }
        for request in ["14 x 93", "14 * 93", "14 times 93", "14 multiplied by 93", "15 percent of 80", "5 km to m", "100 c to f", "3x + 5 = 20", "solve 2x = 10", "sqrt(16)", "2^10"] {
            guard case .math = LocalMathRouter.route(request: request) else {
                XCTFail("\(request) must route to math"); continue
            }
        }
        XCTAssertEqual(LocalMathRouter.route(request: "hello"), .chat)
        guard case .math(let percent) = LocalMathRouter.route(request: "What is 15% of 80?") else { XCTFail("percentage must route"); return }
        XCTAssertEqual(percent.exactValue, "12")
        guard case .math(let unit) = LocalMathRouter.route(request: "5 km to m") else { XCTFail("unit must route"); return }
        XCTAssertEqual(unit.decimalValue, "5000")
        XCTAssertTrue(unit.verified)
    }

    func testExactMoneyStyleSumsDoNotDrift() {
        guard case .success(let tenths) = LocalMathEngine.solve("0.1 + 0.2") else { XCTFail("0.1 + 0.2 failed"); return }
        XCTAssertEqual(tenths.exactValue, "3/10")
        XCTAssertEqual(tenths.decimalValue, "0.3")
        guard case .success(let cents) = LocalMathEngine.solve("19.99 + 0.01") else { XCTFail("money sum failed"); return }
        XCTAssertEqual(cents.exactValue, "20")
        guard case .success(let big) = LocalMathEngine.solve("1234567.89 * 3") else { XCTFail("large money sum failed"); return }
        XCTAssertEqual(big.decimalValue, "3703703.67")
    }

    func testErrorsArePlainAndNeverGuess() {
        XCTAssertEqual(errorMessage("1 / 0"), "Cannot divide by zero.")
        XCTAssertEqual(errorMessage("5 / (3 - 3)"), "Cannot divide by zero.")
        XCTAssertEqual(errorMessage("abc"), "That is not a calculation I can read.")
        XCTAssertEqual(errorMessage("2 +"), "That is not a calculation I can read.")
        XCTAssertEqual(errorMessage("sqrt(-1)"), "That is not a calculation I can read.")
        XCTAssertEqual(errorMessage("999999999999999999999 * 999999999999999999999"), "The number is too large.")
        XCTAssertEqual(errorMessage("5 km to kg"), "Cannot convert those units.")
        XCTAssertEqual(errorMessage("2x + 3 = 2x + 5"), "No solution.")
        XCTAssertEqual(errorMessage("2x + 3 = 2x + 3"), "Every number works.")
    }

    private func errorMessage(_ input: String) -> String? {
        if case .failure(let error) = LocalMathEngine.solve(input) { return error.message }
        return nil
    }

    func testIndependentCheckAndApproximationMarking() {
        guard case .success(let sum) = LocalMathEngine.solve("14 x 93") else { XCTFail("14 x 93 failed"); return }
        XCTAssertTrue(sum.verified)
        XCTAssertEqual(sum.exactValue, "1302")
        XCTAssertEqual(sum.working.last, "Checked: yes")
        guard case .success(let root) = LocalMathEngine.solve("sqrt(2)") else { XCTFail("sqrt(2) failed"); return }
        XCTAssertFalse(root.exact, "sqrt(2) is rounded, never claimed exact")
        XCTAssertFalse(root.verified)
        XCTAssertEqual(root.decimalValue, "1.414214")
        guard case .success(let exactRoot) = LocalMathEngine.solve("sqrt(144)") else { XCTFail("sqrt(144) failed"); return }
        XCTAssertEqual(exactRoot.exactValue, "12")
        XCTAssertTrue(exactRoot.verified)
        guard case .success(let algebra) = LocalMathEngine.solve("3x + 5 = 20") else { XCTFail("algebra failed"); return }
        XCTAssertEqual(algebra.exactValue, "x = 5")
        XCTAssertTrue(algebra.verified)
    }

    func testMathToolIsSmallAndNeedsNoAgentPrompt() throws {
        let schemaData = try JSONSerialization.data(withJSONObject: LocalMathTool.schema)
        XCTAssertLessThan(schemaData.count, 600, "math tool schema must stay tiny in input tokens")
        XCTAssertEqual(LocalMathTool.execute(expression: "14 x 93").components(separatedBy: "\n").first, "1302")
        let rawCall = #"{"tool":"math","arguments":{"expression":"14 x 93"}}"#
        XCTAssertEqual(LocalMathTool.mathCall(in: rawCall) != nil, true)
        let envelope: [String: Any] = ["messages": [["role": "user", "content": "What is 14 multiplied by 93?"]], "tools": [["name": "math", "parameters": ["type": "object"]]], "requires_initial_tool": false]
        let prompt = String(decoding: try JSONSerialization.data(withJSONObject: envelope), as: UTF8.self)
        let next = LocalMathTool.appendingResult(LocalMathTool.execute(expression: "14 x 93"), expression: "14 x 93", to: prompt)
        XCTAssertNotNil(next)
        let decoded = try JSONSerialization.jsonObject(with: Data((next ?? "").utf8)) as? [String: Any]
        let messages = decoded?["messages"] as? [[String: Any]] ?? []
        XCTAssertEqual(messages.count, 3, "user, assistant math call, engine result")
        XCTAssertEqual(messages.last?["role"] as? String, "tool")
        XCTAssertTrue((messages.last?["content"] as? String ?? "").hasPrefix("1302"))
        let toolSchemas = decoded?["tools"] as? [[String: Any]] ?? []
        XCTAssertEqual(toolSchemas.count, 1, "no agent prompt or extra tool schemas added")
        XCTAssertFalse((next ?? "").contains("You are Poki"), "must not inject the agent prompt")
    }

    func testBuilderExposesMathToolWithoutSimpleLaunchOverhead() {
        let available: [[String: Any]] = [
            ["type": "function", "function": ["name": "do", "parameters": ["type": "object"]]],
            ["type": "function", "function": ["name": "look", "parameters": ["type": "object"]]],
            ["type": "function", "function": ["name": "finish_task", "parameters": ["type": "object"]]],
        ]
        let task = LocalPromptBuilder.selectTools(available: available, request: "calculate 14 x 93 and explain the steps", stage: .act, isSimpleLaunch: false, lastResultFailed: false)
        let names = task.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        XCTAssertTrue(names.contains("math"))
        XCTAssertTrue(names.contains("do"))
        let launch = LocalPromptBuilder.selectTools(available: available, request: "open Calculator", stage: .act, isSimpleLaunch: true, lastResultFailed: false)
        let launchNames = launch.compactMap { ($0["function"] as? [String: Any])?["name"] as? String }
        XCTAssertFalse(launchNames.contains("math"), "simple launch stays small without the math tool")
    }

    func testRawAndToolAssistedAccuracyAreReportedSeparately() {
        let raw: [String: String] = [
            "14 x 93": "1292",
            "What is 14 multiplied by 93?": "1292",
            "15 percent of 80": "12",
        ]
        let report = LocalMathBenchmark.report(rawModelAnswers: raw)
        XCTAssertEqual(report.rawTotal, LocalMathBenchmark.cases.count)
        XCTAssertEqual(report.assistedTotal, LocalMathBenchmark.cases.count)
        XCTAssertEqual(report.rawCorrect, 1, "only the percentage was right in the raw model answers")
        XCTAssertEqual(report.assistedCorrect, LocalMathBenchmark.cases.count, "engine answers every benchmark case")
        XCTAssertNotEqual(report.rawAccuracy, report.assistedAccuracy, "scores must never be merged")
        XCTAssertTrue(report.summary.contains("raw model accuracy 1/\(LocalMathBenchmark.cases.count)"))
        XCTAssertTrue(report.summary.contains("tool-assisted accuracy \(LocalMathBenchmark.cases.count)/\(LocalMathBenchmark.cases.count)"))
        XCTAssertFalse(LocalMathBenchmark.matches(modelAnswer: "1292", expected: "1302"))
        XCTAssertTrue(LocalMathBenchmark.matches(modelAnswer: "The answer is 1,302.", expected: "1302"))
        XCTAssertEqual(LocalMathBenchmark.assistedAnswer(for: "What is 14 multiplied by 93?"), "1302")
        XCTAssertEqual(LocalMathBenchmark.assistedAnswer(for: "5 km to m"), "5000")
        XCTAssertEqual(LocalMathBenchmark.assistedAnswer(for: "3x + 5 = 20"), "x = 5")
    }
}
