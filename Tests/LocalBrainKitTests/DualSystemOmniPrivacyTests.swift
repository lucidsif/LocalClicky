import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class DualSystemOmniPrivacyTests: XCTestCase {

    // MARK: - DualSystemDispatcher & BackgroundTaskSnapshot (TASK-112)

    func testDualSystemDispatcherSeparatesStopStatusSteerAndForegroundChat() {
        let active = BackgroundTaskSnapshot(
            isRunning: true,
            isPaused: false,
            taskSummary: "Fill out the contact form",
            activeAppName: "Safari",
            currentStep: 2,
            totalSteps: 8,
            lastActionLabel: "typing email",
            elapsedSeconds: 5
        )

        XCTAssertEqual(
            DualSystemDispatcher.classify(transcript: "stop", activeTask: active),
            .stopBackground
        )
        XCTAssertEqual(
            DualSystemDispatcher.classify(transcript: "থামো", activeTask: active),
            .stopBackground
        )
        XCTAssertEqual(
            DualSystemDispatcher.classify(transcript: "how's it going?", activeTask: active),
            .statusCheck
        )
        XCTAssertEqual(
            DualSystemDispatcher.classify(transcript: "what step are you on", activeTask: active),
            .statusCheck
        )
        XCTAssertEqual(
            DualSystemDispatcher.classify(transcript: "what time is it in Tokyo?", activeTask: active),
            .foregroundConversation(query: "what time is it in Tokyo?")
        )
        XCTAssertEqual(
            DualSystemDispatcher.classify(transcript: "explain what a mutex is", activeTask: active),
            .foregroundConversation(query: "explain what a mutex is")
        )
        XCTAssertEqual(
            DualSystemDispatcher.classify(
                transcript: "wait, keep the title, change only the second paragraph",
                activeTask: active
            ),
            .steerBackground(
                instruction: "wait, keep the title, change only the second paragraph",
                requiresFreshReGround: true
            )
        )
        XCTAssertEqual(
            DualSystemDispatcher.classify(transcript: "click Cancel instead", activeTask: active),
            .steerBackground(instruction: "click Cancel instead", requiresFreshReGround: true)
        )

        XCTAssertEqual(active.spokenStatusLine, "working on step 2 of 8 in Safari — typing email.")
        XCTAssertEqual(active.compactBadgeText, "Safari · Step 2/8")
    }

    // MARK: - DuplexOmniTransport & Safety Bridge (TASK-113)

    func testLoopbackRealtimeOmniTransportValidatesLoopbackAndBlocksControlPorts() throws {
        let validURL = URL(string: "ws://127.0.0.1:8895/v1/realtime")!
        let transport = try LoopbackRealtimeOmniTransport(endpointURL: validURL)
        XCTAssertEqual(transport.endpointURL, validURL)
        XCTAssertTrue(transport.capabilities.requiresLoopbackOnly)

        XCTAssertEqual(
            LoopbackRealtimeOmniTransport.validateLoopbackRealtimeURL(
                URL(string: "wss://api.openai.com/v1/realtime")!
            ),
            .nonLoopbackEndpointRejected("wss://api.openai.com/v1/realtime")
        )
        XCTAssertEqual(
            LoopbackRealtimeOmniTransport.validateLoopbackRealtimeURL(
                URL(string: "ws://127.0.0.1:3773/v1/realtime")!
            ),
            .forbiddenControlPlanePort(3773)
        )
        XCTAssertEqual(
            LoopbackRealtimeOmniTransport.validateLoopbackRealtimeURL(
                URL(string: "ws://localhost:3774/v1/realtime")!
            ),
            .forbiddenControlPlanePort(3774)
        )

        let registry = DuplexOmniTransportRegistry()
        registry.register(transport)
        XCTAssertEqual(registry.transport(id: transport.id)?.displayName, transport.displayName)
        registry.unregister(id: transport.id)
        XCTAssertNil(registry.transport(id: transport.id))
    }

    func testLoopbackRealtimeOmniWireCodecRoundTrip() {
        let cancelFrame = LoopbackRealtimeOmniTransport.encodeOutboundEvent(.bargeInInterrupt)
        XCTAssertTrue(cancelFrame.contains("\"response.cancel\""))

        let axFrame = LoopbackRealtimeOmniTransport.encodeOutboundEvent(.axElementsDelta("[e1] AXButton Save"))
        XCTAssertTrue(axFrame.contains("input_ax.delta"))

        let decodedTool = LoopbackRealtimeOmniTransport.decodeInboundFrame(
            #"{"type":"response.tool_call","call_id":"c1","name":"click_ref","arguments":"{\"ref\":\"e3\",\"label\":\"Settings\"}"}"#
        )
        XCTAssertEqual(
            decodedTool,
            .toolCall(id: "c1", name: "click_ref", argumentsJSON: #"{"ref":"e3","label":"Settings"}"#)
        )
        XCTAssertEqual(
            LoopbackRealtimeOmniTransport.decodeInboundFrame(#"{"type":"response.interrupted"}"#),
            .interrupted
        )
    }

    func testDuplexToolCallSafetyBridgeEnforcesRiskGateAndSendGuard() {
        // Safe click in Safari -> allow or ask depending on first-action, never crashes
        let safeEval = DuplexToolCallSafetyBridge.evaluate(
            callID: "c1",
            toolName: "click_ref",
            argumentsJSON: #"{"ref":"e2","label":"Settings"}"#,
            frontBundleID: "com.apple.Safari",
            frontAppName: "Safari"
        )
        XCTAssertEqual(safeEval.action, .clickRef(ref: "e2", label: "Settings"))
        XCTAssertNil(safeEval.parseError)

        // Send button must trigger SendGuard ask (never silently allow)
        let sendEval = DuplexToolCallSafetyBridge.evaluate(
            callID: "c2",
            toolName: "click_ref",
            argumentsJSON: #"{"ref":"e9","label":"Send"}"#,
            frontBundleID: "com.apple.mail",
            frontAppName: "Mail"
        )
        if case .ask = sendEval.risk {
            // Expected SendGuard confirmation
        } else {
            XCTFail("Expected SendGuard .ask for Send button, got \(sendEval.risk)")
        }

        // Terminal is always refused
        let terminalEval = DuplexToolCallSafetyBridge.evaluate(
            callID: "c3",
            toolName: "open_app",
            argumentsJSON: #"{"name":"Terminal"}"#,
            frontBundleID: "com.apple.Safari",
            frontAppName: "Safari"
        )
        if case .refuse = terminalEval.risk {
            // Expected block
        } else {
            XCTFail("Expected .refuse for Terminal, got \(terminalEval.risk)")
        }
    }

    // MARK: - LocalPrivacyShield (TASK-114)

    func testLocalPrivacyShieldExcludesPasswordManagersAndRedactsSecrets() {
        XCTAssertTrue(LocalPrivacyShield.isPrivacyExcludedApp(bundleID: "com.1password.1password", appName: "1Password"))
        XCTAssertTrue(LocalPrivacyShield.isPrivacyExcludedApp(bundleID: "com.apple.Passwords", appName: "Passwords"))
        XCTAssertTrue(LocalPrivacyShield.isPrivacyExcludedApp(bundleID: "com.bitwarden.desktop", appName: "Bitwarden"))
        XCTAssertTrue(
            LocalPrivacyShield.isPrivacyExcludedApp(
                bundleID: "com.example.vault",
                appName: "MyVault",
                customExcludedBundleIDs: ["com.example.vault"]
            )
        )
        XCTAssertFalse(LocalPrivacyShield.isPrivacyExcludedApp(bundleID: "com.apple.Safari", appName: "Safari"))

        let fakeOpenAI = ["sk", "proj", String(repeating: "a", count: 32)].joined(separator: "-")
        let fakeGitHub = ["ghp", String(repeating: "b", count: 32)].joined(separator: "_")
        let fakeAWS = ["AKIA", "IOSFODNN7", "EXAMPLE"].joined()
        let fakeJWT = [
            "eyJ" + "hbGciOiJIUzI1NiJ9",
            "eyJ" + "zdWIiOiIxMjM0NTY3ODkwIn0",
            "dozjgNryP4J3jVmNHl0w5N_XgL0n3I9PlFUP0THsR8U"
        ].joined(separator: ".")
        let fakeSSN = ["123", "45", "6789"].joined(separator: "-")
        let fakeCard = ["4532", "0151", "1283", "0366"].joined(separator: "-")

        let sample = """
        Normal text with order 12345678901234.
        OpenAI: \(fakeOpenAI)
        GitHub: \(fakeGitHub)
        AWS: \(fakeAWS)
        JWT: \(fakeJWT)
        SSN: \(fakeSSN)
        Card: \(fakeCard)
        """
        let report = LocalPrivacyShield.redactSecretsWithReport(in: sample)
        XCTAssertGreaterThanOrEqual(report.redactedCount, 6)
        XCTAssertTrue(report.text.contains("Normal text with order 12345678901234."))
        XCTAssertFalse(report.text.contains(fakeOpenAI))
        XCTAssertFalse(report.text.contains(fakeGitHub))
        XCTAssertFalse(report.text.contains(fakeAWS))
        XCTAssertFalse(report.text.contains(fakeJWT))
        XCTAssertFalse(report.text.contains(fakeSSN))
        XCTAssertFalse(report.text.contains(fakeCard))
    }

    // MARK: - SmartTurnEndPolicy & WindowMoveDeltaReprojector (TASK-115)

    func testSmartTurnEndPolicyAdaptsToCompleteCommandsAndMidSentenceConnectors() {
        XCTAssertEqual(
            SmartTurnEndPolicy.recommendedSilenceHangSeconds(partialTranscript: "scroll down"),
            SmartTurnEndPolicy.fastCompleteHangSeconds
        )
        XCTAssertEqual(
            SmartTurnEndPolicy.recommendedSilenceHangSeconds(partialTranscript: "what time is it?"),
            SmartTurnEndPolicy.fastCompleteHangSeconds
        )
        XCTAssertEqual(
            SmartTurnEndPolicy.recommendedSilenceHangSeconds(partialTranscript: "open Safari and"),
            SmartTurnEndPolicy.midSentenceExtendedHangSeconds
        )
        XCTAssertEqual(
            SmartTurnEndPolicy.recommendedSilenceHangSeconds(partialTranscript: "আমি চাই যে"),
            SmartTurnEndPolicy.midSentenceExtendedHangSeconds
        )
        XCTAssertEqual(
            SmartTurnEndPolicy.recommendedSilenceHangSeconds(partialTranscript: nil),
            SmartTurnEndPolicy.standardHangSeconds
        )
    }

    func testWindowMoveDeltaReprojectorShiftsWhenMovedAndRejectsCollapsedWindow() {
        let oldFrame = CGRect(x: 100, y: 100, width: 800, height: 600)
        let movedFrame = CGRect(x: 250, y: 140, width: 800, height: 600)
        let res = WindowMoveDeltaReprojector.reproject(
            plannedPoint: CGPoint(x: 300, y: 200),
            observedWindowFrame: oldFrame,
            currentWindowFrame: movedFrame
        )
        XCTAssertEqual(res?.didShift, true)
        XCTAssertEqual(res?.adjustedPoint, CGPoint(x: 450, y: 240))

        // Collapsed/minimized window returns nil
        XCTAssertNil(
            WindowMoveDeltaReprojector.reproject(
                plannedPoint: CGPoint(x: 300, y: 200),
                observedWindowFrame: oldFrame,
                currentWindowFrame: CGRect(x: 100, y: 100, width: 0, height: 0)
            )
        )
    }
}
