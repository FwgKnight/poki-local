import Foundation
import CryptoKit
import Security

// Turn 14 persistent knowledge subsystem, sections 6-9 (source only, IMPLEMENTED_UNVERIFIED).
// Extends LocalMemoryStore; it is the same record store, not a second memory system.

enum LocalKnowledgeFlags {
    static let enabledKey = "poki.local.knowledge.enabled"
    static func enabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: enabledKey)
    }
}

// MARK: Errors and selection types

enum KnowledgeArchiveError: Error, Equatable {
    case invalidZip(String)
    case corruptArchive(String)
    case checksumMismatch(String)
    case invalidManifest(String)
    case incompatibleSchema(Int)
    case profileMismatch(source: String, target: String)
    case secretRefused(String)
    case passphraseRequired
    case wrongPassphraseOrCorrupt
    case invalidSelection(String)
    case backupNotFound(String)
    case backupInvalidName
    case fileIO(String)
}

enum KnowledgeExportSelection: Equatable, Sendable {
    case all
    case kind(LocalMemoryKind)
    case profile(String)
    case appBundleID(String)
    case macros
    case strategies
    case datasets
    case modelConfigs
    case benchmarkResults

    func matches(_ record: MemoryRecord) -> Bool {
        switch self {
        case .all: return true
        case .kind(let kind): return record.kind == kind
        case .profile(let id): return record.profile == id
        case .appBundleID(let id): return record.appBundleID == id
        case .macros: return record.kind == .recordedMacro
        case .strategies: return record.kind == .goodStrategy || record.kind == .failedStrategy
        case .datasets: return record.kind == .trainingDataset
        case .modelConfigs: return record.kind == .modelConfig
        case .benchmarkResults: return record.kind == .modelPerformance
        }
    }
}

enum KnowledgeImportMode: String, Codable, Sendable {
    case merge
    case replace
}

enum KnowledgeImportSelection: Equatable, Sendable {
    case all
    case kind(LocalMemoryKind)
    case profile(String)
    case appBundleID(String)
    case recordIDs(Set<UUID>)

    func matches(_ record: MemoryRecord) -> Bool {
        switch self {
        case .all: return true
        case .kind(let kind): return record.kind == kind
        case .profile(let id): return record.profile == id
        case .appBundleID(let id): return record.appBundleID == id
        case .recordIDs(let ids): return ids.contains(record.id)
        }
    }
}

// MARK: Secret scanner

enum KnowledgeSecretScanner {
    private static let patterns: [(label: String, regex: String)] = [
        ("private key", "-----BEGIN [A-Z ]*PRIVATE KEY-----"),
        ("certificate", "-----BEGIN CERTIFICATE-----"),
        ("password", "(?i)(password|passcode|passwd)\\s*[:=]\\s*\\S+"),
        ("api key", "(?i)(api[_-]?key|secret[_-]?key)\\s*[:=]\\s*\\S+"),
        ("token", "(?i)(access[_-]?token|refresh[_-]?token|auth[_-]?token|token)\\s*[:=]\\s*\\S+"),
        ("bearer token", "(?i)bearer\\s+[A-Za-z0-9._-]{12,}"),
        ("openai style key", "sk-[A-Za-z0-9_-]{16,}"),
        ("session cookie", "(?i)(cookie|sessionid|session_id|jsessionid|connect\\.sid)\\s*[:=]\\s*\\S+"),
        ("signing identity", "(?i)(signing[_-]?identity|provisioning[_-]?profile|certificate[_-]?data)\\s*[:=]"),
    ]

    /// Returns the kind of secret found, or nil. Only the label returns; no matched value leaks.
    static func firstSecret(in text: String) -> String? {
        guard !text.isEmpty else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        for item in patterns {
            guard let regex = try? NSRegularExpression(pattern: item.regex) else { continue }
            if regex.firstMatch(in: text, range: range) != nil { return item.label }
        }
        return nil
    }

