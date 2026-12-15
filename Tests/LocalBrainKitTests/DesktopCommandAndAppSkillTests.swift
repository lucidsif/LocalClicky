import Foundation
import XCTest
@testable import LocalBrainKit

final class DesktopCommandAndAppSkillTests: XCTestCase {

    // MARK: - DesktopCommandPlanner: Commands & Confirmations

    func testSuite4AndCoreDesktopCommandsPlanAccurately() {
        let cases: [(transcript: String, expected: DesktopCommand, keyCombo: String?, confirmation: String)] = [
            ("next tab", .nextTab, "ctrl+tab", "next tab."),
            ("previous tab", .previousTab, "ctrl+shift+tab", "previous tab."),
            ("tab 3", .selectTab(3), "cmd+3", "tab 3."),
            ("go back", .goBack, "cmd+[", "going back."),
            ("go forward", .goForward, "cmd+]", "going forward."),
            ("zoom in", .zoomIn, "cmd+=", "zoomed in."),
            ("zoom out", .zoomOut, "cmd+-", "zoomed out."),
            ("reset zoom", .resetZoom, "cmd+0", "zoom reset."),
            ("scroll down a bit", .scroll(direction: .down, amount: 3), nil, "scrolling down."),
            ("scroll up", .scroll(direction: .up, amount: 5), nil, "scrolling up."),
            ("scroll left", .scroll(direction: .left, amount: 5), nil, "scrolling left."),
            ("scroll right", .scroll(direction: .right, amount: 5), nil, "scrolling right."),
            ("page down", .scroll(direction: .down, amount: 10), nil, "scrolling down."),
            ("page up", .scroll(direction: .up, amount: 10), nil, "scrolling up."),
            ("double click", .doubleClickAtCursor, nil, "double clicked."),
            ("double click here", .doubleClickAtCursor, nil, "double clicked."),
            ("right click", .rightClickAtCursor, nil, "right clicked."),
            ("right click here", .rightClickAtCursor, nil, "right clicked."),
            ("copy screenshot", .copyScreenshot, nil, "screenshot copied."),
            ("Copy screenshot to clipboard.", .copyScreenshot, nil, "screenshot copied."),
        ]

        for entry in cases {
            let planned = DesktopCommandPlanner.plan(transcript: entry.transcript)
            XCTAssertEqual(planned, entry.expected, "transcript: \(entry.transcript)")
            XCTAssertEqual(planned?.keyCombo, entry.keyCombo, "keyCombo for: \(entry.transcript)")
            XCTAssertEqual(planned?.spokenConfirmation, entry.confirmation, "confirmation for: \(entry.transcript)")
        }
    }

    func testSelectTabSupportsDigitsAndOrdinals1Through9Only() {
        let ordinals = [
            (1, "first"), (2, "second"), (3, "third"),
            (4, "fourth"), (5, "fifth"), (6, "sixth"),
            (7, "seventh"), (8, "eighth"), (9, "ninth"),
        ]

        for (number, ordinal) in ordinals {
            XCTAssertEqual(DesktopCommandPlanner.plan(transcript: "tab \(number)"), .selectTab(number))
            XCTAssertEqual(DesktopCommandPlanner.plan(transcript: "switch to tab \(number)"), .selectTab(number))
            XCTAssertEqual(DesktopCommandPlanner.plan(transcript: "go to tab \(number)"), .selectTab(number))
            XCTAssertEqual(DesktopCommandPlanner.plan(transcript: "\(ordinal) tab"), .selectTab(number))
            XCTAssertEqual(DesktopCommandPlanner.plan(transcript: "switch to the \(ordinal) tab"), .selectTab(number))
            XCTAssertEqual(DesktopCommandPlanner.plan(transcript: "tab \(number)")?.keyCombo, "cmd+\(number)")
        }

        XCTAssertNil(DesktopCommandPlanner.plan(transcript: "tab 0"))
        XCTAssertNil(DesktopCommandPlanner.plan(transcript: "tab 10"))
        XCTAssertNil(DesktopCommandPlanner.plan(transcript: "tab 12"))
        XCTAssertNil(DesktopCommandPlanner.plan(transcript: "new tab"))
        XCTAssertNil(DesktopCommandPlanner.plan(transcript: "open a new tab"))
        XCTAssertNil(DesktopCommandPlanner.plan(transcript: "reopen closed tab"))
    }

