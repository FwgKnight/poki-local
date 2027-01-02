import Foundation

// Turn 14 backups: schedule, pre-upgrade, named checkpoints, retention and rollback.
// Source only, IMPLEMENTED_UNVERIFIED. Uses LocalKnowledgeArchive backups and LocalMemoryStore.

enum KnowledgeBackupKind: String, Codable, Sendable {
    case automatic
    case preUpgrade = "pre_upgrade"
    case checkpoint
    case safety
}

struct KnowledgeBackupInfo: Codable, Equatable, Sendable {
    let path: String
    let name: String
    let kind: KnowledgeBackupKind
    let createdAt: Date
    let bytes: Int
}

protocol KnowledgeFileIO: AnyObject {
    func read(_ path: String) throws -> Data?
    func write(_ path: String, data: Data) throws
    func delete(_ path: String) throws
    func list(_ prefix: String) throws -> [String]
}

final class InMemoryKnowledgeFileIO: KnowledgeFileIO {
    var files: [String: Data] = [:]
    private(set) var writeCount = 0
    private(set) var deleteCount = 0

    init(files: [String: Data] = [:]) { self.files = files }

    func read(_ path: String) throws -> Data? { files[path] }
    func write(_ path: String, data: Data) throws { files[path] = data; writeCount += 1 }
    func delete(_ path: String) throws { files.removeValue(forKey: path); deleteCount += 1 }
    func list(_ prefix: String) throws -> [String] { files.keys.filter { $0.hasPrefix(prefix) }.sorted() }
}

final class FileKnowledgeFileIO: KnowledgeFileIO {
    let root: URL
    init(root: URL) { self.root = root }

    private func url(_ path: String) throws -> URL {
        guard !path.contains(".."), !path.hasPrefix("/") else {
            throw KnowledgeArchiveError.fileIO("invalid backup path")
        }
        return root.appendingPathComponent(path)
    }
    func read(_ path: String) throws -> Data? {
        let target = try url(path)
        return FileManager.default.fileExists(atPath: target.path) ? try Data(contentsOf: target) : nil
    }
    func write(_ path: String, data: Data) throws {
        let target = try url(path)
        try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: target, options: .atomic)
    }
    func delete(_ path: String) throws {
        let target = try url(path)
        if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
    }
    func list(_ prefix: String) throws -> [String] {
        guard FileManager.default.fileExists(atPath: root.path) else { return [] }
        var out: [String] = []
        let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey])
        while let item = enumerator?.nextObject() as? URL {
            let relative = item.path.replacingOccurrences(of: root.path + "/", with: "")
            if relative.hasPrefix(prefix) { out.append(relative) }
        }
        return out.sorted()
    }
}

final class LocalKnowledgeBackupManager {
    static let backupsPrefix = "backups/"
    static let checkpointsPrefix = "checkpoints/"
    static let schedulePath = "backup-schedule.json"
    static let defaultIntervalSeconds: TimeInterval = 24 * 3600

    private struct Schedule: Codable {
        var lastAutomaticAt: Date?
        var lastUpgradeFrom: String?
        var lastUpgradeTo: String?
    }

    let files: KnowledgeFileIO
    let build: String
    let platform: String
    let retention: Int
    let interval: TimeInterval
    private let now: () -> Date

    init(files: KnowledgeFileIO, build: String = "unknown", platform: String = "ios",
         retention: Int = 10, interval: TimeInterval = LocalKnowledgeBackupManager.defaultIntervalSeconds,
         now: @escaping () -> Date = { Date() }) {
        self.files = files
        self.build = build
        self.platform = platform
        self.retention = max(1, retention)
        self.interval = interval
        self.now = now
    }