    /// Scans a record. Error text names the record id and secret kind, never the secret value.
    static func scan(_ record: MemoryRecord) throws {
        let fields = [record.title, record.text, record.tags.joined(separator: " ")]
        for field in fields {
            if let label = firstSecret(in: field) {
                throw KnowledgeArchiveError.secretRefused("record \(record.id.uuidString) contains a \(label); remove it before export or import")
            }
        }
    }
}

// MARK: Stored ZIP (no compression, real CRC32 and central directory)

enum LocalStoredZip {
    struct Entry: Equatable {
        let path: String
        let data: Data
    }

    private static let maxEntries = 4_096
    private static let maxTotalBytes = 200 * 1_048_576

    private static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xEDB8_8320 : crc >> 1
            }
        }
        return crc ^ 0xFFFF_FFFF
    }

    private static func u16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)])
    }
    private static func u32(_ value: UInt32) -> Data {
        Data([UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF), UInt8((value >> 16) & 0xFF), UInt8((value >> 24) & 0xFF)])
    }
    private static func readU16(_ data: Data, _ offset: Int) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }
    private static func readU32(_ data: Data, _ offset: Int) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset]) | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16) | (UInt32(data[offset + 3]) << 24)
    }

    static func build(_ entries: [Entry]) throws -> Data {
        guard entries.count <= maxEntries else { throw KnowledgeArchiveError.invalidZip("too many entries") }
        var names = Set<String>()
        var total = 0
        for entry in entries {
            guard validPath(entry.path) else { throw KnowledgeArchiveError.invalidZip("invalid path") }
            guard names.insert(entry.path).inserted else { throw KnowledgeArchiveError.invalidZip("duplicate path") }
            total += entry.data.count
            guard total <= maxTotalBytes else { throw KnowledgeArchiveError.invalidZip("archive too large") }
        }
        var output = Data()
        var central = Data()
        for entry in entries {
            let name = Data(entry.path.utf8)
            let crc = crc32(entry.data)
            let offset = UInt32(output.count)
            output.append(u32(0x0403_4B50))
            output.append(u16(20))
            output.append(u16(0))
            output.append(u16(0))
            output.append(u16(0))
            output.append(u16(0))
            output.append(u32(crc))
            output.append(u32(UInt32(entry.data.count)))
            output.append(u32(UInt32(entry.data.count)))
            output.append(u16(UInt16(name.count)))
            output.append(u16(0))
            output.append(name)
            output.append(entry.data)

            central.append(u32(0x0201_4B50))
            central.append(u16(20))
            central.append(u16(20))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u32(crc))
            central.append(u32(UInt32(entry.data.count)))
            central.append(u32(UInt32(entry.data.count)))
            central.append(u16(UInt16(name.count)))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u16(0))
            central.append(u32(0))
            central.append(u32(offset))
            central.append(name)
        }
        let centralOffset = UInt32(output.count)
        output.append(central)
        output.append(u32(0x0605_4B50))
        output.append(u16(0))
        output.append(u16(0))
        output.append(u16(UInt16(entries.count)))
        output.append(u16(UInt16(entries.count)))
        output.append(u32(UInt32(central.count)))
        output.append(u32(centralOffset))
        output.append(u16(0))
        return output
    }

    private static func validPath(_ path: String) -> Bool {
        if path.isEmpty || path.hasPrefix("/") || path.contains("\\") || path.contains("..") { return false }
        return !path.unicodeScalars.contains { $0.value < 0x20 }
    }

    static func parse(_ data: Data) throws -> [Entry] {
        guard data.count >= 22, data.count <= maxTotalBytes + 1_048_576 else {
            throw KnowledgeArchiveError.invalidZip("file too small or too large")
        }
        // Locate EOCD from the end (no comment support: comment length must be 0).
        var eocd: Int?
        var index = data.count - 22
        while index >= 0 {
            if readU32(data, index) == 0x0605_4B50, readU16(data, index + 20) == 0 {
                eocd = index
                break
            }
            index -= 1
        }
        guard let eocd else { throw KnowledgeArchiveError.invalidZip("missing end of central directory") }
        guard let entriesCount = readU16(data, eocd + 10), let totalEntries = readU16(data, eocd + 8),
              entriesCount == totalEntries, entriesCount > 0, Int(entriesCount) <= maxEntries,
              let cdSize = readU32(data, eocd + 12), let cdOffset = readU32(data, eocd + 16),
              Int(cdOffset) + Int(cdSize) <= eocd else {
            throw KnowledgeArchiveError.invalidZip("bad central directory")
        }
        var entries: [Entry] = []
        var names = Set<String>()
        var cursor = Int(cdOffset)
        var total = 0
        for _ in 0..<Int(entriesCount) {
            guard let sig = readU32(data, cursor), sig == 0x0201_4B50 else {
                throw KnowledgeArchiveError.invalidZip("bad central entry")
            }
            guard let flags = readU16(data, cursor + 8), let method = readU16(data, cursor + 10),
                  let crc = readU32(data, cursor + 16), let compSize = readU32(data, cursor + 20),
                  let uncompSize = readU32(data, cursor + 24), let nameLen = readU16(data, cursor + 28),
                  let extraLen = readU16(data, cursor + 30), let commentLen = readU16(data, cursor + 32),
                  let localOffset = readU32(data, cursor + 42) else {
                throw KnowledgeArchiveError.invalidZip("truncated central entry")
            }
            guard flags & 1 == 0 else { throw KnowledgeArchiveError.invalidZip("encrypted ZIP entries are not supported") }
            guard method == 0 else { throw KnowledgeArchiveError.invalidZip("compressed ZIP entries are not supported") }
            guard compSize == uncompSize else { throw KnowledgeArchiveError.invalidZip("size mismatch") }
            let nameStart = cursor + 46
            guard nameStart + Int(nameLen) + Int(extraLen) + Int(commentLen) <= data.count else {
                throw KnowledgeArchiveError.invalidZip("truncated entry name")
            }
            let nameData = data.subdata(in: nameStart..<(nameStart + Int(nameLen)))
            guard let name = String(data: nameData, encoding: .utf8), validPath(name) else {
                throw KnowledgeArchiveError.invalidZip("invalid entry name")
            }
            guard names.insert(name).inserted else { throw KnowledgeArchiveError.invalidZip("duplicate entry") }
            let local = Int(localOffset)
            guard let localSig = readU32(data, local), localSig == 0x0403_4B50,
                  let localNameLen = readU16(data, local + 26), let localExtraLen = readU16(data, local + 28) else {
                throw KnowledgeArchiveError.invalidZip("bad local header")
            }
            let bodyStart = local + 30 + Int(localNameLen) + Int(localExtraLen)
            let bodyEnd = bodyStart + Int(compSize)
            guard bodyStart >= 0, bodyEnd <= data.count else { throw KnowledgeArchiveError.invalidZip("truncated entry data") }
            total += Int(compSize)
            guard total <= maxTotalBytes else { throw KnowledgeArchiveError.invalidZip("archive expands beyond the size limit") }
            let body = data.subdata(in: bodyStart..<bodyEnd)
            guard crc32(body) == crc else { throw KnowledgeArchiveError.checksumMismatch(name) }
            entries.append(Entry(path: name, data: body))
            cursor = nameStart + Int(nameLen) + Int(extraLen) + Int(commentLen)
        }
        return entries
    }
}

