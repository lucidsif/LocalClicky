//
//  InkTurnPreparer.swift
//  LocalClicky
//
//  Turns the user's ink into what the turn sends to the model. It starts at key
//  up and runs while the transcript is still being finalised:
//    1. map the recorded samples onto the captured display and analyse them
//       (a jiggle is no ink and ends here);
//    2. composite the stroke onto the press-time JPEG in the resolved user-ink
//       style, scaled from points to screenshot pixels, and cut the close-up;
//    3. in parallel, harvest the Accessibility elements inside the marked area.
//  The result is one package. Timings and counts go to the turn timer, never
//  content.
//

import AppKit
import LocalBrainKit

struct InkTurnPackage {
    /// The press-time capture with the ink composited into `imageData`. Every
    /// other field is the original capture's, so coordinate mapping is unchanged.
    let capture: CompanionScreenCapture
    /// The close-up of the marked area, clean (without ink), for scribble recovery.
    let cropImageData: Data?
    /// The close-up of the marked area WITH the user's highlight ring/line drawn on it,
    /// so describe/explain and ink-to-web turns focus strictly on the circled region.
    let markedCropImageData: Data?
    let gestureSummary: String
    /// Empty when there was nothing usable under the ink.
    let accessibilityBlock: String
    /// Exact tight on-device OCR text inside the circle / above the underline.
    let ocrText: String
    /// Broader nearby on-device OCR text from the clean close-up crop (empty if identical to `ocrText`).
    let contextOCRText: String
    let markCount: Int
    /// The one mark's kind, nil unless there is exactly one.
    let markKind: InkMarkKind?
    /// "yellow", "red" and so on, for the prompt.
    let markerColourName: String
    /// Elapsed milliseconds for the Accessibility harvest in this ink turn.
    let axWalkMs: Double
}

@MainActor
enum InkTurnPreparer {
    static func prepare(samples: [InkSample],
                        capture: CompanionScreenCapture,
                        trail: InkTrailModel,
                        timer: TurnTimer?) async -> InkTurnPackage? {
        let mapping = ScreenMapping(displayFrame: capture.displayFrame,
                                    displayWidthInPoints: capture.displayWidthInPoints,
                                    displayHeightInPoints: capture.displayHeightInPoints,
                                    screenshotWidthInPixels: capture.screenshotWidthInPixels,
                                    screenshotHeightInPixels: capture.screenshotHeightInPixels)
        guard let analysis = InkTurn.analyze(globalSamples: samples, mapping: mapping) else { return nil }
        guard analysis.hasIntentionalSelectionMark else { return nil }

        // Widths are in points on the overlay; the screenshot is smaller or
        // larger than the display, so scale them to its pixels.
        let pointsToPixels = Double(capture.screenshotWidthInPixels) / Double(capture.displayWidthInPoints)
        let style = trail.resolvedStyle(pointsToPixelsScale: pointsToPixels)

        // The harvest starts now, in parallel with the image work and OCR below.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let cgPoints = analysis.probePointsInDisplayPoints.map {
            mapping.cgGlobalPoint(forDisplayLocalPoint: $0, primaryScreenHeight: primaryHeight)
        }
        // The ink's box in the same space, for the tree-walk fallback.
        let inkRect = InkAccessibilityGrid.bounds(of: analysis.analysis).map { area -> CGRect in
            let corners = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.maxY)].map {
                mapping.cgGlobalPoint(forDisplayLocalPoint: $0, primaryScreenHeight: primaryHeight)
            }
            return CGRect(x: min(corners[0].x, corners[1].x), y: min(corners[0].y, corners[1].y),
                          width: abs(corners[1].x - corners[0].x), height: abs(corners[1].y - corners[0].y))
        }
        let axStart = ProcessInfo.processInfo.systemUptime
        async let harvested = AccessibilityHarvester.harvest(atCGPoints: cgPoints, inkRect: inkRect)

        let jpeg = capture.imageData
        let tightRect = InkTurn.tightOCRRect(
            for: analysis,
            imageSize: CGSize(width: capture.screenshotWidthInPixels,
                              height: capture.screenshotHeightInPixels)
        )
        async let tightOCR = ScreenTextRecognizer.recognizeText(
            inJPEG: jpeg,
            cropRectInImagePixels: tightRect,
            accurate: true,
            maxCharacters: 400,
            timeoutSeconds: 0.5
        )

        let userInk = style.userInk
        let images = await Task.detached(priority: .userInitiated) {
            InkTurn.render(jpegData: jpeg, analysis: analysis, style: userInk)
        }.value
        guard let images else {
            _ = await harvested
            _ = await tightOCR
            return nil
        }
        timer?.mark(.inkReady)

        async let broadOCR = recognizeContextOCR(cropJPEG: images.cropJPEG)

        let records = await harvested
        let axWalkMs = (ProcessInfo.processInfo.systemUptime - axStart) * 1000
        timer?.mark(.axReady)

        let ocrText = await tightOCR
        let rawContextOCR = await broadOCR
        let contextOCRText = rawContextOCR == ocrText ? "" : rawContextOCR

        let composited = CompanionScreenCapture(
            imageData: images.compositedJPEG,
            label: capture.label,
            isCursorScreen: capture.isCursorScreen,
            displayWidthInPoints: capture.displayWidthInPoints,
            displayHeightInPoints: capture.displayHeightInPoints,
            displayFrame: capture.displayFrame,
            screenshotWidthInPixels: capture.screenshotWidthInPixels,
            screenshotHeightInPixels: capture.screenshotHeightInPixels)
        return InkTurnPackage(capture: composited,
                              cropImageData: images.cropJPEG,
                              markedCropImageData: images.markedCropJPEG,
                              gestureSummary: analysis.gestureSummary,
                              accessibilityBlock: AccessibilitySummary.summarize(records),
                              ocrText: ocrText,
                              contextOCRText: contextOCRText,
                              markCount: analysis.markCount,
                              markKind: analysis.singleMarkKind,
                              markerColourName: style.userColourName,
                              axWalkMs: axWalkMs)
    }

    private nonisolated static func recognizeContextOCR(cropJPEG: Data?) async -> String {
        guard let cropJPEG else { return "" }
        return await ScreenTextRecognizer.recognizeText(
            inJPEG: cropJPEG,
            cropRectInImagePixels: nil,
            accurate: false,
            maxCharacters: 700,
            timeoutSeconds: 0.4
        )
    }
}
