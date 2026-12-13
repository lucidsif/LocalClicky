import Foundation
import XCTest
@testable import LocalBrainKit

final class LiveCompanionTests: XCTestCase {

    // MARK: - DictationTriggerMode

    func testDictationTriggerModeCodableAndLabels() throws {
        XCTAssertEqual(DictationTriggerMode.allCases, [.hold, .tapToToggle])

        XCTAssertEqual(DictationTriggerMode.hold.displayName, "Hold to talk")
        XCTAssertEqual(DictationTriggerMode.hold.shortLabel, "Hold")
        XCTAssertEqual(
            DictationTriggerMode.hold.hintText,
            "Hold shortcut while speaking, release to send"
        )

        XCTAssertEqual(DictationTriggerMode.tapToToggle.displayName, "Press to start / stop")
        XCTAssertEqual(DictationTriggerMode.tapToToggle.shortLabel, "Tap toggle")
        XCTAssertEqual(
            DictationTriggerMode.tapToToggle.hintText,
            "Press once to start speaking, press again to stop"
        )

        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for mode in DictationTriggerMode.allCases {
            let encoded = try encoder.encode(mode)
            let decoded = try decoder.decode(DictationTriggerMode.self, from: encoded)
            XCTAssertEqual(decoded, mode)
        }
    }

    // MARK: - LiveCompanionEchoGate

