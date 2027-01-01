import XCTest
@testable import PokiCore

final class MemoryImportNoteLimitTests: XCTestCase {
    func testFullLengthOwnerMemorySurvivesStorageAndTaskBrief() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        XCTAssertEqual(SkillStore.maxNoteLength, 5_000)
        let text = String(repeating: "a", count: 4_996) + " END"
        let note = try XCTUnwrap(store.remember(text, by: SkillStore.owner, locked: true))
        XCTAssertEqual(note.text, text)
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.notes.first?.text, text)
        let brief = reopened.taskBrief(for: "Open Calculator", apps: [])
        XCTAssertTrue(brief.text.contains(text))
        XCTAssertTrue(brief.notes.contains(where: { $0.id == note.id }))
        let replacement = String(repeating: "b", count: 5_000)
        reopened.editNote(note.id, text: replacement)
        XCTAssertEqual(SkillStore(url: url).notes.first?.text, replacement)
    }

    func testLongAppMemoriesKeepPromptBounded() {
        let store = SkillStore(url: nil)
        for i in 0..<8 {
            store.remember(String(repeating: "x", count: 4_996) + " \(i)", by: SkillStore.owner, app: "com.example.app", locked: true)
        }
        let brief = store.appMemoryBrief(for: "com.example.app")
        XCTAssertFalse(brief.notes.isEmpty)
        XCTAssertLessThanOrEqual(brief.text.count, SkillStore.maxBriefLength)
        XCTAssertTrue(brief.notes.allSatisfy { brief.text.contains($0.text) })
    }

    func testImportNormalizesStoredLinesBeforeDeduplicationAndReload() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("memory.json")
        let store = SkillStore(url: url)
        let text = String(repeating: "a", count: SkillStore.maxNoteLength)
        let backup = """
        {"schema":"poki.agent-backup/2","skills":[],"runs":[],"notes":[
        {"id":"one","text":"  \(text)first  ","by":"Poki","at":"2026-11-01T10:00:00Z"},
        {"id":"two","text":"\(text.uppercased())second","by":"Poki","at":"2026-11-01T10:00:00Z"},
        {"id":"blank","text":"   ","by":"Poki","at":"2026-11-01T10:00:00Z"}]}
        """
        try store.importData(Data(backup.utf8), by: SkillStore.owner)
        try store.importData(Data(backup.utf8), by: SkillStore.owner)
        let reopened = SkillStore(url: url)
        XCTAssertEqual(reopened.notes.map(\.text), [text])
        XCTAssertEqual(reopened.notes.map(\.id), ["one"])
    }

    func testFullStoreOwnBackupImportDoesNotDuplicateOrEvictNotes() throws {
        for pageWrite in [false, true] {
            let store = SkillStore(url: nil)
            store.remember("Unrelated oldest fact", by: "Poki")
            let text = String(repeating: "x", count: SkillStore.maxNoteLength - 1) + " suffix"
            if pageWrite { store.writePage(app: "com.example.app", text: text, by: "Poki") }
            else { store.remember(text, by: "Poki", app: "com.example.app") }
            for i in 2..<SkillStore.maxNotes { store.remember("Fact \(i)", by: "Poki") }
            let before = store.notes
            let exported = try store.exportData()
            let report = try store.importData(exported, by: SkillStore.owner)
            XCTAssertTrue(report.contains("0 notes added"), report)
            XCTAssertEqual(store.notes, before)
            XCTAssertNotNil(store.note("Unrelated oldest fact"))
        }
    }

    func testNormalizedImportMatchesAnExistingShortNote() throws {
        let store = SkillStore(url: nil)
        let original = try XCTUnwrap(store.remember("Existing fact", by: "Poki"))
        let backup = """
        {"schema":"poki.agent-backup/2","skills":[],"runs":[],"notes":[
        {"id":"new","text":"  Existing fact  ","by":"Poki","at":"2026-11-01T10:00:00Z"}]}
        """
        try store.importData(Data(backup.utf8), by: "Poki")
        XCTAssertEqual(store.notes.map(\.id), [original.id])
    }
}
