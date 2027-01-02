import CoreFoundation
import Foundation

/// Validation profiles. These choose how many deterministic fixtures run; they are not
/// hardware compatibility claims.
enum LocalValidationProfile: String, CaseIterable, Codable, Sendable {
    case quick
    case standard
    case extended

    var arithmeticCheckLimit: Int {
        switch self {
        case .quick: 3
        case .standard: 5
        case .extended: 8
        }
    }
    var instructionCheckLimit: Int {
        switch self {
        case .quick: 1
        case .standard: 2
        case .extended: 3
        }
    }
    var structuredCheckLimit: Int {
        switch self {
        case .quick: 1
        case .standard: 3
        case .extended: 5
        }
    }
    var toolCaseLimit: Int {
        switch self {
        case .quick: 3
        case .standard: 6
        case .extended: 8
        }
    }
}

enum LocalValidationCategory: String, Codable, Sendable {
    case arithmetic
    case instruction
    case structuredOutput
    case toolCalling
}

struct LocalValidationOutcome: Codable, Equatable, Sendable {
    let id: String
    let category: LocalValidationCategory
    let passed: Bool
    let detail: String
}

struct LocalValidationReport: Codable, Equatable, Sendable {
    let profile: LocalValidationProfile
    let model: String
    let revision: String
    let startedAt: Date
    var outcomes: [LocalValidationOutcome]
    var elapsedSeconds: Double?

    var passedCount: Int { outcomes.filter { $0.passed }.count }
    var totalCount: Int { outcomes.count }
    var outcome: String {
        if outcomes.isEmpty { return "no_checks" }
        if outcomes.contains(where: { $0.category == .arithmetic && !$0.passed }) { return "arithmetic_failed" }
        if outcomes.contains(where: { $0.category == .instruction && !$0.passed }) { return "instruction_failed" }
        if outcomes.contains(where: { $0.category == .structuredOutput && !$0.passed }) { return "structured_output_failed" }
        if outcomes.contains(where: { $0.category == .toolCalling && !$0.passed }) { return "tool_calling_failed" }
        return "passed"
    }
}

