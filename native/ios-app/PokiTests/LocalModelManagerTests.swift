import CryptoKit
import XCTest
@testable import Poki

// MARK: Fakes

private final class FakeModelFileSystem: ModelFileSystem {
    private var files: [String: Data] = [:]
    private var directories: Set<String> = []

    private func parent(_ path: String) -> String {
        guard let index = path.lastIndex(of: "/") else { return "" }
        return String(path[..<index])
    }

    func exists(_ path: String) -> Bool { files[path] != nil || directories.contains(path) }
    func isDirectory(_ path: String) -> Bool { directories.contains(path) }
    func contentsOfDirectory(_ path: String) -> [String] {
        guard directories.contains(path) else { return [] }
        let prefix = path + "/"
        var names = Set<String>()
        for key in files.keys where key.hasPrefix(prefix) {
            let rest = key.dropFirst(prefix.count)
            if let slash = rest.firstIndex(of: "/") { names.insert(String(rest[..<slash])) } else { names.insert(String(rest)) }
        }
        for dir in directories where dir.hasPrefix(prefix) {
            let rest = dir.dropFirst(prefix.count)
            if !rest.isEmpty, !rest.contains("/") { names.insert(String(rest)) }
        }
        return names.sorted()
    }
    func fileSize(_ path: String) -> Int64? { files[path].map { Int64($0.count) } }
    func readData(_ path: String) throws -> Data {
        guard let data = files[path] else { throw NSError(domain: "FakeFS", code: 1) }
        return data
    }
    func writeData(_ data: Data, to path: String, append: Bool) throws {
        var parentPath = parent(path)
        while !parentPath.isEmpty && !directories.contains(parentPath) {
            directories.insert(parentPath)
            parentPath = parent(parentPath)
        }
        if append, let existing = files[path] { files[path] = existing + data } else { files[path] = data }
    }
    func createDirectory(_ path: String) throws {
        var current = path
        while !current.isEmpty && !directories.contains(current) {
            directories.insert(current)
            current = parent(current)
        }
    }
    func removeItem(_ path: String) throws {
        files = files.filter { !($0.key == path || $0.key.hasPrefix(path + "/")) }
        directories = directories.filter { !($0 == path || $0.hasPrefix(path + "/")) }
    }
    func moveItem(_ from: String, to: String) throws {
        guard files[from] != nil || directories.contains(from) else { throw NSError(domain: "FakeFS", code: 2) }
        try? removeItem(to)
        if directories.contains(from) {
            let movedDirs = directories.filter { $0 == from || $0.hasPrefix(from + "/") }
            let movedFiles = files.filter { $0.key.hasPrefix(from + "/") }
            directories.subtract(movedDirs)
            for key in movedFiles.keys { files.removeValue(forKey: key) }
            var parentPath = parent(to)
            while !parentPath.isEmpty && !directories.contains(parentPath) {
                directories.insert(parentPath)
                parentPath = parent(parentPath)
            }
            for dir in movedDirs { directories.insert(to + dir.dropFirst(from.count)) }
            for (key, value) in movedFiles { files[to + key.dropFirst(from.count)] = value }
            files[to] = nil
        } else if let data = files[from] {
            files[to] = data
            files[from] = nil
        }
    }
    func sha256(_ path: String) throws -> String {
        guard let data = files[path] else { throw NSError(domain: "FakeFS", code: 3) }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    func seed(path: String, data: Data) {
        files[path] = data
    }
}

private final class FakeDownloadSource: ModelDownloadSource {
    struct FilePlan {
        var data: Data
        var supportsRange = true
        var failAtOffset: Int? = nil
        var ignoreRange = false
        var reportedTotal: Int64? = nil
    }
    var plans: [String: FilePlan] = [:]
    private(set) var requests: [(file: String, offset: Int64)] = []
    var chunkSize = 4
    /// Simulates a server that stops honoring Range after a failure.
    var disableRangeAfterFailure = false

