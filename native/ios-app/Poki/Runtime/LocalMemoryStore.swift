import Foundation

// MARK: Persistent memory (Phase 15)

/// The eight memory kinds named in the charter.
enum LocalMemoryKind: String, Codable, CaseIterable, Sendable {
    case userPreference = "user_preference"
    case conversationSummary = "conversation_summary"
    case appKnowledge = "app_knowledge"
    case taskHistory = "task_history"
    case skill
    case modelPerformance = "model_performance"
    case diagnosticHistory = "diagnostic_history"
    case userNote = "user_note"
    // Turn 14 knowledge kinds (kept apart; old raw values stay readable).
    case generalUserMemory = "general_user_memory"
    case navigationKnowledge = "navigation_knowledge"
    case visualKnowledge = "visual_knowledge"
    case goodStrategy = "good_strategy"
    case failedStrategy = "failed_strategy"
    case correction = "correction"
    case recordedMacro = "recorded_macro"
    case modelConfig = "model_config"
    case experimentalKnowledge = "experimental_knowledge"
    case trainingDataset = "training_dataset"
}

/// One saved step in a record's own version history. Promotion keeps the experimental entry.
struct KnowledgeRecordRevision: Codable, Equatable, Sendable {
    let version: Int
    let profile: String
    let title: String
    let text: String
    let tags: [String]
    let savedAt: Date
    let reason: String
}

struct MemoryRecord: Codable, Equatable, Sendable {
    let id: UUID
    var kind: LocalMemoryKind
    var title: String
    var text: String
    var tags: [String]
    var appBundleID: String?
    /// Owner-set importance, 0.1 to 2.0. It changes ranking only.
    var importance: Double
    let createdAt: Date
    var updatedAt: Date
    var disabled: Bool
    /// Knowledge profile id. Defaults to production for records written before turn 14.
    var profile: String = "production"
    /// Record schema version. Turn 14 records are version 2.
    var schemaVersion: Int = 2
    /// Platform the record was created or exercised on: "ios", "windows", "android", "any".
    var platform: String? = "ios"
    /// Skills, macros and imported knowledge start unapproved: the owner must approve them before
    /// they can be used. No record can grant a tool permission by itself.
    var approvedForUse: Bool = true
    /// Saved revisions owned by this record. Older records decode with an empty history.
    var history: [KnowledgeRecordRevision] = []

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
        if profile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            throw MemoryStoreError.invalidRecord("profile is empty")
        }
        if schemaVersion < 1 || schemaVersion > LocalMemoryStore.currentSchemaVersion {
            throw MemoryStoreError.invalidRecord("record schema version is not supported")
        }
    }
}

extension MemoryRecord {
    enum CodingKeys: String, CodingKey {
        case id, kind, title, text, tags, appBundleID, importance, createdAt, updatedAt, disabled
        case profile, schemaVersion, platform, approvedForUse, history
    }

    /// Decodes records written before turn 14, filling the new fields with safe defaults.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(LocalMemoryKind.self, forKey: .kind)
        title = try c.decode(String.self, forKey: .title)
        text = try c.decode(String.self, forKey: .text)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        appBundleID = try c.decodeIfPresent(String.self, forKey: .appBundleID)
        importance = try c.decodeIfPresent(Double.self, forKey: .importance) ?? 1.0
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        updatedAt = try c.decode(Date.self, forKey: .updatedAt)
        disabled = try c.decodeIfPresent(Bool.self, forKey: .disabled) ?? false
        profile = try c.decodeIfPresent(String.self, forKey: .profile) ?? "production"
        schemaVersion = try c.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? 1
        platform = try c.decodeIfPresent(String.self, forKey: .platform) ?? "ios"
        approvedForUse = try c.decodeIfPresent(Bool.self, forKey: .approvedForUse) ?? true
        history = try c.decodeIfPresent([KnowledgeRecordRevision].self, forKey: .history) ?? []
    }
}

enum MemoryStoreError: Error, Equatable {
    case unsupportedVersion(Int)
    case invalidRecord(String)
    case notFound(UUID)
    case persistence(String)
    case profile(String)
    case writeIntoProductionRefused
    case promotionCheckFailed(String)
    case secretRefused(String)
    case approvalRequired(UUID)
}

enum KnowledgeProfileKind: String, Codable, CaseIterable, Sendable {
    case production
    case experimental
    case cleanSlate = "clean_slate"
    case custom
}

/// A knowledge profile: Production, Experimental, Clean Slate, or a user-made profile.
struct KnowledgeProfile: Codable, Equatable, Sendable {
    static let productionID = "production"
    static let experimentalID = "experimental"
    static let cleanSlateID = "clean_slate"

