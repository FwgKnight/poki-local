import Foundation

// MARK: Profiles and workloads

enum LocalBenchmarkProfile: String, Codable, CaseIterable, Sendable {
    case quick
    case standard
    case extended
    case coding
    case reasoning
    case toolCalling = "tool_calling"
    case sustained

    /// Deterministic workload definition. Two records are comparable only when this digest matches.
    var workload: BenchmarkWorkload {
        switch self {
        case .quick: BenchmarkWorkload(profile: .quick, prompt: "What is 2 + 3? Reply with only the number.", promptCount: 1, maxTokens: 8)
        case .standard: BenchmarkWorkload(profile: .standard, prompt: "Explain in one sentence why the sky is blue.", promptCount: 3, maxTokens: 64)
        case .extended: BenchmarkWorkload(profile: .extended, prompt: "List five uses of a local phone model and explain one.", promptCount: 5, maxTokens: 128)
        case .coding: BenchmarkWorkload(profile: .coding, prompt: "Write a Swift function that reverses a string.", promptCount: 3, maxTokens: 128)
        case .reasoning: BenchmarkWorkload(profile: .reasoning, prompt: "A shop sells 3 boxes of 4 pens, then 7 pens. How many pens in total?", promptCount: 3, maxTokens: 128)
        case .toolCalling: BenchmarkWorkload(profile: .toolCalling, prompt: "Choose the correct tool to open Calculator and give its JSON arguments.", promptCount: 3, maxTokens: 64)
        case .sustained: BenchmarkWorkload(profile: .sustained, prompt: "Summarize this short note in one sentence: The phone stays offline today.", promptCount: 10, maxTokens: 32)
        }
    }
}

struct BenchmarkWorkload: Codable, Equatable, Sendable {
    let profile: LocalBenchmarkProfile
    let prompt: String
    let promptCount: Int
    let maxTokens: Int

    /// Stable digest of the workload inputs. Simple FNV-1a over a canonical string, enough for a
    /// pure comparison guard and deterministic across platforms.
    var digest: String {
        let canonical = "\(profile.rawValue)|\(promptCount)|\(maxTokens)|\(prompt)"
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in canonical.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}

// MARK: Backend boundary and measurements

/// One request's measurements from a backend. All values are measurements, not estimates.
struct BenchmarkSample: Equatable, Sendable {
    let loadTimeSeconds: Double
    let promptTokens: Int
    let prefillSeconds: Double
    let firstTokenSeconds: Double
    let generatedTokens: Int
    let generationSeconds: Double
    let peakMemoryBytes: Int64
    let headroomBytes: Int64
    let failed: Bool
}

protocol LocalBenchmarkBackend: AnyObject {
    var name: String { get }
    func load(modelID: String, revision: String) throws -> Double
    func run(workload: BenchmarkWorkload, iteration: Int) throws -> BenchmarkSample
    func unload()
}

/// Fake backend with fixed timings for tests. Same numbers every time.
final class FixedBenchmarkBackend: LocalBenchmarkBackend {
    let name: String
    private let loadSeconds: Double
    private let sample: BenchmarkSample
    private let failIterations: Set<Int>
    private(set) var loadCalls = 0
    private(set) var runCalls = 0
    private(set) var unloadCalls = 0

    init(name: String = "fixed-backend", loadSeconds: Double = 1.5, sample: BenchmarkSample, failIterations: Set<Int> = []) {
        self.name = name
        self.loadSeconds = loadSeconds
        self.sample = sample
        self.failIterations = failIterations
    }

    func load(modelID: String, revision: String) throws -> Double {
        loadCalls += 1
        return loadSeconds
    }

    func run(workload: BenchmarkWorkload, iteration: Int) throws -> BenchmarkSample {
        runCalls += 1
        var value = sample
        if failIterations.contains(iteration) {
            value = BenchmarkSample(loadTimeSeconds: 0, promptTokens: 0, prefillSeconds: 0,
                                    firstTokenSeconds: 0, generatedTokens: 0, generationSeconds: 0,
                                    peakMemoryBytes: sample.peakMemoryBytes, headroomBytes: sample.headroomBytes,
                                    failed: true)
        }
        return value
    }

    func unload() { unloadCalls += 1 }
}

// MARK: Strict measurement records

enum BenchmarkRecordError: Error, Equatable {
    case nonPositive(String)
    case negative(String)
    case missingLoadTime
    case unsupportedSchemaVersion(Int)
    case incompatibleWorkload(expected: String, got: String)
}

struct BenchmarkRecord: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    let id: String
    let capturedAt: String
    let modelID: String
    let revision: String
    let backend: String
    let profile: LocalBenchmarkProfile
    let workloadDigest: String
    let requests: Int
    let failures: Int
    let loadTimeSeconds: Double?
    let prefillTokensPerSecond: Double?
    let timeToFirstTokenSeconds: Double?
    let generationTokensPerSecond: Double?
    let generatedTokens: Int
    let peakMemoryBytes: Int64
    let headroomBytes: Int64
    let failureRate: Double
    let outcome: String
    let appVersion: String
    let deviceClass: String

