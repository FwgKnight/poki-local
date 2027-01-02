import Foundation

/// Configurable context profiles for local inference. These are conservative testing
/// configurations, not guaranteed safe limits. Real token counts come from the tokenizer.
enum LocalContextProfile: String, CaseIterable, Codable, Sendable {
    case minimal
    case conservative
    case balanced
    case extended

    /// Maximum input tokens allowed by the model's chat template for this profile.
    var inputTokenLimit: Int {
        switch self {
        case .minimal: 512
        case .conservative: 1_024
        case .balanced: 2_048
        case .extended: 4_096
        }
    }

    /// Tokens reserved for the generated answer inside the same context window.
    var reservedOutputTokens: Int {
        switch self {
        case .minimal: 128
        case .conservative: 256
        case .balanced: 384
        case .extended: 512
        }
    }

    /// Extra conservative headroom assumed necessary while the model is resident.
    var workingReserve: UInt64 {
        switch self {
        case .minimal: 0
        case .conservative: 128 * 1_048_576
        case .balanced: 384 * 1_048_576
        case .extended: 896 * 1_048_576
        }
    }

    var title: String {
        switch self {
        case .minimal: "Minimal (512 tokens)"
        case .conservative: "Conservative (1,024 tokens)"
        case .balanced: "Balanced (2,048 tokens)"
        case .extended: "Extended (4,096 tokens)"
        }
    }
}

/// Remembers a configuration that caused memory pressure. The same or a larger profile is
/// not repeated automatically; a smaller profile or a fresh model load is required.
struct LocalPressureGuard: Equatable, Sendable {
    static let cooldown: TimeInterval = 15

    private(set) var lastPressureAt: Date?
    private(set) var lastPressureProfile: LocalContextProfile?

    mutating func recordPressure(profile: LocalContextProfile, at date: Date = Date()) {
        lastPressureAt = date
        if let previous = lastPressureProfile {
            lastPressureProfile = previous.inputTokenLimit <= profile.inputTokenLimit ? previous : profile
        } else {
            lastPressureProfile = profile
        }
    }

    mutating func reset() {
        lastPressureAt = nil
        lastPressureProfile = nil
    }

    /// A reason to refuse this profile, or nil when it may run.
    func refusal(profile: LocalContextProfile, at date: Date = Date()) -> String? {
        if let lastPressureAt, date.timeIntervalSince(lastPressureAt) < Self.cooldown {
            return "Memory pressure is still recent. Wait a few seconds and retry locally."
        }
        if let blocked = lastPressureProfile, profile.inputTokenLimit >= blocked.inputTokenLimit {
            return "This context profile caused memory pressure before. Use a smaller profile or a fresh model load."
        }
        return nil
    }
}
