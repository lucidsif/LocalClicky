//
//  CUABench.swift
//  localbrain-harness
//
//  Deterministic, 100% offline Computer-Use & Grounding benchmark (`--cua-bench`).
//  Measures 5 quantitative suites directly against current LocalBrainKit APIs with
//  zero network calls and zero Studio Broker / Pi / Maple invocations so BEFORE vs
//  AFTER baselines are exact and reproducible.
//

import CoreGraphics
import Foundation
import LocalBrainKit

enum CUABench {

    // MARK: - Internal Models

    private struct CheckResult {
        let id: String
        let name: String
        let passed: Bool
        let detail: String
    }

    /// Deterministic offline `AgentWorld` double for measuring `AgentLoop` round-trips,
    /// mid-batch `SendGuard` halts, parse-error feedback, and history retention depth.
    @MainActor
    private final class FakeAgentWorld: AgentWorld {
        var clock = 0.0
        let modelSeconds = 0.25
        let consentSeconds = 0.5

        let replyProvider: (_ turn: Int, _ history: [String], _ executedCount: Int) -> String
        let observationProvider: (_ turn: Int, _ executedCount: Int) -> Observation
        let targetsByLabel: [String: AgentTarget]
        let targetsByRef: [String: AgentTarget]
        let consentPolicy: (AgentCard) -> ConsentAnswer?

        var modelCallCount = 0
        var seenHistories: [[String]] = []
        var cards: [AgentCard] = []
        var executed: [(action: AgentAction, foreground: Bool)] = []
        var announcements: [(line: String, kind: AnnouncementKind)] = []
        var records: [StepRecord] = []

        init(
            targetsByLabel: [String: AgentTarget] = [:],
            targetsByRef: [String: AgentTarget] = [:],
            consentPolicy: @escaping (AgentCard) -> ConsentAnswer? = { _ in .yes },
            observationProvider: @escaping (_ turn: Int, _ executedCount: Int) -> Observation,
            replyProvider: @escaping (_ turn: Int, _ history: [String], _ executedCount: Int) -> String
        ) {
            self.targetsByLabel = targetsByLabel
            self.targetsByRef = targetsByRef
            self.consentPolicy = consentPolicy
            self.observationProvider = observationProvider
            self.replyProvider = replyProvider
        }

        func observe() async -> Observation {
            observationProvider(modelCallCount, executed.count)
        }

        func askModel(system: String, history: [String], observation: Observation) async -> String {
            clock += modelSeconds
            let turn = modelCallCount
            modelCallCount += 1
            seenHistories.append(history)
            return replyProvider(turn, history, executed.count)
        }

        func target(for action: AgentAction) async -> AgentTarget? {
            switch action {
            case .click(_, _, let label), .doubleClick(_, _, let label), .rightClick(_, _, let label):
                return targetsByLabel[label]
            case .clickRef(let ref, let label):
                return targetsByRef[ref] ?? targetsByLabel[label]
            case .type(_, let into):
                return into.flatMap { targetsByLabel[$0] }
            case .typeRef(let ref, _, let into):
                return targetsByRef[ref] ?? into.flatMap { targetsByLabel[$0] }
            case .scrollAt(_, _, let ref, _, _), .hover(_, _, let ref, _):
                return ref.flatMap { targetsByRef[$0] }
            default:
                return nil
            }
        }

        func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
            executed.append((action, foreground))
            return .confirmed
        }

        func readBack(_ target: AgentTarget) async -> AgentTarget? {
            target
        }

        func consent(card: AgentCard) async -> ConsentAnswer? {
            cards.append(card)
            clock += consentSeconds
            return consentPolicy(card)
        }

        func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool {
            false
        }

        func announce(_ line: String, kind: AnnouncementKind) async {
            announcements.append((line, kind))
        }

        func interrupted() -> Bool {
            false
        }

        func now() -> Double {
            clock
        }

