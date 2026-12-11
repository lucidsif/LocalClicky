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
              let points = parsePoints(rest[1]) else { return nil }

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
            if let parsedColor = SketchColor(rawValue: part.lowercased()) {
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

    private static func parsePoints(_ text: String) -> [CGPoint]? {
        let chunks = text.split(separator: ";", omittingEmptySubsequences: false)
        var points: [CGPoint] = []
        for chunk in chunks {
            let numbers = chunk.split(separator: ",", omittingEmptySubsequences: false)
                .map { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard numbers.count == 2,
                  let x = numbers[0], let y = numbers[1],
                  x.isFinite, y.isFinite else { return nil }
            points.append(CGPoint(x: x, y: y))
        }
        return points.isEmpty ? nil : points
    }
}
