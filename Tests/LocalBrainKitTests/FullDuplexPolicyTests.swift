import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class FullDuplexPolicyTests: XCTestCase {

    // MARK: - Speech-Onset Barge-In Gating

    func testSpeechOnsetRespectsAECThresholdsDurationAndFlags() {
        // Sustained voice >= 0.22s above AEC threshold triggers barge-in when AEC is active.
        XCTAssertTrue(
            FullDuplexPolicy.shouldTriggerBargeInOnSpeechOnset(
                fullDuplexEnabled: true,
                isAssistantBusy: true,
                rmsLevel: 0.022,
                sustainedSpeechSeconds: 0.25,
                voiceProcessingAECActive: true
            )
        )
        // Same moderate RMS is rejected when hardware AEC is NOT active (prevents speaker self-trigger).
        XCTAssertFalse(
            FullDuplexPolicy.shouldTriggerBargeInOnSpeechOnset(
                fullDuplexEnabled: true,
                isAssistantBusy: true,
                rmsLevel: 0.022,
                sustainedSpeechSeconds: 0.25,
                voiceProcessingAECActive: false
            )
        )
        // Strong voice above fallback threshold still triggers barge-in without AEC.
        XCTAssertTrue(
            FullDuplexPolicy.shouldTriggerBargeInOnSpeechOnset(
                fullDuplexEnabled: true,
                isAssistantBusy: true,
                rmsLevel: 0.048,
                sustainedSpeechSeconds: 0.25,
                voiceProcessingAECActive: false
            )
        )
        // Transient click/cough below 0.22s is ignored.
        XCTAssertFalse(
            FullDuplexPolicy.shouldTriggerBargeInOnSpeechOnset(
                fullDuplexEnabled: true,
                isAssistantBusy: true,
                rmsLevel: 0.090,
                sustainedSpeechSeconds: 0.14,
                voiceProcessingAECActive: true
            )
        )
        // Disabled or idle never triggers barge-in.
        XCTAssertFalse(
            FullDuplexPolicy.shouldTriggerBargeInOnSpeechOnset(
                fullDuplexEnabled: false,
                isAssistantBusy: true,
                rmsLevel: 0.090,
                sustainedSpeechSeconds: 0.40,
                voiceProcessingAECActive: true
            )
        )
        XCTAssertFalse(
            FullDuplexPolicy.shouldTriggerBargeInOnSpeechOnset(
                fullDuplexEnabled: true,
                isAssistantBusy: false,
                rmsLevel: 0.090,
                sustainedSpeechSeconds: 0.40,
                voiceProcessingAECActive: true
            )
        )
    }

    // MARK: - Assistant Echo Bleed Filter

    func testAssistantEchoFilterDropsVerbatimTTSBleedButPreservesControlAndSteering() {
        let assistantReply = "I filled out your name and email in the contact form so you can review and send it."

        XCTAssertTrue(
            FullDuplexPolicy.isLikelyAssistantEcho(
                transcript: "filled out your name and email in the contact form",
                recentAssistantUtterance: assistantReply
            )
        )
        XCTAssertFalse(
            FullDuplexPolicy.isLikelyAssistantEcho(
                transcript: "wait, keep the title and change only the second paragraph",
                recentAssistantUtterance: assistantReply
            )
        )
        // Explicit control words are never dropped as echo.
        XCTAssertFalse(
            FullDuplexPolicy.isLikelyAssistantEcho(
                transcript: "stop",
                recentAssistantUtterance: "Tell me if you want me to stop."
            )
        )
        XCTAssertFalse(
            FullDuplexPolicy.isLikelyAssistantEcho(
                transcript: "yes",
                recentAssistantUtterance: "Say yes to confirm."
            )
        )
    }

    // MARK: - Mid-Drive & Chat Interruption Classification (EN + Bengali)

    func testDriveInterruptionRoutesConsentStopPauseResumeUndoAndSteer() {
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "yes",
                isDriving: true,
                isDrivePaused: false,
                isAwaitingConsent: true,
                recentAssistantUtterance: "Bring Safari to front?",
                capturedDuringAssistantSpeech: true
            ),
            .deliverConsent(.yes)
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "হ্যাঁ",
                isDriving: true,
                isDrivePaused: false,
                isAwaitingConsent: true,
                recentAssistantUtterance: nil,
                capturedDuringAssistantSpeech: false
            ),
            .deliverConsent(.yes)
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "wait stop",
                isDriving: true,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: nil,
                capturedDuringAssistantSpeech: false
            ),
            .stopDrive
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "থামো",
                isDriving: true,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: nil,
                capturedDuringAssistantSpeech: false
            ),
            .stopDrive
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "hold on",
                isDriving: true,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: nil,
                capturedDuringAssistantSpeech: false
            ),
            .pauseDrive
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "keep going",
                isDriving: true,
                isDrivePaused: true,
                isAwaitingConsent: false,
                recentAssistantUtterance: nil,
                capturedDuringAssistantSpeech: false
            ),
            .resumeDrive
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "undo last step",
                isDriving: true,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: nil,
                capturedDuringAssistantSpeech: false
            ),
            .undoLastStep
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "Wait, keep the title. Change only the second paragraph.",
                isDriving: true,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: "Editing the document now.",
                capturedDuringAssistantSpeech: true
            ),
            .steerDrive("Wait, keep the title. Change only the second paragraph.")
        )
    }

    func testChatBargeInIgnoresFillersAndEchoButAcceptsRealCorrection() {
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "uh huh",
                isDriving: false,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: nil,
                capturedDuringAssistantSpeech: false
            ),
            .ignore
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "the weather today is sunny and mild",
                isDriving: false,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: "The weather today is sunny and mild across the city.",
                capturedDuringAssistantSpeech: true
            ),
            .ignore
        )
        XCTAssertEqual(
            FullDuplexPolicy.classifyInterruption(
                transcript: "actually check tomorrow instead",
                isDriving: false,
                isDrivePaused: false,
                isAwaitingConsent: false,
                recentAssistantUtterance: "The weather today is sunny and mild.",
                capturedDuringAssistantSpeech: true
            ),
            .bargeInNewTurn("actually check tomorrow instead")
        )
    }

    // MARK: - Verified 1-Turn Batch Silent Finish Safety

    @MainActor
    private final class OneTurnBatchDoneWorld: AgentWorld {
        let failFirstField: Bool
        var modelCalls = 0
        var filled: [String: String] = [:]

        private let elements: [AXIndexedElement] = [
            AXIndexedElement(ref: "e1", role: "AXTextField", label: "Name", frame: CGRect(x: 100, y: 200, width: 300, height: 32), canSetValue: true),
            AXIndexedElement(ref: "e2", role: "AXTextField", label: "Email", frame: CGRect(x: 100, y: 250, width: 300, height: 32), canSetValue: true),
        ]

        init(failFirstField: Bool) {
            self.failFirstField = failFirstField
        }

        func observe() async -> Observation {
            Observation(
                jpeg: Data(),
                pixelWidth: 0,
                pixelHeight: 0,
                frontAppName: "Safari",
                frontBundleID: "com.apple.Safari",
                pageHost: "acme-widgets.example",
                accessibilitySummary: ComputerUseRefFormatter.formatSummary(elements, maxCharacters: 1500)
            )
        }

        func askModel(system: String, history: [String], observation: Observation) async -> String {
            modelCalls += 1
            if modelCalls == 1 {
                return """
                type_ref e1 "Jordan Avery" into "Name"
                type_ref e2 "jordan@acme-widgets.example" into "Email"
                done "Filled Name and Email."
                """
            }
            return #"ask_user "First field rejected input.""#
        }

        func target(for action: AgentAction) async -> AgentTarget? {
            guard case .typeRef(let ref, _, _) = action,
                  let el = elements.first(where: { $0.ref == ref }) else { return nil }
            return AgentTarget(role: el.role, label: el.label, frame: el.frame, isSecure: false)
        }

        func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool { false }
        func readBack(_ target: AgentTarget) async -> AgentTarget? { target }

        func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
            guard case .typeRef(let ref, let text, _) = action else { return .confirmed }
            if failFirstField && ref == "e1" { return .noop }
            filled[ref] = text
            return .confirmed
        }

        func consent(card: AgentCard) async -> ConsentAnswer? { .yes }
        func announce(_ line: String, kind: AnnouncementKind) async {}
        func interrupted() -> Bool { false }
        func now() -> Double { 0 }
        func record(_ record: StepRecord) {}
    }

    @MainActor
    func testVerifiedTrailingDoneFinishesInOneTurnAndAbortsBeforeDoneOnNoop() async {
        // Success case: all type_ref lines confirmed -> trailing done runs in Turn 1 (1 LLM call total).
        let successWorld = OneTurnBatchDoneWorld(failFirstField: false)
        let successLoop = AgentLoop(world: successWorld, caps: AgentCaps(maxSteps: 4, wallClockSeconds: 30), model: "test")
        let successEnd = await successLoop.run(
            task: "fill out the form",
            foreground: true,
            taskHost: "acme-widgets.example",
            systemPrompt: "test"
        )
        XCTAssertEqual(successEnd, .done("Filled Name and Email."))
        XCTAssertEqual(successWorld.modelCalls, 1)
        XCTAssertEqual(successWorld.filled["e1"], "Jordan Avery")
        XCTAssertEqual(successWorld.filled["e2"], "jordan@acme-widgets.example")

        // Failure case: Field 1 returns .noop -> batch halts BEFORE e2 or done can execute.
        let failWorld = OneTurnBatchDoneWorld(failFirstField: true)
        let failLoop = AgentLoop(world: failWorld, caps: AgentCaps(maxSteps: 4, wallClockSeconds: 30), model: "test")
        let failEnd = await failLoop.run(
            task: "fill out the form",
            foreground: true,
            taskHost: "acme-widgets.example",
            systemPrompt: "test"
        )
        XCTAssertEqual(failEnd, .askedUser("First field rejected input."))
        XCTAssertEqual(failWorld.modelCalls, 2)
        XCTAssertNil(failWorld.filled["e2"])
    }
}
