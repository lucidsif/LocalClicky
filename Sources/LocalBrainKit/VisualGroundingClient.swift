//
//  VisualGroundingClient.swift
//  LocalBrainKit
//
//  SSE early-abort single-target and batched multi-target visual grounding
//  over OpenAICompatClient, supporting norm1000, norm1000yx, norm1, and pixel
//  coordinate conventions with strict bounds checking and sequential fallback.
//

import CoreGraphics
import Foundation

/// Coordinate space and JSON key convention used by a visual grounding model.
public enum GroundingCoordinateConvention: String, Equatable, Sendable, Codable, CaseIterable {
    /// Qwen-VL / Holo `[x, y]` normalized to `0..<1000`, JSON key `"point_2d"`.
    case norm1000
    /// Gemini `[y, x]` normalized to `0..<1000`, JSON key `"point"`.
    case norm1000yx
    /// Normalized fractions `[x, y]` in `0...1`, JSON key `"point"`.
    case norm1
    /// Image pixel coordinates `[x, y]`, JSON key `"point"`.
    case pixels

    /// Expected JSON key for this convention in grounding prompts.
    public var jsonKey: String {
        switch self {
        case .norm1000:
            return "point_2d"
        case .norm1000yx, .norm1, .pixels:
            return "point"
        }
    }

    /// Chooses the recommended coordinate convention for a model identifier.
    public static func recommended(for modelId: String) -> GroundingCoordinateConvention {
        if LocalModels.usesNormalized1000PointingCoordinates(modelId) {
            return .norm1000
        }
        if modelId.lowercased().contains("gemini") {
            return .norm1000yx
        }
        return .pixels
    }

    /// Converts a raw coordinate pair into rounded screenshot pixel coordinates,
    /// returning `nil` if dimensions are invalid, values are non-finite, or the
    /// resulting point falls outside `0..<imageWidth` x `0..<imageHeight`.
    public func toPixels(
        rawFirst: Double,
        rawSecond: Double,
        imageWidth: Int,
        imageHeight: Int
    ) -> CGPoint? {
        guard imageWidth > 0,
              imageHeight > 0,
              rawFirst.isFinite,
              rawSecond.isFinite,
              rawFirst >= 0,
              rawSecond >= 0 else {
            return nil
        }

        let width = Double(imageWidth)
        let height = Double(imageHeight)
        let px: Double
        let py: Double

        switch self {
        case .norm1000:
            px = ((rawFirst / 1000.0) * width).rounded()
            py = ((rawSecond / 1000.0) * height).rounded()
        case .norm1000yx:
            px = ((rawSecond / 1000.0) * width).rounded()
            py = ((rawFirst / 1000.0) * height).rounded()
        case .norm1:
            px = (rawFirst * width).rounded()
            py = (rawSecond * height).rounded()
        case .pixels:
            px = rawFirst.rounded()
            py = rawSecond.rounded()
        }

        guard px.isFinite, py.isFinite, px >= 0, px < width, py >= 0, py < height else {
            return nil
        }

        return CGPoint(x: px == 0 ? 0 : px, y: py == 0 ? 0 : py)
    }
}

/// Raw two-number coordinate pair parsed before convention-specific scaling.
public struct GroundingRawPair: Equatable, Sendable {
    public let first: Double
    public let second: Double

    public init(first: Double, second: Double) {
        self.first = first
        self.second = second
    }
}

/// Incremental parser for SSE early-abort and end-of-stream grounding fallback.
public enum GroundingEarlyStopParser {
    private static let pointTagRegex = try! NSRegularExpression(
        pattern: #"\[POINT\b[^\]]*\]"#,
        options: [.caseInsensitive]
    )
    private static let pointNoneTagRegex = try! NSRegularExpression(
        pattern: #"\[POINT\s*:\s*none\s*\]"#,
        options: [.caseInsensitive]
    )
    private static let jsonNullRegex = try! NSRegularExpression(
        pattern: #"\{[^{}]*(?:"point_2d"|"point")\s*:\s*null\b[^{}]*\}"#,
        options: [.dotMatchesLineSeparators]
    )
    private static let jsonArrayPairRegex = try! NSRegularExpression(
        pattern: #"(?:"point_2d"|"point"|"coordinate")\s*:\s*\[\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*\]"#,
        options: []
    )
    private static let jsonXYObjectRegex = try! NSRegularExpression(
        pattern: #"\{[^{}]*"x"\s*:\s*(-?\d+(?:\.\d+)?)\b[^{}]*"y"\s*:\s*(-?\d+(?:\.\d+)?)\b[^{}]*\}"#,
        options: [.dotMatchesLineSeparators]
    )
    private static let jsonYXObjectRegex = try! NSRegularExpression(
        pattern: #"\{[^{}]*"y"\s*:\s*(-?\d+(?:\.\d+)?)\b[^{}]*"x"\s*:\s*(-?\d+(?:\.\d+)?)\b[^{}]*\}"#,
        options: [.dotMatchesLineSeparators]
    )
    private static let bareBracketPairRegex = try! NSRegularExpression(
        pattern: #"\[\s*(-?\d+(?:\.\d+)?)\s*,\s*(-?\d+(?:\.\d+)?)\s*\]"#,
        options: []
    )

