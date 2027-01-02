import Foundation

// Cloud request diagnostics (turn 11). Status: IMPLEMENTED_UNVERIFIED.
// Metadata only: provider, requested model, served model when the provider reports it,
// reasoning setting, and available usage figures. Never stores prompts, replies or credentials.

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
    let requestedModel: String
    let servedModel: String?
    let reasoningSetting: String
    let usage: CloudUsage?

    var line: String {
        "provider=\(provider) requested=\(requestedModel) served=\(servedModel ?? "not reported") reasoning=\(reasoningSetting) usage=[\(usage?.line ?? "not reported")]"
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

    /// Builds a report from one JSON response or one completed SSE payload. `fallbackReasoning`
    /// is the reasoning setting the request actually sent (for example "none", "low", "off").
    static func report(provider: String, requestedModel: String, reasoningSetting: String,
                       response: [String: Any], at: Date = Date()) -> CloudRequestReport {
        let served = (response["model"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return CloudRequestReport(at: at, provider: provider, requestedModel: requestedModel,
                                  servedModel: served ?? requestedModel,
                                  reasoningSetting: reasoningSetting,
                                  usage: usage(from: response))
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
        AppLog.shared.add(logCategory, report.line)
    }
}

/// Transparent stream sniffer that records metadata (provider, requested and served model,
/// reasoning setting, usage) without changing request payloads, response bytes, retries or errors.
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
                    self.finish(provider: provider, model: model, reasoning: reasoning)
                    continuation.finish()
                } catch {
                    self.finish(provider: provider, model: model, reasoning: reasoning)
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in
                task.cancel()
                self.finish(provider: provider, model: model, reasoning: reasoning)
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

    private func finish(provider: String, model: String, reasoning: String) {
        let data: Data? = lock.withLock {
            guard !recorded else { return nil }
            recorded = true
            return captured
        }
        guard let data, !data.isEmpty,
              let report = CloudRequestDiagnostics.report(provider: provider, requestedModel: model,
                                                          reasoningSetting: reasoning, streamData: data) else { return }
        CloudRequestDiagnostics.record(report)
    }
}
