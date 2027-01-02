import Foundation

// Cloud request diagnostics (turn 11; turn 22 adds routing, metering and verification fields).
// Status: IMPLEMENTED_UNVERIFIED. Metadata only: provider, auth method, requested and served
// model, verified vs inferred fields, reasoning, execution location, metering status, usage
// figures, latency, routing decisions and escalation/fallback history. Never stores prompts,
// replies, screenshots or credentials. Never labels a route Instant, unlimited or unmetered
// without reliable server evidence; today no provider response reports a billing path.

struct CloudUsage: Codable, Equatable, Sendable {
    let inputTokens: Int?
    let outputTokens: Int?
    let totalTokens: Int?
    let cachedInputTokens: Int?

    var line: String {
        "input=\(inputTokens.map(String.init) ?? "n/a") output=\(outputTokens.map(String.init) ?? "n/a") total=\(totalTokens.map(String.init) ?? "n/a") cached=\(cachedInputTokens.map(String.init) ?? "n/a")"
    }
}

struct CloudRequestReport: Codable, Equatable, Sendable {
    let at: Date
    let provider: String
    let authenticationMethod: String
    let requestedModel: String
    let servedModel: String?
    let servedModelVerified: Bool
    let reasoningSetting: String
    let requestedReasoningEffort: String
    let confirmedReasoningEffort: String?
    let confirmedReasoningEffortVerified: Bool
    let executionLocation: String
    let meteringStatus: String
    let usageAllowanceImpact: String
    let usage: CloudUsage?
    let latencyMs: Int?
    let routingDecision: String
    let escalationHistory: [String]
    let fallbackHistory: [String]
    let verifiedFields: [String]
    let inferredOrUnavailableFields: [String]

    /// The original compact line, kept for existing log readers and tests.
    var line: String {
        "provider=\(provider) requested=\(requestedModel) served=\(servedModel ?? "not reported") reasoning=\(reasoningSetting) usage=[\(usage?.line ?? "not reported")]"
    }

    /// Full metadata lines for the dedicated cloud diagnostics screen. Verified server fields
    /// and inferred/unavailable fields are kept separate and labelled.
    var detailLines: [String] {
        [
            "provider=\(provider) auth=\(authenticationMethod) execution=\(executionLocation)",
            "requestedModel=\(requestedModel) servedModel=\(servedModel ?? "not reported") servedModelVerified=\(servedModelVerified ? "yes" : "no")",
            "requestedReasoningEffort=\(requestedReasoningEffort) confirmedReasoningEffort=\(confirmedReasoningEffort ?? "not reported") confirmedReasoningEffortVerified=\(confirmedReasoningEffortVerified ? "yes" : "no")",
            "metering=\(meteringStatus) allowanceImpact=\(usageAllowanceImpact) latencyMs=\(latencyMs.map(String.init) ?? "n/a")",
            "routing=\(routingDecision) escalations=\(escalationHistory.isEmpty ? "none" : escalationHistory.joined(separator: " > ")) fallbacks=\(fallbackHistory.isEmpty ? "none" : fallbackHistory.joined(separator: " > "))",
            "usage=[\(usage?.line ?? "not reported")] verifiedFields=\(verifiedFields.joined(separator: ",")) inferredOrUnavailableFields=\(inferredOrUnavailableFields.joined(separator: ","))",
        ]
    }
}

enum CloudRequestDiagnostics {
    static let logCategory = "cloud-diagnostics"

