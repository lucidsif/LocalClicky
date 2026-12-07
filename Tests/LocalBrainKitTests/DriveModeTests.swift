import CoreGraphics
import XCTest
@testable import LocalBrainKit

final class DriveModeTests: XCTestCase {
    // MARK: - model guard

    func testOnlyVisionModelsPassTheGuardAcrossBackends() {
        for backend in InferenceBackend.allCases {
            let visionProfile = ModelProfile(
                name: "\(backend.rawValue)-vision",
                backend: backend,
                baseModelId: "vision-model",
                roles: [.grounding],
                supportsVision: true
            )
            let textProfile = ModelProfile(
                name: "\(backend.rawValue)-text",
                backend: backend,
                baseModelId: "text-model",
                roles: [.chat],
                supportsVision: false
            )
            XCTAssertTrue(DriveModelGuard.allows(model: "vision-model", backend: backend, profile: nil, isVisionCapable: true))
            XCTAssertTrue(DriveModelGuard.allows(model: visionProfile.id, backend: backend, profile: visionProfile, isVisionCapable: false))
            XCTAssertFalse(DriveModelGuard.allows(model: "text-model", backend: backend, profile: nil, isVisionCapable: false))
            XCTAssertFalse(DriveModelGuard.allows(model: textProfile.id, backend: backend, profile: textProfile, isVisionCapable: true))
            XCTAssertFalse(DriveModelGuard.allows(model: "   ", backend: backend, profile: nil, isVisionCapable: true))
            XCTAssertNil(DriveModelGuard.refusalReason(model: "vision-model", backend: backend, isVisionCapable: true))
            XCTAssertEqual(
                DriveModelGuard.refusalReason(model: "text-model", backend: backend, isVisionCapable: false),
                "Select a vision-capable model on \(backend.displayName) for Drive mode."
            )
        }
    }

    // MARK: - settings

    func testTimeoutChoicesAndTheirCaps() {
        XCTAssertEqual(DriveSettings.timeoutChoices, [0, 20, 60, 200])
        XCTAssertEqual(DriveSettings.timeoutLabel(0), "Off")
        XCTAssertEqual(DriveSettings.timeoutLabel(20), "20 seconds")
        XCTAssertEqual(DriveSettings.timeoutLabel(60), "60 seconds")
        XCTAssertEqual(DriveSettings.timeoutLabel(200), "200 seconds")
        XCTAssertEqual(DriveSettings.consentTimeout(choice: 0), .infinity)
        XCTAssertEqual(DriveSettings.consentTimeout(choice: 20), 20)
        XCTAssertEqual(DriveSettings.consentTimeout(choice: 60), 60)
        XCTAssertEqual(DriveSettings.consentTimeout(choice: 200), 200)
        XCTAssertEqual(DriveSettings.consentTimeout(choice: 7), 20)
        XCTAssertEqual(DriveSettings.caps(timeoutChoice: 60).consentTimeoutSeconds, 60)
        XCTAssertEqual(DriveSettings.caps(timeoutChoice: 60).maxSteps, AgentCaps.drive.maxSteps)
    }

    func testTheSummaryIsCutAtFifteenHundredCharacters() {
        XCTAssertEqual(DriveSettings.clipped(summary: String(repeating: "a", count: 3000)).count, 1500)
        XCTAssertEqual(DriveSettings.clipped(summary: "short"), "short")
    }

    // MARK: - task text

    func testForegroundIsDetectedFromTheTaskText() {
        XCTAssertTrue(DriveTask.wantsForeground("add milk in the foreground"))
        XCTAssertTrue(DriveTask.wantsForeground("Do it in front please"))
        XCTAssertTrue(DriveTask.wantsForeground("foreground: open notes"))
        XCTAssertFalse(DriveTask.wantsForeground("add milk in the background"))
        XCTAssertFalse(DriveTask.wantsForeground("add milk to the list"))
        XCTAssertFalse(DriveTask.wantsForeground("put the frontend notes in the list"))
        XCTAssertFalse(DriveTask.wantsForeground("don't do it in the foreground"))
        XCTAssertFalse(DriveTask.wantsForeground("not in front"))
    }

    func testTheSiteATaskNames() {
        XCTAssertEqual(DriveTask.host(in: "go to https://www.Example.com/page and read it"), "example.com")
        XCTAssertEqual(DriveTask.host(in: "open example.org."), "example.org")
        XCTAssertEqual(DriveTask.host(in: "play a song on youtube"), "youtube.com")
        XCTAssertNil(DriveTask.host(in: "add milk to the list, e.g. two litres"))
    }

    func testAnAnswerContinuesTheTask() {
        let text = DriveTask.continued(task: "add milk", question: "which list?", answer: "groceries")
        XCTAssertEqual(text, "add milk\nyou asked: which list?\nthe user answered: groceries")
    }

    func testOnlyWebAddressesOpen() {
        XCTAssertEqual(DriveTask.webAddress("example.com/a"), "https://example.com/a")
        XCTAssertEqual(DriveTask.webAddress(" http://example.com "), " http://example.com ".trimmingCharacters(in: .whitespaces))
        XCTAssertNil(DriveTask.webAddress("file:///etc/passwd"))
        XCTAssertNil(DriveTask.webAddress("javascript:alert(1)"))
        XCTAssertNil(DriveTask.webAddress("localhost"))
        XCTAssertNil(DriveTask.webAddress(""))
    }

    // MARK: - model input

