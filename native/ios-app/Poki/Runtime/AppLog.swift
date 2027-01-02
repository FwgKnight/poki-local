import Foundation
import PokiCore
import UIKit

/// What Poki did and why, for the Debug tab's Copy log: runner starts, stops and restarts (with the
/// reason), agent steps, approvals, relay and Live Activity changes. Kept in memory (the last 600
/// lines) and in a file in Caches so a log survives Poki being closed. Never holds typed text or
/// keys: each line passes through PokiCore's `StepLabels.withoutTypedText` before it is kept.
@MainActor
@Observable
final class AppLog {
    static let shared = AppLog()

    private(set) var lines: [String] = []
    private let limit = 600
    private let localDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Poki/LocalDiagnostics", isDirectory: true)
    private var traceFile: URL { localDirectory.appendingPathComponent("trace.txt") }
    private var checkpoint: URL { localDirectory.appendingPathComponent("inference-active.txt") }
    private(set) var durableTrace: [String] = []
    private let snapshots = AppLogSnapshots()
    private let file: URL? = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("poki-log.txt")
    private let stamp: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm:ss.SSS"
        return f
    }()

    private init() {
        if let file, let text = try? String(contentsOf: file, encoding: .utf8) {
            lines = Array(text.split(separator: "\n").map(String.init).suffix(limit))
        }
        try? FileManager.default.createDirectory(at: localDirectory, withIntermediateDirectories: true)
        if let text = try? String(contentsOf: traceFile, encoding: .utf8) {
            durableTrace = Array(text.split(separator: "\n").map(String.init).suffix(limit))
        }
        if let previous = try? String(contentsOf: checkpoint, encoding: .utf8) {
            localEvent("Previous inference interrupted: \(previous). Exit reason unknown (check iOS Analytics Data for JetsamEvent).")
            try? FileManager.default.removeItem(at: checkpoint)
        }
        var excluded = localDirectory
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? excluded.setResourceValues(values)
        add("app", "Poki started (\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?") build \(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "?"))")
        trace("Poki process started; earlier incomplete work may have been interrupted")
    }

    func add(_ area: String, _ message: String) {
        let line = "\(stamp.string(from: Date())) [\(area)] \(StepLabels.withoutTypedText(message))"
        lines.append(line)
        if lines.count > limit { lines.removeFirst(lines.count - limit) }
        save()
    }

    // Opt-in diagnostic events contain only structured metadata supplied by callers.
    static let tracePreference = "pokiLocal.debugTrace"
    var traceEnabled: Bool { UserDefaults.standard.bool(forKey: Self.tracePreference) }

    func trace(_ message: String) {
        guard traceEnabled else { return }
        localEvent(message)
    }

    /// Metadata only. Atomic bounded writes preserve the last completed event across a kill.
    func localEvent(_ message: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) [chat-trace] \(StepLabels.withoutTypedText(message))"
        durableTrace.append(line)
        if durableTrace.count > limit { durableTrace.removeFirst(durableTrace.count - limit) }
        try? durableTrace.joined(separator: "\n").write(to: traceFile, atomically: true, encoding: .utf8)
    }

    func inferenceStarted(model: String) {
        let marker = "model=\(model) started=\(ISO8601DateFormatter().string(from: Date()))"
        try? marker.write(to: checkpoint, atomically: true, encoding: .utf8)
        localEvent(marker)
    }

    func inferenceEnded() { try? FileManager.default.removeItem(at: checkpoint) }

    var traceLines: [String] {
        durableTrace
    }

    func clearTrace() {
        durableTrace.removeAll()
        try? FileManager.default.removeItem(at: traceFile)
        lines.removeAll { $0.contains(" [chat-trace] ") }
        save()
    }

    func clear() {
        lines = []
        save()
    }

    /// The whole log as text, with a header that says which phone and system it came from.
    var text: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let header = [
            "Poki log, \(ISO8601DateFormatter().string(from: Date()))",
            "Poki \(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?")), \(UIDevice.current.model), iOS \(UIDevice.current.systemVersion)",
            "Relay \(RelayAddress.saved?.origin.host() ?? "not set")",
        ].joined(separator: "\n")
        return ([header] + lines).joined(separator: "\n")
    }

    private var pending = false
    private func save() {
        guard !pending else { return }
        pending = true
        // Written at most once a second, off the main thread.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self else { return }
            self.pending = false
            let text = self.lines.joined(separator: "\n")
            guard let file = self.file else { return }
            self.snapshots.save(text, to: file)
        }
    }
}
