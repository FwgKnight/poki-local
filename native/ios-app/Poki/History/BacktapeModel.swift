import Foundation
import Observation
import UIKit
import os
import Metal
import Darwin
#if canImport(MLX)
import MLX
#endif
#if canImport(MLXLLM)
import MLXLLM
import MLXLMCommon
import Tokenizers
#endif

/// The model the owner downloads to this iPhone (the owner, 2026-11-15 and 2026-11-18). It can be the
/// decision model of skills and paths, and it writes Screen History's notes on an iPhone without
/// Apple Intelligence. It can be downloaded whether or not the iPhone has Apple Intelligence. The
/// weights come from Hugging Face at one pinned revision, are kept in the app's own folder, and run
/// on the phone with MLX. Nothing it is given leaves the phone.
@MainActor
@Observable
final class BacktapeModel {
    static let shared = BacktapeModel()

    enum State: Equatable {
        case missing
        case downloading(Double)
        case ready
        case failed
    }

    /// Why a download stopped, for the model's page: each has its own words and the same way on.
    enum Stop: Equatable {
        /// The connection was lost or there was none.
        case connection
        /// The server did not send the file, or sent another one.
        case server
        /// The phone has no room for the files still to come.
        case space
        case other
    }

    /// A model the owner can pick. Each is pinned to one revision so every phone gets the same files.
    struct Choice: Identifiable, Equatable {
        let id: String
        let name: String
        let repo: String
        let revision: String
        let files: [String]
        let sizes: [Int64]
        var bytes: Int64 { sizes.reduce(0, +) }
    }

    /// Both Apache 2.0, 4-bit, from mlx-community on Hugging Face (the owner, 2026-11-15: let people
    /// choose between Qwen 3 and Qwen 3.5).
    static let choices: [Choice] = [
        Choice(
            id: "qwen3", name: "Qwen 3 1.7B", repo: "mlx-community/Qwen3-1.7B-4bit",
            revision: "3b1b1768f8f8cf8351c712464f906e86c2b8269e",
            files: ["config.json", "added_tokens.json", "special_tokens_map.json", "tokenizer_config.json",
                    "model.safetensors.index.json", "merges.txt", "vocab.json", "tokenizer.json", "model.safetensors"],
            sizes: [937, 707, 613, 9_706, 49_731, 1_671_853, 2_776_833, 11_422_654, 968_080_210]
        ),
        Choice(
            id: "qwen35", name: "Qwen 3.5 2B", repo: "mlx-community/Qwen3.5-2B-4bit",
            revision: "674aaa7240b91e8012fcad5d791b7dfe5ba90207",
            files: ["config.json", "tokenizer_config.json", "chat_template.jinja", "model.safetensors.index.json",
                    "vocab.json", "tokenizer.json", "model.safetensors"],
            sizes: [3_113, 1_139, 7_755, 81_722, 6_722_759, 19_989_343, 1_722_271_785]
        ),
    ]

    /// The picked model. Picking another removes the files of the one before, so only one is kept.
    var choice: Choice {
        didSet {
            guard choice != oldValue else { return }
            defaults.set(choice.id, forKey: "history.summaryModel")
            dropJob()
            // Answers asked of the model before are no longer wanted: they are dropped, not returned.
            epoch += 1
            release()
            try? FileManager.default.removeItem(at: directory)
            state = .missing
            stopped = nil
            kept = 0
        }
    }

    /// MLX needs a real GPU and room for about 1 GB of weights beside the app: an iPhone with 6 GB
    /// of memory or more (the page says so, see `requirement`).
    nonisolated static var supported: Bool {
        #if canImport(MLXLLM) && !targetEnvironment(simulator)
        return ProcessInfo.processInfo.physicalMemory >= 5_500_000_000
        #else
        return false
        #endif
    }

