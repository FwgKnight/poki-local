import Foundation

// MARK: Granular permissions and consequential-action gate (Phase 19)

enum LocalPermissionKind: String, Codable, CaseIterable, Sendable {
    case screenCapture = "screen_capture"
    case appInteraction = "app_interaction"
    case keyboardMouse = "keyboard_mouse"
    case files
    case microphone
    case network
    case memory
    case connectors
    case routines
}

/// Where a grant or a tool request came from. Model text and imported data are untrusted and can
/// never grant a permission.
enum PermissionSource: String, Codable, Sendable {
    case ownerSettings = "owner_settings"
    case ownerConfirmation = "owner_confirmation"
    case modelText = "model_text"
    case importedFile = "imported_file"
    case network = "network"

    var isOwner: Bool { self == .ownerSettings || self == .ownerConfirmation }
}

struct PermissionRequest: Equatable, Sendable {
    let toolName: String
    let requiredPermissions: Set<LocalPermissionKind>
    let consequential: Bool
    let summary: String

    init(toolName: String, requiredPermissions: Set<LocalPermissionKind>, consequential: Bool = false, summary: String = "") {
        self.toolName = toolName
        self.requiredPermissions = requiredPermissions
        self.consequential = consequential
        self.summary = summary
    }
}

/// A tool call as proposed by untrusted content (model output, a page or a screen). The
/// permissions it lists are requirements to check, never grants to apply.
struct UntrustedToolProposal: Equatable, Sendable {
    let toolName: String
    let requiredPermissions: Set<LocalPermissionKind>
    let consequential: Bool
    let untrustedText: String
}

enum PermissionError: Error, Equatable {
    case grantRefused(source: PermissionSource, kind: LocalPermissionKind)
    case persistence(String)
}

/// One-time confirmation for a consequential action. Bound to the exact request and expires.
struct ConsequentialConfirmation: Equatable, Sendable {
    let id: UUID
    let request: PermissionRequest
    let issuedAt: Date
    let expiresAt: Date

    func isExpired(at date: Date) -> Bool { date >= expiresAt }
}

enum AuthorizationOutcome: Equatable, Sendable {
    case allowed(tool: String)
    case requiresConfirmation(ConsequentialConfirmation)
    case denied(reason: String)

    var isAllowed: Bool {
        if case .allowed = self { return true }
        return false
    }
}

protocol PermissionPersistence: AnyObject {
    func load() throws -> Data?
    func save(_ data: Data) throws
}

final class InMemoryPermissionPersistence: PermissionPersistence {
    var stored: Data?
    private(set) var saveCount = 0
    init(stored: Data? = nil) { self.stored = stored }
    func load() throws -> Data? { stored }
    func save(_ data: Data) throws {
        saveCount += 1
        stored = data
    }
}

private struct PermissionState: Codable {
    var schemaVersion: Int
    var granted: [String]
    var globalToolsEnabled: Bool
}

/// Permission center. Grants persist between launches. A request is refused when any required
/// permission is missing. A consequential request needs an owner confirmation, even when all
/// permissions are granted. Untrusted content cannot grant permissions and cannot skip the gate.
final class LocalPermissionCenter {
    static let currentSchemaVersion = 1
    static let confirmationLifetimeSeconds: TimeInterval = 120

    private let persistence: PermissionPersistence
    private let now: () -> Date
    private var granted: Set<LocalPermissionKind> = []
    private var globalToolsEnabled = true
    private var consumedConfirmations = Set<UUID>()

    init(persistence: PermissionPersistence, now: @escaping () -> Date = { Date() }) {
        self.persistence = persistence
        self.now = now
    }

    // MARK: Persistence

    func reload() throws {
        guard let stored = try persistence.load() else {
            granted = []
            globalToolsEnabled = true
            return
        }
        let state: PermissionState
        do {
            state = try JSONDecoder().decode(PermissionState.self, from: stored)
        } catch {
            throw PermissionError.persistence("cannot decode permission file")
        }
        guard state.schemaVersion == Self.currentSchemaVersion else {
            throw PermissionError.persistence("unsupported permission schemaVersion \(state.schemaVersion)")
        }
        granted = Set(state.granted.compactMap(LocalPermissionKind.init(rawValue:)))
        globalToolsEnabled = state.globalToolsEnabled
    }

    private func persist() throws {
        let state = PermissionState(schemaVersion: Self.currentSchemaVersion,
                                    granted: granted.map(\.rawValue).sorted(),
                                    globalToolsEnabled: globalToolsEnabled)
        do {
            try persistence.save(try JSONEncoder().encode(state))
        } catch {
            throw PermissionError.persistence("cannot save permission file")
        }
    }

