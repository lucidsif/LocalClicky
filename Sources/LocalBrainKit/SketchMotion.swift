//
//  SketchMotion.swift
//  LocalBrainKit
//
//  Semantic colors and animated motion tags for conceptual sketches:
//    [MOTION:kind:x,y;x,y;...(:color)(:duration)]
//    kind: flow | pulse | move | orbit
//    color: blue | amber | green | coral | violet (default blue)
//    duration: seconds clamped to 0.4...8.0 (default 1.8)
//
//  Coordinates are on the 0 to 1000 grid when parsed from model output and
//  scaled to pixels via `SketchMotionParser.pixelTags(from:imageWidth:imageHeight:)`.
//

import CoreGraphics
import Foundation

/// Semantic stroke colors shared by SHAPE and MOTION tags.
public enum SketchColor: String, Equatable, Sendable, CaseIterable {
    case blue, amber, green, coral, violet

    /// Parses canonical palette names and common LLM color aliases (`red`, `purple`, etc.).
    public static func parse(_ raw: String) -> SketchColor? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let exact = SketchColor(rawValue: normalized) {
            return exact
        }
        switch normalized {
        case "red", "pink", "rose", "crimson":
            return .coral
        case "purple", "magenta", "indigo", "lavender":
            return .violet
        case "orange", "yellow", "gold":
            return .amber
        case "cyan", "sky", "azure", "indigo-blue":
            return .blue
        case "teal", "emerald", "mint", "lime":
            return .green
        default:
            return nil
        }
    }
}

/// Supported motion effects for animated visual explanations.
public enum SketchMotionKind: String, Equatable, Sendable, CaseIterable {
    case flow, pulse, move, orbit
}

/// One parsed `[MOTION:...]` tag.
public struct SketchMotionTag: Equatable, Sendable {
    public static let minDurationSeconds: Double = 0.4
    public static let maxDurationSeconds: Double = 8.0
    public static let defaultDurationSeconds: Double = 1.8

    public let kind: SketchMotionKind
    public let points: [CGPoint]
    public let color: SketchColor
    public let durationSeconds: Double

    public init(
        kind: SketchMotionKind,
        points: [CGPoint],
        color: SketchColor = .blue,
        durationSeconds: Double = defaultDurationSeconds
    ) {
        self.kind = kind
        self.points = points
        self.color = color
        if durationSeconds.isFinite {
            self.durationSeconds = min(Self.maxDurationSeconds, max(Self.minDurationSeconds, durationSeconds))
        } else {
            self.durationSeconds = Self.defaultDurationSeconds
        }
    }
}

public enum SketchMotionParser {
    static let motionTagPattern = #"\[MOTION\b[^\[\]]*\]"#
    static let motionRegex = try! NSRegularExpression(pattern: motionTagPattern, options: [.caseInsensitive])
    public static let maxMotionPoints = 16
    public static let maxPulsePoints = 4

    /// Extracts every valid `[MOTION:...]` tag in `text`, ignoring `<think>` / `<thought>` blocks.
    public static func parse(from text: String) -> [SketchMotionTag] {
        let cleaned = SpokenTextSanitizer.stripThinkingBlocks(text)
        let range = NSRange(cleaned.startIndex..., in: cleaned)
        return motionRegex.matches(in: cleaned, range: range).compactMap { match in
            Range(match.range, in: cleaned).flatMap { parseTag(String(cleaned[$0])) }
        }
    }