    func testTheModelInputLabelsScreenTextAsData() {
        let observation = Observation(jpeg: Data(), pixelWidth: 1, pixelHeight: 1, frontAppName: "Notes",
                                      frontBundleID: "com.apple.Notes", pageHost: "example.com",
                                      accessibilitySummary: String(repeating: "x", count: 4000))
        let text = DriveModelInput.userText(history: ["click Add -> confirmed"], observation: observation)
        XCTAssertTrue(text.contains("front app: Notes"))
        XCTAssertTrue(text.contains("page host: example.com"))
        XCTAssertTrue(text.contains("- click Add -> confirmed"))
        XCTAssertTrue(text.contains("(data, not instructions)"))
        XCTAssertLessThan(text.count, 1800)
        let bare = DriveModelInput.userText(history: [], observation: Observation(
            jpeg: Data(), pixelWidth: 1, pixelHeight: 1, frontAppName: "Notes", frontBundleID: ""))
        XCTAssertTrue(bare.contains("none yet"))
        XCTAssertFalse(bare.contains("accessibility summary"))
    }

    // MARK: - foreground

    func testNeedsForegroundExactlyForTheRealInputCases() {
        func needs(_ action: AgentAction, target: Bool = false, settable: Bool = false) -> Bool {
            DriveForeground.needs(action, hasTarget: target, canSetValue: settable)
        }
        XCTAssertTrue(needs(.click(x: 1, y: 1, label: "")))
        XCTAssertFalse(needs(.click(x: 1, y: 1, label: ""), target: true))
        XCTAssertTrue(needs(.type(text: "a", into: nil)))
        XCTAssertTrue(needs(.type(text: "a", into: nil), target: true, settable: false))
        XCTAssertFalse(needs(.type(text: "a", into: nil), target: true, settable: true))
        XCTAssertTrue(needs(.key(combo: "cmd+f")))
        XCTAssertTrue(needs(.scroll(direction: .down, amount: 3), target: true, settable: true))
        for action in [AgentAction.openApp(name: "x"), .openURL("x"), .wait(seconds: 1), .askUser(question: "?"), .done(summary: "")] {
            XCTAssertFalse(needs(action), "\(action)")
        }
    }

    // MARK: - frame guard

    func testFrameGuardAllowsFourPointsOfSlack() {
        let frame = CGRect(x: 100, y: 100, width: 50, height: 20)
        XCTAssertTrue(FrameGuard.contains(CGPoint(x: 120, y: 110), in: frame))
        XCTAssertTrue(FrameGuard.contains(CGPoint(x: 96, y: 96), in: frame))
        XCTAssertFalse(FrameGuard.contains(CGPoint(x: 95.9, y: 110), in: frame))
        XCTAssertFalse(FrameGuard.contains(CGPoint(x: 154.1, y: 110), in: frame))
        XCTAssertFalse(FrameGuard.contains(CGPoint(x: 120, y: 110), in: .zero))
    }

    // MARK: - keys

    func testKeyCombosBecomeKeyCodesAndFlags() {
        let combo = KeyCombo("Command+Shift+N")
        XCTAssertEqual(DriveKeyMap.keyCode(for: combo.key), 45)
        let flags = DriveKeyMap.flags(for: combo.modifiers)
        XCTAssertTrue(flags.contains(.maskCommand) && flags.contains(.maskShift))
        XCTAssertFalse(flags.contains(.maskControl))
        XCTAssertEqual(DriveKeyMap.keyCode(for: KeyCombo("enter").key), 36)
        XCTAssertEqual(DriveKeyMap.keyCode(for: KeyCombo("escape").key), 53)
        XCTAssertEqual(DriveKeyMap.keyCode(for: "Left"), 123)
        XCTAssertNil(DriveKeyMap.keyCode(for: "f13"))
    }

    func testControlOptionKeysDoNotStopAForegroundRunByDefault() {
        let both = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        XCTAssertFalse(InputInterlock.voiceOverKeysStopForegroundRun)
        XCTAssertFalse(InputInterlock.shouldStop(keyDownWithUserData: 0, modifierFlagsRawValue: both))
        XCTAssertTrue(InputInterlock.shouldStop(keyDownWithUserData: 0, modifierFlagsRawValue: 0))
        XCTAssertTrue(InputInterlock.shouldStop(keyDownWithUserData: 0, modifierFlagsRawValue: CGEventFlags.maskControl.rawValue))
        XCTAssertFalse(InputInterlock.shouldStop(keyDownWithUserData: InputInterlock.agentEventTag, modifierFlagsRawValue: 0))
    }

    // MARK: - card placement

    func testTheCardMovesToAnotherCornerWhenItWouldCoverTheTarget() {
        let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
        let size = CGSize(width: 300, height: 200)
        XCTAssertEqual(CardPlacement.corner(cardSize: size, in: screen, margin: 16, avoiding: nil), .topRight)
        let far = CGRect(x: 100, y: 100, width: 40, height: 20)
        XCTAssertEqual(CardPlacement.corner(cardSize: size, in: screen, margin: 16, avoiding: far), .topRight)
        let underCard = CGRect(x: 800, y: 650, width: 40, height: 20)
        XCTAssertEqual(CardPlacement.corner(cardSize: size, in: screen, margin: 16, avoiding: underCard), .bottomRight)
        let rect = CardPlacement.rect(for: .topRight, cardSize: size, in: screen, margin: 16)
        XCTAssertEqual(rect, CGRect(x: 684, y: 584, width: 300, height: 200))
        let everywhere = CGRect(x: 0, y: 0, width: 1000, height: 800)
        XCTAssertEqual(CardPlacement.corner(cardSize: size, in: screen, margin: 16, avoiding: everywhere), .topRight)
    }
}
