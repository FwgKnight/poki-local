import XCTest
@testable import Poki

final class LocalSpeechTests: XCTestCase {
    func testPushToTalkHappyPathAndCancelPaths() {
        var machine = PushToTalkStateMachine()
        XCTAssertEqual(machine.state, .idle)
        machine.handle(.release)
        XCTAssertEqual(machine.state, .idle, "Release while idle does nothing")

        machine.handle(.press)
        XCTAssertEqual(machine.state, .listening)
        XCTAssertFalse(machine.shouldStopRecognition)
        machine.handle(.partial("hel"))
        XCTAssertEqual(machine.state, .listening)
        machine.handle(.release)
        XCTAssertEqual(machine.state, .processing)
        machine.handle(.final("hello"))
        XCTAssertEqual(machine.state, .idle)
        XCTAssertTrue(machine.shouldStopRecognition)

        machine.handle(.press)
        machine.handle(.cancel)
        XCTAssertEqual(machine.state, .cancelled)
        XCTAssertTrue(machine.shouldStopRecognition)
        machine.handle(.final("late result"))
        XCTAssertEqual(machine.state, .cancelled, "A late result after cancel is ignored")
        machine.handle(.press)
        XCTAssertEqual(machine.state, .listening, "Press restarts after cancel")

        machine.handle(.release)
        machine.handle(.cancel)
        XCTAssertEqual(machine.state, .cancelled)
        XCTAssertTrue(machine.shouldStopRecognition)
    }

    func testPushToTalkFailureAndRestart() {
        var machine = PushToTalkStateMachine()
        machine.handle(.press)
        machine.handle(.failure("microphone denied"))
        XCTAssertEqual(machine.state, .failed("microphone denied"))
        machine.handle(.press)
        XCTAssertEqual(machine.state, .listening)
    }

    func testWhisperAdapterIsUnavailableByDefaultAndWithFlagOff() {
        let adapter = WhisperCppSpeechAdapter(flagCheck: { false })
        XCTAssertThrowsError(try adapter.prepare(modelSize: .base, language: .english)) { error in
            XCTAssertEqual(error as? SpeechRecognitionError, .notAvailable("whisper.cpp speech is off (flag poki.local.integration.speech.whisper is false)."))
        }
        let unlinked = WhisperCppSpeechAdapter(flagCheck: { true }, engine: nil)
        XCTAssertThrowsError(try unlinked.prepare(modelSize: .tiny, language: .simplifiedChinese)) { error in
            XCTAssertTrue(error is SpeechRecognitionError)
            if case .notAvailable(let message) = error as? SpeechRecognitionError {
                XCTAssertTrue(message.contains("not linked"))
            }
        }
    }

    func testWhisperAdapterWithInjectedFakeEngineSupportsSizeLanguageCancel() throws {
        var received: (SpeechModelSize, SpeechLanguage)?
        let adapter = WhisperCppSpeechAdapter(
            flagCheck: { true },
            engine: { samples, size, language in
                received = (size, language)
                return "words: \(samples.count) samples"
            })
        XCTAssertThrowsError(try adapter.transcribe(samples: [0.1])) { error in
            XCTAssertEqual(error as? SpeechRecognitionError, .notPrepared)
        }
        try adapter.prepare(modelSize: .small, language: .simplifiedChinese)
        XCTAssertEqual(adapter.modelSize, .small)
        XCTAssertEqual(adapter.language, .simplifiedChinese)
        XCTAssertEqual(try adapter.transcribe(samples: [0.1, 0.2]), "words: 2 samples")
        XCTAssertEqual(received?.0, .small)
        XCTAssertEqual(received?.1, .simplifiedChinese)

        adapter.cancel()
        XCTAssertThrowsError(try adapter.transcribe(samples: [0.1])) { error in
            XCTAssertEqual(error as? SpeechRecognitionError, .notPrepared, "Cancel clears the prepared state")
        }
        XCTAssertTrue(SpeechModelSize.allCases.map { $0.approximateDownloadNote }.allSatisfy { $0.contains("not downloaded") })
        XCTAssertEqual(SpeechLanguage.supported.count, 3)
    }

    func testTextToSpeechReportsWhetherVoiceNeedsNetwork() throws {
        let voices = [
            SpeechVoice(id: "net-en", name: "Cloud English", language: "en-US", requiresNetwork: true),
            SpeechVoice(id: "local-en", name: "Local English", language: "en-US", requiresNetwork: false),
            SpeechVoice(id: "local-zh", name: "Local Chinese", language: "zh-CN", requiresNetwork: false),
        ]
        let localOnly = try SystemTextToSpeechAdapter(availableVoices: voices).speak("hello", language: "en", allowNetworkVoices: false)
        XCTAssertEqual(localOnly.voiceID, "local-en")
        XCTAssertFalse(localOnly.needsNetwork)

        let onlyNetwork = [voices[0]]
        XCTAssertThrowsError(try SystemTextToSpeechAdapter(availableVoices: onlyNetwork).speak("hello", language: "en", allowNetworkVoices: false)) { error in
            XCTAssertEqual(error as? SpeechSynthesisError, .noVoiceForLanguage("en"), "No local voice: refused, no silent network use")
        }
        let allowed = try SystemTextToSpeechAdapter(availableVoices: onlyNetwork).speak("hello", language: "en", allowNetworkVoices: true)
        XCTAssertTrue(allowed.needsNetwork)

        let unlinked = SystemTextToSpeechAdapter(availableVoices: nil)
        XCTAssertThrowsError(try unlinked.speak("hello", language: "en", allowNetworkVoices: false)) { error in
            guard case .notAvailable? = error as? SpeechSynthesisError else { return XCTFail("expected notAvailable") }
        }
        XCTAssertEqual(SpeechVoiceSelector.choose(voices: voices, language: "zh", preferredID: "local-zh", allowNetworkVoices: false)?.id, "local-zh")
        XCTAssertEqual(SpeechVoiceSelector.choose(voices: voices, language: "en", preferredID: "net-en", allowNetworkVoices: false)?.id, "local-en", "A network preference falls back to a local voice when network voices are off")
        XCTAssertNil(SpeechVoiceSelector.choose(voices: voices, language: "fr", allowNetworkVoices: false))
    }
}
