import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class TextGroundingTests: XCTestCase {
    private let fullScreenshotJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22, 0x33])

    // MARK: - 1. TextGroundingContext.promptBlock formatting, reading order, deduplication & clipping

    func testPromptBlockReturnsNilWhenFilteredInputsAreEmpty() {
        XCTAssertNil(
            TextGroundingContext.promptBlock(
                appName: "Safari",
                imageWidth: 1920,
                imageHeight: 1080,
                axElements: [],
                ocrBoxes: []
            )
        )

        // Whitespace-only labels and OCR text are filtered out completely.
        let emptyAX = [
            TextGroundingAXElement(
                role: "button",
                label: "   \n\t  ",
                centerInImagePixels: CGPoint(x: 100, y: 100),
                frameInImagePixels: CGRect(x: 80, y: 90, width: 40, height: 20)
            )
        ]
        let emptyOCR = [
            OCRTextBox(text: "   ", rectInImagePixels: CGRect(x: 200, y: 200, width: 60, height: 20))
        ]
        XCTAssertNil(
            TextGroundingContext.promptBlock(
                appName: "Safari",
                imageWidth: 1920,
                imageHeight: 1080,
                axElements: emptyAX,
                ocrBoxes: emptyOCR
            )
        )
    }

    func testPromptBlockFormattingReadingOrderAndAXOCRDeduplication() throws {
        // Unordered AX elements across two row bands (18px bands) + a distinct value.
        let axElements = [
            TextGroundingAXElement(
                role: "button",
                label: "Save",
                value: nil,
                centerInImagePixels: CGPoint(x: 1140, y: 82),
                frameInImagePixels: CGRect(x: 1100, y: 68, width: 80, height: 28)
            ),
            TextGroundingAXElement(
                role: "AXTextField",
                label: "Search",
                value: "swift",
                centerInImagePixels: CGPoint(x: 420, y: 78), // same 18px band (72..<90) as Save, further left
                frameInImagePixels: CGRect(x: 300, y: 64, width: 240, height: 28)
            ),
            TextGroundingAXElement(
                role: "button",
                label: "Cancel",
                value: "Cancel", // same as label -> value omitted
                centerInImagePixels: CGPoint(x: 1020, y: 210),
                frameInImagePixels: CGRect(x: 980, y: 196, width: 80, height: 28)
            ),
        ]

        // OCR boxes:
        // - "Save" right on top of AX Save (within 28px) -> deduplicated
        // - "swift" inside AX Search frame (matches value) -> deduplicated
        // - "Settings" far from any AX -> kept
        // - "General" on a lower row -> kept after "Settings"
        // - "Back" on the same 18px band as "Settings", further left -> sorted before "Settings"
        let ocrBoxes = [
            OCRTextBox(text: "Save", rectInImagePixels: CGRect(x: 1120, y: 72, width: 44, height: 20)),
            OCRTextBox(text: "swift", rectInImagePixels: CGRect(x: 340, y: 70, width: 50, height: 16)),
            OCRTextBox(text: "General", rectInImagePixels: CGRect(x: 120, y: 510, width: 80, height: 20)),
            OCRTextBox(text: "Settings", rectInImagePixels: CGRect(x: 112, y: 408, width: 60, height: 20)),
            OCRTextBox(text: "Back", rectInImagePixels: CGRect(x: 20, y: 412, width: 40, height: 20)),
        ]

        let block = try XCTUnwrap(
            TextGroundingContext.promptBlock(
                appName: "System Settings",
                imageWidth: 1920,
                imageHeight: 1080,
                axElements: axElements,
                ocrBoxes: ocrBoxes
            )
        )

        XCTAssertTrue(block.hasPrefix("\(TextGroundingContext.headerMarker) (front app: System Settings, screen 1920x1080 px):"))
        XCTAssertTrue(block.contains("Interactive controls (Accessibility):"))
        XCTAssertTrue(block.contains("Visible text (On-device OCR):"))

        // Exact formatted lines
        XCTAssertTrue(block.contains(#"- text field "Search" [value: "swift"] at (420, 78)"#), block)
        XCTAssertTrue(block.contains(#"- button "Save" at (1140, 82)"#), block)
        XCTAssertTrue(block.contains(#"- button "Cancel" at (1020, 210)"#), block)
        XCTAssertFalse(block.contains(#"[value: "Cancel"]"#))
        XCTAssertTrue(block.contains(#"- "Back" at (40, 422)"#), block)
        XCTAssertTrue(block.contains(#"- "Settings" at (142, 418)"#), block)
        XCTAssertTrue(block.contains(#"- "General" at (160, 520)"#), block)

        // Reading order inside AX section: Search (band 4, x=420) before Save (band 4, x=1140) before Cancel (band 11)
        let searchRange = try XCTUnwrap(block.range(of: #"- text field "Search""#))
        let saveRange = try XCTUnwrap(block.range(of: #"- button "Save""#))
        let cancelRange = try XCTUnwrap(block.range(of: #"- button "Cancel""#))
        XCTAssertLessThan(searchRange.lowerBound, saveRange.lowerBound)
        XCTAssertLessThan(saveRange.lowerBound, cancelRange.lowerBound)

        // Reading order inside OCR section: Back (x=40) before Settings (x=142) in same 18px band, then General (y=520)
        let backRange = try XCTUnwrap(block.range(of: #"- "Back""#))
        let settingsRange = try XCTUnwrap(block.range(of: #"- "Settings""#))
        let generalRange = try XCTUnwrap(block.range(of: #"- "General""#))
        XCTAssertLessThan(backRange.lowerBound, settingsRange.lowerBound)
        XCTAssertLessThan(settingsRange.lowerBound, generalRange.lowerBound)

        // Deduplicated OCR items must NOT appear in the OCR section.
        let ocrSectionRange = try XCTUnwrap(block.range(of: "Visible text (On-device OCR):"))
        let ocrSection = String(block[ocrSectionRange.upperBound...])
        XCTAssertFalse(ocrSection.contains(#""Save""#))
        XCTAssertFalse(ocrSection.contains(#""swift""#))
    }

    func testPromptBlockClipsCleanlyAtMaxCharactersWithoutBreakingCoordinates() throws {
        let axElements: [TextGroundingAXElement] = (0..<25).map { idx in
            let cx = CGFloat(100 + idx * 40)
            let cy = CGFloat(80 + idx * 30)
            return TextGroundingAXElement(
                role: "button",
                label: "Action Button Number \(idx)",
                centerInImagePixels: CGPoint(x: cx, y: cy),
                frameInImagePixels: CGRect(x: cx - 20, y: cy - 10, width: 60, height: 24)
            )
        }
        let ocrBoxes: [OCRTextBox] = (0..<25).map { idx in
            let y = CGFloat(120 + idx * 25)
            return OCRTextBox(
                text: "Label Item \(idx)",
                rectInImagePixels: CGRect(x: 40, y: y, width: 100, height: 18)
            )
        }

        let budget = 290
        let block = try XCTUnwrap(
            TextGroundingContext.promptBlock(
                appName: "Finder",
                imageWidth: 1920,
                imageHeight: 1080,
                axElements: axElements,
                ocrBoxes: ocrBoxes,
                maxCharacters: budget
            )
        )

        XCTAssertLessThanOrEqual(block.count, budget)
        let lines = block.split(separator: "\n", omittingEmptySubsequences: false)
        // Every target line must end cleanly with a closing coordinate parenthesis `)`.
        let itemLines = lines.filter { $0.hasPrefix("- ") }
        XCTAssertFalse(itemLines.isEmpty)
        for line in itemLines {
            XCTAssertTrue(line.hasSuffix(")"), "Line clipped mid-coordinate: \(line)")
        }
    }

    func testPointSystemPromptCoversPointClickAndDrawWithoutMentioningScreenshotOrImage() {
        let pointPrompt = TextGroundingContext.pointSystemPrompt(
            imageWidthInPixels: 1920,
            imageHeightInPixels: 1080,
            performClick: false,
            drawKind: nil
        )
        let clickPrompt = TextGroundingContext.pointSystemPrompt(
            imageWidthInPixels: 1920,
            imageHeightInPixels: 1080,
            performClick: true,
            drawKind: nil
        )
        let circlePrompt = TextGroundingContext.pointSystemPrompt(
            imageWidthInPixels: 1920,
            imageHeightInPixels: 1080,
            performClick: false,
            drawKind: .circle
        )
        let arrowPrompt = TextGroundingContext.pointSystemPrompt(
            imageWidthInPixels: 1920,
            imageHeightInPixels: 1080,
            performClick: false,
            drawKind: .arrow
        )

        for prompt in [pointPrompt, clickPrompt, circlePrompt, arrowPrompt] {
            XCTAssertTrue(prompt.contains("[POINT:x,y:label]"))
            XCTAssertTrue(prompt.contains("1920x1080"))
            XCTAssertFalse(prompt.lowercased().contains("screenshot"), "Zero-image prompt must not mention screenshot")
            XCTAssertFalse(prompt.lowercased().contains("image"), "Zero-image prompt must not mention image")
        }
        XCTAssertTrue(clickPrompt.lowercased().contains("click"))
        XCTAssertTrue(circlePrompt.lowercased().contains("circling"))
        XCTAssertTrue(arrowPrompt.lowercased().contains("arrow"))
    }

    // MARK: - 2. TurnTargetPlanner.decideNoVisionFallback across all 3 backends

    func testDecideNoVisionFallbackAllowsGroundingWhenHasTextGroundingAcrossAllBackends() {
        for backend in InferenceBackend.allCases {
            // Pointing / clicking / point-then-draw with AX+OCR grounding -> answerAsText
            XCTAssertEqual(
                TurnTargetPlanner.decideNoVisionFallback(
                    backend: backend,
                    wantsGrounding: true,
                    wantsSketch: false,
                    hasUsableInk: false,
                    hasSelectedText: false,
                    hasTextGrounding: true
                ),
                .answerAsText(showAppTextNotice: false),
                "Expected text grounding to be allowed on \(backend)"
            )

            // Without text grounding -> refuse accurately
            let refused = TurnTargetPlanner.decideNoVisionFallback(
                backend: backend,
                wantsGrounding: true,
                wantsSketch: false,
                hasUsableInk: false,
                hasSelectedText: false,
                hasTextGrounding: false
            )
            if case .refuse(let message) = refused {
                XCTAssertTrue(message.lowercased().contains("accessibility"), "Expected AX mention in refusal: \(message)")
                XCTAssertTrue(message.lowercased().contains("ocr"), "Expected OCR mention in refusal: \(message)")
            } else {
                XCTFail("Expected .refuse when hasTextGrounding is false on \(backend), got \(refused)")
            }

            // Sketching still refuses even if hasTextGrounding is true
            let refusedSketch = TurnTargetPlanner.decideNoVisionFallback(
                backend: backend,
                wantsGrounding: false,
                wantsSketch: true,
                hasUsableInk: false,
                hasSelectedText: false,
                hasTextGrounding: true
            )
            if case .refuse = refusedSketch {
                // expected
            } else {
                XCTFail("Expected .refuse for sketch on \(backend)")
            }
        }
    }

    // MARK: - 3. TurnPromptPlanner.build for text-only pointing, clicking, and point-then-draw

    func testTurnPromptPlannerBuildsZeroImageAXOCRGroundingForPointClickAndDraw() throws {
        let groundingBlock = try XCTUnwrap(
            TextGroundingContext.promptBlock(
                appName: "Safari",
                imageWidth: 1920,
                imageHeight: 1080,
                axElements: [
                    TextGroundingAXElement(
                        role: "button",
                        label: "Save",
                        centerInImagePixels: CGPoint(x: 1140, y: 82),
                        frameInImagePixels: CGRect(x: 1100, y: 68, width: 80, height: 28)
                    )
                ],
                ocrBoxes: [
                    OCRTextBox(text: "Settings", rectInImagePixels: CGRect(x: 112, y: 408, width: 60, height: 20))
                ]
            )
        )

        // 1) Point (.screenPoint)
        let pointPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "where is the settings button?",
                wantsPointing: true,
                performClick: false,
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "llama-3.3-70b",
                mapleTextOnlyFallbackFromScreen: true,
                baseTurnLabel: "Point",
                textGroundingBlock: groundingBlock
            )
        )
        XCTAssertTrue(pointPlanned.userImages.isEmpty)
        XCTAssertEqual(pointPlanned.turnLabel, "Point→AX+OCR")
        XCTAssertEqual(pointPlanned.messages.count, 2)
        XCTAssertEqual(
            pointPlanned.messages[0].content,
            TextGroundingContext.pointSystemPrompt(
                imageWidthInPixels: 1920,
                imageHeightInPixels: 1080,
                performClick: false,
                drawKind: nil
            )
        )
        XCTAssertTrue(pointPlanned.messages[1].content.contains(TextGroundingContext.headerMarker))
        XCTAssertTrue(TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: pointPlanned.messages))

        // 2) Click (.screenClick)
        let clickPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "click the save button",
                wantsPointing: true,
                performClick: true,
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "llama-3.3-70b",
                mapleTextOnlyFallbackFromScreen: true,
                baseTurnLabel: "Click",
                textGroundingBlock: groundingBlock
            )
        )
        XCTAssertTrue(clickPlanned.userImages.isEmpty)
        XCTAssertEqual(clickPlanned.turnLabel, "Click→AX+OCR")
        XCTAssertEqual(
            clickPlanned.messages[0].content,
            TextGroundingContext.pointSystemPrompt(
                imageWidthInPixels: 1920,
                imageHeightInPixels: 1080,
                performClick: true,
                drawKind: nil
            )
        )
        XCTAssertTrue(clickPlanned.messages[1].content.contains(TextGroundingContext.headerMarker))

        // 3) Point-then-draw mark (wantsDrawing + pointThenDrawKind)
        let drawPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "circle the save button",
                wantsPointing: false,
                performClick: false,
                wantsDrawing: true,
                pointThenDrawKind: .circle,
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "llama-3.3-70b",
                mapleTextOnlyFallbackFromScreen: true,
                baseTurnLabel: "Draw",
                textGroundingBlock: groundingBlock
            )
        )
        XCTAssertTrue(drawPlanned.userImages.isEmpty)
        XCTAssertEqual(drawPlanned.turnLabel, "Draw→AX+OCR")
        XCTAssertEqual(drawPlanned.resolvedPointThenDrawKind, .circle)
        XCTAssertEqual(
            drawPlanned.messages[0].content,
            TextGroundingContext.pointSystemPrompt(
                imageWidthInPixels: 1920,
                imageHeightInPixels: 1080,
                performClick: false,
                drawKind: .circle
            )
        )
        XCTAssertTrue(drawPlanned.messages[1].content.contains(TextGroundingContext.headerMarker))

        // 4) Bengali language instruction is enforced on text-grounded pointing turns.
        let bengaliPointPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "সেটিংস বাটন কোথায়?",
                wantsPointing: true,
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "llama-3.3-70b",
                mapleTextOnlyFallbackFromScreen: true,
                baseTurnLabel: "Point",
                textGroundingBlock: groundingBlock,
                responseLanguage: .bengali
            )
        )
        XCTAssertTrue(bengaliPointPlanned.userImages.isEmpty)
        XCTAssertEqual(bengaliPointPlanned.turnLabel, "Point→AX+OCR")
        let bnInstruction = try XCTUnwrap(SpokenLanguageDetector.responseLanguageInstruction(for: .bengali))
        let bnReminder = try XCTUnwrap(SpokenLanguageDetector.userTurnLanguageReminder(for: .bengali))
        XCTAssertTrue(bengaliPointPlanned.messages[0].content.contains(bnInstruction))
        XCTAssertTrue(bengaliPointPlanned.messages[1].content.contains(bnReminder))

        // 5) Native vision pointing is completely preserved when mapleTextOnlyFallbackFromScreen == false.
        let nativeVisionPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "where is the settings button?",
                wantsPointing: true,
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "Qwen4-35B-A3B-oQ8e-mtp",
                mapleTextOnlyFallbackFromScreen: false,
                baseTurnLabel: "Point",
                textGroundingBlock: groundingBlock
            )
        )
        XCTAssertEqual(nativeVisionPlanned.userImages, [fullScreenshotJPEG])
        XCTAssertEqual(nativeVisionPlanned.turnLabel, "Point (1 img)")
        XCTAssertEqual(
            nativeVisionPlanned.messages[0].content,
            LocalPrompts.screenPointResponse(imageWidthInPixels: 1920, imageHeightInPixels: 1080)
        )
        XCTAssertFalse(nativeVisionPlanned.messages[1].content.contains(TextGroundingContext.headerMarker))

        // 6) Parsed [POINT:x,y:label] from text-grounded reply parses cleanly.
        let parsed = PointingTagParser.parse(from: "[POINT:1140,82:save button] clicking the save button.")
        XCTAssertEqual(parsed.centerInImagePixels, CGPoint(x: 1140, y: 82))
        XCTAssertEqual(parsed.label, "save button")
        XCTAssertEqual(parsed.spokenText, "clicking the save button.")
    }

    // MARK: - 4. LocalModels.looksLikeVisionModelId coverage

    func testLocalModelsVisionHeuristicsCoverModernVLMsAndRejectTextOnlyLLMs() {
        let visionModels = [
            "qwen2-vl-7b-instruct",
            "qwen2.5-vl-72b-instruct",
            "qwen-vl-max",
            "ui-tars-1.5-7b",
            "molmo-7b-d-0924",
            "smolvlm-instruct",
            "phi-4-multimodal-instruct",
            "glm-4.6v-flash",
            "glm-5v-pro",
        ]
        for model in visionModels {
            XCTAssertTrue(
                LocalModels.looksLikeVisionModelId(model),
                "Expected vision model heuristic to match \(model)"
            )
        }

        let textOnlyModels = [
            "qwen3-coder-30b-a3b",
            "deepseek-r1-distill-70b",
            "deepseek-v3",
            "llama-3.3-70b-instruct",
            "phi-4-mini-instruct",
            "mistral-7b-instruct",
        ]
        for model in textOnlyModels {
            XCTAssertFalse(
                LocalModels.looksLikeVisionModelId(model),
                "Expected vision model heuristic to reject text-only model \(model)"
            )
        }
    }

    // MARK: - 5. LocalClickySelfGuide text-only pointing accuracy

    func testSelfGuideReportsAXOCRPointingOnTextOnlyModels() {
        for backend in InferenceBackend.allCases {
            let state = LocalClickyRuntimeCapabilities(
                activeBackend: backend,
                chatBackend: backend,
                visionBackend: backend,
                groundingBackend: backend,
                driveBackend: backend,
                advocateBackend: backend,
                hasVisionModel: false,
                hasGroundingModel: false
            )
            let block = LocalClickySelfGuide.promptBlock(for: state)
            XCTAssertTrue(
                block.contains("Pointing: AX + On-device Apple Vision OCR (text-only model)"),
                "Expected AX+OCR pointing line for \(backend), got:\n\(block)"
            )
            XCTAssertFalse(
                block.contains("Unavailable on text-only model"),
                "Self-guide must no longer claim pointing is unavailable on text-only models"
            )
            XCTAssertTrue(block.contains("Accessibility coordinate grounding"))
        }
    }
}
