//
//  VisualElementDetection.swift
//  LocalBrainKit
//
//  Pure-Swift visual UI element representations, deterministic Intersection-over-Union
//  Non-Maximum Suppression (NMS), and Accessibility ref-index fusion with OCR label
//  enrichment. Never touches AppKit, Vision, CoreML, or ApplicationServices.
//

import CoreGraphics
import Foundation

/// On-device visual detector backend that produced a UI element bounding box.
public enum VisualElementSource: String, Equatable, Sendable, Codable {
    case coreMLANE
    case visionContour
    case visionOCR
}

/// One UI element or icon detected visually in screenshot pixel coordinates
/// (top-left origin, x right, y down).
public struct DetectedUIElement: Equatable, Sendable {
    public let boxInImagePixels: CGRect
    public let confidence: Float
    public let label: String
    public let source: VisualElementSource

    public init(
        boxInImagePixels: CGRect,
        confidence: Float,
        label: String,
        source: VisualElementSource
    ) {
        self.boxInImagePixels = boxInImagePixels
        self.confidence = confidence
        self.label = label
        self.source = source
    }
}

/// Pure, deterministic Intersection-over-Union and greedy Non-Maximum Suppression
/// for visual UI element detections.
public enum VisualElementNMS: Sendable {
    public static let defaultIoUThreshold: CGFloat = 0.45

    /// Computes exact Intersection-over-Union (`intersectionArea / unionArea`) clamped to `0...1`.
    /// Returns `0` if either rectangle is null, infinite, empty (`width <= 0 || height <= 0`),
    /// non-finite, or disjoint.
    public static func iou(_ a: CGRect, _ b: CGRect) -> CGFloat {
        guard isValidRect(a), isValidRect(b) else { return 0 }

        let intersection = a.intersection(b)
        guard !intersection.isNull,
              !intersection.isEmpty,
              intersection.width.isFinite,
              intersection.height.isFinite,
              intersection.width > 0,
              intersection.height > 0 else {
            return 0
        }

        let intersectionArea = intersection.width * intersection.height
        let areaA = a.width * a.height
        let areaB = b.width * b.height
        let unionArea = areaA + areaB - intersectionArea

        guard intersectionArea.isFinite,
              unionArea.isFinite,
              unionArea > 0 else {
            return 0
        }

        let ratio = intersectionArea / unionArea
        guard ratio.isFinite else { return 0 }
        return min(1, max(0, ratio))
    }

    /// Filters invalid/non-positive detections, sorts deterministically by confidence descending
    /// (tie-breaking by `minY` asc then `minX` asc), and greedily suppresses detections with
    /// `iou(candidate, kept) >= iouThreshold` up to `maxResults`.
    public static func suppress(
        _ detections: [DetectedUIElement],
        iouThreshold: CGFloat = defaultIoUThreshold,
        maxResults: Int = 40
    ) -> [DetectedUIElement] {
        guard maxResults > 0, !detections.isEmpty else { return [] }

        let valid = detections.filter { element in
            element.confidence.isFinite &&
                element.confidence > 0 &&
                isValidRect(element.boxInImagePixels)
        }
        guard !valid.isEmpty else { return [] }

        let sorted = valid.sorted { lhs, rhs in
            if lhs.confidence != rhs.confidence {
                return lhs.confidence > rhs.confidence
            }
            if lhs.boxInImagePixels.minY != rhs.boxInImagePixels.minY {
                return lhs.boxInImagePixels.minY < rhs.boxInImagePixels.minY
            }
            if lhs.boxInImagePixels.minX != rhs.boxInImagePixels.minX {
                return lhs.boxInImagePixels.minX < rhs.boxInImagePixels.minX
            }
            if lhs.boxInImagePixels.width != rhs.boxInImagePixels.width {
                return lhs.boxInImagePixels.width < rhs.boxInImagePixels.width
            }
            if lhs.boxInImagePixels.height != rhs.boxInImagePixels.height {
                return lhs.boxInImagePixels.height < rhs.boxInImagePixels.height
            }
            return lhs.label < rhs.label
        }

        var kept: [DetectedUIElement] = []
        kept.reserveCapacity(min(sorted.count, maxResults))

        for candidate in sorted {
            let overlapsKept = kept.contains { existing in
                iou(candidate.boxInImagePixels, existing.boxInImagePixels) >= iouThreshold
            }
            if !overlapsKept {
                kept.append(candidate)
                if kept.count >= maxResults {
                    break
                }
            }
        }

        return kept
    }