// MARK: Passphrase encryption (PBKDF2-HMAC-SHA256 + AES-GCM)

enum KnowledgeCrypto {
    static let kdf = "PBKDF2-HMAC-SHA256"
    static let iterations = 120_000
    static let saltBytes = 16

    struct Envelope: Codable {
        let kdf: String
        let iterations: Int
        let salt: String
        let combined: String
    }

    static func randomSalt() -> Data {
        var bytes = [UInt8](repeating: 0, count: saltBytes)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return Data(bytes)
    }

    /// PBKDF2-HMAC-SHA256 with the documented iteration count (see docs/knowledge-backup-format.md).
    static func deriveKey(passphrase: String, salt: Data, iterations: Int = iterations) -> SymmetricKey {
        let password = Data(passphrase.utf8)
        let key = SymmetricKey(data: password)
        var derived = Data()
        var block: UInt32 = 1
        while derived.count < 32 {
            var be = Data([UInt8((block >> 24) & 0xFF), UInt8((block >> 16) & 0xFF), UInt8((block >> 8) & 0xFF), UInt8(block & 0xFF)])
            be.append(salt)
            var u = Data(HMAC<SHA256>.authenticationCode(for: be, using: key))
            var t = u
            if iterations > 1 {
                for _ in 1..<iterations {
                    u = Data(HMAC<SHA256>.authenticationCode(for: u, using: key))
                    for i in t.indices { t[i] ^= u[i] }
                }
            }
            derived.append(t)
            block += 1
        }
        return SymmetricKey(data: derived.prefix(32))
    }