/// Small JSON Schema validator for the supported subset: type, properties, required,
/// additionalProperties: false, items, enum, nested objects and arrays. Pure Foundation.
enum LocalJSONSchemaValidator {
    static func parseJSON(_ text: String) -> Any? {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("```json\n"), trimmed.hasSuffix("\n```") {
            trimmed = String(trimmed.dropFirst(8).dropLast(4))
        } else if trimmed.hasPrefix("```"), trimmed.hasSuffix("```"), trimmed.count >= 6 {
            trimmed = String(trimmed.dropFirst(3).dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard let data = trimmed.data(using: .utf8) else { return nil }
        return try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
    }

    static func validate(_ value: Any, schema: [String: Any], depth: Int = 0) -> Bool {
        guard depth <= 32 else { return false }
        if let allowed = schema["enum"] as? [Any] {
            let matched = allowed.contains { candidate in
                if let expected = candidate as? String, let actual = value as? String { return expected == actual }
                if let expected = candidate as? NSNumber, let actual = value as? NSNumber { return expected == actual }
                return false
            }
            if !matched { return false }
        }
        if let type = schema["type"] as? String {
            switch type {
            case "object": guard value is [String: Any] else { return false }
            case "array": guard value is [Any] else { return false }
            case "string": guard value is String else { return false }
            case "boolean":
                guard let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() else { return false }
            case "number", "integer":
                guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      number.doubleValue.isFinite else { return false }
                if type == "integer", number.doubleValue.rounded(.towardZero) != number.doubleValue { return false }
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
                   !validate(field, schema: fieldSchema, depth: depth + 1) { return false }
            }
        }
        if let array = value as? [Any], let items = schema["items"] as? [String: Any],
           !array.allSatisfy({ validate($0, schema: items, depth: depth + 1) }) { return false }
        return true
    }

    static func validate(jsonText: String, schemaText: String) -> Bool {
        guard let value = parseJSON(jsonText),
              let schema = parseJSON(schemaText) as? [String: Any] else { return false }
        return validate(value, schema: schema)
    }
}

// MARK: Mock tool harness

struct LocalMockToolResult: Equatable, Sendable {
    let output: String
    let isError: Bool
}

struct LocalMockToolCall: Equatable, Sendable {
    let name: String
    let argumentsJSON: String
}

enum LocalMockToolDecision: Equatable, Sendable {
    case executed(String)
    case denied(String)
    case cancelled
    case failed(String)
    case invalidRequest(String)
}

/// Fake tools only. It uses the same schema check and permission gate shape as the real route,
/// and it never touches a device, app, network or model.
final class LocalMockToolHarness {
    let allowed: Set<String>
    let schemas: [String: [String: Any]]
    var approval: (String) -> Bool
    var isCancelled: () -> Bool
    var handlers: [String: (String) -> LocalMockToolResult]
    private(set) var dispatchLog: [String] = []

    init(allowed: Set<String>, schemas: [String: [String: Any]],
         approval: @escaping (String) -> Bool = { _ in true },
         isCancelled: @escaping () -> Bool = { false },
         handlers: [String: (String) -> LocalMockToolResult]) {
        self.allowed = allowed
        self.schemas = schemas
        self.approval = approval
        self.isCancelled = isCancelled
        self.handlers = handlers
    }

    func dispatch(_ call: LocalMockToolCall) -> LocalMockToolDecision {
        if isCancelled() {
            dispatchLog.append("cancelled:\(call.name)")
            return .cancelled
        }
        guard let schema = schemas[call.name] else {
            dispatchLog.append("invalid:\(call.name)")
            return .invalidRequest("unknown_tool")
        }
        guard allowed.contains(call.name) else {
            dispatchLog.append("invalid:\(call.name)")
            return .invalidRequest("unknown_tool")
        }
        guard let data = call.argumentsJSON.data(using: .utf8),
              let parsed = try? JSONSerialization.jsonObject(with: data),
              let arguments = parsed as? [String: Any] else {
            dispatchLog.append("invalid:\(call.name)")
            return .invalidRequest("malformed_arguments")
        }
        let required = schema["required"] as? [String] ?? []
        if !required.allSatisfy({ arguments[$0] != nil }) {
            dispatchLog.append("invalid:\(call.name)")
            return .invalidRequest("missing_argument")
        }
        guard LocalJSONSchemaValidator.validate(arguments, schema: schema) else {
            dispatchLog.append("invalid:\(call.name)")
            return .invalidRequest("invalid_argument")
        }
        guard approval(call.name) else {
            dispatchLog.append("denied:\(call.name)")
            return .denied("permission_denied")
        }
        guard let handler = handlers[call.name] else {
            dispatchLog.append("failed:\(call.name)")
            return .failed("no_mock_handler")
        }
        let result = handler(call.argumentsJSON)
        if result.isError {
            dispatchLog.append("failed:\(call.name)")
            return .failed(result.output)
        }
        dispatchLog.append("executed:\(call.name)")
        return .executed(result.output)
    }
}

// MARK: Compatibility matrix

/// Ordered evidence ladder. Higher levels need real evidence; source existence never promotes
/// a model past `sourceCompatible`.
enum LocalCompatibilityLevel: String, Codable, Comparable, CaseIterable, Sendable {
    case unsupported
    case theoreticallySupported = "theoretically_supported"
    case sourceCompatible = "source_compatible"
    case compiled
    case runtimeVerified = "runtime_verified"
    case hardwareVerified = "hardware_verified"

    private var rank: Int {
        switch self {
        case .unsupported: 0
        case .theoreticallySupported: 1
        case .sourceCompatible: 2
        case .compiled: 3
        case .runtimeVerified: 4
        case .hardwareVerified: 5
        }
    }

    static func < (lhs: LocalCompatibilityLevel, rhs: LocalCompatibilityLevel) -> Bool {
        lhs.rank < rhs.rank
    }
}

enum LocalCompatibilityFeature: String, CaseIterable, Codable, Sendable {
    case loading
    case basicInference = "basic_inference"
    case streaming
    case arithmetic
    case reasoning
    case coding
    case structuredOutput = "structured_output"
    case nativeToolCalling = "native_tool_calling"
    case multiStepAutomation = "multi_step_automation"
    case vision
    case memoryConsumption = "memory_consumption"
    case thermalBehavior = "thermal_behavior"
    case sustainedInference = "sustained_inference"
}

struct ModelCompatibilityRecord: Codable, Equatable, Sendable {
    let model: String
    let revision: String
    let backend: String
    let quantization: String
    var levels: [String: LocalCompatibilityLevel]
    let updatedAt: Date

    init(model: String, revision: String, backend: String, quantization: String,
         levels: [LocalCompatibilityFeature: LocalCompatibilityLevel] = [:], updatedAt: Date = Date()) {
        self.model = model
        self.revision = revision
        self.backend = backend
        self.quantization = quantization
        self.levels = Dictionary(uniqueKeysWithValues: LocalCompatibilityFeature.allCases.map { ($0.rawValue, levels[$0] ?? .unsupported) })
        self.updatedAt = updatedAt
    }

    func level(for feature: LocalCompatibilityFeature) -> LocalCompatibilityLevel {
        levels[feature.rawValue] ?? .unsupported
    }

    mutating func set(_ level: LocalCompatibilityLevel, for feature: LocalCompatibilityFeature) {
        levels[feature.rawValue] = level
    }

    /// Overall claim limited to the three core features; the lowest proven core level wins.
    var coreOverall: LocalCompatibilityLevel {
        [level(for: .loading), level(for: .basicInference), level(for: .streaming)].min() ?? .unsupported
    }

    /// Reports features whose claim is ahead of a prerequisite (for example runtimeVerified
    /// without compiled). Empty means the record is internally consistent.
    var inconsistencies: [String] {
        var problems: [String] = []
        for feature in LocalCompatibilityFeature.allCases {
            let level = level(for: feature)
            if feature != .loading && level >= .compiled && level(for: .loading) < .sourceCompatible {
                problems.append("\(feature.rawValue): compiled without source-compatible loading")
            }
            if level >= .runtimeVerified && level(for: .basicInference) < level {
                problems.append("\(feature.rawValue): \(level.rawValue) claim is above basic inference evidence")
            }
            if feature == .vision && level > .unsupported && level(for: .basicInference) < .runtimeVerified {
                problems.append("vision: claimed before basic inference is runtime verified")
            }
        }
        return problems
    }
}

// MARK: Fixtures and runner

struct LocalValidationFixture: Equatable, Sendable {
    let id: String
    let prompt: String
    let expected: String
}

struct LocalStructuredFixture: Equatable, Sendable {
    let id: String
    let prompt: String
    let schema: String
}

enum LocalValidationFixtures {
    static let arithmetic: [LocalValidationFixture] = [
        .init(id: "arith_1", prompt: "What is 1 + 1? Reply with only the number.", expected: "2"),
        .init(id: "arith_2", prompt: "What is 2 + 3? Reply with only the number.", expected: "5"),
        .init(id: "arith_3", prompt: "What is 7 - 3? Reply with only the number.", expected: "4"),
        .init(id: "arith_4", prompt: "What is 3 × 2? Reply with only the number.", expected: "6"),
        .init(id: "arith_5", prompt: "What is 8 ÷ 2? Reply with only the number.", expected: "4"),
        .init(id: "arith_6", prompt: "What is 10 - 4? Reply with only the number.", expected: "6"),
        .init(id: "arith_7", prompt: "What is 6 + 6? Reply with only the number.", expected: "12"),
        .init(id: "arith_8", prompt: "What is 9 ÷ 3? Reply with only the number.", expected: "3")
    ]

    static let instructions: [LocalValidationFixture] = [
        .init(id: "instr_hello", prompt: "Reply with only the word hello.", expected: "hello"),
        .init(id: "instr_seven", prompt: "Return the number 7.", expected: "7"),
        .init(id: "instr_capital", prompt: "What is the capital of France? Reply with only the city name.", expected: "paris")
    ]

    static let structured: [LocalStructuredFixture] = [
        .init(id: "struct_object",
              prompt: #"Return only this JSON object: {"name":"Poki","count":2}"#,
              schema: #"{"type":"object","required":["name","count"],"additionalProperties":false,"properties":{"name":{"type":"string"},"count":{"type":"integer"}}}"#),
        .init(id: "struct_array",
              prompt: #"Return only the JSON array [1,2,3]."#,
              schema: #"{"type":"array","items":{"type":"integer"}}"#),
        .init(id: "struct_nested",
              prompt: #"Return only JSON for a Poki task with verified=true and steps ["open","check"]."#,
              schema: #"{"type":"object","required":["task","verified"],"additionalProperties":false,"properties":{"task":{"type":"object","required":["steps"],"properties":{"steps":{"type":"array","items":{"type":"string"}}}},"verified":{"type":"boolean"}}}"#),
        .init(id: "struct_enum",
              prompt: #"Return only JSON with mode set to "chat"."#,
              schema: #"{"type":"object","required":["mode"],"properties":{"mode":{"type":"string","enum":["chat","act"]}}}"#),
        .init(id: "struct_types",
              prompt: #"Return only JSON with a number and a boolean."#,
              schema: #"{"type":"object","required":["score","ok"],"properties":{"score":{"type":"number"},"ok":{"type":"boolean"}}}"#)
    ]
}

struct LocalValidationRunner {
    typealias Generate = @Sendable (String, String) async -> String?

    static func normalize(_ text: String) -> String {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        value = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'`"))
        value = value.lowercased()
        while value.contains("  ") { value = value.replacingOccurrences(of: "  ", with: " ") }
        return value
    }

    static func run(profile: LocalValidationProfile, model: String, revision: String,
                    generate: Generate, now: Date = Date()) async -> LocalValidationReport {
        var report = LocalValidationReport(profile: profile, model: model, revision: revision,
                                           startedAt: now, outcomes: [], elapsedSeconds: nil)
        let start = Date()

        for fixture in LocalValidationFixtures.arithmetic.prefix(profile.arithmeticCheckLimit) {
            let answer = await generate(fixture.prompt, "Answer with a single number.")
            let normalized = answer.map(normalize) ?? ""
            report.outcomes.append(.init(id: fixture.id, category: .arithmetic,
                                         passed: normalized == fixture.expected,
                                         detail: "expected \(fixture.expected)"))
        }
        for fixture in LocalValidationFixtures.instructions.prefix(profile.instructionCheckLimit) {
            let answer = await generate(fixture.prompt, "Follow the instruction exactly.")
            let normalized = answer.map(normalize) ?? ""
            report.outcomes.append(.init(id: fixture.id, category: .instruction,
                                         passed: normalized == fixture.expected,
                                         detail: "expected \(fixture.expected)"))
        }
        for fixture in LocalValidationFixtures.structured.prefix(profile.structuredCheckLimit) {
            let answer = await generate(fixture.prompt, "Return only valid JSON matching the request.")
            let passed = answer.map { LocalJSONSchemaValidator.validate(jsonText: $0, schemaText: fixture.schema) } ?? false
            report.outcomes.append(.init(id: fixture.id, category: .structuredOutput,
                                         passed: passed,
                                         detail: passed ? "schema valid" : "JSON did not match schema"))
        }

        let mockCases = LocalMockToolCase.all.prefix(profile.toolCaseLimit)
        for testCase in mockCases {
            let result = testCase.run()
            report.outcomes.append(.init(id: "mock_\(testCase.id)", category: .toolCalling,
                                         passed: result.passed,
                                         detail: result.detail))
        }
        report.elapsedSeconds = Date().timeIntervalSince(start)
        return report
    }
}

// MARK: Deterministic mock tool cases

/// Eight deterministic mock tool cases. No device, app, network or model is used.
struct LocalMockToolCase: Sendable {
    let id: String
    let run: @Sendable () -> (passed: Bool, detail: String)

    private static let schemas: [String: [String: Any]] = [
        "find_app": ["type": "object", "required": ["name"], "additionalProperties": false,
                     "properties": ["name": ["type": "string"]]],
        "do": ["type": "object", "required": ["intent", "actions"], "additionalProperties": false,
               "properties": ["intent": ["type": "string"],
                              "actions": ["type": "array", "items": ["type": "string"]]]]
    ]
    private static let allowed: Set<String> = ["find_app", "do"]

    private static func baseHarness(approval: @escaping (String) -> Bool = { _ in true },
                                    isCancelled: @escaping () -> Bool = { false },
                                    failDo: Bool = false) -> LocalMockToolHarness {
        LocalMockToolHarness(allowed: allowed, schemas: schemas, approval: approval,
                             isCancelled: isCancelled, handlers: [
            "find_app": { _ in LocalMockToolResult(output: "Installed: com.example.TestApp", isError: false) },
            "do": { _ in failDo
                ? LocalMockToolResult(output: "not_sent: mock tap failed", isError: true)
                : LocalMockToolResult(output: "sent; mock screen verified", isError: false) }
        ])
    }

    static let all: [LocalMockToolCase] = [
        LocalMockToolCase(id: "single_call") {
            let harness = baseHarness()
            let decision = harness.dispatch(.init(name: "find_app", argumentsJSON: #"{"name":"Calculator"}"#))
            let ok = decision == .executed("Installed: com.example.TestApp") && harness.dispatchLog == ["executed:find_app"]
            return (ok, "single valid call executes once")
        },
        LocalMockToolCase(id: "sequential_calls") {
            let harness = baseHarness()
            let first = harness.dispatch(.init(name: "find_app", argumentsJSON: #"{"name":"Calculator"}"#))
            let second = harness.dispatch(.init(name: "do", argumentsJSON: #"{"intent":"Open","actions":["launch"]}"#))
            let ok = first == .executed("Installed: com.example.TestApp")
                && second == .executed("sent; mock screen verified")
                && harness.dispatchLog == ["executed:find_app", "executed:do"]
            return (ok, "two sequential calls keep order and results")
        },
        LocalMockToolCase(id: "invalid_name") {
            let harness = baseHarness()
            let decision = harness.dispatch(.init(name: "open_calculator", argumentsJSON: "{}"))
            return (decision == .invalidRequest("unknown_tool"), "unknown tool name is rejected")
        },
        LocalMockToolCase(id: "missing_argument") {
            let harness = baseHarness()
            let decision = harness.dispatch(.init(name: "find_app", argumentsJSON: "{}"))
            return (decision == .invalidRequest("missing_argument"), "missing required argument is rejected")
        },
        LocalMockToolCase(id: "malformed_argument") {
            let harness = baseHarness()
            let decision = harness.dispatch(.init(name: "find_app", argumentsJSON: #"{"name":"Calculator""#))
            return (decision == .invalidRequest("malformed_arguments"), "malformed JSON is rejected")
        },
        LocalMockToolCase(id: "permission_denied") {
            let harness = baseHarness(approval: { _ in false })
            let decision = harness.dispatch(.init(name: "do", argumentsJSON: #"{"intent":"Open","actions":["launch"]}"#))
            return (decision == .denied("permission_denied"), "owner denial stops execution")
        },
        LocalMockToolCase(id: "cancelled") {
            let harness = baseHarness(isCancelled: { true })
            let decision = harness.dispatch(.init(name: "find_app", argumentsJSON: #"{"name":"Calculator"}"#))
            return (decision == .cancelled, "cancelled turn dispatches nothing")
        },
        LocalMockToolCase(id: "failed_execution") {
            let harness = baseHarness(failDo: true)
            let decision = harness.dispatch(.init(name: "do", argumentsJSON: #"{"intent":"Open","actions":["launch"]}"#))
            return (decision == .failed("not_sent: mock tap failed"), "mock tool failure is reported, not hidden")
        }
    ]
}