    func testRepeatScrollStateRespects15SecondTTL() {
        let repeatPhrases = ["a little more", "a bit more", "scroll more", "keep scrolling", "more"]
        for phrase in repeatPhrases {
            XCTAssertTrue(DesktopCommandPlanner.isRepeatScrollPhrase(phrase), phrase)
        }
        XCTAssertFalse(DesktopCommandPlanner.isRepeatScrollPhrase("tell me more"))
        XCTAssertFalse(DesktopCommandPlanner.isRepeatScrollPhrase("more?"))

        let state = DesktopScrollRepeatState(direction: .up, amount: 5, recordedAt: 100.0)
        XCTAssertEqual(DesktopScrollRepeatState.ttlSeconds, 15.0)
        XCTAssertTrue(state.isValid(at: 100.0))
        XCTAssertTrue(state.isValid(at: 114.9))
        XCTAssertTrue(state.isValid(at: 115.0))
        XCTAssertFalse(state.isValid(at: 115.01))
        XCTAssertFalse(state.isValid(at: 99.9))

        for phrase in repeatPhrases {
            // Within 15s window -> repeats last scroll direction & amount.
            XCTAssertEqual(
                DesktopCommandPlanner.plan(transcript: phrase, lastScroll: state, now: 112.0),
                .scroll(direction: .up, amount: 5),
                "within TTL: \(phrase)"
            )
            // Expired (> 15s) -> nil.
            XCTAssertNil(
                DesktopCommandPlanner.plan(transcript: phrase, lastScroll: state, now: 115.1),
                "expired: \(phrase)"
            )
            // No prior scroll -> nil.
            XCTAssertNil(
                DesktopCommandPlanner.plan(transcript: phrase, lastScroll: nil, now: 112.0),
                "nil lastScroll: \(phrase)"
            )
        }
    }

    func testSafetyAndNonHijackRejections() {
        let rejected = [
            // Targeted clicks must NEVER match bare cursor double/right click.
            "double click send",
            "double click the file",
            "double click on settings",
            "right click settings",
            "right click the send button",
            "click the save button",
            "click send",
            // Questions must NEVER match.
            "how do I zoom in?",
            "how do i zoom in",
            "what does reset zoom do?",
            "why did it scroll down?",
            "where do I click?",
            "who is on tab 3?",
            "when should I go back?",
            "can you explain zoom out",
            "tell me how to next tab",
            // Multi-step chains must NEVER match.
            "go back and then email Bob",
            "zoom in after that scroll down",
            "next tab then close it",
            "then scroll down",
            "scroll down and click the first result",
            // Dangerous / destructive / send words must NEVER match.
            "scroll down and send",
            "zoom in delete",
            "next tab discard",
            "go back trash",
            "scroll down archive",
            // Browser tab creation/reopen stays out of DesktopCommandPlanner.
            "open a new tab",
            "new tab",
            "reopen closed tab",
        ]

        for phrase in rejected {
            XCTAssertNil(DesktopCommandPlanner.plan(transcript: phrase), "should reject: \(phrase)")
        }
    }

    // MARK: - ConversationRouter Integration

    func testConversationRouterRoutesDesktopCommandsWithoutRegressingExistingRoutes() {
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
        let recentScrollCtx = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: true,
            hasRecentDesktopScroll: true
        )

        let desktopPhrases = [
            "next tab",
            "previous tab",
            "tab 3",
            "go to tab 3",
            "first tab",
            "go back",
            "go forward",
            "zoom in",
            "zoom out",
            "reset zoom",
            "scroll down a bit",
            "double click",
            "double click here",
            "right click",
            "right click here",
            "copy screenshot",
            "copy screenshot to clipboard",
        ]

        for phrase in desktopPhrases {
            XCTAssertEqual(ConversationRouter.route(transcript: phrase, context: screenCtx), .desktopCommand, "screen: \(phrase)")
            XCTAssertEqual(ConversationRouter.route(transcript: phrase, context: textCtx), .desktopCommand, "text: \(phrase)")
        }