    /// Built with MLX and on a real iPhone: the models are listed, and one that `supported` rules
    /// out says why on its page.
    nonisolated static var offered: Bool {
        #if canImport(MLXLLM) && !targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private(set) var state: State = .missing
    /// Why the last download stopped, while `state` is `.failed`.
    private(set) var stopped: Stop?
    /// Bytes of the picked model already on the phone as whole files: a download that was stopped
    /// goes on after them.
    private(set) var kept: Int64 = 0
    private let defaults: UserDefaults
    private let directory: URL
    private let downloadSupported: @MainActor () -> Bool
    private let downloadFiles: (@MainActor () async throws -> Void)?
    private let downloadFinished: @MainActor () -> Void
    @ObservationIgnored private var memoryWarningObserver: BacktapeMemoryWarningObserver?
    private var job: Task<Void, Never>?
    private var last: Task<String?, Never>?
    private var activeRun: Task<String?, Never>?
    private var pressureAt: Date?
    private var pressureGuard = LocalPressureGuard()
    private var currentProfile: LocalContextProfile = .minimal
    private(set) var lastInferenceFailure: String?
    static var headroom: UInt64 { UInt64(os_proc_available_memory()) }
    static var peakMLXBytes: Int? {
        #if canImport(MLX)
        return MLX.Memory.peakMemory
        #else
        return nil
        #endif
    }
    static var deviceSummary: String {
        var system = utsname()
        uname(&system)
        let machine = withUnsafeBytes(of: &system.machine) { bytes in
            String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
        let info = ProcessInfo.processInfo
        let disk = freeBytes.map { "\($0 / 1_048_576) MiB" } ?? "unknown"
        let gpu = MTLCreateSystemDefaultDevice()?.name ?? "unavailable"
        return "\(machine), iOS \(UIDevice.current.systemVersion)\nCPU: \(info.activeProcessorCount)/\(info.processorCount) cores\nMetal: \(gpu)\nDisk available: \(disk)\nPhysical RAM: \(info.physicalMemory / 1_048_576) MiB"
    }
    static var resources: String {
        var value = "headroom=\(headroom / 1_048_576) MiB total=\(ProcessInfo.processInfo.physicalMemory / 1_048_576) MiB thermal=\(ProcessInfo.processInfo.thermalState.rawValue)"
        #if canImport(MLX)
        value += " mlxActive=\(MLX.Memory.activeMemory / 1_048_576) MiB mlxCache=\(MLX.Memory.cacheMemory / 1_048_576) MiB mlxPeak=\(MLX.Memory.peakMemory / 1_048_576) MiB"
        #endif
        return value
    }
    /// Counts every switch and removal of the model. An answer asked under an earlier count is stale
    /// and is dropped.
    private var epoch = 0
    #if canImport(MLXLLM)
    /// The loaded weights and the revision they are of: never used for another revision.
    private var loaded: (revision: String, container: ModelContainer)?
    #endif

    init(choice: Choice? = nil, defaults: UserDefaults = .standard, directory: URL? = nil,
         downloadSupported: @escaping @MainActor () -> Bool = { BacktapeModel.supported },
         downloadFiles: (@MainActor () async throws -> Void)? = nil,
         downloadFinished: @escaping @MainActor () -> Void = { LocalModels.downloadFinished() }) {
        self.defaults = defaults
        self.directory = directory ?? Self.base
        self.downloadSupported = downloadSupported
        self.downloadFiles = downloadFiles
        self.downloadFinished = downloadFinished
        let keptID = defaults.string(forKey: "history.summaryModel")
        self.choice = choice ?? Self.choices.first { $0.id == keptID } ?? Self.choices[0]
        if fileAudit.complete { state = .ready }
        // A download the app was closed in the middle of: its whole files are still there.
        kept = state == .ready ? self.choice.bytes : wholeBytes()
        memoryWarningObserver = BacktapeMemoryWarningObserver { [weak self] in
            Task { @MainActor in
                AppLog.shared.localEvent("iOS memory warning: cancel active inference and release after drain; \(Self.resources)")
                self?.pressureAt = Date()
                if let self { self.pressureGuard.recordPressure(profile: self.currentProfile) }
                self?.lastInferenceFailure = "iOS reported memory pressure. Inference stopped locally; try again after memory recovers."
                self?.release()
            }
        }
    }

    var ready: Bool { state == .ready }

    private static var base: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Poki/BacktapeModel", isDirectory: true)
    }

    private var folder: URL { directory.appendingPathComponent(String(choice.revision.prefix(12)), isDirectory: true) }

    var fileAudit: LocalModelFileAudit {
        let manager = FileManager.default
        return LocalModelFileAudit.inspect(files: choice.files, sizes: choice.sizes,
                                           markerPresent: manager.fileExists(atPath: folder.appendingPathComponent(".complete").path)) { name in
            (try? manager.attributesOfItem(atPath: folder.appendingPathComponent(name).path)[.size] as? NSNumber)?.int64Value
        }
    }

    // MARK: Download

    /// Starts the download, or goes on with one that stopped (Try Again and Resume Download are
    /// this same call: files that are whole are kept).
    func download() {
        guard downloadSupported(), job == nil, state != .ready else { return }
        let picked = choice, requested = epoch
        stopped = nil
        // No room for what is still to come: said at once, before anything is fetched.
        let needed = picked.bytes - wholeBytes() + 200_000_000
        if let free = Self.freeBytes, free < needed {
            kept = wholeBytes()
            stopped = .space
            state = .failed
            return
        }
        state = .downloading(min(0.999, Double(wholeBytes()) / Double(max(1, picked.bytes))))
        job = Task { [weak self] in
            guard let self, self.epoch == requested else { return }
            var stop: Stop?
            var cancelled = false
            do {
                try Task.checkCancellation()
                if let downloadFiles = self.downloadFiles { try await downloadFiles() }
                else { try await self.fetch() }
            } catch {
                cancelled = Task.isCancelled || error is CancellationError
                stop = Self.stop(for: error)
                if !cancelled {
                    AppLog.shared.add("history", "summary model download failed: \(error.localizedDescription)")
                }
            }
            // A removal or any switch invalidates the job, even when the same model is picked again.
            guard self.epoch == requested, self.choice == picked else { return }
            self.job = nil
            self.kept = stop == nil ? picked.bytes : self.wholeBytes()
            if stop == nil {
                self.state = .ready
                self.downloadFinished()
            } else if cancelled {
                // Stopped by the owner: not a failure, and the files so far wait for Resume Download.
                self.state = .missing
            } else {
                self.stopped = stop
                self.state = .failed
            }
        }
    }

    /// The whole files of the picked model on the phone, in bytes.
    private func wholeBytes() -> Int64 {
        return fileAudit.matchingBytes
    }

    private static var freeBytes: Int64? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        return (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
    }

    private static func stop(for error: Error) -> Stop {
        let cocoa = error as NSError
        if cocoa.domain == NSCocoaErrorDomain, cocoa.code == NSFileWriteOutOfSpaceError { return .space }
        if cocoa.domain == NSPOSIXErrorDomain, cocoa.code == Int(ENOSPC) { return .space }
        guard let url = error as? URLError else { return .other }
        switch url.code {
        case .badServerResponse, .cannotParseResponse, .fileDoesNotExist, .resourceUnavailable: return .server
        case .cannotWriteToFile, .cannotCreateFile, .cannotMoveFile: return .other
        default: return .connection
        }
    }

    func cancel() {
        job?.cancel()
    }

    private func dropJob() {
        job?.cancel()
        job = nil
    }

    func remove() {
        dropJob()
        // What is being written with the removed model is dropped, not returned.
        epoch += 1
        release()
        try? FileManager.default.removeItem(at: directory)
        state = .missing
        stopped = nil
        kept = 0
    }

    /// Files that are already whole are kept, so a broken download goes on where it stopped.
    private func fetch() async throws {
        try Task.checkCancellation()
        let manager = FileManager.default
        let picked = choice, folder = self.folder, total = picked.bytes, requested = epoch
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var kept = directory
        try? kept.setResourceValues(values)

        var done: Int64 = 0
        for (name, bytes) in zip(picked.files, picked.sizes) {
            try Task.checkCancellation()
            let file = (name: name, bytes: bytes)
            let target = folder.appendingPathComponent(file.name)
            let size = (try? manager.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value
            if size != file.bytes {
                try? manager.removeItem(at: target)
                let url = URL(string: "https://huggingface.co/\(picked.repo)/resolve/\(picked.revision)/\(file.name)")!
                let watch = BacktapeDownloadWatch()
                let before = done
                // The meter wakes from its sleep when it is cancelled and only runs again after the
                // download has gone on, sometimes past its end: it then writes nothing, or it would
                // put the bar back at 99 % over Ready, where it stayed until the app was opened again.
                let meter = Task { [weak self] in
                    while true {
                        do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
                        guard !Task.isCancelled, let self, self.epoch == requested, self.choice == picked,
                              case .downloading = self.state else { return }
                        let now = before + watch.received
                        self.state = .downloading(min(0.999, Double(now) / Double(total)))
                    }
                }
                defer { meter.cancel() }
                let (temporary, response) = try await URLSession.shared.download(from: url, delegate: watch)
                try Self.installDownload(temporary, at: target, bytes: file.bytes,
                                         status: (response as? HTTPURLResponse)?.statusCode,
                                         current: epoch == requested && choice == picked)
            }
            done += file.bytes
            guard epoch == requested, choice == picked else { throw CancellationError() }
            state = .downloading(min(0.999, Double(done) / Double(total)))
        }
        guard fileAudit.matchingFiles == picked.files.count else { throw URLError(.cannotParseResponse) }
        try Data().write(to: folder.appendingPathComponent(".complete"), options: .atomic)
    }

    /// Commits one completed transfer only while its model generation still owns it.
    static func installDownload(_ temporary: URL, at target: URL, bytes: Int64, status: Int?, current: Bool) throws {
        let manager = FileManager.default
        // URLSession's completed payload belongs to this operation until it has been moved.
        defer { try? manager.removeItem(at: temporary) }
        try Task.checkCancellation()
        guard current else { throw CancellationError() }
        guard status == 200 else { throw URLError(.badServerResponse) }
        let got = (try? manager.attributesOfItem(atPath: temporary.path)[.size] as? NSNumber)?.int64Value
        guard got == bytes else { throw URLError(.cannotParseResponse) }
        try manager.moveItem(at: temporary, to: target)
    }

    // MARK: Writing

    /// Bounded smoke test of real weights, then a native-tool candidate, without dispatching it.
    /// This is not a certification of phone control. Results are keyed to the revision in the trace.
    @MainActor
    func isolationReport(stage: LocalInferenceIsolationStage? = nil) async -> String {
        guard ready, Self.supported, fileAudit.complete else { return "Download a complete supported model first." }
        if let stage {
            let check = await LocalInferenceIsolation.runSingle(stage: stage, choice: choice, folder: folder) { check in
                AppLog.shared.localEvent("Isolation \(check.stage.rawValue): \(check.status.rawValue); \(check.detail)")
            }
            return LocalInferenceIsolation.reportText([check])
        }
        let results = await LocalInferenceIsolation.run(choice: choice, folder: folder) { check in
            AppLog.shared.localEvent("Isolation \(check.stage.rawValue): \(check.status.rawValue); \(check.detail)")
        }
        let text = LocalInferenceIsolation.reportText(results)
        AppLog.shared.localEvent("Isolation finished: \(results.filter { $0.status == .passed }.count)/\(results.count) stages passed")
        return text
    }

    func validateLocalModel(repetitions: Int = 1) async -> String {
        guard ready, Self.supported, fileAudit.complete else { return "Download a complete supported model first." }
        let picked = choice
        let start = Date()
        let fixtures = [("1 + 1", "2"), ("2 + 3", "5"), ("7 - 3", "4"), ("3 × 2", "6"), ("8 ÷ 2", "4")]
        let count = min(max(1, repetitions), fixtures.count)
        var report = LocalModelValidationRecord(model: picked.id, revision: picked.revision,
            build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown",
            date: start, requestedChecks: count)
        defer {
            report.elapsedSeconds = Date().timeIntervalSince(start)
            AppLog.shared.saveValidation(report)
        }
        AppLog.shared.localEvent("Validation started: \(picked.id) revision=\(picked.revision) checks=\(count)")
        for (prompt, expected) in fixtures.prefix(count) {
            guard !Task.isCancelled, picked == choice else {
                report.outcome = "cancelled"; return "Validation stopped."
            }
            let answer = await respond(to: "What is \(prompt)? Reply with only the number.", instructions: "Answer with a single number.", maxTokens: 32, temperature: 0, trace: true)
            guard !Task.isCancelled, picked == choice else { report.outcome = "cancelled"; return "Validation stopped." }
            guard answer?.trimmingCharacters(in: .whitespacesAndNewlines) == expected else {
                report.outcome = "plain_chat_failed"
                let reason = lastInferenceFailure ?? "Math response did not match the expected number."
                AppLog.shared.localEvent("Validation: plain chat failed at check \(report.passedChecks + 1)")
                return "Plain chat failed after \(report.passedChecks)/\(count) passes: \(reason)"
            }
            report.passedChecks += 1
            AppLog.shared.localEvent("Validation: plain chat \(report.passedChecks)/\(count) passed")
        }
        let properties: [String: any Sendable] = ["name": ["type": "string"]]
        let parameters: [String: any Sendable] = ["type": "object", "properties": properties, "required": ["name"], "additionalProperties": false]
        let function: [String: any Sendable] = ["name": "find_app", "description": "Find an app by name", "parameters": parameters]
        let schema: [[String: any Sendable]] = [["type": "function", "function": function]]
        let call = await respond(to: "Find the Calculator app using find_app.", instructions: "Call find_app with name Calculator. Return only the tool call, or JSON {\"tool\":\"find_app\",\"arguments\":{\"name\":\"Calculator\"}}.", maxTokens: 128, temperature: 0, trace: true, nativeTools: schema)
        guard !Task.isCancelled, picked == choice else { report.outcome = "cancelled"; return "Validation stopped." }
        guard let call, LocalMLXChatTransport.exactToolCandidate(call, name: "find_app", arguments: ["name": "Calculator"]) else {
            report.toolCheck = "failed"; report.outcome = "tool_format_failed"
            AppLog.shared.localEvent("Validation: structured call failed; no action dispatched")
            return "Chat passed \(count)/\(count); exact tool-call format failed. No action dispatched."
        }
        report.toolCheck = "passed"; report.outcome = "passed"
        AppLog.shared.localEvent("Validation: chat and structured call passed; no action dispatched")
        return "Chat \(count)/\(count) and tool-call format passed. No phone action executed."
    }


    /// Current context capacity decision for this model and device. Automatic is the default.
    func currentContextPlan(requiredInputTokens: Int = 0) -> LocalCapacityDecision {
        LocalContextPlanner.plan(
            setting: LocalContextSetting.load(from: defaults),
            modelMaxTokens: LocalContextPlanner.defaultModelMaxTokens,
            backendMaxTokens: LocalContextPlanner.defaultBackendMaxTokens,
            headroomBytes: Self.headroom,
            weightBytes: choice.bytes,
            alreadyLoaded: loaded?.revision == choice.revision,
            requiredInputTokens: requiredInputTokens,
            hardwareKey: "ios-\(choice.id)-mlx",
            defaults: defaults)
    }

    /// Real tokenizer count for the local agent prompt when MLX is linked. Uses the real chat
    /// template; falls back to a byte/4 estimate only when the tokenizer cannot be loaded.
    func countTemplatedTokens(instructions: String, prompt: String) async -> Int {
        #if canImport(MLXLLM)
        do {
            let tokenizer = try await Tokenizers.AutoTokenizer.from(modelFolder: directory)
            let tokens = try tokenizer.applyChatTemplate(
                messages: [["role": "system", "content": instructions], ["role": "user", "content": prompt]],
                tools: nil,
                additionalContext: ["enable_thinking": false])
            return tokens.count
        } catch {
            return max(1, (instructions.utf8.count + prompt.utf8.count) / 4)
        }
        #else
        return max(1, (instructions.utf8.count + prompt.utf8.count) / 4)
        #endif
    }

    /// Frees the weights. They load again with the next note.
    func release() {
        activeRun?.cancel()
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
        #if canImport(MLXLLM)
        loaded = nil
        #endif
        #if canImport(MLX)
        MLX.Memory.clearCache()
        #endif
    }

    /// Optional launch warmup (flag `poki.local.latency.warmupAtLaunch`, default off): one tiny
    /// request so the first real ask reuses loaded weights. No effect when the flag is off.
    func warmUpAtLaunchIfEnabled() {
        guard LocalWarmup.shouldRun(flag: LocalLatencyFlags.warmupAtLaunchEnabled(in: defaults),
                                    ready: ready, busy: activeRun != nil) else { return }
        AppLog.shared.localEvent("MLX warmup: scheduled at launch; \(LocalWarmup.description)")
        Task { @MainActor [weak self] in
            guard let self, self.ready, self.activeRun == nil else { return }
            _ = await self.respond(to: LocalWarmup.prompt, instructions: LocalWarmup.instructions,
                                   maxTokens: LocalWarmup.maxTokens, temperature: 0, trace: false)
            AppLog.shared.localEvent("MLX warmup: finished; \(Self.resources)")
        }
    }

    private var idleUnloadTask: Task<Void, Never>?

    /// Schedules unloading the resident model after the idle timeout. Memory pressure and warnings
    /// unload immediately through their existing paths; this covers the quiet case.
    private func scheduleResidentIdleUnload() {
        idleUnloadTask?.cancel()
        let seconds = LocalResidencyPolicy.idleTimeoutSeconds
        idleUnloadTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            guard let self, self.activeRun == nil, LocalLatencyFlags.keepResidentEnabled(in: self.defaults) else { return }
            let decision = LocalResidencyPolicy.decision(
                idleSeconds: seconds, headroomBytes: Int64(Self.headroom),
                modelChanged: false, pressure: false, memoryWarning: false)
            if case .unload(let reason) = decision {
                #if canImport(MLXLLM)
                self.loaded = nil
                #endif
                #if canImport(MLX)
                MLX.Memory.clearCache()
                #endif
                AppLog.shared.localEvent("MLX residency: unloaded model (\(reason.rawValue))")
            }
        }
    }

    /// One answer at a time: the phone has room for one run of the model. The answer belongs to the
    /// model that was picked when it was asked: after a switch or a removal it is dropped. When the
    /// caller stops waiting (a decision's deadline cancels its task), the run is stopped too, so the
    /// next one does not wait behind an answer nobody reads.
    func respond(to text: String, instructions: String, maxTokens: Int = 240, temperature: Float = 0.3, trace: Bool = false, nativeTools: [[String: any Sendable]]? = nil, onText: (@MainActor @Sendable (String) -> Void)? = nil) async -> String? {
        if trace { AppLog.shared.trace("MLX: waiting for model queue") }
        let previous = last
        let asked = epoch
        let task = Task<String?, Never> { [weak self] in
            _ = await previous?.value
            guard !Task.isCancelled, let self, self.epoch == asked else { return nil }
            if trace { AppLog.shared.trace("MLX: queue acquired") }
            let active = Task { @MainActor in
                await self.run(text, instructions: instructions, maxTokens: maxTokens, temperature: temperature, trace: trace, nativeTools: nativeTools, onText: onText)
            }
            self.activeRun = active
            let answer = await withTaskCancellationHandler { await active.value } onCancel: { active.cancel() }
            self.activeRun = nil
            guard !Task.isCancelled, self.epoch == asked else { return nil }
            return answer
        }
        last = task
        return await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    private func run(_ text: String, instructions: String, maxTokens: Int, temperature: Float, trace: Bool, nativeTools: [[String: any Sendable]]?, onText: (@MainActor @Sendable (String) -> Void)?) async -> String? {
        #if canImport(MLXLLM)
        lastInferenceFailure = nil
        guard ready, Self.supported else {
            if trace { AppLog.shared.trace("MLX: weights unavailable or hardware unsupported") }
            return nil
        }
        guard !Task.isCancelled else { return nil }
        let revision = choice.revision, asked = epoch
        let runID = AppLog.shared.inferenceStarted(model: choice.id, revision: revision,
                                                   route: nativeTools == nil ? "text" : "agent",
                                                   headroom: Self.headroom, thermal: ProcessInfo.processInfo.thermalState.rawValue)
        var outcome: LocalInferenceRecord.Outcome = .failed
        var failureCode: String? = "unknown"
        defer {
            AppLog.shared.inferenceUpdate(runID, headroom: Self.headroom,
                                          thermal: ProcessInfo.processInfo.thermalState.rawValue,
                                          peakMLXBytes: Self.peakMLXBytes)
            AppLog.shared.inferenceEnded(runID, outcome: outcome, code: failureCode)
        }
        guard fileAudit.complete else {
            lastInferenceFailure = "Downloaded model files are missing or incomplete. Re-download locally."
            outcome = .refused; failureCode = "incomplete_model"
            release(); state = .missing; kept = wholeBytes()
            return nil
        }
        if let pressureAt, Date().timeIntervalSince(pressureAt) < 15 {
            lastInferenceFailure = "Memory pressure is still recent. Wait a few seconds and retry locally."
            outcome = .refused; failureCode = "pressure_cooldown"
            return nil
        }
        guard ProcessInfo.processInfo.thermalState != .critical,
              let profile = LocalInferencePolicy.recommendedProfile(headroom: Self.headroom, weightBytes: choice.bytes, alreadyLoaded: loaded?.revision == revision) else {
            lastInferenceFailure = "Not enough safe memory headroom, or the phone is too hot. No cloud fallback."
            AppLog.shared.localEvent("MLX: preflight refused; \(Self.resources)")
            outcome = .refused; failureCode = ProcessInfo.processInfo.thermalState == .critical ? "thermal_preflight" : "memory_or_thermal_preflight"
            release()
            return nil
        }
        if let refusal = pressureGuard.refusal(profile: profile) {
            lastInferenceFailure = refusal
            outcome = .refused; failureCode = "pressure_guard"
            AppLog.shared.localEvent("MLX: context profile \(profile.rawValue) refused after earlier pressure; \(Self.resources)")
            return nil
        }
        currentProfile = profile
        let contextPlan = LocalContextPlanner.inputLimitForRun(profile: profile, defaults: defaults, modelID: choice.id, headroomBytes: Self.headroom, weightBytes: choice.bytes, alreadyLoaded: loaded?.revision == revision)
        let inputTokenLimit = contextPlan.limits.maxInputTokens
        AppLog.shared.inferenceUpdate(runID, contextProfile: profile.rawValue)
        AppLog.shared.localEvent("MLX: preflight passed; profile=\(profile.rawValue); \(contextPlan.diagnostic); \(Self.resources)")
        // Release between runs: the next run only starts after this one drains. With the
        // keep-resident flag on, reuse the loaded weights until idle timeout, pressure or a model change.
        #if canImport(MLX)
        let oldCacheLimit = MLX.Memory.cacheLimit
        MLX.Memory.cacheLimit = 64 * 1_048_576
        MLX.Memory.clearCache()
        MLX.Memory.peakMemory = 0
        #endif
        let keepResident = LocalLatencyFlags.keepResidentEnabled(in: defaults)
        defer {
            #if canImport(MLX)
            MLX.Memory.cacheLimit = oldCacheLimit
            if keepResident {
                let recent = pressureAt.map { Date().timeIntervalSince($0) < LocalResidencyPolicy.memoryWarningCooldownSeconds } ?? false
                let decision = LocalResidencyPolicy.decision(
                    idleSeconds: 0, headroomBytes: Int64(Self.headroom),
                    modelChanged: loaded?.revision != revision,
                    pressure: recent, memoryWarning: recent)
                switch decision {
                case .unload(let reason):
                    loaded = nil
                    MLX.Memory.clearCache()
                    AppLog.shared.localEvent("MLX residency: unloaded model (\(reason.rawValue))")
                case .keep:
                    AppLog.shared.localEvent("MLX residency: kept model loaded; \(LocalResidencyPolicy.description)")
                    scheduleResidentIdleUnload()
                }
            } else {
                loaded = nil
                MLX.Memory.clearCache()
            }
            #endif
        }
        let started = Date()
        // First-token timing breakdown (turn 11), off unless the flag is on. Same work, extra marks.
        let timeline: LocalInferenceTimelineRecorder? = LocalInferenceTimelineRecorder.flagEnabled() ? LocalInferenceTimelineRecorder(cold: loaded?.revision != revision) : nil
        timeline?.mark(.modelLoadStart)
        #if canImport(MLX)
        timeline?.mark(.backendInitStart)
        MLX.Memory.clearCache()
        timeline?.mark(.backendInitEnd)
        #endif
        defer {
            guard let timeline else { return }
            timeline.mark(.generationEnd)
            let summary = timeline.summary()
            LocalRequestDiagnosticsStore.shared.recordTimeline(summary)
            AppLog.shared.localEvent("MLX timeline: \(summary.line)")
        }
        let monitor = Task { @MainActor in
            var samples = 0
            var minimum = Self.headroom
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(1)) } catch { return }
                guard !Task.isCancelled else { return }
                let available = Self.headroom
                minimum = min(minimum, available)
                samples += 1
                if samples.isMultiple(of: 5) {
                    AppLog.shared.inferenceUpdate(runID, headroom: minimum,
                                                  thermal: ProcessInfo.processInfo.thermalState.rawValue,
                                                  peakMLXBytes: Self.peakMLXBytes)
                    AppLog.shared.localEvent("MLX: elapsed=\(Int(Date().timeIntervalSince(started)))s minHeadroom=\(minimum / 1_048_576) MiB; \(Self.resources)")
                }
                if available < LocalInferencePolicy.minimumHeadroom || ProcessInfo.processInfo.thermalState == .critical {
                    AppLog.shared.inferenceUpdate(runID, headroom: available,
                                                  thermal: ProcessInfo.processInfo.thermalState.rawValue,
                                                  peakMLXBytes: Self.peakMLXBytes)
                    self.lastInferenceFailure = "Inference stopped before exhausting memory or overheating. Try a shorter prompt."
                    self.pressureAt = Date()
                    self.pressureGuard.recordPressure(profile: profile)
                    AppLog.shared.inferenceUpdate(runID, recoverySteps: ["stop_scheduling", "cancel_generation", "drain_session", "clear_cache", "unload_model", "record_diagnostic"])
                    AppLog.shared.localEvent("MLX: safety cancellation; \(Self.resources)")
                    self.activeRun?.cancel()
                    return
                }
            }
        }
        defer { monitor.cancel() }
        do {
            let model: ModelContainer
            if let loaded, loaded.revision == revision {
                model = loaded.container
                if trace { AppLog.shared.trace("MLX: using loaded weights") }
            } else {
                loaded = nil
                AppLog.shared.inferenceUpdate(runID, stage: .loading)
                AppLog.shared.localEvent("MLX: loading weights; \(Self.resources)")
                timeline?.mark(.weightLoadStart)
                model = try await LLMModelFactory.shared.loadContainer(from: folder, using: BacktapeTokenizerLoader(inputTokenLimit: inputTokenLimit, timeline: timeline, identity: "\(choice.id)@\(revision)"))
                timeline?.mark(.weightLoadEnd)
                if LocalLatencyFlags.warmupAtLaunchEnabled(in: defaults) {
                    timeline?.mark(.warmupStart)
                    await warmUp(container: model)
                    timeline?.mark(.warmupEnd)
                }
                // Switched or removed while it loaded: these weights are not the picked model's.
                try Task.checkCancellation()
                guard epoch == asked, choice.revision == revision, ready else {
                    outcome = .cancelled; failureCode = "model_changed"; return nil
                }
                loaded = (revision, model)
                AppLog.shared.localEvent("MLX: weights loaded; \(Self.resources)")
            }
            timeline?.mark(.modelLoadEnd)
            AppLog.shared.inferenceUpdate(runID, stage: .weightsLoaded, headroom: Self.headroom,
                                          thermal: ProcessInfo.processInfo.thermalState.rawValue, peakMLXBytes: Self.peakMLXBytes)
            guard Self.headroom >= LocalInferencePolicy.minimumHeadroom else {
                lastInferenceFailure = "Memory headroom fell below the safety reserve after loading."
                AppLog.shared.localEvent("MLX: post-load refusal; \(Self.resources)")
                outcome = .refused; failureCode = "post_load_headroom"; return nil
            }
            // The words come as they are written, so a cancelled run ends at the next one: ending the
            // stream stops the model.
            AppLog.shared.inferenceUpdate(runID, stage: .preparingTemplate)
            AppLog.shared.localEvent("MLX: generation started; \(Self.resources)")
            let generation = Task.detached(priority: .utility) { () throws -> String in
                timeline?.mark(.templateRenderStart)
                let session = ChatSession(
                    model,
                    instructions: instructions,
                    generateParameters: GenerateParameters(maxTokens: min(maxTokens, LocalInferencePolicy.maximumOutputTokens), temperature: temperature, prefill: .init(stepSize: 128)),
                    additionalContext: ["enable_thinking": false],
                    tools: nativeTools
                )
                var words = ""
                var first = true
                var lastUpdate = Date.distantPast
                let generationStart = Date()
                var calls: [String] = []
                var rejected = false
                do {
                    try Task.checkCancellation()
                    timeline?.mark(.prefillStart)
                    for try await item in session.streamDetails(to: text) {
                        try Task.checkCancellation()
                        if first, item.chunk != nil || item.toolCall != nil || item.rejectedToolCall != nil {
                            first = false
                            let elapsed = Date().timeIntervalSince(generationStart)
                            timeline?.mark(.firstToken)
                            await MainActor.run {
                                AppLog.shared.inferenceUpdate(runID, stage: .firstOutput, firstOutputSeconds: elapsed)
                                AppLog.shared.localEvent("MLX: first output, elapsed=\(elapsed)s")
                            }
                        }
                        switch item {
                        case .chunk(let piece):
                            words += piece
                            if nativeTools == nil, let onText, Date().timeIntervalSince(lastUpdate) >= 0.25 {
                                lastUpdate = Date()
                                await onText(LocalInferencePolicy.visibleReply(words))
                            }
                        case .toolCall(let call):
                            calls.append(String(decoding: try JSONEncoder().encode(call.function), as: UTF8.self))
                            if trace { await MainActor.run { AppLog.shared.trace("MLX: native tool-call event received") } }
                        case .rejectedToolCall:
                            rejected = true
                            if trace { await MainActor.run { AppLog.shared.trace("MLX: rejected native tool-call event") } }
                        case .info(let info):
                            timeline?.notePrefill(seconds: info.promptTime)
                            await MainActor.run {
                                AppLog.shared.inferenceUpdate(runID, stage: .decoding,
                                    promptTokens: info.totalPromptTokenCount, generatedTokens: info.generationTokenCount,
                                    prefillSeconds: info.promptTime, decodeSeconds: info.generateTime,
                                    tokensPerSecond: info.tokensPerSecond)
                                AppLog.shared.localEvent("MLX: promptTokens=\(info.totalPromptTokenCount) generatedTokens=\(info.generationTokenCount) prefillSeconds=\(info.promptTime) generationSeconds=\(info.generateTime) tokensPerSecond=\(info.tokensPerSecond) stop=\(info.stopReason)")
                            }
                        }
                    }
                    try Task.checkCancellation()
                } catch {
                    // The API's stream termination cancels its producer asynchronously. Wait for
                    // the pinned MLX session's exclusive cache lock before admitting another run.
                    await MainActor.run { AppLog.shared.localEvent("MLX: draining failed or cancelled generation") }
                    await session.synchronize()
                    await session.clear()
                    throw error
                }
                await MainActor.run {
                    AppLog.shared.inferenceUpdate(runID, stage: .draining, headroom: Self.headroom,
                        thermal: ProcessInfo.processInfo.thermalState.rawValue, peakMLXBytes: Self.peakMLXBytes)
                }
                await session.synchronize()
                await session.clear()
                try Task.checkCancellation()
                if nativeTools != nil {
                    return LocalMLXChatTransport.combineNativeOutput(text: words, calls: calls, rejected: rejected)
                }
                // A plain conversation has no executor, even if the model emits a tool-shaped event.
                guard calls.isEmpty, !rejected else { return "" }
                return words
            }
            let answer = try await withTaskCancellationHandler { try await generation.value } onCancel: { generation.cancel() }
            AppLog.shared.localEvent("MLX: generation ended, \(answer.utf8.count) output bytes; \(Self.resources)")
            // The native path already stripped only a leading, complete thinking block.
            let visible = nativeTools != nil ? answer : LocalInferencePolicy.visibleReply(answer)
            outcome = visible.isEmpty ? .emptyOutput : .succeeded
            failureCode = visible.isEmpty ? "empty_visible_output" : nil
            return visible
        } catch is CancellationError {
            outcome = .cancelled; failureCode = lastInferenceFailure == nil ? "caller_cancelled" : "resource_cancelled"
            AppLog.shared.localEvent("MLX: generation cancelled; \(Self.resources)")
            return nil
        } catch {
            failureCode = error is LocalInputLimit ? "input_token_limit" : "inference_error"
            lastInferenceFailure = error is LocalInputLimit ? "Local token budget exceeded. Start a smaller task or new chat." : "Local inference failed (\(String(reflecting: type(of: error))))."
            AppLog.shared.localEvent("MLX: inference error (\(String(reflecting: type(of: error)))); \(Self.resources)")
            AppLog.shared.add("history", "summary model failed: \(String(reflecting: type(of: error)))")
            return nil
        }
        #else
        return nil
        #endif
    }
}

