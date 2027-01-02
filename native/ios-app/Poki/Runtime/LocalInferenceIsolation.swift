import Foundation
#if canImport(MLX)
import MLX
#endif
#if canImport(MLXLLM)
import MLXLLM
import MLXLMCommon
import Tokenizers
#endif

/// Ordered stages of the progressive local inference isolation sequence.
/// Each stage runs without the automation system, tools, or network.
enum LocalInferenceIsolationStage: String, CaseIterable, Codable, Sendable {
    case configParse
    case tokenizerLoad
    case tokenization
    case weightLoad
    case tensorAllocation
    case prefill
    case singleToken
    case multiToken
    case gpuSync
    case decode
    case streaming
    case unload
}

enum LocalInferenceCheckStatus: String, Codable, Sendable {
    case passed
    case failed
    case skipped
    case unsupported
}

/// Metadata only: no prompt text, generated text, or user content.
struct LocalInferenceCheck: Codable, Equatable, Sendable {
    let stage: LocalInferenceIsolationStage
    let status: LocalInferenceCheckStatus
    let detail: String
    let elapsedSeconds: Double
    let headroomBytes: UInt64?
    let peakMLXBytes: Int?
}

/// Parses config.json metadata without executing repository code.
struct LocalModelConfigCheck: Equatable, Sendable {
    let modelType: String?
    let hiddenSize: Int?
    let numLayers: Int?
    let quantized: Bool
    let problems: [String]

    var valid: Bool { problems.isEmpty && modelType != nil && hiddenSize != nil && numLayers != nil }

    static func inspect(_ data: Data) -> Self {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Self(modelType: nil, hiddenSize: nil, numLayers: nil, quantized: false,
                        problems: ["config.json is not a JSON object"])
        }
        var problems: [String] = []
        let type = object["model_type"] as? String
        if type?.isEmpty != false { problems.append("missing model_type") }
        let hidden = (object["hidden_size"] as? NSNumber)?.intValue
        if hidden == nil || (hidden ?? 0) <= 0 { problems.append("missing or invalid hidden_size") }
        let layers = (object["num_hidden_layers"] as? NSNumber)?.intValue
        if layers == nil || (layers ?? 0) <= 0 { problems.append("missing or invalid num_hidden_layers") }
        let quantization = object["quantization"] as? [String: Any]
        if let quantization {
            let bits = (quantization["bits"] as? NSNumber)?.intValue
            if bits == nil || (bits ?? 0) <= 0 { problems.append("invalid quantization metadata") }
        }
        return Self(modelType: type, hiddenSize: hidden, numLayers: layers,
                    quantized: quantization != nil, problems: problems)
    }
}

/// Runs the twelve isolation stages in order and reports the first failing stage.
/// The caller owns the model folder; this code never mutates model files.
@MainActor
enum LocalInferenceIsolation {
    static let defaultPrompt = "What is 1 + 1?"

    nonisolated static func reportText(_ checks: [LocalInferenceCheck]) -> String {
        guard !checks.isEmpty else { return "No isolation stages ran." }
        let lines = checks.map { check in
            "\(check.stage.rawValue): \(check.status.rawValue) — \(check.detail) (\(String(format: "%.2f", check.elapsedSeconds))s)"
        }
        let firstFailure = checks.first { $0.status == .failed }
        let summary = firstFailure.map { "First failing stage: \($0.stage.rawValue)" } ?? "No stage failed."
        return ([summary] + lines).joined(separator: "\n")
    }

