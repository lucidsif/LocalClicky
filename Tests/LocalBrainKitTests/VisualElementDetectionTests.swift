import CoreGraphics
import XCTest
@testable import LocalBrainKit

final class VisualElementDetectionTests: XCTestCase {
    // MARK: - 1. VisualElementNMS.iou

    func testIoUExactOverlapMathAndSafety() {
        let a = CGRect(x: 0, y: 0, width: 100, height: 100)
        let disjoint = CGRect(x: 200, y: 0, width: 100, height: 100)
        XCTAssertEqual(VisualElementNMS.iou(a, disjoint), 0.0, accuracy: 1e-6)
        XCTAssertEqual(VisualElementNMS.iou(a, a), 1.0, accuracy: 1e-6)

        // Two 100x100 boxes shifted by 50px horizontally:
        // intersection = 50 * 100 = 5,000
        // union = 10,000 + 10,000 - 5,000 = 15,000 -> IoU = 1/3
        let halfShift = CGRect(x: 50, y: 0, width: 100, height: 100)
        XCTAssertEqual(VisualElementNMS.iou(a, halfShift), 1.0 / 3.0, accuracy: 1e-6)

        // Empty / negative / null / infinite / NaN safety
        XCTAssertEqual(VisualElementNMS.iou(.zero, a), 0.0)
        XCTAssertEqual(VisualElementNMS.iou(.null, a), 0.0)
        XCTAssertEqual(VisualElementNMS.iou(.infinite, a), 0.0)
        XCTAssertEqual(VisualElementNMS.iou(CGRect(x: 0, y: 0, width: -20, height: 20), a), 0.0)
        XCTAssertEqual(VisualElementNMS.iou(CGRect(x: CGFloat.nan, y: 0, width: 20, height: 20), a), 0.0)
    }

    // MARK: - 2. VisualElementNMS.suppress

    func testNMSSuppressesDuplicatesAndPreservesDistinctToolbarIcons() {
        // High-confidence icon and a heavy duplicate overlap (IoU > 0.45)
        let primary = DetectedUIElement(
            boxInImagePixels: CGRect(x: 100, y: 40, width: 32, height: 32),
            confidence: 0.92,
            label: "share",
            source: .coreMLANE
        )
        let duplicate = DetectedUIElement(
            boxInImagePixels: CGRect(x: 104, y: 42, width: 32, height: 32),
            confidence: 0.78,
            label: "share_dup",
            source: .coreMLANE
        )

        // Adjacent toolbar icon with slight overlap below threshold (IoU < 0.45)
        let adjacent = DetectedUIElement(
            boxInImagePixels: CGRect(x: 128, y: 40, width: 32, height: 32),
            confidence: 0.85,
            label: "bookmark",
            source: .visionContour
        )

        // Invalid & non-positive confidence detections should be filtered out
        let invalidZeroConf = DetectedUIElement(
            boxInImagePixels: CGRect(x: 200, y: 40, width: 32, height: 32),
            confidence: 0.0,
            label: "ghost",
            source: .visionContour
        )
        let invalidNaN = DetectedUIElement(
            boxInImagePixels: CGRect(x: CGFloat.nan, y: 40, width: 32, height: 32),
            confidence: 0.99,
            label: "broken",
            source: .visionContour
        )

        // Tie-break test: equal confidence -> minY asc then minX asc
        let tieTopLeft = DetectedUIElement(
            boxInImagePixels: CGRect(x: 220, y: 20, width: 24, height: 24),
            confidence: 0.80,
            label: "tie_top_left",
            source: .visionContour
        )
        let tieTopRight = DetectedUIElement(
            boxInImagePixels: CGRect(x: 280, y: 20, width: 24, height: 24),
            confidence: 0.80,
            label: "tie_top_right",
            source: .visionContour
        )

        let suppressed = VisualElementNMS.suppress(
            [duplicate, tieTopRight, invalidZeroConf, adjacent, invalidNaN, primary, tieTopLeft],
            iouThreshold: 0.45,
            maxResults: 10
        )

        XCTAssertEqual(suppressed.map(\DetectedUIElement.label), ["share", "bookmark", "tie_top_left", "tie_top_right"])

        // maxResults cap
        let capped = VisualElementNMS.suppress(
            [duplicate, tieTopRight, adjacent, primary, tieTopLeft],
            iouThreshold: 0.45,
            maxResults: 2
        )
        XCTAssertEqual(capped.count, 2)
        XCTAssertEqual(capped.map(\.label), ["share", "bookmark"])
    }