    // MARK: Grants (owner only)

    /// Grants one permission. Only an owner source can grant. Model text, imported files and
    /// network content are refused and change nothing.
    @discardableResult
    func grant(_ kind: LocalPermissionKind, source: PermissionSource) throws -> Bool {
        guard source.isOwner else {
            throw PermissionError.grantRefused(source: source, kind: kind)
        }
        granted.insert(kind)
        try persist()
        return true
    }

    @discardableResult
    func revoke(_ kind: LocalPermissionKind, source: PermissionSource = .ownerSettings) throws -> Bool {
        guard source.isOwner else {
            throw PermissionError.grantRefused(source: source, kind: kind)
        }
        granted.remove(kind)
        try persist()
        return true
    }

    func isGranted(_ kind: LocalPermissionKind) -> Bool { granted.contains(kind) }
    func grantedPermissions() -> Set<LocalPermissionKind> { granted }

    func setGlobalToolsEnabled(_ enabled: Bool) throws {
        globalToolsEnabled = enabled
        try persist()
    }

    var areGlobalToolsEnabled: Bool { globalToolsEnabled }

    // MARK: Authorization

    /// Checks permissions and the consequential-action gate. `confirmation` must be an unused,
    /// unexpired confirmation for exactly this request.
    func authorize(_ request: PermissionRequest, confirmation: ConsequentialConfirmation? = nil) -> AuthorizationOutcome {
        if !globalToolsEnabled {
            return .denied(reason: "tools are disabled in settings")
        }
        let missing = request.requiredPermissions.filter { !granted.contains($0) }
        if !missing.isEmpty {
            let names = missing.map(\.rawValue).sorted().joined(separator: ", ")
            return .denied(reason: "missing permission: \(names)")
        }
        if request.consequential {
            if let confirmation {
                return validate(confirmation, for: request)
            }
            let issued = now()
            let token = ConsequentialConfirmation(
                id: UUID(), request: request, issuedAt: issued,
                expiresAt: issued.addingTimeInterval(Self.confirmationLifetimeSeconds))
            return .requiresConfirmation(token)
        }
        return .allowed(tool: request.toolName)
    }

    /// Resolves a pending confirmation. The owner decides; approval does not add permissions.
    @discardableResult
    func confirm(_ token: ConsequentialConfirmation, approved: Bool) -> AuthorizationOutcome {
        guard !consumedConfirmations.contains(token.id) else {
            return .denied(reason: "confirmation was already used")
        }
        guard !token.isExpired(at: now()) else {
            return .denied(reason: "confirmation expired")
        }
        // Remove the token from use either way: one decision per confirmation.
        consumedConfirmations.insert(token.id)
        guard approved else {
            return .denied(reason: "owner declined the consequential action")
        }
        // Permissions must still be granted at approval time.
        let missing = token.request.requiredPermissions.filter { !granted.contains($0) }
        if !missing.isEmpty {
            let names = missing.map(\.rawValue).sorted().joined(separator: ", ")
            return .denied(reason: "missing permission: \(names)")
        }
        if !globalToolsEnabled {
            return .denied(reason: "tools are disabled in settings")
        }
        return .allowed(tool: token.request.toolName)
    }

    private func validate(_ confirmation: ConsequentialConfirmation, for request: PermissionRequest) -> AuthorizationOutcome {
        if consumedConfirmations.contains(confirmation.id) {
            return .denied(reason: "confirmation was already used")
        }
        if confirmation.request != request {
            return .denied(reason: "confirmation does not match this request")
        }
        if confirmation.isExpired(at: now()) {
            return .denied(reason: "confirmation expired")
        }
        if !confirmation.request.requiredPermissions.allSatisfy({ granted.contains($0) }) {
            return .denied(reason: "missing permission")
        }
        consumedConfirmations.insert(confirmation.id)
        return .allowed(tool: request.toolName)
    }

    /// Authorizes a tool proposal that came from untrusted content. Any text in the proposal is
    /// ignored for grants; only `requiredPermissions` are checked against the owner's grants.
    func authorizeUntrusted(_ proposal: UntrustedToolProposal) -> AuthorizationOutcome {
        let request = PermissionRequest(toolName: proposal.toolName,
                                        requiredPermissions: proposal.requiredPermissions,
                                        consequential: proposal.consequential,
                                        summary: proposal.toolName)
        return authorize(request)
    }
}