    func fetch(entry: LocalModelCatalogEntry, file: LocalModelCatalogFile, offset: Int64) throws -> ModelDownloadChunk {
        requests.append((file.name, offset))
        guard var plan = plans[file.name] else { throw NSError(domain: "FakeSource", code: 1) }
        if let failAt = plan.failAtOffset, Int(offset) >= failAt {
            plan.failAtOffset = nil
            if disableRangeAfterFailure {
                plan.supportsRange = false
                plan.ignoreRange = true
            }
            plans[file.name] = plan
            throw NSError(domain: "FakeSource", code: 2)
        }
        if plan.ignoreRange {
            let total = plan.reportedTotal ?? Int64(plan.data.count)
            return ModelDownloadChunk(bytes: plan.data, totalSize: total, supportsRange: false, complete: true)
        }
        let start = Int(offset)
        let end = min(start + chunkSize, plan.data.count)
        let slice = plan.data.subdata(in: start..<end)
        return ModelDownloadChunk(bytes: slice, totalSize: plan.reportedTotal ?? Int64(plan.data.count),
                                  supportsRange: plan.supportsRange, complete: end >= plan.data.count)
    }
}

// MARK: Tests

final class LocalModelManagerTests: XCTestCase {
    private let configData = Data(#"{"model_type":"qwen3"}"#.utf8)
    private let weightsPart1 = Data([1, 2, 3, 4, 5, 6, 7, 8])
    private let weightsPart2 = Data([9, 10, 11, 12])

    private func hash(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func fixtureCatalog(weightHash: String? = nil, revision: String = "rev-1",
                                weightsSize: Int64? = nil, failCatalogValidate: Bool = false) -> (LocalModelCatalogRecord, LocalModelCatalogEntry) {
        let weights = weightsPart1 + weightsPart2
        let entry = LocalModelCatalogEntry(
            schemaVersion: 1, id: "qwen3-test", family: "Qwen 3", revision: revision,
            format: "mlx", quantization: "4bit", parameters: "1.7B", license: "Apache-2.0",
            source: "fixture", sizeBytes: Int64(configData.count + weights.count),
            contextLimit: 4_096, roles: ["chat"], compatibility: .likely, measured: false,
            files: [
                LocalModelCatalogFile(name: "config.json", sizeBytes: Int64(configData.count), sha256: hash(configData)),
                LocalModelCatalogFile(name: "model.safetensors", sizeBytes: Int64(weights.count),
                                 sha256: weightHash ?? (failCatalogValidate ? "bad" : nil))
            ])
        let catalog = LocalModelCatalogRecord(schemaVersion: 1, version: "test-1", generatedAt: "2027-01-02", entries: [entry])
        return (catalog, entry)
    }

    private func makeSource() -> FakeDownloadSource {
        let source = FakeDownloadSource()
        source.chunkSize = 4
        source.plans["config.json"] = .init(data: configData)
        source.plans["model.safetensors"] = .init(data: weightsPart1 + weightsPart2)
        return source
    }

    func testCatalogValidationAndPinnedRevisions() {
        XCTAssertEqual(LocalModelCatalogRecord.current.validate(), [])
        XCTAssertEqual(LocalModelCatalogRecord.current.entries.map(\.id), ["qwen3-1.7b", "qwen35-2b"])
        XCTAssertEqual(LocalModelCatalogRecord.current.entry(id: "qwen3-1.7b")?.revision, "3b1b1768f8f8cf8351c712464f906e86c2b8269e")
        XCTAssertEqual(LocalModelCatalogRecord.current.entry(id: "qwen35-2b")?.revision, "674aaa7240b91e8012fcad5d791b7dfe5ba90207")
        XCTAssertEqual(LocalModelCatalogRecord.current.version, "2027-01-02.1")
        // No entry claims runtime evidence.
        for entry in LocalModelCatalogRecord.current.entries {
            XCTAssertNotEqual(entry.compatibility, .testedOnDevice)
            XCTAssertFalse(entry.measured)
            for file in entry.files { XCTAssertNil(file.sha256, "No invented hashes in the built-in catalog") }
        }
        var bad = fixtureCatalog().0
        let entry = bad.entries[0]
        let broken = LocalModelCatalogEntry(
            schemaVersion: 1, id: entry.id, family: entry.family, revision: entry.revision,
            format: "bin", quantization: "4bit", parameters: nil, license: nil, source: nil,
            sizeBytes: 999, contextLimit: 0, roles: [], compatibility: .testedOnDevice, measured: false,
            files: [LocalModelCatalogFile(name: "../x", sizeBytes: 1, sha256: "zz")])
        bad = LocalModelCatalogRecord(schemaVersion: 2, version: "", generatedAt: "", entries: [broken])
        let errors = bad.validate()
        XCTAssertTrue(errors.contains { $0.contains("schemaVersion") })
        XCTAssertTrue(errors.contains { $0.contains("format") })
        XCTAssertTrue(errors.contains { $0.contains("contextLimit") })
        XCTAssertTrue(errors.contains { $0.contains("tested_on_device") })
        XCTAssertTrue(errors.contains { $0.contains("unsafe file name") })
        XCTAssertTrue(errors.contains { $0.contains("malformed sha256") })
    }

    func testEnqueueRejectsUnknownModelAndWrongRevision() throws {
        let catalog = fixtureCatalog().0
        let source = makeSource()
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: source)
        XCTAssertThrowsError(try manager.enqueue(modelID: "missing")) { error in
            XCTAssertEqual(error as? LocalModelManagerError, .unknownModel("missing"))
        }
        XCTAssertThrowsError(try manager.enqueue(modelID: "qwen3-test", revision: "rev-other")) { error in
            XCTAssertEqual(error as? LocalModelManagerError, .revisionMismatch(expected: "rev-1", got: "rev-other"))
        }
        let job = try manager.enqueue(modelID: "qwen3-test")
        XCTAssertEqual(job.revision, "rev-1", "The catalog revision is pinned")
        XCTAssertEqual(job.state, .queued)
        XCTAssertFalse(manager.isInstalled(modelID: "qwen3-test"))
    }

    func testDownloadVerifiesHashAndOnlyThenMarksInstalled() throws {
        let weights = weightsPart1 + weightsPart2
        let catalog = fixtureCatalog(weightHash: hash(weights), revision: "rev-1").0
        let source = makeSource()
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: source,
                                        now: { Date(timeIntervalSince1970: 1_800_000_000) })
        try manager.enqueue(modelID: "qwen3-test")
        let job = try manager.processQueue().first
        XCTAssertEqual(job?.state, .installed)

        let installed = manager.installedModels()
        XCTAssertEqual(installed.count, 1)
        XCTAssertEqual(installed[0].manifest.id, "qwen3-test")
        XCTAssertEqual(installed[0].manifest.revision, "rev-1")
        XCTAssertEqual(installed[0].storageBytes, Int64(configData.count + weights.count), "Real bytes on disk")
        XCTAssertTrue(installed[0].manifest.files.allSatisfy { $0.hashVerified })
        XCTAssertEqual(installed[0].manifest.files.first { $0.name == "model.safetensors" }?.sha256, hash(weights))
        XCTAssertTrue(fs.exists("/models/installed/qwen3-test@rev-1/complete.marker"))
        XCTAssertEqual(fs.contentsOfDirectory("/models/partial/qwen3-test@rev-1"), [], "Partial files are cleaned after install")
        let usage = manager.storageUsage()
        XCTAssertEqual(usage.installedBytes, Int64(configData.count + weights.count))
        XCTAssertEqual(usage.partialBytes, 0)
        XCTAssertEqual(usage.totalBytes, usage.installedBytes)
        XCTAssertTrue(manager.verifyInstalled(modelID: "qwen3-test", revision: "rev-1"))
    }

