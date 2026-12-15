import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class CUAGroundingAndResilienceTests: XCTestCase {

    // MARK: - 1. LocalModels, SelectionContext & Normalized 0...1000 Prompts

    func testHoloAndQwen36DetectionAndDedicatedGrounding() {
        XCTAssertTrue(LocalModels.looksLikeVisionModelId("Holo-3.1-35B-A3B-MLX-4bit"))
        XCTAssertTrue(LocalModels.looksLikeVisionModelId("Holo2-7B"))
        XCTAssertTrue(LocalModels.looksLikeVisionModelId("Qwen3.6-32B-Instruct"))
        XCTAssertFalse(LocalModels.looksLikeVisionModelId("llama-3.3-70b-instruct"))

        for modelId in ["Holo-3.1-35B-A3B-MLX-4bit", "Holo2-7B", "Holo3-35B", "gemma-4-e4b-it", "gemma4-31b"] {
            XCTAssertTrue(LocalModels.usesNormalized1000PointingCoordinates(modelId), modelId)
        }
        for modelId in ["Qwen4-35B-A3B-oQ8e", "Qwen3.5-VL-7B", "qwen2.5-vl-7b"] {
            XCTAssertFalse(LocalModels.usesNormalized1000PointingCoordinates(modelId), modelId)
        }

        for modelId in [
            "Holo-3.1-35B-A3B-MLX-4bit",
            "UI-TARS-1.5-7B",
            "OS-Atlas-Pro-7B",
            "UGround-V1-7B",
            "ShowUI-2B",
            "Aria-UI",
            "GTA1-7B",
        ] {
            XCTAssertTrue(LocalModels.isDedicatedGroundingModel(modelId), modelId)
        }
        XCTAssertFalse(LocalModels.isDedicatedGroundingModel("gemma-4-e4b-it"))
        XCTAssertFalse(LocalModels.isDedicatedGroundingModel("Qwen4-35B-A3B-oQ8e"))
    }

    func testSelectionContextRanksHolo31CleanlyAcrossStudioAndPi() {
        let studioModels = [
            InferenceModelDescriptor(id: "Holo2-7B", name: "Holo2-7B", backend: .studioBroker, supportsVision: true),
            InferenceModelDescriptor(id: "Holo-3.1-35B-A3B-MLX-4bit", name: "Holo-3.1-35B-A3B-MLX-4bit", backend: .studioBroker, supportsVision: true),
            InferenceModelDescriptor(id: "Qwen3.5-VL-7B", name: "Qwen3.5-VL-7B", backend: .studioBroker, supportsVision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .grounding, in: studioModels, backend: .studioBroker)?.id,
            "Holo-3.1-35B-A3B-MLX-4bit"
        )

        let piModels = [
            InferenceModelDescriptor(id: "gemma-4-31b", name: "gemma-4-31b", backend: .piT3, supportsVision: true),
            InferenceModelDescriptor(id: "Holo-3.1-35B-A3B", name: "Holo-3.1-35B-A3B", backend: .piT3, supportsVision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .grounding, in: piModels, backend: .piT3)?.id,
            "Holo-3.1-35B-A3B"
        )
    }

    func testTurnPromptPlannerUsesNormalized1000PromptForHoloAndKeepsPixelPromptForQwen() {
        let fakeJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])

        let holoPoint = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "where is the save button",
                wantsPointing: true,
                screenshotImageData: fakeJPEG,
                screenshotWidthInPixels: 2880,
                screenshotHeightInPixels: 1800,
                modelId: "Holo-3.1-35B-A3B-MLX-4bit"
            )
        )
        XCTAssertTrue(holoPoint.messages[0].content.contains("0 to 1000"))
        XCTAssertFalse(holoPoint.messages[0].content.contains("2880x1800"))

        let qwenPoint = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "where is the save button",
                wantsPointing: true,
                screenshotImageData: fakeJPEG,
                screenshotWidthInPixels: 2880,
                screenshotHeightInPixels: 1800,
                modelId: "Qwen4-35B-A3B-oQ8e"
            )
        )
        XCTAssertTrue(qwenPoint.messages[0].content.contains("2880x1800"))
        XCTAssertFalse(qwenPoint.messages[0].content.contains("0 to 1000"))
    }

    // MARK: - 2. PointingTag Fallbacks & Retina Rescaling

    func testPointingTagFallbacksForHoloJSONXMLClickAndPoint() {
        let jsonXY = PointingTagParser.parse(from: #"Click Save. {"x": 512, "y": 340, "label": "Save"}"#)
        XCTAssertEqual(jsonXY.centerInImagePixels, CGPoint(x: 512, y: 340))
        XCTAssertEqual(jsonXY.label, "Save")
        XCTAssertEqual(jsonXY.spokenText, "Click Save.")

        let jsonPoint = PointingTagParser.parse(from: #"Here it is {"point": [512, 340]}"#)
        XCTAssertEqual(jsonPoint.centerInImagePixels, CGPoint(x: 512, y: 340))
        XCTAssertEqual(jsonPoint.spokenText, "Here it is")

        let jsonCoord = PointingTagParser.parse(from: #"{"coordinate": [400, 200, 600, 400]}"#)
        XCTAssertEqual(jsonCoord.centerInImagePixels, CGPoint(x: 500, y: 300))
        XCTAssertEqual(jsonCoord.boundingBoxInImagePixels, CGRect(x: 400, y: 200, width: 200, height: 200))
        XCTAssertEqual(jsonCoord.spokenText, "")

        let xmlReply = "Clicking the button. <tool_call><function=click><parameter=x>512</parameter><parameter=y>340</parameter></function></tool_call>"
        let xmlTag = PointingTagParser.parse(from: xmlReply)
        XCTAssertEqual(xmlTag.centerInImagePixels, CGPoint(x: 512, y: 340))
        XCTAssertEqual(xmlTag.spokenText, "Clicking the button.")

        let clickFn = PointingTagParser.parse(from: "Top right corner. Click(750, 600)")
        XCTAssertEqual(clickFn.centerInImagePixels, CGPoint(x: 750, y: 600))
        XCTAssertEqual(clickFn.spokenText, "Top right corner.")

        let pointTag = PointingTagParser.parse(from: "Look here <point>512 340</point>")
        XCTAssertEqual(pointTag.centerInImagePixels, CGPoint(x: 512, y: 340))
        XCTAssertEqual(pointTag.spokenText, "Look here")

        // Verify Retina 2880x1800 rescaling for Holo (750, 600) -> (2160, 1080)
        let scaled = PointingTagParser.rescaledIfNeeded(
            clickFn,
            modelId: "Holo-3.1-35B-A3B-MLX-4bit",
            imageWidth: 2880,
            imageHeight: 1800
        )
        XCTAssertEqual(scaled.centerInImagePixels, CGPoint(x: 2160, y: 1080))
    }

    // MARK: - 3. ActionAdapter Rich Actions, XML, Direct Tools, BBox, Batch, Submit & Feedback

    func testActionAdapterXMLDirectToolBBoxAndRichActions() throws {
        // XML tool call
        let xml = "<tool_call><function=click><parameter=x>512</parameter><parameter=y>340</parameter><parameter=label>OK</parameter></function></tool_call>"
        XCTAssertEqual(try ActionAdapter.parse(xml).get(), .click(x: 512, y: 340, label: "OK"))

        // Multiple XML tool calls -> batch
        let multiXML = """
        <tool_call><function=click><parameter=x>100</parameter><parameter=y>200</parameter></function></tool_call>
        <tool_call><function=double_click><parameter=x>300</parameter><parameter=y>400</parameter><parameter=label>File</parameter></function></tool_call>
        <tool_call><function=right_click><parameter=x>500</parameter><parameter=y>600</parameter><parameter=label>Row</parameter></function></tool_call>
        """
        let parsedMultiXML = try ActionAdapter.parseReply(multiXML).get()
        XCTAssertEqual(parsedMultiXML.actionCount, 3)
        XCTAssertEqual(parsedMultiXML.actions, [
            .click(x: 100, y: 200, label: ""),
            .doubleClick(x: 300, y: 400, label: "File"),
            .rightClick(x: 500, y: 600, label: "Row"),
        ])

        // Direct tool name
        let direct = #"{"name":"right_click","arguments":{"x":512,"y":340,"label":"Row"}}"#
        XCTAssertEqual(try ActionAdapter.parse(direct).get(), .rightClick(x: 512, y: 340, label: "Row"))

        // 4-element bbox -> center
        let bbox = #"{"action":"click","coordinate":[400,200,600,400],"label":"Box"}"#
        XCTAssertEqual(try ActionAdapter.parse(bbox).get(), .click(x: 500, y: 300, label: "Box"))

        // Targeted scroll vs plain scroll
        let targetedScroll = #"{"action":"scroll","direction":"down","amount":4,"ref":"e4","x":600,"y":400}"#
        XCTAssertEqual(
            try ActionAdapter.parse(targetedScroll).get(),
            .scrollAt(direction: .down, amount: 4, ref: "e4", x: 600, y: 400)
        )
        let plainScroll = #"{"action":"scroll","direction":"down","amount":4}"#
        XCTAssertEqual(try ActionAdapter.parse(plainScroll).get(), .scroll(direction: .down, amount: 4))

        // submit: true expands to [typeAction, .key("return")]
        let submitTypeRef = #"{"action":"type_ref","ref":"e2","text":"swift","into":"Search","submit":true}"#
        let parsedSubmit = try ActionAdapter.parseReply(submitTypeRef).get()
        XCTAssertEqual(parsedSubmit.actions, [
            .typeRef(ref: "e2", text: "swift", into: "Search"),
            .key(combo: "return"),
        ])
        XCTAssertEqual(parsedSubmit.actionCount, 2)
    }

    func testActionAdapterBatchCappingAndThoughtAndFeedback() throws {
        let items = (1...8).map { i in #"{"action":"wait","seconds":\#(i)}"# }.joined(separator: ",")
        let payload = #"{"thought":"run multiple steps","actions":[\#(items)]}"#
        let parsed = try ActionAdapter.parseReply(payload).get()
        XCTAssertEqual(parsed.thought, "run multiple steps")
        XCTAssertEqual(parsed.actionCount, ActionAdapter.maxBatchActions)
        XCTAssertEqual(parsed.actions.count, 6)
        XCTAssertEqual(parsed.extraActionsCount, 2)

        // Refused channel inside batch fails entire reply
        let badBatch = #"{"actions":[{"action":"wait","seconds":1},{"name":"bash","arguments":{"command":"ls"}}]}"#
        if case .failure(.refusedChannel) = ActionAdapter.parseReply(badBatch) {
            // expected
        } else {
            XCTFail("Expected refusedChannel for bash inside batch")
        }

        // Specific ParseError.modelFeedback messages
        XCTAssertTrue(ParseError.coordinateOutOfRange.modelFeedback.contains("0...1000"))
        XCTAssertTrue(ParseError.unknownAction("triple_click").modelFeedback.contains("triple_click"))
        XCTAssertTrue(ParseError.malformed("direction").modelFeedback.contains("direction"))
        XCTAssertTrue(ParseError.refusedChannel("bash").modelFeedback.contains("bash"))
        XCTAssertTrue(ParseError.noAction.modelFeedback.contains("JSON"))
    }

    // MARK: - 4. AgentLoop Batching, Mid-Batch SendGuard Halt & LoopGuard

    @MainActor
    private final class BatchTestWorld: AgentWorld {
        var clock = 0.0
        var replies: [String] = []
        var targetsByRef: [String: AgentTarget] = [:]
        var consentPolicy: (AgentCard) -> ConsentAnswer? = { _ in .yes }
        var executeEffect: (AgentAction) -> ActionEffect = { _ in .confirmed }
        var interruptAfterExecutedCount: Int?
        var summary = "[e1] button \"Compose\"\n[e2] text field \"To\"\n[e5] button \"Send\""

        var modelCalls: [[String]] = []
        var executed: [AgentAction] = []
        var cards: [AgentCard] = []

        func observe() async -> Observation {
            Observation(
                jpeg: Data(),
                pixelWidth: 0,
                pixelHeight: 0,
                frontAppName: "Google Chrome",
                frontBundleID: "com.google.Chrome",
                pageHost: "mail.google.com",
                accessibilitySummary: summary
            )
        }

        func askModel(system: String, history: [String], observation: Observation) async -> String {
            clock += 0.2
            let idx = min(modelCalls.count, max(replies.count - 1, 0))
            modelCalls.append(history)
            return replies[idx]
        }

        func target(for action: AgentAction) async -> AgentTarget? {
            switch action {
            case .clickRef(let ref, _), .typeRef(let ref, _, _):
                return targetsByRef[ref]
            default:
                return nil
            }
        }

        func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
            executed.append(action)
            return executeEffect(action)
        }

        func readBack(_ target: AgentTarget) async -> AgentTarget? { target }
        func consent(card: AgentCard) async -> ConsentAnswer? {
            cards.append(card)
            return consentPolicy(card)
        }
        func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool { false }
        func announce(_ line: String, kind: AnnouncementKind) async {}
        func interrupted() -> Bool {
            if let limit = interruptAfterExecutedCount {
                return executed.count >= limit
            }
            return false
        }
        func now() -> Double { clock }
        func record(_ record: StepRecord) {}
    }

    @MainActor
    func testAgentLoopBatchMidBatchSendGuardHaltAndSpecificErrorFeedback() async {
        // Mid-batch SendGuard halt
        let world = BatchTestWorld()
        world.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 10, y: 10, width: 80, height: 30)),
            "e5": AgentTarget(role: "AXButton", label: "Send", frame: CGRect(x: 10, y: 60, width: 80, height: 30)),
            "e2": AgentTarget(role: "AXTextField", label: "To", frame: CGRect(x: 10, y: 110, width: 200, height: 28)),
        ]
        world.consentPolicy = { card in
            card.reason.contains("send") ? .no : .yes
        }
        world.replies = [
            #"{"actions":[{"action":"click_ref","ref":"e1","label":"Compose"},{"action":"click_ref","ref":"e5","label":"Send"},{"action":"type_ref","ref":"e2","text":"hi","into":"To"}]}"#,
        ]

        let end = await AgentLoop(world: world, caps: .drive).run(
            task: "compose email on mail.google.com",
            taskHost: "mail.google.com"
        )
        XCTAssertEqual(end, .declined)
        XCTAssertEqual(world.executed, [.clickRef(ref: "e1", label: "Compose")])
        XCTAssertTrue(world.cards.contains { $0.action == .clickRef(ref: "e5", label: "Send") })

        // Specific coordinate out-of-range feedback in history
        let errWorld = BatchTestWorld()
        errWorld.replies = [
            #"{"action":"click","x":1500,"y":200,"label":"Bad"}"#,
            #"{"action":"done","summary":"fixed"}"#,
        ]
        let errEnd = await AgentLoop(world: errWorld, caps: .drive).run(task: "test recovery")
        XCTAssertEqual(errEnd, .done("fixed"))
        XCTAssertEqual(errWorld.modelCalls.count, 2)
        XCTAssertTrue(errWorld.modelCalls[1].last?.contains("0...1000") == true)
    }

    @MainActor
    func testAgentLoopBatchStopsOnUnconfirmedEffectOrMissingSubsequentRef() async {
        let world = BatchTestWorld()
        world.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 10, y: 10, width: 80, height: 30)),
            // e9 intentionally missing
        ]
        world.replies = [
            #"{"actions":[{"action":"click_ref","ref":"e1","label":"Compose"},{"action":"click_ref","ref":"e9","label":"Missing"}]}"#,
            #"{"action":"done","summary":"stopped cleanly"}"#,
        ]
        let end = await AgentLoop(world: world, caps: .drive).run(task: "compose", taskHost: "mail.google.com")
        XCTAssertEqual(end, .done("stopped cleanly"))
        XCTAssertEqual(world.executed, [.clickRef(ref: "e1", label: "Compose")])
    }

    // MARK: - 5. DriveLoopGuard & Diff Normalization

    func testDriveLoopGuardNormalizationAndDiffSummary() {
        let s1 = "[e1] button \"Compose\"\n[e2] static text \"12:01:45 PM\"\n[e3] static text \"Ticket [e42]\""
        let s2 = "[e2] button \"Compose\"\n[e3] static text \"12:02:00 PM\"\n[e4] static text \"Ticket [e42]\""
        let norm1 = DriveLoopGuard.normalizeScreenSignature(s1)
        let norm2 = DriveLoopGuard.normalizeScreenSignature(s2)
        XCTAssertEqual(norm1, norm2)
        XCTAssertTrue(norm1.contains("\"Ticket [e42]\""))
        XCTAssertTrue(norm1.contains("\"##:##\""))

        let prev = [
            AXIndexedElement(ref: "e1", role: "AXButton", label: "Refresh", frame: .zero, canPress: true),
            AXIndexedElement(ref: "e2", role: "AXStaticText", label: "Last synced 12:01", frame: .zero),
        ]
        let curr = [
            AXIndexedElement(ref: "e2", role: "AXButton", label: "Refresh", frame: .zero, canPress: true),
            AXIndexedElement(ref: "e3", role: "AXStaticText", label: "Last synced 12:02", frame: .zero),
        ]
        let diff = ComputerUseRefFormatter.diffSummary(previous: prev, current: curr, maxCharacters: 500)
        XCTAssertTrue(diff.contains("changes since last step: none"), diff)
    }

    func testDriveLoopGuardDetectsStuckRepeatCyclesAndEmptyScroll() {
        // (a) Stuck repeat -> hint at 3, stop at 4
        var stuckGuard = DriveLoopGuard(stuckRepeatLimit: 3, scopedClickLimit: 3, emptyScrollLimit: 2)
        let clickA = AgentAction.click(x: 100, y: 200, label: "Next")
        XCTAssertEqual(stuckGuard.record(action: clickA, screenSignature: "[e1] 12:01", effect: .confirmed), .none)
        XCTAssertEqual(stuckGuard.record(action: clickA, screenSignature: "[e1] 12:02", effect: .confirmed), .none)
        if case .hint = stuckGuard.record(action: clickA, screenSignature: "[e1] 12:03", effect: .confirmed) {} else {
            XCTFail("Expected .hint on 3rd repeat")
        }
        if case .stop = stuckGuard.record(action: clickA, screenSignature: "[e1] 12:04", effect: .confirmed) {} else {
            XCTFail("Expected .stop on 4th repeat")
        }

        // (b) 3-step cycle A->B->C->A->B->C -> .hint
        var cycleGuard = DriveLoopGuard()
        let a = AgentAction.key(combo: "tab")
        let b = AgentAction.key(combo: "space")
        let c = AgentAction.key(combo: "esc")
        XCTAssertEqual(cycleGuard.record(action: a, screenSignature: "S1", effect: .confirmed), .none)
        XCTAssertEqual(cycleGuard.record(action: b, screenSignature: "S2", effect: .confirmed), .none)
        XCTAssertEqual(cycleGuard.record(action: c, screenSignature: "S3", effect: .confirmed), .none)
        XCTAssertEqual(cycleGuard.record(action: a, screenSignature: "S1", effect: .confirmed), .none)
        XCTAssertEqual(cycleGuard.record(action: b, screenSignature: "S2", effect: .confirmed), .none)
        if case .hint = cycleGuard.record(action: c, screenSignature: "S3", effect: .confirmed) {} else {
            XCTFail("Expected .hint on 3-step cycle")
        }

        // (c) Empty scroll -> .hint suggesting reverse direction
        var scrollGuard = DriveLoopGuard(emptyScrollLimit: 2)
        let down = AgentAction.scroll(direction: .down, amount: 3)
        XCTAssertEqual(scrollGuard.record(action: down, screenSignature: "SamePage", effect: .confirmed), .none)
        if case .hint(let msg) = scrollGuard.record(action: down, screenSignature: "SamePage", effect: .confirmed) {
            XCTAssertTrue(msg.lowercased().contains("up"), msg)
        } else {
            XCTFail("Expected .hint on 2nd empty scroll")
        }
    }

    // MARK: - 6. CropZoomGeometry

    func testCropZoomGeometryStrideAlignmentClampingAndRetinaRemap() {
        let retina = CGSize(width: 2880, height: 1800)

        // Centered target (750, 600) -> pixel (2160, 1080)
        let rect = CropZoomGeometry.computeCropRect(around: CGPoint(x: 750, y: 600), imageSize: retina)
        XCTAssertEqual(Int(rect.width) % 32, 0)
        XCTAssertEqual(Int(rect.height) % 32, 0)
        XCTAssertGreaterThanOrEqual(rect.minX, 0)
        XCTAssertGreaterThanOrEqual(rect.minY, 0)
        XCTAssertLessThanOrEqual(rect.maxX, retina.width)
        XCTAssertLessThanOrEqual(rect.maxY, retina.height)

        let remappedCenter = CropZoomGeometry.remapPoint(
            cropNormalizedPoint: CGPoint(x: 500, y: 500),
            cropRect: rect,
            fullImageSize: retina
        )
        XCTAssertEqual(remappedCenter.pixelPoint.x, 2160, accuracy: 1.0)
        XCTAssertEqual(remappedCenter.pixelPoint.y, 1080, accuracy: 1.0)
        XCTAssertEqual(remappedCenter.normalizedPoint.x, 750, accuracy: 0.5)
        XCTAssertEqual(remappedCenter.normalizedPoint.y, 600, accuracy: 0.5)

        // Edge clamping at top-left and bottom-right
        let topLeft = CropZoomGeometry.computeCropRect(around: .zero, imageSize: retina)
        XCTAssertEqual(topLeft.origin, .zero)
        let bottomRight = CropZoomGeometry.computeCropRect(around: CGPoint(x: 1000, y: 1000), imageSize: retina)
        XCTAssertEqual(bottomRight.maxX, retina.width)
        XCTAssertEqual(bottomRight.maxY, retina.height)

        // Pixel remap directly
        let remappedPx = CropZoomGeometry.remapPixelPoint(
            cropPixelPoint: CGPoint(x: 100, y: 50),
            cropRect: CGRect(x: 200, y: 100, width: 512, height: 512),
            fullImageSize: CGSize(width: 2000, height: 1000)
        )
        XCTAssertEqual(remappedPx.pixelPoint, CGPoint(x: 300, y: 150))
        XCTAssertEqual(remappedPx.normalizedPoint.x, 150, accuracy: 0.001)
        XCTAssertEqual(remappedPx.normalizedPoint.y, 150, accuracy: 0.001)
    }

    // MARK: - 7. InputInterlock Sensitivity Presets

    func testInputInterlockSensitivityPresets() {
        XCTAssertEqual(InterlockSensitivity.sensitive.mouseMoveStopPoints, 5)
        XCTAssertEqual(InterlockSensitivity.standard.mouseMoveStopPoints, 12)
        XCTAssertEqual(InterlockSensitivity.driftTolerant.mouseMoveStopPoints, 16)

        XCTAssertEqual(InterlockSensitivity.sensitive.cumulativeDriftCapPoints, 12)
        XCTAssertEqual(InterlockSensitivity.standard.cumulativeDriftCapPoints, 24)
        XCTAssertEqual(InterlockSensitivity.driftTolerant.cumulativeDriftCapPoints, 64)

        XCTAssertFalse(InputInterlock.shouldStop(mouseTravel: 4.9, sensitivity: .sensitive))
        XCTAssertTrue(InputInterlock.shouldStop(mouseTravel: 5.0, sensitivity: .sensitive))
        XCTAssertFalse(InputInterlock.shouldStop(mouseTravel: 15.0, sensitivity: .driftTolerant))
        XCTAssertTrue(InputInterlock.shouldStop(mouseTravel: 16.0, sensitivity: .driftTolerant))

        XCTAssertFalse(InputInterlock.shouldStop(stepTravel: 3, cumulativeTravel: 23.9, sensitivity: .standard))
        XCTAssertTrue(InputInterlock.shouldStop(stepTravel: 3, cumulativeTravel: 24.0, sensitivity: .standard))
        XCTAssertFalse(InputInterlock.shouldStop(stepTravel: 3, cumulativeTravel: 63.9, sensitivity: .driftTolerant))
        XCTAssertTrue(InputInterlock.shouldStop(stepTravel: 3, cumulativeTravel: 64.0, sensitivity: .driftTolerant))
    }

    // MARK: - 8. OpenAICompatClient SSE tool_calls & NoRedirectDelegate

    func testOpenAICompatClientSSEToolCallsAssemblyAndActionAdapterIntegration() throws {
        let lines = [
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1","type":"function","function":{"name":"click","arguments":""}}]}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\"x\":512"}}]}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"function":{"arguments":",\"y\":340,\"label\":\"Save\"}"}}]}}]}"#,
            #"data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":1,"id":"call_2","type":"function","function":{"name":"wait","arguments":"{\"seconds\":1}"}}]}}]}"#,
            "data: [DONE]",
        ]

        let assembled = OpenAICompatClient.assembleSSEStream(lines: lines)
        let parsed = try ActionAdapter.parseReply(assembled).get()
        XCTAssertEqual(parsed.actions, [
            .click(x: 512, y: 340, label: "Save"),
            .wait(seconds: 1),
        ])
    }

    func testNoRedirectDelegateRejectsRedirection() {
        let delegate = NoRedirectDelegate()
        let exp = expectation(description: "redirect rejected")
        let url = URL(string: "http://127.0.0.1:8895/v1/models")!
        let redirectURL = URL(string: "https://evil.example.com/")!
        let response = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: nil)!
        let task = URLSession.shared.dataTask(with: url)

        delegate.urlSession(
            URLSession.shared,
            task: task,
            willPerformHTTPRedirection: response,
            newRequest: URLRequest(url: redirectURL)
        ) { nextRequest in
            XCTAssertNil(nextRequest)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 1.0)
        task.cancel()
    }
}
