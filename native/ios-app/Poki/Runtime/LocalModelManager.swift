import CryptoKit
import Foundation

// MARK: Catalog (Phase 6)

/// Compatibility labels from the charter. These are estimates or labels, never runtime proof.
enum ModelCompatibilityLabel: String, Codable, CaseIterable, Sendable {
    case testedOnDevice = "tested_on_device"
    case likely
    case limited
    case notRecommended = "not_recommended"
    case unsupported
    case unknown
}

/// Theoretical means no device or simulator run; verified means real run evidence exists.
enum ModelEvidenceLevel: String, Codable, Sendable {
    case theoretical
    case verifiedOnSimulator = "verified_on_simulator"
    case verifiedOnDevice = "verified_on_device"
}

enum ModelRequiredCapability: String, Sendable {
    case chat
    case toolCalling
    case vision
    case math
    case structuredOutput
}

struct ModelCapabilityFlags: Codable, Equatable, Sendable {
    let chat: Bool?
    let toolCalling: Bool?
    let vision: Bool?
    let math: Bool?
    let structuredOutput: Bool?

    init(chat: Bool? = nil, toolCalling: Bool? = nil, vision: Bool? = nil, math: Bool? = nil, structuredOutput: Bool? = nil) {
        self.chat = chat
        self.toolCalling = toolCalling
        self.vision = vision
        self.math = math
        self.structuredOutput = structuredOutput
    }

    /// nil means unknown, not supported. Unknown never passes a required capability filter.
    func supports(_ capability: ModelRequiredCapability) -> Bool? {
        switch capability {
        case .chat: return chat
        case .toolCalling: return toolCalling
        case .vision: return vision
        case .math: return math
        case .structuredOutput: return structuredOutput
        }
    }
}

struct ModelMemoryEstimate: Codable, Equatable, Sendable {
    let weightsBytes: Int64
    let kvCacheBytesPerToken: Int64?
    let runtimeOverheadBytes: Int64?
    let safetyMarginBytes: Int64?

    init(weightsBytes: Int64, kvCacheBytesPerToken: Int64? = nil,
         runtimeOverheadBytes: Int64? = nil, safetyMarginBytes: Int64? = nil) {
        self.weightsBytes = weightsBytes
        self.kvCacheBytesPerToken = kvCacheBytesPerToken
        self.runtimeOverheadBytes = runtimeOverheadBytes
        self.safetyMarginBytes = safetyMarginBytes
    }

    /// nil when the KV cost is unknown; no number is guessed.
    func estimatedResidentBytes(contextTokens: Int) -> Int64? {
        guard contextTokens > 0, let kv = kvCacheBytesPerToken, kv >= 0 else { return nil }
        let kvCost = kv.multipliedReportingOverflow(by: Int64(contextTokens))
        guard !kvCost.overflow else { return nil }
        var total = weightsBytes
        for part in [kvCost.partialValue, runtimeOverheadBytes ?? 0, safetyMarginBytes ?? 0] {
            let sum = total.addingReportingOverflow(part)
            guard !sum.overflow else { return nil }
            total = sum.partialValue
        }
        return total
    }
}

struct LocalModelCatalogFile: Codable, Equatable, Sendable {
    let name: String
    let sizeBytes: Int64
    /// SHA-256 hex when the catalog has a trusted hash. nil means size check only.
    let sha256: String?

    func validate() -> [String] {
        var errors: [String] = []
        if !LocalModelNames.isSafe(name) { errors.append("unsafe file name: \(name)") }
        if sizeBytes < 0 { errors.append("negative file size: \(name)") }
        if let sha256 {
            if sha256.count != 64 || !sha256.allSatisfy({ $0.isHexDigit }) {
                errors.append("malformed sha256 for \(name)")
            }
        }
        return errors
    }
}

