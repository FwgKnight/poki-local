import Foundation

// Speech adapters (charter Phase 16). Status: IMPLEMENTED_UNVERIFIED.
// No speech model is bundled and nothing here was run on an iPhone. whisper.cpp is not linked.
// The adapter reports NotAvailable unless a real engine is supplied, and never falls back to a
// cloud service.

enum SpeechRecognitionError: Error, Equatable {
    case notAvailable(String)
    case notPrepared
    case cancelled
    case engine(String)
}

enum SpeechModelSize: String, Codable, CaseIterable, Sendable {
    case tiny, base, small
    /// Rough size of the model file as a plain note, not a measurement.
    var approximateDownloadNote: String {
        switch self {
        case .tiny: return "tiny whisper.cpp model (tens of MB); not downloaded by Poki"
        case .base: return "base whisper.cpp model (about 150 MB); not downloaded by Poki"
        case .small: return "small whisper.cpp model (hundreds of MB); not downloaded by Poki"
        }
    }
}

struct SpeechLanguage: Equatable, Codable, Sendable {
    let code: String
    let displayName: String
    static let english = SpeechLanguage(code: "en", displayName: "English")
    static let simplifiedChinese = SpeechLanguage(code: "zh", displayName: "Chinese (Simplified)")
    static let auto = SpeechLanguage(code: "auto", displayName: "Detect language")
    static let supported: [SpeechLanguage] = [.english, .simplifiedChinese, .auto]
}

protocol SpeechRecognitionAdapter {
    var modelSize: SpeechModelSize { get }
    var language: SpeechLanguage { get set }
    func prepare(modelSize: SpeechModelSize, language: SpeechLanguage) throws
    func transcribe(samples: [Float]) throws -> String
    func cancel()
}

/// Flag for the whisper.cpp adapter. Default OFF so old behaviour is unchanged.
enum LocalSpeechFlags {
    static let whisperKey = "poki.local.integration.speech.whisper"
    static func whisperEnabled(in storage: PokiStorage = .live) -> Bool {
        storage.defaults.bool(forKey: whisperKey)
    }
}

/// whisper.cpp-shaped adapter. `engine` is the tiny bridge that a real whisper.cpp build would
/// supply; without it (the default here) every call fails with NotAvailable. Flag OFF also
/// returns NotAvailable.
final class WhisperCppSpeechAdapter: SpeechRecognitionAdapter {
    private(set) var modelSize: SpeechModelSize
    var language: SpeechLanguage
    private let flagCheck: () -> Bool
    private let engine: (([Float], SpeechModelSize, SpeechLanguage) throws -> String)?
    private var prepared = false
    private var cancelled = false

    init(flagCheck: @escaping () -> Bool = { LocalSpeechFlags.whisperEnabled() },
         engine: (([Float], SpeechModelSize, SpeechLanguage) throws -> String)? = nil,
         modelSize: SpeechModelSize = .base,
         language: SpeechLanguage = .english) {
        self.flagCheck = flagCheck
        self.engine = engine
        self.modelSize = modelSize
        self.language = language
    }

    func prepare(modelSize: SpeechModelSize, language: SpeechLanguage) throws {
        guard flagCheck() else {
            throw SpeechRecognitionError.notAvailable("whisper.cpp speech is off (flag \(LocalSpeechFlags.whisperKey) is false).")
        }
        guard engine != nil else {
            throw SpeechRecognitionError.notAvailable("whisper.cpp is not linked in this build; speech recognition is not available.")
        }
        self.modelSize = modelSize
        self.language = language
        self.prepared = true
        self.cancelled = false
    }

    func transcribe(samples: [Float]) throws -> String {
        guard flagCheck() else {
            throw SpeechRecognitionError.notAvailable("whisper.cpp speech is off.")
        }
        guard let engine else {
            throw SpeechRecognitionError.notAvailable("whisper.cpp is not linked in this build; speech recognition is not available.")
        }
        guard prepared else { throw SpeechRecognitionError.notPrepared }
        if cancelled { throw SpeechRecognitionError.cancelled }
        return try engine(samples, modelSize, language)
    }

    func cancel() {
        cancelled = true
        prepared = false
    }
}

// MARK: Push-to-talk state machine

