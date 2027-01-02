import Foundation

// MARK: Persistent memory (Phase 15)

/// The eight memory kinds named in the charter.
enum MemoryKind: String, Codable, CaseIterable, Sendable {
    case userPreference = "user_preference"
    case conversationSummary = "conversation_summary"
    case appKnowledge = "app_knowledge"
    case taskHistory = "task_history"
    case skill
    case modelPerformance = "model_performance"
    case diagnosticHistory = "diagnostic_history"
    case userNote = "user_note"
}

struct MemoryRecord: Codable, Equatable, Sendable {
    let id: UUID
    var kind: MemoryKind
    var title: String
    var text: String
    var tags: [String]
    var appBundleID: String?
    /// Owner-set importance, 0.1 to 2.0. It changes ranking only.
    var importance: Double
    let createdAt: Date
    var updatedAt: Date
    var disabled: Bool

    func validate() throws {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MemoryStoreError.invalidRecord("title is empty")
        }
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MemoryStoreError.invalidRecord("text is empty")
        }
        if !importance.isFinite || importance < 0.1 || importance > 2.0 {
            throw MemoryStoreError.invalidRecord("importance must be 0.1..2.0")
        }
    }
}

enum MemoryStoreError: Error, Equatable {
    case unsupportedVersion(Int)
    case invalidRecord(String)
    case notFound(UUID)
    case persistence(String)
}

/// Storage boundary. Tests use the in-memory fake; the app uses file storage.
protocol MemoryPersistence: AnyObject {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

final class InMemoryMemoryPersistence: MemoryPersistence {
    var stored: Data?
    private(set) var saveCount = 0
    private(set) var loadCount = 0

    init(stored: Data? = nil) { self.stored = stored }

    func load() throws -> Data? {
        loadCount += 1
        return stored
    }

    func save(_ data: Data) throws {
        saveCount += 1
        stored = data
    }
}

struct MemoryQuery: Equatable, Sendable {
    var text: String?
    var kinds: Set<MemoryKind>?
    var tag: String?
    var appBundleID: String?
    var includeDisabled: Bool
    var limit: Int

    init(text: String? = nil, kinds: Set<MemoryKind>? = nil, tag: String? = nil,
         appBundleID: String? = nil, includeDisabled: Bool = false, limit: Int = 10) {
        self.text = text
        self.kinds = kinds
        self.tag = tag
        self.appBundleID = appBundleID
        self.includeDisabled = includeDisabled
        self.limit = limit
    }
}

struct MemoryResult: Equatable, Sendable {
    let record: MemoryRecord
    let score: Double
    let matchedTerms: [String]
}

/// The only object a prompt builder accepts. Only `LocalMemoryStore.selectForPrompt` creates it,
/// so a prompt can never see records that were not selected, disabled records, or raw records.
struct MemoryPromptBlock: Equatable, Sendable {
    let recordIDs: [UUID]
    let text: String
}

private struct MemoryEnvelope: Codable {
    let schemaVersion: Int
    let records: [MemoryRecord]
}

/// Local memory store with indexing, full-text search, metadata filters, recency weighting,
/// relevance ranking, delete, disable, export and import. No network and no cloud path.
final class LocalMemoryStore {
    static let currentSchemaVersion = 1
    static let defaultPromptCharacterLimit = 1_200

    private let persistence: MemoryPersistence
    private let now: () -> Date
    private(set) var records: [MemoryRecord] = []
    private var indexByKind: [MemoryKind: Set<UUID>] = [:]
    private var indexByTag: [String: Set<UUID>] = [:]
    private var indexByApp: [String: Set<UUID>] = [:]