    /// Returns `true` when the non-thinking text contains a closed explicit-none marker
    /// (`[POINT:none]`, `{"point_2d": null}`, or `{"point": null}`).
    public static func isExplicitNone(in text: String) -> Bool {
        let cleaned = SpokenTextSanitizer.stripThinkingBlocks(text)
        let fullRange = NSRange(cleaned.startIndex..., in: cleaned)
        if pointNoneTagRegex.firstMatch(in: cleaned, range: fullRange) != nil {
            return true
        }
        return jsonNullRegex.firstMatch(in: cleaned, range: fullRange) != nil
    }

    /// Parses the first closed, explicitly labelled coordinate pair outside thinking blocks.
    /// Never matches bare `[x, y]` or `(x, y)` prose.
    public static func parseStrictLabelledPair(in text: String) -> GroundingRawPair? {
        parseStrictLabelledPairs(in: text).first
    }

    /// Parses all closed, explicitly labelled coordinate pairs outside thinking blocks in document order.
    public static func parseStrictLabelledPairs(in text: String) -> [GroundingRawPair] {
        let cleaned = SpokenTextSanitizer.stripThinkingBlocks(text)
        guard !cleaned.isEmpty else { return [] }

        let fullRange = NSRange(cleaned.startIndex..., in: cleaned)
        var collected: [(range: NSRange, pair: GroundingRawPair)] = []

        func overlapsExisting(_ candidate: NSRange) -> Bool {
            collected.contains { NSIntersectionRange($0.range, candidate).length > 0 }
        }

        // 1. Closed [POINT:...] / [POINT x="..." y="..."] tags.
        for match in pointTagRegex.matches(in: cleaned, range: fullRange) {
            guard let swiftRange = Range(match.range, in: cleaned) else { continue }
            let tag = PointingTagParser.parse(from: String(cleaned[swiftRange]))
            guard tag.hasPoint,
                  let center = tag.centerInImagePixels,
                  center.x.isFinite,
                  center.y.isFinite else {
                continue
            }
            collected.append((
                match.range,
                GroundingRawPair(first: Double(center.x), second: Double(center.y))
            ))
        }

        // 2. Closed JSON labelled array pairs: "point_2d": [a, b], "point": [a, b], "coordinate": [a, b].
        for match in jsonArrayPairRegex.matches(in: cleaned, range: fullRange) {
            guard !overlapsExisting(match.range),
                  let first = extractDouble(from: cleaned, match: match, group: 1),
                  let second = extractDouble(from: cleaned, match: match, group: 2) else {
                continue
            }
            collected.append((match.range, GroundingRawPair(first: first, second: second)))
        }

        // 3. Closed JSON object pairs: {"x": a, "y": b} or {"y": b, "x": a}.
        for match in jsonXYObjectRegex.matches(in: cleaned, range: fullRange) {
            guard !overlapsExisting(match.range),
                  let x = extractDouble(from: cleaned, match: match, group: 1),
                  let y = extractDouble(from: cleaned, match: match, group: 2) else {
                continue
            }
            collected.append((match.range, GroundingRawPair(first: x, second: y)))
        }

        for match in jsonYXObjectRegex.matches(in: cleaned, range: fullRange) {
            guard !overlapsExisting(match.range),
                  let y = extractDouble(from: cleaned, match: match, group: 1),
                  let x = extractDouble(from: cleaned, match: match, group: 2) else {
                continue
            }
            collected.append((match.range, GroundingRawPair(first: x, second: y)))
        }

        return collected
            .sorted { $0.range.location < $1.range.location }
            .map(\.pair)
    }

    /// Returns `true` when single-target SSE streaming can abort immediately.
    public static func shouldAbortSingleTargetStream(_ accumulatedText: String) -> Bool {
        isExplicitNone(in: accumulatedText) || parseStrictLabelledPair(in: accumulatedText) != nil
    }

    /// Returns `true` when batched SSE streaming has captured at least `expectedCount`
    /// closed, explicitly labelled coordinate pairs.
    public static func shouldAbortBatchStream(_ accumulatedText: String, expectedCount: Int) -> Bool {
        expectedCount > 0 && parseStrictLabelledPairs(in: accumulatedText).count >= expectedCount
    }

