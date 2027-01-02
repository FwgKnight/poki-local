import Foundation

// Turn 21, section 12: adaptive skills persisted in the existing knowledge store.
// Skills use the store's own `.skill` kind. The record text is versioned JSON with the
// skill, its compatibility and its own revision history. No second store is added.

enum AdaptiveSkillStoreError: Error, Equatable {
    case notFound(String)
    case invalidSkill(String)
    case corruptRecord(String)
    case versionNotFound(skillID: String, version: Int)
    case inactiveProfile(String)
}

/// One saved skill revision. Rollback restores a snapshot and keeps the newer snapshot here.
struct AdaptiveSkillStoredRevision: Codable, Equatable, Sendable {
    let version: Int
    let compatibility: AdaptiveSkillCompatibility
    let skill: AdaptiveSkill
    let savedAt: Date
    let reason: String
}

/// Versioned payload stored as the text of one `.skill` knowledge record.
struct AdaptiveSkillStoredPayload: Codable, Equatable, Sendable {
    static let currentFormat = "poki.adaptive-skill.v1"

    let format: String
    var skill: AdaptiveSkill
    var revisions: [AdaptiveSkillStoredRevision]

    init(format: String = AdaptiveSkillStoredPayload.currentFormat,
         skill: AdaptiveSkill,
         revisions: [AdaptiveSkillStoredRevision] = []) {
        self.format = format
        self.skill = skill
        self.revisions = revisions
    }

    var compatibility: AdaptiveSkillCompatibility { skill.compatibility }

    enum CodingKeys: String, CodingKey { case format, skill, revisions }

    /// Older payloads decode with the current format and no revision history yet.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        format = try c.decodeIfPresent(String.self, forKey: .format) ?? Self.currentFormat
        skill = try c.decode(AdaptiveSkill.self, forKey: .skill)
        revisions = try c.decodeIfPresent([AdaptiveSkillStoredRevision].self, forKey: .revisions) ?? []
    }
}

/// Saves adaptive skills as `.skill` records in LocalMemoryStore so they survive restarts and
/// app upgrades through the existing versioned knowledge file. Analysis stays local.
final class LocalAdaptiveSkillStore {
    static let adaptiveTag = "adaptive-skill"

    private let store: LocalMemoryStore
    private let now: () -> Date

