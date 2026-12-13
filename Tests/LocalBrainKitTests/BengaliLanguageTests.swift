import Foundation
import XCTest
@testable import LocalBrainKit

final class BengaliLanguageTests: XCTestCase {
    func testSpokenLanguageModeMetadataAndCodable() throws {
        XCTAssertEqual(SpokenLanguageMode.allCases, [.auto, .english, .bengali])

        XCTAssertEqual(SpokenLanguageMode.auto.displayName, "Auto (EN + বাংলা)")
        XCTAssertEqual(SpokenLanguageMode.english.displayName, "English")
        XCTAssertEqual(SpokenLanguageMode.bengali.displayName, "বাংলা (Bengali)")

        XCTAssertEqual(SpokenLanguageMode.auto.shortLabel, "Auto")
        XCTAssertEqual(SpokenLanguageMode.english.shortLabel, "EN")
        XCTAssertEqual(SpokenLanguageMode.bengali.shortLabel, "বাংলা")

        XCTAssertEqual(SpokenLanguageMode.auto.whisperLanguageHint, "")
        XCTAssertEqual(SpokenLanguageMode.english.whisperLanguageHint, "en")
        XCTAssertEqual(SpokenLanguageMode.bengali.whisperLanguageHint, "bn")

        for mode in SpokenLanguageMode.allCases {
            let encoded = try JSONEncoder().encode(mode)
            let decoded = try JSONDecoder().decode(SpokenLanguageMode.self, from: encoded)
            XCTAssertEqual(decoded, mode)
        }
    }

    func testBengaliScriptAndSpeechLanguageDetection() {
        XCTAssertTrue(SpokenLanguageDetector.containsBengaliScript("আমি ভালো আছি।"))
        XCTAssertTrue(SpokenLanguageDetector.containsBengaliScript("Xcode এর error টা কী?"))
        XCTAssertFalse(SpokenLanguageDetector.containsBengaliScript("Hello world!"))
        XCTAssertFalse(SpokenLanguageDetector.containsBengaliScript(""))
        XCTAssertFalse(SpokenLanguageDetector.containsBengaliScript("🚀✨ 123"))
        XCTAssertFalse(SpokenLanguageDetector.containsBengaliScript("।"))

        XCTAssertEqual(SpokenLanguageDetector.detectSpeechLanguage(of: "শুভ সকাল।"), .bengali)
        XCTAssertEqual(SpokenLanguageDetector.detectSpeechLanguage(of: "Good morning."), .english)
    }

    func testExplicitRequestedResponseLanguageInEnglishAndBengali() {
        let bengaliRequests = [
            "Please respond in Bengali.",
            "Can you speak Bangla?",
            "Talk to me in Bengali please",
            "Say it in Bangla!",
            "Switch to Bengali",
            "Use Bangla from now on",
            "Answer in Bengali",
            "বাংলায় বলো।",
            "আমাকে বাংলাতে উত্তর দাও",
            "বাংলায় কথা বলো",
            // Decomposed য় (U+09AF + U+09BC) vs precomposed U+09DF
            "বাংলা\u{09DF} বলো",
            "বাংলা\u{09AF}\u{09BC} বলো"
        ]
        for request in bengaliRequests {
            XCTAssertEqual(
                SpokenLanguageDetector.requestedResponseLanguage(in: request),
                .bengali,
                "Expected .bengali for: \(request)"
            )
        }

        let englishRequests = [
            "Switch to English",
            "Go back to English please.",
            "Respond in English",
            "Reply in English!",
            "Speak English now",
            "ইংরেজিতে বলো।",
            "ইংরেজিতে উত্তর দাও"
        ]
        for request in englishRequests {
            XCTAssertEqual(
                SpokenLanguageDetector.requestedResponseLanguage(in: request),
                .english,
                "Expected .english for: \(request)"
            )
        }

        XCTAssertNil(SpokenLanguageDetector.requestedResponseLanguage(in: "What is photosynthesis?"))
        XCTAssertNil(SpokenLanguageDetector.requestedResponseLanguage(in: "Search within englishman history"))
        XCTAssertNil(SpokenLanguageDetector.requestedResponseLanguage(in: "   "))
    }

