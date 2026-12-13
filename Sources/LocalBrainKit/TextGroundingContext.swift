//
//  TextGroundingContext.swift
//  LocalBrainKit
//
//  Zero-image coordinate grounding context (Accessibility controls + on-device
//  Apple Vision OCR text boxes) so text-only models across Studio Broker,
//  T3 Pi, and T3 Maple can emit exact `[POINT:x,y:label]` tags for pointing,
//  clicking, and point-then-draw marks. Pure Swift (CoreGraphics + Foundation).
//

import CoreGraphics
import Foundation

/// One on-device OCR text observation with its bounding box in screenshot pixels
/// (top-left origin, x right, y down).
public struct OCRTextBox: Equatable, Sendable {
    public let text: String
    public let rectInImagePixels: CGRect

    public var centerInImagePixels: CGPoint {
        CGPoint(x: rectInImagePixels.midX, y: rectInImagePixels.midY)
    }

    public init(text: String, rectInImagePixels: CGRect) {
        self.text = text
        self.rectInImagePixels = rectInImagePixels
    }
}

/// One Accessibility UI element projected into screenshot pixel coordinates
/// (top-left origin, x right, y down) for text-only coordinate grounding.
public struct TextGroundingAXElement: Equatable, Sendable {
    public let role: String
    public let label: String
    public let value: String?
    public let centerInImagePixels: CGPoint
    public let frameInImagePixels: CGRect
    public let isInteractive: Bool

    public init(
        role: String,
        label: String,
        value: String? = nil,
        centerInImagePixels: CGPoint,
        frameInImagePixels: CGRect,
        isInteractive: Bool = true
    ) {
        self.role = role
        self.label = label
        self.value = value
        self.centerInImagePixels = centerInImagePixels
        self.frameInImagePixels = frameInImagePixels
        self.isInteractive = isInteractive
    }
}

/// Formats Accessibility controls and on-device OCR boxes into a compact,
/// reading-ordered coordinate reference block and paired system prompt for
/// text-only pointing, clicking, and point-then-draw turns.
public enum TextGroundingContext {
    public static let headerMarker = "Visible on-screen targets with pixel coordinates"

    private static let verticalRowBandPixels: CGFloat = 18.0
    private static let axOCRDuplicateDistancePixels: CGFloat = 28.0
    private static let sameSourceDuplicateDistancePixels: CGFloat = 8.0
    private static let maxLabelCharacters = 120
    private static let maxValueCharacters = 60

    private struct CleanedAXItem {
        let role: String
        let label: String
        let labelLower: String
        let value: String?
        let valueLower: String?
        let center: CGPoint
        let frame: CGRect
        let isInteractive: Bool
    }

    private struct CleanedOCRItem {
        let text: String
        let textLower: String
        let center: CGPoint
    }

    public static func promptBlock(
        appName: String?,
        imageWidth: Int,
        imageHeight: Int,
        axElements: [TextGroundingAXElement],
        ocrBoxes: [OCRTextBox],
        maxAXElements: Int = 55,
        maxOCRBoxes: Int = 70,
        maxCharacters: Int = 5200
    ) -> String? {
        guard maxCharacters > 0 else { return nil }

        let cleanedAX = prepareAXElements(axElements, limit: max(0, maxAXElements))
        let cleanedOCR = prepareOCRBoxes(ocrBoxes, against: cleanedAX, limit: max(0, maxOCRBoxes))

        guard !cleanedAX.isEmpty || !cleanedOCR.isEmpty else {
            return nil
        }

        let trimmedApp = appName.map { sanitizeInline($0, maxLength: 60) } ?? ""
        let header: String
        if !trimmedApp.isEmpty {
            header = "\(headerMarker) (front app: \(trimmedApp), screen \(imageWidth)x\(imageHeight) px):"
        } else {
            header = "\(headerMarker) (screen \(imageWidth)x\(imageHeight) px):"
        }

        guard header.count <= maxCharacters else {
            return nil
        }

        let axLines = cleanedAX.map { item -> String in
            let x = Int(item.center.x.rounded())
            let y = Int(item.center.y.rounded())
            if let value = item.value {
                return "- \(item.role) \"\(item.label)\" [value: \"\(value)\"] at (\(x), \(y))"
            }
            return "- \(item.role) \"\(item.label)\" at (\(x), \(y))"
        }

        let ocrLines = cleanedOCR.map { item -> String in
            let x = Int(item.center.x.rounded())
            let y = Int(item.center.y.rounded())
            return "- \"\(item.text)\" at (\(x), \(y))"
        }

        var result = header
        appendSection(
            title: "Interactive controls (Accessibility):",
            lines: axLines,
            into: &result,
            maxCharacters: maxCharacters
        )
        appendSection(
            title: "Visible text (On-device OCR):",
            lines: ocrLines,
            into: &result,
            maxCharacters: maxCharacters
        )

        return result
    }