    // MARK: - 3. VisualElementFusion.mergeIntoRefIndex

    func testMergeIntoRefIndexPreservesAXRefsDropsOverlapsEnrichesOCRAndFeedsSystemOne() {
        let axElements = [
            AXIndexedElement(
                ref: "e1",
                role: "AXButton",
                label: "Back",
                frame: CGRect(x: 20, y: 20, width: 30, height: 30),
                canPress: true
            ),
            AXIndexedElement(
                ref: "e2",
                role: "AXTextField",
                label: "Search or enter website name",
                frame: CGRect(x: 100, y: 20, width: 300, height: 30),
                canPress: false,
                canSetValue: true
            ),
        ]

        // 2x Retina-style image-to-CG transform (image pixels -> CG points)
        let scaleDown: (CGRect) -> CGRect = { rect in
            CGRect(
                x: rect.origin.x / 2.0,
                y: rect.origin.y / 2.0,
                width: rect.width / 2.0,
                height: rect.height / 2.0
            )
        }

        let detections = [
            // Overlaps e1 by IoU >= 0.30 -> should be dropped
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 42, y: 42, width: 58, height: 58),
                confidence: 0.95,
                label: "back_dup",
                source: .coreMLANE
            ),
            // Center contained inside e2 (small badge inside wide search field) -> should be dropped
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 740, y: 55, width: 24, height: 24),
                confidence: 0.91,
                label: "inside_field",
                source: .visionContour
            ),
            // Distinct unlabeled toolbar icon near OCR text "Share" -> enriched to "icon near Share"
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 900, y: 40, width: 48, height: 48),
                confidence: 0.88,
                label: "icon",
                source: .visionContour
            ),
            // Distinct named icon adjacent to 900,40 whose OCR text overlaps it (must not be stolen by 900,40)
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 960, y: 40, width: 48, height: 48),
                confidence: 0.86,
                label: "trash",
                source: .coreMLANE
            ),
            // Distinct empty-labeled icon far from any OCR -> falls back to "visual icon"
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 1200, y: 40, width: 48, height: 48),
                confidence: 0.82,
                label: "",
                source: .visionContour
            ),
        ]

        let ocrBoxes = [
            // Closer in distance (58px) to 900,40 center (924,64), but overlaps kept box 960,40 -> must be skipped
            OCRTextBox(
                text: "Delete",
                rectInImagePixels: CGRect(x: 964, y: 52, width: 36, height: 20)
            ),
            // Non-overlapping nearby "Share" label directly below 900,40 (60px <= max(24, 48*1.5) = 72)
            OCRTextBox(
                text: "Share",
                rectInImagePixels: CGRect(x: 896, y: 115, width: 56, height: 18)
            ),
        ]

        let merged = VisualElementFusion.mergeIntoRefIndex(
            axElements: axElements,
            detections: detections,
            ocrBoxes: ocrBoxes,
            imageToCGTransform: scaleDown
        )

        XCTAssertEqual(merged.count, 5)

        // Existing AX refs e1..e2 untouched
        XCTAssertEqual(merged[0], axElements[0])
        XCTAssertEqual(merged[1], axElements[1])

        // Appended visual icons have sequential e3, e4, e5 refs and expected attributes
        XCTAssertEqual(merged[2].ref, "e3")
        XCTAssertEqual(merged[2].role, VisualElementFusion.visualIconRole)
        XCTAssertEqual(merged[2].label, "icon near Share")
        XCTAssertEqual(merged[2].frame, CGRect(x: 450, y: 20, width: 24, height: 24))
        XCTAssertTrue(merged[2].canPress)
        XCTAssertFalse(merged[2].canSetValue)
        XCTAssertFalse(merged[2].isSecure)

        XCTAssertEqual(merged[3].ref, "e4")
        XCTAssertEqual(merged[3].role, VisualElementFusion.visualIconRole)
        XCTAssertEqual(merged[3].label, "trash")
        XCTAssertEqual(merged[3].frame, CGRect(x: 480, y: 20, width: 24, height: 24))
        XCTAssertTrue(merged[3].canPress)
        XCTAssertFalse(merged[3].canSetValue)
        XCTAssertFalse(merged[3].isSecure)

        XCTAssertEqual(merged[4].ref, "e5")
        XCTAssertEqual(merged[4].role, VisualElementFusion.visualIconRole)
        XCTAssertEqual(merged[4].label, "visual icon")
        XCTAssertEqual(merged[4].frame, CGRect(x: 600, y: 20, width: 24, height: 24))
        XCTAssertTrue(merged[4].canPress)
        XCTAssertFalse(merged[4].canSetValue)
        XCTAssertFalse(merged[4].isSecure)

        // Verify fused icon elements flow cleanly into DriveFastChoiceSelector.shortlistCandidates
        var largeTree = merged
        for idx in 6...60 {
            largeTree.append(AXIndexedElement(
                ref: "e\(idx)",
                role: "AXStaticText",
                label: "Sidebar Row \(idx)",
                frame: CGRect(x: 10, y: CGFloat(100 + idx * 20), width: 120, height: 18),
                canPress: false
            ))
        }
        XCTAssertTrue(DriveFastChoiceSelector.isEligible(task: "click Share", elements: largeTree))
        let shortlisted = DriveFastChoiceSelector.shortlistCandidates(task: "click Share", elements: largeTree)
        XCTAssertTrue(shortlisted.contains(where: { $0.ref == "e3" && $0.label == "icon near Share" }))
    }

    // MARK: - 4. Security Invariants (Secure Fields, Window Bounds, SendGuard & RiskGate)

    func testMergeDropsSecureOverlapsStripsSecureAXAndEnforcesWindowBounds() {
        let safeButton = AXIndexedElement(
            ref: "e1",
            role: "AXButton",
            label: "Sign In",
            frame: CGRect(x: 100, y: 100, width: 80, height: 32),
            canPress: true
        )
        let secureField = AXIndexedElement(
            ref: "e2",
            role: "AXSecureTextField",
            label: "Password",
            frame: CGRect(x: 100, y: 150, width: 220, height: 30),
            canSetValue: true,
            isSecure: true
        )

        let detections = [
            // Barely touches password field (tiny 2x2 intersection) — must be dropped!
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 318, y: 155, width: 24, height: 24),
                confidence: 0.96,
                label: "reveal",
                source: .coreMLANE
            ),
            // Intersects explicit excludedSecureFrames
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 410, y: 200, width: 28, height: 28),
                confidence: 0.95,
                label: "pin_eye",
                source: .coreMLANE
            ),
            // Outside target window bounds (e.g. side-by-side Terminal window)
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 900, y: 100, width: 32, height: 32),
                confidence: 0.94,
                label: "terminal_icon",
                source: .visionContour
            ),
            // Valid icon cleanly inside target window and away from secure fields
            DetectedUIElement(
                boxInImagePixels: CGRect(x: 200, y: 260, width: 28, height: 28),
                confidence: 0.90,
                label: "settings",
                source: .coreMLANE
            ),
        ]

        let merged = VisualElementFusion.mergeIntoRefIndex(
            axElements: [safeButton, secureField],
            detections: detections,
            imageToCGTransform: { $0 },
            excludedSecureFrames: [CGRect(x: 400, y: 195, width: 120, height: 32)],
            allowedBoundsCG: CGRect(x: 50, y: 50, width: 600, height: 400)
        )

        XCTAssertEqual(merged.count, 2)
        XCTAssertEqual(merged[0].ref, "e1")
        XCTAssertEqual(merged[1].role, VisualElementFusion.visualIconRole)
        XCTAssertEqual(merged[1].label, "settings")
        XCTAssertFalse(merged.contains(where: { $0.isSecure }))
    }

    func testSendGuardAndRiskGateProtectOCREnrichedAndUnverifiedVisualIcons() {
        for blocked in [
            "icon near Send",
            "icon near Send Now",
            "icon near Discard",
            "icon near Archive",
            "icon near Report Spam",
            "icon near Move to Trash",
        ] {
            XCTAssertFalse(SendGuard.mayPress(label: blocked), "SendGuard must block '\(blocked)'")
        }
        XCTAssertTrue(SendGuard.mayPress(label: "icon near Export"))

        // Unverified AXVisualIcon must trigger RiskGate .ask even in an already-acted app.
        let visualIconCtx = StepContext(
            taskText: "click settings",
            taskApp: "Preview",
            frontAppName: "Preview",
            frontBundleID: "com.apple.Preview",
            targetRole: VisualElementFusion.visualIconRole,
            targetLabel: "icon near Settings",
            targetIsSecureField: false,
            isFirstActionInApp: false
        )
        guard case .ask = RiskGate.judge(.clickRef(ref: "e5", label: "icon near Settings"), visualIconCtx) else {
            return XCTFail("Expected unverified AXVisualIcon to trigger RiskGate .ask")
        }
    }
}