    /// End-of-stream fallback parser: strict labelled pair first, then `PointingTagParser`,
    /// then bare `[x, y]` as a final fallback.
    public static func parseFallbackPair(in text: String) -> GroundingRawPair? {
        if let strict = parseStrictLabelledPair(in: text) {
            return strict
        }
        if isExplicitNone(in: text) {
            return nil
        }

        let tag = PointingTagParser.parse(from: text)
        if let center = tag.centerInImagePixels, center.x.isFinite, center.y.isFinite {
            return GroundingRawPair(first: Double(center.x), second: Double(center.y))
        }

        let cleaned = SpokenTextSanitizer.stripThinkingBlocks(text)
        let fullRange = NSRange(cleaned.startIndex..., in: cleaned)
        let matches = bareBracketPairRegex.matches(in: cleaned, range: fullRange)
        if let last = matches.last,
           let first = extractDouble(from: cleaned, match: last, group: 1),
           let second = extractDouble(from: cleaned, match: last, group: 2) {
            return GroundingRawPair(first: first, second: second)
        }
        return nil
    }

    private static func extractDouble(
        from text: String,
        match: NSTextCheckingResult,
        group: Int
    ) -> Double? {
        guard let range = Range(match.range(at: group), in: text),
              let value = Double(text[range]),
              value.isFinite else {
            return nil
        }
        return value
    }
}

/// Prompt and token-budget planner for single and batched visual grounding turns.
public enum BatchGroundingPlanner {
    public static let systemPrompt = "Reply with the JSON object only, no explanation."