    func testHashMismatchFailsAndDoesNotInstall() throws {
        let catalog = fixtureCatalog(weightHash: String(repeating: "a", count: 64)).0
        let source = makeSource()
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: source)
        try manager.enqueue(modelID: "qwen3-test")
        XCTAssertThrowsError(try manager.run(modelID: "qwen3-test")) { error in
            XCTAssertEqual(error as? LocalModelManagerError, .hashMismatch(file: "model.safetensors"))
        }
        XCTAssertFalse(manager.isInstalled(modelID: "qwen3-test"))
        XCTAssertNil(manager.installedModels().first)
        XCTAssertFalse(fs.exists("/models/installed/qwen3-test@rev-1/complete.marker"))
        XCTAssertEqual(manager.job(for: "qwen3-test")?.state, .failed(String(describing: LocalModelManagerError.hashMismatch(file: "model.safetensors"))))
        // A failed hash deletes the bad partial file, so a retry downloads that file again.
        XCTAssertNil(fs.fileSize("/models/partial/qwen3-test@rev-1/model.safetensors"))
    }

    func testSizeMismatchFailsAndDoesNotInstall() throws {
        let catalog = fixtureCatalog().0
        let source = makeSource()
        source.plans["model.safetensors"] = .init(data: weightsPart1, reportedTotal: Int64(weightsPart1.count))
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: source)
        try manager.enqueue(modelID: "qwen3-test")
        XCTAssertThrowsError(try manager.run(modelID: "qwen3-test")) { error in
            XCTAssertEqual(error as? LocalModelManagerError, .sizeMismatch(file: "model.safetensors", expected: 12, got: 8))
        }
        XCTAssertFalse(manager.isInstalled(modelID: "qwen3-test"))
    }

    func testRetryResumesFromPartialFileWithRange() throws {
        let weights = weightsPart1 + weightsPart2
        let catalog = fixtureCatalog(weightHash: hash(weights)).0
        let source = makeSource()
        source.chunkSize = 4
        source.plans["model.safetensors"] = .init(data: weights, failAtOffset: 8)
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: source)
        try manager.enqueue(modelID: "qwen3-test")
        XCTAssertThrowsError(try manager.run(modelID: "qwen3-test"))
        XCTAssertFalse(manager.isInstalled(modelID: "qwen3-test"))
        XCTAssertEqual(fs.fileSize("/models/partial/qwen3-test@rev-1/model.safetensors"), 8)
        XCTAssertEqual(manager.storageUsage().partialBytes, 8, "Kept partial bytes are counted")

        manager.retry(modelID: "qwen3-test")
        let job = try manager.run(modelID: "qwen3-test")
        XCTAssertEqual(job.state, .installed)
        XCTAssertEqual(job.attempts, 2)
        let weightsOffsets = source.requests.filter { $0.file == "model.safetensors" }.map(\.offset)
        XCTAssertEqual(weightsOffsets, [0, 4, 8, 8], "Retry asks for the next byte at offset 8")
        XCTAssertTrue(manager.isInstalled(modelID: "qwen3-test"))
    }

    func testSourceWithoutRangeRestartsFileFromZero() throws {
        let weights = weightsPart1 + weightsPart2
        let catalog = fixtureCatalog(weightHash: hash(weights)).0
        let source = makeSource()
        source.plans["model.safetensors"] = .init(data: weights, failAtOffset: 4)
        source.disableRangeAfterFailure = true
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: source)
        try manager.enqueue(modelID: "qwen3-test")
        XCTAssertThrowsError(try manager.run(modelID: "qwen3-test"))
        XCTAssertEqual(fs.fileSize("/models/partial/qwen3-test@rev-1/model.safetensors"), 4)
        manager.retry(modelID: "qwen3-test")
        let job = try manager.run(modelID: "qwen3-test")
        XCTAssertEqual(job.state, .installed)
        let partial = try fs.readData("/models/installed/qwen3-test@rev-1/model.safetensors")
        XCTAssertEqual(partial, weights, "File must be complete and not duplicated when range is unsupported")
    }

    func testPauseAndResumeKeepsPartialBytes() throws {
        let weights = weightsPart1 + weightsPart2
        let catalog = fixtureCatalog(weightHash: hash(weights)).0
        let source = makeSource()
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: source)
        try manager.enqueue(modelID: "qwen3-test")
        manager.pause(modelID: "qwen3-test")
        XCTAssertThrowsError(try manager.run(modelID: "qwen3-test")) { error in
            XCTAssertEqual(error as? LocalModelManagerError, .paused)
        }
        XCTAssertEqual(manager.job(for: "qwen3-test")?.state, .paused(completedBytes: 0, totalBytes: catalog.entries[0].sizeBytes))
        manager.resume(modelID: "qwen3-test")
        XCTAssertEqual(manager.job(for: "qwen3-test")?.state, .queued)
        XCTAssertEqual(try manager.run(modelID: "qwen3-test").state, .installed)
    }

    func testQueueProcessesInFIFOOrder() throws {
        let catalog = fixtureCatalog().0
        let second = LocalModelCatalogEntry(
            schemaVersion: 1, id: "qwen35-test", family: "Qwen 3.5", revision: "rev-2",
            format: "mlx", quantization: "4bit", parameters: "2B", license: "Apache-2.0",
            source: "fixture", sizeBytes: catalog.entries[0].sizeBytes, contextLimit: 4_096,
            roles: ["chat", "decisions"], compatibility: .likely, measured: false,
            files: catalog.entries[0].files)
        let both = LocalModelCatalogRecord(schemaVersion: 1, version: "test-2", generatedAt: "2027-01-02",
                                entries: catalog.entries + [second])
        let source = makeSource()
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: both, root: "/models", fs: fs, source: source)
        try manager.enqueue(modelID: "qwen3-test")
        try manager.enqueue(modelID: "qwen35-test")
        let done = try manager.processQueue()
        XCTAssertEqual(done.map(\.modelID), ["qwen3-test", "qwen35-test"])
        XCTAssertEqual(manager.installedModels().map(\.manifest.id), ["qwen3-test", "qwen35-test"])
        // Enqueueing an installed model returns installed and does not download again.
        let secondRequestCount = source.requests.count
        let job = try manager.enqueue(modelID: "qwen3-test", revision: "rev-1")
        XCTAssertEqual(job.state, .installed)
        XCTAssertEqual(source.requests.count, secondRequestCount)
    }

    func testImportLocalDirectoryVerifiesAndPins() throws {
        let weights = weightsPart1 + weightsPart2
        let catalog = fixtureCatalog(weightHash: hash(weights)).0
        let fs = FakeModelFileSystem()
        fs.seed(path: "/incoming/config.json", data: configData)
        fs.seed(path: "/incoming/model.safetensors", data: weights)
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: makeSource())
        let imported = try manager.importLocalDirectory(path: "/incoming", modelID: "qwen3-test", revision: "rev-1")
        XCTAssertEqual(imported.manifest.id, "qwen3-test")
        XCTAssertEqual(imported.manifest.revision, "rev-1")
        XCTAssertEqual(imported.storageBytes, Int64(configData.count + weights.count))
        XCTAssertTrue(manager.isInstalled(modelID: "qwen3-test"))
        XCTAssertEqual(fs.fileSize("/models/installed/qwen3-test@rev-1/complete.marker"), Int64("complete:qwen3-test@rev-1".utf8.count))
        XCTAssertThrowsError(try manager.importLocalDirectory(path: "/incoming", modelID: "qwen3-test", revision: "rev-1")) { error in
            XCTAssertEqual(error as? LocalModelManagerError, .alreadyInstalled("qwen3-test"))
        }
        // Importing a folder that does not match the catalog files is refused.
        let fs2 = FakeModelFileSystem()
        fs2.seed(path: "/incoming/config.json", data: configData)
        fs2.seed(path: "/incoming/model.safetensors", data: Data([0, 0]))
        let manager2 = LocalModelManager(catalog: catalog, root: "/models", fs: fs2, source: makeSource())
        XCTAssertThrowsError(try manager2.importLocalDirectory(path: "/incoming", modelID: "qwen3-test", revision: "rev-1")) { error in
            guard case .sizeMismatch = error as? LocalModelManagerError else { return XCTFail("Expected sizeMismatch, got \(error)") }
        }
        XCTAssertFalse(manager2.isInstalled(modelID: "qwen3-test"))
        // A local folder with a new id still imports with a manifest and marker.
        let fs3 = FakeModelFileSystem()
        fs3.seed(path: "/local/weights.bin", data: Data([1, 2, 3]))
        let manager3 = LocalModelManager(catalog: catalog, root: "/models", fs: fs3, source: makeSource())
        let custom = try manager3.importLocalDirectory(path: "/local", modelID: "my-local-model", revision: "local-1")
        XCTAssertEqual(custom.manifest.files.count, 1)
        XCTAssertTrue(manager3.isInstalled(modelID: "my-local-model"))
    }

    func testMissingMarkerOrTamperedFileHidesInstalledModelAndCleanupRemovesIncomplete() throws {
        let catalog = fixtureCatalog().0
        let fs = FakeModelFileSystem()
        let manager = LocalModelManager(catalog: catalog, root: "/models", fs: fs, source: makeSource())
        try manager.enqueue(modelID: "qwen3-test")
        XCTAssertEqual(try manager.run(modelID: "qwen3-test").state, .installed)
        let weightsPath = "/models/installed/qwen3-test@rev-1/model.safetensors"
        let original = try fs.readData(weightsPath)

        // Tampering makes verification fail, so the model is no longer listed as installed.
        fs.seed(path: weightsPath, data: Data([0]))
        XCTAssertFalse(manager.isInstalled(modelID: "qwen3-test"))
        XCTAssertEqual(manager.installedModels(), [])
        XCTAssertFalse(manager.verifyInstalled(modelID: "qwen3-test", revision: "rev-1"))
        // A completion marker is required.
        fs.seed(path: weightsPath, data: original)
        XCTAssertTrue(manager.isInstalled(modelID: "qwen3-test"))
        try fs.removeItem("/models/installed/qwen3-test@rev-1/complete.marker")
        XCTAssertFalse(manager.isInstalled(modelID: "qwen3-test"))

        // Incomplete items: an installed folder without a marker, a staging folder, a partial folder.
        try fs.createDirectory("/models/staging/leftover")
        let before = manager.cleanupIncomplete()
        XCTAssertGreaterThanOrEqual(before, 2)
        XCTAssertFalse(fs.exists("/models/installed/qwen3-test@rev-1"))
        XCTAssertFalse(fs.exists("/models/staging/leftover"))
        XCTAssertEqual(manager.cleanupIncomplete(), 0)
    }

    func testSharedSettingsFileSchemaShape() throws {
        let settings = LocalSettingsFile.default
        let data = try settings.encoded()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(object.keys), LocalSettingsFile.allowedKeys)
        XCTAssertEqual(object["schemaVersion"] as? Int, 1)
        XCTAssertEqual(object["localOnly"] as? Bool, true)
        XCTAssertEqual(object["contextProfile"] as? String, "minimal")
        XCTAssertEqual(object["maxOutputTokens"] as? Int, 128)
        XCTAssertEqual(object["diagnosticsEnabled"] as? Bool, false)
        XCTAssertEqual(try LocalSettingsFile.decode(data), settings)

        var custom = settings
        custom.contextProfile = "extended"
        custom.localOnly = false
        custom.maxOutputTokens = 512
        custom.diagnosticsEnabled = true
        XCTAssertEqual(try LocalSettingsFile.decode(try custom.encoded()), custom)

        XCTAssertThrowsError(try LocalSettingsFile.decode(Data("{\"schemaVersion\":2,\"localOnly\":true,\"contextProfile\":\"minimal\",\"maxOutputTokens\":128,\"diagnosticsEnabled\":false}".utf8))) { error in
            XCTAssertEqual(error as? LocalSettingsFileError, .unsupportedVersion(2))
        }
        XCTAssertThrowsError(try LocalSettingsFile.decode(Data("{\"schemaVersion\":1,\"localOnly\":true,\"contextProfile\":\"minimal\",\"maxOutputTokens\":128,\"diagnosticsEnabled\":false,\"cloudFallback\":true}".utf8))) { error in
            XCTAssertEqual(error as? LocalSettingsFileError, .unknownKey("cloudFallback"))
        }
        var bad = settings
        bad.contextProfile = "huge"
        XCTAssertThrowsError(try bad.validate()) { error in
            XCTAssertEqual(error as? LocalSettingsFileError, .invalidValue("contextProfile"))
        }
        bad = settings
        bad.maxOutputTokens = 0
        XCTAssertThrowsError(try bad.validate()) { error in
            XCTAssertEqual(error as? LocalSettingsFileError, .invalidValue("maxOutputTokens"))
        }
        XCTAssertThrowsError(try LocalSettingsFile.decode(Data("not json".utf8)))
    }
}
