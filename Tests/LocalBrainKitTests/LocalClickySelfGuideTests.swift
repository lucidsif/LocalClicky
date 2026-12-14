import Foundation
import XCTest
@testable import LocalBrainKit

final class LocalClickySelfGuideTests: XCTestCase {
    func testSelfIntrospectionPositiveEnglishQueries() {
        let positives = [
            // Capabilities & limitations
            "what can you do?",
            "What are your capabilities?",
            "what are your limitations?",
            "what can't you do?",
            "what can\u{2019}t you do?",
            // Shortcuts & hotkeys
            "what are your keyboard shortcuts?",
            "what keyboard shortcut starts conversational advocate?",
            "what is the shortcut for live mode?",
            "what's the hotkey for drive mode?",
            "shortcut for dictation",
            // How-to / modes
            "how do i start dictation mode?",
            "how do i use tap to talk?",
            "how do i use tap-to-talk?",
            "how do i start live companion?",
            "how do i use conversational advocate?",
            "how do i make you draw in 3d?",
            "how do i speak to you in bengali?",
            // Screen, vision, browser, Bengali, pointing capabilities
            "can you see my screen?",
            "can you see my screen in maple mode?",
            "why does vision say text only?",
            "why does vision say text-only?",
            "can you read safari?",
            "can you speak bengali?",
            "can you point at things in maple mode?",
            // Active engine / backend / voice model
            "what engine are you using?",
            "which backend are you on?",
            "which voice model are you using?",
            // Explicit LocalClicky help/about
            "tell me about localclicky",
            "help me use localclicky"
        ]

        for query in positives {
            XCTAssertTrue(
                SelfIntrospectionIntent.isAskingAboutLocalClicky(query),
                "Expected self-introspection = true for: \(query)"
            )
        }
    }

    func testSelfIntrospectionPositiveBengaliQueries() {
        let bengaliPositives = [
            "তুমি কি করতে পারো",
            "তুমি কী করতে পারো?",
            "শর্টকাট কি",
            "কীবোর্ড শর্টকাট কী?",
            "বাংলায় কিভাবে কথা বলব",
            // Decomposed য় (U+09AF + U+09BC) vs precomposed U+09DF
            "বাংলা\u{09AF}\u{09BC} কিভাবে কথা বলব?",
            "তুমি কি বাংলা বলতে পারো?",
            "তুমি কি আমার স্ক্রিন দেখতে পাও?",
            "লোকালক্লিকি কিভাবে কাজ করে?"
        ]

        for query in bengaliPositives {
            XCTAssertTrue(
                SelfIntrospectionIntent.isAskingAboutLocalClicky(query),
                "Expected Bengali self-introspection = true for: \(query)"
            )
        }
    }

    func testSelfIntrospectionNegativeNormalQueries() {
        let negatives = [
            "",
            "   ",
            "what is photosynthesis?",
            "based on this webpage, what is the timeout?",
            "show me a 3D V8 engine",
            "where is the settings button?",
            "what's the weather in tokyo?",
            "what keyboard shortcut copies a file in vscode?",
            "what is the shortcut to split panes in tmux?",
            "what's the shortcut for Google Drive?",
            "can you point at the settings button?",
            "can you draw a 3D cube?",
            "can you explain this error on my screen?",
            "what is on my screen right now?",
            "open safari and search swift concurrency",
            "how do i use git rebase?",
            "how do i start a docker container?",
            "fix the bug in LocalClickySelfGuide.swift",
            "type hello into the search box",
            "can you type hello into the search box?",
            "ভিসকোডে কপি করার শর্টকাট কি?"
        ]

        for query in negatives {
            XCTAssertFalse(
                SelfIntrospectionIntent.isAskingAboutLocalClicky(query),
                "Expected self-introspection = false for: \(query)"
            )
        }
    }

