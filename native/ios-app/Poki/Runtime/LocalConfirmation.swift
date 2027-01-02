import Foundation
import Combine

// Consequential-action confirmation flow for the local permission gate (turn 8).
// Status: IMPLEMENTED_UNVERIFIED. Pure logic is tested with a fake clock. The SwiftUI sheet is
// not compiled. When `poki.local.integration.permissions` is OFF the flow is never entered, so
// the old behaviour is unchanged.

/// What the owner sees and decides on. Plain text, no hidden work.
struct LocalConsequentialAction: Equatable, Identifiable, Sendable {
    let id: UUID
    let toolName: String
    let arguments: String
    let requiredPermissions: [LocalPermissionKind]
    let reason: String
    let issuedAt: Date
    let expiresAt: Date

    /// Exact description shown in the chat: what would run and why.
    var summary: String {
        let shownArguments = arguments.count > 400 ? String(arguments.prefix(400)) + "… (cut)" : arguments
        let permissions = requiredPermissions.map { $0.rawValue }.sorted().joined(separator: ", ")
        let formatter = ISO8601DateFormatter()
        return """
        Confirmation needed: nothing has run yet.
        Tool: \(toolName)
        What would run: \(toolName) with arguments: \(shownArguments.isEmpty ? "(none)" : shownArguments)
        Why: \(reason)
        Permissions needed: \(permissions.isEmpty ? "none" : permissions)
        Expires: \(formatter.string(from: expiresAt))
        """
    }
}

enum LocalConfirmationOutcome: String, Equatable, Sendable {
    case approved
    case refused
    case timedOut = "timed_out"
    case noAnswer = "no_answer"
}

struct LocalConfirmationRecord: Equatable, Sendable {
    let action: LocalConsequentialAction
    let outcome: LocalConfirmationOutcome
    let decidedAt: Date
    var approved: Bool { outcome == .approved }
}

protocol ConfirmationClock {
    func now() -> Date
}

struct SystemConfirmationClock: ConfirmationClock {
    func now() -> Date { Date() }
}

/// Synchronous, clock-injected queue behind the confirmation UI. Approve, refuse, timeout and
/// "no answer" each remove the action from `pending` and add one record. Only an approved
/// action can be consumed, and only once; every other path never authorises execution.
final class LocalConfirmationQueue {
    private(set) var pending: [LocalConsequentialAction] = []
    private(set) var records: [LocalConfirmationRecord] = []
    private var consumedApprovals: Set<UUID> = []

    func enqueue(toolName: String, arguments: String, requiredPermissions: [LocalPermissionKind], reason: String, issuedAt: Date, expiresAt: Date) -> LocalConsequentialAction {
        let action = LocalConsequentialAction(
            id: UUID(), toolName: toolName, arguments: arguments,
            requiredPermissions: requiredPermissions, reason: reason,
            issuedAt: issuedAt, expiresAt: expiresAt)
        pending.append(action)
        return action
    }

    func action(id: UUID) -> LocalConsequentialAction? {
        pending.first { $0.id == id } ?? records.last { $0.action.id == id }?.action
    }

    /// Owner approved. Expired actions become `timed_out`, never `approved`.
    @discardableResult
    func approve(id: UUID, at date: Date) -> LocalConfirmationRecord? {
        resolve(id: id, outcome: .approved, at: date)
    }

    @discardableResult
    func refuse(id: UUID, at date: Date) -> LocalConfirmationRecord? {
        resolve(id: id, outcome: .refused, at: date)
    }

    /// Owner closed or dismissed the prompt without answering. The action does not run.
    @discardableResult
    func dismiss(id: UUID, at date: Date) -> LocalConfirmationRecord? {
        resolve(id: id, outcome: .noAnswer, at: date)
    }

    /// Marks every expired pending action as `timed_out`.
    @discardableResult
    func expire(at date: Date) -> [LocalConfirmationRecord] {
        var expired: [LocalConfirmationRecord] = []
        for action in pending where date >= action.expiresAt {
            if let record = resolve(id: action.id, outcome: .timedOut, at: date) { expired.append(record) }
        }
        return expired
    }

    /// True only when the action has an approved record that has not yet been used.
    func canRun(id: UUID) -> Bool {
        records.contains { $0.action.id == id && $0.outcome == .approved } && !consumedApprovals.contains(id)
    }

    /// Single use: returns true once for an approved action, then never again.
    @discardableResult
    func consumeApproval(id: UUID) -> Bool {
        guard canRun(id: id) else { return false }
        consumedApprovals.insert(id)
        return true
    }

    private func resolve(id: UUID, outcome: LocalConfirmationOutcome, at date: Date) -> LocalConfirmationRecord? {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return nil }
        let action = pending.remove(at: index)
        let finalOutcome: LocalConfirmationOutcome = (outcome == .approved && date >= action.expiresAt) ? .timedOut : outcome
        let record = LocalConfirmationRecord(action: action, outcome: finalOutcome, decidedAt: date)
        records.append(record)
        return record
    }
}

/// Main-actor flow that the chat uses: queues the action, publishes it for the confirmation
/// sheet, waits for the owner, and ends with a timeout when the token expires.
@MainActor
final class LocalConfirmationFlow: ObservableObject {
    static let shared = LocalConfirmationFlow()

    @Published private(set) var pending: [LocalConsequentialAction] = []
    let queue = LocalConfirmationQueue()
    private var actions: [UUID: LocalConsequentialAction] = [:]
    private var waiters: [UUID: CheckedContinuation<Bool, Never>] = [:]
    private var timeoutTasks: [UUID: Task<Void, Never>] = [:]
    private var resolved: Set<UUID> = []

    /// Returns true only when the owner approved this exact call before it expired.
    func requestApproval(for token: ConsequentialConfirmation, toolName: String, arguments: String, reason: String) async -> Bool {
        let action = queue.enqueue(
            toolName: toolName,
            arguments: arguments,
            requiredPermissions: token.request.requiredPermissions.sorted { $0.rawValue < $1.rawValue },
            reason: reason,
            issuedAt: token.issuedAt,
            expiresAt: token.expiresAt)
        actions[action.id] = action
        pending = queue.pending
        let seconds = max(0, token.expiresAt.timeIntervalSinceNow)
        timeoutTasks[action.id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            await self?.finish(id: action.id, approved: false, outcome: .timedOut)
        }
        return await withCheckedContinuation { continuation in
            waiters[action.id] = continuation
        }
    }

    func approve(_ id: UUID) {
        _ = queue.approve(id: id, at: Date())
        finish(id: id, approved: queue.canRun(id: id), outcome: .approved)
    }

    func refuse(_ id: UUID) {
        _ = queue.refuse(id: id, at: Date())
        finish(id: id, approved: false, outcome: .refused)
    }

    func dismiss(_ id: UUID) {
        _ = queue.dismiss(id: id, at: Date())
        finish(id: id, approved: false, outcome: .noAnswer)
    }

    private func finish(id: UUID, approved: Bool, outcome: LocalConfirmationOutcome) {
        guard !resolved.contains(id) else { return }
        resolved.insert(id)
        timeoutTasks.removeValue(forKey: id)?.cancel()
        pending = queue.pending
        if let continuation = waiters.removeValue(forKey: id) {
            continuation.resume(returning: approved)
        }
    }
}
