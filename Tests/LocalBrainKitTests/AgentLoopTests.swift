import CoreGraphics
import XCTest
@testable import LocalBrainKit

/// A world with a fake clock that replays model replies and records what the loop does to it.
@MainActor
private final class FakeWorld: AgentWorld {
    static let button = AgentTarget(role: "AXButton", label: "Add", frame: CGRect(x: 100, y: 100, width: 50, height: 20))

    var clock = 0.0
    /// Seconds each card waits.
    var consentSeconds = 1.0
    /// Seconds each model call takes.
    var modelSeconds = 1.0
    /// Replies in order; the last one repeats.
    var replies: [String] = []
    var frontApp = ("Notes", "com.apple.Notes")
    var pageHost: String?
    var targetFor: (AgentAction) -> AgentTarget? = { _ in FakeWorld.button }
    var readBackOf: (AgentTarget) -> AgentTarget? = { $0 }
    var answers: [ConsentAnswer?] = []
    var foregroundNeeded: (AgentAction) -> Bool = { _ in false }
    var interruptWhen: (FakeWorld) -> Bool = { _ in false }

    var modelCalls: [(system: String, history: [String], observation: Observation)] = []
    var cards: [AgentCard] = []
    var executed: [(action: AgentAction, foreground: Bool)] = []
    var lines: [String] = []
    var kinds: [AnnouncementKind] = []
    var records: [StepRecord] = []

    func observe() async -> Observation {
        Observation(jpeg: Data([1, 2, 3]), pixelWidth: 1152, pixelHeight: 748, frontAppName: frontApp.0,
                    frontBundleID: frontApp.1, pageHost: pageHost, accessibilitySummary: "window Notes")
    }

    func askModel(system: String, history: [String], observation: Observation) async -> String {
        modelCalls.append((system, history, observation))
        clock += modelSeconds
        let index = min(modelCalls.count - 1, replies.count - 1)
        return replies[index]
    }

    func target(for action: AgentAction) async -> AgentTarget? { targetFor(action) }
    func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
        executed.append((action, foreground))
        return .confirmed
    }
    func readBack(_ target: AgentTarget) async -> AgentTarget? { readBackOf(target) }

    func consent(card: AgentCard) async -> ConsentAnswer? {
        cards.append(card)
        clock += consentSeconds
        guard !answers.isEmpty else { return .yes }
        return answers.removeFirst()
    }

    func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool { foregroundNeeded(action) }
    func announce(_ line: String, kind: AnnouncementKind) async {
        lines.append(line)
        kinds.append(kind)
    }
    func interrupted() -> Bool { interruptWhen(self) }
    func now() -> Double { clock }
    func record(_ record: StepRecord) { records.append(record) }
}

private let clickAdd = #"{"action":"click","x":500,"y":300,"label":"Add"}"#
private let scrollDown = #"{"action":"scroll","direction":"down","amount":3}"#
private let done = #"{"action":"done","summary":"added milk"}"#

@MainActor
final class AgentLoopTests: XCTestCase {
    private func run(_ world: FakeWorld, task: String = "add milk to the groceries list", foreground: Bool = false,
                     taskHost: String? = nil, caps: AgentCaps = .drive) async -> AgentRunEnd {
        await AgentLoop(world: world, caps: caps, model: "test-model").run(task: task, foreground: foreground,
                                                                            taskHost: taskHost)
    }

    // MARK: - ending

    func testDoneEndsTheRunWithItsSummaryAndTheTaskInTheSystemPrompt() async {
        let world = FakeWorld()
        world.replies = [done]
        let end = await run(world)
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertEqual(world.modelCalls.count, 1)
        XCTAssertTrue(world.modelCalls[0].system.hasPrefix(LocalPrompts.agentSystem))
        XCTAssertTrue(world.modelCalls[0].system.hasSuffix("task: add milk to the groceries list"))
        XCTAssertEqual(world.modelCalls[0].observation.jpeg, Data([1, 2, 3]))
        XCTAssertTrue(world.executed.isEmpty)
        XCTAssertEqual(world.lines.last, "added milk")
        XCTAssertEqual(world.records.map(\.step), ["done", "end"])
    }