    func testPromptBlockForStudioBrokerFullCapabilities() {
        let state = LocalClickyRuntimeCapabilities(
            activeBackend: .studioBroker,
            chatBackend: .studioBroker,
            visionBackend: .studioBroker,
            groundingBackend: .studioBroker,
            driveBackend: .studioBroker,
            advocateBackend: .studioBroker,
            hasVisionModel: true,
            hasGroundingModel: true,
            talkShortcut: "ctrl + option",
            dictationTriggerModeName: "Hold to talk",
            driveShortcut: "shift + control + space",
            advocateShortcut: "option + shift + space",
            liveCompanionShortcut: "shift + control + space",
            isAdvocateActive: false,
            isLiveCompanionActive: true,
            liveCompanionWatchScreen: true,
            spokenLanguageMode: .auto,
            sttPreference: .speechServer,
            ttsPreference: .speechServer,
            isBengaliSTTInstalled: true,
            isBengaliTTSAvailable: true,
            drawingEnabled: true,
            autoWebSearchOnPageGap: true
        )

        let block = LocalClickySelfGuide.promptBlock(for: state)

        // Length stays concise and crisp for local LLM context budgets (~1,600-2,200 chars).
        XCTAssertGreaterThanOrEqual(block.count, 1600)
        XCTAssertLessThanOrEqual(block.count, 2250)

        // Live shortcuts & mode states.
        XCTAssertTrue(block.contains("ctrl + option"))
        XCTAssertTrue(block.contains("Hold to talk"))
        XCTAssertTrue(block.contains("Live Companion: shift + control + space (active, screen watch on)"))
        XCTAssertTrue(block.contains("option + shift + space"))
        XCTAssertTrue(block.contains("shift + control + space"))
        XCTAssertTrue(block.contains("Escape"))

        // Active engines & full vision/grounding.
        XCTAssertTrue(block.contains("Default: Studio Broker"))
        XCTAssertTrue(block.contains("Vision: Studio"))
        XCTAssertTrue(block.contains("Pointing: Studio"))
        XCTAssertTrue(block.contains("Drive: Studio (Vision + AX)"))
        XCTAssertTrue(block.contains("Drawing: on"))
        XCTAssertTrue(block.contains("Auto web on page gap: on"))

        // Voice & Bengali installed.
        XCTAssertTrue(block.contains("Auto (EN + বাংলা)"))
        XCTAssertTrue(block.contains("Studio Speech Server (8301)"))
        XCTAssertTrue(block.contains("Studio Speech Server (svara-tts)"))
        XCTAssertTrue(block.contains("STT installed yes, TTS available yes"))
        XCTAssertFalse(block.contains("(install via ./scripts/fetch-bengali-voice.sh)"))

        // Documentation references.
        XCTAssertTrue(block.contains("docs/SHORTCUTS-AND-CAPABILITIES.md"))
        XCTAssertTrue(block.contains("docs/VOICE-AND-ADVOCATE.md"))
    }

    func testPromptBlockForMapleTextOnlyHonestyAndZeroStudioCPU() {
        let state = LocalClickyRuntimeCapabilities(
            activeBackend: .piMaple,
            chatBackend: .piMaple,
            visionBackend: .piMaple,
            groundingBackend: .piMaple,
            driveBackend: .piMaple,
            advocateBackend: .piMaple,
            hasVisionModel: false,
            hasGroundingModel: false,
            talkShortcut: "fn + space",
            dictationTriggerModeName: "Press to start / stop",
            driveShortcut: "cmd + shift + d",
            advocateShortcut: "cmd + shift + a",
            liveCompanionShortcut: "cmd + shift + l",
            isAdvocateActive: true,
            isLiveCompanionActive: false,
            liveCompanionWatchScreen: false,
            spokenLanguageMode: .bengali,
            sttPreference: .auto,
            ttsPreference: .auto,
            isBengaliSTTInstalled: false,
            isBengaliTTSAvailable: false,
            drawingEnabled: false,
            autoWebSearchOnPageGap: false
        )

        let block = LocalClickySelfGuide.promptBlock(for: state)

        XCTAssertGreaterThanOrEqual(block.count, 1600)
        XCTAssertLessThanOrEqual(block.count, 2400)

        // Custom shortcuts and toggle states.
        XCTAssertTrue(block.contains("fn + space"))
        XCTAssertTrue(block.contains("Press to start / stop"))
        XCTAssertTrue(block.contains("cmd + shift + d"))
        XCTAssertTrue(block.contains("cmd + shift + a (active)"))
        XCTAssertTrue(block.contains("cmd + shift + l (inactive, screen watch off)"))
        XCTAssertTrue(block.contains("Drawing: off"))
        XCTAssertTrue(block.contains("Auto web on page gap: off"))

        // Maple text-only honesty: OCR + Browser AX, AX+OCR pointing, Drive AX-only.
        XCTAssertTrue(block.contains("Default: T3 Maple"))
        XCTAssertTrue(block.contains("On-device Apple Vision OCR + Browser Page AX (text-only model)"))
        XCTAssertTrue(block.contains("AX + On-device Apple Vision OCR (text-only model)"))
        XCTAssertFalse(block.contains("Unavailable on text-only model"))
        XCTAssertTrue(block.contains("Drive: T3 Maple (AX-only)"))

        // Maple Auto voice resolves strictly to on-device CPU (0% Studio).
        XCTAssertTrue(block.contains("On-Device Whisper (CPU)"))
        XCTAssertTrue(block.contains("On-Device Neural (CPU)"))
        XCTAssertTrue(block.contains("Maple 0% Studio CPU"))

        // Bengali missing status + install script hint + honest limitations.
        XCTAssertTrue(block.contains("বাংলা (Bengali)"))
        XCTAssertTrue(block.contains("STT installed no, TTS available no (install via ./scripts/fetch-bengali-voice.sh)"))
        XCTAssertTrue(block.contains("127.0.0.1:8301"))
        XCTAssertTrue(block.contains("SendGuard"))
        XCTAssertTrue(block.contains("docs/SHORTCUTS-AND-CAPABILITIES.md"))
    }