        // Repeat scroll requires `hasRecentDesktopScroll == true`.
        XCTAssertEqual(ConversationRouter.route(transcript: "a little more", context: recentScrollCtx), .desktopCommand)
        XCTAssertEqual(ConversationRouter.route(transcript: "a little more", context: screenCtx), .text)
        XCTAssertEqual(ConversationRouter.route(transcript: "keep scrolling", context: recentScrollCtx), .desktopCommand)
        XCTAssertEqual(ConversationRouter.route(transcript: "keep scrolling", context: screenCtx), .text)

        // Existing routes stay intact.
        XCTAssertEqual(ConversationRouter.route(transcript: "open a new tab", context: screenCtx), .browserCommand)
        XCTAssertEqual(ConversationRouter.route(transcript: "new tab", context: screenCtx), .browserCommand)
        XCTAssertEqual(ConversationRouter.route(transcript: "open a new tab and go to gmail", context: screenCtx), .browserCommand)
        XCTAssertEqual(ConversationRouter.route(transcript: "click the save button", context: screenCtx), .screenClick)
        XCTAssertEqual(ConversationRouter.route(transcript: "double click the file", context: screenCtx), .screenClick)
        XCTAssertEqual(ConversationRouter.route(transcript: "double click send", context: screenCtx), .refuseSend)
        XCTAssertEqual(ConversationRouter.route(transcript: "click send", context: screenCtx), .refuseSend)
        XCTAssertEqual(ConversationRouter.route(transcript: "where do I click", context: screenCtx), .screenPoint)
        XCTAssertEqual(ConversationRouter.route(transcript: "what is on my screen", context: screenCtx), .screen)
        XCTAssertEqual(ConversationRouter.route(transcript: "how do I zoom in?", context: screenCtx), .text)
        XCTAssertEqual(ConversationRouter.route(transcript: "copy your answer", context: screenCtx), .copyLastAnswer)
        XCTAssertEqual(ConversationRouter.route(transcript: "put that on my clipboard", context: screenCtx), .copyLastAnswer)

