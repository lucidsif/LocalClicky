//
//  SketchSteps.swift
//  LocalBrainKit
//
//  Reads the reply of a freeform step sketch (SketchPrompts.stepSketch) into steps. A step is one
//  spoken sentence and the SHAPE tags drawn with it. The whole reply is read once, after the stream
//  ends, so the limits are applied in one place and a step's marks bind to its own sentence
//  (CompanionManager closes a step's marks, then queues its sentence, step by step).
//
//  Format: `[STEP] sentence` then the step's tags, one per line. Tag order inside a step does not
//  matter. Forgiving where that costs nothing:
//    - a reply with no [STEP] marker is one step (the old tags-then-sentence shape still works);
//    - tags before the first marker are a step of their own, words before it are dropped;
//    - a chunk with neither a sentence nor a valid tag is not a step.
//  Never guessed: a complete tag that does not validate, a HIGHLIGHT (a sketch marks nothing), and
//  anything past maxSteps steps or maxStepTags tags is dropped and counted, not repaired.
//

import CoreGraphics
import Foundation

public struct SketchStep: Equatable, Sendable {
    /// The spoken sentence. Empty when the step had none.
    public let sentence: String
    /// The step's shapes in the order written, labels already cut to SketchLimits.maxLabelWords.
    public let shapes: [ShapeTag]

    public init(sentence: String, shapes: [ShapeTag]) {
        self.sentence = sentence
        self.shapes = shapes
    }
}

public struct SketchReply: Equatable, Sendable {
    public let steps: [SketchStep]
    /// Complete tags that were not kept: invalid, HIGHLIGHT, or over a limit.
    public let droppedTags: Int

    public var tagCount: Int { steps.reduce(0) { $0 + $1.shapes.count } }
    public var labelCount: Int { steps.reduce(0) { $0 + $1.shapes.filter { $0.label != nil }.count } }
    /// What the app speaks when nothing could be drawn.
    public var isEmpty: Bool { tagCount == 0 }
}

public enum SketchStepParser {
    private static let markerRegex = try! NSRegularExpression(pattern: #"\[STEP\b[^\[\]]*\]"#, options: [.caseInsensitive])

    public static func parse(_ reply: String,
                             maxSteps: Int = SketchLimits.maxSteps,
                             maxTags: Int = SketchLimits.maxStepTags) -> SketchReply {
        let chunks = stepChunks(reply)
        var steps: [SketchStep] = []
        var dropped = 0
        var tagsKept = 0
        for chunk in chunks {
            let (shapes, invalid) = shapes(in: chunk)
            let sentence = sentence(in: chunk)
            dropped += invalid
            guard !shapes.isEmpty || !sentence.isEmpty else { continue }
            if steps.count >= maxSteps {
                dropped += shapes.count
                continue
            }
            let room = max(0, maxTags - tagsKept)
            dropped += max(0, shapes.count - room)
            let kept = shapes.prefix(room).map(cutLabel)
            tagsKept += kept.count
            steps.append(SketchStep(sentence: sentence, shapes: Array(kept)))
        }
        // Tags but not one sentence: say the drawing is there, as the one-step sketch always did.
        if steps.contains(where: { !$0.shapes.isEmpty }), !steps.contains(where: { !$0.sentence.isEmpty }) {
            steps[0] = SketchStep(sentence: SketchLimits.drawnSentence, shapes: steps[0].shapes)
        }
        return SketchReply(steps: steps, droppedTags: dropped)
    }

    /// The text between markers. Words before the first marker are dropped unless they hold a tag.
    private static func stepChunks(_ reply: String) -> [String] {
        let whole = NSRange(reply.startIndex..., in: reply)
        let markers = markerRegex.matches(in: reply, range: whole)
        guard !markers.isEmpty else { return [reply] }
        var chunks: [String] = []
        var cursor = reply.startIndex
        var isFirst = true
        for marker in markers {
            guard let range = Range(marker.range, in: reply) else { continue }
            let chunk = String(reply[cursor..<range.lowerBound])
            if !isFirst || ShapeTagParser.drawingRegex.firstMatch(in: chunk, range: NSRange(chunk.startIndex..., in: chunk)) != nil {
                chunks.append(chunk)
            }
            isFirst = false
            cursor = range.upperBound
        }
        chunks.append(String(reply[cursor...]))
        return chunks
    }

    /// The valid shapes of a chunk, and how many complete tags were not valid shapes.
    private static func shapes(in chunk: String) -> ([ShapeTag], Int) {
        var shapes: [ShapeTag] = []
        var invalid = 0
        let matches = ShapeTagParser.drawingRegex.matches(in: chunk, range: NSRange(chunk.startIndex..., in: chunk))
        for match in matches {
            guard let range = Range(match.range, in: chunk),
                  case .shape(let tag)? = ShapeTagParser.parseTag(String(chunk[range])) else { invalid += 1; continue }
            shapes.append(tag)
        }
        return (shapes, invalid)
    }

    /// The chunk's words: complete tags removed, a tag cut off by the token cap removed, whitespace
    /// (including line breaks) collapsed.
    private static func sentence(in chunk: String) -> String {
        ShapeTagParser.stripAllTags(from: chunk)
            .replacingOccurrences(of: #"\[[^\[\]]*$"#, with: "", options: .regularExpression)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    /// A label is at most maxLabelWords words; the screen number a sketch cannot use is dropped.
    private static func cutLabel(_ tag: ShapeTag) -> ShapeTag {
        let words = (tag.label ?? "").split(whereSeparator: { $0.isWhitespace }).prefix(SketchLimits.maxLabelWords)
        let label = words.isEmpty ? nil : words.joined(separator: " ")
        return ShapeTag(kind: tag.kind, points: tag.points, label: label, screenNumber: nil)
    }
}