    public static func locateSinglePrompt(
        description: String,
        convention: GroundingCoordinateConvention,
        imageWidth: Int,
        imageHeight: Int
    ) -> String {
        let key = convention.jsonKey
        let coordSpec = coordinateSpecDescription(
            convention: convention,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        return """
        Locate the UI element described as: "\(description)"
        Image dimensions: \(imageWidth)x\(imageHeight) pixels.
        Return JSON only using \(coordSpec): {"\(key)": \(pairTemplate(for: convention))}
        If the element is not visible, return: {"\(key)": null}
        """
    }

    public static func locateBatchPrompt(
        descriptions: [String],
        convention: GroundingCoordinateConvention,
        imageWidth: Int,
        imageHeight: Int
    ) -> String {
        let key = convention.jsonKey
        let coordSpec = coordinateSpecDescription(
            convention: convention,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        let numberedList = descriptions.enumerated()
            .map { index, item in "\(index + 1). \(item)" }
            .joined(separator: "\n")
        let pair = pairTemplate(for: convention)
        return """
        Locate each of the following \(descriptions.count) UI elements in order.
        Image dimensions: \(imageWidth)x\(imageHeight) pixels.
        Targets:
        \(numberedList)
        Return a JSON array of \(descriptions.count) objects in the exact same order using \(coordSpec):
        [{"\(key)": \(pair)}, ...]
        """
    }

    public static func maxTokensForBatch(count: Int, baseMaxTokens: Int = 96) -> Int {
        max(baseMaxTokens, 24 * max(1, count) + 32)
    }

    private static func pairTemplate(for convention: GroundingCoordinateConvention) -> String {
        switch convention {
        case .norm1000yx:
            return "[y, x]"
        case .norm1000, .norm1, .pixels:
            return "[x, y]"
        }
    }

    private static func coordinateSpecDescription(
        convention: GroundingCoordinateConvention,
        imageWidth: Int,
        imageHeight: Int
    ) -> String {
        switch convention {
        case .norm1000:
            return "normalized 0..1000 [x, y] coordinates"
        case .norm1000yx:
            return "normalized 0..1000 [y, x] coordinates"
        case .norm1:
            return "normalized 0..1 [x, y] fractions"
        case .pixels:
            return "pixel [x, y] coordinates within 0..<\(imageWidth) x 0..<\(imageHeight)"
        }
    }
}

/// Output from a single or batched visual grounding lookup.
public struct GroundingLocationResult: Equatable, Sendable {
    public let pixelPoint: CGPoint?
    public let rawText: String
    public let abortedEarly: Bool
    public let latencyMs: Double
    public let usedBatchFallback: Bool

    public init(
        pixelPoint: CGPoint?,
        rawText: String,
        abortedEarly: Bool,
        latencyMs: Double,
        usedBatchFallback: Bool
    ) {
        self.pixelPoint = pixelPoint
        self.rawText = rawText
        self.abortedEarly = abortedEarly
        self.latencyMs = latencyMs
        self.usedBatchFallback = usedBatchFallback
    }
}

/// Runs single-target and batched multi-target visual grounding via `OpenAICompatClient.streamChatEarlyAbort`.
public struct VisualGroundingRunner: Sendable {
    private let client: OpenAICompatClient

    public init(client: OpenAICompatClient) {
        self.client = client
    }

    public func locateSingle(
        modelId: String,
        imageJPEG: Data,
        imageWidth: Int,
        imageHeight: Int,
        description: String,
        convention: GroundingCoordinateConvention? = nil,
        numCtx: Int = 4096
    ) async throws -> GroundingLocationResult {
        let effectiveConvention = convention ?? GroundingCoordinateConvention.recommended(for: modelId)
        let prompt = BatchGroundingPlanner.locateSinglePrompt(
            description: description,
            convention: effectiveConvention,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        let request = InferenceChatRequest(
            backend: .studioBroker,
            modelId: modelId,
            messages: [
                .system(BatchGroundingPlanner.systemPrompt),
                .user(prompt, images: [imageJPEG]),
            ],
            thinkingLevel: .off,
            numCtx: numCtx,
            temperature: 0.0,
            maxTokens: BatchGroundingPlanner.maxTokensForBatch(count: 1),
            turn: InferenceTurnHeader.drive
        )

        let (text, metrics, abortedEarly) = try await client.streamChatEarlyAbort(
            request,
            shouldAbort: { accumulated in
                GroundingEarlyStopParser.shouldAbortSingleTargetStream(accumulated)
            }
        )

        let pixelPoint: CGPoint?
        if let pair = GroundingEarlyStopParser.parseFallbackPair(in: text) {
            pixelPoint = effectiveConvention.toPixels(
                rawFirst: pair.first,
                rawSecond: pair.second,
                imageWidth: imageWidth,
                imageHeight: imageHeight
            )
        } else {
            pixelPoint = nil
        }

        return GroundingLocationResult(
            pixelPoint: pixelPoint,
            rawText: text,
            abortedEarly: abortedEarly,
            latencyMs: metrics.totalMs,
            usedBatchFallback: false
        )
    }

    public func locateMany(
        modelId: String,
        imageJPEG: Data,
        imageWidth: Int,
        imageHeight: Int,
        descriptions: [String],
        convention: GroundingCoordinateConvention? = nil,
        numCtx: Int = 4096
    ) async throws -> [GroundingLocationResult] {
        if descriptions.isEmpty {
            return []
        }
        if descriptions.count == 1 {
            let single = try await locateSingle(
                modelId: modelId,
                imageJPEG: imageJPEG,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                description: descriptions[0],
                convention: convention,
                numCtx: numCtx
            )
            return [single]
        }

        let effectiveConvention = convention ?? GroundingCoordinateConvention.recommended(for: modelId)
        let prompt = BatchGroundingPlanner.locateBatchPrompt(
            descriptions: descriptions,
            convention: effectiveConvention,
            imageWidth: imageWidth,
            imageHeight: imageHeight
        )
        let request = InferenceChatRequest(
            backend: .studioBroker,
            modelId: modelId,
            messages: [
                .system(BatchGroundingPlanner.systemPrompt),
                .user(prompt, images: [imageJPEG]),
            ],
            thinkingLevel: .off,
            numCtx: numCtx,
            temperature: 0.0,
            maxTokens: BatchGroundingPlanner.maxTokensForBatch(count: descriptions.count),
            turn: InferenceTurnHeader.drive
        )

        let expectedCount = descriptions.count
        let (text, metrics, abortedEarly) = try await client.streamChatEarlyAbort(
            request,
            shouldAbort: { accumulated in
                GroundingEarlyStopParser.shouldAbortBatchStream(accumulated, expectedCount: expectedCount)
            }
        )

        let strictPairs = GroundingEarlyStopParser.parseStrictLabelledPairs(in: text)
        if strictPairs.count >= expectedCount {
            let convertedPoints = strictPairs.prefix(expectedCount).compactMap { pair in
                effectiveConvention.toPixels(
                    rawFirst: pair.first,
                    rawSecond: pair.second,
                    imageWidth: imageWidth,
                    imageHeight: imageHeight
                )
            }
            if convertedPoints.count == expectedCount {
                return convertedPoints.map { point in
                    GroundingLocationResult(
                        pixelPoint: point,
                        rawText: text,
                        abortedEarly: abortedEarly,
                        latencyMs: metrics.totalMs,
                        usedBatchFallback: false
                    )
                }
            }
        }

        // Batch returned fewer than N valid in-bounds pairs: fall back sequentially.
        var fallbackResults: [GroundingLocationResult] = []
        fallbackResults.reserveCapacity(expectedCount)
        for description in descriptions {
            let single = try await locateSingle(
                modelId: modelId,
                imageJPEG: imageJPEG,
                imageWidth: imageWidth,
                imageHeight: imageHeight,
                description: description,
                convention: effectiveConvention,
                numCtx: numCtx
            )
            fallbackResults.append(
                GroundingLocationResult(
                    pixelPoint: single.pixelPoint,
                    rawText: single.rawText,
                    abortedEarly: single.abortedEarly,
                    latencyMs: single.latencyMs,
                    usedBatchFallback: true
                )
            )
        }
        return fallbackResults
    }
}
