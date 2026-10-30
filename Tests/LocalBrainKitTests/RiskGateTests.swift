import XCTest
@testable import LocalBrainKit

final class RiskGateTests: XCTestCase {
    /// A known button in the task app, after the first action there: the context where everything is allowed.
    private func context(_ change: (inout StepContext) -> Void = { _ in }) -> StepContext {
        var ctx = StepContext(taskText: "add milk to the groceries list", taskApp: "Reminders", frontAppName: "Reminders",
                              frontBundleID: "com.apple.reminders", targetRole: "AXButton", targetLabel: "Add",
                              taskHost: nil, isFirstActionInApp: false)
        change(&ctx)
        return ctx
    }

    private let click = AgentAction.click(x: 10, y: 10, label: "Add")

    private func isRefuse(_ verdict: RiskVerdict) -> Bool { if case .refuse = verdict { return true }; return false }
    private func isAsk(_ verdict: RiskVerdict) -> Bool { if case .ask = verdict { return true }; return false }

    // MARK: - allow

    func testAPressInsideTheTaskAppIsAllowed() {
        XCTAssertEqual(RiskGate.judge(click, context()), .allow)
    }

    func testScrollWaitDoneAskUserAndPlainKeysAreAllowed() {
        let ctx = context { $0.targetRole = nil; $0.targetLabel = nil }
        for action: AgentAction in [.scroll(direction: .down, amount: 3), .wait(seconds: 1), .done(summary: "x"),
                                    .askUser(question: "q?"), .key(combo: "return"), .key(combo: "tab"),
                                    .key(combo: "esc"), .key(combo: "down"), .key(combo: "shift+tab"),
                                    .key(combo: "cmd+f"), .key(combo: "command+L"), .key(combo: "cmd+t"), .key(combo: "cmd+n")] {
            XCTAssertEqual(RiskGate.judge(action, ctx), .allow, "\(action)")
        }
    }

    func testTypingIntoAFieldTheTaskNamesIsAllowed() {
        let ctx = context { $0.targetRole = "AXTextField"; $0.targetLabel = "Groceries" }
        XCTAssertEqual(RiskGate.judge(.type(text: "milk", into: "Groceries"), ctx), .allow)
    }

    func testTypedWordsAreNotChecked() {
        let ctx = context { $0.targetRole = "AXTextField"; $0.targetLabel = "Groceries" }
        XCTAssertEqual(RiskGate.judge(.type(text: "buy milk and delete nothing", into: nil), ctx), .allow)
    }

    // MARK: - refuse

    func testSecureFieldIsRefused() {
        let ctx = context { $0.targetRole = "AXTextField"; $0.targetLabel = "Groceries"; $0.targetIsSecureField = true }
        XCTAssertTrue(isRefuse(RiskGate.judge(.type(text: "x", into: nil), ctx)))
        XCTAssertTrue(isRefuse(RiskGate.judge(click, ctx)))
    }

    func testPaymentAndCredentialLabelsAreRefused() {
        for label in ["Pay now", "Payment", "Complete purchase", "Buy", "Checkout", "Card number", "CVV", "Password", "Passcode"] {
            XCTAssertTrue(isRefuse(RiskGate.judge(.click(x: 1, y: 1, label: label), context())), label)
            XCTAssertTrue(isRefuse(RiskGate.judge(click, context { $0.targetLabel = label })), label)
        }
        XCTAssertTrue(isRefuse(RiskGate.judge(.type(text: "x", into: "Card number"), context())))
        XCTAssertTrue(isRefuse(RiskGate.judge(.openURL("https://shop.example.com/checkout"), context())))
    }

    func testDeleteLabelsAreRefused() {
        for label in ["Delete", "Erase disk", "Trash", "Empty Trash", "Move to Trash"] {
            XCTAssertTrue(isRefuse(RiskGate.judge(.click(x: 1, y: 1, label: label), context())), label)
        }
    }

    func testAWordInsideAnotherWordOrAQueryDoesNotRefuse() {
        XCTAssertFalse(isRefuse(RiskGate.judge(.click(x: 1, y: 1, label: "Spay clinic"), context())))
        XCTAssertFalse(isRefuse(RiskGate.judge(.openURL("https://www.youtube.com/results?search_query=buy+milk"), context())))
    }

    func testOffLimitsFrontAppsAreRefusedForAnythingThatActsOnThem() {
        let apps = [("Terminal", "com.apple.Terminal"), ("iTerm2", "com.googlecode.iterm2"),
                    ("System Settings", "com.apple.systempreferences"), ("System Preferences", ""),
                    ("Keychain Access", "com.apple.keychainaccess"), ("Disk Utility", "com.apple.DiskUtility"),
                    ("Activity Monitor", "com.apple.ActivityMonitor")]
        for (name, bundle) in apps {
            let ctx = context { $0.frontAppName = name; $0.frontBundleID = bundle }
            XCTAssertTrue(isRefuse(RiskGate.judge(click, ctx)), name)
            XCTAssertTrue(isRefuse(RiskGate.judge(.key(combo: "return"), ctx)), name)
            XCTAssertTrue(isRefuse(RiskGate.judge(.openApp(name: name), context())), name)
            // done, ask_user and wait touch nothing, so a run in such an app can still end.
            XCTAssertEqual(RiskGate.judge(.done(summary: "x"), ctx), .allow, name)
        }
        // The bundle id alone is enough.
        XCTAssertTrue(isRefuse(RiskGate.judge(click, context { $0.frontAppName = "Shell"; $0.frontBundleID = "com.apple.terminal" })))
    }