    /// Rejects fabricated or impossible values: negative times, non-finite numbers, bad counts.
    func validate() throws {
        if schemaVersion != Self.currentSchemaVersion {
            throw BenchmarkRecordError.unsupportedSchemaVersion(schemaVersion)
        }
        func check(_ value: Double?, _ key: String) throws {
            guard let value else { return }
            if !value.isFinite || value < 0 { throw BenchmarkRecordError.negative(key) }
        }
        try check(loadTimeSeconds, "loadTimeSeconds")
        try check(prefillTokensPerSecond, "prefillTokensPerSecond")
        try check(timeToFirstTokenSeconds, "timeToFirstTokenSeconds")
        try check(generationTokensPerSecond, "generationTokensPerSecond")
        if requests < 1 { throw BenchmarkRecordError.nonPositive("requests") }
        if failures < 0 || failures > requests { throw BenchmarkRecordError.negative("failures") }
        if generatedTokens < 0 { throw BenchmarkRecordError.negative("generatedTokens") }
        if peakMemoryBytes < 0 || headroomBytes < 0 { throw BenchmarkRecordError.negative("memory") }
        let expectedRate = Double(failures) / Double(requests)
        if abs(expectedRate - failureRate) > 1e-12 { throw BenchmarkRecordError.negative("failureRate") }
        if workloadDigest.isEmpty { throw BenchmarkRecordError.nonPositive("workloadDigest") }
    }
}

struct BenchmarkRunner {
    /// Runs a profile against a backend. Numbers come only from the backend samples.
    static func run(profile: LocalBenchmarkProfile, modelID: String, revision: String,
                    backend: LocalBenchmarkBackend, appVersion: String = "0.5.0",
                    deviceClass: String = "unknown", now: Date = Date(),
                    id: String = UUID().uuidString) throws -> BenchmarkRecord {
        let workload = profile.workload
        let loadSeconds = try backend.load(modelID: modelID, revision: revision)
        defer { backend.unload() }

        var failures = 0
        var generated = 0
        var peakMemory: Int64 = 0
        var minHeadroom: Int64 = .max
        var prefillTokens = 0
        var prefillSeconds = 0.0
        var firstTokenTotal = 0.0
        var firstTokenCount = 0
        var generationSeconds = 0.0

        for iteration in 0..<workload.promptCount {
            let sample = try backend.run(workload: workload, iteration: iteration)
            peakMemory = max(peakMemory, sample.peakMemoryBytes)
            minHeadroom = min(minHeadroom, sample.headroomBytes)
            if sample.failed {
                failures += 1
                continue
            }
            generated += sample.generatedTokens
            prefillTokens += sample.promptTokens
            prefillSeconds += sample.prefillSeconds
            generationSeconds += sample.generationSeconds
            if sample.firstTokenSeconds > 0 {
                firstTokenTotal += sample.firstTokenSeconds
                firstTokenCount += 1
            }
        }
        if minHeadroom == .max { minHeadroom = 0 }
        let successRequests = workload.promptCount - failures
        let prefillRate: Double? = prefillSeconds > 0 ? Double(prefillTokens) / prefillSeconds : nil
        let generationRate: Double? = generationSeconds > 0 ? Double(generated) / generationSeconds : nil
        let ttft: Double? = firstTokenCount > 0 ? firstTokenTotal / Double(firstTokenCount) : nil

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        let record = BenchmarkRecord(
            schemaVersion: BenchmarkRecord.currentSchemaVersion,
            id: id, capturedAt: formatter.string(from: now), modelID: modelID, revision: revision,
            backend: backend.name, profile: profile, workloadDigest: workload.digest,
            requests: workload.promptCount, failures: failures, loadTimeSeconds: loadSeconds,
            prefillTokensPerSecond: prefillRate, timeToFirstTokenSeconds: ttft,
            generationTokensPerSecond: generationRate, generatedTokens: generated,
            peakMemoryBytes: peakMemory, headroomBytes: minHeadroom,
            failureRate: Double(failures) / Double(workload.promptCount),
            outcome: failures == 0 ? "completed" : (successRequests == 0 ? "failed" : "partial"),
            appVersion: appVersion, deviceClass: deviceClass)
        try record.validate()
        return record
    }
}

// MARK: History, export and comparison