    static func run(choice: BacktapeModel.Choice, folder: URL,
                    prompt: String = defaultPrompt,
                    tokenLimit: Int = LocalInferencePolicy.maximumInputTokens,
                    onStage: (@MainActor (LocalInferenceCheck) -> Void)? = nil) async -> [LocalInferenceCheck] {
        var results: [LocalInferenceCheck] = []

        func finish(_ stage: LocalInferenceIsolationStage, _ status: LocalInferenceCheckStatus,
                    _ detail: String, since start: Date) {
            let check = LocalInferenceCheck(stage: stage, status: status, detail: detail,
                                            elapsedSeconds: max(0, Date().timeIntervalSince(start)),
                                            headroomBytes: BacktapeModel.headroom,
                                            peakMLXBytes: BacktapeModel.peakMLXBytes)
            results.append(check)
            onStage?(check)
        }

        var started = Date()
        do {
            let data = try Data(contentsOf: folder.appendingPathComponent("config.json"))
            let config = LocalModelConfigCheck.inspect(data)
            if config.valid {
                let quant = config.quantized ? "quantized" : "unquantized"
                finish(.configParse, .passed,
                       "model_type=\(config.modelType ?? "?") hidden=\(config.hiddenSize ?? 0) layers=\(config.numLayers ?? 0) \(quant)",
                       since: started)
            } else {
                finish(.configParse, .failed, config.problems.joined(separator: "; "), since: started)
                skipped(Array(LocalInferenceIsolationStage.allCases.dropFirst()), in: &results, onStage)
                return results
            }
        } catch {
            finish(.configParse, .failed, "config.json unreadable", since: started)
            skipped(Array(LocalInferenceIsolationStage.allCases.dropFirst()), in: &results, onStage)
            return results
        }

        #if canImport(MLXLLM)
        let loader = BacktapeTokenizerLoader()
        started = Date()
        let tokenizer: any MLXLMCommon.Tokenizer
        do {
            tokenizer = try await loader.load(from: folder)
            finish(.tokenizerLoad, .passed, "Tokenizer loaded", since: started)
        } catch {
            finish(.tokenizerLoad, .failed, "Tokenizer load failed: \(String(reflecting: type(of: error)))", since: started)
            skipped(Array(LocalInferenceIsolationStage.allCases.dropFirst(2)), in: &results, onStage)
            return results
        }

        started = Date()
        let ids = tokenizer.encode(text: prompt, addSpecialTokens: true)
        if ids.isEmpty {
            finish(.tokenization, .failed, "Tokenizer returned 0 tokens for the test prompt", since: started)
            skipped(Array(LocalInferenceIsolationStage.allCases.dropFirst(3)), in: &results, onStage)
            return results
        } else if ids.count > tokenLimit {
            finish(.tokenization, .failed, "Real token count \(ids.count) exceeds limit \(tokenLimit)", since: started)
            skipped(Array(LocalInferenceIsolationStage.allCases.dropFirst(3)), in: &results, onStage)
            return results
        } else {
            finish(.tokenization, .passed, "Real token count \(ids.count) tokens (limit \(tokenLimit))", since: started)
        }

        if ProcessInfo.processInfo.thermalState == .critical {
            started = Date()
            finish(.weightLoad, .failed, "Thermal state is critical; weight load refused", since: started)
            skipped(Array(LocalInferenceIsolationStage.allCases.dropFirst(4)), in: &results, onStage)
            return results
        }
        let beforeLoad = BacktapeModel.headroom
        started = Date()
        do {
            let container = try await LLMModelFactory.shared.loadContainer(from: folder, using: loader)
            finish(.weightLoad, .passed,
                   "Weights loaded; headroom \(BacktapeModel.headroom / 1_048_576) MiB of \(beforeLoad / 1_048_576) MiB before load",
                   since: started)

            started = Date()
            let peak = BacktapeModel.peakMLXBytes ?? 0
            if BacktapeModel.headroom >= LocalInferencePolicy.minimumHeadroom {
                finish(.tensorAllocation, .passed,
                       "MLX peak \(peak / 1_048_576) MiB; headroom \(BacktapeModel.headroom / 1_048_576) MiB",
                       since: started)
            } else {
                finish(.tensorAllocation, .failed,
                       "Headroom \(BacktapeModel.headroom / 1_048_576) MiB fell below the safety reserve",
                       since: started)
            }

            started = Date()
            var prefillPassed = false
            do {
                let one = try await stream(container: container, prompt: prompt, maxTokens: 1)
                if one.sawInfo {
                    prefillPassed = true
                    finish(.prefill, .passed, "Prefill completed; \(one.info)", since: started)
                    started = Date()
                    if one.chunks > 0 {
                        finish(.singleToken, .passed, "Single-token generation returned \(one.chunks) chunk(s)", since: started)
                    } else {
                        finish(.singleToken, .failed, "No output token produced for maxTokens=1; \(one.info)", since: started)
                    }
                } else {
                    finish(.prefill, .failed, "No prefill timing info reported", since: started)
                    skipped([.singleToken], in: &results, onStage)
                }
            } catch {
                finish(.prefill, .failed, "Prefill failed: \(String(reflecting: type(of: error)))", since: started)
                skipped([.singleToken], in: &results, onStage)
            }

            started = Date()
            do {
                let multi = try await stream(container: container, prompt: prompt, maxTokens: 8)
                if multi.sawInfo && multi.chunks > 0 {
                    finish(.multiToken, .passed, "Multi-token generation; \(multi.info)", since: started)
                } else {
                    finish(.multiToken, .failed, "Multi-token generation returned no output; \(multi.info)", since: started)
                }
                started = Date()
                #if canImport(MLX)
                MLX.Memory.clearCache()
                #endif
                finish(.gpuSync, .passed, "Session synchronize/clear and MLX cache clear completed", since: started)

                started = Date()
                let decoded = tokenizer.decode(tokenIds: ids, skipSpecialTokens: true)
                if decoded.isEmpty {
                    finish(.decode, .failed, "Decoding \(ids.count) tokens returned empty text", since: started)
                } else {
                    finish(.decode, .passed, "Decoded \(decoded.count) characters from \(ids.count) tokens", since: started)
                }

                started = Date()
                if multi.chunks > 0 {
                    finish(.streaming, .passed, "Received \(multi.chunks) streaming chunks", since: started)
                } else {
                    finish(.streaming, .failed, "No streaming chunks received", since: started)
                }
            } catch {
                finish(.multiToken, .failed, "Multi-token failed: \(String(reflecting: type(of: error)))", since: started)
                skipped([.gpuSync, .decode, .streaming], in: &results, onStage)
            }
            _ = prefillPassed
        } catch {
            finish(.weightLoad, .failed, "Weight load failed: \(String(reflecting: type(of: error)))", since: started)
            skipped([.tensorAllocation, .prefill, .singleToken, .multiToken, .gpuSync, .decode, .streaming],
                    in: &results, onStage)
        }

        started = Date()
        #if canImport(MLX)
        MLX.Memory.clearCache()
        #endif
        let after = BacktapeModel.headroom
        if after >= beforeLoad {
            finish(.unload, .passed,
                   "Cache cleared; headroom recovered to \(after / 1_048_576) MiB (was \(beforeLoad / 1_048_576) MiB before load)",
                   since: started)
        } else if after >= LocalInferencePolicy.minimumHeadroom {
            finish(.unload, .passed,
                   "Cache cleared; headroom \(after / 1_048_576) MiB stays above reserve (before load \(beforeLoad / 1_048_576) MiB)",
                   since: started)
        } else {
            finish(.unload, .failed,
                   "Headroom did not recover: \(after / 1_048_576) MiB after unload",
                   since: started)
        }
        return results
        #else
        skipped(Array(LocalInferenceIsolationStage.allCases.dropFirst(2)), in: &results, onStage)
        return results
        #endif
    }

