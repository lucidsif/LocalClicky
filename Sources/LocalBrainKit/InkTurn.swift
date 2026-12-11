//
//  InkTurn.swift
//  LocalBrainKit
//
//  Everything the turn needs from the user's ink at key up, as pure steps on
//  top of ScreenMapping, InkStroke, GestureSummary and InkImage:
//    analyze: global samples on the captured display, analysed, worded, and
//             mapped to screenshot pixels, with the points to probe for
//             Accessibility;
//    render:  the stroke composited onto the press-time JPEG, and the close-up
//             cut around it from the clean capture, so the ink never hides
//             the target in the close-up.
//  `analyze` is cheap. `render` decodes and encodes JPEGs, so the app runs it
//  off the main thread.
//

import CoreGraphics
import Foundation

public struct InkTurnAnalysis: Equatable, Sendable {
    public let analysis: InkAnalysis
    /// One sentence in plain words, no coordinates.
    public let gestureSummary: String
    public var markCount: Int { analysis.marks.count }
    /// The kind of the mark when there is exactly one; nil for none (pauses
    /// only) or several, where the mark line has no single answer.
    public var singleMarkKind: InkMarkKind? { analysis.marks.count == 1 ? analysis.marks[0].kind : nil }
    /// Mark points in screenshot pixels, ready to composite. A stroke that is
    /// only pauses has one single-point stroke per pause.
    public let strokesInImagePixels: [[CGPoint]]
    /// The ink's bounding box in screenshot pixels.
    public let boundsInImagePixels: CGRect
    /// Where to hit-test for Accessibility, in display-local points.
    public let probePointsInDisplayPoints: [CGPoint]

    public static let minimumUnderlineLength: CGFloat = 45
    /// Within ~24 degrees of horizontal (|dy| / |dx| <= 0.45).
    public static let maximumUnderlineSlopeRatio: CGFloat = 0.45
    public static let minimumCircleSpan: CGFloat = 18
    public static let minimumOutlineSpan: CGFloat = 24
    public static let minimumOutlineMinorSpan: CGFloat = 8
    public static let outlineClosureFraction: CGFloat = 0.42
    public static let outlineMinimumTurning: CGFloat = 240 * .pi / 180

    /// True when the ink contains at least one deliberate selection mark
    /// (a circle, a mostly horizontal underline, or a nearly-closed hand-drawn
    /// outline), filtering out incidental mouse drift, steep slides, twitches,
    /// and dwell-only pauses. Also recognises a slow outline split across two
    /// or more marks by a brief pause when the combined stroke forms an
    /// intentional selection mark.
    public var hasIntentionalSelectionMark: Bool {
        if analysis.marks.contains(where: Self.isIntentionalSelectionMark) {
            return true
        }
        guard analysis.marks.count >= 2 else { return false }
        let combinedPoints = analysis.marks.flatMap(\.points)
        guard combinedPoints.count >= 2,
              let box = InkGeometry.boundingBox(combinedPoints) else { return false }
        let length = InkGeometry.pathLength(combinedPoints)
        guard length >= InkStroke.minimumPathLength else { return false }
        let combinedMark = InkMark(
            kind: InkStroke.classify(points: combinedPoints, pathLength: length, boundingBox: box),
            points: combinedPoints,
            boundingBox: box,
            pathLength: length,
            startTime: analysis.marks.first?.startTime ?? 0,
            endTime: analysis.marks.last?.endTime ?? 0
        )
        return Self.isIntentionalSelectionMark(combinedMark)
    }

    public static func isIntentionalSelectionMark(_ mark: InkMark) -> Bool {
        switch mark.kind {
        case .circle:
            return max(mark.boundingBox.width, mark.boundingBox.height) >= minimumCircleSpan
        case .line:
            guard mark.pathLength >= minimumUnderlineLength else { return false }
            let dx = abs(mark.end.x - mark.start.x)
            let dy = abs(mark.end.y - mark.start.y)
            return dx > 0 && dy <= dx * maximumUnderlineSlopeRatio
        case .scribble:
            let majorSpan = max(mark.boundingBox.width, mark.boundingBox.height)
            let minorSpan = min(mark.boundingBox.width, mark.boundingBox.height)
            guard mark.points.count >= 2,
                  majorSpan >= minimumOutlineSpan,
                  minorSpan >= minimumOutlineMinorSpan else {
                return false
            }
            let diagonal = hypot(mark.boundingBox.width, mark.boundingBox.height)
            guard diagonal > 0 else { return false }
            let gap = InkGeometry.distance(mark.start, mark.end)
            guard gap < diagonal * outlineClosureFraction else { return false }

            // Measure turning in aspect-normalized space (100x100 square) so
            // flat single-line ovals (e.g. 110x16 pt around a phrase) preserve
            // their full enclosing turn even when starting at a narrow end.
            let scaleX: CGFloat = 100 / mark.boundingBox.width
            let scaleY: CGFloat = 100 / mark.boundingBox.height
            let normalizedPoints = mark.points.map { point in
                CGPoint(x: (point.x - mark.boundingBox.minX) * scaleX,
                        y: (point.y - mark.boundingBox.minY) * scaleY)
            }
            let normalizedTolerance: CGFloat = hypot(100, 100) * 0.02
            let normalizedSimplified = InkGeometry.simplify(normalizedPoints, tolerance: normalizedTolerance)
            return abs(InkGeometry.netTurning(normalizedSimplified)) >= outlineMinimumTurning
        }
    }
}