    func testEchoGateRejectsDuringSpeechAndPostSpeechTailThenAccepts() {
        XCTAssertEqual(LiveCompanionEchoGate.defaultPostSpeechGuardSeconds, 0.55, accuracy: 0.0001)

        var gate = LiveCompanionEchoGate()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // Before any assistant speech: rejects only while actively speaking.
        XCTAssertTrue(gate.shouldAcceptAudioSegment(isAssistantSpeaking: false, segmentStartedAt: t0, now: t0))
        XCTAssertFalse(gate.shouldAcceptAudioSegment(isAssistantSpeaking: true, segmentStartedAt: t0, now: t0))

        // Record TTS completion at t0.
        gate.recordSpeechEnded(at: t0)
        XCTAssertEqual(gate.lastSpeechEndedAt, t0)

        // Reject segments that started during assistant speech or inside the 0.55 s echo tail.
        XCTAssertFalse(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0.addingTimeInterval(-0.20),
            now: t0.addingTimeInterval(0.70)
        ))
        XCTAssertFalse(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0,
            now: t0.addingTimeInterval(0.70)
        ))
        XCTAssertFalse(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0.addingTimeInterval(0.30),
            now: t0.addingTimeInterval(0.70)
        ))
        XCTAssertFalse(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0.addingTimeInterval(0.54),
            now: t0.addingTimeInterval(0.70)
        ))

        // Accept segments starting at or after the guard interval when assistant is quiet.
        XCTAssertTrue(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0.addingTimeInterval(0.55),
            now: t0.addingTimeInterval(0.80)
        ))
        XCTAssertTrue(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0.addingTimeInterval(0.85),
            now: t0.addingTimeInterval(1.10)
        ))

        // Still rejects if assistant resumed speaking even past the guard window.
        XCTAssertFalse(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: true,
            segmentStartedAt: t0.addingTimeInterval(2.0),
            now: t0.addingTimeInterval(2.1)
        ))

        // Custom guard interval.
        XCTAssertFalse(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0.addingTimeInterval(1.0),
            now: t0.addingTimeInterval(1.5),
            guardSeconds: 1.2
        ))
        XCTAssertTrue(gate.shouldAcceptAudioSegment(
            isAssistantSpeaking: false,
            segmentStartedAt: t0.addingTimeInterval(1.25),
            now: t0.addingTimeInterval(1.5),
            guardSeconds: 1.2
        ))

        gate.reset()
        XCTAssertNil(gate.lastSpeechEndedAt)
        XCTAssertTrue(gate.shouldAcceptAudioSegment(isAssistantSpeaking: false, segmentStartedAt: t0, now: t0))
    }

    // MARK: - LiveCompanionPolicy.shouldProcessUtterance

    func testPolicyShouldProcessUtteranceDropsArtifactsFillersAndDuplicates() {
        let dropped = [
            "",
            "   ",
            "a",
            "?",
            "...",
            "ক",
            "[BLANK_AUDIO]",
            "<|en|> [BLANK_AUDIO]",
            "<|en|> (silence)",
            "<|bn|> [music]",
            "um",
            "uh",
            "hmm...",
            "mm",
            "mm-hm",
            "mm-hm.",
            "uh-huh",
            "uh huh",
            "ah",
            "oh",
            "হুঁ",
            "um, uh",
        ]
        for sample in dropped {
            XCTAssertFalse(
                LiveCompanionPolicy.shouldProcessUtterance(sample),
                "Expected noise/filler to be dropped: \"\(sample)\""
            )
        }

        let kept = [
            "why?",
            "what?",
            "stop",
            "yes",
            "no",
            "explain",
            "explain this",
            "what's that?",
            "what is that?",
            "um, what is that?",
            "কেমন আছো?",
            "হ্যাঁ",
            "না",
        ]
        for sample in kept {
            XCTAssertTrue(
                LiveCompanionPolicy.shouldProcessUtterance(sample),
                "Expected conversational utterance to be kept: \"\(sample)\""
            )
        }

        // Exact normalized immediate duplicate suppression (EN & BN).
        XCTAssertFalse(
            LiveCompanionPolicy.shouldProcessUtterance(
                "what is that",
                previousUserUtterance: "What is that?"
            )
        )
        XCTAssertFalse(
            LiveCompanionPolicy.shouldProcessUtterance(
                "<|bn|> কেমন আছো।",
                previousUserUtterance: "কেমন আছো?"
            )
        )
        XCTAssertTrue(
            LiveCompanionPolicy.shouldProcessUtterance(
                "what is that button?",
                previousUserUtterance: "What is that?"
            )
        )
    }

    // MARK: - LiveCompanionPolicy.wantsStopLiveCompanion

    func testPolicyWantsStopLiveCompanionEnglishAndBengali() {
        let stopCommands = [
            "stop listening",
            "Please stop listening.",
            "stop live mode",
            "stop live companion",
            "exit live mode",
            "turn off live mode",
            "pause live mode",
            "<|en|> turn off live mode please",
            "লাইভ মোড বন্ধ করো",
            "লাইভ মোড বন্ধ করুন।",
            "শোনা বন্ধ করো",
        ]
        for command in stopCommands {
            XCTAssertTrue(
                LiveCompanionPolicy.wantsStopLiveCompanion(command),
                "Expected stop command to match: \"\(command)\""
            )
        }

        let nonStopUtterances = [
            "",
            "[BLANK_AUDIO]",
            "what is live mode?",
            "explain live companion",
            "why did it stop?",
            "stop",
            "stop the timer",
            "nonstop listening",
            "tell me about live mode",
            "কেমন আছো?",
        ]
        for utterance in nonStopUtterances {
            XCTAssertFalse(
                LiveCompanionPolicy.wantsStopLiveCompanion(utterance),
                "Expected normal question not to trigger stop: \"\(utterance)\""
            )
        }
    }

    // MARK: - LiveCompanionPolicy.shouldAttachLiveScreenContext

    func testPolicyShouldAttachLiveScreenContext() {
        // Screen watching enabled: attaches for .text and .screen only.
        XCTAssertTrue(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: .text, watchScreenEnabled: true))
        XCTAssertTrue(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: .screen, watchScreenEnabled: true))

        let nonAttachedRoutes: [ConversationRoute] = [
            .screenPoint,
            .screenClick,
            .screenDraw,
            .screenSketch,
            .visualStage,
            .clearMarks,
            .keepSketch,
            .undoSketch,
            .describeSketch,
            .extendSketch,
            .browserCommand,
            .openApp,
            .copyLastAnswer,
            .showText,
            .webReach,
            .setTimer,
            .spotify,
            .playMedia,
            .draftEmail,
            .bearNote,
            .refuseSend,
            .computerUse,
        ]
        for route in nonAttachedRoutes {
            XCTAssertFalse(
                LiveCompanionPolicy.shouldAttachLiveScreenContext(route: route, watchScreenEnabled: true),
                "Expected \(route) not to attach ambient live screen context"
            )
        }

        // Screen watching disabled: never attaches.
        XCTAssertFalse(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: .text, watchScreenEnabled: false))
        XCTAssertFalse(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: .screen, watchScreenEnabled: false))
        XCTAssertFalse(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: .setTimer, watchScreenEnabled: false))

        XCTAssertTrue(LiveCompanionPolicy.liveScreenWatchingHint.contains("hands-free live companion mode"))
        XCTAssertTrue(LiveCompanionPolicy.liveScreenWatchingHint.contains("1-3 short sentences"))
    }
}
