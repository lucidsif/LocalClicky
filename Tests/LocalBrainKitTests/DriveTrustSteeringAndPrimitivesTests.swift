import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class DriveTrustSteeringAndPrimitivesTests: XCTestCase {

    // MARK: - 1. DriveTrustPolicy

    func testDriveTrustPolicyHostScopingNormalizationRevocationAndCodable() throws {
        var policy = DriveTrustPolicy()
        XCTAssertTrue(policy.isEmpty)

        // Trusting a site in Chrome must be host-scoped and NEVER blanket all of Chrome.
        policy.trust(bundleID: "com.google.Chrome", pageHost: "  WWW.Mail.Google.com ")
        XCTAssertFalse(policy.isEmpty)
        XCTAssertTrue(policy.trustedBundleIDs.isEmpty)
        XCTAssertEqual(policy.trustedHosts, ["mail.google.com"])
        XCTAssertTrue(policy.isTrusted(bundleID: "com.google.Chrome", pageHost: "mail.google.com"))
        XCTAssertTrue(policy.isTrusted(bundleID: "com.google.Chrome", pageHost: "www.mail.google.com"))
        XCTAssertFalse(policy.isTrusted(bundleID: "com.google.Chrome", pageHost: "bank.example.com"))
        XCTAssertFalse(policy.isTrusted(bundleID: "com.google.Chrome", pageHost: nil))

        // Trusting a native app stores lowercased/trimmed bundleID.
        policy.trust(bundleID: " Com.Apple.Notes ", pageHost: nil)
        XCTAssertTrue(policy.isTrusted(bundleID: "com.apple.Notes", pageHost: nil))
        XCTAssertTrue(policy.isTrusted(bundleID: "com.apple.notes", pageHost: ""))
        XCTAssertFalse(policy.isTrusted(bundleID: "com.apple.Safari", pageHost: nil))

        // Blocked system apps are never trusted even if manually injected.
        policy.trust(bundleID: "com.apple.Terminal", pageHost: nil)
        XCTAssertFalse(policy.trustedBundleIDs.contains("com.apple.terminal"))
        var tampered = policy
        tampered.trustedBundleIDs.insert("com.apple.terminal")
        XCTAssertFalse(tampered.isTrusted(bundleID: "com.apple.Terminal", pageHost: nil))

        // Codable round-trip preserves normalized entries.
        let encoded = try JSONEncoder().encode(policy)
        let decoded = try JSONDecoder().decode(DriveTrustPolicy.self, from: encoded)
        XCTAssertEqual(decoded, policy)

        // Revocation and clear.
        policy.revoke(host: "MAIL.GOOGLE.COM")
        XCTAssertFalse(policy.isTrusted(bundleID: "com.google.Chrome", pageHost: "mail.google.com"))
        XCTAssertTrue(policy.isTrusted(bundleID: "com.apple.Notes", pageHost: nil))
        policy.revoke(bundleID: "COM.APPLE.NOTES")
        XCTAssertTrue(policy.isEmpty)

        policy.trust(bundleID: "com.apple.Notes", pageHost: nil)
        policy.trust(bundleID: "com.apple.Safari", pageHost: "docs.swift.org")
        policy.clear()
        XCTAssertTrue(policy.isEmpty)
    }

    func testDriveTrustPolicyIroncladSafetyGate() {
        let notesCtx = RiskContext(
            taskText: "edit note",
            taskApp: "Notes",
            frontAppName: "Notes",
            frontBundleID: "com.apple.Notes",
            targetRole: "AXButton",
            targetLabel: "New Note",
            isFirstActionInApp: true
        )
        let benignClick = AgentAction.click(x: 100, y: 100, label: "New Note")

        // .refuse and .allow are ALWAYS false.
        XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: .refuse("that would delete something."), action: benignClick, context: notesCtx))
        XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: .allow, action: benignClick, context: notesCtx))

        // Soft benign asks are trustable.
        XCTAssertTrue(DriveTrustPolicy.mayTrust(
            verdict: .ask("this is the first action in this app."),
            action: benignClick,
            context: notesCtx
        ))
        XCTAssertTrue(DriveTrustPolicy.mayTrust(
            verdict: .ask("that types into a field the task did not name."),
            action: .type(text: "hello", into: "Body"),
            context: notesCtx
        ))
        XCTAssertTrue(DriveTrustPolicy.mayTrust(
            verdict: .ask("that opens another app."),
            action: .openApp(name: "Notes"),
            context: notesCtx
        ))
        XCTAssertTrue(DriveTrustPolicy.mayTrust(
            verdict: .ask("this is the first action in this app."),
            action: .menu(path: "File > Export..."),
            context: notesCtx
        ))
        XCTAssertTrue(DriveTrustPolicy.mayTrust(
            verdict: .ask("this is the first action in this app."),
            action: .drag(fromX: 100, fromY: 200, toX: 400, toY: 200, label: "Slider"),
            context: notesCtx
        ))

        // SendGuard / submit / delete / payment / credential / quit reasons are NEVER trustable.
        let nonTrustableReasons = [
            "that could send or discard something.",
            "that could submit or publish something.",
            "that could quit or sign out of an app.",
            "that would delete something.",
            "that moves to trash.",
            "that archives the thread.",
            "that touches a password field.",
            "that is a payment step.",
            "that reads card details.",
            "that exposes a secret token.",
        ]
        for reason in nonTrustableReasons {
            XCTAssertFalse(
                DriveTrustPolicy.mayTrust(verdict: .ask(reason), action: benignClick, context: notesCtx),
                "reason must never be trustable: \(reason)"
            )
        }

        // SendGuard / sensitive target labels are NEVER trustable even under a soft ask reason.
        for label in ["Send", "Send now", "Discard draft", "Archive", "Delete", "Move to Trash", "Submit", "Publish", "Password", "Card number"] {
            XCTAssertFalse(
                DriveTrustPolicy.mayTrust(
                    verdict: .ask("this is the first action in this app."),
                    action: .click(x: 10, y: 10, label: label),
                    context: notesCtx
                ),
                "label must never be trustable: \(label)"
            )
        }

        // Secure field and cmd+q are NEVER trustable.
        var secureCtx = notesCtx
        secureCtx.targetIsSecureField = true
        XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: .ask("this is the first action in this app."), action: benignClick, context: secureCtx))
        XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: .ask("that key combination can change things."), action: .key(combo: "cmd+q"), context: notesCtx))

        // Blocked system apps (frontmost or openApp target) are NEVER trustable.
        for (name, bundle) in [
            ("Terminal", "com.apple.Terminal"),
            ("Keychain Access", "com.apple.keychainaccess"),
            ("System Settings", "com.apple.systempreferences"),
            ("Disk Utility", "com.apple.DiskUtility"),
        ] {
            var blockedCtx = notesCtx
            blockedCtx.frontAppName = name
            blockedCtx.frontBundleID = bundle
            XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: .ask("this is the first action in this app."), action: benignClick, context: blockedCtx), name)
            XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: .ask("that opens another app."), action: .openApp(name: name), context: notesCtx), name)
            XCTAssertFalse(DriveTrustPolicy.mayTrustForeground(bundleID: bundle, pageHost: nil), name)
        }

        XCTAssertTrue(DriveTrustPolicy.mayTrustForeground(bundleID: "com.apple.Notes", pageHost: nil))
        XCTAssertTrue(DriveTrustPolicy.mayTrustForeground(bundleID: "com.google.Chrome", pageHost: "mail.google.com"))
        XCTAssertFalse(DriveTrustPolicy.mayTrustForeground(bundleID: nil, pageHost: nil))
    }

    func testConsentAnswerAlwaysForAppParsing() {
        XCTAssertEqual(ConsentAnswer.parse("always"), .alwaysForApp)
        XCTAssertEqual(ConsentAnswer.parse("Always for this app."), .alwaysForApp)
        XCTAssertEqual(ConsentAnswer.parse("trust this app"), .alwaysForApp)
        XCTAssertEqual(ConsentAnswer.parse("yes"), .yes)
        XCTAssertEqual(ConsentAnswer.parse("no"), .no)
    }

    // MARK: - 2. ActionAdapter & RiskGate for .menu, .drag, .hover (TASK-75)

    func testActionAdapterParsesMenuDragAndHoverInJSONAndXML() throws {
        // Menu variants
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"menu","path":"File > Export..."}"#).get(),
            .menu(path: "File > Export...")
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"menu","menu_path":"Edit > Copy"}"#).get(),
            .menu(path: "Edit > Copy")
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"menu","item":"View > Zoom In"}"#).get(),
            .menu(path: "View > Zoom In")
        )
        XCTAssertEqual(
            try ActionAdapter.parse("<tool_call><function=menu><parameter=path>File > Export...</parameter></function></tool_call>").get(),
            .menu(path: "File > Export...")
        )
        XCTAssertEqual(ActionAdapter.parse(#"{"action":"menu","path":"   "}"#), .failure(.malformed("path")))

        // Drag variants
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"drag","from_x":100,"from_y":200,"to_x":400,"to_y":200,"label":"Slider"}"#).get(),
            .drag(fromX: 100, fromY: 200, toX: 400, toY: 200, label: "Slider")
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"drag","start_coordinate":[120,240],"end_coordinate":[600,240],"label":"Volume"}"#).get(),
            .drag(fromX: 120, fromY: 240, toX: 600, toY: 240, label: "Volume")
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"drag","from":[10,20],"to":[300,400]}"#).get(),
            .drag(fromX: 10, fromY: 20, toX: 300, toY: 400, label: "")
        )
        XCTAssertEqual(
            try ActionAdapter.parse("<tool_call><function=drag><parameter=from_x>50</parameter><parameter=from_y>60</parameter><parameter=to_x>500</parameter><parameter=to_y>60</parameter><parameter=label>Seek</parameter></function></tool_call>").get(),
            .drag(fromX: 50, fromY: 60, toX: 500, toY: 60, label: "Seek")
        )
        XCTAssertEqual(
            ActionAdapter.parse(#"{"action":"drag","from_x":1001,"from_y":200,"to_x":400,"to_y":200}"#),
            .failure(.coordinateOutOfRange)
        )

        // Hover variants
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"hover","x":500,"y":300,"label":"Icon"}"#).get(),
            .hover(x: 500, y: 300, ref: nil, label: "Icon")
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"hover","ref":"e4","label":"Row"}"#).get(),
            .hover(x: 0, y: 0, ref: "e4", label: "Row")
        )
        XCTAssertEqual(
            try ActionAdapter.parse("<tool_call><function=hover><parameter=ref>e7</parameter><parameter=label>Tooltip</parameter></function></tool_call>").get(),
            .hover(x: 0, y: 0, ref: "e7", label: "Tooltip")
        )
        XCTAssertEqual(
            ActionAdapter.parse(#"{"action":"hover","x":-1,"y":300}"#),
            .failure(.coordinateOutOfRange)
        )

        // Case names & Codable round-trip
        XCTAssertEqual(AgentAction.menu(path: "File > Save").caseName, "menu")
        XCTAssertEqual(AgentAction.drag(fromX: 1, fromY: 2, toX: 3, toY: 4, label: "x").caseName, "drag")
        XCTAssertEqual(AgentAction.hover(x: 1, y: 2, ref: "e1", label: "x").caseName, "hover")
        for action: AgentAction in [
            .menu(path: "File > Export..."),
            .drag(fromX: 10, fromY: 20, toX: 30, toY: 40, label: "Slider"),
            .hover(x: 50, y: 60, ref: "e4", label: "Row"),
        ] {
            let data = try JSONEncoder().encode(action)
            XCTAssertEqual(try JSONDecoder().decode(AgentAction.self, from: data), action)
        }
    }

    func testRiskGateForMenuDragAndHover() {
        let baseCtx = StepContext(
            taskText: "export note and adjust slider",
            taskApp: "Notes",
            frontAppName: "Notes",
            frontBundleID: "com.apple.Notes",
            targetRole: "AXButton",
            targetLabel: nil,
            isFirstActionInApp: false
        )
        let firstCtx = StepContext(
            taskText: "export note",
            taskApp: "Notes",
            frontAppName: "Notes",
            frontBundleID: "com.apple.Notes",
            isFirstActionInApp: true
        )
        let terminalCtx = StepContext(
            taskText: "check",
            taskApp: nil,
            frontAppName: "Terminal",
            frontBundleID: "com.apple.Terminal",
            isFirstActionInApp: false
        )

        // Menu: benign allows (soft-asks on first action in app).
        XCTAssertEqual(RiskGate.judge(.menu(path: "File > Export..."), baseCtx), .allow)
        if case .ask = RiskGate.judge(.menu(path: "File > Export..."), firstCtx) {} else {
            XCTFail("Expected soft ask on first action in app for benign menu")
        }

        // Menu: SendGuard fires on Send / Discard / Archive.
        XCTAssertEqual(
            RiskGate.judge(.menu(path: "Message > Send"), baseCtx),
            .ask("that could send or discard something.")
        )
        XCTAssertEqual(
            RiskGate.judge(.menu(path: "Draft \u{2192} Discard"), baseCtx),
            .ask("that could send or discard something.")
        )

        // Menu: Quit / Sign Out / Log Out asks (and is not trustable).
        for path in ["Notes > Quit Notes", "Account > Sign Out", "Account / Log Out"] {
            let verdict = RiskGate.judge(.menu(path: path), baseCtx)
            if case .ask = verdict {
                XCTAssertFalse(DriveTrustPolicy.mayTrust(verdict: verdict, action: .menu(path: path), context: baseCtx), path)
            } else {
                XCTFail("Expected ask for \(path), got \(verdict)")
            }
        }

        // Menu: Destructive leaves are refused.
        for path in ["Edit > Delete", "Finder > Empty Trash", "Disk > Erase...", "Drive > Format", "Settings > Reset All"] {
            if case .refuse = RiskGate.judge(.menu(path: path), baseCtx) {} else {
                XCTFail("Expected refuse for \(path)")
            }
        }

        // Drag: benign allowed after first action; Trash refused; Send asked.
        XCTAssertEqual(RiskGate.judge(.drag(fromX: 100, fromY: 200, toX: 400, toY: 200, label: "Slider"), baseCtx), .allow)
        if case .ask = RiskGate.judge(.drag(fromX: 100, fromY: 200, toX: 400, toY: 200, label: "Slider"), firstCtx) {} else {
            XCTFail("Expected soft ask on first action in app for drag")
        }
        if case .refuse = RiskGate.judge(.drag(fromX: 100, fromY: 200, toX: 400, toY: 200, label: "Trash"), baseCtx) {} else {
            XCTFail("Expected refuse for drag to Trash")
        }
        XCTAssertEqual(
            RiskGate.judge(.drag(fromX: 100, fromY: 200, toX: 400, toY: 200, label: "Send"), baseCtx),
            .ask("that could send or discard something.")
        )

        // Hover: always allowed in normal apps (even first action), refused in blocked system apps.
        XCTAssertEqual(RiskGate.judge(.hover(x: 500, y: 300, ref: nil, label: "Icon"), firstCtx), .allow)
        XCTAssertEqual(RiskGate.judge(.hover(x: 0, y: 0, ref: "e4", label: "Row"), firstCtx), .allow)
        if case .refuse = RiskGate.judge(.hover(x: 500, y: 300, ref: nil, label: "Icon"), terminalCtx) {} else {
            XCTFail("Expected refuse for hover in Terminal")
        }
    }

    // MARK: - 3. AgentLoop Steering, Pause/Resume, Undo & AlwaysForApp Trust (TASK-74)

    @MainActor
    private final class InteractiveFakeWorld: AgentWorld {
        var clock = 0.0
        var replies: [String] = []
        var frontApp = ("Notes", "com.apple.Notes")
        var pageHost: String?
        var targetsByRef: [String: AgentTarget] = [:]
        var consentPolicy: (AgentCard) -> ConsentAnswer? = { _ in .yes }
        var needsForegroundFor: (AgentAction) -> Bool = { _ in false }
        var queuedDirectives: [AgentDirective] = []
        var onExecute: ((AgentAction, InteractiveFakeWorld) -> Void)?
        var pauseWaitHook: ((InteractiveFakeWorld) -> Void)?
        var undoSummaryToReturn: String? = "reverted click"

        var trustPolicy = DriveTrustPolicy()
        var modelHistories: [[String]] = []
        var cards: [AgentCard] = []
        var executed: [(action: AgentAction, foreground: Bool)] = []
        var announcements: [(line: String, kind: AnnouncementKind)] = []
        var undoCallCount = 0
        var trustedCalls: [(bundleID: String?, pageHost: String?)] = []

        func observe() async -> Observation {
            Observation(
                jpeg: Data(),
                pixelWidth: 0,
                pixelHeight: 0,
                frontAppName: frontApp.0,
                frontBundleID: frontApp.1,
                pageHost: pageHost,
                accessibilitySummary: "[e1] button \"Add\"\n[e2] button \"Next\"\n[e5] button \"Send\""
            )
        }

        func askModel(system: String, history: [String], observation: Observation) async -> String {
            clock += 0.2
            let idx = min(modelHistories.count, max(replies.count - 1, 0))
            modelHistories.append(history)
            return replies[idx]
        }

        func target(for action: AgentAction) async -> AgentTarget? {
            switch action {
            case .clickRef(let ref, _), .typeRef(let ref, _, _):
                return targetsByRef[ref]
            case .click(_, _, let label):
                return AgentTarget(role: "AXButton", label: label, frame: CGRect(x: 10, y: 10, width: 60, height: 24))
            default:
                return nil
            }
        }

        func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
            executed.append((action, foreground))
            onExecute?(action, self)
            return .confirmed
        }

        func readBack(_ target: AgentTarget) async -> AgentTarget? { target }

        func consent(card: AgentCard) async -> ConsentAnswer? {
            cards.append(card)
            return consentPolicy(card)
        }

        func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool {
            needsForegroundFor(action)
        }

        func announce(_ line: String, kind: AnnouncementKind) async {
            announcements.append((line, kind))
        }

        func interrupted() -> Bool { false }
        func now() -> Double { clock }
        func record(_ record: StepRecord) {}

        func nextDirective() async -> AgentDirective? {
            queuedDirectives.isEmpty ? nil : queuedDirectives.removeFirst()
        }

        func waitWhilePaused() async {
            pauseWaitHook?(self)
        }

        func undoLastExecutedStep() async -> String? {
            undoCallCount += 1
            return undoSummaryToReturn
        }

        func didTrustApp(bundleID: String?, pageHost: String?) {
            trustedCalls.append((bundleID, pageHost))
            trustPolicy.trust(bundleID: bundleID, pageHost: pageHost)
        }
    }

    @MainActor
    func testAgentLoopMidFlightSteeringBreaksBatchAndInjectsHistory() async {
        let world = InteractiveFakeWorld()
        world.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Add", frame: CGRect(x: 10, y: 10, width: 60, height: 24)),
            "e2": AgentTarget(role: "AXButton", label: "Next", frame: CGRect(x: 10, y: 50, width: 60, height: 24)),
        ]
        world.replies = [
            #"{"actions":[{"action":"click_ref","ref":"e1","label":"Add"},{"action":"click_ref","ref":"e2","label":"Next"}]}"#,
            #"{"action":"done","summary":"steered cleanly"}"#,
        ]
        world.onExecute = { action, w in
            if action == .clickRef(ref: "e1", label: "Add") {
                w.queuedDirectives.append(.steer("skip Next and finish"))
            }
        }

        let end = await AgentLoop(world: world, caps: .drive).run(task: "add an item")
        XCTAssertEqual(end, .done("steered cleanly"))
        // Action 2 ("Next") was NOT executed because steer broke the batch.
        XCTAssertEqual(world.executed.map(\.action), [.clickRef(ref: "e1", label: "Add")])
        XCTAssertTrue(world.announcements.contains { $0.line == "steering: skip Next and finish" && $0.kind == .notice })
        XCTAssertEqual(world.modelHistories.count, 2)
        XCTAssertTrue(world.modelHistories[1].contains("USER STEERED MID-RUN: skip Next and finish"))
    }

    @MainActor
    func testAgentLoopUndoLastStepBreaksBatchAndCallsUndo() async {
        let world = InteractiveFakeWorld()
        world.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Add", frame: CGRect(x: 10, y: 10, width: 60, height: 24)),
            "e2": AgentTarget(role: "AXButton", label: "Next", frame: CGRect(x: 10, y: 50, width: 60, height: 24)),
        ]
        world.undoSummaryToReturn = "pressed cmd+z"
        world.replies = [
            #"{"actions":[{"action":"click_ref","ref":"e1","label":"Add"},{"action":"click_ref","ref":"e2","label":"Next"}]}"#,
            #"{"action":"done","summary":"recovered after undo"}"#,
        ]
        world.onExecute = { action, w in
            if action == .clickRef(ref: "e1", label: "Add") {
                w.queuedDirectives.append(.undoLastStep)
            }
        }

        let end = await AgentLoop(world: world, caps: .drive).run(task: "add an item")
        XCTAssertEqual(end, .done("recovered after undo"))
        XCTAssertEqual(world.undoCallCount, 1)
        XCTAssertEqual(world.executed.map(\.action), [.clickRef(ref: "e1", label: "Add")])
        XCTAssertTrue(world.announcements.contains { $0.line == "undid last step." && $0.kind == .notice })
        XCTAssertTrue(world.modelHistories[1].contains("USER UNDID LAST STEP: pressed cmd+z"))
    }

    @MainActor
    func testAgentLoopPauseDoesNotBurnWallClockBudget() async {
        let world = InteractiveFakeWorld()
        var pauseFired = false
        world.queuedDirectives = [.pause, .resume]
        world.pauseWaitHook = { w in
            if !pauseFired {
                pauseFired = true
                // Simulate being paused for 500s (> 180s wallClockSeconds).
                w.clock += 500
            }
        }
        world.replies = [#"{"action":"done","summary":"resumed ok"}"#]

        let end = await AgentLoop(world: world, caps: .drive).run(task: "quick task")
        XCTAssertEqual(end, .done("resumed ok"))
        XCTAssertTrue(pauseFired)
    }

    @MainActor
    func testAgentLoopAlwaysForAppTrustsSoftPromptsAndForegroundButNeverSendGuard() async {
        let world = InteractiveFakeWorld()
        world.frontApp = ("Google Chrome", "com.google.Chrome")
        world.pageHost = "mail.google.com"
        world.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 10, y: 10, width: 80, height: 30)),
            "e5": AgentTarget(role: "AXButton", label: "Send", frame: CGRect(x: 10, y: 50, width: 80, height: 30)),
        ]
        world.needsForegroundFor = { $0.caseName == "key" }
        world.consentPolicy = { card in
            if card.canTrustApp { return .alwaysForApp }
            return .no
        }
        world.replies = [
            #"{"action":"click_ref","ref":"e1","label":"Compose"}"#,
            #"{"action":"key","combo":"cmd+s"}"#,
            #"{"action":"click_ref","ref":"e5","label":"Send"}"#,
        ]

        let end = await AgentLoop(world: world, caps: .drive).run(task: "draft email on mail.google.com", taskHost: "mail.google.com")
        XCTAssertEqual(end, .declined)

        // Card 1: first action in app -> trustable ("mail.google.com") -> user answers .alwaysForApp.
        // Step 2: cmd+s (both soft risk ask AND foreground needed) -> AUTO-APPROVED with 0 cards!
        // Step 3: Send button -> MUST STILL SHOW CARD with canTrustApp == false -> declined!
        XCTAssertEqual(world.cards.count, 2)
        XCTAssertTrue(world.cards[0].canTrustApp)
        XCTAssertEqual(world.cards[0].trustLabel, "mail.google.com")
        XCTAssertEqual(world.trustedCalls.count, 1)
        XCTAssertEqual(world.trustPolicy.trustedHosts, ["mail.google.com"])
        XCTAssertTrue(world.trustPolicy.trustedBundleIDs.isEmpty)

        XCTAssertEqual(world.cards[1].action, .clickRef(ref: "e5", label: "Send"))
        XCTAssertFalse(world.cards[1].canTrustApp)
        XCTAssertNil(world.cards[1].trustLabel)
        XCTAssertEqual(world.executed.map(\.action.caseName), ["click_ref", "key"])
        XCTAssertEqual(world.executed[1].foreground, true)
    }

    // MARK: - 4. Zero-LLM Undo / Redo in DesktopCommandPlanner & ConversationRouter (TASK-74)

    func testZeroLLMUndoAndRedoPlanningAndRouting() {
        for phrase in ["undo", "undo that", "Undo that.", "please undo that", "undo last action", "undo the last step"] {
            let cmd = DesktopCommandPlanner.plan(transcript: phrase)
            XCTAssertEqual(cmd, .undo, phrase)
            XCTAssertEqual(cmd?.keyCombo, "cmd+z", phrase)
            XCTAssertEqual(cmd?.spokenConfirmation, "undid that.", phrase)
        }

        for phrase in ["redo", "redo that", "Redo that!", "can you redo that", "redo last action", "redo the last step"] {
            let cmd = DesktopCommandPlanner.plan(transcript: phrase)
            XCTAssertEqual(cmd, .redo, phrase)
            XCTAssertEqual(cmd?.keyCombo, "cmd+shift+z", phrase)
            XCTAssertEqual(cmd?.spokenConfirmation, "redid that.", phrase)
        }

        // Strict rejections: questions, multi-step chains, dangerous verbs, non-bare objects.
        for rejected in [
            "how do i undo?",
            "what does redo do",
            "undo that and then close the window",
            "undo send",
            "undo delete",
            "redo and archive",
            "undo the sketch",
            "undo my last email",
        ] {
            XCTAssertNil(DesktopCommandPlanner.plan(transcript: rejected), "should reject: \(rejected)")
        }

        // ConversationRouter routes undo/redo to .desktopCommand in both vision and text modes.
        let screenCtx = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )
        let textCtx = ConversationRouter.Context(
            visionModeSelected: false,
            screenAvailable: false,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )
        for phrase in ["undo", "undo that", "undo last action", "redo", "redo that"] {
            XCTAssertEqual(ConversationRouter.route(transcript: phrase, context: screenCtx), .desktopCommand, phrase)
            XCTAssertEqual(ConversationRouter.route(transcript: phrase, context: textCtx), .desktopCommand, phrase)
        }

        // DrawingRouting still preserves .undoSketch when a kept sketch is active.
        XCTAssertEqual(
            DrawingRouting.route(transcript: "undo that", context: screenCtx, hasUsableInk: false, drawingEnabled: true, sketchCanvas: .kept),
            .undoSketch
        )
        XCTAssertEqual(
            DrawingRouting.route(transcript: "undo that", context: screenCtx, hasUsableInk: false, drawingEnabled: true, sketchCanvas: .none),
            .desktopCommand
        )
    }
}