    public static func pointSystemPrompt(
        imageWidthInPixels: Int,
        imageHeightInPixels: Int,
        performClick: Bool,
        drawKind: PointDrawKind? = nil
    ) -> String {
        let actionInstruction: String
        let example: String
        if performClick {
            actionInstruction = "you are about to click that target for the user, so follow the tag with ONE short lowercase spoken sentence confirming you are clicking it."
            example = "[POINT:540,120:save button] clicking the save button for you."
        } else if let drawKind {
            let verb = drawKind == .circle ? "circling" : "drawing an arrow to"
            actionInstruction = "you are about to mark that target on screen, so follow the tag with ONE short lowercase spoken sentence confirming you are \(verb) it."
            example = drawKind == .circle
                ? "[POINT:540,120:save button] circling the save button."
                : "[POINT:540,120:save button] drawing an arrow to the save button."
        } else {
            actionInstruction = "follow the tag with ONE short lowercase spoken sentence confirming you are pointing to it."
            example = "[POINT:1100,42:settings gear] pointing to the settings gear up top."
        }

        return """
        you are localclicky. you do not have visual pixels this turn; instead, the user message gives you a verified list of Accessibility controls and on-device OCR text boxes with exact (x, y) pixel coordinates on a \(imageWidthInPixels)x\(imageHeightInPixels) screen (origin top-left, x right, y down).

        pick the single best matching target from that list for the user's request. start your reply with EXACTLY one tag using the exact integer (x, y) coordinates from the list:
        [POINT:x,y:label]
        where label is a 1-3 word name for the target. never invent or guess coordinates that are not in the list or outside 0...\(imageWidthInPixels) by 0...\(imageHeightInPixels).

        \(actionInstruction)
        if the requested target truly is not present in the list, say so briefly in one short lowercase sentence and do NOT emit any [POINT:...] tag.

        no emojis, no markdown, no lists, no extra tags. example: "\(example)"
        """
    }

    // MARK: - Private helpers

    private static func prepareAXElements(
        _ elements: [TextGroundingAXElement],
        limit: Int
    ) -> [CleanedAXItem] {
        guard limit > 0 else { return [] }

        var cleaned: [CleanedAXItem] = []
        cleaned.reserveCapacity(elements.count)

        for element in elements {
            guard element.centerInImagePixels.x.isFinite,
                  element.centerInImagePixels.y.isFinite else { continue }
            let label = sanitizeInline(element.label, maxLength: maxLabelCharacters)
            guard !label.isEmpty else { continue }

            let role = normalizeRole(element.role)
            let labelLower = label.lowercased()
            let rawValue = element.value.map { sanitizeInline($0, maxLength: maxValueCharacters) }
            let distinctValue: String? = {
                guard let v = rawValue, !v.isEmpty else { return nil }
                return v.lowercased() == labelLower ? nil : v
            }()

            cleaned.append(
                CleanedAXItem(
                    role: role,
                    label: label,
                    labelLower: labelLower,
                    value: distinctValue,
                    valueLower: distinctValue?.lowercased(),
                    center: element.centerInImagePixels,
                    frame: element.frameInImagePixels,
                    isInteractive: element.isInteractive
                )
            )
        }

        // Deduplicate identical labels at virtually identical positions, preferring interactive elements.
        let preSorted = cleaned.sorted { lhs, rhs in
            if lhs.isInteractive != rhs.isInteractive {
                return lhs.isInteractive && !rhs.isInteractive
            }
            return isEarlierInReadingOrder(lhs.center, rhs.center)
        }

        var unique: [CleanedAXItem] = []
        unique.reserveCapacity(preSorted.count)
        for item in preSorted {
            let isDup = unique.contains { existing in
                existing.labelLower == item.labelLower
                    && hypot(existing.center.x - item.center.x, existing.center.y - item.center.y) <= sameSourceDuplicateDistancePixels
            }
            if !isDup {
                unique.append(item)
            }
        }

        // If capping, keep interactive elements first, then re-sort the kept set into pure reading order.
        let capped: [CleanedAXItem]
        if unique.count > limit {
            capped = Array(unique.prefix(limit))
        } else {
            capped = unique
        }
        return capped.sorted { isEarlierInReadingOrder($0.center, $1.center) }
    }

