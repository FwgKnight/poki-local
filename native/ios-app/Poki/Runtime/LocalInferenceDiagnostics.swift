import Foundation

/// Metadata only: no user input, generated text, screen content, or tool arguments.
struct LocalInferenceRecord: Codable, Identifiable, Equatable, Sendable {
    enum Stage: String, Codable, Sendable {
        case preflight, loading, weightsLoaded, preparingTemplate, firstOutput, decoding, draining, finished
    }
    enum Outcome: String, Codable, Sendable {
        case running, succeeded, emptyOutput, refused, cancelled, failed, interrupted
    }
    let id: UUID
    let model: String
    let revision: String
    let build: String
    let route: String
    let started: Date
    var stage: Stage = .preflight
    var outcome: Outcome = .running
    var ended: Date?
    var failureCode: String?
    var firstOutputSeconds: Double?
    var promptTokens: Int?
    var generatedTokens: Int?
    var prefillSeconds: Double?
    var decodeSeconds: Double?
    var tokensPerSecond: Double?
    var minimumHeadroomBytes: UInt64
    var peakMLXBytes: Int?
    var maximumThermalState: Int

    init(model: String, revision: String, build: String, route: String,
         headroom: UInt64, thermal: Int, now: Date = Date(), id: UUID = UUID()) {
        self.id = id; self.model = model; self.revision = revision
        self.build = build; self.route = route; self.started = now
        self.minimumHeadroomBytes = headroom; self.maximumThermalState = thermal
    }

    mutating func sample(headroom: UInt64, thermal: Int, peakMLXBytes: Int?) {
        minimumHeadroomBytes = min(minimumHeadroomBytes, headroom)
        maximumThermalState = max(maximumThermalState, thermal)
        if let peakMLXBytes { self.peakMLXBytes = max(self.peakMLXBytes ?? 0, peakMLXBytes) }
    }

    mutating func finish(_ result: Outcome, code: String? = nil, at: Date = Date()) {
        guard outcome == .running else { return }
        outcome = result; failureCode = code; ended = at
        if result == .succeeded { stage = .finished }
    }

    var elapsedSeconds: Double? { ended.map { max(0, $0.timeIntervalSince(started)) } }
}

/// Versioned, bounded and portable. The interrupted record preserves its last known stage.
struct LocalInferenceHistory: Codable, Equatable, Sendable {
    static let limit = 100
    var schemaVersion = 1
    private(set) var records: [LocalInferenceRecord] = []

    mutating func retain(_ record: LocalInferenceRecord) {
        records.removeAll { $0.id == record.id }
        records.append(record)
        if records.count > Self.limit { records.removeFirst(records.count - Self.limit) }
    }

    mutating func recover(at: Date = Date()) {
        for index in records.indices where records[index].outcome == .running {
            records[index].finish(.interrupted, code: "process_exit_unknown", at: at)
        }
    }

    static func read(_ data: Data) throws -> Self {
        let decoded = try JSONDecoder().decode(Self.self, from: data)
        guard decoded.schemaVersion == 1 else { throw CocoaError(.fileReadCorruptFile) }
        var bounded = Self()
        for record in decoded.records.suffix(Self.limit) { bounded.retain(record) }
        return bounded
    }

    func export() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

struct LocalModelFileAudit: Equatable, Sendable {
    let totalFiles: Int
    let matchingFiles: Int
    let expectedBytes: Int64
    let matchingBytes: Int64
    let markerPresent: Bool
    var complete: Bool { markerPresent && totalFiles > 0 && totalFiles == matchingFiles }

    static func inspect(files: [String], sizes: [Int64], markerPresent: Bool,
                        actualSize: (String) -> Int64?) -> Self {
        var matching = 0
        var bytes: Int64 = 0
        let valid = files.count == sizes.count && !files.isEmpty &&
            Set(files).count == files.count &&
            files.allSatisfy { !$0.isEmpty && !$0.contains("/") && !$0.contains("\\") && $0 != "." && $0 != ".." } &&
            sizes.allSatisfy { $0 > 0 }
        var expected: Int64 = 0
        if valid {
            for (name, size) in zip(files, sizes) {
                let (sum, overflow) = expected.addingReportingOverflow(size)
                if overflow { return Self(totalFiles: files.count, matchingFiles: 0, expectedBytes: 0, matchingBytes: 0, markerPresent: false) }
                expected = sum
                if actualSize(name) == size { matching += 1; bytes += size }
            }
        }
        return Self(totalFiles: files.count, matchingFiles: matching, expectedBytes: expected,
                    matchingBytes: bytes, markerPresent: markerPresent && valid)
    }
}

struct LocalModelValidationRecord: Codable, Equatable, Sendable {
    let model: String
    let revision: String
    let build: String
    let date: Date
    let requestedChecks: Int
    var passedChecks = 0
    var toolCheck = "not_run"
    var outcome = "interrupted"
    var elapsedSeconds: Double?
}