    func testExplicitLanguagePrecedenceWhenBothLanguagesMentioned() {
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "Translate this English text to Bengali"),
            .bengali
        )
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "Translate this text in English to Bengali"),
            .bengali
        )
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "Translate into Bangla this sentence in English"),
            .bengali
        )
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "Don’t reply in English, respond in Bengali"),
            .bengali
        )
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "Translate this Bengali text to English"),
            .english
        )
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "Stop speaking in Bengali, switch to English"),
            .english
        )
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "আমি বাংলায় লিখছি, কিন্তু ইংরেজিতে উত্তর দাও"),
            .english
        )
        XCTAssertEqual(
            SpokenLanguageDetector.requestedResponseLanguage(in: "এই ইংরেজিতে লেখাটা বাংলায় বলো"),
            .bengali
        )
    }

    func testEffectiveResponseLanguageModesAndStickyFollowUps() {
        // Turn 1: user tells Clicky to respond in Bengali while in Auto mode.
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "Please respond in Bengali"
            ),
            .bengali
        )

        // Turn 2: follow-up in English stays sticky in Bengali (both via prior user request and Bengali assistant reply).
        let historyAfterExplicitRequest = [
            TurnHistoryExchange(
                userTranscript: "Please respond in Bengali",
                assistantResponse: "অবশ্যই, আমি বাংলায় উত্তর দেব।"
            )
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "What is photosynthesis?",
                conversationHistory: historyAfterExplicitRequest
            ),
            .bengali
        )

        // Sticky even if prior assistant reply had not yet switched to Bengali script.
        let historyAfterRequestOnly = [
            TurnHistoryExchange(
                userTranscript: "Respond in Bengali",
                assistantResponse: "Sure."
            )
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "Tell me about stars",
                conversationHistory: historyAfterRequestOnly
            ),
            .bengali
        )

        // Turn 3: subsequent follow-up stays Bengali via assistant's Bengali response.
        let historyAfterBengaliAnswer = [
            TurnHistoryExchange(
                userTranscript: "What is photosynthesis?",
                assistantResponse: "সালোকসংশ্লেষণ হলো উদ্ভিদের খাদ্য তৈরির প্রক্রিয়া।"
            )
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "Tell me more",
                conversationHistory: historyAfterBengaliAnswer
            ),
            .bengali
        )

        // Turn 4: user explicitly switches back to English.
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "Switch back to English",
                conversationHistory: historyAfterBengaliAnswer
            ),
            .english
        )

        // Turn 5: after switching back to English, follow-up stays English.
        let historyAfterEnglishSwitch = [
            TurnHistoryExchange(
                userTranscript: "Switch back to English",
                assistantResponse: "Sure, I will reply in English now."
            )
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "What is gravity?",
                conversationHistory: historyAfterEnglishSwitch
            ),
            .english
        )

        // Bengali script in transcript forces Bengali even in .english mode unless explicitly asking for English.
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .english,
                transcript: "আবহাওয়া কেমন?"
            ),
            .bengali
        )
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .english,
                transcript: "আমাকে ইংরেজিতে উত্তর দাও"
            ),
            .english
        )

        // .bengali mode replies in Bengali for English prompts unless user asks for English.
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .bengali,
                transcript: "Explain recursion briefly"
            ),
            .bengali
        )
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .bengali,
                transcript: "Answer in English"
            ),
            .english
        )

        // .english mode stays English for English prompts even if prior history was Bengali.
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .english,
                transcript: "Explain recursion briefly",
                conversationHistory: historyAfterBengaliAnswer
            ),
            .english
        )
    }

    func testTurnPromptPlannerCrossBackendBengaliParityAndEnglishInvariance() throws {
        let expectedInstruction = try XCTUnwrap(
            SpokenLanguageDetector.responseLanguageInstruction(for: .bengali)
        )
        XCTAssertNil(SpokenLanguageDetector.responseLanguageInstruction(for: .english))

        let fakeImage = Data([0xFF, 0xD8, 0xFF, 0xE0])

        // 1. Studio Broker (vision screen turn)
        let studioEnglish = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "What is on my screen?",
                screenshotImageData: fakeImage,
                screenshotWidthInPixels: 1280,
                screenshotHeightInPixels: 800,
                modelId: "qwen3.5-9b-4bit"
            )
        )
        let studioEnglishExplicit = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "What is on my screen?",
                screenshotImageData: fakeImage,
                screenshotWidthInPixels: 1280,
                screenshotHeightInPixels: 800,
                modelId: "qwen3.5-9b-4bit",
                responseLanguage: .english
            )
        )
        XCTAssertEqual(studioEnglish, studioEnglishExplicit)
        XCTAssertFalse(studioEnglish.messages[0].content.contains("বাংলা"))

        let studioBengali = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "আমার স্ক্রিনে কী আছে?",
                screenshotImageData: fakeImage,
                screenshotWidthInPixels: 1280,
                screenshotHeightInPixels: 800,
                modelId: "qwen3.5-9b-4bit",
                responseLanguage: .bengali
            )
        )
        XCTAssertEqual(studioBengali.userImages, [fakeImage])
        XCTAssertTrue(studioBengali.messages[0].content.hasSuffix("\n\n" + expectedInstruction))

        // 2. T3 Pi (chat turn)
        let piT3Bengali = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "সালোকসংশ্লেষণ কী?",
                modelId: "claude-sonnet-4-5",
                responseLanguage: .bengali
            )
        )
        XCTAssertTrue(piT3Bengali.userImages.isEmpty)
        XCTAssertTrue(piT3Bengali.messages[0].content.hasSuffix("\n\n" + expectedInstruction))

        // 3. Text-only T3 Maple (Screen->OCR fallback, 0 images)
        let mapleBengali = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "এই পেজে কী লেখা আছে?",
                screenshotImageData: fakeImage,
                screenshotWidthInPixels: 1280,
                screenshotHeightInPixels: 800,
                modelId: "maple-local-text",
                mapleTextOnlyFallbackFromScreen: true,
                screenOCRText: "Build succeeded with 0 warnings",
                screenAppName: "Xcode",
                responseLanguage: .bengali
            )
        )
        XCTAssertTrue(mapleBengali.userImages.isEmpty)
        XCTAssertEqual(mapleBengali.turnLabel, "Screen→OCR")
        XCTAssertTrue(mapleBengali.messages[0].content.hasSuffix("\n\n" + expectedInstruction))

        // 4. Pinned inkDescribe (.naming) MUST stay byte-for-byte untouched
        let inkNaming = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "What is this?",
                inkPlan: InkTurnPlan(
                    kind: .naming,
                    turnHeader: "ink-describe",
                    sendsAccessibilityBlock: false,
                    sendsHistory: false
                ),
                usableInk: TurnInkInput(
                    markKind: .circle,
                    markerColourName: "yellow",
                    gestureSummary: "circled a button",
                    accessibilityBlock: "Save button",
                    markedCropImageData: fakeImage
                ),
                screenshotImageData: fakeImage,
                screenshotWidthInPixels: 1280,
                screenshotHeightInPixels: 800,
                modelId: "qwen3.5-9b-4bit",
                responseLanguage: .bengali
            )
        )
        XCTAssertEqual(inkNaming.messages[0].content, LocalPrompts.inkDescribe)

        // 5. Text-only failover retargeting preserves Bengali instruction without altering English
        let failoverBengali = TurnPromptPlanner.retargetingForTextOnlyFailover(studioBengali.messages)
        XCTAssertEqual(
            failoverBengali[0].content,
            SelectionContext.selectedTextQuestionSystemPrompt + "\n\n" + expectedInstruction
        )
        XCTAssertTrue(failoverBengali.allSatisfy { $0.images.isEmpty })

        let failoverEnglish = TurnPromptPlanner.retargetingForTextOnlyFailover(studioEnglish.messages)
        XCTAssertEqual(
            failoverEnglish[0].content,
            SelectionContext.selectedTextQuestionSystemPrompt
        )
    }

    func testVoiceSTTAndTTSPreferencesMetadataAndCodable() throws {
        XCTAssertEqual(VoiceSTTPreference.allCases, [.auto, .speechServer, .onDeviceCPU, .appleBuiltIn])
        XCTAssertEqual(VoiceSTTPreference.auto.displayName, "Auto (Best Available)")
        XCTAssertEqual(VoiceSTTPreference.speechServer.displayName, "Studio Speech Server (8301)")
        XCTAssertEqual(VoiceSTTPreference.onDeviceCPU.displayName, "On-Device Whisper (CPU)")
        XCTAssertEqual(VoiceSTTPreference.appleBuiltIn.displayName, "Apple Speech (en-US)")

        XCTAssertEqual(VoiceSTTPreference.auto.shortLabel, "Auto")
        XCTAssertEqual(VoiceSTTPreference.speechServer.shortLabel, "Speech Server")
        XCTAssertEqual(VoiceSTTPreference.onDeviceCPU.shortLabel, "Whisper CPU")
        XCTAssertEqual(VoiceSTTPreference.appleBuiltIn.shortLabel, "Apple")

        XCTAssertTrue(VoiceSTTPreference.auto.allowsStudioSpeechServer)
        XCTAssertTrue(VoiceSTTPreference.speechServer.allowsStudioSpeechServer)
        XCTAssertFalse(VoiceSTTPreference.onDeviceCPU.allowsStudioSpeechServer)
        XCTAssertFalse(VoiceSTTPreference.appleBuiltIn.allowsStudioSpeechServer)

        for pref in VoiceSTTPreference.allCases {
            let encoded = try JSONEncoder().encode(pref)
            let decoded = try JSONDecoder().decode(VoiceSTTPreference.self, from: encoded)
            XCTAssertEqual(decoded, pref)
        }

        XCTAssertEqual(VoiceTTSPreference.allCases, [.auto, .speechServer, .onDeviceCPU, .appleBuiltIn])
        XCTAssertEqual(VoiceTTSPreference.auto.displayName, "Auto (Best Available)")
        XCTAssertEqual(VoiceTTSPreference.speechServer.displayName, "Studio Speech Server (svara-tts)")
        XCTAssertEqual(VoiceTTSPreference.onDeviceCPU.displayName, "On-Device Neural (CPU)")
        XCTAssertEqual(VoiceTTSPreference.appleBuiltIn.displayName, "Apple Voice (macOS)")

        XCTAssertEqual(VoiceTTSPreference.auto.shortLabel, "Auto")
        XCTAssertEqual(VoiceTTSPreference.speechServer.shortLabel, "Speech Server")
        XCTAssertEqual(VoiceTTSPreference.onDeviceCPU.shortLabel, "Neural CPU")
        XCTAssertEqual(VoiceTTSPreference.appleBuiltIn.shortLabel, "Apple")

        XCTAssertTrue(VoiceTTSPreference.auto.allowsStudioSpeechServer)
        XCTAssertTrue(VoiceTTSPreference.speechServer.allowsStudioSpeechServer)
        XCTAssertFalse(VoiceTTSPreference.onDeviceCPU.allowsStudioSpeechServer)
        XCTAssertFalse(VoiceTTSPreference.appleBuiltIn.allowsStudioSpeechServer)

        for pref in VoiceTTSPreference.allCases {
            let encoded = try JSONEncoder().encode(pref)
            let decoded = try JSONDecoder().decode(VoiceTTSPreference.self, from: encoded)
            XCTAssertEqual(decoded, pref)
        }
    }

    func testMapleModeOnDeviceFirstVoicePolicy() {
        // 1. In Maple mode (.piMaple), `.auto` STT & TTS strictly resolve to `.onDeviceCPU`
        //    with zero Studio Speech Server access.
        XCTAssertEqual(VoiceSTTPreference.auto.effectivePreference(activeBackend: .piMaple), .onDeviceCPU)
        XCTAssertFalse(VoiceSTTPreference.auto.effectiveAllowsStudioSpeechServer(activeBackend: .piMaple))
        XCTAssertEqual(VoiceTTSPreference.auto.effectivePreference(activeBackend: .piMaple), .onDeviceCPU)
        XCTAssertFalse(VoiceTTSPreference.auto.effectiveAllowsStudioSpeechServer(activeBackend: .piMaple))

        // 2. Explicit `.speechServer` override still works even in Maple mode.
        XCTAssertEqual(VoiceSTTPreference.speechServer.effectivePreference(activeBackend: .piMaple), .speechServer)
        XCTAssertTrue(VoiceSTTPreference.speechServer.effectiveAllowsStudioSpeechServer(activeBackend: .piMaple))
        XCTAssertEqual(VoiceTTSPreference.speechServer.effectivePreference(activeBackend: .piMaple), .speechServer)
        XCTAssertTrue(VoiceTTSPreference.speechServer.effectiveAllowsStudioSpeechServer(activeBackend: .piMaple))

        // 3. In Studio Broker and T3 Pi modes, `.auto` preserves `.auto` and allows Speech Server.
        for backend in [InferenceBackend.studioBroker, .piT3] {
            XCTAssertEqual(VoiceSTTPreference.auto.effectivePreference(activeBackend: backend), .auto)
            XCTAssertTrue(VoiceSTTPreference.auto.effectiveAllowsStudioSpeechServer(activeBackend: backend))
            XCTAssertEqual(VoiceTTSPreference.auto.effectivePreference(activeBackend: backend), .auto)
            XCTAssertTrue(VoiceTTSPreference.auto.effectiveAllowsStudioSpeechServer(activeBackend: backend))
        }

        // 4. `.onDeviceCPU` and `.appleBuiltIn` never allow Studio Speech Server on any backend.
        for backend in InferenceBackend.allCases {
            XCTAssertEqual(VoiceSTTPreference.onDeviceCPU.effectivePreference(activeBackend: backend), .onDeviceCPU)
            XCTAssertFalse(VoiceSTTPreference.onDeviceCPU.effectiveAllowsStudioSpeechServer(activeBackend: backend))
            XCTAssertEqual(VoiceSTTPreference.appleBuiltIn.effectivePreference(activeBackend: backend), .appleBuiltIn)
            XCTAssertFalse(VoiceSTTPreference.appleBuiltIn.effectiveAllowsStudioSpeechServer(activeBackend: backend))

            XCTAssertEqual(VoiceTTSPreference.onDeviceCPU.effectivePreference(activeBackend: backend), .onDeviceCPU)
            XCTAssertFalse(VoiceTTSPreference.onDeviceCPU.effectiveAllowsStudioSpeechServer(activeBackend: backend))
            XCTAssertEqual(VoiceTTSPreference.appleBuiltIn.effectivePreference(activeBackend: backend), .appleBuiltIn)
            XCTAssertFalse(VoiceTTSPreference.appleBuiltIn.effectiveAllowsStudioSpeechServer(activeBackend: backend))
        }
    }
}