    init(store: LocalMemoryStore, now: @escaping () -> Date = { Date() }) {
        self.store = store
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

    private func decode(_ record: MemoryRecord) throws -> AdaptiveSkillStoredPayload? {
        guard record.kind == .skill, record.tags.contains(Self.adaptiveTag) else { return nil }
        do {
            let payload = try Self.decoder().decode(AdaptiveSkillStoredPayload.self, from: Data(record.text.utf8))
            guard payload.format == AdaptiveSkillStoredPayload.currentFormat else {
                throw AdaptiveSkillStoreError.corruptRecord("unsupported skill payload format \(payload.format)")
            }
            return payload
        } catch let error as AdaptiveSkillStoreError {
            throw error
        } catch {
            throw AdaptiveSkillStoreError.corruptRecord("record \(record.id.uuidString) is not a readable skill")
        }
    }

    private func recordAndPayload(skillID: String, profile: String?) throws -> (MemoryRecord, AdaptiveSkillStoredPayload)? {
        for record in store.records where record.kind == .skill && record.tags.contains(Self.adaptiveTag) {
            if let profile, record.profile != profile { continue }
            guard let payload = try decode(record) else { continue }
            if payload.skill.id == skillID { return (record, payload) }
        }
        return nil
    }

    /// Saves a skill. A different skill version appends the previous skill to the revision
    /// history. The record keeps its id, profile, approval and creation time.
    @discardableResult
    func save(_ skill: AdaptiveSkill, profile: String? = nil, reason: String = "saved") throws -> AdaptiveSkillStoredPayload {
        let validation = skill.validate()
        guard validation.isEmpty else {
            throw AdaptiveSkillStoreError.invalidSkill(validation.joined(separator: "; "))
        }
        let timestamp = now()
        if let (record, var payload) = try recordAndPayload(skillID: skill.id, profile: profile) {
            if payload.skill.version != skill.version {
                payload.revisions.append(AdaptiveSkillStoredRevision(
                    version: payload.skill.version, compatibility: payload.skill.compatibility,
                    skill: payload.skill, savedAt: timestamp,
                    reason: "replaced by version \(skill.version): \(reason)"))
            }
            payload.skill = skill
            let data = try Self.encoder().encode(payload)
            guard let text = String(data: data, encoding: .utf8) else {
                throw AdaptiveSkillStoreError.corruptRecord("cannot encode skill \(skill.id)")
            }
            var tags = record.tags
            if !tags.contains(Self.adaptiveTag) { tags.append(Self.adaptiveTag) }
            if !tags.contains(skill.appBundleID.lowercased()) { tags.append(skill.appBundleID.lowercased()) }
            _ = try store.update(id: record.id) {
                $0.title = skill.name
                $0.text = text
                $0.tags = tags
                $0.appBundleID = skill.appBundleID
                $0.importance = max(0.1, min(2.0, skill.confidence + 1.0))
            }
            return payload
        }

        let targetProfile = profile ?? store.activeProfile.id
        guard store.profile(id: targetProfile) != nil else {
            throw AdaptiveSkillStoreError.inactiveProfile(targetProfile)
        }
        let payload = AdaptiveSkillStoredPayload(skill: skill)
        let data = try Self.encoder().encode(payload)
        guard let text = String(data: data, encoding: .utf8) else {
            throw AdaptiveSkillStoreError.corruptRecord("cannot encode skill \(skill.id)")
        }
        _ = try store.add(kind: .skill, title: skill.name, text: text,
                          tags: [Self.adaptiveTag, skill.appBundleID.lowercased()],
                          appBundleID: skill.appBundleID,
                          importance: max(0.1, min(2.0, skill.confidence + 1.0)),
                          profile: targetProfile, platform: "ios")
        return payload
    }

    /// Loads the latest saved version of one skill. Returns nil when no record matches.
    func load(id: String, profile: String? = nil) throws -> AdaptiveSkill? {
        try recordAndPayload(skillID: id, profile: profile)?.1.skill
    }

    /// Loads all adaptive skills saved in the selected profile.
    func loadAll(profile: String? = nil) throws -> [AdaptiveSkill] {
        var output: [AdaptiveSkill] = []
        for record in store.records where record.kind == .skill && record.tags.contains(Self.adaptiveTag) {
            if let profile, record.profile != profile { continue }
            if record.disabled { continue }
            if let payload = try decode(record) { output.append(payload.skill) }
        }
        return output.sorted { $0.id == $1.id ? $0.version > $1.version : $0.id < $1.id }
    }

    /// Returns the saved revision history for one skill, oldest first.
    func revisions(id: String, profile: String? = nil) throws -> [AdaptiveSkillStoredRevision] {
        try recordAndPayload(skillID: id, profile: profile)?.1.revisions ?? []
    }

    /// Restores an older skill version and keeps the version it replaced in history.
    /// The record id and profile stay the same, so rollback never drops the skill.
    @discardableResult
    func rollback(id: String, toVersion version: Int, profile: String? = nil,
                  reason: String = "rollback") throws -> AdaptiveSkill {
        guard let (record, var payload) = try recordAndPayload(skillID: id, profile: profile) else {
            throw AdaptiveSkillStoreError.notFound(id)
        }
        let target: AdaptiveSkill
        if payload.skill.version == version {
            target = payload.skill
        } else if let saved = payload.revisions.last(where: { $0.skill.version == version }) {
            target = saved.skill
        } else {
            throw AdaptiveSkillStoreError.versionNotFound(skillID: id, version: version)
        }
        if payload.skill.version != target.version {
            payload.revisions.append(AdaptiveSkillStoredRevision(
                version: payload.skill.version, compatibility: payload.skill.compatibility,
                skill: payload.skill, savedAt: now(),
                reason: "replaced by rollback to version \(version): \(reason)"))
        }
        payload.skill = target
        let data = try Self.encoder().encode(payload)
        guard let text = String(data: data, encoding: .utf8) else {
            throw AdaptiveSkillStoreError.corruptRecord("cannot encode rollback for \(id)")
        }
        _ = try store.update(id: record.id) { $0.text = text }
        return target
    }
}