    static func usage(from object: [String: Any]) -> CloudUsage? {
        guard let usage = object["usage"] as? [String: Any] else { return nil }
        let input = (usage["input_tokens"] ?? usage["prompt_tokens"]) as? Int
        let output = (usage["output_tokens"] ?? usage["completion_tokens"]) as? Int
        let total = usage["total_tokens"] as? Int
        let cached = ((usage["input_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int)
            ?? ((usage["prompt_tokens_details"] as? [String: Any])?["cached_tokens"] as? Int)
        if input == nil && output == nil && total == nil && cached == nil { return nil }
        return CloudUsage(inputTokens: input, outputTokens: output, totalTokens: total, cachedInputTokens: cached)
    }

    static func authenticationMethod(for provider: String) -> String {
        let lower = provider.lowercased()
        if lower.contains("codex") || lower.contains("chatgpt") { return "ChatGPT sign-in (Codex OAuth)" }
        if lower.contains("api key") || lower.contains("openai") { return "API key" }
        return "provider credential"
    }

    /// Maps the documented plan-sharing error codes to plain guidance. The string is guidance,
    /// not proof that a billing path changed: OpenAI says it never silently switches billing.
    static func errorGuidance(code: String) -> String {
        switch code {
        case "subscription_sharing_usage_limit_exceeded":
            return "HTTP 429: plan usage limit reached. Pause inference and open ChatGPT settings, Usage."
        case "subscription_sharing_usage_unavailable":
            return "HTTP 503: plan usage is unavailable. Back off for a bounded time and retry."
        case "subscription_sharing_unsupported_capability":
            return "HTTP 400: this capability is unsupported. Read error.param; do not guess Instant."
        case "subscription_sharing_route_not_supported":
            return "HTTP 403: this route is not supported for plan sharing."
        case "subscription_sharing_user_not_eligible":
            return "HTTP 403: this account is not eligible for plan sharing in this app."
        default:
            return "No official guidance for this error code. Stop and show the status; never switch billing silently."
        }
    }

    /// Builds a report from one JSON response or one completed SSE payload. `reasoningSetting`
    /// is the reasoning setting the request actually sent (for example "none", "low", "off").
    static func report(provider: String, requestedModel: String, reasoningSetting: String,
                       response: [String: Any], at: Date = Date(),
                       authenticationMethod: String? = nil,
                       latencyMs: Int? = nil,
                       routingDecision: String? = nil,
                       escalationHistory: [String] = [],
                       fallbackHistory: [String] = []) -> CloudRequestReport {
        let rawServed = (response["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let servedModelVerified = rawServed != nil
        let confirmed = ((response["reasoning"] as? [String: Any])?["effort"] as? String)
            .flatMap { $0.isEmpty ? nil : $0 }
            ?? (response["reasoning_effort"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let confirmedVerified = confirmed != nil
        let usage = usage(from: response)
        let auth = authenticationMethod ?? authenticationMethod(for: provider)
        var verified: [String] = []
        if servedModelVerified { verified.append("servedModel") }
        if confirmedVerified { verified.append("confirmedReasoningEffort") }
        if usage != nil { verified.append("usage") }
        var inferred = ["requestedModel", "requestedReasoningEffort", "executionLocation", "meteringStatus", "usageAllowanceImpact"]
        if !servedModelVerified { inferred.append("servedModel(fallbackToRequested)") }
        if !confirmedVerified { inferred.append("confirmedReasoningEffort") }
        let route = routingDecision ?? "Requested \(requestedModel) with reasoning \(reasoningSetting). No automatic model escalation by Poki."
        return CloudRequestReport(
            at: at,
            provider: provider,
            authenticationMethod: auth,
            requestedModel: requestedModel,
            servedModel: rawServed ?? requestedModel,
            servedModelVerified: servedModelVerified,
            reasoningSetting: reasoningSetting,
            requestedReasoningEffort: reasoningSetting,
            confirmedReasoningEffort: confirmed,
            confirmedReasoningEffortVerified: confirmedVerified,
            executionLocation: "cloud",
            meteringStatus: "not verified; provider response does not report billing or allowance",
            usageAllowanceImpact: usage == nil ? "not reported by provider" : "token usage reported; allowance impact not reported",
            usage: usage,
            latencyMs: latencyMs,
            routingDecision: route,
            escalationHistory: escalationHistory,
            fallbackHistory: fallbackHistory,
            verifiedFields: verified,
            inferredOrUnavailableFields: inferred
        )
    }

    /// Reads the served model and usage from a provider stream or plain response. Only metadata
    /// fields are extracted; message text is ignored.
    static func completionPayload(from data: Data) -> [String: Any]? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let response = object["response"] as? [String: Any] { return response }
            if object["usage"] != nil || object["model"] != nil { return object }
        }
        let text = String(decoding: data, as: UTF8.self)
        var found: [String: Any]?
        for line in text.split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("data:") else { continue }
            let payload = trimmed.dropFirst(5).trimmingCharacters(in: .whitespaces)
            guard payload != "[DONE]", let json = payload.data(using: .utf8),
                  let object = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { continue }
            if let response = object["response"] as? [String: Any] {
                if response["usage"] != nil || response["model"] != nil { found = response }
            } else if object["usage"] != nil || object["model"] != nil {
                found = object
            }
        }
        return found
    }

    static func report(provider: String, requestedModel: String, reasoningSetting: String,
                       streamData: Data) -> CloudRequestReport? {
        guard let payload = completionPayload(from: streamData) else { return nil }
        return report(provider: provider, requestedModel: requestedModel,
                      reasoningSetting: reasoningSetting, response: payload)
    }

    static func record(_ report: CloudRequestReport) {
        CloudDiagnosticsLog.shared.append(report)
        for line in report.detailLines {
            AppLog.shared.add(logCategory, line)
        }
    }
}

/// Bounded in-memory list for the dedicated cloud diagnostics screen. Metadata only.
final class CloudDiagnosticsLog: @unchecked Sendable {
    static let shared = CloudDiagnosticsLog()
    private let lock = NSLock()
    private var stored: [CloudRequestReport] = []
    private let limit = 20

    func append(_ report: CloudRequestReport) {
        lock.lock()
        defer { lock.unlock() }
        stored.append(report)
        if stored.count > limit { stored.removeFirst(stored.count - limit) }
    }

    func reports() -> [CloudRequestReport] {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func reportLines() -> [String] {
        reports().flatMap { $0.detailLines }
    }

    func clear() {
        lock.lock()
        stored.removeAll()
        lock.unlock()
    }
}

/// Transparent stream sniffer that records metadata (provider, requested and served model,
/// reasoning setting, usage, latency) without changing request payloads, response bytes, retries
/// or errors.
final class CloudDiagnosticHTTPClient: ProviderHTTPClient, @unchecked Sendable {
    private static let maxCaptureBytes = 1_048_576

    private let providerName: String
    private let requestedModel: String
    private let reasoningSetting: String
    private let underlying: any ProviderHTTPClient
    private let lock = NSLock()
    private var captured = Data()
    private var recorded = false

    init(providerName: String, requestedModel: String, reasoningSetting: String, underlying: any ProviderHTTPClient) {
        self.providerName = providerName
        self.requestedModel = requestedModel
        self.reasoningSetting = reasoningSetting
        self.underlying = underlying
    }

    func send(_ request: URLRequest) async throws -> ProviderHTTPResponse {
        try await send(request, timeoutPolicy: .request)
    }

    func send(_ request: URLRequest, timeoutPolicy: ProviderHTTPTimeoutPolicy) async throws -> ProviderHTTPResponse {
        let started = Date()
        let response = try await underlying.send(request, timeoutPolicy: timeoutPolicy)
        guard (200..<300).contains(response.statusCode) else { return response }
        let provider = providerName, model = requestedModel, reasoning = reasoningSetting
        let wrapped = AsyncThrowingStream<Data, Error> { continuation in
            let task = Task {
                do {
                    for try await chunk in response.body {
                        self.capture(chunk)
                        continuation.yield(chunk)
                    }
                    self.finish(provider: provider, model: model, reasoning: reasoning, started: started)
                    continuation.finish()
                } catch {
                    self.finish(provider: provider, model: model, reasoning: reasoning, started: started)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                self.finish(provider: provider, model: model, reasoning: reasoning, started: started)
            }
        }
        return ProviderHTTPResponse(statusCode: response.statusCode, headers: response.headers, body: wrapped)
    }

    private func capture(_ chunk: Data) {
        lock.withLock {
            guard captured.count < Self.maxCaptureBytes else { return }
            captured.append(chunk.prefix(Self.maxCaptureBytes - captured.count))
        }
    }

    private func finish(provider: String, model: String, reasoning: String, started: Date) {
        let data: Data? = lock.withLock {
            guard !recorded else { return nil }
            recorded = true
            return captured
        }
        guard let data, !data.isEmpty,
              let payload = CloudRequestDiagnostics.completionPayload(from: data) else { return }
        let report = CloudRequestDiagnostics.report(
            provider: provider, requestedModel: model, reasoningSetting: reasoning,
            response: payload,
            latencyMs: max(0, Int(Date().timeIntervalSince(started) * 1000)),
            routingDecision: "Provider stream path. Requested model and reasoning were set by Poki; no automatic model escalation."
        )
        CloudRequestDiagnostics.record(report)
    }
}