#if canImport(MLXLLM)
private extension BacktapeModel {
    /// One tiny request after a cold load, only when the warmup flag is on. It runs inside the
    /// existing loaded container and is timed with warmupStart/warmupEnd.
    func warmUp(container: ModelContainer) async {
        do {
            let session = ChatSession(
                container,
                instructions: LocalWarmup.instructions,
                generateParameters: GenerateParameters(maxTokens: LocalWarmup.maxTokens, temperature: 0,
                                                       prefill: .init(stepSize: 128)),
                additionalContext: ["enable_thinking": false],
                tools: nil
            )
            for try await _ in session.streamDetails(to: LocalWarmup.prompt) {}
            await session.synchronize()
            await session.clear()
        } catch {
            AppLog.shared.localEvent("MLX warmup: failed (\(String(reflecting: type(of: error))))")
        }
    }
}
#endif

/// Owns the memory-warning subscription for the model's lifetime.
private final class BacktapeMemoryWarningObserver {
    private let token: NSObjectProtocol
    init(notify: @escaping @Sendable () -> Void) {
        token = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main
        ) { _ in notify() }
    }
    deinit { NotificationCenter.default.removeObserver(token) }
}

/// Counts the bytes of the download in flight. The session hands over the task as it starts, and
/// the task itself knows how much has arrived.
final class BacktapeDownloadWatch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionTask?

    var received: Int64 {
        lock.lock()
        defer { lock.unlock() }
        return task?.countOfBytesReceived ?? 0
    }

    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        lock.lock()
        self.task = task
        lock.unlock()
    }
}

