//
//  SketchLabel.swift
//  LocalBrainKit
//
//  Where the label of a sketch's SHAPE tag is drawn, and the colours it is drawn in. Pure, so the
//  placement and the contrast are tested. The overlay (AssistantMarksLayer) only draws what this
//  file returns. Only a freeform sketch draws labels; the draw route's marks never do.
//

import CoreGraphics
import Foundation

/// A label ready to draw: its text and the centre of its box, in the overlay's points
/// (display-local, top-left origin, the space MarkGeometry is in).
public struct MarkLabel: Equatable, Sendable {
    public let text: String
    public let position: CGPoint

    public init(text: String, position: CGPoint) {
        self.text = text
        self.position = position
    }
}

public enum SketchLabelStyle {
    public static let fontSize: Double = 15
    /// White text on a black backing at this opacity.
    public static let backingOpacity: Double = 0.85
    /// WCAG AA for normal text.
    public static let requiredContrast: Double = 4.5

    /// The contrast of white text on the backing over the worst background, a white one (a lighter
    /// background leaks the most through a translucent black).
    public static var worstCaseContrast: Double {
        let leaked = 1 - backingOpacity   // a white background (1.0) seen through black at `backingOpacity`
        let backgroundLuminance = relativeLuminance(ofGray: leaked)
        return (1 + 0.05) / (backgroundLuminance + 0.05)
    }

    static func relativeLuminance(ofGray value: Double) -> Double {
        value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
}

public enum SketchLabelPlacement {
    /// How far above a shape's top edge the label's centre sits.
    public static let gapAboveTopEdge: Double = 16
    /// The least distance from the label's centre to the screen edge, vertically.
    public static let verticalMargin: Double = 14
    /// Rough width of one character of the label font, plus the backing's padding, to keep a long
    /// label on screen. An estimate: the view lays the real text out.
    public static let estimatedCharacterWidth: Double = 8.5
    public static let backingPadding: Double = 20

    /// A line or arrow is labelled at its centre. A circle, curve or polygon is labelled above its
    /// top edge, centred on it. Nil for a highlight or an empty label. The centre is kept on the
    /// screen (`bounds` is the overlay's size).
    public static func label(for drawing: OverlayDrawing, text: String?, bounds: CGSize) -> MarkLabel? {
        guard case .shape(let kind, let points) = drawing, !points.isEmpty,
              let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        let anchor: CGPoint
        switch kind {
        case .line, .arrow:
            guard points.count == 2 else { return nil }
            anchor = CGPoint(x: (points[0].x + points[1].x) / 2, y: (points[0].y + points[1].y) / 2)
        case .circle:
            guard points.count == 2 else { return nil }
            let radius = max(MarkGeometryBuilder.minimumCircleRadius, Double(InkGeometry.distance(points[0], points[1])))
            anchor = CGPoint(x: points[0].x, y: points[0].y - CGFloat(radius) - CGFloat(gapAboveTopEdge))
        case .curve, .polygon:
            let xs = points.map(\.x), ys = points.map(\.y)
            guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min() else { return nil }
            anchor = CGPoint(x: (minX + maxX) / 2, y: minY - CGFloat(gapAboveTopEdge))
        }
        let half = (Double(text.count) * estimatedCharacterWidth + backingPadding) / 2
        let x = min(max(Double(anchor.x), half), max(half, Double(bounds.width) - half))
        let y = min(max(Double(anchor.y), verticalMargin), max(verticalMargin, Double(bounds.height) - verticalMargin))
        return MarkLabel(text: text, position: CGPoint(x: x, y: y))
    }
}
