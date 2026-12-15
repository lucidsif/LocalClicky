import XCTest
@testable import LocalBrainKit

final class DriveCardsTests: XCTestCase {
    private func card(_ kind: AgentCard.Kind = .risk, action: AgentAction = .click(x: 1, y: 1, label: "Send"),
                      reason: String = "that could send or discard something.", timeout: Double = 20,
                      label: String? = "Send") -> AgentCard {
        AgentCard(kind: kind, text: "", timeoutSeconds: timeout, reason: reason, action: action, appName: "Mail",
                  targetLabel: label)
    }

    // MARK: - card words

    func testTheQuestionNamesTheTargetAndTheLabelsStartWithTheButtonWords() {
        let risk = card()
        XCTAssertEqual(DriveNarration.title(risk), "Press Send in Mail?")
        XCTAssertEqual(DriveNarration.detail(risk), "That could send or discard something.")
        XCTAssertEqual(DriveNarration.yesLabel(risk), "Yes, press Send")
        XCTAssertEqual(DriveNarration.noLabel(risk), "No, don't press it")
        let front = card(.foreground, action: .key(combo: "cmd+n"), reason: "")
        XCTAssertEqual(DriveNarration.title(front), "Bring Mail to the front?")
        XCTAssertEqual(DriveNarration.yesLabel(front), "Yes, bring Mail to the front")
        XCTAssertTrue(DriveNarration.noLabel(front).hasPrefix("No"))
        XCTAssertTrue(DriveNarration.detail(front).contains("press cmd+n"))
    }

    func testOneVoiceOverLabelHoldsActionTargetReasonAndTimeout() {
        let label = DriveNarration.voiceOverLabel(card())
        XCTAssertEqual(label, "Press Send in Mail? That could send or discard something. No answer in 20 seconds counts as no.")
        XCTAssertTrue(DriveNarration.voiceOverLabel(card(timeout: .infinity)).hasSuffix("Waiting for your answer"))
    }

    func testTheTimeoutLineShowsTheRealValue() {
        XCTAssertEqual(DriveNarration.timeoutLine(seconds: 60), "No answer in 60 seconds counts as no.")
        XCTAssertEqual(DriveNarration.timeoutLine(seconds: 200), "No answer in 200 seconds counts as no.")
        XCTAssertEqual(DriveNarration.timeoutLine(seconds: .infinity), "Waiting for your answer")
    }

    func testTheAppVoiceNeverSpeaksScreenText() {
        XCTAssertFalse(DriveNarration.appVoiceSpeaksScreenText)
        let spoken = DriveNarration.spokenQuestion(card(label: "Secret subject"), keyboardAnswers: true)
        XCTAssertEqual(spoken, "press this button? say yes, or press return.")
        XCTAssertEqual(DriveNarration.spokenQuestion(card(), keyboardAnswers: false), "press this button? say yes or no.")
        XCTAssertEqual(DriveNarration.spokenQuestion(card(.foreground), keyboardAnswers: true),
                       "bring Mail to the front? say yes, or press return.")
        let step = DriveNarration.spoken("click Secret at 5,5", kind: .step(.click(x: 5, y: 5, label: "Secret")))
        XCTAssertEqual(step, "clicking.")
        XCTAssertEqual(DriveNarration.spoken("added milk", kind: .end(.done("added milk"))), "done.")
        XCTAssertFalse(DriveNarration.spoken("x", kind: .refusal).contains("x"))
        let question = DriveNarration.spoken("which list?", kind: .end(.askedUser("which list?")))
        XCTAssertFalse(question.contains("which list"))
        XCTAssertEqual(DriveNarration.spoken("stopped.", kind: .end(.interrupted)), "stopped.")
    }

    // MARK: - announcements

    func testStepsAreMediumAndEverythingElseIsHigh() {
        XCTAssertEqual(DriveNarration.priority(of: .step(.wait(seconds: 1))), .medium)
        for kind in [AnnouncementKind.refusal, .notice, .end(.interrupted)] {
            XCTAssertEqual(DriveNarration.priority(of: kind), .high)
        }
    }

    func testSpeakEachStepOffKeepsOnlyHighPriorityLines() {
        let step = AnnouncementKind.step(.wait(seconds: 1))
        XCTAssertTrue(DriveNarration.delivers(step, speakEachStep: true))
        XCTAssertFalse(DriveNarration.delivers(step, speakEachStep: false))
        XCTAssertTrue(DriveNarration.delivers(.refusal, speakEachStep: false))
        XCTAssertTrue(DriveNarration.delivers(.end(.done("")), speakEachStep: false))
    }

    func testStepTextHasNoCoordinates() {
        XCTAssertEqual(DriveNarration.stepText(.click(x: 5, y: 6, label: "Send")), "click Send")
        XCTAssertEqual(DriveNarration.stepText(.type(text: "milk", into: "Title")), "type \"milk\" into Title")
        XCTAssertEqual(DriveNarration.stepText(.openURL("https://www.example.com/a?b=c")), "open example.com")
        XCTAssertEqual(DriveNarration.refusalReason(fromLine: "i won't do that: that would delete something."),
                       "that would delete something.")
    }

    func testVoiceOverGetsTheStepAndTheRefusalWithoutCoordinates() {
        XCTAssertEqual(DriveNarration.voiceOverLine("click Send at 5,5", kind: .step(.click(x: 5, y: 5, label: "Send"))), "click Send")
        XCTAssertEqual(DriveNarration.voiceOverLine("i won't do that: that would delete something.", kind: .refusal),
                       "Not allowed: that would delete something.")
        XCTAssertEqual(DriveNarration.voiceOverLine("stopped.", kind: .end(.interrupted)), "stopped.")
    }

    // MARK: - end cards

