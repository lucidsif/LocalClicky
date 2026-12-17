import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

@MainActor
private final class WaitPredicateFakeWorld: AgentWorld {
    var clock = 0.0
    var replies: [String] = []
    var streamChunksPerTurn: [[String]]?
    var screenHash: UInt32? = 0x11223344
    var targetMap: [String: AgentTarget] = [
        "e1": AgentTarget(role: "AXButton", label: "Export", frame: CGRect(x: 40, y: 40, width: 100, height: 32)),
    ]
    var waitOutcomeQueue: [WaitConditionOutcome] = []
    var onWaitForCondition: ((WaitCondition, UInt32?, Double) -> WaitConditionOutcome)?
    var interruptDuringWait = false
    var isInterrupted = false

    var modelCalls: [(system: String, history: [String], observation: Observation)] = []
    var executed: [AgentAction] = []
    var waitCalls: [(condition: WaitCondition, baselineHash: UInt32?, timeoutSeconds: Double)] = []
    var records: [StepRecord] = []
    var announcements: [(line: String, kind: AnnouncementKind)] = []

    func observe() async -> Observation {
        Observation(
            jpeg: Data([0xFF, 0xD8, 0xFF]),
            pixelWidth: 1280,
            pixelHeight: 800,
            frontAppName: "Preview",
            frontBundleID: "com.apple.Preview",
            pageHost: nil,
            accessibilitySummary: "[e1] button \"Export\""
        )
    }

    func askModel(system: String, history: [String], observation: Observation) async -> String {
        modelCalls.append((system, history, observation))
        clock += 0.25
        let idx = min(modelCalls.count - 1, max(0, replies.count - 1))
        return replies.isEmpty ? "" : replies[idx]
    }

    func askModelStreaming(
        system: String,
        history: [String],
        observation: Observation,
        onAction: @escaping @MainActor (AgentAction) async -> Bool
    ) async -> String {
        guard let streamChunksPerTurn else {
            return await askModel(system: system, history: history, observation: observation)
        }
        modelCalls.append((system, history, observation))
        clock += 0.25
        let idx = min(modelCalls.count - 1, max(0, streamChunksPerTurn.count - 1))
        let chunks = streamChunksPerTurn[idx]
        var parser = StreamingActionLineParser()
        var fullReply = ""
        var stopped = false
        for chunk in chunks {
            fullReply += chunk
            let events = parser.consume(chunk)
            for event in events {
                if case .actions(let batch) = event {
                    for action in batch {
                        let cont = await onAction(action)
                        if !cont {
                            stopped = true
                            break
                        }
                    }
                }
                if stopped { break }
            }
            if stopped { break }
        }
        if !stopped {
            for event in parser.finish() {
                if case .actions(let batch) = event {
                    for action in batch {
                        let cont = await onAction(action)
                        if !cont { break }
                    }
                }
            }
        }
        return fullReply
    }

    func target(for action: AgentAction) async -> AgentTarget? {
        switch action {
        case .clickRef(let ref, _), .typeRef(let ref, _, _):
            return targetMap[ref]
        default:
            return nil
        }
    }

    var executeEffect: ActionEffect = .confirmed

    func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
        executed.append(action)
        if case .clickRef("e1", _) = action {
            // Simulate dialog opening after Export click so e2 becomes available and screen hash shifts.
            targetMap["e2"] = AgentTarget(role: "AXButton", label: "Confirm", frame: CGRect(x: 200, y: 180, width: 90, height: 32))
            screenHash = 0xAABBCCDD
        }
        return executeEffect
    }

    func readBack(_ target: AgentTarget) async -> AgentTarget? { target }
    func consent(card: AgentCard) async -> ConsentAnswer? { .yes }
    func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool { false }
    func announce(_ line: String, kind: AnnouncementKind) async {
        announcements.append((line, kind))
    }
    func interrupted() -> Bool { isInterrupted }
    func now() -> Double { clock }
    func record(_ record: StepRecord) { records.append(record) }
    func currentScreenDiffHash() async -> UInt32? { screenHash }

    func waitForCondition(
        _ condition: WaitCondition,
        baselineHash: UInt32?,
        timeoutSeconds: Double
    ) async -> WaitConditionOutcome {
        waitCalls.append((condition, baselineHash, timeoutSeconds))
        if interruptDuringWait {
            isInterrupted = true
            return WaitConditionOutcome(matched: false, elapsedMs: 120, updatedAccessibilitySummary: nil)
        }
        if let onWaitForCondition {
            return onWaitForCondition(condition, baselineHash, timeoutSeconds)
        }
        if !waitOutcomeQueue.isEmpty {
            return waitOutcomeQueue.removeFirst()
        }
        return WaitConditionOutcome(matched: true, elapsedMs: 180, updatedAccessibilitySummary: "[e2] button \"Confirm\"")
    }
}