    static func encrypt(_ data: Data, passphrase: String, salt: Data = randomSalt(), iterations: Int = iterations) throws -> Data {
        guard !passphrase.isEmpty else { throw KnowledgeArchiveError.passphraseRequired }
        let key = deriveKey(passphrase: passphrase, salt: salt, iterations: iterations)
        do {
            let sealed = try AES.GCM.seal(data, using: key)
            guard let combined = sealed.combined else { throw KnowledgeArchiveError.corruptArchive("sealed data missing") }
            let envelope = Envelope(kdf: kdf, iterations: iterations, salt: salt.base64EncodedString(), combined: combined.base64EncodedString())
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            return try encoder.encode(envelope)
        } catch let error as KnowledgeArchiveError {
            throw error
        } catch {
            throw KnowledgeArchiveError.corruptArchive("encryption failed")
        }
    }

    static func decrypt(_ data: Data, passphrase: String) throws -> Data {
        guard !passphrase.isEmpty else { throw KnowledgeArchiveError.passphraseRequired }
        guard let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
              envelope.kdf == kdf, envelope.iterations >= 10_000, envelope.iterations <= 2_000_000,
              let salt = Data(base64Encoded: envelope.salt), let combined = Data(base64Encoded: envelope.combined) else {
            throw KnowledgeArchiveError.corruptArchive("bad encryption envelope")
        }
        let key = deriveKey(passphrase: passphrase, salt: salt, iterations: envelope.iterations)
        do {
            let box = try AES.GCM.SealedBox(combined: combined)
            return try AES.GCM.open(box, using: key)
        } catch {
            throw KnowledgeArchiveError.wrongPassphraseOrCorrupt
        }
    }
}

// MARK: Manifest and archive

struct KnowledgeArchiveFile: Codable, Equatable, Sendable {
    let path: String
    let sha256: String
    let bytes: Int
}

struct KnowledgeArchiveManifest: Codable, Equatable, Sendable {
    let format: String
    let schemaVersion: Int
    let pokiBuild: String
    let platform: String
    let createdAt: Date
    let contents: [String]
    let recordCounts: [String: Int]
    let files: [KnowledgeArchiveFile]
    let archiveChecksum: String
    let encrypted: Bool
    /// Active profile when the export was taken. Missing in older archives, which import as before.
    let sourceProfile: String?

    init(format: String, schemaVersion: Int, pokiBuild: String, platform: String,
         createdAt: Date, contents: [String], recordCounts: [String: Int],
         files: [KnowledgeArchiveFile], archiveChecksum: String, encrypted: Bool,
         sourceProfile: String? = nil) {
        self.format = format
        self.schemaVersion = schemaVersion
        self.pokiBuild = pokiBuild
        self.platform = platform
        self.createdAt = createdAt
        self.contents = contents
        self.recordCounts = recordCounts
        self.files = files
        self.archiveChecksum = archiveChecksum
        self.encrypted = encrypted
        self.sourceProfile = sourceProfile
    }
}

struct KnowledgeArchivePreview: Equatable, Sendable {
    let manifest: KnowledgeArchiveManifest
    let records: [MemoryRecord]
    let profiles: [KnowledgeProfile]
    let counts: [String: Int]
    let migratedFromSchema: Int?
    let encrypted: Bool
}