struct LocalModelCatalogEntry: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let id: String
    let family: String
    let revision: String
    let format: String
    let quantization: String
    let parameters: String?
    let license: String?
    let source: String?
    let sizeBytes: Int64
    let contextLimit: Int
    let roles: [String]
    let compatibility: ModelCompatibilityLabel
    let measured: Bool
    let files: [LocalModelCatalogFile]
    var capabilities: ModelCapabilityFlags? = nil
    var memoryEstimate: ModelMemoryEstimate? = nil
    var evidence: ModelEvidenceLevel? = nil

    var resolvedEvidence: ModelEvidenceLevel {
        if let evidence { return evidence }
        return compatibility == .testedOnDevice && measured ? .verifiedOnDevice : .theoretical
    }

    func validate() -> [String] {
        var errors: [String] = []
        if schemaVersion != 1 { errors.append("unsupported entry schemaVersion \(schemaVersion)") }
        if !LocalModelNames.isSafe(id) { errors.append("unsafe model id: \(id)") }
        if !LocalModelNames.isSafe(revision) { errors.append("unsafe revision: \(revision)") }
        if format != "mlx" && format != "gguf" { errors.append("unsupported format: \(format)") }
        if contextLimit < 1 { errors.append("contextLimit must be positive") }
        if files.isEmpty { errors.append("entry has no files") }
        if compatibility == .testedOnDevice && !measured {
            errors.append("tested_on_device requires measured evidence")
        }
        if evidence == .verifiedOnDevice && !measured {
            errors.append("verified_on_device requires measured evidence")
        }
        if let estimate = memoryEstimate {
            if estimate.weightsBytes < 0 { errors.append("negative memory weightsBytes") }
            if estimate.weightsBytes != sizeBytes {
                errors.append("memoryEstimate.weightsBytes must match sizeBytes")
            }
            if let kv = estimate.kvCacheBytesPerToken, kv < 0 { errors.append("negative kvCacheBytesPerToken") }
        }
        for file in files { errors.append(contentsOf: file.validate()) }
        let total = files.reduce(Int64(0)) { $0 + $1.sizeBytes }
        if !files.isEmpty && total != sizeBytes {
            errors.append("sizeBytes \(sizeBytes) does not match file total \(total)")
        }
        let names = files.map(\.name)
        if Set(names).count != names.count { errors.append("duplicate file names") }
        return errors
    }
}

struct LocalModelCatalogRecord: Codable, Equatable, Sendable {
    let schemaVersion: Int
    let version: String
    let generatedAt: String
    let entries: [LocalModelCatalogEntry]

    func entry(id: String) -> LocalModelCatalogEntry? { entries.first { $0.id == id } }

    func validate() -> [String] {
        var errors: [String] = []
        if schemaVersion != 1 { errors.append("unsupported catalog schemaVersion \(schemaVersion)") }
        if version.isEmpty { errors.append("catalog version is empty") }
        let ids = entries.map(\.id)
        if Set(ids).count != ids.count { errors.append("duplicate model ids") }
        for entry in entries {
            errors.append(contentsOf: entry.validate().map { "\(entry.id): \($0)" })
        }
        return errors
    }

    /// Built-in catalog. Sizes are the documented approximate weight sizes; hashes are not
    /// invented here, so those entries use size checks until a trusted hash is added.
    static let current = LocalModelCatalogRecord(
        schemaVersion: 1,
        version: "2027-01-02.1",
        generatedAt: "2027-01-02",
        entries: [
            LocalModelCatalogEntry(
                schemaVersion: 1, id: "qwen3-1.7b", family: "Qwen 3",
                revision: "3b1b1768f8f8cf8351c712464f906e86c2b8269e",
                format: "mlx", quantization: "4bit", parameters: "1.7B", license: "Apache-2.0",
                source: "mlx-community/Qwen3-1.7B-4bit", sizeBytes: 968_000_000, contextLimit: 4_096,
                roles: ["chat", "decisions"], compatibility: .likely, measured: false,
                files: [
                    LocalModelCatalogFile(name: "config.json", sizeBytes: 0, sha256: nil),
                    LocalModelCatalogFile(name: "model.safetensors", sizeBytes: 968_000_000, sha256: nil)
                ],
                capabilities: ModelCapabilityFlags(chat: true),
                memoryEstimate: ModelMemoryEstimate(weightsBytes: 968_000_000),
                evidence: .theoretical),
            LocalModelCatalogEntry(
                schemaVersion: 1, id: "qwen35-2b", family: "Qwen 3.5",
                revision: "674aaa7240b91e8012fcad5d791b7dfe5ba90207",
                format: "mlx", quantization: "4bit", parameters: "2B", license: "Apache-2.0",
                source: "mlx-community/Qwen3.5-2B-4bit", sizeBytes: 1_720_000_000, contextLimit: 4_096,
                roles: ["chat", "decisions"], compatibility: .likely, measured: false,
                files: [
                    LocalModelCatalogFile(name: "config.json", sizeBytes: 0, sha256: nil),
                    LocalModelCatalogFile(name: "model.safetensors", sizeBytes: 1_720_000_000, sha256: nil)
                ],
                capabilities: ModelCapabilityFlags(chat: true),
                memoryEstimate: ModelMemoryEstimate(weightsBytes: 1_720_000_000),
                evidence: .theoretical)
        ])
}

