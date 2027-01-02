import XCTest
@testable import Poki

final class LocalMemoryStoreTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeStore(persistence: InMemoryMemoryPersistence = InMemoryMemoryPersistence(),
                           clock: @escaping () -> Date) -> LocalMemoryStore {
        LocalMemoryStore(persistence: persistence, now: clock)
    }

    func testAllEightKindsPersistAndReload() throws {
        let persistence = InMemoryMemoryPersistence()
        let store = makeStore(persistence: persistence, clock: { self.base })
        XCTAssertEqual(LocalMemoryKind.allCases.count, 18)
        let expected: [LocalMemoryKind] = [.userPreference, .conversationSummary, .appKnowledge, .taskHistory,
                                      .skill, .modelPerformance, .diagnosticHistory, .userNote,
                                      .generalUserMemory, .navigationKnowledge, .visualKnowledge,
                                      .goodStrategy, .failedStrategy, .correction, .recordedMacro,
                                      .modelConfig, .experimentalKnowledge, .trainingDataset]
        XCTAssertEqual(Set(LocalMemoryKind.allCases), Set(expected))
        for kind in expected {
            let record = try store.add(kind: kind, title: "\(kind.rawValue) title", text: "text for \(kind.rawValue)",
                                       tags: ["T1"], appBundleID: "com.example.app", importance: 1.0)
            XCTAssertFalse(record.disabled)
            XCTAssertEqual(record.createdAt, base)
        }
        XCTAssertEqual(store.records.count, 8)
        XCTAssertEqual(persistence.saveCount, 8)
        XCTAssertNotNil(persistence.stored)

        let reopened = makeStore(persistence: persistence, clock: { self.base })
        try reopened.reload()
        XCTAssertEqual(reopened.records, store.records)
        XCTAssertEqual(Set(reopened.records.map(\.kind)), Set(expected))
        XCTAssertEqual(reopened.search(MemoryQuery(tag: "t1", limit: 20)).count, 8)
        XCTAssertEqual(reopened.search(MemoryQuery(appBundleID: "com.example.app", limit: 20)).count, 8)
    }

    func testRelevanceRankingWeightsTitleBodyImportanceAndRecency() throws {
        let old = base.addingTimeInterval(-30 * 86_400)
        var clock = old
        let store = makeStore(clock: { clock })
        let titleMatch = try store.add(kind: .appKnowledge, title: "Calculator tips", text: "nothing else", importance: 1.0)
        clock = base
        let bodyMatch = try store.add(kind: .appKnowledge, title: "Phone tips", text: "the calculator is here", importance: 1.0)
        let bodyMatchTwice = try store.add(kind: .userNote, title: "Note", text: "calculator calculator", importance: 1.0)

        let results = store.search(MemoryQuery(text: "calculator", limit: 10))
        XCTAssertEqual(results.map(\.record.id), [bodyMatchTwice.id, titleMatch.id, bodyMatch.id])
        // Scores: title aged 30 days = 3 * 0.5 = 1.5; body recent = 1.0; body twice recent = 2.0.
        let scores = Dictionary(uniqueKeysWithValues: results.map { ($0.record.id, $0.score) })
        XCTAssertEqual(try XCTUnwrap(scores[titleMatch.id]), 1.5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(scores[bodyMatch.id]), 1.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(scores[bodyMatchTwice.id]), 2.0, accuracy: 1e-9)
        XCTAssertEqual(results[0].matchedTerms, ["calculator"])

        // Importance multiplies the score: the aged title match with importance 2 beats 2.0 body.
        _ = try store.update(id: titleMatch.id) { $0.importance = 2.0 }
        let ranked = store.search(MemoryQuery(text: "calculator", limit: 10))
        // update() moves updatedAt to `now` (base), so recency becomes 1: 3 * 2 = 6.
        XCTAssertEqual(ranked.first?.record.id, titleMatch.id)
        XCTAssertEqual(try XCTUnwrap(ranked.first?.score), 6.0, accuracy: 1e-9)
    }

    func testRecencyWeightingFavorsNewerRecords() throws {
        var clock = base.addingTimeInterval(-60 * 86_400)
        let store = makeStore(clock: { clock })
        let older = try store.add(kind: .userNote, title: "Alpha", text: "same words", importance: 1.0)
        clock = base
        let newer = try store.add(kind: .userNote, title: "Alpha", text: "same words", importance: 1.0)
        let results = store.search(MemoryQuery(text: "alpha", limit: 10))
        XCTAssertEqual(results.map(\.record.id), [newer.id, older.id])
        // Older is 60 days old: recency = 1 / (1 + 60/30) = 1/3.
        XCTAssertEqual(try XCTUnwrap(results[1].score), 1.0 / 3.0, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(results[0].score), 1.0, accuracy: 1e-9)
        // A future timestamp is clamped to age zero (no score above the base weight).
        XCTAssertLessThanOrEqual(results[0].score, 3.0)
    }

    func testFullTextSearchRequiresAllTermsAndMatchesCaseInsensitively() throws {
        let store = makeStore(clock: { self.base })
        _ = try store.add(kind: .skill, title: "Open Camera", text: "Use the camera app to scan", tags: ["photo"])
        _ = try store.add(kind: .skill, title: "Open Notes", text: "Write a note quickly", tags: ["writing"])
        XCTAssertEqual(store.search(MemoryQuery(text: "CAMERA scan", limit: 10)).count, 1)
        XCTAssertEqual(store.search(MemoryQuery(text: "camera note", limit: 10)).count, 0)
        XCTAssertEqual(store.search(MemoryQuery(text: "photo", limit: 10)).count, 1, "A tag match counts")
        XCTAssertEqual(store.search(MemoryQuery(text: "zzz", limit: 10)).count, 0)
        XCTAssertEqual(store.search(MemoryQuery(text: "camera", limit: 1)).count, 1)
        XCTAssertEqual(store.search(MemoryQuery(limit: 0)).count, 0)
        XCTAssertEqual(store.search(MemoryQuery(limit: 10)).count, 2, "An empty query lists all enabled records")
    }

    func testMetadataFiltersKindTagAppAndDisabled() throws {
        let store = makeStore(clock: { self.base })
        let a = try store.add(kind: .userPreference, title: "Dark mode", text: "prefers dark", tags: ["ui"], appBundleID: "com.a")
        let b = try store.add(kind: .appKnowledge, title: "Dark sky", text: "weather app", tags: ["weather"], appBundleID: "com.b")
        let c = try store.add(kind: .userPreference, title: "Dark notes", text: "notes app", tags: ["ui"], appBundleID: "com.b")
        _ = c
        try store.setDisabled(id: b.id, disabled: true)

        XCTAssertEqual(Set(store.search(MemoryQuery(kinds: [.userPreference])).map(\.record.id)), Set([a.id, c.id]))
        XCTAssertEqual(store.search(MemoryQuery(kinds: [.appKnowledge])).count, 0, "Disabled records are filtered by default")
        XCTAssertEqual(store.search(MemoryQuery(kinds: [.appKnowledge], includeDisabled: true)).map(\.record.id), [b.id])
        XCTAssertEqual(store.search(MemoryQuery(tag: "UI")).count, 2)
        XCTAssertEqual(store.search(MemoryQuery(appBundleID: "com.b")).map(\.record.id), [c.id])
        XCTAssertEqual(store.search(MemoryQuery(appBundleID: "com.b", includeDisabled: true)).count, 2)
        XCTAssertEqual(store.search(MemoryQuery(kinds: [.userPreference], tag: "weather")).count, 0)
        XCTAssertEqual(store.search(MemoryQuery(kinds: [.userPreference], appBundleID: "com.b")).map(\.record.id), [c.id])
        XCTAssertEqual(store.search(MemoryQuery(text: "dark", kinds: [.appKnowledge], includeDisabled: true)).map(\.record.id), [b.id])
    }

    func testUpdateAndDeleteMutateAndPersist() throws {
        var clock = base
        let persistence = InMemoryMemoryPersistence()
        let store = makeStore(persistence: persistence, clock: { clock })
        let record = try store.add(kind: .userNote, title: "Old", text: "old text", importance: 1.0)
        clock = base.addingTimeInterval(3_600)
        let updated = try store.update(id: record.id) {
            $0.title = "New"
            $0.text = "new text about trains"
            $0.tags = ["Travel"]
        }
        XCTAssertEqual(updated.title, "New")
        XCTAssertEqual(updated.updatedAt, clock)
        XCTAssertEqual(updated.createdAt, base)
        XCTAssertEqual(store.search(MemoryQuery(text: "trains")).map(\.record.id), [record.id])
        XCTAssertEqual(store.search(MemoryQuery(text: "old")).count, 0)
        XCTAssertEqual(store.search(MemoryQuery(tag: "travel")).count, 1)

        try store.delete(id: record.id)
        XCTAssertNil(store.record(id: record.id))
        XCTAssertEqual(store.records.count, 0)
        XCTAssertThrowsError(try store.delete(id: record.id)) { error in
            XCTAssertEqual(error as? MemoryStoreError, .notFound(record.id))
        }
        XCTAssertThrowsError(try store.update(id: record.id) { _ in }) { error in
            XCTAssertEqual(error as? MemoryStoreError, .notFound(record.id))
        }
        let reopened = makeStore(persistence: persistence, clock: { clock })
        try reopened.reload()
        XCTAssertTrue(reopened.records.isEmpty)
    }

    func testValidationRejectsInvalidRecords() {
        let store = makeStore(clock: { self.base })
        XCTAssertThrowsError(try store.add(kind: .userNote, title: "  ", text: "text")) { error in
            XCTAssertEqual(error as? MemoryStoreError, .invalidRecord("title is empty"))
        }
        XCTAssertThrowsError(try store.add(kind: .userNote, title: "Title", text: "")) { error in
            XCTAssertEqual(error as? MemoryStoreError, .invalidRecord("text is empty"))
        }
        XCTAssertThrowsError(try store.add(kind: .userNote, title: "Title", text: "text", importance: 0)) { error in
            XCTAssertEqual(error as? MemoryStoreError, .invalidRecord("importance must be 0.1..2.0"))
        }
        XCTAssertThrowsError(try store.add(kind: .userNote, title: "Title", text: "text", importance: 5))
        XCTAssertTrue(store.records.isEmpty)
    }

    func testOnlySelectedEnabledRecordsEnterThePrompt() throws {
        let store = makeStore(clock: { self.base })
        let selected = try store.add(kind: .userPreference, title: "Coffee", text: "owner likes oat latte", tags: ["drink"])
        let other = try store.add(kind: .userPreference, title: "Music", text: "owner likes jazz", tags: ["audio"])
        let disabled = try store.add(kind: .userNote, title: "Coffee secret", text: "disabled coffee note", tags: ["drink"])
        try store.setDisabled(id: disabled.id, disabled: true)

        var query = MemoryQuery(text: "coffee", limit: 10)
        query.includeDisabled = true
        let block = store.selectForPrompt(query: query)
        XCTAssertEqual(block.recordIDs, [selected.id], "Disabled and non-matching records never enter a prompt")
        XCTAssertTrue(block.text.contains("owner likes oat latte"))
        XCTAssertFalse(block.text.contains("jazz"))
        XCTAssertFalse(block.text.contains("disabled coffee note"))
        XCTAssertFalse(block.text.contains(other.title + ":"))

        // Deleted records also leave future selections.
        try store.delete(id: selected.id)
        let afterDelete = store.selectForPrompt(query: MemoryQuery(text: "coffee", limit: 10, includeDisabled: true))
        XCTAssertTrue(afterDelete.recordIDs.isEmpty)
        XCTAssertEqual(afterDelete.text, "")

        // The character limit only takes whole lines that fit, in ranked order.
        _ = try store.add(kind: .userNote, title: "A", text: "calculator one", tags: ["calc"])
        _ = try store.add(kind: .userNote, title: "B", text: "calculator two", tags: ["calc"])
        let limited = store.selectForPrompt(query: MemoryQuery(text: "calculator", limit: 10), characterLimit: 30)
        XCTAssertEqual(limited.recordIDs.count, 1)
        XCTAssertLessThanOrEqual(limited.text.count, 30)
        let full = store.selectForPrompt(query: MemoryQuery(text: "calculator", limit: 10), characterLimit: 1_200)
        XCTAssertEqual(full.recordIDs.count, 2)
        XCTAssertEqual(full.text.split(separator: "\n").count, 2)
    }

    func testExportImportMergeReplaceAndVersionGuard() throws {
        let persistence = InMemoryMemoryPersistence()
        let store = makeStore(persistence: persistence, clock: { self.base })
        let first = try store.add(kind: .taskHistory, title: "Task one", text: "opened calculator")
        let second = try store.add(kind: .taskHistory, title: "Task two", text: "sent a message")
        let export = try store.exportData()
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: export))

        // Import into an empty store (replace).
        let otherPersistence = InMemoryMemoryPersistence()
        let other = makeStore(persistence: otherPersistence, clock: { self.base })
        XCTAssertEqual(try other.importData(export, merge: false), 2)
        XCTAssertEqual(other.records.map(\.id), [first.id, second.id])

        // Merge upserts by id: changed record replaces, new record is added, untouched stays.
        var changed = other.records[0]
        changed.title = "Task one changed"
        let envelope = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "records": [
                ["id": changed.id.uuidString, "kind": "task_history", "title": "Task one changed",
                 "text": "changed text", "tags": [String](), "importance": 1.0,
                 "createdAt": "2027-01-15T08:00:00Z", "updatedAt": "2027-01-15T08:00:00Z", "disabled": false]
            ]
        ])
        let third = try store.add(kind: .skill, title: "Task three", text: "new skill")
        let thirdExport = try store.exportData()
        XCTAssertEqual(try other.importData(envelope, merge: true), 1)
        XCTAssertEqual(other.records.count, 2)
        XCTAssertEqual(other.record(id: first.id)?.title, "Task one changed")
        XCTAssertEqual(other.record(id: second.id)?.title, "Task two")
        XCTAssertNotNil(other.record(id: first.id))
        // Export of a different store merges in too.
        XCTAssertEqual(try other.importData(thirdExport, merge: true), 3)
        XCTAssertNotNil(other.record(id: third.id))

        // Replace mode replaces all records.
        XCTAssertEqual(try other.importData(export, merge: false), 2)
        XCTAssertNil(other.record(id: third.id))

        // Other versions and invalid records are rejected and change nothing.
        let future = Data(#"{"schemaVersion":3,"records":[]}"#.utf8)
        XCTAssertThrowsError(try other.importData(future)) { error in
            XCTAssertEqual(error as? MemoryStoreError, .unsupportedVersion(3))
        }
        let invalid = try JSONSerialization.data(withJSONObject: [
            "schemaVersion": 1,
            "records": [["id": UUID().uuidString, "kind": "user_note", "title": "", "text": "x",
                         "tags": [String](), "importance": 1.0,
                         "createdAt": "2027-01-15T08:00:00Z", "updatedAt": "2027-01-15T08:00:00Z", "disabled": false]]
        ])
        XCTAssertThrowsError(try other.importData(invalid)) { error in
            XCTAssertEqual(error as? MemoryStoreError, .invalidRecord("title is empty"))
        }
        XCTAssertEqual(other.records.count, 2)
        XCTAssertThrowsError(try other.importData(Data("not json".utf8)))
    }

    func testReloadRejectsCorruptOrFutureFile() throws {
        let future = InMemoryMemoryPersistence(stored: Data(#"{"schemaVersion":3,"records":[]}"#.utf8))
        let store = makeStore(persistence: future, clock: { self.base })
        XCTAssertThrowsError(try store.reload()) { error in
            XCTAssertEqual(error as? MemoryStoreError, .unsupportedVersion(3))
        }
        let corrupt = InMemoryMemoryPersistence(stored: Data([0, 1, 2]))
        let store2 = makeStore(persistence: corrupt, clock: { self.base })
        XCTAssertThrowsError(try store2.reload()) { error in
            guard case .persistence = error as? MemoryStoreError else { return XCTFail("Expected persistence error") }
        }
        let empty = makeStore(clock: { self.base })
        try empty.reload()
        XCTAssertTrue(empty.records.isEmpty)
    }
}