    func testEndCardsSayHowToAnswerAndWhyTheRunStopped() {
        let ask = DriveNarration.endCard(.askedUser("which list?"), driveKey: "shift + control + space")
        XCTAssertTrue(ask.body.contains("which list?"))
        XCTAssertTrue(ask.body.contains("hold shift + control + space and speak"))
        XCTAssertEqual(DriveNarration.endCard(.done("added milk"), driveKey: "k").body, "added milk")
        XCTAssertEqual(DriveNarration.endCard(.interrupted, driveKey: "k").title, "Stopped")
        XCTAssertEqual(DriveNarration.endCard(.capped(.time), driveKey: "k").body, "that took too long, so i stopped.")
    }

    func testTheProgressCardShowsTheStopKeyOrTheForegroundNote() {
        XCTAssertTrue(DriveNarration.stopNote(foreground: false, talkKey: "ctrl + option", driveKey: "shift + control + space")
            .contains("ctrl + option"))
        XCTAssertEqual(DriveNarration.stopNote(foreground: true, talkKey: "a", driveKey: "b"),
                       "Your mouse and other keys stop the run.")
    }

    func testStopNoteDeduplicatesIdenticalOrEmptyKeysAndPreservesDistinctKeys() {
        XCTAssertEqual(
            DriveNarration.stopNote(foreground: false, talkKey: "Control + Option", driveKey: "Control + Option"),
            "To stop, press Stop or the talk key (Control + Option)."
        )
        XCTAssertEqual(
            DriveNarration.stopNote(foreground: false, talkKey: " Control + Option ", driveKey: "control + option"),
            "To stop, press Stop or the talk key (Control + Option)."
        )
        XCTAssertEqual(
            DriveNarration.stopNote(foreground: false, talkKey: "Control + Option", driveKey: ""),
            "To stop, press Stop or the talk key (Control + Option)."
        )
        XCTAssertEqual(
            DriveNarration.stopNote(foreground: false, talkKey: "   ", driveKey: "Shift + Control + Space"),
            "To stop, press Stop or the talk key (Shift + Control + Space)."
        )
        XCTAssertEqual(
            DriveNarration.stopNote(foreground: false, talkKey: "", driveKey: "  "),
            "To stop, press Stop or the talk key."
        )
        XCTAssertEqual(
            DriveNarration.stopNote(foreground: false, talkKey: "ctrl + option", driveKey: "shift + control + space"),
            "To stop, press Stop or the talk key (ctrl + option or shift + control + space)."
        )
    }

    // MARK: - step list

    func testRowsAreAppendedWithStableIdsAndLabelsAndDoneRowsKeepTheirText() {
        var list = DriveStepList(total: 20)
        list.begin("click Send")
        XCTAssertEqual(list.label(list.rows[0]), "Step 1 of 20, doing: click Send")
        list.begin("type \"hi\"")
        list.refuse(reason: "that would delete something.")
        XCTAssertEqual(list.rows.map(\.id), [0, 1, 2])
        XCTAssertEqual(list.rows.map(\.state), [.done, .done, .notAllowed])
        XCTAssertEqual(list.label(list.rows[0]), "Step 1 of 20, done: click Send")
        XCTAssertEqual(list.label(list.rows[2]), "Step 3 of 20, not allowed: that would delete something.")
        let before = list.rows.map(\.text)
        list.begin("scroll down")
        list.skipCurrent()
        list.finish(completed: false)
        XCTAssertEqual(Array(list.rows.map(\.text).prefix(3)), before)
        XCTAssertEqual(list.rows.last?.state, .skipped)
        XCTAssertEqual(list.rows.count, 4)
    }

    func testTheLastRowIsStoppedWhenTheRunDidNotComplete() {
        var list = DriveStepList(total: 20)
        list.begin("click Send")
        list.finish(completed: false)
        XCTAssertEqual(list.rows[0].state, .stopped)
        var finished = DriveStepList(total: 20)
        finished.begin("wait 1 seconds")
        finished.finish(completed: true)
        XCTAssertEqual(finished.rows[0].state, .done)
        XCTAssertTrue(DriveStepList(total: 20).rows.isEmpty)
    }

    // MARK: - stray keys

    func testReturnAnswersOnlyAfterTheSettleTimeWithNoRepeatAndNoKeyAlreadyDown() {
        var guardrail = CardKeyGuard(becameKeyAt: 10, keysDown: [])
        XCTAssertNil(guardrail.answer(keyCode: 36, isRepeat: false, at: 10.2))
        XCTAssertNil(guardrail.answer(keyCode: 36, isRepeat: false, at: 10.399))
        XCTAssertNil(guardrail.answer(keyCode: 36, isRepeat: true, at: 11))
        XCTAssertEqual(guardrail.answer(keyCode: 36, isRepeat: false, at: 10.4), .yes)
        XCTAssertEqual(guardrail.answer(keyCode: 76, isRepeat: false, at: 11), .yes)
        XCTAssertEqual(guardrail.answer(keyCode: 53, isRepeat: false, at: 11), .no)
        XCTAssertNil(guardrail.answer(keyCode: 49, isRepeat: false, at: 11))
        XCTAssertNil(guardrail.answer(keyCode: 0, isRepeat: false, at: 11))
    }

    func testAKeyAlreadyDownIsIgnoredUntilItIsLetGo() {
        var guardrail = CardKeyGuard(becameKeyAt: 10, keysDown: [36])
        XCTAssertNil(guardrail.answer(keyCode: 36, isRepeat: false, at: 12))
        XCTAssertEqual(guardrail.answer(keyCode: 53, isRepeat: false, at: 12), .no)
        guardrail.keyUp(36)
        XCTAssertEqual(guardrail.answer(keyCode: 36, isRepeat: false, at: 12), .yes)
    }
}
