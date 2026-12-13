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
        XCTAssertEqual(SpokenLanguageDetector.detectSpeechLanguage(of: "Xcode এর error টা কী?"), .bengali)
        XCTAssertEqual(SpokenLanguageDetector.detectSpeechLanguage(of: "Good morning."), .english)
        XCTAssertEqual(
            SpokenLanguageDetector.detectSpeechLanguage(of: "I drafted an email to bob@example.com অ."),
            .english
        )
        XCTAssertEqual(
            SpokenLanguageDetector.detectSpeechLanguage(of: "This is an English reply with one stray আ character."),
            .english
        )
        XCTAssertEqual(SpokenLanguageDetector.detectSpeechLanguage(of: ""), .english)
        XCTAssertEqual(SpokenLanguageDetector.detectSpeechLanguage(of: "12345"), .english)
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

    func testWhisperTokenUTF8BridgeEscapeAndDecodeRoundTrip() throws {
        // "আ" in UTF-8 is [0xE0, 0xA6, 0x86]; split across two raw BPE byte pieces:
        // piece 1 = [0xE0, 0xA6] (invalid UTF-8), piece 2 = [0x86] (invalid UTF-8).
        let piece1B64 = Data([0xE0, 0xA6]).base64EncodedString()
        let piece2B64 = Data([0x86]).base64EncodedString()
        // Mixed ASCII space + partial Bengali lead bytes: [0x20, 0xE0, 0xA6]
        let mixedB64 = Data([0x20, 0xE0, 0xA6]).base64EncodedString()
        // Complete valid UTF-8 tokens (ASCII and complete Bengali "মি")
        let asciiB64 = Data("Hello".utf8).base64EncodedString()
        let validBengaliB64 = Data("মি".utf8).base64EncodedString()

        let rawTable = [
            "\(asciiB64) 0",
            "",
            "malformed line without int id",
            "= 50256",
            "\(validBengaliB64) 100",
            "\(piece1B64) 101",
            "\(piece2B64) 102",
            "\(mixedB64) 103",
            ""
        ].joined(separator: "\n")

        let escapedTable = WhisperTokenUTF8Bridge.escapeInvalidUTF8TokensTable(rawTable)
        XCTAssertTrue(escapedTable.hasSuffix("\n"))
        let lines = escapedTable.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        XCTAssertEqual(lines.count, 9)

        // Preserved verbatim: valid UTF-8, blank, malformed, "="
        XCTAssertEqual(lines[0], "\(asciiB64) 0")
        XCTAssertEqual(lines[1], "")
        XCTAssertEqual(lines[2], "malformed line without int id")
        XCTAssertEqual(lines[3], "= 50256")
        XCTAssertEqual(lines[4], "\(validBengaliB64) 100")
        XCTAssertEqual(lines[8], "")

        // Invalid UTF-8 lines were rewritten to valid UTF-8 PUA sequences
        func decodeTokenString(from line: String) throws -> String {
            let b64 = try XCTUnwrap(line.split(separator: " ").first.map(String.init))
            let data = try XCTUnwrap(Data(base64Encoded: b64))
            return try XCTUnwrap(String(data: data, encoding: .utf8))
        }

        let escapedPiece1 = try decodeTokenString(from: lines[5])
        let escapedPiece2 = try decodeTokenString(from: lines[6])
        let escapedMixed = try decodeTokenString(from: lines[7])

        XCTAssertNotEqual(lines[5], "\(piece1B64) 101")
        XCTAssertNotEqual(lines[6], "\(piece2B64) 102")
        XCTAssertNotEqual(lines[7], "\(mixedB64) 103")

        // Round-trip reassembly across split byte tokens + normal text
        let simulatedSherpaOutput = escapedPiece1 + escapedPiece2 + "মি" + escapedMixed + escapedPiece2 + "ছি।"
        XCTAssertEqual(
            WhisperTokenUTF8Bridge.decodeEscapedBytes(simulatedSherpaOutput),
            "আমি আছি।"
        )

        // No trailing newline preserved when absent
        let withoutTrailingNewline = "\(piece1B64) 1"
        XCTAssertFalse(WhisperTokenUTF8Bridge.escapeInvalidUTF8TokensTable(withoutTrailingNewline).hasSuffix("\n"))

        // Fast-path leaves normal text untouched
        let plain = "আমি ভালো আছি। Hello world!"
        XCTAssertEqual(WhisperTokenUTF8Bridge.decodeEscapedBytes(plain), plain)
    }

    func testWhisperTokenUTF8BridgeShouldRetryAutoAsBengali() {
        // Devanagari bleed triggers retry even if detectedLanguage is en or empty
        XCTAssertTrue(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "hi", transcript: "नमस्ते"))
        XCTAssertTrue(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "en", transcript: "मैं ठीक हूं"))
        XCTAssertTrue(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "", transcript: "कैसा है"))

        // Non-EN/BN 3rd-language guesses in bilingual Auto mode trigger retry
        for thirdLang in ["hi", "ur", "gu", "hy", "as", "ne", "mr", "pa", "HI "] {
            XCTAssertTrue(
                WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: thirdLang, transcript: "hello"),
                "Expected retry for language \(thirdLang)"
            )
        }

        // Empty Bengali decode (or artifact-only decode) triggers retry
        XCTAssertTrue(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "bn", transcript: ""))
        XCTAssertTrue(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "bn", transcript: "  [BLANK_AUDIO] <|endoftext|> "))

        // Normal English and valid Bengali (including Bengali dari ।) do NOT retry
        XCTAssertFalse(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "en", transcript: "What time is it?"))
        XCTAssertFalse(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "EN ", transcript: "Open Safari"))
        XCTAssertFalse(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "bn", transcript: "আমি ভালো আছি।"))
        XCTAssertFalse(WhisperTokenUTF8Bridge.shouldRetryAutoWhisperAsBengali(detectedLanguage: "", transcript: ""))
    }

    func testWhisperTokenUTF8BridgePaddedSampleCount() {
        let rate = 16_000
        // English never pads
        XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: rate * 2, sampleRate: rate, languageHint: "en"), rate * 2)
        XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: rate * 2, sampleRate: rate, languageHint: " EN "), rate * 2)

        // Auto ("") and Bengali ("bn"): min 12s, 4x scale in middle, cap 28s, no truncation above 28s
        for hint in ["", "bn", "BN"] {
            XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: rate * 1, sampleRate: rate, languageHint: hint), rate * 12)
            XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: rate * 3, sampleRate: rate, languageHint: hint), rate * 12)
            XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: rate * 5, sampleRate: rate, languageHint: hint), rate * 20)
            XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: rate * 10, sampleRate: rate, languageHint: hint), rate * 28)
            XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: rate * 32, sampleRate: rate, languageHint: hint), rate * 32)
        }

        // Edge guards
        XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: 0, sampleRate: rate, languageHint: "bn"), 0)
        XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: -10, sampleRate: rate, languageHint: "bn"), 0)
        XCTAssertEqual(WhisperTokenUTF8Bridge.paddedSampleCountForWhisper(sampleCount: 500, sampleRate: 0, languageHint: "bn"), 500)
    }

    func testDevanagariAndRomanizedBengaliDetection() {
        XCTAssertTrue(SpokenLanguageDetector.containsDevanagariScript("नमस्ते दुनिया"))
        XCTAssertTrue(SpokenLanguageDetector.containsDevanagariScript("hello आप"))
        XCTAssertFalse(SpokenLanguageDetector.containsDevanagariScript("আমি ভালো আছি।"))
        XCTAssertFalse(SpokenLanguageDetector.containsDevanagariScript("।"))
        XCTAssertFalse(SpokenLanguageDetector.containsDevanagariScript("॥"))
        XCTAssertFalse(SpokenLanguageDetector.containsDevanagariScript("Hello world 123"))

        let banglishSamples = [
            "Kemon acho?",
            "tumi kemon aso",
            "Kamun aso bhai",
            "Apni kemon achen?",
            "Ami bhalo achi",
            "valo achi",
            "ki khobor?",
            "Ki obostha",
            "Amar naam Tawsif",
            "Tomar naam ki?",
            "bangla te bolo",
            "Banglay kotha bolo",
            "Dhonnobad!",
            "shuno ekta kotha",
            "uttor dao"
        ]
        for sample in banglishSamples {
            XCTAssertTrue(SpokenLanguageDetector.containsRomanizedBengali(sample), "Expected Banglish match for: \(sample)")
        }

        let normalEnglish = [
            "What is the weather in Bangladesh today?",
            "He was shunned by the committee.",
            "Can you explain how Swift concurrency works?",
            "Open Safari and check my calendar."
        ]
        for sentence in normalEnglish {
            XCTAssertFalse(SpokenLanguageDetector.containsRomanizedBengali(sentence), "Unexpected Banglish false positive for: \(sentence)")
        }

        // Romanized Bengali switches response language in .auto / .bengali, but not in locked .english
        XCTAssertEqual(SpokenLanguageDetector.effectiveResponseLanguage(mode: .auto, transcript: "Kemon acho?"), .bengali)
        XCTAssertEqual(SpokenLanguageDetector.effectiveResponseLanguage(mode: .bengali, transcript: "Kemon acho?"), .bengali)
        XCTAssertEqual(SpokenLanguageDetector.effectiveResponseLanguage(mode: .english, transcript: "Kemon acho?"), .english)
    }

    func testExpandedSwitchPhrasesAndBangaloreSlipGuard() {
        let newBengaliRequests = [
            "Respond to me in Bangla",
            "Respond to me in Bengali",
            "Reply to me in Bangla",
            "Answer me in Bangla",
            "Answer to me in Bengali",
            "Speak to me in Bangla",
            "Talk with me in Bengali",
            "Chat in Bangla",
            "Chat with me in Bengali",
            "Converse in Bangla",
            "Bangla please",
            "Bengali please",
            "In Bangla from now on",
            "Respond to me in Bangladeshi",
            "Speak Bangladeshi",
            "Bangla te bolo",
            "Banglay kotha bolo",
            "বাংলাতে বলো",
            "বাংলায় উত্তর দিন",
            "বাংলায় কথা বলুন",
            "বাংলায় জবাব দাও",
            // Verb-bound Whisper phonetic slips ("Bangla" -> "Bangalore")
            "Respond in Bangalore",
            "Respond to me in Bangalore",
            "Reply to me in Bangalore",
            "Speak to me in Bangalore",
            "Talk to me in Bangalore",
            "Answer me in Bangalore",
            "Switch to Bangalore"
        ]
        for request in newBengaliRequests {
            XCTAssertEqual(
                SpokenLanguageDetector.requestedResponseLanguage(in: request),
                .bengali,
                "Expected .bengali for: \(request)"
            )
        }

        // Bare "in Bangalore" MUST stay nil so normal geography queries are untouched
        for geographyQuery in [
            "What is the weather in Bangalore?",
            "Show me flights to Bangalore",
            "Traffic in Bangalore right now"
        ] {
            XCTAssertNil(
                SpokenLanguageDetector.requestedResponseLanguage(in: geographyQuery),
                "Expected nil for: \(geographyQuery)"
            )
        }

        let newEnglishRequests = [
            "Respond to me in English",
            "Reply to me in English",
            "Answer me in English",
            "Speak to me in English",
            "Talk to me in English",
            "Talk with me in English",
            "English please",
            "In English from now on",
            "ইংরেজিতে কথা বলো",
            "ইংরেজিতে কথা বলুন",
            "ইংরেজিতে উত্তর দিন"
        ]
        for request in newEnglishRequests {
            XCTAssertEqual(
                SpokenLanguageDetector.requestedResponseLanguage(in: request),
                .english,
                "Expected .english for: \(request)"
            )
        }
    }

    func testMultiTurnStickyBengaliResistsSingleEnglishSlip() {
        // Turn 1 established Bengali; Turn 2 slipped into English; Turn 3 must stay Bengali.
        let historyWithOneEnglishSlip = [
            TurnHistoryExchange(
                userTranscript: "Respond to me in Bangla",
                assistantResponse: "অবশ্যই, আমি বাংলায় কথা বলব।"
            ),
            TurnHistoryExchange(
                userTranscript: "Tell me about Mars",
                assistantResponse: "Mars is the fourth planet from the Sun."
            )
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "Tell me more",
                conversationHistory: historyWithOneEnglishSlip
            ),
            .bengali
        )

        // Bengali user transcript in turn 1 also keeps turn 3 sticky across an English slip
        let historyWithBengaliUserSlip = [
            TurnHistoryExchange(
                userTranscript: "আবহাওয়া কেমন?",
                assistantResponse: "It is sunny."
            ),
            TurnHistoryExchange(
                userTranscript: "What about tomorrow?",
                assistantResponse: "It should be clear."
            )
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "And Friday?",
                conversationHistory: historyWithBengaliUserSlip
            ),
            .bengali
        )

        // Explicit English switch in Turn 2 stops sticky Bengali immediately
        let historyWithEnglishSwitch = [
            TurnHistoryExchange(
                userTranscript: "Respond to me in Bangla",
                assistantResponse: "অবশ্যই।"
            ),
            TurnHistoryExchange(
                userTranscript: "Switch back to English",
                assistantResponse: "Okay, back to English."
            )
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "What is gravity?",
                conversationHistory: historyWithEnglishSwitch
            ),
            .english
        )

        // Outside the 3-turn lookback window, reverts to English
        let historyFourTurnsAgo = [
            TurnHistoryExchange(userTranscript: "আবহাওয়া কেমন?", assistantResponse: "ভালো।"),
            TurnHistoryExchange(userTranscript: "One", assistantResponse: "One."),
            TurnHistoryExchange(userTranscript: "Two", assistantResponse: "Two."),
            TurnHistoryExchange(userTranscript: "Three", assistantResponse: "Three.")
        ]
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(
                mode: .auto,
                transcript: "Four",
                conversationHistory: historyFourTurnsAgo
            ),
            .english
        )
    }

    func testExplicitConversationModeSwitchAndStandaloneCommand() {
        // Explicit mode switches (both standalone and with question attached)
        XCTAssertEqual(SpokenLanguageDetector.explicitConversationModeSwitch(in: "Respond to me in Bangla"), .bengali)
        XCTAssertEqual(SpokenLanguageDetector.explicitConversationModeSwitch(in: "Respond to me in Bangla, how are you?"), .bengali)
        XCTAssertEqual(SpokenLanguageDetector.explicitConversationModeSwitch(in: "Switch back to English"), .english)
        XCTAssertEqual(SpokenLanguageDetector.explicitConversationModeSwitch(in: "Don't reply in English, respond in Bengali"), .bengali)
        XCTAssertEqual(SpokenLanguageDetector.explicitConversationModeSwitch(in: "Stop speaking in Bengali, switch to English"), .english)
        XCTAssertEqual(SpokenLanguageDetector.explicitConversationModeSwitch(in: "বাংলায় কথা বলো"), .bengali)

        // One-off translation and word-lookup queries must NOT trigger a mode switch
        for oneOff in [
            "Translate this text to Bengali",
            "How do you say good morning in Bangla?",
            "What is the word for river in Bengali?",
            "What does ধন্যবাদ mean in English?",
            "What is the meaning of শান্তি in English?",
            "এটা বাংলায় অনুবাদ করো"
        ] {
            XCTAssertNil(
                SpokenLanguageDetector.explicitConversationModeSwitch(in: oneOff),
                "Expected nil mode switch for one-off query: \(oneOff)"
            )
            XCTAssertNil(SpokenLanguageDetector.isStandaloneLanguageSwitchCommand(oneOff))
        }

        // Negated target without an alternative must NOT trigger a mode switch
        XCTAssertNil(SpokenLanguageDetector.explicitConversationModeSwitch(in: "Don't respond in English"))
        XCTAssertNil(SpokenLanguageDetector.isStandaloneLanguageSwitchCommand("Don't respond in English"))

        // Standalone commands return target language
        let standaloneBengali = [
            "Respond to me in Bangla",
            "Please speak to me in Bengali from now on",
            "Can you talk to me in Bangla?",
            "Hey Clicky, switch to Bangla please",
            "Bangla please",
            "Respond in Bangalore",
            "বাংলায় কথা বলো",
            "দয়া করে বাংলায় উত্তর দিন",
            "Don't reply in English, respond in Bengali"
        ]
        for cmd in standaloneBengali {
            XCTAssertEqual(
                SpokenLanguageDetector.isStandaloneLanguageSwitchCommand(cmd),
                .bengali,
                "Expected standalone .bengali for: \(cmd)"
            )
        }

        let standaloneEnglish = [
            "Switch back to English",
            "Go back to English please.",
            "English please",
            "ইংরেজিতে কথা বলো",
            "Stop speaking in Bengali, switch to English"
        ]
        for cmd in standaloneEnglish {
            XCTAssertEqual(
                SpokenLanguageDetector.isStandaloneLanguageSwitchCommand(cmd),
                .english,
                "Expected standalone .english for: \(cmd)"
            )
        }

        // Commands with a substantive question or extra topic attached MUST return nil
        let nonStandalone = [
            "Respond to me in Bangla, how are you?",
            "Answer in Bengali what is photosynthesis",
            "Speak in Bangla and explain gravity",
            "Reply in English, what time is it?",
            "Talk to me in Bangla about the weather",
            "Switch to English and summarize this page",
            "বাংলায় উত্তর দাও, আজকের আবহাওয়া কেমন?",
            "Do you speak Bengali?"
        ]
        for utterance in nonStandalone {
            XCTAssertNil(
                SpokenLanguageDetector.isStandaloneLanguageSwitchCommand(utterance),
                "Expected nil (non-standalone) for: \(utterance)"
            )
        }
    }

    func testUserTurnLanguageReminderAndPromptPlannerInvariants() throws {
        let instruction = try XCTUnwrap(SpokenLanguageDetector.responseLanguageInstruction(for: .bengali))
        XCTAssertTrue(instruction.contains("CRITICAL LANGUAGE RULE"))
        XCTAssertTrue(instruction.contains("NEVER reply in English"))
        XCTAssertTrue(instruction.contains("Romanized Banglish"))

        XCTAssertNil(SpokenLanguageDetector.userTurnLanguageReminder(for: .english))
        let reminder = try XCTUnwrap(SpokenLanguageDetector.userTurnLanguageReminder(for: .bengali))
        XCTAssertTrue(reminder.contains("বাংলা"))
        XCTAssertEqual(
            SpokenLanguageDetector.appendingUserTurnLanguageReminder(to: "Hello", for: .english),
            "Hello"
        )
        let appended = SpokenLanguageDetector.appendingUserTurnLanguageReminder(to: "কেমন আছো?", for: .bengali)
        XCTAssertEqual(appended, "কেমন আছো?\n\n" + reminder)
        // Idempotent
        XCTAssertEqual(
            SpokenLanguageDetector.appendingUserTurnLanguageReminder(to: appended, for: .bengali),
            appended
        )

        let fakeImage = Data([0xFF, 0xD8, 0xFF, 0xE0])

        // Bengali chat turn gets BOTH system instruction and user-turn reminder
        let chatBengali = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "Tell me about stars",
                modelId: "qwen3.5-9b-4bit",
                responseLanguage: .bengali
            )
        )
        XCTAssertTrue(chatBengali.messages[0].content.hasSuffix("\n\n" + instruction))
        XCTAssertTrue(chatBengali.messages.last!.content.hasSuffix("\n\n" + reminder))

        // English chat turn stays untouched
        let chatEnglish = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "Tell me about stars",
                modelId: "qwen3.5-9b-4bit",
                responseLanguage: .english
            )
        )
        XCTAssertEqual(chatEnglish.messages.last?.content, "Tell me about stars")

        // Pinned inkDescribe (.naming), grounding, and sketch turns must NOT receive user-turn reminder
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
        XCTAssertFalse(inkNaming.messages.last!.content.contains(reminder))

        let grounding = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "Where is the settings button?",
                wantsPointing: true,
                screenshotImageData: fakeImage,
                screenshotWidthInPixels: 1280,
                screenshotHeightInPixels: 800,
                modelId: "qwen2.5-vl-7b",
                responseLanguage: .bengali
            )
        )
        XCTAssertFalse(grounding.messages[0].content.contains(instruction))
        XCTAssertFalse(grounding.messages.last!.content.contains(reminder))

        let sketch = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "Draw a diagram of TCP",
                wantsSketch: true,
                modelId: "qwen3.5-9b-4bit",
                responseLanguage: .bengali
            )
        )
        XCTAssertFalse(sketch.messages[0].content.contains(instruction))
        XCTAssertFalse(sketch.messages.last!.content.contains(reminder))
    }
}