    private static func skipped(_ stages: [LocalInferenceIsolationStage],
                                in results: inout [LocalInferenceCheck],
                                _ onStage: (@MainActor (LocalInferenceCheck) -> Void)?) {
        for stage in stages {
            let check = LocalInferenceCheck(stage: stage, status: .skipped,
                                            detail: "Skipped after an earlier stage failed",
                                            elapsedSeconds: 0,
                                            headroomBytes: BacktapeModel.headroom,
                                            peakMLXBytes: BacktapeModel.peakMLXBytes)
            results.append(check)
            onStage?(check)
        }
    }

    #if canImport(MLXLLM)
    private struct StreamOutcome {
        let text: String
        let chunks: Int
        let info: String
        let sawInfo: Bool
    }

    private static func stream(container: ModelContainer, prompt: String, maxTokens: Int) async throws -> StreamOutcome {
        let session = ChatSession(
            container,
            instructions: "Answer with one short sentence.",
            generateParameters: GenerateParameters(maxTokens: maxTokens, temperature: 0,
                                                   prefill: .init(stepSize: 128)),
            additionalContext: ["enable_thinking": false],
            tools: nil
        )
        var text = ""
        var chunks = 0
        var sawInfo = false
        var infoText = ""
        do {
            for try await item in session.streamDetails(to: prompt) {
                switch item {
                case .chunk(let piece):
                    text += piece
                    chunks += 1
                case .info(let info):
                    sawInfo = true
                    infoText = "promptTokens=\(info.totalPromptTokenCount) generatedTokens=\(info.generationTokenCount) prefill=\(String(format: "%.2f", info.promptTime))s generate=\(String(format: "%.2f", info.generateTime))s"
                default:
                    break
                }
            }
        } catch {
            await session.synchronize()
            await session.clear()
            throw error
        }
        await session.synchronize()
        await session.clear()
        return StreamOutcome(text: text, chunks: chunks, info: infoText, sawInfo: sawInfo)
    }
    #endif
}