    static func isValidRect(_ rect: CGRect) -> Bool {
        !rect.isNull &&
            !rect.isInfinite &&
            rect.origin.x.isFinite &&
            rect.origin.y.isFinite &&
            rect.size.width.isFinite &&
            rect.size.height.isFinite &&
            rect.size.width > 0 &&
            rect.size.height > 0
    }
}

/// Fuses deduplicated on-device visual detections into an existing `[AXIndexedElement]`
/// snapshot without duplicating Accessibility controls or disturbing existing `e1..eK` refs.
public enum VisualElementFusion: Sendable {
    public static let visualIconRole = "AXVisualIcon"

    private static let genericLabels: Set<String> = [
        "",
        "icon",
        "ui_element",
        "element",
    ]

    private static let maxOCRHintCharacters = 48

    /// Appends non-overlapping visual icon detections onto `axElements` with sequential
    /// `"e\(N+1)"...` refs, enriching generic labels with nearby `OCRTextBox` hints.
    ///
    /// Security invariants:
    /// - Any `isSecure` elements in `axElements` are stripped from the returned array and
    ///   their frames are added to the secure exclusion set.
    /// - Any visual detection with **any positive intersection** against `excludedSecureFrames`
    ///   (or stripped secure AX frames) is dropped.
    /// - When `allowedBoundsCG` is provided (e.g., full-display screenshots), detections whose
    ///   transformed `cgFrame` is not contained within `allowedBoundsCG` are dropped so icons
    ///   from side-by-side windows or blocked apps can never enter the target app's ref index.
    public static func mergeIntoRefIndex(
        axElements: [AXIndexedElement],
        detections: [DetectedUIElement],
        ocrBoxes: [OCRTextBox] = [],
        imageToCGTransform: (CGRect) -> CGRect,
        axOverlapIoUThreshold: CGFloat = 0.30,
        maxAddedIcons: Int = 24,
        excludedSecureFrames: [CGRect] = [],
        allowedBoundsCG: CGRect? = nil
    ) -> [AXIndexedElement] {
        let safeAXElements = axElements.filter { !$0.isSecure }
        let allSecureFrames = excludedSecureFrames.filter(VisualElementNMS.isValidRect)
            + axElements.filter { $0.isSecure && VisualElementNMS.isValidRect($0.frame) }.map(\.frame)

        let effectiveIoUThreshold = axOverlapIoUThreshold.isFinite ? axOverlapIoUThreshold : 0.30
        guard maxAddedIcons > 0, !detections.isEmpty else {
            return safeAXElements
        }

        let nmsLimit = min(max(maxAddedIcons * 2, safeAXElements.count + maxAddedIcons), 128)
        let surviving = VisualElementNMS.suppress(
            detections,
            iouThreshold: VisualElementNMS.defaultIoUThreshold,
            maxResults: nmsLimit
        )
        guard !surviving.isEmpty else {
            return safeAXElements
        }

        var result = safeAXElements
        result.reserveCapacity(safeAXElements.count + min(surviving.count, maxAddedIcons))

        var nextIndex = max(safeAXElements.count, maxNumericRefIndex(in: safeAXElements)) + 1
        var addedCount = 0

        for (index, detection) in surviving.enumerated() {
            let cgFrame = imageToCGTransform(detection.boxInImagePixels)
            guard VisualElementNMS.isValidRect(cgFrame) else { continue }

            if let allowedBoundsCG {
                guard VisualElementNMS.isValidRect(allowedBoundsCG),
                      allowedBoundsCG.contains(cgFrame) else {
                    continue
                }
            }

            let intersectsSecureField = allSecureFrames.contains { secureFrame in
                let inter = cgFrame.intersection(secureFrame)
                return !inter.isNull && inter.width > 0 && inter.height > 0
            }
            guard !intersectsSecureField else { continue }

            let cgMid = CGPoint(x: cgFrame.midX, y: cgFrame.midY)
            let overlapsExistingAX = safeAXElements.contains { ax in
                guard VisualElementNMS.isValidRect(ax.frame) else { return false }
                if VisualElementNMS.iou(cgFrame, ax.frame) >= effectiveIoUThreshold {
                    return true
                }
                if ax.frame.contains(cgMid) {
                    return true
                }
                let axMid = CGPoint(x: ax.frame.midX, y: ax.frame.midY)
                return cgFrame.contains(axMid)
            }
            guard !overlapsExistingAX else { continue }

            let resolvedLabel = resolveLabel(
                for: detection,
                detectionIndex: index,
                allSurviving: surviving,
                ocrBoxes: ocrBoxes
            )

            result.append(AXIndexedElement(
                ref: "e\(nextIndex)",
                role: visualIconRole,
                label: resolvedLabel,
                value: nil,
                frame: cgFrame,
                canPress: true,
                canSetValue: false,
                isSecure: false
            ))
            nextIndex += 1
            addedCount += 1

            if addedCount >= maxAddedIcons {
                break
            }
        }

        return result
    }