public struct InkTurnImages: Equatable, Sendable {
    public let compositedJPEG: Data
    public let cropJPEG: Data?
    /// Close-up cropped from `compositedJPEG` so the user's highlight ring/line
    /// remains visibly drawn right inside the focused crop.
    public let markedCropJPEG: Data?

    public init(compositedJPEG: Data, cropJPEG: Data?, markedCropJPEG: Data? = nil) {
        self.compositedJPEG = compositedJPEG
        self.cropJPEG = cropJPEG
        self.markedCropJPEG = markedCropJPEG
    }
}

public enum InkTurn {
    /// Nil when there is no usable ink on this display: no samples here, a
    /// jiggle, or nothing left after analysis. Samples on other displays are
    /// ignored.
    public static func analyze(globalSamples: [InkSample], mapping: ScreenMapping) -> InkTurnAnalysis? {
        let local = globalSamples
            .filter { mapping.containsGlobalPoint($0.point) }
            .map { InkSample(point: mapping.displayLocalPoint(forGlobalPoint: $0.point), time: $0.time) }
        guard !local.isEmpty else { return nil }

        let analysis = InkStroke(samples: local).analyze()
        guard !analysis.isEmpty,
              let summary = GestureSummary.describe(analysis, screenSize: mapping.displaySizeInPoints),
              let bounds = InkAccessibilityGrid.bounds(of: analysis) else { return nil }

        func toImage(_ point: CGPoint) -> CGPoint { mapping.imagePoint(forOverlayPoint: point) }
        let strokes: [[CGPoint]] = analysis.marks.isEmpty
            ? analysis.dwells.map { [toImage($0.location)] }
            : analysis.marks.map { $0.points.map(toImage) }

        let corners = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.maxY)].map(toImage)
        let imageBounds = CGRect(x: corners[0].x, y: corners[0].y,
                                 width: corners[1].x - corners[0].x, height: corners[1].y - corners[0].y)

        return InkTurnAnalysis(analysis: analysis,
                               gestureSummary: summary,
                               strokesInImagePixels: strokes,
                               boundsInImagePixels: imageBounds,
                               probePointsInDisplayPoints: InkAccessibilityGrid.probePoints(for: analysis))
    }

    /// The thinnest core, in screenshot pixels, the model's copy of the ink may
    /// have. On an external display the screenshot is scaled by about 0.45, so
    /// the 4 pt core is 1.8 px there and the 9B cannot see a thin underline
    /// (0 of 15 external-scale rows hit). The on-screen ink does not change.
    public static let minimumCoreWidthInImagePixels: Double = 3

    /// The composited screenshot and the close-up. Nil if the JPEG cannot be
    /// decoded or encoded. The crop is nil only when it alone fails.
    ///
    /// The composite is the model's copy of the ink, so its core is widened to
    /// `minimumCoreWidthInImagePixels` (casings scale with it). The close-up is
    /// cut from the clean `jpegData`, not from the composite: a scribble over
    /// the target would otherwise hide it in both images.
    public static func render(jpegData: Data, analysis: InkTurnAnalysis, style: InkStyle) -> InkTurnImages? {
        guard let composited = InkImage.compositeInk(jpegData: jpegData,
                                                     strokesInImagePixels: analysis.strokesInImagePixels,
                                                     style: style.withMinimumCoreWidth(minimumCoreWidthInImagePixels)) else { return nil }
        let crop = InkImage.cropAround(jpegData: jpegData, rectInImagePixels: analysis.boundsInImagePixels)
        let markedCrop = InkImage.cropAround(jpegData: composited,
                                             rectInImagePixels: analysis.boundsInImagePixels,
                                             padding: 0.30,
                                             minSide: 360,
                                             maxLongEdge: 1024)
        return InkTurnImages(compositedJPEG: composited,
                             cropJPEG: crop?.jpegData,
                             markedCropJPEG: markedCrop?.jpegData)
    }

    /// Tight image-pixel crop for on-device OCR so text recognition isolates
    /// the exact circled phrase (or the line directly above a horizontal
    /// underline) without pulling in unrelated surrounding lines.
    public static func tightOCRRect(for analysis: InkTurnAnalysis, imageSize: CGSize) -> CGRect {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let imageRect = CGRect(origin: .zero, size: imageSize)
        let bounds = analysis.boundsInImagePixels

        let candidate: CGRect
        if analysis.singleMarkKind == .line {
            let padX = max(12, bounds.width * 0.08)
            let minX = bounds.minX - padX
            let maxX = bounds.maxX + padX
            let minY = bounds.minY - max(42, bounds.height * 2.5)
            let maxY = bounds.maxY + 10
            candidate = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
        } else {
            let padX = max(10, bounds.width * 0.08)
            let padY = max(8, bounds.height * 0.14)
            let width = min(max(bounds.width + 2 * padX, 40), imageSize.width)
            let height = min(max(bounds.height + 2 * padY, 28), imageSize.height)
            let originX = max(0, min(bounds.midX - width / 2, imageSize.width - width))
            let originY = max(0, min(bounds.midY - height / 2, imageSize.height - height))
            candidate = CGRect(x: originX, y: originY, width: width, height: height)
        }

        let clamped = candidate.integral.intersection(imageRect)
        return clamped.isNull ? .zero : clamped
    }
}