        // LiveCompanionPolicy should not attach screen context for deterministic desktop commands.
        XCTAssertFalse(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: .desktopCommand, watchScreenEnabled: true))
    }

    // MARK: - AppSkillRegistry

    func testBuiltInSkillsAndHostOverBundlePrecedence() {
        XCTAssertEqual(AppSkillRegistry.builtInSkills.count, 10)
        for skill in AppSkillRegistry.builtInSkills {
            XCTAssertFalse(skill.content.isEmpty, skill.id)
            XCTAssertLessThanOrEqual(skill.content.count, AppSkillRegistry.maxPromptCharacters, skill.id)
        }

        // Host beats bundleID: Gmail in Chrome -> Gmail, GitHub in Safari -> GitHub.
        let gmailOnChrome = AppSkillRegistry.resolve(bundleID: "com.google.Chrome", pageHost: "mail.google.com")
        XCTAssertEqual(gmailOnChrome?.id, "gmail")

        let githubOnSafari = AppSkillRegistry.resolve(bundleID: "com.apple.Safari", pageHost: "github.com")
        XCTAssertEqual(githubOnSafari?.id, "github")

        // Subdomain matching works and rejects partial domain suffix spoofing.
        let gistOnSafari = AppSkillRegistry.resolve(bundleID: "com.apple.Safari", pageHost: "gist.github.com")
        XCTAssertEqual(gistOnSafari?.id, "github")

        let spoofedGithubOnSafari = AppSkillRegistry.resolve(bundleID: "com.apple.Safari", pageHost: "notgithub.com")
        XCTAssertEqual(spoofedGithubOnSafari?.id, "safari")

        // Native bundleID matching when no host matches.
        XCTAssertEqual(AppSkillRegistry.resolve(bundleID: "com.apple.dt.Xcode", pageHost: nil)?.id, "xcode")
        XCTAssertEqual(AppSkillRegistry.resolve(bundleID: "com.apple.finder", pageHost: nil)?.id, "finder")
        XCTAssertEqual(AppSkillRegistry.resolve(bundleID: "com.apple.mail", pageHost: nil)?.id, "mail")
        XCTAssertEqual(AppSkillRegistry.resolve(bundleID: "com.mitchellh.ghostty", pageHost: nil)?.id, "terminal")
        XCTAssertNil(AppSkillRegistry.resolve(bundleID: "com.unknown.app", pageHost: "example.invalid"))
    }

    func testUserSkillOverridePrecedenceAndMarkdownParsing() throws {
        let customGmail = AppSkillHint(
            id: "custom-gmail",
            displayName: "My Gmail Workflow",
            matchHosts: ["mail.google.com"],
            matchBundleIDs: [],
            content: "Custom Gmail shortcuts and labels."
        )
        let customChrome = AppSkillHint(
            id: "custom-chrome",
            displayName: "My Chrome",
            matchHosts: [],
            matchBundleIDs: ["com.google.Chrome"],
            content: "Custom Chrome profile hint."
        )

        // (1) extraSkills host > (2) builtIn host > (3) extraSkills bundle > (4) builtIn bundle
        XCTAssertEqual(
            AppSkillRegistry.resolve(bundleID: "com.google.Chrome", pageHost: "mail.google.com", extraSkills: [customChrome, customGmail])?.id,
            "custom-gmail"
        )
        XCTAssertEqual(
            AppSkillRegistry.resolve(bundleID: "com.google.Chrome", pageHost: "mail.google.com", extraSkills: [customChrome])?.id,
            "gmail"
        )
        XCTAssertEqual(
            AppSkillRegistry.resolve(bundleID: "com.google.Chrome", pageHost: "example.com", extraSkills: [customChrome])?.id,
            "custom-chrome"
        )

        // Parse SKILL.md frontmatter (multi-line YAML list + inline comma list) and verify 3,500-char cap.
        let longBody = String(repeating: "A", count: 5000)
        let skillMD = """
        ---
        name: "Linear App"
        hosts:
          - linear.app
          - "*.linear.app"
        bundle_ids: com.linear, com.linear.beta
        ---

        \(longBody)
        """
        let parsed = try XCTUnwrap(AppSkillRegistry.parseSkillMarkdown(skillMD, fallbackID: "linear"))
        XCTAssertEqual(parsed.id, "linear")
        XCTAssertEqual(parsed.displayName, "Linear App")
        XCTAssertEqual(parsed.matchHosts, ["linear.app", "*.linear.app"])
        XCTAssertEqual(parsed.matchBundleIDs, ["com.linear", "com.linear.beta"])
        XCTAssertEqual(parsed.content.count, AppSkillRegistry.maxPromptCharacters)

        let block = try XCTUnwrap(AppSkillRegistry.promptBlock(bundleID: nil, pageHost: "team.linear.app", extraSkills: [parsed]))
        XCTAssertLessThanOrEqual(block.count, AppSkillRegistry.maxPromptCharacters)
        XCTAssertTrue(block.hasPrefix("App context (Linear App):\n"))

        // Empty body returns nil.
        XCTAssertNil(AppSkillRegistry.parseSkillMarkdown("---\nname: Empty\n---\n   \n", fallbackID: "empty"))

        // loadUserSkills returns [] cleanly when directory doesn't exist.
        let missingDir = FileManager.default.temporaryDirectory.appendingPathComponent("missing-skills-\(UUID().uuidString)")
        XCTAssertEqual(AppSkillRegistry.loadUserSkills(from: missingDir), [])

        // loadUserSkills discovers immediate <subdir>/SKILL.md files.
        let tempRoot = ProcessInfo.processInfo.environment["TMPDIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let tempDir = tempRoot
            .appendingPathComponent("user-skills-\(UUID().uuidString)", isDirectory: true)
        let linearDir = tempDir.appendingPathComponent("linear", isDirectory: true)
        try FileManager.default.createDirectory(at: linearDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        try Data("""
        ---
        name: Linear
        hosts: [linear.app]
        ---
        Press C to create an issue, Cmd+K for command palette.
        """.utf8).write(to: linearDir.appendingPathComponent("SKILL.md"))

        let loaded = AppSkillRegistry.loadUserSkills(from: tempDir)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].id, "linear")
        XCTAssertEqual(loaded[0].displayName, "Linear")
        XCTAssertEqual(loaded[0].matchHosts, ["linear.app"])
    }

    // MARK: - TurnExecutionPlanner & ComputerUsePrompts Wiring

    func testTurnExecutionPlannerInjectsAppSkillOnlyOnScreenAndGroundingTurns() {
        let dummyShot = Data([0xFF, 0xD8, 0xFF, 0xD9])

        // 1) .screen turn with screenshot -> injects Gmail (host beats Chrome bundle).
        let screenPlan = TurnPromptPlanner.build(TurnPromptInput(
            transcript: "what's on my screen",
            screenshotImageData: dummyShot,
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800,
            modelId: "qwen2.5-vl",
            baseTurnLabel: "Screen",
            frontBundleID: "com.google.Chrome",
            pageHost: "mail.google.com"
        ))
        let screenSystem = screenPlan.messages.first?.content ?? ""
        XCTAssertTrue(screenSystem.contains("App context (Gmail):"), screenSystem)

        // 2) .screenPoint turn -> injects Xcode skill.
        let pointPlan = TurnPromptPlanner.build(TurnPromptInput(
            transcript: "where is the run button",
            wantsPointing: true,
            screenshotImageData: dummyShot,
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800,
            modelId: "qwen2.5-vl",
            baseTurnLabel: "Point",
            frontBundleID: "com.apple.dt.Xcode"
        ))
        let pointSystem = pointPlan.messages.first?.content ?? ""
        XCTAssertTrue(pointSystem.contains("App context (Xcode):"), pointSystem)

        // 3) Text-only Maple .screenPoint (AX+OCR) -> injects Finder skill identically.
        let maplePointPlan = TurnPromptPlanner.build(TurnPromptInput(
            transcript: "where is the downloads folder",
            wantsPointing: true,
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800,
            modelId: "maple-text",
            mapleTextOnlyFallbackFromScreen: true,
            baseTurnLabel: "Point",
            textGroundingBlock: "\(TextGroundingContext.headerMarker)\n[1] button \"Downloads\" at (120, 200)",
            frontBundleID: "com.apple.finder"
        ))
        let maplePointSystem = maplePointPlan.messages.first?.content ?? ""
        XCTAssertTrue(maplePointSystem.contains("App context (Finder):"), maplePointSystem)

        // 4) inkDescribe (.naming) -> MUST NOT inject app skill, keeping inkDescribe & inkAddendum byte-for-byte untouched!
        let ink = TurnInkInput(
            markKind: .circle,
            markerColourName: "red",
            gestureSummary: "circled near top-left",
            accessibilityBlock: "",
            markedCropImageData: dummyShot
        )
        let inkDescribePlan = TurnPromptPlanner.build(TurnPromptInput(
            transcript: "what is this",
            inkPlan: InkTurnPolicy.plan(transcript: "what is this", hasUsableInk: true, wantsGrounding: false),
            usableInk: ink,
            screenshotImageData: dummyShot,
            screenshotWidthInPixels: 1280,
            screenshotHeightInPixels: 800,
            modelId: "qwen2.5-vl",
            baseTurnLabel: "Screen",
            frontBundleID: "com.apple.dt.Xcode",
            pageHost: "github.com"
        ))
        XCTAssertEqual(inkDescribePlan.messages.first?.content, LocalPrompts.inkDescribe)

        // 5) Plain .text chat turn -> MUST NOT inject app skill even if bundleID/pageHost are supplied.
        let textPlan = TurnPromptPlanner.build(TurnPromptInput(
            transcript: "what is the capital of france",
            modelId: "qwen3-8b",
            baseTurnLabel: "Chat",
            frontBundleID: "com.google.Chrome",
            pageHost: "github.com"
        ))
        let textSystem = textPlan.messages.first?.content ?? ""
        XCTAssertFalse(textSystem.contains("App context ("), textSystem)
    }

    func testComputerUsePromptsAppendsOptionalAppSkillHintWithoutChangingDefaultPrompt() {
        for mode in [DriveExecutionMode.visionAndAX, .accessibilityOnly] {
            let baseline = ComputerUsePrompts.systemPrompt(task: "open issues", mode: mode)
            let explicitNil = ComputerUsePrompts.systemPrompt(task: "open issues", mode: mode, appSkillHint: nil)
            XCTAssertEqual(baseline, explicitNil)

            let skillBlock = AppSkillRegistry.promptBlock(bundleID: "com.apple.Safari", pageHost: "github.com")!
            let withSkill = ComputerUsePrompts.systemPrompt(task: "open issues", mode: mode, appSkillHint: skillBlock)
            XCTAssertTrue(withSkill.contains("App context (GitHub):"))
            XCTAssertTrue(withSkill.hasSuffix("\n\ntask: open issues"))
            XCTAssertGreaterThan(withSkill.count, baseline.count)
        }
    }
}