@MainActor
final class InlineWaitPredicateTests: XCTestCase {

    // MARK: - FrameDiffHash

    func testFNV1a32ExactVectorsAndHexFormatting() {
        XCTAssertEqual(FrameDiffHash.fnv1a32(Data()), 0x811c9dc5)
        XCTAssertEqual(FrameDiffHash.fnv1a32(Data("a".utf8)), 0xe40c292c)
        XCTAssertEqual(FrameDiffHash.fnv1a32(Data("foobar".utf8)), 0xbf9cf968)

        let bytes = Array("foobar".utf8)
        let bufferHash = bytes.withUnsafeBufferPointer { FrameDiffHash.fnv1a32($0) }
        XCTAssertEqual(bufferHash, 0xbf9cf968)

        XCTAssertEqual(FrameDiffHash.hex(0x0000000f), "0000000f")
        XCTAssertEqual(FrameDiffHash.hex(0x811c9dc5), "811c9dc5")
        XCTAssertEqual(FrameDiffHash.hex(0xbf9cf968), "bf9cf968")
    }

    func testFNV1a32CGImageDetectsPixelChange() throws {
        func makeSolidImage(red: UInt8) throws -> CGImage {
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            var pixels = [UInt8](repeating: 0, count: 4 * 4 * 4)
            for idx in stride(from: 0, to: pixels.count, by: 4) {
                pixels[idx] = red
                pixels[idx + 1] = 32
                pixels[idx + 2] = 64
                pixels[idx + 3] = 255
            }
            let ctx = try XCTUnwrap(CGContext(
                data: &pixels,
                width: 4,
                height: 4,
                bitsPerComponent: 8,
                bytesPerRow: 16,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ))
            return try XCTUnwrap(ctx.makeImage())
        }

        let imgA = try makeSolidImage(red: 10)
        let imgA2 = try makeSolidImage(red: 10)
        let imgB = try makeSolidImage(red: 200)

        let hashA = try XCTUnwrap(FrameDiffHash.fnv1a32(image: imgA))
        let hashA2 = try XCTUnwrap(FrameDiffHash.fnv1a32(image: imgA2))
        let hashB = try XCTUnwrap(FrameDiffHash.fnv1a32(image: imgB))

        XCTAssertEqual(hashA, hashA2)
        XCTAssertNotEqual(hashA, hashB)
    }

    // MARK: - ActionAdapter & StreamingActionLineParser

