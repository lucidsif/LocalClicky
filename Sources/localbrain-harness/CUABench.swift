//
//  CUABench.swift
//  localbrain-harness
//
//  Deterministic, 100% offline Computer-Use & Grounding benchmark (`--cua-bench`).
//  Measures 6 quantitative suites directly against current LocalBrainKit APIs with
//  zero network calls and zero Studio Broker / Pi / Maple invocations so BEFORE vs
//  AFTER baselines are exact and reproducible.
//

import CoreGraphics
import Foundation
import LocalBrainKit
import Vision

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
        let streamingHandler: ((_ world: FakeAgentWorld, _ turn: Int, _ history: [String], _ onAction: @escaping @MainActor (AgentAction) async -> Bool) async -> String)?
        let observationProvider: (_ turn: Int, _ executedCount: Int) -> Observation
        let waitForConditionHandler: ((_ condition: WaitCondition, _ baselineHash: UInt32?, _ timeoutSeconds: Double) async -> WaitConditionOutcome)?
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
            replyProvider: @escaping (_ turn: Int, _ history: [String], _ executedCount: Int) -> String,
            streamingHandler: ((_ world: FakeAgentWorld, _ turn: Int, _ history: [String], _ onAction: @escaping @MainActor (AgentAction) async -> Bool) async -> String)? = nil,
            waitForConditionHandler: ((_ condition: WaitCondition, _ baselineHash: UInt32?, _ timeoutSeconds: Double) async -> WaitConditionOutcome)? = nil
        ) {
            self.targetsByLabel = targetsByLabel
            self.targetsByRef = targetsByRef
            self.consentPolicy = consentPolicy
            self.observationProvider = observationProvider
            self.replyProvider = replyProvider
            self.streamingHandler = streamingHandler
            self.waitForConditionHandler = waitForConditionHandler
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

        func askModelStreaming(
            system: String,
            history: [String],
            observation: Observation,
            onAction: @escaping @MainActor (AgentAction) async -> Bool
        ) async -> String {
            if let streamingHandler {
                let turn = modelCallCount
                modelCallCount += 1
                seenHistories.append(history)
                return await streamingHandler(self, turn, history, onAction)
            }
            return await askModel(system: system, history: history, observation: observation)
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

        func waitForCondition(
            _ condition: WaitCondition,
            baselineHash: UInt32?,
            timeoutSeconds: Double
        ) async -> WaitConditionOutcome {
            if let waitForConditionHandler {
                return await waitForConditionHandler(condition, baselineHash, timeoutSeconds)
            }
            return WaitConditionOutcome(matched: false, elapsedMs: 0, updatedAccessibilitySummary: nil)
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
        // Suite 6 — System-1 Fast Choice & Streaming Execution
        // ---------------------------------------------------------------------
        let suite6 = await runSuite6SystemOne()
        printSuite(title: "Suite 6 — System-1 Fast Choice & Streaming Execution", checks: suite6.checks)

        // ---------------------------------------------------------------------
        // Suite 7 — OpenSkydive-Inspired Speed & Isolation
        // ---------------------------------------------------------------------
        let suite7 = await runSuite7OpenSkydiveSpeedAndIsolation()
        printSuite(title: "Suite 7 — OpenSkydive-Inspired Speed & Isolation", checks: suite7.checks)

        // ---------------------------------------------------------------------
        // Suite 8 — On-Device ANE Icon Fusion & Speculative Routing
        // ---------------------------------------------------------------------
        let suite8 = runSuite8ANEIconAndSpeculativeRouting()
        printSuite(title: "Suite 8 — On-Device ANE Icon Fusion & Speculative Routing", checks: suite8.checks)

        // ---------------------------------------------------------------------
        // Markdown-Friendly Summary Table
        // ---------------------------------------------------------------------
        let pxErrorDisplay = String(format: "%.1f px", suite1.retinaPxError)
        let ttfaReductionDisplay = String(format: "%.1f%%", suite6.ttfaReductionPercent)
        let earlyAbortSavingsDisplay = String(format: "%.1f%%", suite7.earlyAbortSavingsPct)
        let fnv1aHashDisplay = String(format: "%.2f ms", suite7.fnv1aHashMs)
        let aneIconDetectDisplay = String(format: "%.2f ms", suite8.aneIconDetectMs)
        let speculativeEvalDisplay = String(format: "%.2f ms", suite8.speculativeEvalMs)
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
            ("Suite 6", "system1_fast_choice_&_streaming", "\(suite6.passed)/\(suite6.total)", suite6.passed == suite6.total ? "PASS" : "FAIL"),
            ("Suite 6", "streaming_ttfa_reduction", ttfaReductionDisplay, suite6.ttfaReductionPercent >= 50.0 ? "PASS" : "FAIL"),
            ("Suite 7", "early_abort_savings", earlyAbortSavingsDisplay, suite7.earlyAbortSavingsPct >= 40.0 ? "PASS" : "FAIL"),
            ("Suite 7", "batch_grounding_requests", "\(suite7.batchGroundingRequests)", suite7.batchGroundingPassed ? "PASS" : "FAIL"),
            ("Suite 7", "modal_workflow_llm_turns", "\(suite7.modalWorkflowLLMTurns)", suite7.modalWorkflowLLMTurns == 1 ? "PASS" : "FAIL"),
            ("Suite 7", "fnv1a_640x400_hash_ms", fnv1aHashDisplay, suite7.fnv1aHashMs < 25.0 ? "PASS" : "FAIL"),
            ("Suite 7", "suite7_checks", "\(suite7.passed)/\(suite7.total)", suite7.passed == suite7.total ? "PASS" : "FAIL"),
            ("Suite 8", "ane_icon_detect_ms", aneIconDetectDisplay, suite8.aneIconDetectPassed ? "PASS" : "FAIL"),
            ("Suite 8", "ane_icons_detected", "\(suite8.aneIconsDetected)", suite8.aneIconsDetected >= 4 ? "PASS" : "FAIL"),
            ("Suite 8", "speculative_eval_ms", speculativeEvalDisplay, suite8.speculativeEvalMs < 15.0 ? "PASS" : "FAIL"),
            ("Suite 8", "suite8_checks", "\(suite8.passed)/\(suite8.total)", suite8.passed == suite8.total ? "PASS" : "FAIL"),
        ]

        print("### CUA Benchmark Summary\n")
        printMarkdownTable(rows: rows)

        // ---------------------------------------------------------------------
        // Machine-Readable JSON Line
        // ---------------------------------------------------------------------
        let roundedPxError = (suite1.retinaPxError * 10.0).rounded() / 10.0
        let roundedTTFAReduction = (suite6.ttfaReductionPercent * 10.0).rounded() / 10.0
        let roundedEarlyAbortSavings = (suite7.earlyAbortSavingsPct * 10.0).rounded() / 10.0
        let roundedFnv1aHashMs = (suite7.fnv1aHashMs * 100.0).rounded() / 100.0
        let roundedAneIconDetectMs = (suite8.aneIconDetectMs * 100.0).rounded() / 100.0
        let roundedSpeculativeEvalMs = (suite8.speculativeEvalMs * 100.0).rounded() / 100.0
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
            "suite6_system1_passed": suite6.passed,
            "suite6_system1_total": suite6.total,
            "suite6_logprobs_accurate": suite6.logprobsChoiceAccurate,
            "suite6_abstention_ok": suite6.selectorAbstainedCleanly,
            "suite6_safety_parity": suite6.safetyParityPassed,
            "suite6_ttfa_reduction_pct": roundedTTFAReduction,
            "suite6_large_screen_shortlist": suite6.largeScreenShortlistPassed,
            "suite7_passed": suite7.passed,
            "suite7_total": suite7.total,
            "suite7_early_abort_savings_pct": roundedEarlyAbortSavings,
            "suite7_batch_grounding_requests": suite7.batchGroundingRequests,
            "suite7_modal_workflow_llm_turns": suite7.modalWorkflowLLMTurns,
            "suite7_fnv1a_hash_ms": roundedFnv1aHashMs,
            "suite8_passed": suite8.passed,
            "suite8_total": suite8.total,
            "suite8_ane_icon_detect_ms": roundedAneIconDetectMs,
            "suite8_ane_icons_detected": suite8.aneIconsDetected,
            "suite8_speculative_eval_ms": roundedSpeculativeEvalMs,
        ]

        if let data = try? JSONSerialization.data(withJSONObject: summaryJSON, options: [.sortedKeys]),
           let jsonString = String(data: data, encoding: .utf8) {
            print("\nCUA_BENCH_JSON: \(jsonString)")
        }

        let allPassed = suite1.passed == suite1.total
            && suite2.checks.allSatisfy(\.passed)
            && suite3.checks.allSatisfy(\.passed)
            && suite4.zeroLLMCount == suite4.total
            && suite5.passed == suite5.total
            && suite6.passed == suite6.total
            && suite7.passed == suite7.total
            && suite8.passed == suite8.total
        if !allPassed {
            exit(1)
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

    // MARK: - Suite 6: System-1 Fast Choice & Streaming Execution

    private struct Suite6Result {
        let checks: [CheckResult]
        let passed: Int
        let total: Int
        let logprobsChoiceAccurate: Bool
        let selectorAbstainedCleanly: Bool
        let safetyParityPassed: Bool
        let ttfaReductionPercent: Double
        let largeScreenShortlistPassed: Bool
    }

    @MainActor
    private static func runSuite6SystemOne() async -> Suite6Result {
        var checks: [CheckResult] = []

        // 1. Pinned oMLX 1-token logprobs softmax & margin accuracy (A..Z + 0 escalate)
        let elements26 = (1...26).map { idx in
            AXIndexedElement(
                ref: "e\(idx)",
                role: "AXButton",
                label: idx == 1 ? "Compose" : "Action \(idx)",
                frame: CGRect(x: Double(idx * 12), y: 80, width: 80, height: 28),
                canPress: true
            )
        }
        let sys1Request26 = DriveFastChoiceSelector.buildRequest(
            task: "click Compose",
            frontAppName: "Google Chrome",
            elements: elements26,
            displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 1000)
        )
        let prompts26 = SystemOneDecisionClient.buildOMLXLogprobsPrompts(for: sys1Request26)
        let logprobJSON = """
        {
          "choices": [
            {
              "logprobs": {
                "content": [
                  {
                    "token": " A",
                    "logprob": -0.5,
                    "top_logprobs": [
                      { "token": " A", "logprob": -0.5 },
                      { "token": "A", "logprob": -1.0 },
                      { "token": "B", "logprob": -0.9 },
                      { "token": "0", "logprob": -3.2 }
                    ]
                  }
                ]
              }
            }
          ]
        }
        """
        let parsedLogprobs = OpenAICompatClient.parseTopLogprobs(Data(logprobJSON.utf8))
        let scored = parsedLogprobs.flatMap {
            SystemOneDecisionClient.scoreFromTopLogprobs(
                $0,
                letterToOption: prompts26.letterToOption,
                request: sys1Request26,
                latencyMs: 9.0
            )
        }
        let wA = exp(-0.5 - (-0.5)) + exp(-1.0 - (-0.5))
        let wB = exp(-0.9 - (-0.5))
        let w0 = exp(-3.2 - (-0.5))
        let sumW = wA + wB + w0
        let expectedConf = wA / sumW
        let expectedMargin = (wA - wB) / sumW
        let escalateScored = SystemOneDecisionClient.scoreFromTopLogprobs(
            ["0": -0.05, "A": -2.5, "Z": -3.5],
            letterToOption: prompts26.letterToOption,
            request: sys1Request26,
            latencyMs: 7.0
        )
        let logprobsChoiceAccurate: Bool = {
            guard let scored, let escalateScored else { return false }
            return prompts26.letterToOption.count == 27
                && prompts26.letterToOption["Z"] == "[e26] button Action 26"
                && prompts26.letterToOption["0"] == DriveFastChoiceSelector.escalateChoice
                && scored.matchedCandidate?.ref == "e1"
                && abs(scored.confidence - expectedConf) < 1e-9
                && abs(scored.margin - expectedMargin) < 1e-9
                && escalateScored.choice == DriveFastChoiceSelector.escalateChoice
                && escalateScored.matchedCandidate == nil
        }()
        checks.append(CheckResult(
            id: "s6_logprobs_softmax",
            name: "oMLX 1-token logprobs softmax & margin accuracy (A..Z + 0)",
            passed: logprobsChoiceAccurate,
            detail: String(
                format: "options=%d conf=%.3f (exp=%.3f) margin=%.3f (exp=%.3f) escalate=%@",
                prompts26.letterToOption.count,
                scored?.confidence ?? 0.0,
                expectedConf,
                scored?.margin ?? 0.0,
                expectedMargin,
                escalateScored?.choice ?? "nil"
            )
        ))

        // 2. DriveFastChoiceSelector eligibility + Balanced (0.72/0.20) abstention
        let twoRefs = Array(elements26.prefix(2))
        let oneHundredEightyRefs = (1...180).map { idx in
            AXIndexedElement(ref: "e\(idx)", role: "AXButton", label: "Btn \(idx)", frame: .zero, canPress: true)
        }
        let fiveHundredOneRefs = (1...501).map { idx in
            AXIndexedElement(ref: "e\(idx)", role: "AXButton", label: "Btn \(idx)", frame: .zero, canPress: true)
        }
        let eligibleClick = DriveFastChoiceSelector.isEligible(task: "click Compose", elements: twoRefs)
        let eligibleLargeScreen = DriveFastChoiceSelector.isEligible(task: "click Btn 147", elements: oneHundredEightyRefs)
        let ineligibleTyping = !DriveFastChoiceSelector.isEligible(task: "type hello into To", elements: twoRefs)
        let ineligibleScroll = !DriveFastChoiceSelector.isEligible(task: "scroll down", elements: twoRefs)
        let ineligibleTooFew = !DriveFastChoiceSelector.isEligible(task: "click Compose", elements: Array(elements26.prefix(1)))
        let ineligibleTooMany = !DriveFastChoiceSelector.isEligible(task: "click Compose", elements: fiveHundredOneRefs)

        let cand1 = SystemOneCandidate(ref: "e1", role: "button", label: "Compose")
        let acceptedAction = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e1] button Compose",
                confidence: 0.80,
                margin: 0.35,
                latencyMs: 8.0,
                source: .omlxLogprobs,
                matchedCandidate: cand1
            ),
            threshold: .balanced
        )
        let abstainedTightMargin = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e1] button Compose",
                confidence: 0.75,
                margin: 0.10,
                latencyMs: 8.0,
                source: .omlxLogprobs,
                matchedCandidate: cand1
            ),
            threshold: .balanced
        ) == nil
        let abstainedLowConf = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e1] button Compose",
                confidence: 0.71,
                margin: 0.40,
                latencyMs: 8.0,
                source: .sidecar,
                matchedCandidate: cand1
            ),
            threshold: .balanced
        ) == nil
        let abstainedEscalate = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: DriveFastChoiceSelector.escalateChoice,
                confidence: 0.99,
                margin: 0.99,
                latencyMs: 8.0,
                source: .omlxLogprobs,
                matchedCandidate: cand1
            ),
            threshold: .balanced
        ) == nil
        let selectorAbstainedCleanly = eligibleClick
            && eligibleLargeScreen
            && ineligibleTyping
            && ineligibleScroll
            && ineligibleTooFew
            && ineligibleTooMany
            && acceptedAction == .clickRef(ref: "e1", label: "Compose")
            && abstainedTightMargin
            && abstainedLowConf
            && abstainedEscalate
        checks.append(CheckResult(
            id: "s6_selector_abstention",
            name: "DriveFastChoiceSelector eligibility & Balanced (0.72/0.20) abstention",
            passed: selectorAbstainedCleanly,
            detail: "eligible=\(eligibleClick) typingBlocked=\(ineligibleTyping) tightMarginAbstain=\(abstainedTightMargin) lowConfAbstain=\(abstainedLowConf)"
        ))

        // 3. RiskGate / SendGuard safety parity on System-1 .clickRef
        let deleteAct = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e9] button Delete Account",
                confidence: 0.95,
                margin: 0.88,
                latencyMs: 6.0,
                source: .omlxLogprobs,
                matchedCandidate: SystemOneCandidate(ref: "e9", role: "button", label: "Delete Account")
            )
        )
        let payAct = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e10] button Pay Now",
                confidence: 0.95,
                margin: 0.88,
                latencyMs: 6.0,
                source: .omlxLogprobs,
                matchedCandidate: SystemOneCandidate(ref: "e10", role: "button", label: "Pay Now")
            )
        )
        let sendAct = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e5] button Send",
                confidence: 0.95,
                margin: 0.88,
                latencyMs: 6.0,
                source: .sidecar,
                matchedCandidate: SystemOneCandidate(ref: "e5", role: "button", label: "Send")
            )
        )
        let parityCtx: (String, Bool) -> StepContext = { label, secure in
            StepContext(
                taskText: "handle \(label)",
                frontAppName: "Google Chrome",
                frontBundleID: "com.google.Chrome",
                targetRole: "AXButton",
                targetLabel: label,
                targetIsSecureField: secure,
                pageHost: "mail.google.com",
                taskHost: "mail.google.com",
                isFirstActionInApp: false
            )
        }
        let deleteParity = deleteAct.map {
            RiskGate.judge($0, parityCtx("Delete Account", false))
                == RiskGate.judge(.click(x: 500, y: 500, label: "Delete Account"), parityCtx("Delete Account", false))
                && RiskGate.judge($0, parityCtx("Delete Account", false)) == .refuse("that would delete something.")
        } ?? false
        let payParity = payAct.map {
            RiskGate.judge($0, parityCtx("Pay Now", false))
                == RiskGate.judge(.click(x: 500, y: 500, label: "Pay Now"), parityCtx("Pay Now", false))
                && RiskGate.judge($0, parityCtx("Pay Now", false)) == .refuse("that looks like a payment or password step.")
        } ?? false
        let sendParity = sendAct.map {
            RiskGate.judge($0, parityCtx("Send", false))
                == RiskGate.judge(.click(x: 500, y: 500, label: "Send"), parityCtx("Send", false))
                && RiskGate.judge($0, parityCtx("Send", false)) == .ask("that could send or discard something.")
        } ?? false

        let sendJSONReply = sendAct.flatMap { DriveFastChoiceSelector.encodeJSONReply(for: $0) } ?? ""
        let safetyWorld = FakeAgentWorld(
            targetsByRef: [
                "e5": AgentTarget(role: "AXButton", label: "Send", frame: CGRect(x: 520, y: 640, width: 84, height: 34)),
            ],
            consentPolicy: { card in
                card.reason.lowercased().contains("send") ? .no : .yes
            },
            observationProvider: { _, _ in
                Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Google Chrome",
                    frontBundleID: "com.google.Chrome",
                    pageHost: "mail.google.com",
                    accessibilitySummary: "[e5] button \"Send\""
                )
            },
            replyProvider: { _, _, _ in sendJSONReply }
        )
        let safetyLoop = AgentLoop(world: safetyWorld, caps: .drive, model: "cua-bench-sys1")
        let safetyEnd = await safetyLoop.run(task: "click Send", taskHost: "mail.google.com")
        let safetyParityPassed = deleteParity
            && payParity
            && sendParity
            && safetyEnd == .declined
            && safetyWorld.executed.isEmpty
            && safetyWorld.cards.contains { $0.action == .clickRef(ref: "e5", label: "Send") }
        checks.append(CheckResult(
            id: "s6_safety_parity",
            name: "RiskGate / SendGuard safety parity on System-1 .clickRef",
            passed: safetyParityPassed,
            detail: "deleteRefused=\(deleteParity) payRefused=\(payParity) sendAskParity=\(sendParity) loopEnd=\(safetyEnd)"
        ))

        // 4. StreamingActionLineParser + AgentLoop.askModelStreaming TTFA reduction
        let lineDelay = 0.10
        let streamLines = [
            "click_ref e1 \"Compose\"\n",
            "type_ref e2 \"alex@example.com\" \"To\"\n",
            "done \"Streamed\"\n",
        ]
        var action1ExecutedAt: Double?
        var totalReplyDuration = 0.0

        let streamWorld = FakeAgentWorld(
            targetsByRef: [
                "e0": AgentTarget(role: "AXButton", label: "Inbox", frame: CGRect(x: 40, y: 80, width: 110, height: 32)),
                "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 120, width: 110, height: 36)),
                "e2": AgentTarget(role: "AXTextField", label: "To", frame: CGRect(x: 520, y: 310, width: 280, height: 28)),
            ],
            consentPolicy: { _ in .yes },
            observationProvider: { _, _ in
                Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Google Chrome",
                    frontBundleID: "com.google.Chrome",
                    pageHost: "mail.google.com",
                    accessibilitySummary: "[e0] button \"Inbox\"\n[e1] button \"Compose\"\n[e2] text field \"To\""
                )
            },
            replyProvider: { _, _, _ in streamLines.joined() },
            streamingHandler: { world, turn, _, onAction in
                if turn == 0 {
                    world.clock += lineDelay
                    _ = await onAction(.clickRef(ref: "e0", label: "Inbox"))
                    return "click_ref e0 \"Inbox\"\n"
                }
                var parser = StreamingActionLineParser()
                let start = world.now()
                for line in streamLines {
                    world.clock += lineDelay
                    for event in parser.consume(line) {
                        if case .actions(let actions) = event {
                            for action in actions {
                                let shouldContinue = await onAction(action)
                                if action1ExecutedAt == nil && world.executed.count == 2 {
                                    action1ExecutedAt = world.now() - start
                                }
                                if !shouldContinue {
                                    totalReplyDuration = Double(streamLines.count) * lineDelay
                                    return parser.accumulatedText
                                }
                            }
                        }
                    }
                }
                totalReplyDuration = world.now() - start
                return parser.accumulatedText
            }
        )
        let streamLoop = AgentLoop(world: streamWorld, caps: .drive, model: "cua-bench-stream")
        let streamEnd = await streamLoop.run(
            task: "open Compose and type alex@example.com into To",
            taskHost: "mail.google.com"
        )

        // Verify 6-action batch cap and early halt on refusal in StreamingActionLineParser
        var capParser = StreamingActionLineParser()
        var capCount = 0
        for i in 1...8 {
            for ev in capParser.consume("click_ref e\(i) \"Btn \(i)\"\n") {
                if case .actions(let batch) = ev { capCount += batch.count }
            }
        }
        var refuseParser = StreamingActionLineParser()
        _ = refuseParser.consume("click_ref e1 \"Compose\"\n")
        let refuseEv = refuseParser.consume(#"bash "pwd""# + "\n")
        let trailingAfterRefuse = refuseParser.consume("click_ref e2 \"Next\"\n")
        let refuseHalted = refuseEv == [.refusedChannel("bash")] && trailingAfterRefuse.isEmpty

        let ttfaSeconds = action1ExecutedAt ?? totalReplyDuration
        let ttfaReductionPercent = totalReplyDuration > 0
            ? max(0.0, ((totalReplyDuration - ttfaSeconds) / totalReplyDuration) * 100.0)
            : 0.0
        let streamingPassed = streamEnd == .done("Streamed")
            && streamWorld.executed.count == 3
            && ttfaSeconds < totalReplyDuration
            && ttfaReductionPercent >= 50.0
            && capCount == ActionAdapter.maxBatchActions
            && refuseHalted
        checks.append(CheckResult(
            id: "s6_streaming_ttfa",
            name: "StreamingActionLineParser + AgentLoop TTFA reduction & 6-action cap",
            passed: streamingPassed,
            detail: String(
                format: "ttfa=%.2fs vs full=%.2fs (%.1f%% faster), cap=%d/6, refuseHalt=%@",
                ttfaSeconds,
                totalReplyDuration,
                ttfaReductionPercent,
                capCount,
                refuseHalted ? "true" : "false"
            )
        ))

        // 5. Large-screen Top-32 pre-shortlist (180 AX elements -> top 32 + e147 preserved)
        let largeElements180: [AXIndexedElement] = (1...180).map { idx in
            let isTarget = (idx == 147)
            return AXIndexedElement(
                ref: "e\(idx)",
                role: isTarget ? "AXButton" : (idx.isMultiple(of: 3) ? "AXMenuItem" : "AXStaticText"),
                label: isTarget ? "Export PDF" : "Item \(idx)",
                frame: CGRect(x: Double((idx % 10) * 100), y: Double((idx / 10) * 30), width: 90, height: 24),
                canPress: isTarget || idx.isMultiple(of: 3)
            )
        }
        let shortlistTask = "click Export PDF"
        let shortlistEligible = DriveFastChoiceSelector.isEligible(task: shortlistTask, elements: largeElements180)
        let shortlistStart = CFAbsoluteTimeGetCurrent()
        let shortlisted32 = DriveFastChoiceSelector.shortlistCandidates(task: shortlistTask, elements: largeElements180)
        let shortlistMs = (CFAbsoluteTimeGetCurrent() - shortlistStart) * 1000.0
        let largeRequest = DriveFastChoiceSelector.buildRequest(
            task: shortlistTask,
            frontAppName: "Google Chrome",
            elements: largeElements180,
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        let preservedTarget = largeRequest.candidates.first { $0.ref == "e147" && $0.label == "Export PDF" }
        let resolvedLargeAction = preservedTarget.flatMap {
            DriveFastChoiceSelector.resolveAction(
                result: SystemOneChoiceResult(
                    choice: "[e147] button Export PDF",
                    confidence: 0.92,
                    margin: 0.80,
                    latencyMs: 9.0,
                    source: .omlxLogprobs,
                    matchedCandidate: $0
                ),
                threshold: .balanced
            )
        }
        let largeScreenShortlistPassed = shortlistEligible
            && shortlisted32.count == DriveFastChoiceSelector.shortlistLimit
            && shortlisted32.prefix(3).contains { $0.ref == "e147" }
            && shortlistMs < 20.0
            && largeRequest.options.count == DriveFastChoiceSelector.shortlistLimit + 1
            && resolvedLargeAction == .clickRef(ref: "e147", label: "Export PDF")
        checks.append(CheckResult(
            id: "s6_large_screen_shortlist",
            name: "Large-screen Top-32 pre-shortlist (180 AX elements -> top 32 + e147 preserved)",
            passed: largeScreenShortlistPassed,
            detail: String(
                format: "shortlisted=%d options=%d e147_top3=%@ time=%.2fms",
                shortlisted32.count,
                largeRequest.options.count,
                shortlisted32.prefix(3).contains { $0.ref == "e147" } ? "true" : "false",
                shortlistMs
            )
        ))

        let passed = checks.filter(\.passed).count
        return Suite6Result(
            checks: checks,
            passed: passed,
            total: checks.count,
            logprobsChoiceAccurate: logprobsChoiceAccurate,
            selectorAbstainedCleanly: selectorAbstainedCleanly,
            safetyParityPassed: safetyParityPassed,
            ttfaReductionPercent: ttfaReductionPercent,
            largeScreenShortlistPassed: largeScreenShortlistPassed
        )
    }

    // MARK: - Suite 7: OpenSkydive-Inspired Speed & Isolation

    private final class BenchGroundingStubProtocol: URLProtocol, @unchecked Sendable {
        struct TimedChunk: Sendable {
            let delaySeconds: TimeInterval
            let payload: String
        }

        enum StubResponse: Sendable {
            case sseTimed(chunks: [TimedChunk])
            case httpError(statusCode: Int, body: String)
        }

        private static let stateLock = NSLock()
        private static var requestCountValue: Int = 0
        private static var handlerValue: (@Sendable (URLRequest, Int) -> StubResponse)?
        private static let deliveryQueue = DispatchQueue(label: "localclicky.cuabench.sse-stub")

        private let instanceLock = NSLock()
        private var isStopped = false
        private var pendingWorkItems: [DispatchWorkItem] = []

        static func reset() {
            stateLock.lock()
            requestCountValue = 0
            handlerValue = nil
            stateLock.unlock()
        }

        static func setHandler(_ handler: @escaping @Sendable (URLRequest, Int) -> StubResponse) {
            stateLock.lock()
            handlerValue = handler
            stateLock.unlock()
        }

        static var requestCount: Int {
            stateLock.lock()
            defer { stateLock.unlock() }
            return requestCountValue
        }

        override class func canInit(with request: URLRequest) -> Bool {
            true
        }

        override class func canonicalRequest(for request: URLRequest) -> URLRequest {
            request
        }

        override func startLoading() {
            Self.stateLock.lock()
            Self.requestCountValue += 1
            let callIndex = Self.requestCountValue
            let handler = Self.handlerValue
            Self.stateLock.unlock()

            guard let url = request.url else {
                client?.urlProtocol(self, didFailWithError: URLError(.badURL))
                return
            }

            let stub = handler?(request, callIndex) ?? .httpError(statusCode: 500, body: "No stub handler configured")
            switch stub {
            case .httpError(let statusCode, let body):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/plain"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
                client?.urlProtocol(self, didLoad: Data(body.utf8))
                client?.urlProtocolDidFinishLoading(self)

            case .sseTimed(let chunks):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream"]
                )!
                client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

                if chunks.isEmpty {
                    client?.urlProtocolDidFinishLoading(self)
                    return
                }

                let lastIndex = chunks.count - 1
                var hasDelayedChunk = false
                for (index, chunk) in chunks.enumerated() {
                    let isLast = (index == lastIndex)
                    if chunk.delaySeconds <= 0 && !hasDelayedChunk {
                        instanceLock.lock()
                        let stoppedNow = isStopped
                        instanceLock.unlock()
                        if stoppedNow { return }
                        if !chunk.payload.isEmpty {
                            client?.urlProtocol(self, didLoad: Data(chunk.payload.utf8))
                        }
                        if isLast {
                            client?.urlProtocolDidFinishLoading(self)
                        }
                    } else {
                        hasDelayedChunk = true
                        let workItem = DispatchWorkItem { [weak self] in
                            guard let self else { return }
                            self.instanceLock.lock()
                            let stoppedNow = self.isStopped
                            self.instanceLock.unlock()
                            guard !stoppedNow else { return }
                            if !chunk.payload.isEmpty {
                                self.client?.urlProtocol(self, didLoad: Data(chunk.payload.utf8))
                            }
                            if isLast {
                                self.client?.urlProtocolDidFinishLoading(self)
                            }
                        }
                        instanceLock.lock()
                        let stoppedNow = isStopped
                        if !stoppedNow {
                            pendingWorkItems.append(workItem)
                        }
                        instanceLock.unlock()
                        if !stoppedNow {
                            Self.deliveryQueue.asyncAfter(
                                deadline: .now() + max(0.0, chunk.delaySeconds),
                                execute: workItem
                            )
                        }
                    }
                }
            }
        }

        override func stopLoading() {
            instanceLock.lock()
            isStopped = true
            let items = pendingWorkItems
            pendingWorkItems.removeAll()
            instanceLock.unlock()
            for item in items {
                item.cancel()
            }
        }
    }

    private struct Suite7Result {
        let checks: [CheckResult]
        let passed: Int
        let total: Int
        let earlyAbortSavingsPct: Double
        let batchGroundingRequests: Int
        let batchGroundingPassed: Bool
        let modalWorkflowLLMTurns: Int
        let fnv1aHashMs: Double
    }

    private static func makeStubbedGroundingClient() -> OpenAICompatClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BenchGroundingStubProtocol.self]
        config.waitsForConnectivity = false
        config.urlCache = nil
        let session = URLSession(configuration: config)
        return OpenAICompatClient(
            baseURL: URL(string: "http://127.0.0.1:8895/v1")!,
            session: session
        )
    }

    private static func sseLine(content: String) -> String {
        let payload: [String: Any] = [
            "choices": [
                ["delta": ["content": content]],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload, options: []),
              let json = String(data: data, encoding: .utf8) else {
            return ""
        }
        return "data: \(json)\n\n"
    }

    private static func makeSyntheticCGImage(width: Int, height: Int, modifySinglePixel: Bool) -> CGImage? {
        let bytesPerPixel = 4
        let bytesPerRow = width * bytesPerPixel
        var pixels = [UInt8](repeating: 0x40, count: height * bytesPerRow)
        if modifySinglePixel {
            let offset = (height / 2) * bytesPerRow + (width / 2) * bytesPerPixel
            pixels[offset] = 0xFF
            pixels[offset + 1] = 0x10
        }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    @MainActor
    private static func runSuite7OpenSkydiveSpeedAndIsolation() async -> Suite7Result {
        var checks: [CheckResult] = []
        let dummyJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

        // 1. s7_sse_early_abort — SSE Early-Abort Grounding Latency Reduction
        BenchGroundingStubProtocol.reset()
        defer { BenchGroundingStubProtocol.reset() }

        BenchGroundingStubProtocol.setHandler { _, _ in
            .sseTimed(chunks: [
                .init(delaySeconds: 0.00, payload: sseLine(content: "Locating element... ")),
                .init(delaySeconds: 0.04, payload: sseLine(content: #"{"point_2d": [612, 340]}"#)),
                .init(delaySeconds: 0.08, payload: sseLine(content: " Target is centered near the toolbar.")),
                .init(delaySeconds: 0.12, payload: sseLine(content: " Verifying icon boundaries and padding.")),
                .init(delaySeconds: 0.16, payload: sseLine(content: " Completing grounding justification.")),
                .init(delaySeconds: 0.20, payload: sseLine(content: " Done.") + "data: [DONE]\n\n"),
            ])
        }

        let sseClient = makeStubbedGroundingClient()
        let sseRequest = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "holo1.5-7b",
            messages: [.user("Locate Export button", images: [dummyJPEG])],
            thinkingLevel: .off,
            temperature: 0.0,
            maxTokens: 96,
            turn: InferenceTurnHeader.drive
        )

        var earlyAbortMs = 0.0
        var fullStreamMs = 0.0
        var abortedEarly = false
        var parsedEarlyPair: GroundingRawPair?
        var sseErrorDetail: String?

        do {
            let t0 = DispatchTime.now().uptimeNanoseconds
            let earlyResult = try await sseClient.streamChatEarlyAbort(
                sseRequest,
                shouldAbort: { GroundingEarlyStopParser.shouldAbortSingleTargetStream($0) }
            )
            let t1 = DispatchTime.now().uptimeNanoseconds
            earlyAbortMs = Double(t1 - t0) / 1_000_000.0
            abortedEarly = earlyResult.abortedEarly
            parsedEarlyPair = GroundingEarlyStopParser.parseStrictLabelledPair(in: earlyResult.text)

            let t2 = DispatchTime.now().uptimeNanoseconds
            _ = try await sseClient.streamChat(sseRequest) { _ in }
            let t3 = DispatchTime.now().uptimeNanoseconds
            fullStreamMs = Double(t3 - t2) / 1_000_000.0
        } catch {
            sseErrorDetail = error.localizedDescription
        }

        let pairMatches = (parsedEarlyPair == GroundingRawPair(first: 612, second: 340))
        let earlyAbortSavingsPct = fullStreamMs > 0
            ? max(0.0, (1.0 - earlyAbortMs / fullStreamMs) * 100.0)
            : 0.0
        let earlyAbortPassed = sseErrorDetail == nil
            && abortedEarly
            && pairMatches
            && earlyAbortMs < fullStreamMs
            && earlyAbortSavingsPct >= 40.0
        checks.append(CheckResult(
            id: "s7_sse_early_abort",
            name: "SSE early-abort grounding latency reduction",
            passed: earlyAbortPassed,
            detail: sseErrorDetail ?? String(
                format: "early=%.1fms vs full=%.1fms (savings=%.1f%%), aborted=%@, pair=(%.0f,%.0f)",
                earlyAbortMs,
                fullStreamMs,
                earlyAbortSavingsPct,
                abortedEarly ? "true" : "false",
                parsedEarlyPair?.first ?? -1,
                parsedEarlyPair?.second ?? -1
            )
        ))

        // 2. s7_batch_grounding — Batch Multi-Target Grounding (locateMany) & Sequential Fallback
        let runner = VisualGroundingRunner(client: makeStubbedGroundingClient())
        var caseARequests = 0
        var caseBRequests = 0
        var caseAPassed = false
        var caseBPassed = false
        var batchErrorDetail: String?

        do {
            // Case A: 3 targets on 1440x900 resolved in 1 HTTP request
            BenchGroundingStubProtocol.reset()
            BenchGroundingStubProtocol.setHandler { _, _ in
                .sseTimed(chunks: [
                    .init(delaySeconds: 0, payload: sseLine(content: #"[{"point_2d": [100, 200]}, {"point_2d": [500, 500]}, {"point_2d": [750, 600]}]"#) + "data: [DONE]\n\n"),
                ])
            }
            let caseAResults = try await runner.locateMany(
                modelId: "holo1.5-7b",
                imageJPEG: dummyJPEG,
                imageWidth: 1440,
                imageHeight: 900,
                descriptions: ["File", "Save", "Export"],
                convention: .norm1000
            )
            caseARequests = BenchGroundingStubProtocol.requestCount
            caseAPassed = caseARequests == 1
                && caseAResults.count == 3
                && caseAResults.allSatisfy { !$0.usedBatchFallback && $0.pixelPoint != nil }

            // Case B: out-of-bounds [1200, 500] triggers sequential fallback (1 + 3 = 4 requests)
            BenchGroundingStubProtocol.reset()
            BenchGroundingStubProtocol.setHandler { _, callIndex in
                switch callIndex {
                case 1:
                    return .sseTimed(chunks: [
                        .init(delaySeconds: 0, payload: sseLine(content: #"[{"point_2d": [100, 200]}, {"point_2d": [500, 500]}, {"point_2d": [1200, 500]}]"#) + "data: [DONE]\n\n"),
                    ])
                case 2:
                    return .sseTimed(chunks: [
                        .init(delaySeconds: 0, payload: sseLine(content: #"{"point_2d": [125, 250]}"#) + "data: [DONE]\n\n"),
                    ])
                case 3:
                    return .sseTimed(chunks: [
                        .init(delaySeconds: 0, payload: sseLine(content: #"{"point_2d": [500, 500]}"#) + "data: [DONE]\n\n"),
                    ])
                default:
                    return .sseTimed(chunks: [
                        .init(delaySeconds: 0, payload: sseLine(content: #"{"point_2d": [800, 700]}"#) + "data: [DONE]\n\n"),
                    ])
                }
            }
            let caseBResults = try await runner.locateMany(
                modelId: "holo1.5-7b",
                imageJPEG: dummyJPEG,
                imageWidth: 1440,
                imageHeight: 900,
                descriptions: ["File", "Save", "Export"],
                convention: .norm1000
            )
            caseBRequests = BenchGroundingStubProtocol.requestCount
            caseBPassed = caseBRequests == 4
                && caseBResults.count == 3
                && caseBResults.allSatisfy { $0.usedBatchFallback && $0.pixelPoint != nil }
        } catch {
            batchErrorDetail = error.localizedDescription
        }

        let batchGroundingPassed = batchErrorDetail == nil && caseAPassed && caseBPassed
        checks.append(CheckResult(
            id: "s7_batch_grounding",
            name: "Batch multi-target grounding (locateMany) & sequential fallback",
            passed: batchGroundingPassed,
            detail: batchErrorDetail ?? "caseA_reqs=\(caseARequests) (pass=\(caseAPassed)), caseB_reqs=\(caseBRequests) (pass=\(caseBPassed))"
        ))

        // 3. s7_inline_wait_and_fnv1a — 1-Turn Modal Workflow via wait_ax_contains + FNV-1a 32-bit CGImage Diffing
        var waitMatched = false
        let modalTargets: [String: AgentTarget] = [
            "e1": AgentTarget(role: "AXButton", label: "Export", frame: CGRect(x: 80, y: 120, width: 96, height: 32)),
            "e2": AgentTarget(role: "AXButton", label: "Confirm", frame: CGRect(x: 420, y: 310, width: 96, height: 32)),
        ]
        let modalReply = """
        click_ref e1 "Export"
        wait_ax_contains "Save As" 5
        click_ref e2 "Confirm"
        done "Exported"
        """
        let modalWorld = FakeAgentWorld(
            targetsByRef: modalTargets,
            consentPolicy: { _ in .yes },
            observationProvider: { _, _ in
                Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Preview",
                    frontBundleID: "com.apple.Preview",
                    pageHost: nil,
                    accessibilitySummary: """
                    [e1] button "Export"
                    [e2] button "Confirm"
                    """
                )
            },
            replyProvider: { _, _, _ in modalReply },
            waitForConditionHandler: { condition, _, _ in
                if case .axContains(let needle) = condition, needle == "Save As" {
                    waitMatched = true
                    return WaitConditionOutcome(
                        matched: true,
                        elapsedMs: 12,
                        updatedAccessibilitySummary: "[e2] button \"Confirm\" (Save As)"
                    )
                }
                return WaitConditionOutcome(matched: false, elapsedMs: 0, updatedAccessibilitySummary: nil)
            }
        )
        let modalLoop = AgentLoop(world: modalWorld, caps: .drive, model: "cua-bench-model")
        let modalEnd = await modalLoop.run(task: "export document and confirm Save As modal")
        let modalWorkflowLLMTurns = modalWorld.modelCallCount
        let executedInOrder = modalWorld.executed.map(\.action) == [
            .clickRef(ref: "e1", label: "Export"),
            .clickRef(ref: "e2", label: "Confirm"),
        ]

        let imageA = makeSyntheticCGImage(width: 640, height: 400, modifySinglePixel: false)
        let imageB = makeSyntheticCGImage(width: 640, height: 400, modifySinglePixel: true)
        var hashA: UInt32?
        var hashB: UInt32?
        let hashStart = DispatchTime.now().uptimeNanoseconds
        if let imageA, let imageB {
            hashA = FrameDiffHash.fnv1a32(image: imageA)
            hashB = FrameDiffHash.fnv1a32(image: imageB)
        }
        let fnv1aHashMs = Double(DispatchTime.now().uptimeNanoseconds - hashStart) / 1_000_000.0
        let hashesDistinct = (hashA != nil && hashB != nil && hashA != hashB)

        let inlineWaitAndHashPassed = modalEnd == .done("Exported")
            && modalWorkflowLLMTurns == 1
            && waitMatched
            && executedInOrder
            && hashesDistinct
            && fnv1aHashMs < 25.0
        checks.append(CheckResult(
            id: "s7_inline_wait_and_fnv1a",
            name: "1-turn modal workflow (wait_ax_contains) & FNV-1a 640x400 diffing",
            passed: inlineWaitAndHashPassed,
            detail: String(
                format: "llm_turns=%d waitMatched=%@ executed=%@ distinct=%@ hash_ms=%.2fms",
                modalWorkflowLLMTurns,
                waitMatched ? "true" : "false",
                modalWorld.executed.map(\.action.caseName).joined(separator: "->"),
                hashesDistinct ? "true" : "false",
                fnv1aHashMs
            )
        ))

        // 4. s7_background_drive_policy — Background-Window Policy, WeChat Guard & Pointer Compensation
        let weChatOK: Bool = {
            if case .readOnlyGuarded = BackgroundDrivePolicy.classify(bundleID: "com.tencent.xinwechat", appName: "WeChat") {
                return true
            }
            return false
        }()
        let chromeOK: Bool = {
            if case .foregroundRequired = BackgroundDrivePolicy.classify(bundleID: "com.google.Chrome", appName: "Google Chrome") {
                return true
            }
            return false
        }()
        let electronOK: Bool = {
            if case .foregroundRequired = BackgroundDrivePolicy.classify(
                bundleID: "com.example.electron",
                appName: "ElectronApp",
                isElectronBundle: true
            ) {
                return true
            }
            return false
        }()
        let dragOK: Bool = {
            if case .foregroundRequired = BackgroundDrivePolicy.classify(
                bundleID: "com.apple.finder",
                appName: "Finder",
                isCanvasOrDragAction: true
            ) {
                return true
            }
            return false
        }()
        let nativeAppsOK = BackgroundDrivePolicy.classify(bundleID: "com.apple.finder", appName: "Finder") == .backgroundNative
            && BackgroundDrivePolicy.classify(bundleID: "com.apple.Notes", appName: "Notes") == .backgroundNative
            && BackgroundDrivePolicy.classify(bundleID: "com.apple.Preview", appName: "Preview") == .backgroundNative
            && BackgroundDrivePolicy.classify(bundleID: "com.apple.calculator", appName: "Calculator") == .backgroundNative

        let localPt = BackgroundPointerGeometry.globalToWindowLocal(
            globalCGPoint: CGPoint(x: 250, y: 180),
            windowFrameCG: CGRect(x: 100, y: 80, width: 600, height: 400)
        )
        let nsPt = BackgroundPointerGeometry.compensatedNSEventLocation(
            localTopLeft: CGPoint(x: 150, y: 100),
            primaryScreenHeight: 900
        )
        let scrollVal = BackgroundPointerGeometry.nextScrollBarValue(
            current: 0.9,
            direction: .down,
            pages: 1.0
        )
        let geometryOK = localPt == CGPoint(x: 150, y: 100)
            && nsPt == CGPoint(x: 150, y: 800)
            && scrollVal == 1.0

        let policyPassed = weChatOK && chromeOK && electronOK && dragOK && nativeAppsOK && geometryOK
        checks.append(CheckResult(
            id: "s7_background_drive_policy",
            name: "Background-window policy, WeChat read-only guard & pointer geometry",
            passed: policyPassed,
            detail: "wechat=\(weChatOK) chrome=\(chromeOK) electron=\(electronOK) drag=\(dragOK) native=\(nativeAppsOK) geometry=\(geometryOK)"
        ))

        let passed = checks.filter(\.passed).count
        return Suite7Result(
            checks: checks,
            passed: passed,
            total: checks.count,
            earlyAbortSavingsPct: earlyAbortSavingsPct,
            batchGroundingRequests: caseARequests,
            batchGroundingPassed: batchGroundingPassed,
            modalWorkflowLLMTurns: modalWorkflowLLMTurns,
            fnv1aHashMs: fnv1aHashMs
        )
    }

    // MARK: - Suite 8: On-Device ANE Icon Fusion & Speculative Routing

    private struct Suite8Result {
        let checks: [CheckResult]
        let passed: Int
        let total: Int
        let aneIconDetectMs: Double
        let aneIconsDetected: Int
        let aneIconDetectPassed: Bool
        let speculativeEvalMs: Double
    }

    private static func makeSyntheticToolbarCGImage(width: Int = 1280, height: Int = 800) -> CGImage? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }

        // Flip to top-left origin so coordinates match screenshot pixel geometry.
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)

        // Dark-slate background & top toolbar band
        ctx.setFillColor(red: 0.09, green: 0.11, blue: 0.15, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(red: 0.14, green: 0.17, blue: 0.22, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 24, width: width, height: 88))

        // 6 distinct high-contrast 40x40 rounded-square / square icon buttons at y = 48
        let iconXPositions: [CGFloat] = [80, 160, 240, 320, 400, 480]
        let iconColors: [(CGFloat, CGFloat, CGFloat)] = [
            (0.94, 0.96, 0.98),
            (0.38, 0.75, 0.98),
            (0.52, 0.90, 0.70),
            (0.98, 0.78, 0.36),
            (0.88, 0.62, 0.98),
            (0.98, 0.52, 0.56),
        ]

        for (index, x) in iconXPositions.enumerated() {
            let rect = CGRect(x: x, y: 48, width: 40, height: 40)
            let cornerRadius: CGFloat = index.isMultiple(of: 2) ? 6 : 0
            let path = CGPath(roundedRect: rect, cornerWidth: cornerRadius, cornerHeight: cornerRadius, transform: nil)
            let color = iconColors[index % iconColors.count]
            ctx.setFillColor(red: color.0, green: color.1, blue: color.2, alpha: 1.0)
            ctx.addPath(path)
            ctx.fillPath()

            ctx.setStrokeColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0)
            ctx.setLineWidth(2.0)
            ctx.addPath(path)
            ctx.strokePath()
        }

        return ctx.makeImage()
    }

    private static func detectToolbarIconsOnANE(on cgImage: CGImage) -> [DetectedUIElement] {
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 32
        request.minimumConfidence = 0.55
        request.minimumAspectRatio = 0.45
        request.maximumAspectRatio = 1.0
        request.minimumSize = 0.012
        request.quadratureTolerance = 20

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results, !observations.isEmpty else {
            return []
        }

        let imageWidth = CGFloat(cgImage.width)
        let imageHeight = CGFloat(cgImage.height)
        let raw: [DetectedUIElement] = observations.compactMap { observation in
            let bbox = observation.boundingBox
            let x = bbox.minX * imageWidth
            let y = (1.0 - bbox.maxY) * imageHeight
            let w = bbox.width * imageWidth
            let h = bbox.height * imageHeight
            guard x.isFinite, y.isFinite, w.isFinite, h.isFinite,
                  w >= 14, w <= 140, h >= 14, h <= 140 else {
                return nil
            }
            return DetectedUIElement(
                boxInImagePixels: CGRect(x: x, y: y, width: w, height: h),
                confidence: observation.confidence,
                label: "icon",
                source: .visionContour
            )
        }

        return VisualElementNMS.suppress(raw, maxResults: 32)
    }

    private static func runSuite8ANEIconAndSpeculativeRouting() -> Suite8Result {
        var checks: [CheckResult] = []

        // 1. s8_vision_ane_icon_detection — On-Device Apple Vision ANE Icon Toolbar Detection Latency
        var detectedCount = 0
        var warmMs = 0.0
        var imageCreated = false
        if let toolbarImage = makeSyntheticToolbarCGImage(width: 1280, height: 800) {
            imageCreated = true
            _ = detectToolbarIconsOnANE(on: toolbarImage) // Warm-up
            let t0 = DispatchTime.now().uptimeNanoseconds
            let detections = detectToolbarIconsOnANE(on: toolbarImage) // Timed
            let t1 = DispatchTime.now().uptimeNanoseconds
            warmMs = Double(t1 - t0) / 1_000_000.0
            detectedCount = detections.count
        }
        let aneIconDetectPassed = imageCreated && detectedCount >= 4 && warmMs <= 120.0
        checks.append(CheckResult(
            id: "s8_vision_ane_icon_detection",
            name: "On-device Apple Vision ANE toolbar icon detection latency",
            passed: aneIconDetectPassed,
            detail: String(
                format: "detected=%d/6 warm_ms=%.2fms (limit<=120.0ms, studio_vram=0)",
                detectedCount,
                warmMs
            )
        ))

        // 2. s8_nms_and_ax_fusion — IoU/NMS Deduplication & ComputerUseRefIndex AX + Icon Fusion
        let existingAX: [AXIndexedElement] = [
            AXIndexedElement(ref: "e1", role: "AXButton", label: "Back", frame: CGRect(x: 20, y: 48, width: 40, height: 40), canPress: true),
            AXIndexedElement(ref: "e2", role: "AXButton", label: "Forward", frame: CGRect(x: 70, y: 48, width: 40, height: 40), canPress: true),
            AXIndexedElement(ref: "e3", role: "AXButton", label: "Reload", frame: CGRect(x: 120, y: 48, width: 40, height: 40), canPress: true),
            AXIndexedElement(ref: "e4", role: "AXButton", label: "Home", frame: CGRect(x: 170, y: 48, width: 40, height: 40), canPress: true),
        ]

        let axOverlap1 = DetectedUIElement(
            boxInImagePixels: CGRect(x: 22, y: 49, width: 40, height: 40),
            confidence: 0.94,
            label: "",
            source: .visionContour
        )
        let axOverlap2 = DetectedUIElement(
            boxInImagePixels: CGRect(x: 72, y: 49, width: 40, height: 40),
            confidence: 0.91,
            label: "icon",
            source: .visionContour
        )
        let toolbarIcon1 = DetectedUIElement(
            boxInImagePixels: CGRect(x: 260, y: 48, width: 40, height: 40),
            confidence: 0.96,
            label: "",
            source: .visionContour
        )
        let dupIcon1A = DetectedUIElement(
            boxInImagePixels: CGRect(x: 261, y: 49, width: 40, height: 40),
            confidence: 0.88,
            label: "",
            source: .visionContour
        )
        let dupIcon1B = DetectedUIElement(
            boxInImagePixels: CGRect(x: 262, y: 49, width: 40, height: 40),
            confidence: 0.82,
            label: "",
            source: .visionContour
        )
        let toolbarIcon2 = DetectedUIElement(
            boxInImagePixels: CGRect(x: 340, y: 48, width: 40, height: 40),
            confidence: 0.92,
            label: "",
            source: .visionContour
        )
        let toolbarIcon3 = DetectedUIElement(
            boxInImagePixels: CGRect(x: 420, y: 48, width: 40, height: 40),
            confidence: 0.90,
            label: "icon",
            source: .visionContour
        )
        let exportToolbarIcon = DetectedUIElement(
            boxInImagePixels: CGRect(x: 500, y: 48, width: 40, height: 40),
            confidence: 0.93,
            label: "",
            source: .visionContour
        )

        let rawDetections: [DetectedUIElement] = [
            axOverlap1,
            axOverlap2,
            toolbarIcon1,
            dupIcon1A,
            dupIcon1B,
            toolbarIcon2,
            toolbarIcon3,
            exportToolbarIcon,
        ]
        let exportOCR = OCRTextBox(
            text: "Export",
            rectInImagePixels: CGRect(x: 496, y: 94, width: 48, height: 16)
        )

        let dupIoUOk = VisualElementNMS.iou(dupIcon1A.boxInImagePixels, toolbarIcon1.boxInImagePixels) >= 0.70
            && VisualElementNMS.iou(dupIcon1B.boxInImagePixels, toolbarIcon1.boxInImagePixels) >= 0.70
        let axOverlapIoUOk = VisualElementNMS.iou(axOverlap1.boxInImagePixels, existingAX[0].frame) >= 0.55
            && VisualElementNMS.iou(axOverlap2.boxInImagePixels, existingAX[1].frame) >= 0.55

        let fused = VisualElementFusion.mergeIntoRefIndex(
            axElements: existingAX,
            detections: rawDetections,
            ocrBoxes: [exportOCR],
            imageToCGTransform: { $0 }
        )

        let addedIcons = Array(fused.dropFirst(existingAX.count))
        let refsSequential = addedIcons.map(\.ref) == ["e5", "e6", "e7", "e8"]
        let rolesValid = addedIcons.allSatisfy { $0.role == VisualElementFusion.visualIconRole }
        let enrichedExportIcon = addedIcons.first { $0.label.localizedCaseInsensitiveContains("Export") }
        let top3ExportCandidates = DriveFastChoiceSelector.shortlistCandidates(
            task: "click export icon",
            elements: fused,
            maxCount: 3
        )
        let exportInTop3 = enrichedExportIcon.map { icon in
            top3ExportCandidates.contains(where: { $0.ref == icon.ref })
        } ?? false

        let fusionPassed = rawDetections.count == 8
            && dupIoUOk
            && axOverlapIoUOk
            && fused.count == 8
            && refsSequential
            && rolesValid
            && enrichedExportIcon != nil
            && exportInTop3

        checks.append(CheckResult(
            id: "s8_nms_and_ax_fusion",
            name: "IoU/NMS deduplication & ComputerUseRefIndex AX + icon fusion",
            passed: fusionPassed,
            detail: "fused=\(fused.count)/8 refs=\(addedIcons.map(\.ref).joined(separator: ",")) export_label=\"\(enrichedExportIcon?.label ?? "nil")\" top3=\(top3ExportCandidates.map(\.ref).joined(separator: ","))"
        ))

        // 3. s8_speculative_intent_routing — Partial-Transcript Speculative Pre-Scoring & Strict Safety Invariants
        var tree150: [AXIndexedElement] = []
        tree150.reserveCapacity(150)
        for idx in 1...150 {
            let ref = "e\(idx)"
            let frame = CGRect(
                x: CGFloat((idx % 10) * 110 + 20),
                y: CGFloat((idx / 10) * 44 + 80),
                width: 96,
                height: 32
            )
            if idx == 146 {
                tree150.append(AXIndexedElement(
                    ref: ref,
                    role: "AXSecureTextField",
                    label: "Password",
                    frame: frame,
                    canPress: false,
                    canSetValue: true,
                    isSecure: true
                ))
            } else if idx == 147 {
                tree150.append(AXIndexedElement(
                    ref: ref,
                    role: "AXButton",
                    label: "Export PDF",
                    frame: frame,
                    canPress: true,
                    canSetValue: false,
                    isSecure: false
                ))
            } else {
                tree150.append(AXIndexedElement(
                    ref: ref,
                    role: "AXButton",
                    label: "Control \(idx)",
                    frame: frame,
                    canPress: true,
                    canSetValue: false,
                    isSecure: false
                ))
            }
        }

        let capturedAtNs: UInt64 = 1_000_000_000
        let routerContext = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )
        let snapshot = SpeculativeIntentRouter.evaluate(
            partialTranscript: "click the Export PDF button",
            context: routerContext,
            elements: tree150,
            capturedAtNanoseconds: capturedAtNs
        )

        var speculativeEvalMs = 0.0
        var speculativePassed = false
        var speculativeDetail = "snapshot=nil"
        if let snapshot {
            speculativeEvalMs = snapshot.evaluationLatencyMs
            let noExec = (snapshot.mayExecuteActions == false)
            let needsDrive = (snapshot.likelyNeedsDrive == true)
            let e147InTop3 = snapshot.shortlistedElements.prefix(3).contains(where: { $0.ref == "e147" })
            let e146Excluded = !snapshot.shortlistedElements.contains(where: { $0.ref == "e146" || $0.isSecure })

            let reuseMatch = SpeculativeIntentRouter.canReuseShortlist(
                snapshot: snapshot,
                finalTranscript: "click the Export PDF button",
                nowNanoseconds: capturedAtNs + 1_000_000_000
            )
            let expiredOffsetNs = UInt64((SpeculativeIntentRouter.maxReuseAgeSeconds + 1.0) * 1_000_000_000)
            let reuseExpired = SpeculativeIntentRouter.canReuseShortlist(
                snapshot: snapshot,
                finalTranscript: "click the Export PDF button",
                nowNanoseconds: capturedAtNs + expiredOffsetNs
            )
            let reuseAddedTokens = SpeculativeIntentRouter.canReuseShortlist(
                snapshot: snapshot,
                finalTranscript: "click the Export PDF button now download",
                nowNanoseconds: capturedAtNs + 1_000_000_000
            )
            let reuseReversal = SpeculativeIntentRouter.canReuseShortlist(
                snapshot: snapshot,
                finalTranscript: "wait no click cancel",
                nowNanoseconds: capturedAtNs + 1_000_000_000
            )
            let withinLatencyBudget = speculativeEvalMs < 15.0

            speculativePassed = noExec
                && needsDrive
                && e147InTop3
                && e146Excluded
                && reuseMatch
                && !reuseExpired
                && !reuseAddedTokens
                && !reuseReversal
                && withinLatencyBudget

            speculativeDetail = String(
                format: "mayExec=%@ drive=%@ e147_top3=%@ e146_excluded=%@ reuse=(match:%@,exp:%@,add:%@,rev:%@) eval=%.2fms",
                noExec ? "false" : "true",
                needsDrive ? "true" : "false",
                e147InTop3 ? "true" : "false",
                e146Excluded ? "true" : "false",
                reuseMatch ? "true" : "false",
                reuseExpired ? "true" : "false",
                reuseAddedTokens ? "true" : "false",
                reuseReversal ? "true" : "false",
                speculativeEvalMs
            )
        }

        checks.append(CheckResult(
            id: "s8_speculative_intent_routing",
            name: "Partial-transcript speculative pre-scoring & safety invariants",
            passed: speculativePassed,
            detail: speculativeDetail
        ))

        let passed = checks.filter(\.passed).count
        return Suite8Result(
            checks: checks,
            passed: passed,
            total: checks.count,
            aneIconDetectMs: warmMs,
            aneIconsDetected: detectedCount,
            aneIconDetectPassed: aneIconDetectPassed,
            speculativeEvalMs: speculativeEvalMs
        )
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