    private static func prepareOCRBoxes(
        _ boxes: [OCRTextBox],
        against axItems: [CleanedAXItem],
        limit: Int
    ) -> [CleanedOCRItem] {
        guard limit > 0 else { return [] }

        var cleaned: [CleanedOCRItem] = []
        cleaned.reserveCapacity(boxes.count)

        for box in boxes {
            let center = box.centerInImagePixels
            guard center.x.isFinite, center.y.isFinite else { continue }
            let text = sanitizeInline(box.text, maxLength: maxLabelCharacters)
            guard !text.isEmpty else { continue }
            let textLower = text.lowercased()

            let overlapsAX = axItems.contains { ax in
                let nearCenter = hypot(center.x - ax.center.x, center.y - ax.center.y) <= axOCRDuplicateDistancePixels
                let insideFrame = ax.frame.width > 0 && ax.frame.height > 0 && ax.frame.contains(center)
                guard nearCenter || insideFrame else { return false }

                if textMatchesOrContains(textLower, ax.labelLower) {
                    return true
                }
                if let valueLower = ax.valueLower, textMatchesOrContains(textLower, valueLower) {
                    return true
                }
                return false
            }
            if overlapsAX { continue }

            cleaned.append(CleanedOCRItem(text: text, textLower: textLower, center: center))
        }

        let sorted = cleaned.sorted { isEarlierInReadingOrder($0.center, $1.center) }
        var unique: [CleanedOCRItem] = []
        unique.reserveCapacity(min(sorted.count, limit))
        for item in sorted {
            let isDup = unique.contains { existing in
                existing.textLower == item.textLower
                    && hypot(existing.center.x - item.center.x, existing.center.y - item.center.y) <= sameSourceDuplicateDistancePixels
            }
            if !isDup {
                unique.append(item)
                if unique.count >= limit { break }
            }
        }
        return unique
    }

    private static func textMatchesOrContains(_ a: String, _ b: String) -> Bool {
        a == b || a.contains(b) || b.contains(a)
    }

    private static func isEarlierInReadingOrder(_ lhs: CGPoint, _ rhs: CGPoint) -> Bool {
        let lhsBand = Int(floor(lhs.y / verticalRowBandPixels))
        let rhsBand = Int(floor(rhs.y / verticalRowBandPixels))
        if lhsBand != rhsBand { return lhsBand < rhsBand }
        if lhs.x != rhs.x { return lhs.x < rhs.x }
        return lhs.y < rhs.y
    }

    private static func appendSection(
        title: String,
        lines: [String],
        into result: inout String,
        maxCharacters: Int
    ) {
        guard let firstLine = lines.first else { return }
        let sectionPrefix = "\n\(title)\n\(firstLine)"
        guard result.count + sectionPrefix.count <= maxCharacters else { return }

        result += sectionPrefix
        for line in lines.dropFirst() {
            let addition = "\n\(line)"
            guard result.count + addition.count <= maxCharacters else { break }
            result += addition
        }
    }

    private static func sanitizeInline(_ raw: String, maxLength: Int) -> String {
        let collapsed = raw
            .replacingOccurrences(of: "\"", with: "'")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard collapsed.count > maxLength else { return collapsed }
        return String(collapsed.prefix(maxLength - 1)).trimmingCharacters(in: .whitespaces) + "…"
    }

    private static func normalizeRole(_ rawRole: String) -> String {
        let trimmed = rawRole.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "control" }
        guard trimmed.hasPrefix("AX"), trimmed.count > 2 else {
            return sanitizeInline(trimmed, maxLength: 32)
        }
        let body = String(trimmed.dropFirst(2))
        var words = ""
        for (index, ch) in body.enumerated() {
            if index > 0 && ch.isUppercase {
                words.append(" ")
            }
            words.append(ch.lowercased())
        }
        return words.isEmpty ? "control" : words
    }
}