    private func stamp(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: date).replacingOccurrences(of: ":", with: "").replacingOccurrences(of: "-", with: "")
    }

    private func loadSchedule() -> Schedule {
        guard let data = try? files.read(Self.schedulePath), let data,
              let schedule = try? JSONDecoder().decode(Schedule.self, from: data) else { return Schedule() }
        return schedule
    }

    private func saveSchedule(_ schedule: Schedule) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        try files.write(Self.schedulePath, data: try encoder.encode(schedule))
    }

    private func archive(store: LocalMemoryStore) throws -> Data {
        try LocalKnowledgeArchive.export(store: store, selection: .all, build: build, platform: platform, now: now())
    }

    /// Automatic local backup on the schedule (default once every 24 hours). Returns path or nil
    /// when not due yet.
    @discardableResult
    func automaticBackupIfDue(store: LocalMemoryStore, force: Bool = false) throws -> String? {
        let timestamp = now()
        var schedule = loadSchedule()
        if !force, let last = schedule.lastAutomaticAt, timestamp.timeIntervalSince(last) < interval {
            return nil
        }
        let path = Self.backupsPrefix + "auto-" + stamp(timestamp) + ".zip"
        try files.write(path, data: try archive(store: store))
        schedule.lastAutomaticAt = timestamp
        try saveSchedule(schedule)
        try pruneRetention()
        return path
    }

    /// One backup before each upgrade. Always written; old automatic/upgrade backups are pruned
    /// by retention, named checkpoints are kept.
    @discardableResult
    func backupBeforeUpgrade(store: LocalMemoryStore, fromVersion: String, toVersion: String) throws -> String {
        let timestamp = now()
        let safeFrom = sanitize(fromVersion)
        let safeTo = sanitize(toVersion)
        let path = Self.backupsPrefix + "pre-upgrade-" + safeFrom + "-to-" + safeTo + ".zip"
        try files.write(path, data: try archive(store: store))
        var schedule = loadSchedule()
        schedule.lastUpgradeFrom = fromVersion
        schedule.lastUpgradeTo = toVersion
        try saveSchedule(schedule)
        try pruneRetention()
        return path
    }

    /// Named manual checkpoint. Kept regardless of automatic retention count.
    @discardableResult
    func createCheckpoint(store: LocalMemoryStore, name: String) throws -> String {
        let safe = sanitize(name)
        guard !safe.isEmpty else { throw KnowledgeArchiveError.backupInvalidName }
        let path = Self.checkpointsPrefix + safe + ".zip"
        try files.write(path, data: try archive(store: store))
        return path
    }

    private func sanitize(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-")
        let cleaned = String(name.trimmingCharacters(in: .whitespacesAndNewlines).map { allowed.contains($0) ? $0 : "_" })
        return cleaned.replacingOccurrences(of: "..", with: "_")
    }

    func listBackups() throws -> [KnowledgeBackupInfo] {
        var infos: [KnowledgeBackupInfo] = []
        for (prefix, kind) in [(Self.checkpointsPrefix, KnowledgeBackupKind.checkpoint),
                               ("backups/auto-", KnowledgeBackupKind.automatic),
                               ("backups/pre-upgrade-", KnowledgeBackupKind.preUpgrade),
                               (Self.checkpointsPrefix + "pre-restore-", KnowledgeBackupKind.safety),
                               ("backups/safety-", KnowledgeBackupKind.safety)] {
            for path in try files.list(prefix) where path.hasSuffix(".zip") {
                guard let data = try files.read(path), let data else { continue }
                let infoKind: KnowledgeBackupKind
                if kind == .checkpoint && path.hasPrefix(Self.checkpointsPrefix + "pre-restore-") { infoKind = .safety }
                else if kind == .checkpoint && path.contains("pre-restore-") { infoKind = .safety }
                else { infoKind = kind }
                let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
                infos.append(KnowledgeBackupInfo(path: path, name: name, kind: infoKind, createdAt: now(), bytes: data.count))
            }
        }
        // De-duplicate by path and sort newest first.
        var seen = Set<String>()
        let unique = infos.filter { seen.insert($0.path).inserted }
        return unique.sorted { lhs, rhs in
            if lhs.createdAt != rhs.createdAt { return lhs.createdAt > rhs.createdAt }
            return lhs.path > rhs.path
        }
    }

    /// Keeps the newest `retention` automatic and pre-upgrade backups. Named checkpoints are kept.
    func pruneRetention() throws {
        let automaticAndUpgrade = try listBackups().filter { $0.kind == .automatic || $0.kind == .preUpgrade }
        guard automaticAndUpgrade.count > retention else { return }
        for info in automaticAndUpgrade.dropFirst(retention) {
            try files.delete(info.path)
        }
    }

    private func dataForBackup(named name: String) throws -> Data {
        let candidates = try files.list(Self.checkpointsPrefix) + (try files.list(Self.backupsPrefix))
        let match = candidates.first { path in
            URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent == name || path == name
        }
        guard let path = match, let data = try files.read(path), let data else {
            throw KnowledgeArchiveError.backupNotFound(name)
        }
        return data
    }

    /// Restores a named checkpoint or an automatic/pre-upgrade backup into the store (replace mode).
    /// A safety checkpoint of the current state is written first, so rollback itself can be undone.
    @discardableResult
    func restoreNamed(_ name: String, into store: LocalMemoryStore) throws -> KnowledgeImportReport {
        let data = try dataForBackup(named: name)
        let safety = Self.checkpointsPrefix + "pre-restore-" + stamp(now()) + ".zip"
        try files.write(safety, data: try archive(store: store))
        return try LocalKnowledgeArchive.restore(into: store, data: data, mode: .replace, selection: .all,
                                                 allowCrossProfileImport: true)
    }

    func rollback(to name: String, into store: LocalMemoryStore) throws -> KnowledgeImportReport {
        try restoreNamed(name, into: store)
    }

    /// Deletes an old automatic/pre-upgrade backup or a safety checkpoint; named manual checkpoints
    /// can be removed only with `allowNamedCheckpoint`.
    func deleteBackup(named name: String, allowNamedCheckpoint: Bool = false) throws {
        let candidates = try files.list(Self.checkpointsPrefix) + (try files.list(Self.backupsPrefix))
        guard let path = candidates.first(where: {
            URL(fileURLWithPath: $0).deletingPathExtension().lastPathComponent == name || $0 == name
        }) else { throw KnowledgeArchiveError.backupNotFound(name) }
        if path.hasPrefix(Self.checkpointsPrefix), !path.contains("pre-restore-"), !allowNamedCheckpoint {
            throw KnowledgeArchiveError.backupInvalidName
        }
        try files.delete(path)
    }
}
