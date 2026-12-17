import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class BrowserFormFillReliabilityTests: XCTestCase {

    // MARK: - DriveForeground (Safari & Chrome vs Native Apps)

    func testDriveForegroundRequiresRealKeystrokesForBrowserFormTyping() {
        let browsers = [
            "com.apple.Safari",
            "com.apple.SafariTechnologyPreview",
            "com.google.Chrome",
            "company.thebrowser.browser",
            "org.mozilla.firefox",
            "com.brave.browser",
            "com.microsoft.edgemac",
        ]
        for bundleID in browsers {
            let isBrowser = BackgroundDrivePolicy.isBrowser(bundleID: bundleID)
            XCTAssertTrue(isBrowser, "Expected \(bundleID) to classify as browser")
            XCTAssertTrue(
                DriveForeground.needs(
                    .typeRef(ref: "e1", text: "Alex", into: "Full Name"),
                    hasTarget: true,
                    canSetValue: true,
                    canPress: true,
                    isBrowser: isBrowser
                ),
                "Browser \(bundleID) must require foreground typing for .typeRef even when canSetValue == true"
            )
            XCTAssertTrue(
                DriveForeground.needs(
                    .type(text: "Alex", into: "Full Name"),
                    hasTarget: true,
                    canSetValue: true,
                    canPress: true,
                    isBrowser: isBrowser
                ),
                "Browser \(bundleID) must require foreground typing for .type even when canSetValue == true"
            )
        }

        // Native macOS apps keep zero-focus AXValue typing when canSetValue == true.
        XCTAssertFalse(
            DriveForeground.needs(
                .typeRef(ref: "e1", text: "Alex", into: "Note"),
                hasTarget: true,
                canSetValue: true,
                canPress: true,
                isBrowser: BackgroundDrivePolicy.isBrowser(bundleID: "com.apple.Notes")
            )
        )
    }

    // MARK: - DriveFormTypeVerifier

    func testFormTypeVerifierHandlesExactFormattedIdempotentAndNoopCases() {
        XCTAssertTrue(DriveFormTypeVerifier.alreadyMatches(liveValue: "  Alex Rivera ", intendedText: "alex rivera"))
        XCTAssertFalse(DriveFormTypeVerifier.alreadyMatches(liveValue: nil, intendedText: "Alex Rivera"))
        XCTAssertFalse(DriveFormTypeVerifier.alreadyMatches(liveValue: "Alex", intendedText: "Alex Rivera"))

        XCTAssertEqual(
            DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                hadReadableSettableElement: true,
                beforeValue: nil,
                afterValue: "Alex Rivera",
                intendedText: "Alex Rivera"
            ),
            .confirmed
        )
        // Formatted phone input still confirms when alphanumerics land.
        XCTAssertEqual(
            DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                hadReadableSettableElement: true,
                beforeValue: "",
                afterValue: "(555) 234-5678",
                intendedText: "5552345678"
            ),
            .confirmed
        )
        // Unchanged settable input returns .noop so AgentLoop knows Field 1 rejected input.
        XCTAssertEqual(
            DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                hadReadableSettableElement: true,
                beforeValue: "",
                afterValue: "",
                intendedText: "Alex Rivera"
            ),
            .noop
        )
        // Pre-existing substring that did not change must not falsely confirm.
        XCTAssertEqual(
            DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                hadReadableSettableElement: true,
                beforeValue: "hello world",
                afterValue: "hello world",
                intendedText: "hello"
            ),
            .noop
        )
        // Unreadable custom canvas/editor remains .unverifiable rather than false .noop.
        XCTAssertEqual(
            DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                hadReadableSettableElement: false,
                beforeValue: nil,
                afterValue: nil,
                intendedText: "Alex Rivera"
            ),
            .unverifiable
        )
    }

    // MARK: - 1-Turn Multi-Field Batching on Safari & Chrome

    @MainActor
    private final class BrowserFormBatchWorld: AgentWorld {
        let appName: String
        let bundleID: String
        let fieldRejectsFirstInput: Bool

        var modelCalls = 0
        var foregroundPrompts = 0
        var executedForegroundFlags: [Bool] = []
        var fieldValues: [String: String] = ["e1": "", "e2": "", "e3": ""]
        var trustPolicy = DriveTrustPolicy()

        private let elements: [AXIndexedElement] = [
            AXIndexedElement(ref: "e1", role: "AXTextField", label: "Full Name", frame: CGRect(x: 120, y: 260, width: 320, height: 36), canSetValue: true),
            AXIndexedElement(ref: "e2", role: "AXTextField", label: "Email Address", frame: CGRect(x: 120, y: 320, width: 320, height: 36), canSetValue: true),
            AXIndexedElement(ref: "e3", role: "AXTextArea", label: "Message", frame: CGRect(x: 120, y: 380, width: 320, height: 110), canSetValue: true),
        ]

        init(appName: String, bundleID: String, fieldRejectsFirstInput: Bool = false) {
            self.appName = appName
            self.bundleID = bundleID
            self.fieldRejectsFirstInput = fieldRejectsFirstInput
        }

        func observe() async -> Observation {
            Observation(
                jpeg: Data(),
                pixelWidth: 0,
                pixelHeight: 0,
                frontAppName: appName,
                frontBundleID: bundleID,
                pageHost: "acme-widgets.example",
                accessibilitySummary: ComputerUseRefFormatter.formatSummary(elements, maxCharacters: 1500)
            )
        }

        func askModel(system: String, history: [String], observation: Observation) async -> String {
            modelCalls += 1
            if modelCalls == 1 {
                return """
                type_ref e1 "Jordan Avery" into "Full Name"
                type_ref e2 "jordan@acme-widgets.example" into "Email Address"
                type_ref e3 "Interested in an accessibility audit." into "Message"
                """
            }
            return #"done "Filled out the contact form.""#
        }

        func target(for action: AgentAction) async -> AgentTarget? {
            guard case .typeRef(let ref, _, _) = action,
                  let el = elements.first(where: { $0.ref == ref }) else { return nil }
            return AgentTarget(role: el.role, label: el.label, frame: el.frame, isSecure: false)
        }

        func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool {
            DriveForeground.needs(
                action,
                hasTarget: target != nil,
                canSetValue: true,
                canPress: true,
                isBrowser: BackgroundDrivePolicy.isBrowser(bundleID: bundleID)
            )
        }

        func readBack(_ target: AgentTarget) async -> AgentTarget? {
            target
        }

        func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
            executedForegroundFlags.append(foreground)
            guard case .typeRef(let ref, let text, _) = action else { return .confirmed }
            guard foreground else { return .noop }
            let before = fieldValues[ref] ?? ""
            if fieldRejectsFirstInput && ref == "e1" {
                return DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                    hadReadableSettableElement: true,
                    beforeValue: before,
                    afterValue: before,
                    intendedText: text
                )
            }
            fieldValues[ref] = text
            return DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                hadReadableSettableElement: true,
                beforeValue: before,
                afterValue: fieldValues[ref],
                intendedText: text
            )
        }

        func consent(card: AgentCard) async -> ConsentAnswer? {
            if card.kind == .foreground {
                foregroundPrompts += 1
                return .alwaysForApp
            }
            return .yes
        }

        func didTrustApp(bundleID: String?, pageHost: String?) {
            trustPolicy.trust(bundleID: bundleID, pageHost: pageHost)
        }

        func announce(_ line: String, kind: AnnouncementKind) async {}
        func interrupted() -> Bool { false }
        func now() -> Double { 0 }
        func record(_ record: StepRecord) {}
    }

    @MainActor
    func testSafariAndChromeFillThreeFieldContactFormInOneBatchAfterSingleForegroundTrust() async {
        for (appName, bundleID) in [("Safari", "com.apple.Safari"), ("Google Chrome", "com.google.Chrome")] {
            let world = BrowserFormBatchWorld(appName: appName, bundleID: bundleID)
            let loop = AgentLoop(world: world, caps: AgentCaps(maxSteps: 4, wallClockSeconds: 30), model: "test-model")
            let end = await loop.run(
                task: "fill out the contact form on this page",
                foreground: false,
                taskHost: "acme-widgets.example",
                systemPrompt: "test"
            )

            guard case .done = end else {
                return XCTFail("Expected .done for \(appName), got \(end)")
            }
            XCTAssertEqual(world.foregroundPrompts, 1, "\(appName) should ask foreground trust once per site")
            XCTAssertEqual(world.executedForegroundFlags, [true, true, true], "\(appName) must run all 3 type_ref steps in foreground")
            XCTAssertEqual(world.fieldValues["e1"], "Jordan Avery")
            XCTAssertEqual(world.fieldValues["e2"], "jordan@acme-widgets.example")
            XCTAssertEqual(world.fieldValues["e3"], "Interested in an accessibility audit.")
            XCTAssertEqual(world.modelCalls, 2, "\(appName) should fill all 3 fields in 1 batch turn + 1 done turn")
        }
    }

    @MainActor
    func testBatchBreaksImmediatelyOnNoopWhenFirstFieldRejectsInput() async {
        let world = BrowserFormBatchWorld(appName: "Safari", bundleID: "com.apple.Safari", fieldRejectsFirstInput: true)
        let loop = AgentLoop(world: world, caps: AgentCaps(maxSteps: 3, wallClockSeconds: 30), model: "test-model")
        _ = await loop.run(
            task: "fill out the contact form on this page",
            foreground: false,
            taskHost: "acme-widgets.example",
            systemPrompt: "test"
        )

        XCTAssertEqual(world.executedForegroundFlags.count, 1, "Batch must break immediately after Field 1 .noop instead of blindly typing into Field 2/3")
        XCTAssertEqual(world.fieldValues["e2"], "")
        XCTAssertEqual(world.fieldValues["e3"], "")
    }

    // MARK: - Conversational Form Routing (Zero Unnecessary Full-Page Read)

    func testConversationalAndCommaPrefixedFormRequestsRouteStraightToComputerUse() {
        let ctx = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )
        let phrases = [
            "help me fill out the contact form",
            "can you help me fill out this form",
            "i'm on this page, fill out the contact form at the bottom",
            "on this website, fill out the form",
            "at this website, fill out the contact form",
            "scroll down to the contact form and fill it out",
            "hey, fill out the form on this page",
            "ok fill out this form",
            "just fill out the contact form",
        ]
        for phrase in phrases {
            XCTAssertEqual(
                ConversationRouter.route(transcript: phrase, context: ctx),
                .computerUse,
                "Expected '\(phrase)' to route straight to .computerUse without triggering full-page .screen read"
            )
        }

        // Questions and SendGuard refusals remain protected.
        XCTAssertEqual(
            ConversationRouter.route(transcript: "what does this contact form ask for?", context: ctx),
            .screen
        )
        XCTAssertEqual(
            ConversationRouter.route(transcript: "click send message", context: ctx),
            .refuseSend
        )
    }
}