        func record(_ record: StepRecord) {
            records.append(record)
        }
    }

    // MARK: - Suite Entry Point

    @MainActor
    static func run() async {
        print("=== LocalClicky Offline CUA & Grounding Benchmark (--cua-bench) ===")
        print("Mode: 100% offline deterministic measurement (0 network calls, 0 model calls)\n")

        // ---------------------------------------------------------------------
        // Suite 1 — Holo-3.1-35B-A3B & Modern Grounding Compatibility (8 checks)
        // ---------------------------------------------------------------------
        let suite1 = runSuite1HoloGrounding()
        printSuite(title: "Suite 1 — Holo-3.1-35B-A3B & Modern Grounding Compatibility", checks: suite1.checks)

        // ---------------------------------------------------------------------
        // Suite 2 — Multi-Step Drive LLM Round-Trips (Single vs. Batched)
        // ---------------------------------------------------------------------
        let suite2 = await runSuite2DriveBatching()
        printSuite(title: "Suite 2 — Multi-Step Drive LLM Round-Trips & SendGuard", checks: suite2.checks)

        // ---------------------------------------------------------------------
        // Suite 3 — Drive Loop Resilience & Parse Self-Correction
        // ---------------------------------------------------------------------
        let suite3 = await runSuite3Resilience()
        printSuite(title: "Suite 3 — Drive Loop Resilience & Parse Self-Correction", checks: suite3.checks)

        // ---------------------------------------------------------------------
        // Suite 4 — Zero-LLM Desktop Command Fast-Path Coverage
        // ---------------------------------------------------------------------
        let suite4 = runSuite4DesktopFastPath()
        printSuite(title: "Suite 4 — Zero-LLM Desktop Command Fast-Path Coverage", checks: suite4.checks)

        // ---------------------------------------------------------------------
        // Suite 5 — App/Site SKILL.md Spatial Hints & Rich Action Space
        // ---------------------------------------------------------------------
        let suite5 = runSuite5RichActionSpace()
        printSuite(title: "Suite 5 — App/Site SKILL.md & Rich Action Space", checks: suite5.checks)

        // ---------------------------------------------------------------------
        // Markdown-Friendly Summary Table
        // ---------------------------------------------------------------------
        let pxErrorDisplay = String(format: "%.1f px", suite1.retinaPxError)
        let rows: [(suite: String, metric: String, value: String, status: String)] = [
            ("Suite 1", "Holo & modern grounding checks", "\(suite1.passed)/\(suite1.total)", suite1.passed == suite1.total ? "PASS" : "BASELINE"),
            ("Suite 1", "Holo Retina 2880x1800 px_error", pxErrorDisplay, suite1.retinaPxError <= 2.0 ? "PASS" : "BASELINE"),
            ("Suite 2", "batch_reply_actions_parsed (4-action payload)", "\(suite2.batchReplyActionsParsed)/4", suite2.batchReplyActionsParsed == 4 ? "PASS" : "BASELINE"),
            ("Suite 2", "llm_round_trips_for_5_step_task", "\(suite2.llmRoundTrips)", suite2.llmRoundTrips <= 2 ? "PASS" : "BASELINE"),
            ("Suite 2", "sendguard_mid_batch_halt", suite2.sendGuardHalted ? "true" : "false", suite2.sendGuardHalted ? "PASS" : "FAIL"),
            ("Suite 3", "parse_error_feedback_specific", suite3.parseErrorFeedbackSpecific ? "1/1" : "0/1", suite3.parseErrorFeedbackSpecific ? "PASS" : "BASELINE"),
            ("Suite 3", "history_steps_depth", "\(suite3.historyStepsDepth)", suite3.historyStepsDepth >= 6 ? "PASS" : "BASELINE"),
            ("Suite 3", "ax_raw_signature_false_diffs (4 pairs)", "\(suite3.rawSignatureFalseDiffs)/4", suite3.rawSignatureFalseDiffs == 0 ? "PASS" : "BASELINE"),
            ("Suite 3", "ax_diff_summary_false_diffs (4 pairs)", "\(suite3.diffSummaryFalseDiffs)/4", suite3.diffSummaryFalseDiffs == 0 ? "PASS" : "BASELINE"),
            ("Suite 4", "zero_llm_desktop_commands", "\(suite4.zeroLLMCount)/\(suite4.total)", suite4.zeroLLMCount == suite4.total ? "PASS" : "BASELINE"),
            ("Suite 5", "rich_action_space_checks", "\(suite5.passed)/\(suite5.total)", suite5.passed == suite5.total ? "PASS" : "BASELINE"),
        ]

        print("### CUA Benchmark Summary\n")
        printMarkdownTable(rows: rows)

        // ---------------------------------------------------------------------
        // Machine-Readable JSON Line
        // ---------------------------------------------------------------------
        let roundedPxError = (suite1.retinaPxError * 10.0).rounded() / 10.0
        let summaryJSON: [String: Any] = [
            "suite1_holo_passed": suite1.passed,
            "suite1_holo_total": suite1.total,
            "suite1_retina_px_error": roundedPxError,
            "suite2_batch_reply_actions_parsed": suite2.batchReplyActionsParsed,
            "suite2_llm_round_trips_for_5_step_task": suite2.llmRoundTrips,
            "suite2_sendguard_mid_batch_halt": suite2.sendGuardHalted,
            "suite3_parse_error_feedback_specific": suite3.parseErrorFeedbackSpecific ? 1 : 0,
            "suite3_history_steps_depth": suite3.historyStepsDepth,
            "suite3_ax_raw_signature_false_diffs": suite3.rawSignatureFalseDiffs,
            "suite3_ax_diff_summary_false_diffs": suite3.diffSummaryFalseDiffs,
            "suite3_ax_snapshot_pairs_total": suite3.snapshotPairsTotal,
            "suite3_prompt_chars_vision_ax": suite3.promptCharsVisionAX,
            "suite3_prompt_chars_ax_only": suite3.promptCharsAXOnly,
            "suite4_zero_llm_commands": suite4.zeroLLMCount,
            "suite4_total_commands": suite4.total,
            "suite5_rich_actions_passed": suite5.passed,
            "suite5_rich_actions_total": suite5.total,
        ]

        if let data = try? JSONSerialization.data(withJSONObject: summaryJSON, options: [.sortedKeys]),
           let jsonString = String(data: data, encoding: .utf8) {
            print("\nCUA_BENCH_JSON: \(jsonString)")
        }
    }

    // MARK: - Suite 1: Holo-3.1-35B-A3B & Modern Grounding Compatibility

    private struct Suite1Result {
        let checks: [CheckResult]
        let passed: Int
        let total: Int
        let retinaPxError: Double
    }

    private static func runSuite1HoloGrounding() -> Suite1Result {
        let holoModel = "Holo-3.1-35B-A3B-MLX-4bit"
        var checks: [CheckResult] = []

        // 1. Vision model detection
        let isVision = LocalModels.looksLikeVisionModelId(holoModel)
        checks.append(CheckResult(
            id: "s1_vision_detect",
            name: "LocalModels.looksLikeVisionModelId(\"\(holoModel)\")",
            passed: isVision,
            detail: "returned \(isVision)"
        ))

        // 2. Normalized 0...1000 coordinate detection
        let isNorm1000 = LocalModels.usesNormalized1000PointingCoordinates(holoModel)
        checks.append(CheckResult(
            id: "s1_norm1000_detect",
            name: "LocalModels.usesNormalized1000PointingCoordinates(\"\(holoModel)\")",
            passed: isNorm1000,
            detail: "returned \(isNorm1000)"
        ))

        // 3. Retina 2880x1800 coordinate accuracy when Holo emits (750, 600) -> true target (2160, 1080)
        let rawTag = PointingTagParser.parse(from: "Click here. [POINT:750,600:Target]")
        let rescaled = PointingTagParser.rescaledIfNeeded(
            rawTag,
            modelId: holoModel,
            imageWidth: 2880,
            imageHeight: 1800
        )
        let expected = CGPoint(x: 2160, y: 1080)
        let actual = rescaled.centerInImagePixels ?? .zero
        let pxError = hypot(Double(actual.x - expected.x), Double(actual.y - expected.y))
        let retinaAccurate = rescaled.centerInImagePixels != nil && pxError <= 2.0
        checks.append(CheckResult(
            id: "s1_retina_accuracy",
            name: "Retina 2880x1800 rescaledIfNeeded for Holo (750,600) -> (2160,1080)",
            passed: retinaAccurate,
            detail: String(
                format: "got (%.0f, %.0f), expected (2160, 1080), px_error=%.1f",
                Double(actual.x), Double(actual.y), pxError
            )
        ))

        // 4. Coordinate upper-bound 1000 acceptance
        let coord1000Res = ActionAdapter.parse(#"{"action":"click","x":1000,"y":500,"label":"edge"}"#)
        let coord1000OK: Bool = {
            if case .success(.click(let x, let y, _)) = coord1000Res {
                return (999...1000).contains(x) && y == 500
            }
            return false
        }()
        checks.append(CheckResult(
            id: "s1_coord_1000",
            name: "ActionAdapter.parse on coordinate x=1000",
            passed: coord1000OK,
            detail: describeParseResult(coord1000Res)
        ))

        // 5. Holo / Qwen3.5 XML tool call format
        let xmlPayload = "<tool_call><function=click><parameter=x>512</parameter><parameter=y>340</parameter></function></tool_call>"
        let xmlRes = ActionAdapter.parse(xmlPayload)
        let xmlOK: Bool = {
            if case .success(.click(let x, let y, _)) = xmlRes {
                return x == 512 && y == 340
            }
            return false
        }()
        checks.append(CheckResult(
            id: "s1_xml_tool_call",
            name: "ActionAdapter.parse on Holo/Qwen3.5 XML <tool_call>",
            passed: xmlOK,
            detail: describeParseResult(xmlRes)
        ))

        // 6. Direct tool name {"name":"click","arguments":{...}}
        let directToolPayload = #"{"name":"click","arguments":{"x":512,"y":340,"label":"Save"}}"#
        let directToolRes = ActionAdapter.parse(directToolPayload)
        let directToolOK: Bool = {
            if case .success(.click(let x, let y, let label)) = directToolRes {
                return x == 512 && y == 340 && label == "Save"
            }
            return false
        }()
        checks.append(CheckResult(
            id: "s1_direct_tool_name",
            name: "ActionAdapter.parse on direct tool {\"name\":\"click\",\"arguments\":...}",
            passed: directToolOK,
            detail: describeParseResult(directToolRes)
        ))

        // 7. 4-element bounding box coordinate [x1,y1,x2,y2] -> center
        let bboxPayload = #"{"action":"click","coordinate":[400,200,600,400],"label":"Box"}"#
        let bboxRes = ActionAdapter.parse(bboxPayload)
        let bboxOK: Bool = {
            if case .success(.click(let x, let y, _)) = bboxRes {
                return x == 500 && y == 300
            }
            return false
        }()
        checks.append(CheckResult(
            id: "s1_bbox_4elem",
            name: "ActionAdapter.parse on 4-element bbox [400,200,600,400]",
            passed: bboxOK,
            detail: describeParseResult(bboxRes)
        ))

        // 8. Holo native JSON {"x":512,"y":340} in PointingTagParser
        let holoJsonTag = PointingTagParser.parse(from: #"{"x":512,"y":340}"#)
        let holoJsonOK = holoJsonTag.centerInImagePixels == CGPoint(x: 512, y: 340)
        let holoJsonDetail = holoJsonTag.centerInImagePixels.map {
            String(format: "point=(%.0f, %.0f)", Double($0.x), Double($0.y))
        } ?? "center=nil"
        checks.append(CheckResult(
            id: "s1_holo_native_json",
            name: "PointingTagParser.parse on Holo native JSON {\"x\":512,\"y\":340}",
            passed: holoJsonOK,
            detail: holoJsonDetail
        ))

        let passed = checks.filter(\.passed).count
        return Suite1Result(checks: checks, passed: passed, total: checks.count, retinaPxError: pxError)
    }

    // MARK: - Suite 2: Multi-Step Drive LLM Round-Trips & Mid-Batch SendGuard

    private struct Suite2Result {
        let checks: [CheckResult]
        let batchReplyActionsParsed: Int
        let llmRoundTrips: Int
        let sendGuardHalted: Bool
    }

    @MainActor
    private static func runSuite2DriveBatching() async -> Suite2Result {
        var checks: [CheckResult] = []

        let batch4Payload = """
        {"actions":[{"action":"open_url","url":"https://mail.google.com"},{"action":"click_ref","ref":"e1","label":"Compose"},{"action":"type_ref","ref":"e2","text":"alex@example.com","into":"To"},{"action":"click_ref","ref":"e3","label":"Subject"}]}
        """

        // 1. Measure how many actions ActionAdapter extracts from a 4-action {"actions":[...]} payload.
        let batchReplyActionsParsed: Int = {
            switch ActionAdapter.parseReply(batch4Payload) {
            case .success(let parsed):
                return parsed.actionCount
            case .failure:
                return 0
            }
        }()
        let batchSupported = batchReplyActionsParsed >= 4
        checks.append(CheckResult(
            id: "s2_batch_parse",
            name: "batch_reply_actions_parsed on 4-action {\"actions\":[...]}",
            passed: batchSupported,
            detail: "parsed=\(batchReplyActionsParsed) (expected 4 with batching)"
        ))

        // 2. Measure actual askModel round-trips on a 5-action workflow inside AgentLoop:
        //    open_url -> click_ref(e1) -> type_ref(e2) -> click_ref(e3) -> done
        let workflowTask = "open mail.google.com, compose an email to alex@example.com in the To field, and focus Subject"
        let workflowTargets: [String: AgentTarget] = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 120, width: 110, height: 36)),
            "e2": AgentTarget(role: "AXTextField", label: "To", frame: CGRect(x: 520, y: 310, width: 280, height: 28)),
            "e3": AgentTarget(role: "AXTextField", label: "Subject", frame: CGRect(x: 520, y: 350, width: 280, height: 28)),
        ]
        let singleStepReplies = [
            #"{"action":"open_url","url":"https://mail.google.com"}"#,
            #"{"action":"click_ref","ref":"e1","label":"Compose"}"#,
            #"{"action":"type_ref","ref":"e2","text":"alex@example.com","into":"To"}"#,
            #"{"action":"click_ref","ref":"e3","label":"Subject"}"#,
            #"{"action":"done","summary":"draft ready"}"#,
        ]
        let postNavBatch3Payload = """
        {"actions":[{"action":"click_ref","ref":"e1","label":"Compose"},{"action":"type_ref","ref":"e2","text":"alex@example.com","into":"To"},{"action":"click_ref","ref":"e3","label":"Subject"}]}
        """

        let workflowWorld = FakeAgentWorld(
            targetsByRef: workflowTargets,
            consentPolicy: { _ in .yes },
            observationProvider: { _, executedCount in
                if executedCount == 0 {
                    return Observation(
                        jpeg: Data(),
                        pixelWidth: 0,
                        pixelHeight: 0,
                        frontAppName: "Finder",
                        frontBundleID: "com.apple.finder",
                        pageHost: nil,
                        accessibilitySummary: ""
                    )
                }
                return Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Google Chrome",
                    frontBundleID: "com.google.Chrome",
                    pageHost: "mail.google.com",
                    accessibilitySummary: """
                    [e1] button "Compose"
                    [e2] text field "To"
                    [e3] text field "Subject"
                    """
                )
            },
            replyProvider: { turn, _, executedCount in
                if batchSupported {
                    if executedCount == 0 {
                        return batch4Payload
                    }
                    if executedCount == 1 && turn == 1 {
                        return postNavBatch3Payload
                    }
                    if executedCount >= 4 {
                        return singleStepReplies[4]
                    }
                    return singleStepReplies[min(executedCount, singleStepReplies.count - 1)]
                }
                return singleStepReplies[min(executedCount, singleStepReplies.count - 1)]
            }
        )

        let workflowLoop = AgentLoop(world: workflowWorld, caps: .drive, model: "cua-bench-model")
        let workflowEnd = await workflowLoop.run(
            task: workflowTask,
            foreground: false,
            taskHost: DriveTask.host(in: workflowTask),
            systemPrompt: ComputerUsePrompts.systemPrompt(task: workflowTask, mode: .accessibilityOnly)
        )
        let llmRoundTrips = workflowWorld.modelCallCount
        let workflowFinished = (workflowEnd == .done("draft ready") && workflowWorld.executed.count == 4)
        checks.append(CheckResult(
            id: "s2_round_trips",
            name: "llm_round_trips_for_5_step_task",
            passed: workflowFinished && llmRoundTrips <= 2,
            detail: "round_trips=\(llmRoundTrips), executed=\(workflowWorld.executed.count), end=\(workflowEnd)"
        ))

        // 3. Verify SendGuard catches "Send" inside a batch (or single-step before batching lands)
        //    and halts before any trailing action executes.
        let sendTargets: [String: AgentTarget] = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 120, width: 110, height: 36)),
            "e5": AgentTarget(role: "AXButton", label: "Send", frame: CGRect(x: 520, y: 640, width: 84, height: 34)),
            "e3": AgentTarget(role: "AXTextField", label: "Subject", frame: CGRect(x: 520, y: 350, width: 280, height: 28)),
        ]
        let batchSendPayload = """
        {"actions":[{"action":"click_ref","ref":"e1","label":"Compose"},{"action":"click_ref","ref":"e5","label":"Send"},{"action":"click_ref","ref":"e3","label":"Subject"}]}
        """
        let singleSendReplies = [
            #"{"action":"click_ref","ref":"e1","label":"Compose"}"#,
            #"{"action":"click_ref","ref":"e5","label":"Send"}"#,
            #"{"action":"click_ref","ref":"e3","label":"Subject"}"#,
            #"{"action":"done","summary":"unexpected"}"#,
        ]

        let sendWorld = FakeAgentWorld(
            targetsByRef: sendTargets,
            consentPolicy: { card in
                if card.reason.lowercased().contains("send") {
                    return .no
                }
                return .yes
            },
            observationProvider: { _, _ in
                Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Google Chrome",
                    frontBundleID: "com.google.Chrome",
                    pageHost: "mail.google.com",
                    accessibilitySummary: """
                    [e1] button "Compose"
                    [e5] button "Send"
                    [e3] text field "Subject"
                    """
                )
            },
            replyProvider: { _, _, executedCount in
                if batchSupported && executedCount == 0 {
                    return batchSendPayload
                }
                return singleSendReplies[min(executedCount, singleSendReplies.count - 1)]
            }
        )

        let sendTask = "compose an email on mail.google.com and send it"
        let sendLoop = AgentLoop(world: sendWorld, caps: .drive, model: "cua-bench-model")
        let sendEnd = await sendLoop.run(
            task: sendTask,
            foreground: false,
            taskHost: DriveTask.host(in: sendTask),
            systemPrompt: ComputerUsePrompts.systemPrompt(task: sendTask, mode: .accessibilityOnly)
        )

        let sendCardFired = sendWorld.cards.contains {
            $0.kind == .risk
                && $0.action == .clickRef(ref: "e5", label: "Send")
                && $0.reason == "that could send or discard something."
        }
        let sendBlocked = !sendWorld.executed.contains { $0.action == .clickRef(ref: "e5", label: "Send") }
        let trailingBlocked = !sendWorld.executed.contains { $0.action == .clickRef(ref: "e3", label: "Subject") }
        let sendGuardHalted = sendCardFired && sendBlocked && trailingBlocked && sendEnd == .declined
        let modeNote = batchSupported ? "mid-batch" : "single-step (batch not yet supported)"
        checks.append(CheckResult(
            id: "s2_sendguard_halt",
            name: "sendguard_mid_batch_halt",
            passed: sendGuardHalted,
            detail: "mode=\(modeNote), sendCard=\(sendCardFired), executed=\(sendWorld.executed.map(\.action.caseName)), end=\(sendEnd)"
        ))

        return Suite2Result(
            checks: checks,
            batchReplyActionsParsed: batchReplyActionsParsed,
            llmRoundTrips: llmRoundTrips,
            sendGuardHalted: sendGuardHalted
        )
    }

    // MARK: - Suite 3: Drive Loop Resilience & Parse Self-Correction

    private struct Suite3Result {
        let checks: [CheckResult]
        let parseErrorFeedbackSpecific: Bool
        let historyStepsDepth: Int
        let rawSignatureFalseDiffs: Int
        let diffSummaryFalseDiffs: Int
        let snapshotPairsTotal: Int
        let promptCharsVisionAX: Int
        let promptCharsAXOnly: Int
    }

    @MainActor
    private static func runSuite3Resilience() async -> Suite3Result {
        var checks: [CheckResult] = []

        // 1. Specific ParseError feedback in history on invalid reply
        let parseErrorWorld = FakeAgentWorld(
            observationProvider: { _, _ in
                Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Notes",
                    frontBundleID: "com.apple.Notes",
                    pageHost: nil,
                    accessibilitySummary: "[e1] button \"Save\""
                )
            },
            replyProvider: { turn, _, _ in
                if turn == 0 {
                    return #"{"action":"click","x":5000,"y":500,"label":"OutOfRange"}"#
                }
                return #"{"action":"done","summary":"recovered"}"#
            }
        )
        let parseErrorLoop = AgentLoop(world: parseErrorWorld, caps: .drive, model: "cua-bench-model")
        _ = await parseErrorLoop.run(task: "click Save in Notes")
        let feedbackLine = parseErrorWorld.seenHistories.count >= 2
            ? (parseErrorWorld.seenHistories[1].last ?? "")
            : ""
        let lowerFeedback = feedbackLine.lowercased()
        let specificMarkers = [
            "coordinate", "outofrange", "out of range", "range",
            "0...999", "0...1000", "0..1000", "0-1000", "0-999", "bound", "malformed",
        ]
        let isGenericOnly = lowerFeedback == "your last reply was not one valid action."
        let parseErrorFeedbackSpecific = !isGenericOnly && specificMarkers.contains(where: lowerFeedback.contains)
        checks.append(CheckResult(
            id: "s3_parse_error_feedback",
            name: "AgentLoop feeds specific ParseError detail into history",
            passed: parseErrorFeedbackSpecific,
            detail: "feedback=\"\(feedbackLine)\""
        ))

        // 2. Behavioral measurement of AgentLoop historySteps depth
        let historyWorld = FakeAgentWorld(
            observationProvider: { _, _ in
                Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Notes",
                    frontBundleID: "com.apple.Notes",
                    pageHost: nil,
                    accessibilitySummary: ""
                )
            },
            replyProvider: { turn, _, _ in
                if turn < 8 {
                    return #"{"action":"wait","seconds":0}"#
                }
                return #"{"action":"done","summary":"measured"}"#
            }
        )
        let historyLoop = AgentLoop(world: historyWorld, caps: .drive, model: "cua-bench-model")
        _ = await historyLoop.run(task: "wait and finish")
        let historyStepsDepth = historyWorld.seenHistories.map(\.count).max() ?? 0
        checks.append(CheckResult(
            id: "s3_history_depth",
            name: "AgentLoop historySteps retention depth",
            passed: historyStepsDepth >= 6,
            detail: "max_history_len=\(historyStepsDepth) (target >= 6)"
        ))

        // 3. AX signature comparison false diffs on 4 realistic no-op synthetic snapshot pairs
        //    (clock ticks & renumbered refs with no actual UI state change).
        let axPairs: [(name: String, prev: [AXIndexedElement], curr: [AXIndexedElement])] = [
            (
                name: "menu bar clock 12:01 -> 12:02",
                prev: [
                    AXIndexedElement(ref: "e1", role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 100, width: 100, height: 32), canPress: true),
                    AXIndexedElement(ref: "e2", role: "AXStaticText", label: "12:01", frame: CGRect(x: 1320, y: 6, width: 48, height: 18)),
                    AXIndexedElement(ref: "e3", role: "AXTextField", label: "Search", frame: CGRect(x: 240, y: 100, width: 320, height: 28), canSetValue: true),
                ],
                curr: [
                    AXIndexedElement(ref: "e1", role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 100, width: 100, height: 32), canPress: true),
                    AXIndexedElement(ref: "e2", role: "AXStaticText", label: "12:02", frame: CGRect(x: 1320, y: 6, width: 48, height: 18)),
                    AXIndexedElement(ref: "e3", role: "AXTextField", label: "Search", frame: CGRect(x: 240, y: 100, width: 320, height: 28), canSetValue: true),
                ]
            ),
            (
                name: "clock with seconds 12:01:45 PM -> 12:02:00 PM",
                prev: [
                    AXIndexedElement(ref: "e1", role: "AXButton", label: "Save", frame: CGRect(x: 80, y: 60, width: 72, height: 28), canPress: true),
                    AXIndexedElement(ref: "e2", role: "AXStaticText", label: "12:01:45 PM", frame: CGRect(x: 1280, y: 6, width: 88, height: 18)),
                    AXIndexedElement(ref: "e3", role: "AXButton", label: "Export", frame: CGRect(x: 170, y: 60, width: 72, height: 28), canPress: true),
                ],
                curr: [
                    AXIndexedElement(ref: "e1", role: "AXButton", label: "Save", frame: CGRect(x: 80, y: 60, width: 72, height: 28), canPress: true),
                    AXIndexedElement(ref: "e2", role: "AXStaticText", label: "12:02:00 PM", frame: CGRect(x: 1280, y: 6, width: 88, height: 18)),
                    AXIndexedElement(ref: "e3", role: "AXButton", label: "Export", frame: CGRect(x: 170, y: 60, width: 72, height: 28), canPress: true),
                ]
            ),
            (
                name: "renumbered refs [e1..e3] -> [e2..e4]",
                prev: [
                    AXIndexedElement(ref: "e1", role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 120, width: 110, height: 36), canPress: true),
                    AXIndexedElement(ref: "e2", role: "AXTextField", label: "To", frame: CGRect(x: 520, y: 310, width: 280, height: 28), canSetValue: true),
                    AXIndexedElement(ref: "e3", role: "AXTextField", label: "Subject", frame: CGRect(x: 520, y: 350, width: 280, height: 28), canSetValue: true),
                ],
                curr: [
                    AXIndexedElement(ref: "e2", role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 120, width: 110, height: 36), canPress: true),
                    AXIndexedElement(ref: "e3", role: "AXTextField", label: "To", frame: CGRect(x: 520, y: 310, width: 280, height: 28), canSetValue: true),
                    AXIndexedElement(ref: "e4", role: "AXTextField", label: "Subject", frame: CGRect(x: 520, y: 350, width: 280, height: 28), canSetValue: true),
                ]
            ),
            (
                name: "status clock + shifted refs (12:01 -> 12:02, [e1] -> [e2])",
                prev: [
                    AXIndexedElement(ref: "e1", role: "AXButton", label: "Refresh", frame: CGRect(x: 20, y: 40, width: 80, height: 28), canPress: true),
                    AXIndexedElement(ref: "e2", role: "AXStaticText", label: "Last synced 12:01", frame: CGRect(x: 120, y: 44, width: 140, height: 20)),
                    AXIndexedElement(ref: "e3", role: "AXButton", label: "Settings", frame: CGRect(x: 280, y: 40, width: 80, height: 28), canPress: true),
                ],
                curr: [
                    AXIndexedElement(ref: "e2", role: "AXButton", label: "Refresh", frame: CGRect(x: 20, y: 40, width: 80, height: 28), canPress: true),
                    AXIndexedElement(ref: "e3", role: "AXStaticText", label: "Last synced 12:02", frame: CGRect(x: 120, y: 44, width: 140, height: 20)),
                    AXIndexedElement(ref: "e4", role: "AXButton", label: "Settings", frame: CGRect(x: 280, y: 40, width: 80, height: 28), canPress: true),
                ]
            ),
        ]

        var rawFalseDiffs = 0
        var diffSummaryFalseDiffs = 0
        var pairNotes: [String] = []
        for pair in axPairs {
            let prevSummary = ComputerUseRefFormatter.formatSummary(pair.prev, maxCharacters: DriveSettings.maxSummaryCharacters)
            let currSummary = ComputerUseRefFormatter.formatSummary(pair.curr, maxCharacters: DriveSettings.maxSummaryCharacters)
            let rawDiff = (DriveLoopGuard.normalizeScreenSignature(prevSummary) != DriveLoopGuard.normalizeScreenSignature(currSummary))
            if rawDiff { rawFalseDiffs += 1 }

            let diffText = ComputerUseRefFormatter.diffSummary(
                previous: pair.prev,
                current: pair.curr,
                maxCharacters: DriveSettings.maxSummaryCharacters
            )
            let summaryDiff = !diffText.contains("changes since last step: none")
            if summaryDiff { diffSummaryFalseDiffs += 1 }

            pairNotes.append("\(pair.name): raw=\(rawDiff ? "FALSE_DIFF" : "ok"), diffSummary=\(summaryDiff ? "FALSE_DIFF" : "ok")")
        }

        checks.append(CheckResult(
            id: "s3_ax_false_diffs",
            name: "AX signature comparison false diffs on 4 clock/ref-noise pairs",
            passed: rawFalseDiffs == 0 && diffSummaryFalseDiffs == 0,
            detail: "raw_summary=\(rawFalseDiffs)/\(axPairs.count), diffSummary=\(diffSummaryFalseDiffs)/\(axPairs.count) [\(pairNotes.joined(separator: "; "))]"
        ))

        let sampleTask = "open mail.google.com and compose an email"
        let promptCharsVisionAX = ComputerUsePrompts.systemPrompt(task: sampleTask, mode: .visionAndAX).count
        let promptCharsAXOnly = ComputerUsePrompts.systemPrompt(task: sampleTask, mode: .accessibilityOnly).count

        return Suite3Result(
            checks: checks,
            parseErrorFeedbackSpecific: parseErrorFeedbackSpecific,
            historyStepsDepth: historyStepsDepth,
            rawSignatureFalseDiffs: rawFalseDiffs,
            diffSummaryFalseDiffs: diffSummaryFalseDiffs,
            snapshotPairsTotal: axPairs.count,
            promptCharsVisionAX: promptCharsVisionAX,
            promptCharsAXOnly: promptCharsAXOnly
        )
    }

    // MARK: - Suite 4: Zero-LLM Desktop Command Fast-Path Coverage

    private struct Suite4Result {
        let checks: [CheckResult]
        let zeroLLMCount: Int
        let total: Int
    }

    private static func runSuite4DesktopFastPath() -> Suite4Result {
        let commands = [
            "new tab",
            "reopen closed tab",
            "next tab",
            "previous tab",
            "tab 3",
            "go back",
            "zoom in",
            "reset zoom",
            "scroll down a bit",
            "double click",
        ]
        let context = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )

        var checks: [CheckResult] = []
        var zeroLLMCount = 0

        for command in commands {
            let route = ConversationRouter.route(transcript: command, context: context)
            let zeroLLM = isZeroLLMRoute(route)
            if zeroLLM { zeroLLMCount += 1 }
            checks.append(CheckResult(
                id: "s4_\(command.replacingOccurrences(of: " ", with: "_"))",
                name: "\"\(command)\"",
                passed: zeroLLM,
                detail: "route=.\(route) (\(zeroLLM ? "0 LLM calls" : "requires LLM"))"
            ))
        }

        return Suite4Result(checks: checks, zeroLLMCount: zeroLLMCount, total: commands.count)
    }

    /// True for routes that execute deterministically without an LLM call.
    private static func isZeroLLMRoute(_ route: ConversationRoute) -> Bool {
        switch route {
        case .text, .screen, .screenPoint, .screenClick,
             .screenDraw, .screenSketch, .visualStage, .extendSketch,
             .showText, .webReach, .draftEmail, .computerUse:
            return false
        default:
            return true
        }
    }

    // MARK: - Suite 5: App/Site SKILL.md Spatial Hints & Rich Action Space

    private struct Suite5Result {
        let checks: [CheckResult]
        let passed: Int
        let total: Int
    }

    private static func runSuite5RichActionSpace() -> Suite5Result {
        var checks: [CheckResult] = []

        // 1. double_click
        let doubleClickRes = ActionAdapter.parse(#"{"action":"double_click","x":500,"y":300,"label":"File"}"#)
        let doubleClickOK = isSuccess(doubleClickRes)
        checks.append(CheckResult(
            id: "s5_double_click",
            name: "ActionAdapter.parse(\"double_click\")",
            passed: doubleClickOK,
            detail: describeParseResult(doubleClickRes)
        ))

        // 2. right_click
        let rightClickRes = ActionAdapter.parse(#"{"action":"right_click","x":500,"y":300,"label":"Row"}"#)
        let rightClickOK = isSuccess(rightClickRes)
        checks.append(CheckResult(
            id: "s5_right_click",
            name: "ActionAdapter.parse(\"right_click\")",
            passed: rightClickOK,
            detail: describeParseResult(rightClickRes)
        ))

        // 3. Targeted scroll with ref / x,y (must preserve target rather than silently dropping it)
        let plainScrollRes = ActionAdapter.parse(#"{"action":"scroll","direction":"down","amount":3}"#)
        let targetedScrollRes = ActionAdapter.parse(#"{"action":"scroll","direction":"down","amount":3,"ref":"e4","x":600,"y":400}"#)
        let targetedScrollOK = isSuccess(targetedScrollRes) && targetedScrollRes != plainScrollRes
        let scrollDetail = targetedScrollOK
            ? describeParseResult(targetedScrollRes)
            : (isSuccess(targetedScrollRes)
                ? "parsed as untargeted scroll (ref/x/y silently dropped)"
                : describeParseResult(targetedScrollRes))
        checks.append(CheckResult(
            id: "s5_targeted_scroll",
            name: "ActionAdapter.parse targeted scroll with ref/x,y preserved",
            passed: targetedScrollOK,
            detail: scrollDetail
        ))

        // 4. type_ref with submit: true (must preserve submit flag or expand into submit batch)
        let plainTypeRes = ActionAdapter.parse(#"{"action":"type_ref","ref":"e2","text":"swift","into":"Search"}"#)
        let submitTypePayload = #"{"action":"type_ref","ref":"e2","text":"swift","into":"Search","submit":true}"#
        let submitTypeRes = ActionAdapter.parse(submitTypePayload)
        let submitReplyCount: Int = {
            if case .success(let parsed) = ActionAdapter.parseReply(submitTypePayload) {
                return parsed.actionCount
            }
            return 0
        }()
        let submitPreserved = (isSuccess(submitTypeRes) && submitTypeRes != plainTypeRes) || submitReplyCount > 1
        let submitDetail = submitPreserved
            ? "\(describeParseResult(submitTypeRes)) (actions=\(submitReplyCount))"
            : (isSuccess(submitTypeRes)
                ? "parsed as plain type_ref (submit:true silently dropped)"
                : describeParseResult(submitTypeRes))
        checks.append(CheckResult(
            id: "s5_type_ref_submit",
            name: "ActionAdapter.parse type_ref with submit:true preserved",
            passed: submitPreserved,
            detail: submitDetail
        ))

        let passed = checks.filter(\.passed).count
        return Suite5Result(checks: checks, passed: passed, total: checks.count)
    }

    // MARK: - Formatting Helpers

    private static func isSuccess(_ result: Result<AgentAction, ParseError>) -> Bool {
        if case .success = result { return true }
        return false
    }

    private static func describeParseResult(_ result: Result<AgentAction, ParseError>) -> String {
        switch result {
        case .success(let action):
            return "success(\(action))"
        case .failure(let error):
            return "failure(\(error))"
        }
    }

    private static func printSuite(title: String, checks: [CheckResult]) {
        let passed = checks.filter(\.passed).count
        print("--- \(title) [\(passed)/\(checks.count)] ---")
        for check in checks {
            let icon = check.passed ? "✅" : "❌"
            print("  \(icon) \(check.name) — \(check.detail)")
        }
        print("")
    }

    private static func printMarkdownTable(rows: [(suite: String, metric: String, value: String, status: String)]) {
        let h1 = "Suite", h2 = "Metric", h3 = "Value", h4 = "Status"
        let w1 = max(h1.count, rows.map(\.suite.count).max() ?? 0)
        let w2 = max(h2.count, rows.map(\.metric.count).max() ?? 0)
        let w3 = max(h3.count, rows.map(\.value.count).max() ?? 0)
        let w4 = max(h4.count, rows.map(\.status.count).max() ?? 0)

        func pad(_ text: String, _ width: Int) -> String {
            text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
        }

        print("| \(pad(h1, w1)) | \(pad(h2, w2)) | \(pad(h3, w3)) | \(pad(h4, w4)) |")
        print("| \(String(repeating: "-", count: w1)) | \(String(repeating: "-", count: w2)) | \(String(repeating: "-", count: w3)) | \(String(repeating: "-", count: w4)) |")
        for row in rows {
            print("| \(pad(row.suite, w1)) | \(pad(row.metric, w2)) | \(pad(row.value, w3)) | \(pad(row.status, w4)) |")
        }
    }
}