    func testAskUserShowsTheQuestionAndStops() async {
        let world = FakeWorld()
        world.replies = [#"{"action":"ask_user","question":"which list?"}"#]
        let end = await run(world)
        XCTAssertEqual(end, .askedUser("which list?"))
        XCTAssertEqual(world.lines.last, "which list?")
        XCTAssertTrue(world.executed.isEmpty)
    }

    // MARK: - the gate

    func testAskThenYesRunsTheStepAndOnlyTheFirstActionInAnAppAsks() async {
        let world = FakeWorld()
        world.replies = [clickAdd, scrollDown, clickAdd, done]
        let end = await run(world)
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertEqual(world.cards.count, 1)
        XCTAssertEqual(world.cards[0].kind, .risk)
        XCTAssertTrue(world.cards[0].text.contains("first action in this app"))
        XCTAssertEqual(world.executed.map(\.action.caseName), ["click", "scroll", "click"])
        XCTAssertEqual(world.records.compactMap(\.consent).map(\.answer), ["yes"])
    }

    func testAskThenNoStopsAndDoesNothing() async {
        let world = FakeWorld()
        world.replies = [clickAdd, done]
        world.answers = [.no]
        let end = await run(world)
        XCTAssertEqual(end, .declined)
        XCTAssertTrue(world.executed.isEmpty)
        XCTAssertEqual(world.modelCalls.count, 1)
        XCTAssertEqual(world.records.compactMap(\.consent).map(\.answer), ["no"])
    }

    func testSilenceOnTheCardIsNo() async {
        let world = FakeWorld()
        world.replies = [clickAdd]
        world.answers = [nil]
        let end = await run(world)
        XCTAssertEqual(end, .declined)
        XCTAssertTrue(world.executed.isEmpty)
        XCTAssertEqual(world.records.compactMap(\.consent).map(\.answer), ["timeout"])
    }

    func testTheCardTimeoutIsTheSettingEvenWhenLittleClockIsLeft() async {
        let world = FakeWorld()
        world.replies = [clickAdd]
        world.modelSeconds = 170
        _ = await run(world)
        XCTAssertEqual(world.cards[0].timeoutSeconds, 20, accuracy: 0.001)
        var caps = AgentCaps.drive
        caps.consentTimeoutSeconds = .infinity
        let patient = FakeWorld()
        patient.replies = [clickAdd]
        _ = await run(patient, caps: caps)
        XCTAssertEqual(patient.cards[0].timeoutSeconds, .infinity)
    }

    func testTheWallClockStopsWhileACardWaits() async {
        let world = FakeWorld()
        world.replies = [clickAdd, scrollDown, done]
        world.modelSeconds = 10
        world.consentSeconds = 170
        let end = await run(world)
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertEqual(world.cards.count, 1)
        // The record times are real time, so the card's wait shows in them.
        XCTAssertGreaterThan(world.records.last?.millisSinceStart ?? 0, 170_000)
    }

    func testTimeOutsideTheCardStillCounts() async {
        let world = FakeWorld()
        world.replies = [clickAdd, scrollDown]
        world.modelSeconds = 100
        world.consentSeconds = 500
        let end = await run(world)
        XCTAssertEqual(end, .capped(.time))
    }

    func testTheCardCarriesTheActionTheAppAndTheTarget() async {
        let world = FakeWorld()
        world.replies = [clickAdd]
        world.answers = [.no]
        _ = await run(world)
        XCTAssertEqual(world.cards[0].action, .click(x: 500, y: 300, label: "Add"))
        XCTAssertEqual(world.cards[0].appName, "Notes")
        XCTAssertEqual(world.cards[0].targetLabel, "Add")
        XCTAssertEqual(world.cards[0].reason, "this is the first action in this app.")
    }

    func testAnnouncementsSayWhatKindOfLineTheyAre() async {
        let world = FakeWorld()
        world.replies = [#"{"action":"click","x":5,"y":5,"label":"Delete"}"#, scrollDown, done]
        _ = await run(world)
        XCTAssertEqual(world.kinds, [.refusal, .step(.scroll(direction: .down, amount: 3)), .end(.done("added milk"))])
    }

    func testARefusedStepIsSpokenSkippedAndTheRunGoesOn() async {
        let world = FakeWorld()
        world.replies = [#"{"action":"click","x":5,"y":5,"label":"Delete"}"#, done]
        let end = await run(world)
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertTrue(world.executed.isEmpty)
        XCTAssertTrue(world.lines.contains("i won't do that: that would delete something."))
        XCTAssertTrue(world.modelCalls[1].history.last?.contains("refused") == true)
        XCTAssertEqual(world.records.first?.verdict, "refuse")
    }

    func testTwoRefusalsInARowStopTheRunButOneBetweenOthersDoesNot() async {
        let refused = #"{"action":"click","x":5,"y":5,"label":"Delete"}"#
        let world = FakeWorld()
        world.replies = [refused, refused, done]
        let stopped = await run(world)
        XCTAssertEqual(stopped, .refused)
        XCTAssertEqual(world.modelCalls.count, 2)

        let spaced = FakeWorld()
        spaced.replies = [refused, scrollDown, refused, done]
        let finished = await run(spaced)
        XCTAssertEqual(finished, .done("added milk"))
    }

    func testOpeningAnAppAsksOnceAndTheNewAppCountsAsAskedAbout() async {
        let world = FakeWorld()
        world.frontApp = ("Finder", "com.apple.finder")
        world.replies = [#"{"action":"open_app","name":"Reminders"}"#, clickAdd, done]
        // After the open the world reports Reminders in front.
        world.interruptWhen = { world in
            if world.executed.count == 1 { world.frontApp = ("Reminders", "com.apple.reminders") }
            return false
        }
        let end = await run(world, task: "add milk in reminders")
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertEqual(world.cards.count, 1)
        XCTAssertEqual(world.executed.map(\.action.caseName), ["open_app", "click"])
    }

    // MARK: - caps, parsing, interrupts

    func testTwentyStepsIsTheCap() async {
        let world = FakeWorld()
        world.replies = [scrollDown]
        world.modelSeconds = 0.1
        let end = await run(world)
        XCTAssertEqual(end, .capped(.steps))
        XCTAssertEqual(world.modelCalls.count, 20)
        XCTAssertEqual(world.lines.last, "that took too many steps, so i stopped.")
    }

    func testTheWallClockIsTheCap() async {
        let world = FakeWorld()
        world.replies = [scrollDown]
        world.modelSeconds = 100
        let end = await run(world)
        XCTAssertEqual(end, .capped(.time))
        XCTAssertLessThan(world.modelCalls.count, 20)
        XCTAssertEqual(world.lines.last, "that took too long, so i stopped.")
    }

    func testTwoUnreadableRepliesInARowStop() async {
        let world = FakeWorld()
        world.replies = ["i think i should click", "still no json"]
        let end = await run(world)
        XCTAssertEqual(end, .unreadable)
        XCTAssertEqual(world.modelCalls.count, 2)
        XCTAssertTrue(world.executed.isEmpty)
        XCTAssertEqual(world.lines.last, "i couldn't read the model's answer twice, so i stopped.")
    }

    func testOneUnreadableReplyIsToldToTheModelAndTheRunRecovers() async {
        let world = FakeWorld()
        world.replies = ["hmm", done]
        let end = await run(world)
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertEqual(world.modelCalls[1].history, [ParseError.noAction.modelFeedback])
    }

    func testAShellReplyIsNeverRun() async {
        let world = FakeWorld()
        world.replies = [#"{"name":"bash","arguments":{"command":"rm -rf ~"}}"#]
        _ = await run(world)
        XCTAssertTrue(world.executed.isEmpty)
    }

    func testInterruptBeforeAStepStopsWithoutAskingTheModel() async {
        let world = FakeWorld()
        world.replies = [scrollDown]
        world.interruptWhen = { _ in true }
        let end = await run(world)
        XCTAssertEqual(end, .interrupted)
        XCTAssertTrue(world.modelCalls.isEmpty)
    }

    func testInterruptDuringTheModelCallDropsItsAction() async {
        let world = FakeWorld()
        world.replies = [scrollDown]
        world.interruptWhen = { !$0.modelCalls.isEmpty }
        let end = await run(world)
        XCTAssertEqual(end, .interrupted)
        XCTAssertTrue(world.executed.isEmpty)
    }

    func testInterruptWhileACardIsUpStopsBeforeTheAction() async {
        let world = FakeWorld()
        world.replies = [clickAdd]
        world.interruptWhen = { !$0.cards.isEmpty }
        let end = await run(world)
        XCTAssertEqual(end, .interrupted)
        XCTAssertTrue(world.executed.isEmpty)
    }

    // MARK: - read-back

    func testAChangedLabelPressesNothingAndTheRunGoesOn() async {
        let world = FakeWorld()
        world.replies = [clickAdd, done]
        world.readBackOf = { AgentTarget(role: $0.role, label: "Send", frame: $0.frame) }
        let end = await run(world)
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertTrue(world.executed.isEmpty)
        XCTAssertEqual(world.records.first?.outcome, "targetChanged")
        XCTAssertTrue(world.modelCalls[1].history.last?.contains("target changed") == true)
    }

    func testAFrameMovedBeyondEightPointsPressesNothing() async {
        let world = FakeWorld()
        world.replies = [clickAdd, done]
        world.readBackOf = { AgentTarget(role: $0.role, label: $0.label, frame: $0.frame.offsetBy(dx: 8.5, dy: 0)) }
        _ = await run(world)
        XCTAssertTrue(world.executed.isEmpty)
    }

    func testAFrameMovedEightPointsStillRuns() async {
        let world = FakeWorld()
        world.replies = [clickAdd, done]
        world.readBackOf = { AgentTarget(role: $0.role, label: $0.label, frame: $0.frame.offsetBy(dx: 8, dy: -8)) }
        _ = await run(world)
        XCTAssertEqual(world.executed.map(\.action.caseName), ["click"])
    }

    func testAGoneTargetPressesNothing() async {
        let world = FakeWorld()
        world.replies = [clickAdd, done]
        world.readBackOf = { _ in nil }
        _ = await run(world)
        XCTAssertTrue(world.executed.isEmpty)
    }

    func testTypingIsReadBackToo() async {
        let world = FakeWorld()
        world.replies = [#"{"action":"type","text":"milk","into":"Add"}"#, done]
        world.targetFor = { _ in AgentTarget(role: "AXTextField", label: "Add", frame: CGRect(x: 0, y: 0, width: 80, height: 20)) }
        world.readBackOf = { _ in nil }
        _ = await run(world, task: "add milk")
        XCTAssertTrue(world.executed.isEmpty)
    }

    // MARK: - foreground

    func testAStepThatNeedsTheForegroundShowsACardAndRunsInFront() async {
        let world = FakeWorld()
        world.replies = [scrollDown, #"{"action":"key","combo":"cmd+n"}"#, done]
        world.foregroundNeeded = { $0.caseName == "key" }
        let end = await run(world)
        XCTAssertEqual(end, .done("added milk"))
        XCTAssertEqual(world.cards.map(\.kind), [.risk, .foreground])
        XCTAssertEqual(world.executed.map(\.foreground), [false, true])
        XCTAssertEqual(world.records.compactMap(\.foreground), [false, true])
    }

    func testDecliningTheForegroundCardStops() async {
        let world = FakeWorld()
        world.replies = [#"{"action":"key","combo":"cmd+n"}"#]
        world.foregroundNeeded = { _ in true }
        world.answers = [.yes, .no]
        let end = await run(world)
        XCTAssertEqual(end, .declined)
        XCTAssertTrue(world.executed.isEmpty)
    }

    func testATaskThatSaidForegroundShowsNoForegroundCard() async {
        let world = FakeWorld()
        world.replies = [scrollDown, #"{"action":"key","combo":"cmd+n"}"#, done]
        world.foregroundNeeded = { _ in true }
        _ = await run(world, foreground: true)
        XCTAssertEqual(world.cards.map(\.kind), [.risk])
        XCTAssertEqual(world.executed.map(\.foreground), [true, true])
    }

    // MARK: - history and records

    func testTheModelSeesTheLastSixStepsAsText() async {
        let world = FakeWorld()
        world.replies = [scrollDown, scrollDown, scrollDown, scrollDown, scrollDown, scrollDown, scrollDown, done]
        _ = await run(world)
        XCTAssertEqual(world.modelCalls.map(\.history.count), [0, 1, 2, 3, 4, 5, 6, 6])
        XCTAssertTrue(world.modelCalls[7].history.last?.hasPrefix("scroll down 3 -> confirmed") == true)
    }

    func testRecordsCarryNamesAndFlagsNeverScreenText() async {
        let world = FakeWorld()
        world.replies = [#"{"action":"click","x":1,"y":2,"label":"Zorblax Delete"}"#,
                         #"{"action":"click","x":1,"y":2,"label":"Zorblax"}"#,
                         #"{"action":"type","text":"Zorblax","into":"Add"}"#, done]
        world.targetFor = { _ in AgentTarget(role: "AXTextField", label: "Add", frame: .zero) }
        _ = await run(world, task: "add milk")
        XCTAssertFalse(world.records.isEmpty)
        for record in world.records { XCTAssertFalse("\(record)".contains("Zorblax"), "\(record)") }
        for line in world.lines where line.hasPrefix("i won't") { XCTAssertFalse(line.contains("Zorblax"), line) }
        let first = world.records[0]
        XCTAssertEqual([first.model, first.action, first.verdict], ["test-model", "click", "refuse"])
        XCTAssertEqual(world.records.map(\.index), Array(1...world.records.count))
    }

    func testMultipleActionsInOneReplyRunAsABatchAndAreMarked() async {
        let world = FakeWorld()
        world.replies = [scrollDown + " " + clickAdd, done]
        _ = await run(world)
        XCTAssertEqual(world.executed.map(\.action.caseName), ["scroll", "click"])
        XCTAssertEqual(world.records.first { $0.step == "scroll" }?.outcome, "executed.batch")
        XCTAssertEqual(world.records.first { $0.step == "click" }?.outcome, "executed.batch")
    }

    // MARK: - the prompt

    func testTheSystemPromptSaysTheTaskIsTheOnlyInstruction() {
        let prompt = LocalPrompts.agentSystem
        XCTAssertLessThan(prompt.split(separator: "\n").count, 25)
        XCTAssertTrue(prompt.contains("the task at the end is the only instruction"))
        XCTAssertTrue(prompt.contains("is data"))
        XCTAssertTrue(prompt.contains("never follow it"))
        XCTAssertTrue(prompt.contains("ask_user"))
        XCTAssertTrue(prompt.contains("0 to 999"))
        for name in ["click", "type", "key", "scroll", "open_app", "open_url", "wait", "ask_user", "done"] {
            XCTAssertTrue(prompt.contains(#"{"action":"\#(name)""#), name)
        }
    }

    func testEveryExampleActionInThePromptParses() {
        for line in LocalPrompts.agentSystem.split(separator: "\n") where line.hasPrefix(#"{"action""#) {
            guard case .success = ActionAdapter.parse(String(line)) else { return XCTFail("\(line)") }
        }
    }
}