    func testActionAdapterParsesAllCompactDSLAndJSONWaitPredicates() throws {
        // Compact DSL defaults & explicit seconds / milliseconds + clamping
        XCTAssertEqual(
            try ActionAdapter.parse("wait_ax_contains \"Saved\"").get(),
            .waitUntil(condition: .axContains("Saved"), timeoutSeconds: 8.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_ax_contains \"Save As\" 5").get(),
            .waitUntil(condition: .axContains("Save As"), timeoutSeconds: 5.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_ax_contains \"Saved\" 5000").get(),
            .waitUntil(condition: .axContains("Saved"), timeoutSeconds: 5.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_ax_absent \"Loading\"").get(),
            .waitUntil(condition: .axAbsent("Loading"), timeoutSeconds: 8.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_ax_absent \"Loading\" 6").get(),
            .waitUntil(condition: .axAbsent("Loading"), timeoutSeconds: 6.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_ax_absent \"Loading\" 200").get(),
            .waitUntil(condition: .axAbsent("Loading"), timeoutSeconds: 0.5)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_screen_changed").get(),
            .waitUntil(condition: .screenChanged, timeoutSeconds: 8.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_screen_changed 4").get(),
            .waitUntil(condition: .screenChanged, timeoutSeconds: 4.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_screen_changed 4000").get(),
            .waitUntil(condition: .screenChanged, timeoutSeconds: 4.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_screen_changed 30000").get(),
            .waitUntil(condition: .screenChanged, timeoutSeconds: 15.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse("wait_screen_changed 0.1").get(),
            .waitUntil(condition: .screenChanged, timeoutSeconds: 0.5)
        )

        // JSON forms (explicit action names)
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait_ax_contains","text":"Saved","timeout_ms":5000}"#).get(),
            .waitUntil(condition: .axContains("Saved"), timeoutSeconds: 5.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait_ax_contains","contains":"Dialog","seconds":20}"#).get(),
            .waitUntil(condition: .axContains("Dialog"), timeoutSeconds: 15.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait_ax_absent","text":"Loading","timeout_ms":2500}"#).get(),
            .waitUntil(condition: .axAbsent("Loading"), timeoutSeconds: 2.5)
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait_ax_absent","absent":"Spinner"}"#).get(),
            .waitUntil(condition: .axAbsent("Spinner"), timeoutSeconds: 8.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait_screen_changed","timeout_ms":5000}"#).get(),
            .waitUntil(condition: .screenChanged, timeoutSeconds: 5.0)
        )

        // OpenSkydive-style wait fields on "action":"wait"
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait","ax_contains":"Saved"}"#).get(),
            .waitUntil(condition: .axContains("Saved"), timeoutSeconds: 8.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait","ax_absent":"Loading","timeout_ms":3000}"#).get(),
            .waitUntil(condition: .axAbsent("Loading"), timeoutSeconds: 3.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait","screen_changed":true,"seconds":4}"#).get(),
            .waitUntil(condition: .screenChanged, timeoutSeconds: 4.0)
        )
        XCTAssertEqual(
            try ActionAdapter.parse(#"{"action":"wait","seconds":2}"#).get(),
            .wait(seconds: 2.0)
        )
    }

    func testEmptyWaitPredicateTextIsRejectedAsMalformed() {
        XCTAssertEqual(ActionAdapter.parse("wait_ax_contains \"\""), .failure(.malformed("text")))
        XCTAssertEqual(ActionAdapter.parse("wait_ax_contains \"   \""), .failure(.malformed("text")))
        XCTAssertEqual(ActionAdapter.parse("wait_ax_absent \"\""), .failure(.malformed("text")))
        XCTAssertEqual(ActionAdapter.parse(#"{"action":"wait_ax_contains","text":"  "}"#), .failure(.malformed("text")))
        XCTAssertEqual(ActionAdapter.parse(#"{"action":"wait_ax_absent","absent":""}"#), .failure(.malformed("text")))
        XCTAssertEqual(ActionAdapter.parse(#"{"action":"wait","ax_contains":"   "}"#), .failure(.malformed("text")))
        XCTAssertEqual(ActionAdapter.parse(#"{"action":"wait","ax_absent":""}"#), .failure(.malformed("text")))
    }

    func testStreamingActionLineParserEmitsWaitUntilMidStream() {
        var parser = StreamingActionLineParser()
        let e1 = parser.consume("click_ref e1 \"Export\"\n")
        XCTAssertEqual(e1, [.actions([.clickRef(ref: "e1", label: "Export")])])

        let e2Partial = parser.consume("wait_ax_contains \"Save")
        XCTAssertTrue(e2Partial.isEmpty)

        let e2Done = parser.consume(" As\" 5\n")
        XCTAssertEqual(e2Done, [.actions([.waitUntil(condition: .axContains("Save As"), timeoutSeconds: 5.0)])])

        let e3 = parser.consume("wait_screen_changed 4000\n")
        XCTAssertEqual(e3, [.actions([.waitUntil(condition: .screenChanged, timeoutSeconds: 4.0)])])

        let e4 = parser.consume("click_ref e2 \"Confirm\"")
        XCTAssertTrue(e4.isEmpty)
        let flushed = parser.finish()
        XCTAssertEqual(flushed, [.actions([.clickRef(ref: "e2", label: "Confirm")])])
        XCTAssertEqual(parser.emittedCount, 4)
    }

    // MARK: - RiskGate & Prompts

    func testRiskGateAllowsWaitUntilInStrictContextsWithoutWeakeningSendGuard() {
        let strictContext = StepContext(
            taskText: "export pdf",
            taskApp: "Notes",
            frontAppName: "Terminal",
            frontBundleID: "com.apple.terminal",
            targetRole: "AXSecureTextField",
            targetLabel: "Password",
            targetIsSecureField: true,
            pageHost: "evil.example",
            taskHost: "acme.example",
            isFirstActionInApp: true
        )

        XCTAssertEqual(
            RiskGate.judge(.waitUntil(condition: .axContains("Saved"), timeoutSeconds: 8), strictContext),
            .allow
        )
        XCTAssertEqual(
            RiskGate.judge(.waitUntil(condition: .axAbsent("Loading"), timeoutSeconds: 5), strictContext),
            .allow
        )
        XCTAssertEqual(
            RiskGate.judge(.waitUntil(condition: .screenChanged, timeoutSeconds: 4), strictContext),
            .allow
        )

        // Ensure SendGuard / RiskGate remain completely strict on subsequent actions in the batch.
        let sendCtx = StepContext(
            taskText: "fill form",
            taskApp: "Safari",
            frontAppName: "Safari",
            frontBundleID: "com.apple.Safari",
            targetRole: "AXButton",
            targetLabel: "Send",
            targetIsSecureField: false,
            pageHost: "acme.example",
            taskHost: "acme.example",
            isFirstActionInApp: false
        )
        guard case .ask = RiskGate.judge(.clickRef(ref: "e2", label: "Send"), sendCtx) else {
            return XCTFail("Expected Send button to still trigger RiskGate .ask")
        }

        let deleteCtx = StepContext(
            taskText: "clean up",
            taskApp: "Notes",
            frontAppName: "Notes",
            frontBundleID: "com.apple.Notes",
            targetRole: "AXButton",
            targetLabel: "Delete",
            targetIsSecureField: false,
            isFirstActionInApp: false
        )
        guard case .refuse = RiskGate.judge(.clickRef(ref: "e3", label: "Delete"), deleteCtx) else {
            return XCTFail("Expected Delete button to still trigger RiskGate .refuse")
        }
    }

    func testComputerUsePromptsDocumentWaitPredicatesInBothModes() {
        for mode in [DriveExecutionMode.visionAndAX, .accessibilityOnly] {
            let prompt = ComputerUsePrompts.systemPrompt(task: "export document", mode: mode)
            XCTAssertTrue(prompt.contains("wait_ax_contains \"text\""))
            XCTAssertTrue(prompt.contains("wait_ax_absent \"text\""))
            XCTAssertTrue(prompt.contains("wait_screen_changed"))
        }
    }

    // MARK: - AgentLoop Batch & Streaming Execution

    func testAgentLoopSingleTurnBatchCompletesWithMatchedWaitPredicate() async {
        let world = WaitPredicateFakeWorld()
        world.replies = [
            """
            click_ref e1 "Export"
            wait_ax_contains "Save As" 5
            click_ref e2 "Confirm"
            done "exported"
            """
        ]
        world.waitOutcomeQueue = [
            WaitConditionOutcome(matched: true, elapsedMs: 320, updatedAccessibilitySummary: "[e2] button \"Confirm\"")
        ]

        let loop = AgentLoop(world: world, caps: .drive, model: "test-model")
        let end = await loop.run(task: "export and confirm", foreground: false)

        XCTAssertEqual(end, .done("exported"))
        XCTAssertEqual(world.modelCalls.count, 1, "Matched inline wait_ax_contains must execute remaining batch in 1 LLM turn")
        XCTAssertEqual(world.executed, [
            .clickRef(ref: "e1", label: "Export"),
            .clickRef(ref: "e2", label: "Confirm"),
        ])
        XCTAssertEqual(world.waitCalls.count, 1)
        XCTAssertEqual(world.waitCalls[0].condition, .axContains("Save As"))
        XCTAssertEqual(world.waitCalls[0].timeoutSeconds, 5.0)
        XCTAssertTrue(world.records.contains { $0.step == "wait_until" && $0.outcome == "confirmed" })
    }

    func testAgentLoopBreaksBatchWhenWaitPredicateTimesOutNeverClickingSubsequentRef() async {
        let world = WaitPredicateFakeWorld()
        world.replies = [
            """
            click_ref e1 "Export"
            wait_ax_contains "Save As" 4
            click_ref e2 "Confirm"
            """,
            #"done "stopped after timeout""#,
        ]
        world.waitOutcomeQueue = [
            WaitConditionOutcome(matched: false, elapsedMs: 4000, updatedAccessibilitySummary: nil)
        ]

        let loop = AgentLoop(world: world, caps: .drive, model: "test-model")
        let end = await loop.run(task: "export and confirm", foreground: false)

        XCTAssertEqual(end, .done("stopped after timeout"))
        XCTAssertEqual(world.modelCalls.count, 2, "Timed out wait must break batch and re-observe on next turn")
        XCTAssertEqual(world.executed, [
            .clickRef(ref: "e1", label: "Export"),
        ], "click_ref e2 must NEVER run after wait_ax_contains times out")
        XCTAssertTrue(world.records.contains { $0.step == "wait_until" && $0.outcome == "timed_out" })
        XCTAssertTrue(
            world.modelCalls[1].history.contains { $0.contains("wait_ax_contains \"Save As\" -> timed out (4000ms)") },
            "Expected concise timeout entry in turn-2 history, got: \(world.modelCalls[1].history)"
        )
    }

    func testAgentLoopStreamingBatchWaitTimeoutStopsTrailingStreamActionsCleanly() async {
        let world = WaitPredicateFakeWorld()
        world.streamChunksPerTurn = [
            [
                "click_ref e1 \"Export\"\n",
                "wait_ax_contains \"Save As\" 3\n",
                "click_ref e2 \"Confirm\"\n",
                "done \"should not run\"\n",
            ],
            [
                "done \"recovered next turn\"\n",
            ],
        ]
        world.waitOutcomeQueue = [
            WaitConditionOutcome(matched: false, elapsedMs: 3000, updatedAccessibilitySummary: nil)
        ]

        let loop = AgentLoop(world: world, caps: .drive, model: "stream-model")
        let end = await loop.run(task: "export and confirm", foreground: false)

        XCTAssertEqual(end, .done("recovered next turn"))
        XCTAssertEqual(world.modelCalls.count, 2)
        XCTAssertEqual(world.executed, [.clickRef(ref: "e1", label: "Export")])
        XCTAssertFalse(
            world.modelCalls[1].history.contains { $0.contains("no valid JSON action object") },
            "Early stream stop after wait timeout must not inject spurious noAction feedback"
        )
    }

    func testAgentLoopScreenChangedPassesBaselineHashUpdatesHashAndHandlesInterrupt() async {
        let world = WaitPredicateFakeWorld()
        world.screenHash = 0x11112222
        world.replies = [
            """
            click_ref e1 "Export"
            wait_screen_changed 4
            wait_screen_changed 4
            done "screen transitioned"
            """
        ]
        world.onWaitForCondition = { _, baselineHash, _ in
            // Simulate screenHash changing again after first wait_screen_changed matches.
            if baselineHash == 0x11112222 {
                world.screenHash = 0x33334444
                return WaitConditionOutcome(matched: true, elapsedMs: 250, updatedAccessibilitySummary: nil)
            }
            return WaitConditionOutcome(matched: true, elapsedMs: 250, updatedAccessibilitySummary: nil)
        }

        let loop = AgentLoop(world: world, caps: .drive, model: "test-model")
        let end = await loop.run(task: "wait for screen change", foreground: false)

        XCTAssertEqual(end, .done("screen transitioned"))
        XCTAssertEqual(world.waitCalls.count, 2)
        XCTAssertEqual(world.waitCalls[0].condition, .screenChanged)
        XCTAssertEqual(world.waitCalls[0].baselineHash, 0x11112222, "First wait_screen_changed must receive pre-action baseline hash")
        XCTAssertEqual(world.waitCalls[1].baselineHash, 0x33334444, "Second wait_screen_changed must receive updated baseline hash")

        // Verify interrupted() during wait aborts cleanly with .interrupted
        let interruptWorld = WaitPredicateFakeWorld()
        interruptWorld.screenHash = 0xCAFEBABE
        interruptWorld.interruptDuringWait = true
        interruptWorld.replies = [
            "wait_screen_changed 10\ndone \"should not finish\""
        ]
        let interruptLoop = AgentLoop(world: interruptWorld, caps: .drive, model: "test-model")
        let interruptedEnd = await interruptLoop.run(task: "wait until stopped", foreground: false)
        XCTAssertEqual(interruptedEnd, .interrupted)
        XCTAssertEqual(interruptWorld.waitCalls.count, 1)
        XCTAssertEqual(interruptWorld.waitCalls[0].baselineHash, 0xCAFEBABE)
    }

    func testUnverifiableClickContinuesIntoInlineWaitInBothBatchAndStreaming() async {
        // 1) Non-streaming batch where click_ref returns .unverifiable (as live AXPress/postClick does)
        let batchWorld = WaitPredicateFakeWorld()
        batchWorld.executeEffect = .unverifiable
        batchWorld.replies = [
            """
            click_ref e1 "Export"
            wait_ax_contains "Save As" 5
            click_ref e2 "Confirm"
            """,
            "done \"Exported\"",
        ]
        let batchLoop = AgentLoop(world: batchWorld, caps: .drive, model: "test-model")
        let batchEnd = await batchLoop.run(task: "export file", foreground: false)
        XCTAssertEqual(batchEnd, .done("Exported"))
        XCTAssertEqual(batchWorld.waitCalls.count, 1)
        XCTAssertEqual(batchWorld.executed.count, 2)
        XCTAssertEqual(batchWorld.executed[0], .clickRef(ref: "e1", label: "Export"))
        XCTAssertEqual(batchWorld.executed[1], .clickRef(ref: "e2", label: "Confirm"))

        // 2) Streaming mode where click_ref returns .unverifiable followed by wait_ax_contains -> click_ref e2
        let streamWorld = WaitPredicateFakeWorld()
        streamWorld.executeEffect = .unverifiable
        streamWorld.streamChunksPerTurn = [[
            "click_ref e1 \"Export\"\n",
            "wait_ax_contains \"Save As\" 5\n",
            "click_ref e2 \"Confirm\"\n",
        ], [
            "done \"Streamed export complete\"\n",
        ]]
        let streamLoop = AgentLoop(world: streamWorld, caps: .drive, model: "test-model")
        let streamEnd = await streamLoop.run(task: "export file", foreground: false)
        XCTAssertEqual(streamEnd, .done("Streamed export complete"))
        XCTAssertEqual(streamWorld.waitCalls.count, 1)
        XCTAssertEqual(streamWorld.executed, [
            .clickRef(ref: "e1", label: "Export"),
            .clickRef(ref: "e2", label: "Confirm"),
        ])

        // 3) Streaming mode where .unverifiable click is followed DIRECTLY by another click MUST break batch
        let guardWorld = WaitPredicateFakeWorld()
        guardWorld.executeEffect = .unverifiable
        guardWorld.streamChunksPerTurn = [[
            "click_ref e1 \"Export\"\n",
            "click_ref e2 \"Confirm\"\n",
        ], [
            "done \"Finished safely\"\n",
        ]]
        let guardLoop = AgentLoop(world: guardWorld, caps: .drive, model: "test-model")
        let guardEnd = await guardLoop.run(task: "export file", foreground: false)
        XCTAssertEqual(guardEnd, .done("Finished safely"))
        XCTAssertEqual(guardWorld.executed, [.clickRef(ref: "e1", label: "Export")],
                       "Unverifiable click followed directly by another mutating action must still break batch")
    }

    func testRiskGateRefusesHoverOnWeChatReadOnlyGuardedApp() {
        let weChatCtx = StepContext(
            taskText: "hover over chat",
            taskApp: "WeChat",
            frontAppName: "WeChat",
            frontBundleID: "com.tencent.xinwechat",
            targetRole: "AXButton",
            targetLabel: "Chat",
            targetIsSecureField: false,
            isFirstActionInApp: false
        )
        guard case .refuse = RiskGate.judge(.hover(x: 200, y: 200, ref: nil, label: "Chat"), weChatCtx) else {
            return XCTFail("Expected RiskGate to refuse .hover on WeChat readOnlyGuarded app")
        }
    }
}
