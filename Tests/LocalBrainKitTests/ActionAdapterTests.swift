import XCTest
@testable import LocalBrainKit

final class ActionAdapterTests: XCTestCase {
    private func action(_ reply: String, file: StaticString = #filePath, line: UInt = #line) -> AgentAction? {
        guard case .success(let action) = ActionAdapter.parse(reply) else {
            XCTFail("no action in: \(reply)", file: file, line: line)
            return nil
        }
        return action
    }

    private func error(_ reply: String, file: StaticString = #filePath, line: UInt = #line) -> ParseError? {
        guard case .failure(let error) = ActionAdapter.parse(reply) else {
            XCTFail("expected an error for: \(reply)", file: file, line: line)
            return nil
        }
        return error
    }

    // MARK: - our JSON

    func testOurJSONForEveryAction() {
        let cases: [(String, AgentAction)] = [
            (#"{"action":"click","x":500,"y":300,"label":"Save"}"#, .click(x: 500, y: 300, label: "Save")),
            (#"{"action":"type","text":"milk","into":"New item"}"#, .type(text: "milk", into: "New item")),
            (#"{"action":"type","text":"milk"}"#, .type(text: "milk", into: nil)),
            (#"{"action":"key","combo":"Command+N"}"#, .key(combo: "cmd+n")),
            (#"{"action":"scroll","direction":"down","amount":4}"#, .scroll(direction: .down, amount: 4)),
            (#"{"action":"scroll","direction":"up"}"#, .scroll(direction: .up, amount: 3)),
            (#"{"action":"open_app","name":"Notes"}"#, .openApp(name: "Notes")),
            (#"{"action":"open_url","url":"https://example.com"}"#, .openURL("https://example.com")),
            (#"{"action":"wait","seconds":2}"#, .wait(seconds: 2)),
            (#"{"action":"ask_user","question":"which list?"}"#, .askUser(question: "which list?")),
            (#"{"action":"done","summary":"added milk"}"#, .done(summary: "added milk")),
        ]
        for (reply, expected) in cases { XCTAssertEqual(action(reply), expected, reply) }
    }

    func testClickWithoutALabelHasAnEmptyOne() {
        XCTAssertEqual(action(#"{"action":"click","x":1,"y":2}"#), .click(x: 1, y: 2, label: ""))
    }

    func testJSONInAFenceAndInToolCallTags() {
        XCTAssertEqual(action("sure\n```json\n{\"action\":\"key\",\"combo\":\"cmd+f\"}\n```\n"), .key(combo: "cmd+f"))
        XCTAssertEqual(action(#"<tool_call>{"action":"scroll","direction":"left","amount":1}</tool_call>"#),
                       .scroll(direction: .left, amount: 1))
    }

    func testBracesInsideAStringDoNotEndTheObject() {
        XCTAssertEqual(action(#"{"action":"type","text":"a } b { \" c"}"#), .type(text: "a } b { \" c", into: nil))
    }

    func testAThinkBlockIsDroppedEvenWithJSONInIt() {
        let reply = #"<think>maybe {"action":"click","x":1,"y":1}</think>{"action":"done","summary":"ok"}"#
        XCTAssertEqual(action(reply), .done(summary: "ok"))
        XCTAssertEqual(action("thinking...\n</think>\n" + #"{"action":"wait","seconds":1}"#), .wait(seconds: 1))
    }

    func testAnUnfinishedThinkBlockHasNoAction() {
        XCTAssertEqual(error(#"<think>{"action":"click","x":1,"y":1}"#), .noAction)
    }

    // MARK: - the Qwen / Mage computer_use shape

    func testQwenComputerUse() {
        let cases: [(String, AgentAction)] = [
            (#"{"name":"computer_use","arguments":{"action":"left_click","coordinate":[120,640]}}"#,
             .click(x: 120, y: 640, label: "")),
            (#"{"name":"computer_use","arguments":{"action":"type","text":"hello"}}"#, .type(text: "hello", into: nil)),
            (#"{"name":"computer_use","arguments":{"action":"key","keys":["ctrl","L"]}}"#, .key(combo: "ctrl+l")),
            (#"{"name":"computer_use","arguments":{"action":"scroll","pixels":-300}}"#, .scroll(direction: .down, amount: 3)),
            (#"{"name":"computer_use","arguments":{"action":"scroll","pixels":50}}"#, .scroll(direction: .up, amount: 1)),
            (#"{"name":"computer_use","arguments":{"action":"wait","time":2}}"#, .wait(seconds: 2)),
            (#"{"name":"computer_use","arguments":{"action":"terminate","status":"success"}}"#, .done(summary: "success")),
            (#"{"name":"computer_use","arguments":{"action":"answer","text":"42"}}"#, .done(summary: "42")),
            (#"{"name":"computer_use","arguments":"{\"action\":\"left_click\",\"coordinate\":[5,6]}"}"#,
             .click(x: 5, y: 6, label: "")),
        ]
        for (reply, expected) in cases { XCTAssertEqual(action(reply), expected, reply) }
    }

    func testQwenToolCallInTags() {
        let reply = "<tool_call>\n{\"name\": \"computer_use\", \"arguments\": {\"action\": \"left_click\", \"coordinate\": [10, 20]}}\n</tool_call>"
        XCTAssertEqual(action(reply), .click(x: 10, y: 20, label: ""))
    }

    func testQwenActionsWeDoNotMapAreErrors() {
        for name in ["left_click_drag", "mouse_move", "triple_click"] {
            XCTAssertEqual(error(#"{"name":"computer_use","arguments":{"action":"\#(name)","coordinate":[1,2]}}"#),
                           .unknownAction(name))
        }
        XCTAssertEqual(error(#"{"name":"web_search","arguments":{"query":"x"}}"#), .unknownAction("web_search"))
    }

    // MARK: - refused channels

    func testShellChannelsAreRefusedNeverActions() {
        let replies = [
            #"{"name":"bash","arguments":{"command":"rm -rf ~"}}"#,
            #"{"name":"computer_use","arguments":{"action":"shell","command":"ls"}}"#,
            #"{"action":"terminal","text":"ls"}"#,
            #"{"action":"applescript","script":"tell application \"Finder\" to quit"}"#,
            #"{"name":"osascript","arguments":{"script":"beep"}}"#,
            #"{"name":"run_shell_command","arguments":{}}"#,
        ]
        for reply in replies {
            guard case .refusedChannel = error(reply) else { return XCTFail("not refused: \(reply)") }
        }
    }

    func testARefusedChannelAnywhereFailsTheWholeReply() {
        let reply = #"{"action":"click","x":1,"y":1} {"name":"bash","arguments":{"command":"ls"}}"#
        guard case .refusedChannel = error(reply) else { return XCTFail() }
    }

    func testAnAppNamedTerminalIsStillAnOpenAppForTheRiskGate() {
        XCTAssertEqual(action(#"{"action":"open_app","name":"Terminal"}"#), .openApp(name: "Terminal"))
    }

    // MARK: - several actions, bad input

    func testTheFirstActionIsTakenAndTheCountReported() {
        let reply = #"{"action":"click","x":1,"y":2,"label":"a"} then {"action":"done","summary":"x"} [{"action":"wait","seconds":1}]"#
        guard case .success(let parsed) = ActionAdapter.parseReply(reply) else { return XCTFail() }
        XCTAssertEqual(parsed.action, .click(x: 1, y: 2, label: "a"))
        XCTAssertEqual(parsed.actionCount, 3)
    }

    func testCoordinatesOutsideTheRangeAreErrorsNotClamped() {
        for reply in [#"{"action":"click","x":1001,"y":5}"#, #"{"action":"click","x":5,"y":-1}"#,
                      #"{"name":"computer_use","arguments":{"action":"left_click","coordinate":[1152,10]}}"#,
                      #"{"action":"click","x":1e30,"y":5}"#] {
            XCTAssertEqual(error(reply), .coordinateOutOfRange, reply)
        }
        XCTAssertEqual(action(#"{"action":"click","x":1000,"y":0}"#), .click(x: 1000, y: 0, label: ""))
        XCTAssertEqual(action(#"{"action":"click","x":999,"y":0}"#), .click(x: 999, y: 0, label: ""))
    }

    func testMissingOrBadFieldsAreMalformed() {
        XCTAssertEqual(error(#"{"action":"click","x":5}"#), .malformed("y"))
        XCTAssertEqual(error(#"{"action":"type"}"#), .malformed("text"))
        XCTAssertEqual(error(#"{"action":"key","combo":"cmd+"}"#), .malformed("combo"))
        XCTAssertEqual(error(#"{"action":"scroll","direction":"sideways"}"#), .malformed("direction"))
        XCTAssertEqual(error(#"{"action":"wait","seconds":600}"#), .malformed("seconds"))
        XCTAssertEqual(error(#"{"action":"delete_everything"}"#), .unknownAction("delete_everything"))
    }

    func testRepliesWithNoActionObject() {
        for reply in ["", "i will click the button", #"{"x":1}"#, "{ not json", "[1,2]"] {
            XCTAssertEqual(error(reply), .noAction, reply)
        }
    }

    // MARK: - key combos

    func testKeyCombosAreCanonical() {
        XCTAssertEqual(KeyCombo("Command+Shift+Backspace").canonical, "cmd+shift+delete")
        XCTAssertEqual(KeyCombo("shift + cmd + Escape").canonical, "cmd+shift+esc")
        XCTAssertEqual(KeyCombo("alt+Enter").canonical, "option+return")
        XCTAssertEqual(KeyCombo("tab").modifiers, [])
    }

    func testCaseNamesAreStableAndCarryNoArguments() {
        XCTAssertEqual(AgentAction.openApp(name: "Notes").caseName, "open_app")
        XCTAssertEqual(AgentAction.click(x: 1, y: 2, label: "secret").caseName, "click")
        XCTAssertEqual(AgentAction.done(summary: "x").caseName, "done")
    }

    func testActionsRoundTripThroughCodable() throws {
        let original = AgentAction.type(text: "hi", into: "Body")
        let data = try JSONEncoder().encode(original)
        XCTAssertEqual(try JSONDecoder().decode(AgentAction.self, from: data), original)
    }
}