enum PushToTalkState: Equatable, Sendable {
    case idle
    case listening
    case processing
    case cancelled
    case failed(String)
}

enum PushToTalkEvent: Equatable, Sendable {
    case press
    case release
    case cancel
    case partial(String)
    case final(String)
    case failure(String)
}

/// Push-to-talk state machine. Pure logic, tested without a microphone or an engine.
struct PushToTalkStateMachine: Equatable, Sendable {
    private(set) var state: PushToTalkState = .idle

    mutating func handle(_ event: PushToTalkEvent) {
        switch (state, event) {
        case (.idle, .press), (.cancelled, .press), (.failed, .press):
            state = .listening
        case (.listening, .release):
            state = .processing
        case (.listening, .cancel), (.processing, .cancel):
            state = .cancelled
        case (.listening, .partial), (.processing, .partial):
            break
        case (.processing, .final):
            state = .idle
        case (.listening, .failure(let message)), (.processing, .failure(let message)):
            state = .failed(message)
        case (.idle, .release), (.idle, .partial), (.idle, .final):
            break
        default:
            break
        }
    }

    /// True while the caller must stop the engine. Cancel takes effect at once.
    var shouldStopRecognition: Bool {
        state == .cancelled || state == .idle
    }
}

// MARK: Text to speech

struct SpeechVoice: Equatable, Sendable {
    let id: String
    let name: String
    let language: String
    /// True when the voice needs a network connection. A local-only choice must avoid it.
    let requiresNetwork: Bool
}

struct SpeechPlayback: Equatable, Sendable {
    let text: String
    let voiceID: String
    let voiceName: String
    let needsNetwork: Bool
}

protocol TextToSpeechAdapter {
    func voices() -> [SpeechVoice]
    func speak(_ text: String, language: String, allowNetworkVoices: Bool) throws -> SpeechPlayback
}

enum SpeechSynthesisError: Error, Equatable {
    case noVoiceForLanguage(String)
    case networkVoiceRefused(voiceID: String)
    case emptyText
    case notAvailable(String)
}

enum SpeechVoiceSelector {
    /// Picks a voice for the language. With `allowNetworkVoices == false` a network voice is
    /// never chosen; the result says plainly whether the chosen voice needs network.
    static func choose(voices: [SpeechVoice], language: String, preferredID: String? = nil, allowNetworkVoices: Bool) -> SpeechVoice? {
        let code = language.lowercased()
        let matches = voices.filter { $0.language.lowercased() == code || code == "auto" || $0.language.lowercased().hasPrefix(code + "-") }
        if let preferredID, let preferred = matches.first(where: { $0.id == preferredID }) {
            if preferred.requiresNetwork && !allowNetworkVoices { return matches.first { !$0.requiresNetwork } }
            return preferred
        }
        if !allowNetworkVoices { return matches.first { !$0.requiresNetwork } }
        return matches.first { !$0.requiresNetwork } ?? matches.first
    }
}

/// System speech adapter (AVSpeechSynthesizer shape). The real audio path is not implemented
/// here; when no local voice list is provided it returns NotAvailable rather than using network.
final class SystemTextToSpeechAdapter: TextToSpeechAdapter {
    private let availableVoices: [SpeechVoice]?

    init(availableVoices: [SpeechVoice]? = nil) {
        self.availableVoices = availableVoices
    }

    func voices() -> [SpeechVoice] {
        availableVoices ?? []
    }

    func speak(_ text: String, language: String, allowNetworkVoices: Bool) throws -> SpeechPlayback {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw SpeechSynthesisError.emptyText }
        guard let voices = availableVoices else {
            throw SpeechSynthesisError.notAvailable("system speech voices are not available in this build; text to speech is not wired to AVSpeechSynthesizer yet.")
        }
        guard let voice = SpeechVoiceSelector.choose(voices: voices, language: language, allowNetworkVoices: allowNetworkVoices) else {
            throw SpeechSynthesisError.noVoiceForLanguage(language)
        }
        if voice.requiresNetwork && !allowNetworkVoices {
            throw SpeechSynthesisError.networkVoiceRefused(voiceID: voice.id)
        }
        return SpeechPlayback(text: trimmed, voiceID: voice.id, voiceName: voice.name, needsNetwork: voice.requiresNetwork)
    }
}