    let id: String
    var name: String
    let kind: KnowledgeProfileKind
    var createdAt: Date
    var updatedAt: Date
    var copiedFrom: String?

    var isBuiltIn: Bool { kind != .custom }

    static func builtIns(now: Date) -> [KnowledgeProfile] {
        [
            KnowledgeProfile(id: productionID, name: "Production", kind: .production, createdAt: now, updatedAt: now, copiedFrom: nil),
            KnowledgeProfile(id: experimentalID, name: "Experimental", kind: .experimental, createdAt: now, updatedAt: now, copiedFrom: nil),
            KnowledgeProfile(id: cleanSlateID, name: "Clean Slate", kind: .cleanSlate, createdAt: now, updatedAt: now, copiedFrom: nil),
        ]
    }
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
    var kinds: Set<LocalMemoryKind>?
    var tag: String?
    var appBundleID: String?
    var profile: String?
    var includeDisabled: Bool
    var limit: Int

    init(text: String? = nil, kinds: Set<LocalMemoryKind>? = nil, tag: String? = nil,
         appBundleID: String? = nil, profile: String? = nil, includeDisabled: Bool = false, limit: Int = 10) {
        self.profile = profile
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

struct MemoryEnvelope: Codable {
    let schemaVersion: Int
    let records: [MemoryRecord]
    let profiles: [KnowledgeProfile]?
    let activeProfile: String?

    init(schemaVersion: Int, records: [MemoryRecord], profiles: [KnowledgeProfile]? = nil, activeProfile: String? = nil) {
        self.schemaVersion = schemaVersion
        self.records = records
        self.profiles = profiles
        self.activeProfile = activeProfile
    }
}

/// Local memory store with indexing, full-text search, metadata filters, recency weighting,
/// relevance ranking, delete, disable, export and import. No network and no cloud path.
final class LocalMemoryStore {
    static let currentSchemaVersion = 2
    static let defaultPromptCharacterLimit = 1_200

    private let persistence: MemoryPersistence
    private let now: () -> Date
    private(set) var records: [MemoryRecord] = []
    private(set) var profiles: [KnowledgeProfile] = []
    private(set) var activeProfileID: String = KnowledgeProfile.productionID
    private var migratedFromVersion: Int?
    private var indexByKind: [LocalMemoryKind: Set<UUID>] = [:]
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
        ensureBuiltInProfiles()
        let envelope = MemoryEnvelope(schemaVersion: Self.currentSchemaVersion, records: records,
                                      profiles: profiles, activeProfile: activeProfileID)
        do {
            let data = try Self.encoder().encode(envelope)
            try persistence.save(data)
        } catch let error as MemoryStoreError {
            throw error
        } catch {
            throw MemoryStoreError.persistence(String(describing: type(of: error)))
        }
    }

    private func ensureBuiltInProfiles() {
        let timestamp = now()
        for builtIn in KnowledgeProfile.builtIns(now: timestamp) where !profiles.contains(where: { $0.id == builtIn.id }) {
            profiles.append(builtIn)
        }
        if !profiles.contains(where: { $0.id == activeProfileID }) {
            activeProfileID = KnowledgeProfile.productionID
        }
    }

    var activeProfile: KnowledgeProfile {
        ensureBuiltInProfiles()
        return profiles.first { $0.id == activeProfileID } ?? profiles[0]
    }

    func profile(id: String) -> KnowledgeProfile? {
        ensureBuiltInProfiles()
        return profiles.first { $0.id == id }
    }

    var lastMigratedFromVersion: Int? { migratedFromVersion }

    /// Migrates a decoded envelope to the current schema without dropping records.
    /// Version 1 records get production profile, schema version 2 and platform "ios".
    private func migrateEnvelope(_ envelope: MemoryEnvelope) throws -> (records: [MemoryRecord], migrated: Bool) {
        guard envelope.schemaVersion <= Self.currentSchemaVersion, envelope.schemaVersion >= 1 else {
            throw MemoryStoreError.unsupportedVersion(envelope.schemaVersion)
        }
        var migrated = envelope.schemaVersion < Self.currentSchemaVersion
        var result: [MemoryRecord] = []
        result.reserveCapacity(envelope.records.count)
        for var record in envelope.records {
            if record.schemaVersion < Self.currentSchemaVersion {
                record.schemaVersion = Self.currentSchemaVersion
                if record.profile.isEmpty { record.profile = KnowledgeProfile.productionID }
                if record.platform == nil { record.platform = "ios" }
                migrated = true
            }
            result.append(record)
        }
        return (result, migrated)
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
        let migrated = try migrateEnvelope(envelope)
        for record in migrated.records { try record.validate() }
        records = migrated.records
        if let storedProfiles = envelope.profiles, !storedProfiles.isEmpty {
            profiles = storedProfiles
        } else {
            profiles = KnowledgeProfile.builtIns(now: now())
        }
        activeProfileID = envelope.activeProfile ?? KnowledgeProfile.productionID
        ensureBuiltInProfiles()
        migratedFromVersion = migrated.migrated ? envelope.schemaVersion : nil
        rebuildIndex()
        // Persist the migrated form only when something changed; never drop data.
        if migrated.migrated { try? persist() }
    }

    @discardableResult
    func add(kind: LocalMemoryKind, title: String, text: String, tags: [String] = [],
             appBundleID: String? = nil, importance: Double = 1.0,
             profile: String? = nil, platform: String? = "ios") throws -> MemoryRecord {
        ensureBuiltInProfiles()
        let targetProfile = profile ?? activeProfileID
        guard profiles.contains(where: { $0.id == targetProfile }) else {
            throw MemoryStoreError.profile("unknown profile \(targetProfile)")
        }
        if activeProfile.kind == .experimental && targetProfile == KnowledgeProfile.productionID {
            throw MemoryStoreError.writeIntoProductionRefused
        }
        let timestamp = now()
        let needsApproval = kind == .skill || kind == .recordedMacro
        let record = MemoryRecord(id: UUID(), kind: kind, title: title, text: text,
                                  tags: tags.map { $0.lowercased() }, appBundleID: appBundleID,
                                  importance: importance, createdAt: timestamp, updatedAt: timestamp,
                                  disabled: false, profile: targetProfile,
                                  schemaVersion: Self.currentSchemaVersion, platform: platform,
                                  approvedForUse: !needsApproval)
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
        let originalProfile = copy.profile
        let originalApproved = copy.approvedForUse
        change(&copy)
        if activeProfile.kind == .experimental && (copy.profile == KnowledgeProfile.productionID || originalProfile == KnowledgeProfile.productionID) {
            throw MemoryStoreError.writeIntoProductionRefused
        }
        // An unapproved imported skill or macro stays unapproved unless approveRecord is used.
        if !originalApproved && copy.approvedForUse {
            throw MemoryStoreError.approvalRequired(copy.id)
        }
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
        if let profile = query.profile { candidates = candidates.filter { indexed($0)?.profile == profile } }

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
        ensureBuiltInProfiles()
        // Clean Slate runs with no learned knowledge and deletes nothing.
        if activeProfile.kind == .cleanSlate { return MemoryPromptBlock(recordIDs: [], text: "") }
        var effective = query
        effective.includeDisabled = false
        effective.profile = activeProfileID
        effective.limit = max(query.limit, 0)
        let selected = search(effective).filter { $0.record.approvedForUse }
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
        ensureBuiltInProfiles()
        let envelope = MemoryEnvelope(schemaVersion: Self.currentSchemaVersion, records: records,
                                      profiles: profiles, activeProfile: activeProfileID)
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
        let migrated = try migrateEnvelope(envelope)
        for record in migrated.records { try record.validate() }
        var next = merge ? records : []
        var changed = 0
        for var record in migrated.records {
            if activeProfile.kind == .experimental && record.profile == KnowledgeProfile.productionID {
                throw MemoryStoreError.writeIntoProductionRefused
            }
            // Imported skills and macros never arrive approved.
            if record.kind == .skill || record.kind == .recordedMacro { record.approvedForUse = false }
            if let index = next.firstIndex(where: { $0.id == record.id }) {
                next[index] = record
            } else {
                next.append(record)
            }
            changed += 1
        }
        records = next
        if let importedProfiles = envelope.profiles, !importedProfiles.isEmpty {
            for profile in importedProfiles where !profiles.contains(where: { $0.id == profile.id }) {
                profiles.append(profile)
            }
        }
        rebuildIndex()
        try persist()
        return changed
    }

    // MARK: Profiles, approval and promotion

    func setActiveProfile(id: String) throws {
        ensureBuiltInProfiles()
        guard profiles.contains(where: { $0.id == id }) else {
            throw MemoryStoreError.profile("unknown profile \(id)")
        }
        activeProfileID = id
        try persist()
    }

    @discardableResult
    func createProfile(name: String, copyFrom: String? = nil) throws -> KnowledgeProfile {
        ensureBuiltInProfiles()
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw MemoryStoreError.profile("profile name is empty") }
        let timestamp = now()
        let profile = KnowledgeProfile(id: UUID().uuidString.lowercased(), name: cleaned, kind: .custom,
                                       createdAt: timestamp, updatedAt: timestamp, copiedFrom: copyFrom)
        if let copyFrom {
            guard profiles.contains(where: { $0.id == copyFrom }) else {
                throw MemoryStoreError.profile("unknown source profile \(copyFrom)")
            }
            for var record in records where record.profile == copyFrom {
                record.profile = profile.id
                records.append(record)
            }
        }
        profiles.append(profile)
        rebuildIndex()
        try persist()
        return profile
    }