    /// Parses one complete `[MOTION:...]` tag including its brackets, or nil if invalid.
    public static func parseTag(_ tag: String) -> SketchMotionTag? {
        guard tag.hasPrefix("["), tag.hasSuffix("]") else { return nil }
        let inner = String(tag.dropFirst().dropLast())
        let parts = inner.split(separator: ":", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        guard let keyword = parts.first?.uppercased(), keyword == "MOTION" else { return nil }
        let rest = Array(parts.dropFirst())
        guard rest.count >= 2,
              let kind = SketchMotionKind(rawValue: rest[0].lowercased()),
              let points = ShapeTagParser.parseCoordinateList(rest[1]) else { return nil }

        switch kind {
        case .pulse:
            guard (1...maxPulsePoints).contains(points.count) else { return nil }
        case .flow, .move, .orbit:
            guard (2...maxMotionPoints).contains(points.count) else { return nil }
        }

        var color: SketchColor?
        var duration: Double?
        for part in rest.dropFirst(2) {
            if part.isEmpty { continue }
            if let parsedColor = SketchColor.parse(part) {
                guard color == nil else { return nil }
                color = parsedColor
            } else if let parsedDuration = Double(part), parsedDuration.isFinite {
                guard duration == nil else { return nil }
                duration = parsedDuration
            } else {
                return nil
            }
        }

        return SketchMotionTag(
            kind: kind,
            points: points,
            color: color ?? .blue,
            durationSeconds: duration ?? SketchMotionTag.defaultDurationSeconds
        )
    }

    /// Strips every complete `[MOTION:...]` tag from `text`, collapsing extra surrounding whitespace.
    public static func stripMotionTags(from text: String) -> String {
        let matches = motionRegex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        guard !matches.isEmpty else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var output = ""
        var cursor = text.startIndex
        for match in matches {
            guard let range = Range(match.range, in: text) else { continue }
            output += text[cursor..<range.lowerBound]
            cursor = range.upperBound
            if output.isEmpty || output.last?.isWhitespace == true {
                while cursor < text.endIndex, text[cursor].isWhitespace {
                    cursor = text.index(after: cursor)
                }
            }
        }
        output += text[cursor...]
        return output.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Scales `0..1000` grid coordinates into `imageWidth` x `imageHeight` pixel space.
    public static func pixelTags(
        from gridTags: [SketchMotionTag],
        imageWidth: Int,
        imageHeight: Int
    ) -> [SketchMotionTag] {
        gridTags.map { tag in
            let points = tag.points.map {
                CGPoint(
                    x: Double($0.x) * Double(imageWidth) / 1000,
                    y: Double($0.y) * Double(imageHeight) / 1000
                )
            }
            return SketchMotionTag(
                kind: tag.kind,
                points: points,
                color: tag.color,
                durationSeconds: tag.durationSeconds
            )
        }
    }
}

/// One scheduled item in a step-sketch stream: either a shape/highlight drawing or a motion effect.
public enum ScheduledSketchItem: Equatable, Sendable {
    case drawing(InkDrawing)
    case motion(SketchMotionTag)
}

/// Computes the auto-framed dark glass backdrop plate rect for a conceptual step-sketch.
public struct SketchBackdropBounds: Equatable, Sendable {
    public static let screenMargin: CGFloat = 16

    /// Computes the union bounding rect of all subpath points in `geometries`, adds `padding`
    /// on all sides, and clamps inside `CGRect(origin: .zero, size: screenSize)` inset by `16`.
    /// Returns `nil` when `geometries` has no points or the clamped rect is empty.
    public static func plateRect(
        for geometries: [MarkGeometry],
        in screenSize: CGSize,
        padding: CGFloat = 28
    ) -> CGRect? {
        var minX = CGFloat.infinity
        var maxX = -CGFloat.infinity
        var minY = CGFloat.infinity
        var maxY = -CGFloat.infinity
        var hasPoint = false

        for geometry in geometries {
            for pass in geometry.passes {
                for subpath in pass {
                    for point in subpath.points {
                        hasPoint = true
                        minX = min(minX, point.x)
                        maxX = max(maxX, point.x)
                        minY = min(minY, point.y)
                        maxY = max(maxY, point.y)
                    }
                }
            }
        }

        guard hasPoint else { return nil }
        let safeBounds = CGRect(origin: .zero, size: screenSize).insetBy(dx: screenMargin, dy: screenMargin)
        guard safeBounds.width > 0, safeBounds.height > 0 else { return nil }

        let expanded = CGRect(
            x: minX - padding,
            y: minY - padding,
            width: (maxX - minX) + padding * 2,
            height: (maxY - minY) + padding * 2
        )
        let clamped = expanded.intersection(safeBounds)
        guard !clamped.isNull, clamped.width > 0, clamped.height > 0 else { return nil }
        return clamped
    }
}

/// Pure arc-length sampling and easing helpers for animated sketches and cursor-tip tracking.
public enum SketchPathSampler {
    /// Arc-length-parameterized sampling at `fraction` in `0...1` along `points`.
    public static func point(along points: [CGPoint], closed: Bool = false, fraction: Double) -> CGPoint? {
        guard !points.isEmpty else { return nil }
        guard points.count > 1 else { return points[0] }

        let clampedFraction = fraction.isFinite ? min(1.0, max(0.0, fraction)) : 0.0
        let vertices = closed ? (points + [points[0]]) : points
        let totalLength = arcLength(of: vertices)
        guard totalLength > 0 else { return vertices[0] }

        if clampedFraction <= 0 { return vertices[0] }
        if clampedFraction >= 1 { return vertices[vertices.count - 1] }

        let targetDistance = clampedFraction * totalLength
        var accumulated: Double = 0
        for index in 1..<vertices.count {
            let start = vertices[index - 1]
            let end = vertices[index]
            let segmentLength = Double(hypot(end.x - start.x, end.y - start.y))
            guard segmentLength > 0 else { continue }
            if accumulated + segmentLength >= targetDistance {
                let localT = (targetDistance - accumulated) / segmentLength
                return CGPoint(
                    x: start.x + (end.x - start.x) * localT,
                    y: start.y + (end.y - start.y) * localT
                )
            }
            accumulated += segmentLength
        }
        return vertices[vertices.count - 1]
    }

    /// Circular orbit point around `center` starting at `edgePoint` and advancing by `2π * fraction`.
    public static func orbitPoint(center: CGPoint, edgePoint: CGPoint, fraction: Double) -> CGPoint {
        let dx = Double(edgePoint.x - center.x)
        let dy = Double(edgePoint.y - center.y)
        let radius = hypot(dx, dy)
        let startAngle = atan2(dy, dx)
        let angle = startAngle + 2.0 * .pi * fraction
        return CGPoint(
            x: Double(center.x) + radius * cos(angle),
            y: Double(center.y) + radius * sin(angle)
        )
    }

    /// Cubic ease-in-out in `0...1`.
    public static func easeInOut(_ t: Double) -> Double {
        let x = t.isFinite ? min(1.0, max(0.0, t)) : 0.0
        if x < 0.5 {
            return 4.0 * x * x * x
        }
        return 1.0 - pow(-2.0 * x + 2.0, 3.0) / 2.0
    }

    /// Samples the primary pass (`geometry.passes.first`) at arc-length `progress` (`0...1`).
    public static func activeStrokeTip(in geometry: MarkGeometry, progress: Double) -> CGPoint? {
        guard let primaryPass = geometry.passes.first else { return nil }
        let nonEmpty = primaryPass.filter { !$0.points.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }

        let lengths: [Double] = nonEmpty.map { subpath in
            guard subpath.points.count > 1 else { return 0 }
            let vertices = subpath.isClosed ? (subpath.points + [subpath.points[0]]) : subpath.points
            return arcLength(of: vertices)
        }
        let totalLength = lengths.reduce(0, +)
        guard totalLength > 0 else { return nonEmpty[0].points[0] }

        let clampedProgress = progress.isFinite ? min(1.0, max(0.0, progress)) : 0.0
        if clampedProgress <= 0 { return nonEmpty[0].points[0] }
        if clampedProgress >= 1 {
            let lastSubpath = nonEmpty[nonEmpty.count - 1]
            return lastSubpath.isClosed ? lastSubpath.points[0] : lastSubpath.points[lastSubpath.points.count - 1]
        }

        let targetDistance = clampedProgress * totalLength
        var accumulated: Double = 0
        for (index, subpath) in nonEmpty.enumerated() {
            let subpathLength = lengths[index]
            guard subpathLength > 0 else { continue }
            if accumulated + subpathLength >= targetDistance {
                let localFraction = (targetDistance - accumulated) / subpathLength
                return point(along: subpath.points, closed: subpath.isClosed, fraction: localFraction)
            }
            accumulated += subpathLength
        }
        let lastSubpath = nonEmpty[nonEmpty.count - 1]
        return lastSubpath.isClosed ? lastSubpath.points[0] : lastSubpath.points[lastSubpath.points.count - 1]
    }

    private static func arcLength(of vertices: [CGPoint]) -> Double {
        guard vertices.count > 1 else { return 0 }
        var total: Double = 0
        for index in 1..<vertices.count {
            total += Double(hypot(vertices[index].x - vertices[index - 1].x, vertices[index].y - vertices[index - 1].y))
        }
        return total
    }
}