struct KnowledgeImportReport: Equatable, Sendable {
    let imported: Int
    let added: Int
    let replaced: Int
    let skipped: Int
    let unapprovedSkills: Int
    let migratedFromSchema: Int?
    let importedProfiles: Int
}

enum LocalKnowledgeArchive {
    static let format = "poki-knowledge-backup"
    static let currentSchemaVersion = 1
    static let manifestPath = "manifest.json"
    static let recordsPath = "records.json"
    static let profilesPath = "profiles.json"
    static let encryptedPath = "encrypted.bin"

    static func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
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

    static func canonicalChecksum(format: String, schemaVersion: Int, pokiBuild: String, platform: String,
                                  createdAt: Date, contents: [String], recordCounts: [String: Int],
                                  files: [KnowledgeArchiveFile], encrypted: Bool,
                                  sourceProfile: String? = nil) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var parts: [String] = []
        parts.append("format=\(format)")
        parts.append("schema=\(schemaVersion)")
        parts.append("build=\(pokiBuild)")
        parts.append("platform=\(platform)")
        parts.append("created=\(formatter.string(from: createdAt))")
        parts.append("encrypted=\(encrypted)")
        parts.append("contents=" + contents.sorted().joined(separator: ","))
        parts.append("counts=" + recordCounts.keys.sorted().map { "\($0):\(recordCounts[$0] ?? 0)" }.joined(separator: ";"))
        parts.append("files=" + files.sorted { $0.path < $1.path }.map { "\($0.path):\($0.sha256):\($0.bytes)" }.joined(separator: ";"))
        if let sourceProfile { parts.append("sourceProfile=\(sourceProfile)") }
        return sha256Hex(Data(parts.joined(separator: "|").utf8))
    }

    static func export(store: LocalMemoryStore, selection: KnowledgeExportSelection = .all,
                       build: String = "unknown", platform: String = "ios",
                       passphrase: String? = nil, now: Date = Date()) throws -> Data {
        let selected = store.records.filter { selection.matches($0) }
        // Refuse secrets before any bytes are written.
        for record in selected { try KnowledgeSecretScanner.scan(record) }
        let recordsData = try encoder().encode(selected)
        let profilesData = try encoder().encode(store.profiles)

        var contentEntries: [LocalStoredZip.Entry] = [.init(path: recordsPath, data: recordsData)]
        if !profilesData.isEmpty { contentEntries.append(.init(path: profilesPath, data: profilesData)) }
        let encrypted = passphrase?.isEmpty == false
        var payloadEntries: [LocalStoredZip.Entry] = []
        if let passphrase, encrypted {
            let plain = try LocalStoredZip.build(contentEntries)
            let sealed = try KnowledgeCrypto.encrypt(plain, passphrase: passphrase)
            payloadEntries = [.init(path: encryptedPath, data: sealed)]
        } else {
            payloadEntries = contentEntries
        }

        var recordCounts: [String: Int] = [:]
        for record in selected { recordCounts[record.kind.rawValue, default: 0] += 1 }
        let files = payloadEntries.map { entry in
            KnowledgeArchiveFile(path: entry.path, sha256: sha256Hex(entry.data), bytes: entry.data.count)
        }.sorted { $0.path < $1.path }
        let contents = ([manifestPath] + payloadEntries.map(\.path)).sorted()
        let sourceProfile = store.activeProfileID
        let checksum = canonicalChecksum(format: format, schemaVersion: currentSchemaVersion, pokiBuild: build,
                                         platform: platform, createdAt: now, contents: contents,
                                         recordCounts: recordCounts, files: files, encrypted: encrypted,
                                         sourceProfile: sourceProfile)
        let manifest = KnowledgeArchiveManifest(format: format, schemaVersion: currentSchemaVersion,
                                                pokiBuild: build, platform: platform, createdAt: now,
                                                contents: contents, recordCounts: recordCounts,
                                                files: files, archiveChecksum: checksum, encrypted: encrypted,
                                                sourceProfile: sourceProfile)
        let manifestData = try encoder().encode(manifest)
        var zipEntries: [LocalStoredZip.Entry] = [.init(path: manifestPath, data: manifestData)]
        zipEntries.append(contentsOf: payloadEntries)
        return try LocalStoredZip.build(zipEntries)
    }

    static func inspect(_ data: Data, passphrase: String? = nil) throws -> KnowledgeArchivePreview {
        let entries = try LocalStoredZip.parse(data)
        var byPath: [String: Data] = [:]
        for entry in entries { byPath[entry.path] = entry.data }
        guard let manifestData = byPath[manifestPath] else {
            throw KnowledgeArchiveError.invalidManifest("manifest.json is missing")
        }
        let manifest: KnowledgeArchiveManifest
        do {
            manifest = try decoder().decode(KnowledgeArchiveManifest.self, from: manifestData)
        } catch {
            throw KnowledgeArchiveError.invalidManifest("manifest.json cannot be decoded")
        }
        guard manifest.format == format else { throw KnowledgeArchiveError.invalidManifest("unknown archive format") }
        guard manifest.schemaVersion >= 1 else { throw KnowledgeArchiveError.incompatibleSchema(manifest.schemaVersion) }
        guard manifest.schemaVersion <= currentSchemaVersion else {
            throw KnowledgeArchiveError.incompatibleSchema(manifest.schemaVersion)
        }
        guard !manifest.files.isEmpty else { throw KnowledgeArchiveError.invalidManifest("no files listed") }
        // Per-file checksums and sizes.
        for file in manifest.files {
            guard let body = byPath[file.path] else { throw KnowledgeArchiveError.corruptArchive("missing \(file.path)") }
            guard body.count == file.bytes else { throw KnowledgeArchiveError.checksumMismatch(file.path) }
            guard sha256Hex(body) == file.sha256 else { throw KnowledgeArchiveError.checksumMismatch(file.path) }
        }
        // Reject unlisted extra payload files so nothing sneaks past the check.
        let listed = Set(manifest.files.map(\.path))
        let allowed = listed.union([manifestPath])
        for entry in entries where !allowed.contains(entry.path) {
            throw KnowledgeArchiveError.invalidManifest("unlisted file \(entry.path)")
        }
        let expectedChecksum = canonicalChecksum(format: manifest.format, schemaVersion: manifest.schemaVersion,
                                                 pokiBuild: manifest.pokiBuild, platform: manifest.platform,
                                                 createdAt: manifest.createdAt, contents: manifest.contents,
                                                 recordCounts: manifest.recordCounts, files: manifest.files,
                                                 encrypted: manifest.encrypted, sourceProfile: manifest.sourceProfile)
        guard expectedChecksum == manifest.archiveChecksum else {
            throw KnowledgeArchiveError.checksumMismatch("manifest archive checksum")
        }
        // Decrypt or read plain payload.
        let plainFiles: [String: Data]
        var innerZip: [LocalStoredZip.Entry] = []
        if manifest.encrypted {
            guard let encryptedData = byPath[encryptedPath] else {
                throw KnowledgeArchiveError.corruptArchive("encrypted payload missing")
            }
            guard let passphrase, !passphrase.isEmpty else { throw KnowledgeArchiveError.passphraseRequired }
            let plain = try KnowledgeCrypto.decrypt(encryptedData, passphrase: passphrase)
            innerZip = try LocalStoredZip.parse(plain)
            var map: [String: Data] = [:]
            for entry in innerZip { map[entry.path] = entry.data }
            plainFiles = map
        } else {
            plainFiles = byPath
        }
        guard let recordsData = plainFiles[recordsPath] else {
            throw KnowledgeArchiveError.invalidManifest("records.json is missing")
        }
        let rawRecords: [MemoryRecord]
        let rawProfiles: [KnowledgeProfile]
        do {
            rawRecords = try decoder().decode([MemoryRecord].self, from: recordsData)
            if let profilesData = plainFiles[profilesPath] {
                rawProfiles = try decoder().decode([KnowledgeProfile].self, from: profilesData)
            } else {
                rawProfiles = []
            }
        } catch {
            throw KnowledgeArchiveError.corruptArchive("knowledge payload cannot be decoded")
        }
        // Migrate older record schemas in memory; reject newer ones; never drop records.
        var migratedFrom: Int?
        var records: [MemoryRecord] = []
        var knownProfiles = Set(KnowledgeProfile.builtIns(now: Date()).map(\.id))
        for profile in rawProfiles { knownProfiles.insert(profile.id) }
        if let sourceProfile = manifest.sourceProfile, !knownProfiles.contains(sourceProfile) {
            throw KnowledgeArchiveError.invalidManifest("source profile \(sourceProfile) is not in archive")
        }
        for var record in rawRecords {
            if record.schemaVersion > LocalMemoryStore.currentSchemaVersion {
                throw KnowledgeArchiveError.incompatibleSchema(record.schemaVersion)
            }
            if record.schemaVersion < LocalMemoryStore.currentSchemaVersion {
                if migratedFrom == nil { migratedFrom = record.schemaVersion }
                record.schemaVersion = LocalMemoryStore.currentSchemaVersion
                if record.platform == nil { record.platform = "ios" }
            }
            // A record can never be moved silently into another profile on import.
            if !knownProfiles.contains(record.profile) {
                throw KnowledgeArchiveError.invalidManifest("record \(record.id.uuidString) references unknown profile \(record.profile)")
            }
            // Imported skills and macros are never approved automatically.
            if record.kind == .skill || record.kind == .recordedMacro { record.approvedForUse = false }
            try record.validate()
            try KnowledgeSecretScanner.scan(record)
            records.append(record)
        }
        var counts: [String: Int] = [:]
        for record in records { counts[record.kind.rawValue, default: 0] += 1 }
        return KnowledgeArchivePreview(manifest: manifest, records: records, profiles: rawProfiles,
                                       counts: counts, migratedFromSchema: migratedFrom, encrypted: manifest.encrypted)
    }

    @discardableResult
    static func restore(into store: LocalMemoryStore, data: Data, mode: KnowledgeImportMode = .merge,
                        selection: KnowledgeImportSelection = .all, passphrase: String? = nil,
                        allowCrossProfileImport: Bool = false) throws -> KnowledgeImportReport {
        let preview = try inspect(data, passphrase: passphrase)
        if let sourceProfile = preview.manifest.sourceProfile,
           sourceProfile != store.activeProfileID, !allowCrossProfileImport {
            throw KnowledgeArchiveError.profileMismatch(source: sourceProfile, target: store.activeProfileID)
        }
        let selected = preview.records.filter { selection.matches($0) }
        if store.activeProfile.kind == .experimental && selected.contains(where: { $0.profile == KnowledgeProfile.productionID }) {
            throw MemoryStoreError.writeIntoProductionRefused
        }
        var next = mode == .merge ? store.records : []
        var added = 0
        var replaced = 0
        var unapproved = 0
        for record in selected {
            if record.kind == .skill || record.kind == .recordedMacro || !record.approvedForUse {
                if !record.approvedForUse { unapproved += 1 }
            }
            if let index = next.firstIndex(where: { $0.id == record.id }) {
                next[index] = record
                replaced += 1
            } else {
                next.append(record)
                added += 1
            }
        }
        let skipped = preview.records.count - selected.count
        // Bring custom profile metadata; built-ins stay intact.
        var importedProfiles = 0
        for profile in preview.profiles where !store.profiles.contains(where: { $0.id == profile.id }) {
            store.mergeProfile(profile)
            importedProfiles += 1
        }
        try store.replaceRecords(next)
        return KnowledgeImportReport(imported: selected.count, added: added, replaced: replaced, skipped: skipped,
                                     unapprovedSkills: unapproved, migratedFromSchema: preview.migratedFromSchema,
                                     importedProfiles: importedProfiles)
    }
}