    func copyProfile(id: String, newName: String) throws -> KnowledgeProfile {
        guard id != KnowledgeProfile.cleanSlateID else {
            throw MemoryStoreError.profile("Clean Slate has no learned knowledge to copy")
        }
        return try createProfile(name: newName, copyFrom: id)
    }

    func renameProfile(id: String, to name: String) throws {
        ensureBuiltInProfiles()
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw MemoryStoreError.profile("unknown profile \(id)")
        }
        guard !profiles[index].isBuiltIn else {
            throw MemoryStoreError.profile("built-in profiles cannot be renamed")
        }
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { throw MemoryStoreError.profile("profile name is empty") }
        profiles[index].name = cleaned
        profiles[index].updatedAt = now()
        try persist()
    }

    func deleteProfile(id: String, deleteRecords: Bool = false) throws {
        ensureBuiltInProfiles()
        guard let index = profiles.firstIndex(where: { $0.id == id }) else {
            throw MemoryStoreError.profile("unknown profile \(id)")
        }
        guard !profiles[index].isBuiltIn else {
            throw MemoryStoreError.profile("built-in profiles cannot be deleted")
        }
        if records.contains(where: { $0.profile == id }) && !deleteRecords {
            throw MemoryStoreError.profile("profile contains records; pass deleteRecords=true or move them first")
        }
        if deleteRecords { records.removeAll { $0.profile == id } }
        profiles.remove(at: index)
        if activeProfileID == id { activeProfileID = KnowledgeProfile.productionID }
        rebuildIndex()
        try persist()
    }

    /// Owner approval for one imported skill, macro or other record.
    func approveRecord(id: UUID) throws -> MemoryRecord {
        guard let index = records.firstIndex(where: { $0.id == id }) else {
            throw MemoryStoreError.notFound(id)
        }
        guard !records[index].approvedForUse else { return records[index] }
        records[index].approvedForUse = true
        records[index].updatedAt = now()
        try persist()
        return records[index]
    }

    /// Moves one chosen record from Experimental to Production after a check passes.
    /// `check` returns nil on success or a failure reason. Nothing changes when it fails.
    @discardableResult
    func promote(recordID: UUID, check: (MemoryRecord) -> String?) throws -> MemoryRecord {
        guard let index = records.firstIndex(where: { $0.id == recordID }) else {
            throw MemoryStoreError.notFound(recordID)
        }
        guard records[index].profile == KnowledgeProfile.experimentalID else {
            throw MemoryStoreError.promotionCheckFailed("only Experimental records can be promoted")
        }
        if let reason = check(records[index]) {
            throw MemoryStoreError.promotionCheckFailed(reason)
        }
        let previous = records[index]
        let nextVersion = (previous.history.map(\.version).max() ?? 0) + 1
        records[index].history.append(KnowledgeRecordRevision(
            version: nextVersion, profile: previous.profile, title: previous.title,
            text: previous.text, tags: previous.tags, savedAt: now(),
            reason: "promoted from Experimental to Production"))
        records[index].profile = KnowledgeProfile.productionID
        records[index].updatedAt = now()
        rebuildIndex()
        try persist()
        return records[index]
    }

    /// Adds a custom profile from an archive without touching built-ins or records.
    func mergeProfile(_ profile: KnowledgeProfile) {
        ensureBuiltInProfiles()
        guard !profiles.contains(where: { $0.id == profile.id }) else { return }
        profiles.append(KnowledgeProfile(id: profile.id, name: profile.name, kind: .custom,
                                         createdAt: profile.createdAt, updatedAt: now(),
                                         copiedFrom: profile.copiedFrom))
    }

    /// Replaces all records (used by restore/replace import). Profiles stay valid.
    func replaceRecords(_ incoming: [MemoryRecord]) throws {
        ensureBuiltInProfiles()
        for record in incoming { try record.validate() }
        records = incoming
        rebuildIndex()
        try persist()
    }
}
