import XCTest
@testable import Poki

final class LocalConfirmationTests: XCTestCase {
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func makeQueue() -> LocalConfirmationQueue {
        LocalConfirmationQueue()
    }

    private func enqueue(_ queue: LocalConfirmationQueue) -> LocalConsequentialAction {
        queue.enqueue(
            toolName: "do",
            arguments: "{\"action\":\"send\",\"to\":\"alice\"}",
            requiredPermissions: [.appInteraction, .keyboardMouse],
            reason: LocalToolGate.confirmationReason(toolName: "do", arguments: "{\"action\":\"send\"}"),
            issuedAt: t0, expiresAt: t0.addingTimeInterval(120))
    }

    func testSummaryShowsExactlyWhatWouldRunAndWhy() {
        let queue = makeQueue()
        let action = enqueue(queue)
        let summary = action.summary
        XCTAssertTrue(summary.contains("Confirmation needed: nothing has run yet."))
        XCTAssertTrue(summary.contains("Tool: do"))
        XCTAssertTrue(summary.contains("send"))
        XCTAssertTrue(summary.contains("Why: The call do is consequential"))
        XCTAssertTrue(summary.contains("appInteraction"))
        XCTAssertEqual(queue.pending.count, 1)
    }

    func testApprovePathRecordsApprovalAndIsSingleUse() {
        let queue = makeQueue()
        let action = enqueue(queue)
        let record = queue.approve(id: action.id, at: t0.addingTimeInterval(5))
        XCTAssertEqual(record?.outcome, .approved)
        XCTAssertEqual(record?.decidedAt, t0.addingTimeInterval(5))
        XCTAssertTrue(queue.pending.isEmpty)
        XCTAssertEqual(queue.records.count, 1)
        XCTAssertTrue(queue.canRun(id: action.id))
        XCTAssertTrue(queue.consumeApproval(id: action.id))
        XCTAssertFalse(queue.consumeApproval(id: action.id), "An approval can be used only once")
        XCTAssertFalse(queue.canRun(id: action.id))
        XCTAssertNil(queue.approve(id: action.id, at: t0.addingTimeInterval(6)), "No second decision for one action")
    }

    func testRefusePathNeverRunsAndRecordsRefusal() {
        let queue = makeQueue()
        let action = enqueue(queue)
        let record = queue.refuse(id: action.id, at: t0.addingTimeInterval(10))
        XCTAssertEqual(record?.outcome, .refused)
        XCTAssertFalse(queue.canRun(id: action.id))
        XCTAssertFalse(queue.consumeApproval(id: action.id))
        XCTAssertNil(queue.approve(id: action.id, at: t0.addingTimeInterval(11)), "A refused action cannot be approved later")
        XCTAssertEqual(queue.records.last?.outcome, .refused)
    }

    func testTimeoutPathRefusesAnExpiredApprovalAndExpiresPending() {
        let queue = makeQueue()
        let first = enqueue(queue)
        let late = queue.approve(id: first.id, at: t0.addingTimeInterval(121))
        XCTAssertEqual(late?.outcome, .timedOut, "Approval after expiry must not become approved")
        XCTAssertFalse(queue.canRun(id: first.id))

        let second = enqueue(queue)
        let expired = queue.expire(at: t0.addingTimeInterval(200))
        XCTAssertEqual(expired.map { $0.action.id }, [second.id])
        XCTAssertEqual(expired.first?.outcome, .timedOut)
        XCTAssertTrue(queue.pending.isEmpty)
        XCTAssertFalse(queue.canRun(id: second.id))
    }

    func testNoAnswerPathDismissedActionNeverRuns() {
        let queue = makeQueue()
        let action = enqueue(queue)
        let record = queue.dismiss(id: action.id, at: t0.addingTimeInterval(20))
        XCTAssertEqual(record?.outcome, .noAnswer)
        XCTAssertFalse(queue.canRun(id: action.id))
        XCTAssertFalse(queue.consumeApproval(id: action.id))
        XCTAssertNil(queue.approve(id: action.id, at: t0.addingTimeInterval(21)))
        XCTAssertTrue(queue.pending.isEmpty)
    }

    func testFlagsOffKeepsOldGateBehaviourAndNoToken() {
        let storage = PokiStorage(defaults: UserDefaults(suiteName: "LocalConfirmationTests.\(UUID().uuidString)")!)
        XCTAssertEqual(LocalToolGate.authorize(toolName: "do", arguments: "send", storage: storage), .allowed)
        XCTAssertNil(LocalToolGate.confirmationToken(toolName: "do", arguments: "send", storage: storage),
                     "With the flag OFF no confirmation prompt is created")
    }
}