#if canImport(MLXLLM)
/// swift-transformers' tokenizer behind MLX's protocol, written out by hand so the build needs no
/// macro plugin (it is what MLXHuggingFace's #huggingFaceTokenizerLoader expands to).
struct BacktapeTokenizerLoader: MLXLMCommon.TokenizerLoader {
    var inputTokenLimit: Int = LocalInferencePolicy.maximumInputTokens
    var timeline: LocalInferenceTimelineRecorder? = nil
    var identity: String = "local"
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        timeline?.mark(.tokenizerLoadStart)
        let loaded = try await Tokenizers.AutoTokenizer.from(modelFolder: directory)
        timeline?.mark(.tokenizerLoadEnd)
        return BacktapeTokenizer(loaded, inputTokenLimit: inputTokenLimit, identity: identity)
    }
}

struct LocalInputLimit: Error {}

struct BacktapeTokenizer: MLXLMCommon.Tokenizer, @unchecked Sendable {
    private let upstream: any Tokenizers.Tokenizer
    private let inputTokenLimit: Int
    private let identity: String

    init(_ upstream: any Tokenizers.Tokenizer, inputTokenLimit: Int = LocalInferencePolicy.maximumInputTokens, identity: String = "local") {
        self.upstream = upstream
        self.inputTokenLimit = inputTokenLimit
        self.identity = identity
    }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? {
        upstream.convertTokenToId(token)
    }