    init(persistence: MemoryPersistence, now: @escaping () -> Date = { Date() }) {
        self.persistence = persistence
        self.now = now
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    // MARK: Index

    private func rebuildIndex() {
        indexByKind = [:]
        indexByTag = [:]
        indexByApp = [:]
        for record in records {
            indexByKind[record.kind, default: []].insert(record.id)
            for tag in record.tags { indexByTag[tag.lowercased(), default: []].insert(record.id) }
            if let app = record.appBundleID { indexByApp[app.lowercased(), default: []].insert(record.id) }
        }
    }

    private func indexed(_ id: UUID) -> MemoryRecord? {
        records.first { $0.id == id }
    }

    private func persist() throws {
        let envelope = MemoryEnvelope(schemaVersion: Self.currentSchemaVersion, records: records)
        do {
            let data = try Self.encoder().encode(envelope)
            try persistence.save(data)
        } catch let error as MemoryStoreError {
            throw error
        } catch {
            throw MemoryStoreError.persistence(String(describing: type(of: error)))
        }
    }

    // MARK: Load and mutate

    func reload() throws {
        guard let stored = try persistence.load() else {
            records = []
            rebuildIndex()
            return
        }
        let envelope: MemoryEnvelope
        do {
            envelope = try Self.decoder().decode(MemoryEnvelope.self, from: stored)
        } catch {
            throw MemoryStoreError.persistence("cannot decode memory file")
        }
        guard envelope.schemaVersion == Self.currentSchemaVersion else {
            throw MemoryStoreError.unsupportedVersion(envelope.schemaVersion)
        }
        for record in envelope.records { try record.validate() }
        records = envelope.records
        rebuildIndex()
    }

    @discardableResult
    func add(kind: MemoryKind, title: String, text: String, tags: [String] = [],
             appBundleID: String? = nil, importance: Double = 1.0) throws -> MemoryRecord {
        let timestamp = now()
        let record = MemoryRecord(id: UUID(), kind: kind, title: title, text: text,
                                  tags: tags.map { $0.lowercased() }, appBundleID: appBundleID,
                                  importance: importance, createdAt: timestamp, updatedAt: timestamp,
                                  disabled: false)
        try record.validate()
        var next = records
        next.append(record)
        records = next
        rebuildIndex()
        try persist()
        return record
    }

    @discardableResult
    func update(id: UUID, _ change: (inout MemoryRecord) -> Void) throws -> MemoryRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw MemoryStoreError.notFound(id)
        }
        var copy = records[index]
        change(&copy)
        copy.updatedAt = now()
        try copy.validate()
        records[index] = copy
        rebuildIndex()
        try persist()
        return copy
    }