enum LocalModelNames {
    static func isSafe(_ value: String) -> Bool {
        if value.isEmpty || value.count > 160 { return false }
        if value.contains("/") || value.contains("\\") || value.contains("..") || value.contains("\0") { return false }
        return value.allSatisfy { $0.isLetter || $0.isNumber || "-_.@".contains($0) }
    }
}

// MARK: Catalog filters and deterministic routing (source only, no default behaviour change)

struct LocalModelCatalogFilter: Equatable, Sendable {
    var format: String? = nil
    var quantization: String? = nil
    var role: String? = nil
    var family: String? = nil
    var license: String? = nil
    var maxSizeBytes: Int64? = nil
    var minContextLimit: Int? = nil
    var capability: ModelRequiredCapability? = nil
    var compatibility: Set<ModelCompatibilityLabel>? = nil
    var evidence: ModelEvidenceLevel? = nil
    var excludeUnsupported: Bool = true
    var maxEstimatedResidentBytes: Int64? = nil
    var contextTokens: Int = 2_048

    init() {}

    func matches(_ entry: LocalModelCatalogEntry) -> Bool {
        if let format, entry.format != format { return false }
        if let quantization, entry.quantization != quantization { return false }
        if let role, !entry.roles.contains(role) { return false }
        if let family, entry.family != family { return false }
        if let license, entry.license != license { return false }
        if let maxSizeBytes, entry.sizeBytes > maxSizeBytes { return false }
        if let minContextLimit, entry.contextLimit < minContextLimit { return false }
        if let capability, entry.capabilities?.supports(capability) != true { return false }
        if let compatibility, !compatibility.contains(entry.compatibility) { return false }
        if excludeUnsupported && entry.compatibility == .unsupported { return false }
        if let evidence, entry.resolvedEvidence != evidence { return false }
        if let maxEstimatedResidentBytes {
            guard let estimate = entry.memoryEstimate?.estimatedResidentBytes(contextTokens: contextTokens),
                  estimate <= maxEstimatedResidentBytes else { return false }
        }
        return true
    }
}

extension LocalModelCatalogEntry {
    fileprivate var evidenceRank: Int {
        switch resolvedEvidence {
        case .verifiedOnDevice: return 3
        case .verifiedOnSimulator: return 2
        case .theoretical: return 1
        }
    }

    fileprivate var compatibilityRank: Int {
        switch compatibility {
        case .testedOnDevice: return 5
        case .likely: return 4
        case .limited: return 3
        case .unknown: return 2
        case .notRecommended: return 1
        case .unsupported: return 0
        }
    }
}

extension LocalModelCatalogRecord {
    func filtered(by filter: LocalModelCatalogFilter) -> [LocalModelCatalogEntry] {
        entries.filter { filter.matches($0) }
    }

    /// Deterministic order: verified evidence first, then compatibility label, then smaller size, then id.
    /// No remote fallback is offered. A model is only "verified" when its record has measured evidence.
    func routingOrder(for role: String, filter: LocalModelCatalogFilter = LocalModelCatalogFilter(),
                      contextTokens: Int = 2_048) -> [LocalModelCatalogEntry] {
        var active = filter
        active.role = role
        active.contextTokens = contextTokens
        return entries.filter { active.matches($0) }.sorted { lhs, rhs in
            if lhs.evidenceRank != rhs.evidenceRank { return lhs.evidenceRank > rhs.evidenceRank }
            if lhs.compatibilityRank != rhs.compatibilityRank { return lhs.compatibilityRank > rhs.compatibilityRank }
            if lhs.sizeBytes != rhs.sizeBytes { return lhs.sizeBytes < rhs.sizeBytes }
            return lhs.id < rhs.id
        }
    }
}

// MARK: File system and download source boundaries

protocol ModelFileSystem: AnyObject {
    func exists(_ path: String) -> Bool
    func isDirectory(_ path: String) -> Bool
    func contentsOfDirectory(_ path: String) -> [String]
    func fileSize(_ path: String) -> Int64?
    func readData(_ path: String) throws -> Data
    func writeData(_ data: Data, to path: String, append: Bool) throws
    func createDirectory(_ path: String) throws
    func removeItem(_ path: String) throws
    func moveItem(_ from: String, to: String) throws
    func sha256(_ path: String) throws -> String
}

