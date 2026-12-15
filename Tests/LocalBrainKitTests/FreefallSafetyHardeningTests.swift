import Foundation
import XCTest
@testable import LocalBrainKit

final class FreefallSafetyHardeningTests: XCTestCase {

    // MARK: - DoubleEscapeKillSwitch

    func testDoubleEscapeWithinWindowTriggersAndResets() {
        var killSwitch = DoubleEscapeKillSwitch()
        XCTAssertEqual(DoubleEscapeKillSwitch.windowSeconds, 1.0)
        XCTAssertEqual(DoubleEscapeKillSwitch.escapeKeyCode, 53)

        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 100.0))
        XCTAssertTrue(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 100.35))

        // After triggering, state must reset so a 3rd Escape starts a fresh pair.
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 100.55))
    }

    func testSingleEscapeDoesNotTrigger() {
        var killSwitch = DoubleEscapeKillSwitch()
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 50.0))
    }

    func testExpiredEscapeArmsSecondEscapeForThirdPress() {
        var killSwitch = DoubleEscapeKillSwitch()
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 10.0))
        // 1.2s later exceeds default 1.0s window -> does not trigger, arms timestamp 11.2.
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 11.2))
        // 3rd Escape 0.4s later triggers against the 2nd Escape.
        XCTAssertTrue(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 11.6))
    }

    func testNonEscapeKeyBetweenEscapesResetsPendingState() {
        var killSwitch = DoubleEscapeKillSwitch()
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 20.0))
        // Press Return (keyCode 36) in between -> clears armed Escape.
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: 36, userData: 0, at: 20.2))
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 20.4))
    }

    func testAgentTaggedEscapeEventsAreIgnoredWithoutDisruptingUserPair() {
        var killSwitch = DoubleEscapeKillSwitch()
        let agentTag = InputInterlock.agentEventTag

        // Two agent-tagged Escapes never trigger.
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: agentTag, at: 30.0))
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: agentTag, at: 30.2))

        // User Escape armed, agent Escape & agent non-Escape arrive in between, user 2nd Escape still triggers.
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 40.0))
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: agentTag, at: 40.1))
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: 36, userData: agentTag, at: 40.2))
        XCTAssertTrue(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 40.4))
    }

    func testResetClearsArmedEscape() {
        var killSwitch = DoubleEscapeKillSwitch()
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 60.0))
        killSwitch.reset()
        XCTAssertFalse(killSwitch.recordKeyDown(keyCode: DoubleEscapeKillSwitch.escapeKeyCode, userData: 0, at: 60.2))
    }

    // MARK: - RiskGate & DriveTrustPolicy Newline / Tab-Then-Submit Hardening

    private func namedFieldContext(_ change: (inout StepContext) -> Void = { _ in }) -> StepContext {
        var ctx = StepContext(
            taskText: "fill the Subject field",
            taskApp: "Mail",
            frontAppName: "Mail",
            frontBundleID: "com.apple.mail",
            targetRole: "AXTextField",
            targetLabel: "Subject",
            taskHost: nil,
            isFirstActionInApp: false
        )
        change(&ctx)
        return ctx
    }

    func testSingleLineTypingIntoNamedFieldRemainsAllowed() {
        let ctx = namedFieldContext()
        XCTAssertFalse(RiskGate.containsEmbeddedNewline("Quarterly update"))
        XCTAssertFalse(RiskGate.containsTabThenSubmit("Quarterly update"))
        XCTAssertEqual(RiskGate.judge(.type(text: "Quarterly update", into: "Subject"), ctx), .allow)
        XCTAssertEqual(RiskGate.judge(.typeRef(ref: "e3", text: "Quarterly update", into: "Subject"), ctx), .allow)
    }

    func testEmbeddedNewlinesAskAndAreNeverTrustable() {
        let ctx = namedFieldContext()
        let samples = ["hello\nworld", "hello\r", "hello\r\nworld", "hello\u{2028}world", "hello\u{2029}world"]

        for sample in samples {
            XCTAssertTrue(RiskGate.containsEmbeddedNewline(sample), "expected newline detection for \(sample.debugDescription)")

            let typeAction = AgentAction.type(text: sample, into: "Subject")
            let typeVerdict = RiskGate.judge(typeAction, ctx)
            guard case .ask(let typeReason) = typeVerdict else {
                XCTFail("expected .ask for .type with \(sample.debugDescription), got \(typeVerdict)")
                continue
            }
            XCTAssertTrue(typeReason.contains("line break"), typeReason)
            XCTAssertFalse(
                DriveTrustPolicy.mayTrust(verdict: typeVerdict, action: typeAction, context: ctx),
                "newline .type must never be auto-trustable"
            )

            let refAction = AgentAction.typeRef(ref: "e3", text: sample, into: "Subject")
            let refVerdict = RiskGate.judge(refAction, ctx)
            guard case .ask(let refReason) = refVerdict else {
                XCTFail("expected .ask for .typeRef with \(sample.debugDescription), got \(refVerdict)")
                continue
            }
            XCTAssertTrue(refReason.contains("line break"), refReason)
            XCTAssertFalse(
                DriveTrustPolicy.mayTrust(verdict: refVerdict, action: refAction, context: ctx),
                "newline .typeRef must never be auto-trustable"
            )
        }
    }

    func testTabThenSubmitAsksAndIsNeverTrustable() {
        let ctx = namedFieldContext()
        for sample in ["subject\t ", "field\t\n", "field\t\r", "field\t\u{2028}"] {
            XCTAssertTrue(RiskGate.containsTabThenSubmit(sample), "expected tab-then-submit for \(sample.debugDescription)")

            for action in [
                AgentAction.type(text: sample, into: "Subject"),
                AgentAction.typeRef(ref: "e3", text: sample, into: "Subject"),
            ] {
                let verdict = RiskGate.judge(action, ctx)
                guard case .ask(let reason) = verdict else {
                    XCTFail("expected .ask for \(action), got \(verdict)")
                    continue
                }
                XCTAssertTrue(reason.contains("activate another button"), reason)
                XCTAssertFalse(
                    DriveTrustPolicy.mayTrust(verdict: verdict, action: action, context: ctx),
                    "tab-then-submit must never be auto-trustable"
                )
            }
        }
    }

    func testPlainTabBetweenWordsDoesNotFalselyTriggerTabThenSubmit() {
        let ctx = namedFieldContext()
        XCTAssertFalse(RiskGate.containsTabThenSubmit("col1\tcol2"))
        XCTAssertFalse(RiskGate.containsEmbeddedNewline("col1\tcol2"))
        XCTAssertEqual(RiskGate.judge(.type(text: "col1\tcol2", into: "Subject"), ctx), .allow)
        XCTAssertEqual(RiskGate.judge(.typeRef(ref: "e3", text: "col1\tcol2", into: "Subject"), ctx), .allow)
    }

    func testDriveTrustPolicyBlocksNewlineAndTabSubmitEvenUnderSoftAskReason() {
        let ctx = namedFieldContext { $0.isFirstActionInApp = true }
        let softVerdict = RiskVerdict.ask("this is the first action in this app.")
        XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: softVerdict, action: .type(text: "hi\n", into: "Subject"), context: ctx))
        XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: softVerdict, action: .typeRef(ref: "e3", text: "subject\t ", into: "Subject"), context: ctx))
    }
}