    // MARK: - Private Helpers

    private static func maxNumericRefIndex(in elements: [AXIndexedElement]) -> Int {
        var highest = 0
        for element in elements {
            guard element.ref.hasPrefix("e"),
                  let number = Int(element.ref.dropFirst()),
                  number > highest else {
                continue
            }
            highest = number
        }
        return highest
    }

    private static func resolveLabel(
        for detection: DetectedUIElement,
        detectionIndex: Int,
        allSurviving: [DetectedUIElement],
        ocrBoxes: [OCRTextBox]
    ) -> String {
        let cleaned = collapseWhitespace(detection.label)
        if !genericLabels.contains(cleaned.lowercased()) {
            return cleaned
        }

        if let nearbyText = findNearbyOCRText(
            for: detection.boxInImagePixels,
            detectionIndex: detectionIndex,
            allSurviving: allSurviving,
            ocrBoxes: ocrBoxes
        ) {
            return "icon near \(nearbyText)"
        }

        return "visual icon"
    }

    private static func findNearbyOCRText(
        for box: CGRect,
        detectionIndex: Int,
        allSurviving: [DetectedUIElement],
        ocrBoxes: [OCRTextBox]
    ) -> String? {
        guard !ocrBoxes.isEmpty, VisualElementNMS.isValidRect(box) else { return nil }

        let maxDistance = max(24.0, box.height * 1.5)
        let boxCenter = CGPoint(x: box.midX, y: box.midY)

        var bestMatch: (distanceSq: CGFloat, minY: CGFloat, minX: CGFloat, text: String)?

        for ocr in ocrBoxes {
            guard VisualElementNMS.isValidRect(ocr.rectInImagePixels) else { continue }
            let cleanedText = collapseWhitespace(ocr.text)
            guard !cleanedText.isEmpty else { continue }

            let ocrCenter = ocr.centerInImagePixels
            guard ocrCenter.x.isFinite, ocrCenter.y.isFinite else { continue }

            let dx = abs(ocrCenter.x - boxCenter.x)
            let dy = abs(ocrCenter.y - boxCenter.y)
            guard dx <= maxDistance, dy <= maxDistance else { continue }

            let overlapsAnotherKeptBox = allSurviving.enumerated().contains { otherIndex, other in
                guard otherIndex != detectionIndex else { return false }
                return rectsHavePositiveOverlap(ocr.rectInImagePixels, other.boxInImagePixels)
            }
            guard !overlapsAnotherKeptBox else { continue }

            let distSq = dx * dx + dy * dy
            let minY = ocr.rectInImagePixels.minY
            let minX = ocr.rectInImagePixels.minX

            if let currentBest = bestMatch {
                let isBetter = distSq < currentBest.distanceSq ||
                    (distSq == currentBest.distanceSq && minY < currentBest.minY) ||
                    (distSq == currentBest.distanceSq && minY == currentBest.minY && minX < currentBest.minX) ||
                    (distSq == currentBest.distanceSq && minY == currentBest.minY && minX == currentBest.minX && cleanedText < currentBest.text)
                if isBetter {
                    bestMatch = (distSq, minY, minX, cleanedText)
                }
            } else {
                bestMatch = (distSq, minY, minX, cleanedText)
            }
        }

        guard let match = bestMatch else { return nil }
        if match.text.count > maxOCRHintCharacters {
            let cut = String(match.text.prefix(maxOCRHintCharacters - 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            return cut + "..."
        }
        return match.text
    }

    private static func rectsHavePositiveOverlap(_ a: CGRect, _ b: CGRect) -> Bool {
        guard VisualElementNMS.isValidRect(a), VisualElementNMS.isValidRect(b) else { return false }
        let intersection = a.intersection(b)
        return !intersection.isNull &&
            !intersection.isEmpty &&
            intersection.width.isFinite &&
            intersection.height.isFinite &&
            intersection.width > 0 &&
            intersection.height > 0
    }

    private static func collapseWhitespace(_ raw: String) -> String {
        raw.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