    func delete(id: UUID) throws {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw MemoryStoreError.notFound(id)
        }
        records.remove(at: index)
        rebuildIndex()
        try persist()
    }

    func setDisabled(id: UUID, disabled: Bool) throws {
        _ = try update(id: id) { $0.disabled = disabled }
    }

    func record(id: UUID) -> MemoryRecord? { indexed(id) }

    // MARK: Search

    static func terms(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    private static func occurrences(_ term: String, in text: String) -> Int {
        guard !term.isEmpty, !text.isEmpty else { return 0 }
        var count = 0
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: term, options: [], range: searchRange) {
            count += 1
            if found.upperBound >= text.endIndex { break }
            searchRange = found.upperBound..<text.endIndex
        }
        return count
    }

    /// Relevance = weighted term matches (title 3, tags 2, text 1) x importance x recency.
    /// Recency = 1 / (1 + ageInDays / 30). All query terms must match at least one field.
    func search(_ query: MemoryQuery, now reference: Date? = nil) -> [MemoryResult] {
        let current = reference ?? now()
        let terms = Self.terms(query.text ?? "")
        var candidates = Set(records.map(\.id))
        if let kinds = query.kinds { candidates.formIntersection(kinds.flatMap { indexByKind[$0] ?? [] }) }
        if let tag = query.tag { candidates.formIntersection(indexByTag[tag.lowercased()] ?? []) }
        if let app = query.appBundleID { candidates.formIntersection(indexByApp[app.lowercased()] ?? []) }

        var results: [MemoryResult] = []
        for record in records where candidates.contains(record.id) {
            if record.disabled && !query.includeDisabled { continue }
            let title = record.title.lowercased()
            let body = record.text.lowercased()
            let tagText = record.tags.joined(separator: " ").lowercased()
            var matchScore = 0.0
            var matched: [String] = []
            var allMatched = true
            for term in terms {
                let termScore = Double(Self.occurrences(term, in: title)) * 3.0
                    + Double(Self.occurrences(term, in: tagText)) * 2.0
                    + Double(Self.occurrences(term, in: body))
                if termScore <= 0 {
                    allMatched = false
                    break
                }
                matchScore += termScore
                matched.append(term)
            }
            if !terms.isEmpty && !allMatched { continue }
            let ageDays = max(0, current.timeIntervalSince(record.updatedAt) / 86_400)
            let recency = 1.0 / (1.0 + ageDays / 30.0)
            let base = terms.isEmpty ? 1.0 : matchScore
            let score = base * record.importance * recency
            if score <= 0 || !score.isFinite { continue }
            results.append(MemoryResult(record: record, score: score, matchedTerms: matched))
        }
        results.sort { lhs, rhs in
            if lhs.score != rhs.score { return lhs.score > rhs.score }
            if lhs.record.updatedAt != rhs.record.updatedAt { return lhs.record.updatedAt > rhs.record.updatedAt }
            return lhs.record.id.uuidString < rhs.record.id.uuidString
        }
        if query.limit >= 0 && results.count > query.limit { results = Array(results.prefix(query.limit)) }
        return results
    }

    /// Selects memory for a prompt. Only enabled records that match the query are returned.
    /// `includeDisabled` in the query is ignored: disabled records never enter a prompt.
    func selectForPrompt(query: MemoryQuery, characterLimit: Int = LocalMemoryStore.defaultPromptCharacterLimit) -> MemoryPromptBlock {
        var effective = query
        effective.includeDisabled = false
        effective.limit = max(query.limit, 0)
        let selected = search(effective)
        var lines: [String] = []
        var usedIDs: [UUID] = []
        var total = 0
        for result in selected {
            let line = "- [\(result.record.kind.rawValue)] \(result.record.title): \(result.record.text)"
            let cost = line.count + 1
            if total + cost > characterLimit && !usedIDs.isEmpty { break }
            if usedIDs.isEmpty && cost > characterLimit {
                lines.append(String(line.prefix(max(0, characterLimit))))
                usedIDs.append(result.record.id)
                break
            }
            lines.append(line)
            usedIDs.append(result.record.id)
            total += cost
        }
        return MemoryPromptBlock(recordIDs: usedIDs, text: lines.joined(separator: "\n"))
    }

    // MARK: Export and import

    func exportData() throws -> Data {
        let envelope = MemoryEnvelope(schemaVersion: Self.currentSchemaVersion, records: records)
        return try Self.encoder().encode(envelope)
    }

    /// Imports records. A newer schema is refused. `merge` upserts by id and keeps other records;
    /// without `merge` the store is replaced. Returns the number of records added or replaced.
    @discardableResult
    func importData(_ data: Data, merge: Bool = true) throws -> Int {
        let envelope: MemoryEnvelope
        do {
            envelope = try Self.decoder().decode(MemoryEnvelope.self, from: data)
        } catch {
            throw MemoryStoreError.persistence("cannot decode import file")
        }
        guard envelope.schemaVersion == Self.currentSchemaVersion else {
            throw MemoryStoreError.unsupportedVersion(envelope.schemaVersion)
        }
        for record in envelope.records { try record.validate() }
        var next = merge ? records : []
        var changed = 0
        for record in envelope.records {
            if let index = next.firstIndex(where: { $0.id == record.id }) {
                next[index] = record
            } else {
                next.append(record)
            }
            changed += 1
        }
        records = next
        rebuildIndex()
        try persist()
        return changed
    }
}