/// Production file system. It is not used by the pure tests and needs a device or simulator run.
final class LocalFileSystem: ModelFileSystem {
    private let manager = FileManager.default

    func exists(_ path: String) -> Bool { manager.fileExists(atPath: path) }
    func isDirectory(_ path: String) -> Bool {
        var isDir: ObjCBool = false
        return manager.fileExists(atPath: path, isDirectory: &isDir) && isDir.boolValue
    }
    func contentsOfDirectory(_ path: String) -> [String] {
        (try? manager.contentsOfDirectory(atPath: path)) ?? []
    }
    func fileSize(_ path: String) -> Int64? {
        guard let attrs = try? manager.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else { return nil }
        return size.int64Value
    }
    func readData(_ path: String) throws -> Data { try Data(contentsOf: URL(fileURLWithPath: path)) }
    func writeData(_ data: Data, to path: String, append: Bool) throws {
        let url = URL(fileURLWithPath: path)
        if append, manager.fileExists(atPath: path) {
            let handle = try FileHandle(forWritingTo: url)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: url, options: .atomic)
        }
    }
    func createDirectory(_ path: String) throws {
        try manager.createDirectory(atPath: path, withIntermediateDirectories: true)
    }
    func removeItem(_ path: String) throws {
        if manager.fileExists(atPath: path) { try manager.removeItem(atPath: path) }
    }
    func moveItem(_ from: String, to: String) throws {
        if manager.fileExists(atPath: to) { try manager.removeItem(atPath: to) }
        try manager.moveItem(atPath: from, toPath: to)
    }
    func sha256(_ path: String) throws -> String {
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

struct ModelDownloadChunk: Equatable {
    let bytes: Data
    let totalSize: Int64?
    let supportsRange: Bool
    let complete: Bool
}

/// One HTTP range request against the model source. Production adapters use the system HTTP
/// client; tests use a fake source that can fail, pause and ignore range requests.
protocol ModelDownloadSource: AnyObject {
    func fetch(entry: LocalModelCatalogEntry, file: LocalModelCatalogFile, offset: Int64) throws -> ModelDownloadChunk
}

// MARK: Installed model manifest

struct InstalledModelFile: Codable, Equatable {
    let name: String
    let sizeBytes: Int64
    let sha256: String
    let hashVerified: Bool
}

struct InstalledModelManifest: Codable, Equatable {
    let schemaVersion: Int
    let id: String
    let revision: String
    let format: String
    let catalogVersion: String
    let files: [InstalledModelFile]
    let totalBytes: Int64
    let installedAt: String
}

struct InstalledModel: Equatable {
    let manifest: InstalledModelManifest
    /// Real bytes on the file system, not the catalog estimate.
    let storageBytes: Int64
    let directory: String
}

// MARK: Download queue

enum LocalModelDownloadState: Equatable {
    case queued
    case downloading(completedBytes: Int64, totalBytes: Int64)
    case paused(completedBytes: Int64, totalBytes: Int64)
    case failed(String)
    case installing
    case installed
}

struct LocalModelDownloadJob: Equatable {
    let modelID: String
    let revision: String
    var state: LocalModelDownloadState
    var attempts: Int
}

enum LocalModelManagerError: Error, Equatable {
    case unknownModel(String)
    case invalidModel(String)
    case revisionMismatch(expected: String, got: String)
    case unsafeName(String)
    case noFiles
    case httpStatus(Int)
    case sizeMismatch(file: String, expected: Int64, got: Int64)
    case hashMismatch(file: String)
    case downloadFailed(String)
    case paused
    case notInstalled(String)
    case verificationFailed(String)
    case alreadyInstalled(String)
}

/// Rule-only model manager. It works through `ModelFileSystem` and `ModelDownloadSource` so every
/// rule is unit-testable without a device or network. A model is never listed as installed until
/// all files verify and the completion marker exists.
final class LocalModelManager {
    let catalog: LocalModelCatalogRecord
    let root: String
    let fs: ModelFileSystem
    let source: ModelDownloadSource
    private(set) var jobs: [LocalModelDownloadJob] = []
    private var pausedKeys = Set<String>()
    private var clock: () -> Date

    static let markerFileName = "complete.marker"
    static let manifestFileName = "manifest.json"

    init(catalog: LocalModelCatalogRecord, root: String, fs: ModelFileSystem, source: ModelDownloadSource,
         now: @escaping () -> Date = { Date() }) {
        self.catalog = catalog
        self.root = root
        self.fs = fs
        self.source = source
        self.clock = now
    }

    private var installedRoot: String { root + "/installed" }
    private var partialRoot: String { root + "/partial" }
    private var stagingRoot: String { root + "/staging" }

    private func key(id: String, revision: String) -> String { "\(id)@\(revision)" }
    private func installedDir(_ key: String) -> String { installedRoot + "/" + key }
    private func partialDir(_ key: String) -> String { partialRoot + "/" + key }
    private func stagingDir(_ key: String) -> String { stagingRoot + "/" + key }
    private func markerText(_ key: String) -> String { "complete:" + key }

    private func isoNow() -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.string(from: clock())
    }

    private func partialBytes(_ key: String) -> Int64 {
        let dir = partialDir(key)
        guard fs.exists(dir) else { return 0 }
        return fs.contentsOfDirectory(dir).reduce(Int64(0)) { $0 + (fs.fileSize(dir + "/" + $1) ?? 0) }
    }

    private func readManifest(_ key: String) -> InstalledModelManifest? {
        guard let data = try? fs.readData(installedDir(key) + "/" + Self.manifestFileName) else { return nil }
        return try? JSONDecoder().decode(InstalledModelManifest.self, from: data)
    }

    private func markerValid(_ key: String) -> Bool {
        guard let data = try? fs.readData(installedDir(key) + "/" + Self.markerFileName),
              let text = String(data: data, encoding: .utf8) else { return false }
        return text == markerText(key)
    }

    private func verifyFiles(directory: String, manifest: InstalledModelManifest) -> Bool {
        for file in manifest.files {
            let path = directory + "/" + file.name
            guard fs.exists(path), fs.fileSize(path) == file.sizeBytes else { return false }
            guard let actual = try? fs.sha256(path), actual == file.sha256 else { return false }
            if file.hashVerified == false {
                // A size-only file still needs a matching stored hash of what was written.
                if actual != file.sha256 { return false }
            }
        }
        return true
    }

    /// Lists installed models that have a valid marker and pass the size and hash check.
    func installedModels() -> [InstalledModel] {
        storefrontDirectories(installedRoot).compactMap { key in
            guard markerValid(key) else { return nil }
            guard let manifest = readManifest(key) else { return nil }
            let dir = installedDir(key)
            guard verifyFiles(directory: dir, manifest: manifest) else { return nil }
            let actual = manifest.files.reduce(Int64(0)) { $0 + (fs.fileSize(dir + "/" + $1.name) ?? 0) }
            guard actual == manifest.totalBytes else { return nil }
            return InstalledModel(manifest: manifest, storageBytes: actual, directory: dir)
        }
    }

    private func storefrontDirectories(_ path: String) -> [String] {
        guard fs.isDirectory(path) else { return [] }
        return fs.contentsOfDirectory(path).filter { fs.isDirectory(path + "/" + $0) }.sorted()
    }

    /// Real storage accounting: installed bytes plus kept partial download bytes.
    func storageUsage() -> (installedBytes: Int64, partialBytes: Int64, totalBytes: Int64) {
        let installed = installedModels().reduce(Int64(0)) { $0 + $1.storageBytes }
        let partial = storefrontDirectories(partialRoot).reduce(Int64(0)) { $0 + partialBytes($1) }
        return (installed, partial, installed + partial)
    }

    func isInstalled(modelID: String) -> Bool {
        installedModels().contains { $0.manifest.id == modelID }
    }

    func verifyInstalled(modelID: String, revision: String) -> Bool {
        let key = key(id: modelID, revision: revision)
        guard markerValid(key), let manifest = readManifest(key) else { return false }
        return verifyFiles(directory: installedDir(key), manifest: manifest)
    }

    // MARK: Queue and download

    @discardableResult
    func enqueue(modelID: String, revision: String? = nil) throws -> LocalModelDownloadJob {
        guard let entry = catalog.entry(id: modelID) else {
            throw LocalModelManagerError.unknownModel(modelID)
        }
        if let revision, revision != entry.revision {
            throw LocalModelManagerError.revisionMismatch(expected: entry.revision, got: revision)
        }
        let entryErrors = entry.validate()
        if !entryErrors.isEmpty { throw LocalModelManagerError.invalidModel(entryErrors.joined(separator: "; ")) }
        if isInstalled(modelID: modelID) {
            let installedJob = LocalModelDownloadJob(modelID: modelID, revision: entry.revision,
                                                     state: .installed, attempts: 0)
            if let index = jobs.firstIndex(where: { $0.modelID == modelID }) {
                jobs[index] = installedJob
            } else {
                jobs.append(installedJob)
            }
            return installedJob
        }
        if let index = jobs.firstIndex(where: { $0.modelID == modelID }) {
            return jobs[index]
        }
        let job = LocalModelDownloadJob(modelID: modelID, revision: entry.revision, state: .queued, attempts: 0)
        jobs.append(job)
        return job
    }

    func job(for modelID: String) -> LocalModelDownloadJob? { jobs.first { $0.modelID == modelID } }

    func pause(modelID: String) {
        guard let index = jobs.firstIndex(where: { $0.modelID == modelID }),
              let entry = catalog.entry(id: modelID) else { return }
        let key = key(id: modelID, revision: jobs[index].revision)
        pausedKeys.insert(key)
        let completed = partialBytes(key)
        if case .downloading = jobs[index].state {
            jobs[index].state = .paused(completedBytes: completed, totalBytes: entry.sizeBytes)
        } else if case .queued = jobs[index].state {
            jobs[index].state = .paused(completedBytes: completed, totalBytes: entry.sizeBytes)
        }
    }

    func resume(modelID: String) {
        guard let index = jobs.firstIndex(where: { $0.modelID == modelID }) else { return }
        let key = key(id: modelID, revision: jobs[index].revision)
        pausedKeys.remove(key)
        if case .paused = jobs[index].state {
            jobs[index].state = .queued
        }
    }

    /// Retries a failed job from the bytes already on disk.
    func retry(modelID: String) {
        guard let index = jobs.firstIndex(where: { $0.modelID == modelID }) else { return }
        let key = key(id: modelID, revision: jobs[index].revision)
        pausedKeys.remove(key)
        if case .failed = jobs[index].state {
            jobs[index].state = .queued
        }
    }

    /// Downloads every queued job in FIFO order. Stops at the first failure and reports it.
    @discardableResult
    func processQueue() throws -> [LocalModelDownloadJob] {
        var processed: [LocalModelDownloadJob] = []
        while let index = jobs.firstIndex(where: { $0.state == .queued }) {
            let modelID = jobs[index].modelID
            try run(modelID: modelID)
            if let job = job(for: modelID) { processed.append(job) }
        }
        return processed
    }

    /// Downloads one queued or retried job. Partial files are kept on failure and reused on resume.
    @discardableResult
    func run(modelID: String) throws -> LocalModelDownloadJob {
        guard let index = jobs.firstIndex(where: { $0.modelID == modelID }) else {
            throw LocalModelManagerError.unknownModel(modelID)
        }
        let revision = jobs[index].revision
        let key = key(id: modelID, revision: revision)
        guard let entry = catalog.entry(id: modelID) else {
            throw LocalModelManagerError.unknownModel(modelID)
        }
        switch jobs[index].state {
        case .paused: throw LocalModelManagerError.paused
        case .installed: return jobs[index]
        case .downloading, .installing: throw LocalModelManagerError.invalidModel("job already running")
        case .queued, .failed: break
        }
        pausedKeys.remove(key)
        jobs[index].attempts += 1
        jobs[index].state = .downloading(completedBytes: partialBytes(key), totalBytes: entry.sizeBytes)

        do {
            let partial = partialDir(key)
            try fs.createDirectory(partial)
            var installedFiles: [InstalledModelFile] = []
            for file in entry.files {
                let filePartial = partial + "/" + file.name
                var guarded = 0
                while true {
                    if file.sizeBytes == 0 {
                        try fs.writeData(Data(), to: filePartial, append: false)
                        break
                    }
                    let existing = fs.fileSize(filePartial) ?? 0
                    if existing == file.sizeBytes { break }
                    if pausedKeys.contains(key) {
                        jobs[index].state = .paused(completedBytes: partialBytes(key), totalBytes: entry.sizeBytes)
                        throw LocalModelManagerError.paused
                    }
                    let chunk: ModelDownloadChunk
                    do {
                        chunk = try source.fetch(entry: entry, file: file, offset: existing)
                    } catch {
                        throw LocalModelManagerError.downloadFailed(String(describing: error))
                    }
                    if let total = chunk.totalSize, total != file.sizeBytes {
                        throw LocalModelManagerError.sizeMismatch(file: file.name, expected: file.sizeBytes, got: total)
                    }
                    if existing > 0 && !chunk.supportsRange && !chunk.bytes.isEmpty {
                        // The source ignored the range offset: start this file again from zero.
                        try fs.writeData(chunk.bytes, to: filePartial, append: false)
                    } else if !chunk.bytes.isEmpty {
                        try fs.writeData(chunk.bytes, to: filePartial, append: existing > 0)
                    }
                    let nowSize = fs.fileSize(filePartial) ?? 0
                    let overall = partialBytes(key)
                    jobs[index].state = .downloading(completedBytes: overall, totalBytes: entry.sizeBytes)
                    if nowSize > file.sizeBytes {
                        throw LocalModelManagerError.sizeMismatch(file: file.name, expected: file.sizeBytes, got: nowSize)
                    }
                    if nowSize == file.sizeBytes { break }
                    if chunk.complete && nowSize < file.sizeBytes {
                        throw LocalModelManagerError.sizeMismatch(file: file.name, expected: file.sizeBytes, got: nowSize)
                    }
                    guarded += 1
                    if guarded > 100_000 { throw LocalModelManagerError.downloadFailed("too many chunks") }
                }
                let actualHash = try fs.sha256(filePartial)
                if let expected = file.sha256 {
                    if actualHash.lowercased() != expected.lowercased() {
                        try? fs.removeItem(filePartial)
                        throw LocalModelManagerError.hashMismatch(file: file.name)
                    }
                }
                installedFiles.append(InstalledModelFile(name: file.name, sizeBytes: file.sizeBytes,
                                                         sha256: actualHash, hashVerified: file.sha256 != nil))
            }

            // Stage: move verified files, write manifest, then move the folder into place and write
            // the completion marker last. Nothing is installed before the marker exists.
            jobs[index].state = .installing
            let staging = stagingDir(key)
            try? fs.removeItem(staging)
            try fs.createDirectory(staging)
            for file in installedFiles {
                let from = partial + "/" + file.name
                let to = staging + "/" + file.name
                try fs.moveItem(from, to: to)
            }
            let manifest = InstalledModelManifest(
                schemaVersion: 1, id: modelID, revision: revision, format: entry.format,
                catalogVersion: catalog.version, files: installedFiles,
                totalBytes: installedFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }, installedAt: isoNow())
            let manifestData = try JSONEncoder().encode(manifest)
            try fs.writeData(manifestData, to: staging + "/" + Self.manifestFileName, append: false)
            let destination = installedDir(key)
            try? fs.removeItem(destination)
            try fs.moveItem(staging, to: destination)
            try fs.writeData(Data(markerText(key).utf8), to: destination + "/" + Self.markerFileName, append: false)
            // Re-verify from disk before reporting success.
            guard markerValid(key), let saved = readManifest(key),
                  verifyFiles(directory: destination, manifest: saved) else {
                try? fs.removeItem(destination)
                throw LocalModelManagerError.verificationFailed(modelID)
            }
            try? fs.removeItem(partial)
            jobs[index].state = .installed
            return jobs[index]
        } catch let error as LocalModelManagerError {
            if error == .paused { throw error }
            jobs[index].state = .failed(String(describing: error))
            throw error
        } catch {
            jobs[index].state = .failed(String(describing: error))
            throw LocalModelManagerError.downloadFailed(String(describing: error))
        }
    }

    // MARK: Import

    /// Imports a local model directory (already downloaded by the owner). Files are copied into the
    /// staging area, hashed, and verified against the catalog entry when the id and revision match.
    @discardableResult
    func importLocalDirectory(path: String, modelID: String, revision: String) throws -> InstalledModel {
        guard LocalModelNames.isSafe(modelID), LocalModelNames.isSafe(revision) else {
            throw LocalModelManagerError.unsafeName(modelID)
        }
        guard fs.isDirectory(path) else {
            throw LocalModelManagerError.notInstalled(path)
        }
        let names = fs.contentsOfDirectory(path).filter { fs.exists(path + "/" + $0) && !fs.isDirectory(path + "/" + $0) }.sorted()
        guard !names.isEmpty else { throw LocalModelManagerError.noFiles }
        for name in names where !LocalModelNames.isSafe(name) {
            throw LocalModelManagerError.unsafeName(name)
        }
        let key = key(id: modelID, revision: revision)
        if markerValid(key) { throw LocalModelManagerError.alreadyInstalled(modelID) }
        let staging = stagingDir(key)
        try? fs.removeItem(staging)
        try fs.createDirectory(staging)
        var installedFiles: [InstalledModelFile] = []
        for name in names {
            let data = try fs.readData(path + "/" + name)
            let target = staging + "/" + name
            try fs.writeData(data, to: target, append: false)
            installedFiles.append(InstalledModelFile(name: name, sizeBytes: Int64(data.count),
                                                     sha256: try fs.sha256(target), hashVerified: false))
        }
        let format = catalog.entry(id: modelID)?.format ?? (names.contains { $0.hasSuffix(".gguf") } ? "gguf" : "mlx")
        let manifest = InstalledModelManifest(
            schemaVersion: 1, id: modelID, revision: revision, format: format,
            catalogVersion: catalog.version, files: installedFiles,
            totalBytes: installedFiles.reduce(Int64(0)) { $0 + $1.sizeBytes }, installedAt: isoNow())

        // When the catalog has this model at this revision, the import must match its file rules.
        if let entry = catalog.entry(id: modelID), entry.revision == revision {
            let catalogNames = Set(entry.files.map(\.name))
            for file in installedFiles {
                guard let expected = entry.files.first(where: { $0.name == file.name }) else {
                    try? fs.removeItem(staging)
                    throw LocalModelManagerError.verificationFailed("unexpected file \(file.name)")
                }
                guard file.sizeBytes == expected.sizeBytes else {
                    try? fs.removeItem(staging)
                    throw LocalModelManagerError.sizeMismatch(file: file.name, expected: expected.sizeBytes, got: file.sizeBytes)
                }
                if let expectedHash = expected.sha256, file.sha256.lowercased() != expectedHash.lowercased() {
                    try? fs.removeItem(staging)
                    throw LocalModelManagerError.hashMismatch(file: file.name)
                }
            }
            if !catalogNames.isEmpty && !catalogNames.isSubset(of: Set(installedFiles.map(\.name))) {
                try? fs.removeItem(staging)
                throw LocalModelManagerError.verificationFailed("missing catalog files")
            }
        }
        let manifestData = try JSONEncoder().encode(manifest)
        try fs.writeData(manifestData, to: staging + "/" + Self.manifestFileName, append: false)
        let destination = installedDir(key)
        try? fs.removeItem(destination)
        try fs.moveItem(staging, to: destination)
        try fs.writeData(Data(markerText(key).utf8), to: destination + "/" + Self.markerFileName, append: false)
        guard markerValid(key), let saved = readManifest(key),
              verifyFiles(directory: destination, manifest: saved) else {
            try? fs.removeItem(destination)
            throw LocalModelManagerError.verificationFailed(modelID)
        }
        let bytes = saved.files.reduce(Int64(0)) { $0 + (fs.fileSize(destination + "/" + $1.name) ?? 0) }
        return InstalledModel(manifest: saved, storageBytes: bytes, directory: destination)
    }

    // MARK: Catalog views and routing (additive; existing download path unchanged)

    func catalogEntries(matching filter: LocalModelCatalogFilter = LocalModelCatalogFilter()) -> [LocalModelCatalogEntry] {
        catalog.filtered(by: filter)
    }

    func recommendedModel(for role: String, filter: LocalModelCatalogFilter = LocalModelCatalogFilter(),
                          contextTokens: Int = 2_048) -> LocalModelCatalogEntry? {
        catalog.routingOrder(for: role, filter: filter, contextTokens: contextTokens).first
    }

    func compatibilityEvidence(for modelID: String) -> ModelEvidenceLevel? {
        catalog.entry(id: modelID)?.resolvedEvidence
    }

    func hasVerifiedCompatibility(for modelID: String) -> Bool {
        guard let entry = catalog.entry(id: modelID) else { return false }
        return entry.resolvedEvidence == .verifiedOnDevice && entry.measured
    }

    // MARK: Cleanup

    /// Removes staging folders, partial downloads and installed folders without a valid marker.
    /// Returns the number of incomplete items removed.
    @discardableResult
    func cleanupIncomplete() -> Int {
        var removed = 0
        for path in [stagingRoot, partialRoot] {
            for name in fs.contentsOfDirectory(path) where fs.exists(path + "/" + name) {
                try? fs.removeItem(path + "/" + name)
                removed += 1
            }
        }
        for key in storefrontDirectories(installedRoot) {
            if !markerValid(key) || readManifest(key) == nil {
                try? fs.removeItem(installedDir(key))
                removed += 1
            }
        }
        return removed
    }
}