    func testRuntimeCapabilitiesEquatableAndMixedBackends() {
        let mixed = LocalClickyRuntimeCapabilities(
            activeBackend: .piT3,
            chatBackend: .piT3,
            visionBackend: .studioBroker,
            groundingBackend: .studioBroker,
            driveBackend: .piMaple,
            advocateBackend: .piT3,
            hasVisionModel: true,
            hasGroundingModel: true,
            spokenLanguageMode: .english,
            sttPreference: .onDeviceCPU,
            ttsPreference: .appleBuiltIn,
            isBengaliSTTInstalled: true,
            isBengaliTTSAvailable: false
        )
        let copy = mixed
        XCTAssertEqual(mixed, copy)

        let block = LocalClickySelfGuide.promptBlock(for: mixed)
        XCTAssertTrue(block.contains("Default: T3 Pi | Chat: T3 Pi | Advocate: T3 Pi"))
        XCTAssertTrue(block.contains("Vision: Studio"))
        XCTAssertTrue(block.contains("Pointing: Studio"))
        XCTAssertTrue(block.contains("Drive: T3 Maple (AX-only)"))
        XCTAssertTrue(block.contains("STT installed yes, TTS available no (install via ./scripts/fetch-bengali-voice.sh)"))
        XCTAssertTrue(block.contains("built directly into Talk"))
        XCTAssertTrue(block.contains("no separate shortcut needed"))
    }

    func testPromptBlockBuiltInComputerUseWhenDriveShortcutIsNil() {
        let state = LocalClickyRuntimeCapabilities(
            activeBackend: .studioBroker,
            talkShortcut: "ctrl + option",
            driveShortcut: nil,
            liveCompanionShortcut: "shift + control + space"
        )

        XCTAssertNil(state.driveShortcut)
        let block = LocalClickySelfGuide.promptBlock(for: state)

        XCTAssertTrue(
            block.contains(
                "Computer Use / Drive: built directly into Talk (ctrl + option) and Continuous Live Companion (shift + control + space) — no separate shortcut needed; just say 'do this for me', 'go ahead and …', or 'open Safari and …'."
            ),
            block
        )
        XCTAssertTrue(block.contains("built directly into Talk"))
        XCTAssertTrue(block.contains("no separate shortcut needed"))
        XCTAssertTrue(block.contains("Cancel / Clear: Escape"))

        // Empty / whitespace driveShortcut also falls back to built-in description.
        let emptyShortcutState = LocalClickyRuntimeCapabilities(driveShortcut: "   ")
        XCTAssertEqual(emptyShortcutState.liveCompanionShortcut, "shift + control + space")
        let emptyBlock = LocalClickySelfGuide.promptBlock(for: emptyShortcutState)
        XCTAssertTrue(emptyBlock.contains("built directly into Talk"))
        XCTAssertTrue(emptyBlock.contains("no separate shortcut needed"))
    }

    func testChatHistoryNotchSelfIntrospectionAndPromptBlock() {
        let queries = [
            "how do i see my chat history?",
            "where do i find my conversation history?",
            "how do i use the history notch?",
            "how does the top notch work?"
        ]
        for query in queries {
            XCTAssertTrue(
                SelfIntrospectionIntent.isAskingAboutLocalClicky(query),
                "Expected self-introspection = true for: \(query)"
            )
        }

        // Normal sentence with "top notch" outside a how-to / shortcut query must stay false.
        XCTAssertFalse(SelfIntrospectionIntent.isAskingAboutLocalClicky("that coffee shop is top notch"))

        let block = LocalClickySelfGuide.promptBlock(for: LocalClickyRuntimeCapabilities())
        XCTAssertTrue(block.contains("Chat history notch"))
        XCTAssertTrue(block.contains("top-center notch"))
        XCTAssertTrue(block.contains("Pin, Copy, Clear"))
    }

    func testDualTextChatSelfIntrospectionAndPromptBlock() {
        let queries = [
            "can i type a text chat message to you?",
            "how do i use text chat?",
            "can i type a message to you?",
            "how do i type a message?",
            "how do i type to you?",
            "where do i find the chat box?",
            "what is the shortcut for text chat?"
        ]
        for query in queries {
            XCTAssertTrue(
                SelfIntrospectionIntent.isAskingAboutLocalClicky(query),
                "Expected self-introspection = true for: \(query)"
            )
        }

        let negatives = [
            "type hello into the search box",
            "can you type hello into the search box?",
            "open slack and type a message to bob"
        ]
        for query in negatives {
            XCTAssertFalse(
                SelfIntrospectionIntent.isAskingAboutLocalClicky(query),
                "Expected self-introspection = false for: \(query)"
            )
        }

        let block = LocalClickySelfGuide.promptBlock(for: LocalClickyRuntimeCapabilities())
        XCTAssertTrue(block.contains("top-center notch"))
        XCTAssertTrue(block.contains("type text messages directly"))
        XCTAssertTrue(block.contains("Speak toggle"))
        XCTAssertTrue(block.contains("Accessibility coordinate grounding"))
    }
}
