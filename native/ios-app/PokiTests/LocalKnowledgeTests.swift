import XCTest
@testable import Poki

// Turn 14 persistent knowledge subsystem tests (sections 6-9). Foundation only, no UIKit.
// Not compiled on Linux; status IMPLEMENTED_UNVERIFIED until the iPhone build.
final class LocalKnowledgeTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore(clock: @escaping () -> Date) -> (LocalMemoryStore, InMemoryMemoryPersistence) {
        let persistence = InMemoryMemoryPersistence()
        return (LocalMemoryStore(persistence: persistence, now: clock), persistence)
    }

    private func testEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        return encoder
    }

    /// Builds a raw archive with a valid manifest for given records/profiles. Used to test corruption,
    /// old schema and secret refusal on import.
    private func rawArchive(recordsJSON: Data, profilesJSON: Data? = nil, schemaVersion: Int = 1,
                            createdAt: Date = Date(timeIntervalSince1970: 1_800_000_000)) throws -> Data {
        var payload: [LocalStoredZip.Entry] = [.init(path: "records.json", data: recordsJSON)]
        if let profilesJSON { payload.append(.init(path: "profiles.json", data: profilesJSON)) }
        let files = payload.map { KnowledgeArchiveFile(path: $0.path, sha256: LocalKnowledgeArchive.sha256Hex($0.data), bytes: $0.data.count) }.sorted { $0.path < $1.path }
        let contents = (["manifest.json"] + payload.map(\.path)).sorted()
        var counts: [String: Int] = [:]
        if let list = try? JSONSerialization.jsonObject(with: recordsJSON) as? [[String: Any]] {
            for item in list {
                if let kind = item["kind"] as? String { counts[kind, default: 0] += 1 }
            }
        }
        let checksum = LocalKnowledgeArchive.canonicalChecksum(format: "poki-knowledge-backup", schemaVersion: schemaVersion,
                                                                pokiBuild: "test", platform: "ios", createdAt: createdAt,
                                                                contents: contents, recordCounts: counts,
                                                                files: files, encrypted: false)
        let manifest = KnowledgeArchiveManifest(format: "poki-knowledge-backup", schemaVersion: schemaVersion,
                                                pokiBuild: "test", platform: "ios", createdAt: createdAt,
                                                contents: contents, recordCounts: counts, files: files,
                                                archiveChecksum: checksum, encrypted: false)
        var entries: [LocalStoredZip.Entry] = [.init(path: "manifest.json", data: try testEncoder().encode(manifest))]
        entries.append(contentsOf: payload)
        return try LocalStoredZip.build(entries)
    }

    private func legacyRecordJSON(id: UUID, kind: String, title: String, text: String) -> [String: Any] {
        [
            "id": id.uuidString, "kind": kind, "title": title, "text": text, "tags": [String](),
            "importance": 1.0, "createdAt": "2027-01-15T08:00:00Z", "updatedAt": "2027-01-15T08:00:00Z",
            "disabled": false,
        ]
    }

    // MARK: Store kinds and profiles

    func testFifteenKnowledgeKindsStayApartAndSearchableByTextAndFilter() throws {
        let (store, persistence) = makeStore(clock: { self.base })
        let kinds: [LocalMemoryKind] = [.generalUserMemory, .appKnowledge, .skill, .navigationKnowledge,
                                   .visualKnowledge, .taskHistory, .goodStrategy, .failedStrategy,
                                   .correction, .recordedMacro, .modelPerformance, .modelConfig,
                                   .userPreference, .experimentalKnowledge, .trainingDataset]
        XCTAssertEqual(kinds.count, 15)
        var ids: [UUID] = []
        for (index, kind) in kinds.enumerated() {
            let record = try store.add(kind: kind, title: "\(kind.rawValue) title", text: "knowledge for \(kind.rawValue)",
                                       tags: ["group\(index % 3)"], appBundleID: index % 2 == 0 ? "com.example.a" : nil,
                                       profile: KnowledgeProfile.productionID, platform: "ios")
            ids.append(record.id)
            XCTAssertEqual(record.kind, kind)
            XCTAssertEqual(record.schemaVersion, LocalMemoryStore.currentSchemaVersion)
            XCTAssertEqual(record.profile, KnowledgeProfile.productionID)
        }
        XCTAssertEqual(try store.search(MemoryQuery(text: "navigation_knowledge", limit: 20)).map(\.record.id), [ids[3]])
        XCTAssertEqual(store.search(MemoryQuery(kinds: [.goodStrategy, .failedStrategy], limit: 20)).count, 2)
        XCTAssertEqual(store.search(MemoryQuery(kinds: [.recordedMacro], limit: 20)).count, 1)
        XCTAssertEqual(store.search(MemoryQuery(tag: "group1", limit: 20)).count, 5)
        XCTAssertEqual(store.search(MemoryQuery(appBundleID: "com.example.a", limit: 20)).count, 8)
        XCTAssertEqual(store.search(MemoryQuery(profile: KnowledgeProfile.productionID, limit: 20)).count, 15)

        // Readable after reopening (model change or app build does not clear the file).
        let reopened = LocalMemoryStore(persistence: persistence, now: { self.base })
        try reopened.reload()
        XCTAssertEqual(reopened.records.count, 15)
        XCTAssertEqual(Set(reopened.records.map(\.kind)), Set(kinds))
        XCTAssertEqual(reopened.records.map(\.id), ids)
        XCTAssertEqual(reopened.lastMigratedFromVersion, nil)
    }

    func testProfilesCRUDIsolationExperimentalAndCleanSlate() throws {
        let (store, _) = makeStore(clock: { self.base })
        try store.reload()
        XCTAssertEqual(Set(store.profiles.map(\.kind)), [.production, .experimental, .cleanSlate])
        let productionRecord = try store.add(kind: .userPreference, title: "Tea", text: "prefers green tea")
        XCTAssertEqual(productionRecord.profile, KnowledgeProfile.productionID)

        try store.setActiveProfile(id: KnowledgeProfile.experimentalID)
        // Experiments cannot write into Production.
        XCTAssertThrowsError(try store.add(kind: .skill, title: "Bad", text: "open app", profile: KnowledgeProfile.productionID)) { error in
            XCTAssertEqual(error as? MemoryStoreError, .writeIntoProductionRefused)
        }
        let experiment = try store.add(kind: .goodStrategy, title: "Exp", text: "experimental step")
        XCTAssertEqual(experiment.profile, KnowledgeProfile.experimentalID)
        // Production knowledge is not active in Experimental, and the prompt sees only active profile.
        XCTAssertEqual(store.search(MemoryQuery(text: "green tea", limit: 10)).count, 0)
        XCTAssertEqual(store.selectForPrompt(query: MemoryQuery(text: "experimental", limit: 10)).recordIDs, [experiment.id])
        XCTAssertThrowsError(try store.update(id: productionRecord.id) { $0.profile = KnowledgeProfile.productionID; $0.text = "changed while experimental" }) { error in
            // Updating a production record's text is allowed only if it stays production; switching profile is refused.
            XCTAssertEqual(error as? MemoryStoreError, .writeIntoProductionRefused)
        }

        // Clean Slate runs with no learned knowledge and deletes nothing.
        try store.setActiveProfile(id: KnowledgeProfile.cleanSlateID)
        XCTAssertEqual(store.selectForPrompt(query: MemoryQuery(text: "experimental", limit: 10)).text, "")
        XCTAssertEqual(store.records.count, 2, "Clean Slate deletes nothing")
        try store.setActiveProfile(id: KnowledgeProfile.productionID)
        XCTAssertEqual(store.selectForPrompt(query: MemoryQuery(text: "green tea", limit: 10)).recordIDs, [productionRecord.id])

        // User-made profiles: create, copy, rename, delete.
        let custom = try store.createProfile(name: "Work")
        XCTAssertEqual(custom.kind, .custom)
        let copied = try store.copyProfile(id: KnowledgeProfile.productionID, newName: "Work Copy")
        XCTAssertEqual(copied.copiedFrom, KnowledgeProfile.productionID)
        XCTAssertTrue(store.records.contains { $0.profile == copied.id })
        XCTAssertThrowsError(try store.copyProfile(id: KnowledgeProfile.cleanSlateID, newName: "No"))
        try store.renameProfile(id: custom.id, to: "Work Renamed")
        XCTAssertEqual(store.profile(id: custom.id)?.name, "Work Renamed")
        XCTAssertThrowsError(try store.renameProfile(id: KnowledgeProfile.productionID, to: "Hacked")) { error in
            XCTAssertEqual(error as? MemoryStoreError, .profile("built-in profiles cannot be renamed"))
        }
        // Deleting a profile with records is refused unless explicitly requested.
        XCTAssertThrowsError(try store.deleteProfile(id: copied.id)) { error in
            guard case .profile = error as? MemoryStoreError else { return XCTFail("expected profile error") }
        }
        try store.deleteProfile(id: copied.id, deleteRecords: true)
        XCTAssertNil(store.profile(id: copied.id))
        XCTAssertFalse(store.records.contains { $0.profile == copied.id })
        XCTAssertThrowsError(try store.deleteProfile(id: KnowledgeProfile.experimentalID, deleteRecords: true))
        // Built-in profiles always remain.
        XCTAssertNotNil(store.profile(id: KnowledgeProfile.productionID))
        XCTAssertNotNil(store.profile(id: KnowledgeProfile.experimentalID))
        XCTAssertNotNil(store.profile(id: KnowledgeProfile.cleanSlateID))
    }

    func testPromotionRulesMoveExperimentalToProductionOnlyAfterCheck() throws {
        let (store, _) = makeStore(clock: { self.base })
        try store.setActiveProfile(id: KnowledgeProfile.experimentalID)
        let skill = try store.add(kind: .skill, title: "Open Camera", text: "launch camera and tap shutter")
        XCTAssertFalse(skill.approvedForUse, "new skill waits for owner approval")
        XCTAssertTrue(store.selectForPrompt(query: MemoryQuery(text: "camera", limit: 10)).recordIDs.isEmpty)
        _ = try store.approveRecord(id: skill.id)
        XCTAssertEqual(store.selectForPrompt(query: MemoryQuery(text: "camera", limit: 10)).recordIDs, [skill.id])

        var checkRuns = 0
        XCTAssertThrowsError(try store.promote(recordID: skill.id, check: { _ in
            checkRuns += 1
            return "check failed: missing evidence"
        })) { error in
            XCTAssertEqual(error as? MemoryStoreError, .promotionCheckFailed("check failed: missing evidence"))
        }
        XCTAssertEqual(store.record(id: skill.id)?.profile, KnowledgeProfile.experimentalID, "failed check changes nothing")
        let promoted = try store.promote(recordID: skill.id, check: { record in
            checkRuns += 1
            return record.kind == .skill && record.approvedForUse ? nil : "needs approved skill"
        })
        XCTAssertEqual(promoted.profile, KnowledgeProfile.productionID)
        XCTAssertEqual(checkRuns, 2)
        XCTAssertThrowsError(try store.promote(recordID: skill.id, check: { _ in nil })) { error in
            XCTAssertEqual(error as? MemoryStoreError, .promotionCheckFailed("only Experimental records can be promoted"))
        }
    }

    // MARK: Export, import, merge, restore

    func testExportImportRoundTripKeepsCrossPlatformMetadataAndNeedsApproval() throws {
        let (source, _) = makeStore(clock: { self.base })
        try source.loadIfNeeded()
        let general = try source.add(kind: .generalUserMemory, title: "Works in metres", text: "owner uses metric units", tags: ["units"])
        let skill = try source.add(kind: .skill, title: "Windows calculator", text: "use win+R calc", platform: "windows")
        _ = try source.approveRecord(id: skill.id)
        let macro = try source.add(kind: .recordedMacro, title: "Open Notes macro", text: "tap plus then type", platform: "ios")
        let modelConfig = try source.add(kind: .modelConfig, title: "Qwen config", text: "temperature 0, 4096 context", platform: "any")
        let dataset = try source.add(kind: .trainingDataset, title: "Math samples", text: "14 x 93 = 1302")
        _ = try source.add(kind: .failedStrategy, title: "Old tactic", text: "tap without look failed")
        _ = try source.add(kind: .modelPerformance, title: "Benchmark run", text: "40.6 tok/s")
        let custom = try source.createProfile(name: "Travel")
        let travel = try source.add(kind: .navigationKnowledge, title: "Station exit", text: "use exit B", profile: custom.id)

        let archive = try LocalKnowledgeArchive.export(store: source, selection: .all, build: "1234", platform: "ios", now: base)
        let entries = try LocalStoredZip.parse(archive)
        XCTAssertNotNil(entries.first { $0.path == "manifest.json" })
        let preview = try LocalKnowledgeArchive.inspect(archive)
        XCTAssertEqual(preview.manifest.format, "poki-knowledge-backup")
        XCTAssertEqual(preview.manifest.schemaVersion, LocalKnowledgeArchive.currentSchemaVersion)
        XCTAssertEqual(preview.manifest.pokiBuild, "1234")
        XCTAssertEqual(preview.manifest.platform, "ios")
        XCTAssertEqual(preview.manifest.createdAt, base)
        XCTAssertFalse(preview.manifest.encrypted)
        XCTAssertEqual(preview.manifest.archiveChecksum.count, 64)
        XCTAssertTrue(preview.manifest.contents.contains("manifest.json"))
        XCTAssertTrue(preview.manifest.contents.contains("records.json"))
        XCTAssertEqual(preview.manifest.files.count, 2)
        for file in preview.manifest.files {
            let entry = try XCTUnwrap(entries.first { $0.path == file.path })
            XCTAssertEqual(LocalKnowledgeArchive.sha256Hex(entry.data), file.sha256)
            XCTAssertEqual(entry.data.count, file.bytes)
        }
        XCTAssertEqual(preview.counts["skill"], 1)
        XCTAssertEqual(preview.records.count, 8)

        // Restore into a fresh store.
        let (target, _) = makeStore(clock: { self.base })
        try target.loadIfNeeded()
        let report = try LocalKnowledgeArchive.restore(into: target, data: archive, mode: .merge)
        XCTAssertEqual(report.imported, 8)
        XCTAssertEqual(report.added, 8)
        XCTAssertEqual(report.replaced, 0)
        XCTAssertEqual(report.skipped, 0)
        XCTAssertEqual(report.importedProfiles, 1)
        XCTAssertNotNil(target.profile(id: custom.id))
        let restoredGeneral = try XCTUnwrap(target.record(id: general.id))
        XCTAssertEqual(restoredGeneral.title, general.title)
        XCTAssertEqual(restoredGeneral.tags, general.tags)
        // Cross-platform metadata is kept.
        XCTAssertEqual(target.record(id: skill.id)?.platform, "windows")
        XCTAssertEqual(target.record(id: macro.id)?.platform, "ios")
        XCTAssertEqual(target.record(id: modelConfig.id)?.platform, "any")
        XCTAssertEqual(target.record(id: travel.id)?.profile, custom.id)
        XCTAssertEqual(target.record(id: dataset.id)?.kind, .trainingDataset)
        // Restored skills and macros come back unapproved and cannot enter a prompt yet.
        XCTAssertEqual(target.record(id: skill.id)?.approvedForUse, false)
        XCTAssertEqual(target.record(id: macro.id)?.approvedForUse, false)
        XCTAssertTrue(report.unapprovedSkills >= 2)
        XCTAssertTrue(target.selectForPrompt(query: MemoryQuery(text: "win+R", limit: 10)).recordIDs.isEmpty)
        XCTAssertFalse(target.selectForPrompt(query: MemoryQuery(text: "notes", limit: 10)).recordIDs.contains(macro.id))
        _ = try target.approveRecord(id: skill.id)
        XCTAssertEqual(target.selectForPrompt(query: MemoryQuery(text: "win+R", limit: 10)).recordIDs, [skill.id])
    }

    func testSelectiveExportAndRestoreAndDuplicateMergeAndReplace() throws {
        let (source, _) = makeStore(clock: { self.base })
        try source.loadIfNeeded()
        let macro = try source.add(kind: .recordedMacro, title: "Macro A", text: "tap A")
        let strategy = try source.add(kind: .goodStrategy, title: "Strategy A", text: "look then tap")
        let dataset = try source.add(kind: .trainingDataset, title: "Data A", text: "sample")
        let config = try source.add(kind: .modelConfig, title: "Config A", text: "context 8192")
        let perf = try source.add(kind: .modelPerformance, title: "Perf A", text: "35 tok/s")
        let app = try source.add(kind: .appKnowledge, title: "Messages", text: "send button bottom right", appBundleID: "com.apple.MobileSMS")
        let other = try source.add(kind: .visualKnowledge, title: "Icon", text: "blue circle")

        func count(_ selection: KnowledgeExportSelection) throws -> Int {
            let data = try LocalKnowledgeArchive.export(store: source, selection: selection, now: base)
            return try LocalKnowledgeArchive.inspect(data).records.count
        }
        XCTAssertEqual(try count(.macros), 1)
        XCTAssertEqual(try count(.strategies), 1)
        XCTAssertEqual(try count(.datasets), 1)
        XCTAssertEqual(try count(.modelConfigs), 1)
        XCTAssertEqual(try count(.benchmarkResults), 1)
        XCTAssertEqual(try count(.appBundleID("com.apple.MobileSMS")), 1)
        XCTAssertEqual(try count(.kind(.visualKnowledge)), 1)
        XCTAssertEqual(try count(.all), 7)

        // Selective restore: only macro and strategy from the whole archive.
        let whole = try LocalKnowledgeArchive.export(store: source, selection: .all, now: base)
        let (target, _) = makeStore(clock: { self.base })
        try target.loadIfNeeded()
        let selective = try LocalKnowledgeArchive.restore(into: target, data: whole, mode: .merge, selection: .kind(.goodStrategy))
        XCTAssertEqual(selective.imported, 1)
        XCTAssertEqual(target.records.map(\.id), [strategy.id])

        // Duplicate merge upserts by id and does not duplicate.
        let first = try LocalKnowledgeArchive.restore(into: target, data: whole, mode: .merge)
        XCTAssertEqual(first.added, 6)
        let second = try LocalKnowledgeArchive.restore(into: target, data: whole, mode: .merge)
        XCTAssertEqual(second.added, 0)
        XCTAssertEqual(second.replaced, 7)
        XCTAssertEqual(target.records.count, 7)
        XCTAssertEqual(Set(target.records.map(\.id)).count, 7)

        // Replace mode replaces all records.
        let macroOnly = try LocalKnowledgeArchive.export(store: source, selection: .macros, now: base)
        let replaced = try LocalKnowledgeArchive.restore(into: target, data: macroOnly, mode: .replace)
        XCTAssertEqual(replaced.imported, 1)
        XCTAssertEqual(target.records.map(\.id), [macro.id])
        XCTAssertNil(target.record(id: other.id))
        XCTAssertNotNil(target.profile(id: KnowledgeProfile.productionID))
        XCTAssertTrue(source.record(id: dataset.id) != nil && source.record(id: config.id) != nil && source.record(id: perf.id) != nil && source.record(id: app.id) != nil)
    }

    func testPassphraseEncryptionRoundTripAndWrongPassphrase() throws {
        let (source, _) = makeStore(clock: { self.base })
        try source.loadIfNeeded()
        _ = try source.add(kind: .generalUserMemory, title: "Secret-free note", text: "owner likes quiet mornings")
        let encrypted = try LocalKnowledgeArchive.export(store: source, selection: .all, build: "1", platform: "ios",
                                                         passphrase: "correct horse battery staple", now: base)
        let manifest = try LocalKnowledgeArchive.inspect(encrypted, passphrase: "correct horse battery staple") // sanity
        XCTAssertTrue(manifest.encrypted)
        XCTAssertEqual(manifest.records.count, 1)
        let entries = try LocalStoredZip.parse(encrypted)
        XCTAssertNotNil(entries.first { $0.path == "encrypted.bin" })
        XCTAssertNil(entries.first { $0.path == "records.json" }, "plaintext records are not present when encrypted")
        let rawPreview = try JSONSerialization.jsonObject(with: entries.first { $0.path == "manifest.json" }!.data) as? [String: Any]
        XCTAssertEqual(rawPreview?["encrypted"] as? Bool, true)
        XCTAssertTrue(try LocalKnowledgeArchive.inspect(encrypted, passphrase: "correct horse battery staple").manifest.encrypted)
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(encrypted, passphrase: nil)) { error in
            XCTAssertEqual(error as? KnowledgeArchiveError, .passphraseRequired)
        }
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(encrypted, passphrase: "wrong passphrase")) { error in
            XCTAssertEqual(error as? KnowledgeArchiveError, .wrongPassphraseOrCorrupt)
        }
        let (target, _) = makeStore(clock: { self.base })
        try target.loadIfNeeded()
        let report = try LocalKnowledgeArchive.restore(into: target, data: encrypted, passphrase: "correct horse battery staple")
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(target.records.first?.title, "Secret-free note")
        // Envelope records the documented KDF and iteration count.
        let envelopeData = try XCTUnwrap(entries.first { $0.path == "encrypted.bin" }?.data)
        let envelope = try XCTUnwrap(try JSONSerialization.jsonObject(with: envelopeData) as? [String: Any])
        XCTAssertEqual(envelope["kdf"] as? String, "PBKDF2-HMAC-SHA256")
        XCTAssertEqual(envelope["iterations"] as? Int, 120_000)
        XCTAssertNotNil(envelope["salt"])
    }

    func testCorruptArchiveAndBadChecksumRejected() throws {
        let (source, _) = makeStore(clock: { self.base })
        try source.loadIfNeeded()
        _ = try source.add(kind: .generalUserMemory, title: "Safe", text: "nothing secret")
        let archive = try LocalKnowledgeArchive.export(store: source, now: base)
        // Truncated/corrupt ZIP.
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(Data(archive.prefix(archive.count / 2))))
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(Data([0, 1, 2, 3])))
        var flipped = archive
        let bodyIndex = archive.count / 2
        flipped[bodyIndex] ^= 0xFF
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(flipped))
        // Valid ZIP, tampered records.json, old manifest checksum -> checksumMismatch.
        let entries = try LocalStoredZip.parse(archive)
        var tampered: [LocalStoredZip.Entry] = []
        for entry in entries {
            if entry.path == "records.json" {
                let text = String(decoding: entry.data, as: UTF8.self).replacingOccurrences(of: "Safe", with: "Tampered")
                tampered.append(.init(path: entry.path, data: Data(text.utf8)))
            } else { tampered.append(entry) }
        }
        let tamperedZip = try LocalStoredZip.build(tampered)
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(tamperedZip)) { error in
            guard case .checksumMismatch = error as? KnowledgeArchiveError else { return XCTFail("expected checksum mismatch, got \(error)") }
        }
        // Manifest archive checksum changed -> rejected.
        var badManifest: [LocalStoredZip.Entry] = []
        for entry in entries {
            if entry.path == "manifest.json" {
                var object = try XCTUnwrap(try JSONSerialization.jsonObject(with: entry.data) as? [String: Any])
                object["archiveChecksum"] = String(repeating: "0", count: 64)
                badManifest.append(.init(path: entry.path, data: try JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])))
            } else { badManifest.append(entry) }
        }
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(try LocalStoredZip.build(badManifest))) { error in
            guard case .checksumMismatch = error as? KnowledgeArchiveError else { return XCTFail("expected checksum mismatch") }
        }
        // Newer archive schema -> incompatible and nothing imported.
        let recordsData = try testEncoder().encode([MemoryRecord(
            id: UUID(), kind: .userNote, title: "New", text: "from future", tags: [], appBundleID: nil,
            importance: 1.0, createdAt: base, updatedAt: base, disabled: false, profile: "production",
            schemaVersion: LocalMemoryStore.currentSchemaVersion, platform: "ios", approvedForUse: true)])
        let futureArchive = try rawArchive(recordsJSON: recordsData, schemaVersion: 99, createdAt: base)
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(futureArchive)) { error in
            guard case .incompatibleSchema = error as? KnowledgeArchiveError else { return XCTFail("expected incompatible schema") }
        }
        // ZIP path traversal and duplicate names are rejected.
        XCTAssertThrowsError(try LocalStoredZip.build([.init(path: "../evil.json", data: Data())]))
        XCTAssertThrowsError(try LocalStoredZip.build([.init(path: "a", data: Data()), .init(path: "a", data: Data())]))
    }

    func testSecretsRefusedOnExportAndImportWithoutLeakingValues() throws {
        let (store, _) = makeStore(clock: { self.base })
        try store.loadIfNeeded()
        let secrets = [
            "password=hunter2",
            "Authorization: Bearer abcdefghijklmnop1234",
            "sk-abcdefghijklmnopqrstuvwx",
            "-----BEGIN PRIVATE KEY-----\nabc",
            "Cookie: sessionid=xyz",
        ]
        for (index, secret) in secrets.enumerated() {
            let record = try store.add(kind: .userNote, title: "Leak \(index)", text: "value \(secret)")
            XCTAssertThrowsError(try LocalKnowledgeArchive.export(store: store)) { error in
                guard case .secretRefused(let message) = error as? KnowledgeArchiveError else {
                    return XCTFail("expected secretRefused for \(index), got \(error)")
                }
                XCTAssertTrue(message.contains(record.id.uuidString))
                XCTAssertFalse(message.contains("hunter2"))
                XCTAssertFalse(message.contains("abcdefghijklmnop"))
                XCTAssertFalse(message.contains("sessionid=xyz"))
            }
            try store.delete(id: record.id)
        }
        // Secret inside an imported archive is refused before restore.
        let badJSON = try testEncoder().encode([MemoryRecord(
            id: UUID(), kind: .userNote, title: "Import leak", text: "api_key=supersecretvalue", tags: [],
            appBundleID: nil, importance: 1.0, createdAt: base, updatedAt: base, disabled: false,
            profile: "production", schemaVersion: LocalMemoryStore.currentSchemaVersion, platform: "ios", approvedForUse: true)])
        let badArchive = try rawArchive(recordsJSON: badJSON, createdAt: base)
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(badArchive)) { error in
            guard case .secretRefused(let message) = error as? KnowledgeArchiveError else { return XCTFail("expected secretRefused") }
            XCTAssertFalse(message.contains("supersecretvalue"))
        }
        let (target, _) = makeStore(clock: { self.base })
        try target.loadIfNeeded()
        XCTAssertThrowsError(try LocalKnowledgeArchive.restore(into: target, data: badArchive))
        XCTAssertTrue(target.records.isEmpty)
    }

    // MARK: Turn 19 portability checks

    func testExportTakenInOneProfileCannotSilentlyLandInAnotherOnImport() throws {
        let (source, _) = makeStore(clock: { self.base })
        try source.loadIfNeeded()
        try source.setActiveProfile(id: KnowledgeProfile.experimentalID)
        let experiment = try source.add(kind: .userNote, title: "Experimental note", text: "try this path")
        XCTAssertEqual(experiment.profile, KnowledgeProfile.experimentalID)
        let archive = try LocalKnowledgeArchive.export(store: source, selection: .all, now: base)
        let preview = try LocalKnowledgeArchive.inspect(archive)
        XCTAssertEqual(preview.manifest.sourceProfile, KnowledgeProfile.experimentalID)
        XCTAssertEqual(preview.records.first?.profile, KnowledgeProfile.experimentalID)

        // Target is in Production. Import must refuse instead of silently landing elsewhere.
        let (target, _) = makeStore(clock: { self.base })
        try target.loadIfNeeded()
        XCTAssertEqual(target.activeProfileID, KnowledgeProfile.productionID)
        XCTAssertThrowsError(try LocalKnowledgeArchive.restore(into: target, data: archive, mode: .merge)) { error in
            XCTAssertEqual(error as? KnowledgeArchiveError,
                           .profileMismatch(source: KnowledgeProfile.experimentalID,
                                            target: KnowledgeProfile.productionID))
        }
        XCTAssertTrue(target.records.isEmpty, "Refused import changes nothing")
        XCTAssertEqual(target.activeProfileID, KnowledgeProfile.productionID)

        // Explicit opt-in imports the record into its own Experimental profile, not Production.
        let report = try LocalKnowledgeArchive.restore(into: target, data: archive, mode: .merge,
                                                       allowCrossProfileImport: true)
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(target.record(id: experiment.id)?.profile, KnowledgeProfile.experimentalID)
        XCTAssertEqual(target.activeProfileID, KnowledgeProfile.productionID)
        XCTAssertTrue(target.selectForPrompt(query: MemoryQuery(text: "try this path", limit: 10)).recordIDs.isEmpty)
        try target.setActiveProfile(id: KnowledgeProfile.experimentalID)
        XCTAssertEqual(target.selectForPrompt(query: MemoryQuery(text: "try this path", limit: 10)).recordIDs, [experiment.id])

        // Same-profile import remains allowed without the opt-in flag.
        let (sameProfile, _) = makeStore(clock: { self.base })
        try sameProfile.loadIfNeeded()
        try sameProfile.setActiveProfile(id: KnowledgeProfile.experimentalID)
        let sameReport = try LocalKnowledgeArchive.restore(into: sameProfile, data: archive, mode: .merge)
        XCTAssertEqual(sameReport.imported, 1)
        XCTAssertEqual(sameProfile.record(id: experiment.id)?.profile, KnowledgeProfile.experimentalID)

        // Unknown profile metadata is rejected, never silently repaired into Production.
        let unknown = MemoryRecord(id: UUID(), kind: .userNote, title: "Lost profile", text: "unknown", tags: [],
                                   appBundleID: nil, importance: 1.0, createdAt: base, updatedAt: base,
                                   disabled: false, profile: "missing-profile",
                                   schemaVersion: LocalMemoryStore.currentSchemaVersion, platform: "ios",
                                   approvedForUse: true)
        let unknownArchive = try rawArchive(recordsJSON: try testEncoder().encode([unknown]), createdAt: base)
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(unknownArchive)) { error in
            guard case .invalidManifest(let message) = error as? KnowledgeArchiveError else {
                return XCTFail("expected invalidManifest, got \(error)")
            }
            XCTAssertTrue(message.contains("missing-profile"))
        }
    }

    func testPromotedExperimentKeepsItsOwnVersionHistoryAcrossExportAndImport() throws {
        let (source, _) = makeStore(clock: { self.base })
        try source.loadIfNeeded()
        try source.setActiveProfile(id: KnowledgeProfile.experimentalID)
        let record = try source.add(kind: .generalUserMemory, title: "Verified path", text: "open then verify")
        let promoted = try source.promote(recordID: record.id, check: { _ in nil })
        XCTAssertEqual(promoted.profile, KnowledgeProfile.productionID)
        XCTAssertEqual(promoted.history.count, 1)
        let first = try XCTUnwrap(promoted.history.first)
        XCTAssertEqual(first.version, 1)
        XCTAssertEqual(first.profile, KnowledgeProfile.experimentalID, "History keeps the experimental origin")
        XCTAssertEqual(first.title, "Verified path")
        XCTAssertEqual(first.text, "open then verify")
        XCTAssertTrue(first.reason.contains("promoted from Experimental to Production"))

        // Later edits do not erase the promotion history.
        let edited = try source.update(id: record.id) { $0.text = "open then verify twice" }
        XCTAssertEqual(edited.history, promoted.history)
        XCTAssertEqual(edited.profile, KnowledgeProfile.productionID)

        // Export from Production and import into another Production store keeps the history.
        try source.setActiveProfile(id: KnowledgeProfile.productionID)
        let archive = try LocalKnowledgeArchive.export(store: source, selection: .all, now: base)
        let (target, _) = makeStore(clock: { self.base })
        try target.loadIfNeeded()
        let report = try LocalKnowledgeArchive.restore(into: target, data: archive, mode: .merge)
        XCTAssertEqual(report.imported, 1)
        let restored = try XCTUnwrap(target.record(id: record.id))
        XCTAssertEqual(restored.profile, KnowledgeProfile.productionID)
        XCTAssertEqual(restored.history, promoted.history)
        XCTAssertEqual(restored.history.first?.profile, KnowledgeProfile.experimentalID)
        XCTAssertEqual(restored.history.first?.version, 1)
    }

    // MARK: Schema migration

    func testSchemaMigrationKeepsOldRecordsAndRejectsUnknownFuture() throws {
        // Old store file schemaVersion 1 (no profile/platform/approved fields).
        let oldRecord = legacyRecordJSON(id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!, kind: "user_note", title: "Old note", text: "kept")
        let oldEnvelope = try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "records": [oldRecord]])
        let persistence = InMemoryMemoryPersistence(stored: oldEnvelope)
        let store = LocalMemoryStore(persistence: persistence, now: { self.base })
        try store.reload()
        XCTAssertEqual(store.lastMigratedFromVersion, 1)
        let migrated = try XCTUnwrap(store.records.first)
        XCTAssertEqual(migrated.title, "Old note")
        XCTAssertEqual(migrated.schemaVersion, LocalMemoryStore.currentSchemaVersion)
        XCTAssertEqual(migrated.profile, KnowledgeProfile.productionID)
        XCTAssertEqual(migrated.platform, "ios")
        XCTAssertEqual(migrated.approvedForUse, true)
        XCTAssertNotNil(persistence.stored)

        // Old archive schema 1 with record schema 1 is migrated in memory.
        let oldJSON = try JSONSerialization.data(withJSONObject: [oldRecord])
        let oldArchive = try rawArchive(recordsJSON: oldJSON, createdAt: base)
        let preview = try LocalKnowledgeArchive.inspect(oldArchive)
        XCTAssertEqual(preview.migratedFromSchema, 1)
        XCTAssertEqual(preview.records.count, 1)
        XCTAssertEqual(preview.records[0].profile, KnowledgeProfile.productionID)
        XCTAssertEqual(preview.records[0].platform, "ios")
        XCTAssertEqual(preview.records[0].schemaVersion, LocalMemoryStore.currentSchemaVersion)

        let (target, _) = makeStore(clock: { self.base })
        try target.loadIfNeeded()
        let report = try LocalKnowledgeArchive.restore(into: target, data: oldArchive)
        XCTAssertEqual(report.imported, 1)
        XCTAssertEqual(report.migratedFromSchema, 1)
        XCTAssertEqual(target.records.first?.title, "Old note")

        // Unknown future record schema is rejected and changes nothing.
        let futureRecord: [String: Any] = [
            "id": UUID().uuidString, "kind": "user_note", "title": "Future", "text": "future", "tags": [String](),
            "importance": 1.0, "createdAt": "2027-01-15T08:00:00Z", "updatedAt": "2027-01-15T08:00:00Z",
            "disabled": false, "profile": "production", "schemaVersion": 99, "platform": "ios", "approvedForUse": true,
        ]
        let futureArchive = try rawArchive(recordsJSON: try JSONSerialization.data(withJSONObject: [futureRecord]), createdAt: base)
        XCTAssertThrowsError(try LocalKnowledgeArchive.inspect(futureArchive)) { error in
            guard case .incompatibleSchema = error as? KnowledgeArchiveError else { return XCTFail("expected incompatible schema") }
        }
    }

    // MARK: Backups

    func testBackupsSchedulePreUpgradeCheckpointsRetentionAndRollback() throws {
        var clock = base
        let (store, _) = makeStore(clock: { clock })
        try store.loadIfNeeded()
        let original = try store.add(kind: .generalUserMemory, title: "Original", text: "keep this")
        let files = InMemoryKnowledgeFileIO()
        let manager = LocalKnowledgeBackupManager(files: files, build: "test", platform: "ios", retention: 2, now: { clock })

        // Automatic backup is due once, then waits for the interval.
        let firstAuto = try XCTUnwrap(try manager.automaticBackupIfDue(store: store))
        XCTAssertTrue(firstAuto.hasPrefix("backups/auto-"))
        XCTAssertNil(try manager.automaticBackupIfDue(store: store))
        clock = base.addingTimeInterval(3600)
        XCTAssertNil(try manager.automaticBackupIfDue(store: store))
        clock = base.addingTimeInterval(24 * 3600 + 1)
        XCTAssertNotNil(try manager.automaticBackupIfDue(store: store))

        // Pre-upgrade backup is always written; old auto/pre-upgrade pruned by retention (2).
        let upgrade = try manager.backupBeforeUpgrade(store: store, fromVersion: "1.0", toVersion: "1.1")
        XCTAssertTrue(upgrade.contains("pre-upgrade-1.0-to-1.1"))
        clock = base.addingTimeInterval(2 * 24 * 3600)
        _ = try manager.automaticBackupIfDue(store: store, force: true)
        clock = base.addingTimeInterval(3 * 24 * 3600)
        _ = try manager.automaticBackupIfDue(store: store, force: true)
        let automaticAndUpgrade = try manager.listBackups().filter { $0.kind == .automatic || $0.kind == .preUpgrade }
        XCTAssertEqual(automaticAndUpgrade.count, 2, "retention keeps the newest two auto/pre-upgrade backups")

        // Named manual checkpoint survives retention.
        let checkpoint = try manager.createCheckpoint(store: store, name: "Before Big Change")
        XCTAssertTrue(checkpoint.hasPrefix("checkpoints/"))
        XCTAssertNotNil(try manager.listBackups().first { $0.kind == .checkpoint })
        try manager.pruneRetention()
        XCTAssertNotNil(try manager.listBackups().first { $0.kind == .checkpoint }, "named checkpoints are kept")
        XCTAssertThrowsError(try manager.createCheckpoint(store: store, name: "   ")) { error in
            XCTAssertEqual(error as? KnowledgeArchiveError, .backupInvalidName)
        }

        // Change store, restore named checkpoint, then rollback.
        let changed = try store.add(kind: .userNote, title: "Added later", text: "should vanish on restore")
        _ = try store.add(kind: .userNote, title: "Another", text: "also gone")
        let restored = try manager.restoreNamed("Before_Big_Change", into: store)
        XCTAssertEqual(restored.imported, 1)
        XCTAssertNotNil(store.record(id: original.id))
        XCTAssertNil(store.record(id: changed.id))
        XCTAssertNotNil(try manager.listBackups().first { $0.kind == .safety }, "restore writes a safety backup first")
        // Restoring a missing backup fails loudly.
        XCTAssertThrowsError(try manager.restoreNamed("missing-backup", into: store)) { error in
            XCTAssertEqual(error as? KnowledgeArchiveError, .backupNotFound("missing-backup"))
        }
        // Named checkpoints are protected from accidental deletion.
        XCTAssertThrowsError(try manager.deleteBackup(named: "Before_Big_Change"))
        // Automatic/upgrade backups can be deleted.
        let autoName = URL(fileURLWithPath: automaticAndUpgrade[0].path).deletingPathExtension().lastPathComponent
        XCTAssertNoThrow(try manager.deleteBackup(named: autoName))
    }
}

private extension LocalMemoryStore {
    /// Loads built-in profiles for a fresh store in tests without requiring an existing file.
    func loadIfNeeded() throws {
        try reload()
    }
}