struct BenchmarkHistory: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let defaultLimit = 100
    var schemaVersion: Int
    var records: [BenchmarkRecord]
    var limit: Int = BenchmarkHistory.defaultLimit

    init(records: [BenchmarkRecord] = [], limit: Int = BenchmarkHistory.defaultLimit) {
        self.schemaVersion = Self.currentSchemaVersion
        self.records = records
        self.limit = limit
    }

    enum CodingKeys: String, CodingKey { case schemaVersion, records, limit }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        let decoded = try container.decode([BenchmarkRecord].self, forKey: .records)
        guard version == Self.currentSchemaVersion else {
            throw BenchmarkRecordError.unsupportedSchemaVersion(version)
        }
        self.schemaVersion = version
        self.records = decoded
        self.limit = min(max(try container.decodeIfPresent(Int.self, forKey: .limit) ?? Self.defaultLimit, 1), 1_000)
    }

    mutating func append(_ record: BenchmarkRecord) throws {
        try record.validate()
        records.append(record)
        if records.count > limit { records.removeFirst(records.count - limit) }
    }

    func filtered(profile: LocalBenchmarkProfile? = nil) -> [BenchmarkRecord] {
        guard let profile else { return records }
        return records.filter { $0.profile == profile }
    }

    func jsonData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    static func load(from data: Data) throws -> BenchmarkHistory {
        let decoded = try JSONDecoder().decode(BenchmarkHistory.self, from: data)
        guard decoded.schemaVersion <= currentSchemaVersion else {
            throw BenchmarkRecordError.unsupportedSchemaVersion(decoded.schemaVersion)
        }
        for record in decoded.records { try record.validate() }
        return decoded
    }

    static let csvHeader = [
        "schemaVersion", "id", "capturedAt", "modelID", "revision", "backend", "profile",
        "workloadDigest", "requests", "failures", "failureRate", "loadTimeSeconds",
        "prefillTokensPerSecond", "timeToFirstTokenSeconds", "generationTokensPerSecond",
        "generatedTokens", "peakMemoryBytes", "headroomBytes", "outcome", "appVersion", "deviceClass"
    ].joined(separator: ",")

    static func csvField(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return value
    }

    static func number(_ value: Double?) -> String {
        guard let value, value.isFinite else { return "" }
        return String(format: "%.6f", value)
    }

    func csv() -> String {
        var lines = [Self.csvHeader]
        for record in records {
            lines.append([
                "\(record.schemaVersion)", Self.csvField(record.id), Self.csvField(record.capturedAt),
                Self.csvField(record.modelID), Self.csvField(record.revision), Self.csvField(record.backend),
                record.profile.rawValue, Self.csvField(record.workloadDigest), "\(record.requests)",
                "\(record.failures)", Self.number(record.failureRate), Self.number(record.loadTimeSeconds),
                Self.number(record.prefillTokensPerSecond), Self.number(record.timeToFirstTokenSeconds),
                Self.number(record.generationTokensPerSecond), "\(record.generatedTokens)",
                "\(record.peakMemoryBytes)", "\(record.headroomBytes)", Self.csvField(record.outcome),
                Self.csvField(record.appVersion), Self.csvField(record.deviceClass)
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}

/// Delta of run B relative to run A for one metric. Positive means B is larger.
struct BenchmarkDelta: Equatable, Sendable {
    let metric: String
    let base: Double?
    let candidate: Double?
    let delta: Double?
    let percentChange: Double?
}

struct BenchmarkComparison: Equatable, Sendable {
    let baseID: String
    let candidateID: String
    let workloadDigest: String
    let deltas: [BenchmarkDelta]

    func delta(_ metric: String) -> BenchmarkDelta? { deltas.first { $0.metric == metric } }
}

enum BenchmarkComparisonGuard {
    /// Refuses to compare runs with different workloads. Model, revision, backend and device may
    /// differ, because comparing them is the point of the matrix.
    static func validate(_ a: BenchmarkRecord, _ b: BenchmarkRecord) throws {
        try a.validate()
        try b.validate()
        if a.workloadDigest != b.workloadDigest {
            throw BenchmarkRecordError.incompatibleWorkload(expected: a.workloadDigest, got: b.workloadDigest)
        }
    }

    static func compare(_ a: BenchmarkRecord, _ b: BenchmarkRecord) throws -> BenchmarkComparison {
        try validate(a, b)
        func delta(_ name: String, _ base: Double?, _ candidate: Double?) -> BenchmarkDelta {
            let value: Double? = {
                guard let base, let candidate else { return nil }
                return candidate - base
            }()
            let percent: Double? = {
                guard let value, let base, base != 0 else { return nil }
                return value / base * 100
            }()
            return BenchmarkDelta(metric: name, base: base, candidate: candidate, delta: value, percentChange: percent)
        }
        let deltas = [
            delta("loadTimeSeconds", a.loadTimeSeconds, b.loadTimeSeconds),
            delta("prefillTokensPerSecond", a.prefillTokensPerSecond, b.prefillTokensPerSecond),
            delta("timeToFirstTokenSeconds", a.timeToFirstTokenSeconds, b.timeToFirstTokenSeconds),
            delta("generationTokensPerSecond", a.generationTokensPerSecond, b.generationTokensPerSecond),
            delta("peakMemoryBytes", Double(a.peakMemoryBytes), Double(b.peakMemoryBytes)),
            delta("headroomBytes", Double(a.headroomBytes), Double(b.headroomBytes)),
            delta("failureRate", a.failureRate, b.failureRate)
        ]
        return BenchmarkComparison(baseID: a.id, candidateID: b.id, workloadDigest: a.workloadDigest, deltas: deltas)
    }
}