    func convertIdToToken(_ id: Int) -> String? {
        upstream.convertIdToToken(id)
    }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            // Rendered-template cache and KV prefix decision are behind flags that default off.
            let templateKey = LocalTemplateCache.key(identity: identity, messages: messages, tools: tools, additionalContext: additionalContext)
            let tokens: [Int]
            if LocalLatencyFlags.templateCacheEnabled(), let cached = LocalTemplateCache.shared.value(for: templateKey) {
                tokens = cached
            } else {
                tokens = try upstream.applyChatTemplate(messages: messages, tools: tools, additionalContext: additionalContext)
                if LocalLatencyFlags.templateCacheEnabled() {
                    LocalTemplateCache.shared.store(tokens, for: templateKey)
                }
            }
            if LocalLatencyFlags.kvReuseEnabled() {
                let key = LocalKVPrefixCache.key(modelID: identity, revision: "loaded", templateHash: "chat-template", toolsSignature: (tools?.isEmpty == false) ? "tools" : "none", conversationID: "default")
                let decision = LocalKVReuseTracker.shared.decide(key: key, promptTokens: tokens)
                switch decision {
                case .reuse(let count):
                    Task { @MainActor in AppLog.shared.localEvent("MLX KV: prefix match, reuse decision cachedTokens=\(count)") }
                case .fullPrefill(let reason):
                    Task { @MainActor in AppLog.shared.localEvent("MLX KV: full prefill decision reason=\(reason)") }
                }
                // Single-entry prefix metadata for the next turn with the same key.
                LocalKVReuseTracker.shared.remember(key: key, tokens: tokens)
            }
            let count = tokens.count
            Task { @MainActor in AppLog.shared.localEvent("MLX: templated input=\(count) tokens (limit \(inputTokenLimit))") }
            guard count <= inputTokenLimit else { throw LocalInputLimit() }
            return tokens
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}
#endif