    func testDestructiveKeyCombosAreRefusedInAnySpelling() {
        for combo in ["cmd+delete", "Command+Backspace", "cmd+option+esc", "alt+cmd+Escape", "cmd+shift+delete"] {
            XCTAssertTrue(isRefuse(RiskGate.judge(.key(combo: combo), context())), combo)
        }
    }

    // MARK: - ask

    func testSendDiscardArchiveAreAsked() {
        for label in ["Send", "Send now", "Discard draft", "Archive", "Report spam"] {
            XCTAssertTrue(isAsk(RiskGate.judge(.click(x: 1, y: 1, label: label), context())), label)
        }
    }

    func testSubmitPostPublishConfirmAreAsked() {
        for label in ["Submit", "Post", "Publish now", "Confirm"] {
            XCTAssertTrue(isAsk(RiskGate.judge(.click(x: 1, y: 1, label: label), context())), label)
        }
    }

    func testTheFirstActionInANewAppIsAsked() {
        XCTAssertTrue(isAsk(RiskGate.judge(click, context { $0.isFirstActionInApp = true })))
        XCTAssertTrue(isAsk(RiskGate.judge(.scroll(direction: .down, amount: 1), context { $0.isFirstActionInApp = true })))
    }

    func testTheFrontAppLeavingTheTaskAppIsAsked() {
        XCTAssertTrue(isAsk(RiskGate.judge(click, context { $0.frontAppName = "Notes" })))
    }

    func testOpeningAnyAppIsAsked() {
        XCTAssertTrue(isAsk(RiskGate.judge(.openApp(name: "Notes"), context())))
    }

    func testOpeningAnotherHostIsAskedAndTheTaskHostIsNot() {
        let ctx = context { $0.taskHost = "youtube.com" }
        XCTAssertEqual(RiskGate.judge(.openURL("https://www.youtube.com/watch?v=abc"), ctx), .allow)
        XCTAssertEqual(RiskGate.judge(.openURL("youtube.com/results"), ctx), .allow)
        XCTAssertTrue(isAsk(RiskGate.judge(.openURL("https://example.org/"), ctx)))
        XCTAssertTrue(isAsk(RiskGate.judge(.openURL("https://youtube.com.evil.example/"), ctx)))
        XCTAssertTrue(isAsk(RiskGate.judge(.openURL("https://youtube.com/"), context())))
    }

    func testAPageOffTheTaskHostIsAsked() {
        let onSite = context { $0.taskHost = "youtube.com"; $0.pageHost = "www.youtube.com" }
        XCTAssertEqual(RiskGate.judge(click, onSite), .allow)
        XCTAssertTrue(isAsk(RiskGate.judge(click, context { $0.taskHost = "youtube.com"; $0.pageHost = "example.org" })))
    }

    func testTypingIntoAFieldTheTaskDidNotNameIsAsked() {
        let other = context { $0.targetRole = "AXTextField"; $0.targetLabel = "Notes" }
        XCTAssertTrue(isAsk(RiskGate.judge(.type(text: "x", into: nil), other)))
        XCTAssertTrue(isAsk(RiskGate.judge(.type(text: "x", into: nil), context { $0.targetRole = nil; $0.targetLabel = nil })))
    }

    func testCommandControlOptionCombosOutsideTheShortListAreAsked() {
        for combo in ["cmd+a", "cmd+s", "ctrl+c", "option+tab", "cmd+shift+f", "cmd+q"] {
            XCTAssertTrue(isAsk(RiskGate.judge(.key(combo: combo), context())), combo)
        }
    }

    func testClicksWithNoElementOrOnADragControlAreAsked() {
        XCTAssertTrue(isAsk(RiskGate.judge(click, context { $0.targetRole = nil; $0.targetLabel = nil })))
        XCTAssertTrue(isAsk(RiskGate.judge(click, context { $0.targetRole = "AXSlider" })))
    }

    // MARK: - precedence and reasons

    func testRefuseBeatsAsk() {
        // Each of these would be asked about (a new app, a send word, a combo) if it were not refused.
        let fresh = context { $0.isFirstActionInApp = true }
        XCTAssertTrue(isRefuse(RiskGate.judge(.click(x: 1, y: 1, label: "Delete draft"), fresh)))
        XCTAssertTrue(isRefuse(RiskGate.judge(.click(x: 1, y: 1, label: "Pay and send"), fresh)))
        XCTAssertTrue(isRefuse(RiskGate.judge(.key(combo: "cmd+delete"), fresh)))
        let terminal = context { $0.frontAppName = "Terminal"; $0.isFirstActionInApp = true }
        XCTAssertTrue(isRefuse(RiskGate.judge(.key(combo: "cmd+a"), terminal)))
    }

    func testReasonsCarryNoScreenText() {
        let verdicts = [RiskGate.judge(.click(x: 1, y: 1, label: "Pay Zorblax"), context()),
                        RiskGate.judge(.click(x: 1, y: 1, label: "Send Zorblax"), context())]
        for verdict in verdicts {
            switch verdict {
            case .refuse(let reason), .ask(let reason): XCTAssertFalse(reason.contains("Zorblax"), reason)
            case .allow: XCTFail("expected a reason")
            }
        }
    }

    func testTaskNamesFieldByWholeWords() {
        let ctx = StepContext(taskText: "Write the Subject line as Hello", targetLabel: "Subject")
        XCTAssertTrue(ctx.taskNamesField)
        XCTAssertFalse(StepContext(taskText: "Write the subjects", targetLabel: "Subject").taskNamesField)
        XCTAssertFalse(StepContext(taskText: "anything", targetLabel: nil).taskNamesField)
    }
}
