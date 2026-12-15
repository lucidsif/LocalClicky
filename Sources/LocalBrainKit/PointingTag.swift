//
//  PointingTag.swift
//  LocalBrainKit
//
//  Parses the pointing tag the vision model appends to a screen answer so the
//  blue cursor knows where to fly. The original Clicky used Claude's
//  `[POINT:x,y:label:screenN]`; local vision models (Qwen2.5-VL) like to emit a
//  bounding box `[x1,y1,x2,y2:label]` instead. This parser accepts both — and a
//  bare box with no POINT: prefix — and always reduces to a single center point
//  in the screenshot's pixel coordinate space, which is exactly what the cursor
//  overlay's coordinate mapping expects.
//

import CoreGraphics
import Foundation

public struct PointingTag: Equatable, Sendable {
    /// The response with the pointing tag(s) removed — this is what gets spoken.
    public let spokenText: String
    /// Center of the target in screenshot pixel coordinates (top-left origin),
    /// or nil when the model said "none" or emitted no tag.
    public let centerInImagePixels: CGPoint?
    /// The raw bounding box if the model gave one (lets a caller snap/refine).
    public let boundingBoxInImagePixels: CGRect?
    /// Short element description (e.g. "save button"), or nil.
    public let label: String?
    /// 1-based monitor number if the model targeted a specific screen.
    public let screenNumber: Int?

    public var hasPoint: Bool { centerInImagePixels != nil }
}

public enum PointingTagParser {
    /// Parses (and strips) the pointing tag from a model response.
    public static func parse(from rawResponse: String) -> PointingTag {
        let withoutThinking = SpokenTextSanitizer.stripThinkingBlocks(rawResponse)
        // [SHAPE ...] and [HIGHLIGHT ...] are ink-out tags (ShapeTagParser reads
        // them); drop them first so they never reach the spoken text. POINT
        // parsing below sees the same text it always did.
        let response = ShapeTagParser.stripDrawingTags(from: withoutThinking)
        // 1) Prefer an explicit [POINT:...] tag (what we prompt the model for).
        if let tag = parsePointTag(in: response) { return tag }
        // 2) Fall back to a bare bracket box/point like "[932,415,978,436:REC]"
        //    that vision models emit when they ignore the requested format.
        if let tag = parseBareBracket(in: response) { return tag }
        // 3) Fall back to Holo / Qwen3.5 XML tool call tags.
        if let tag = parseXMLToolCall(in: response) { return tag }
        // 4) Fall back to Holo native JSON ({"x":512,"y":340}, {"point":[...]}, {"coordinate":[...]}, 4-elem bbox).
        if let tag = parseNativeJSON(in: response) { return tag }
        // 5) Fall back to Click(x, y) / click(x, y) or <point>x y</point>.
        if let tag = parseClickOrPointMarkup(in: response) { return tag }
        // 6) No tag at all — the whole response is spoken text.
        return PointingTag(
            spokenText: response.trimmingCharacters(in: .whitespacesAndNewlines),
            centerInImagePixels: nil,
            boundingBoxInImagePixels: nil,
            label: nil,
            screenNumber: nil
        )
    }

    /// Rescales a parsed `PointingTag` from normalized `0...1000` coordinates to
    /// screenshot pixel coordinates when `modelId` is a known normalized-coordinate
    /// model (e.g. Gemma 4, Holo) and the parsed point/box lies within `0...1000`.
    /// Models that already emit raw pixels (e.g. Qwen4, Qwen2.5-VL) are
    /// returned untouched.
    public static func rescaledIfNeeded(
        _ tag: PointingTag,
        modelId: String,
        imageWidth: Int,
        imageHeight: Int
    ) -> PointingTag {
        guard LocalModels.usesNormalized1000PointingCoordinates(modelId),
              imageWidth > 0,
              imageHeight > 0,
              let center = tag.centerInImagePixels,
              center.x >= 0 && center.x <= 1000 && center.y >= 0 && center.y <= 1000 else {
            return tag
        }

        let sx = CGFloat(imageWidth) / 1000.0
        let sy = CGFloat(imageHeight) / 1000.0
        let scaledCenter = CGPoint(x: (center.x * sx).rounded(), y: (center.y * sy).rounded())

        var scaledBox: CGRect?
        if let box = tag.boundingBoxInImagePixels {
            guard box.minX >= 0 && box.maxX <= 1000 && box.minY >= 0 && box.maxY <= 1000 else {
                return tag
            }
            scaledBox = CGRect(
                x: (box.origin.x * sx).rounded(),
                y: (box.origin.y * sy).rounded(),
                width: (box.size.width * sx).rounded(),
                height: (box.size.height * sy).rounded()
            )
        }

        return PointingTag(
            spokenText: tag.spokenText,
            centerInImagePixels: scaledCenter,
            boundingBoxInImagePixels: scaledBox,
            label: tag.label,
            screenNumber: tag.screenNumber
        )
    }

    // MARK: - [POINT:...] form

    private static func parsePointTag(in response: String) -> PointingTag? {
        // Match ANY [POINT ...] tag and strip them all from the spoken text. We
        // accept two shapes the local vision models actually emit:
        //   • classic  "[POINT:1100,42:color inspector]"
        //   • attribute "[POINT x=\"736\" y=\"45\"]"  (what qwen2.5-vl emits — its
        //     pointing output is unreliable if we only accept the colon form).
        let pattern = #"\[POINT\b[^\]]*\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        let fullRange = NSRange(response.startIndex..., in: response)
        let matches = regex.matches(in: response, range: fullRange)
        guard let lastMatch = matches.last,
              let tagRange = Range(lastMatch.range, in: response) else {
            return nil
        }

        let spokenText = stripAllTagRanges(matches.map { $0.range }, from: response)

        // Inner payload: the tag with its brackets and the leading "POINT" /
        // optional ":" removed.
        var inner = String(response[tagRange])
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
        if let keyword = inner.range(of: #"(?i)^\s*POINT\s*:?"#, options: .regularExpression) {
            inner.removeSubrange(keyword)
        }
        inner = inner.trimmingCharacters(in: .whitespaces)

        if inner.lowercased() == "none" || inner.isEmpty {
            return PointingTag(spokenText: spokenText, centerInImagePixels: nil,
                               boundingBoxInImagePixels: nil, label: "none", screenNumber: nil)
        }

        // Attribute form (x="..", y="..") first; fall back to the colon/comma form.
        let parsed = parseAttributeCoords(inner) ?? parseCoordinatePayload(inner)
        return PointingTag(
            spokenText: spokenText,
            centerInImagePixels: parsed.center,
            boundingBoxInImagePixels: parsed.box,
            label: parsed.label,
            screenNumber: parsed.screenNumber
        )
    }

    /// Parses an attribute-style payload like `x="736" y="45"` or
    /// `x1="10" y1="20" x2="30" y2="40" label="save"`. Returns nil if there's no
    /// `x`/`y` attribute (so the caller falls back to the colon/comma parser).
    private static func parseAttributeCoords(_ inner: String) -> ParsedPayload? {
        func number(_ key: String) -> Double? {
            let pattern = "(?i)\\b\(key)\\s*=\\s*\"?(-?\\d+(?:\\.\\d+)?)\"?"
            guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
            let range = NSRange(inner.startIndex..., in: inner)
            guard let match = regex.firstMatch(in: inner, range: range),
                  let group = Range(match.range(at: 1), in: inner) else { return nil }
            return Double(inner[group])
        }
        guard let x = number("x") ?? number("x1"), let y = number("y") ?? number("y1") else { return nil }
        var result = ParsedPayload()
        if let x2 = number("x2"), let y2 = number("y2") {
            result.box = CGRect(x: x, y: y, width: x2 - x, height: y2 - y)
            result.center = CGPoint(x: (x + x2) / 2, y: (y + y2) / 2)
        } else {
            result.center = CGPoint(x: x, y: y)
        }
        if let regex = try? NSRegularExpression(pattern: "(?i)\\blabel\\s*=\\s*\"([^\"]+)\""),
           let match = regex.firstMatch(in: inner, range: NSRange(inner.startIndex..., in: inner)),
           let group = Range(match.range(at: 1), in: inner) {
            result.label = String(inner[group])
        }
        return result
    }

    // MARK: - Bare "[x,y:label]" / "[x1,y1,x2,y2:label]" form

    private static func parseBareBracket(in response: String) -> PointingTag? {
        // Require at least a "number,number" pair and a non-empty label, so we
        // don't match arbitrary bracketed prose like "[1]" or "[note]".
        let pattern = #"\[\s*(\d{1,5}\s*,\s*\d{1,5}(?:\s*,\s*\d{1,5}\s*,\s*\d{1,5})?)\s*:\s*([^\]]+?)\s*\]"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else { return nil }
        let fullRange = NSRange(response.startIndex..., in: response)
        let matches = regex.matches(in: response, range: fullRange)
        guard let lastMatch = matches.last,
              let payloadRange = Range(lastMatch.range, in: response) else { return nil }

        let spokenText = stripAllTagRanges(matches.map { $0.range }, from: response)
        let inner = String(response[payloadRange].dropFirst().dropLast()) // strip [ ]
        let parsed = parseCoordinatePayload(inner)
        guard parsed.center != nil else { return nil }
        return PointingTag(
            spokenText: spokenText,
            centerInImagePixels: parsed.center,
            boundingBoxInImagePixels: parsed.box,
            label: parsed.label,
            screenNumber: parsed.screenNumber
        )
    }

    // MARK: - Holo / Qwen3.5 XML <tool_call> fallback

    private static func parseXMLToolCall(in response: String) -> PointingTag? {
        let blockPattern = #"(?is)<tool_call>\s*(?:<function\s*=\s*[^>]+>)?(.*?)(?:</function>)?\s*</tool_call>"#
        guard let blockRegex = try? NSRegularExpression(pattern: blockPattern),
              let paramRegex = try? NSRegularExpression(pattern: #"(?is)<parameter\s*=\s*([a-z0-9_]+)\s*>(.*?)</parameter>"#) else {
            return nil
        }
        let fullRange = NSRange(response.startIndex..., in: response)
        let matches = blockRegex.matches(in: response, range: fullRange)
        guard !matches.isEmpty else { return nil }

        var parsedMatches: [(range: NSRange, payload: ParsedPayload)] = []
        for match in matches {
            guard let bodyRange = Range(match.range(at: 1), in: response) else { continue }
            let body = String(response[bodyRange])
            let paramMatches = paramRegex.matches(in: body, range: NSRange(body.startIndex..., in: body))
            var params: [String: String] = [:]
            for p in paramMatches {
                guard let keyRange = Range(p.range(at: 1), in: body),
                      let valRange = Range(p.range(at: 2), in: body) else { continue }
                let key = body[keyRange].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                let val = body[valRange].trimmingCharacters(in: .whitespacesAndNewlines)
                params[key] = val
            }
            if let payload = extractPayloadFromKeyValues(params) {
                parsedMatches.append((match.range, payload))
            }
        }
        guard let last = parsedMatches.last else { return nil }
        let spokenText = stripAllTagRanges(parsedMatches.map(\.range), from: response)
        return PointingTag(
            spokenText: spokenText,
            centerInImagePixels: last.payload.center,
            boundingBoxInImagePixels: last.payload.box,
            label: last.payload.label,
            screenNumber: last.payload.screenNumber
        )
    }

    private static func extractPayloadFromKeyValues(_ params: [String: String]) -> ParsedPayload? {
        var result = ParsedPayload()
        if let label = params["label"], !label.isEmpty {
            result.label = label
        }
        if let xStr = params["x"], let yStr = params["y"],
           let x = Double(xStr), let y = Double(yStr), x.isFinite, y.isFinite {
            result.center = CGPoint(x: x, y: y)
            return result
        }
        for key in ["coordinate", "point", "bbox", "box"] {
            if let raw = params[key],
               let numbers = parseNumberList(from: raw),
               let geometry = geometryFromNumbers(numbers) {
                result.center = geometry.center
                result.box = geometry.box
                return result
            }
        }
        return nil
    }

    // MARK: - Holo native JSON fallback

    private static func parseNativeJSON(in response: String) -> PointingTag? {
        let bytes = Array(response.utf8)
        var found: [(range: NSRange, payload: ParsedPayload)] = []
        var idx = 0
        while idx < bytes.count {
            guard bytes[idx] == UInt8(ascii: "{"),
                  let end = balancedJSONEnd(bytes, from: idx) else {
                idx += 1
                continue
            }
            let sliceData = Data(bytes[idx...end])
            if let obj = try? JSONSerialization.jsonObject(with: sliceData) as? [String: Any],
               let payload = extractPayloadFromJSONObject(obj) {
                let swiftStart = response.utf8.index(response.utf8.startIndex, offsetBy: idx)
                let swiftEnd = response.utf8.index(response.utf8.startIndex, offsetBy: end + 1)
                let nsRange = NSRange(swiftStart..<swiftEnd, in: response)
                found.append((nsRange, payload))
                idx = end + 1
                continue
            }
            idx += 1
        }
        guard let last = found.last else { return nil }
        let stripped = stripAllTagRanges(found.map(\.range), from: response)
        let spokenText = cleanEmptyCodeFences(stripped)
        return PointingTag(
            spokenText: spokenText,
            centerInImagePixels: last.payload.center,
            boundingBoxInImagePixels: last.payload.box,
            label: last.payload.label,
            screenNumber: last.payload.screenNumber
        )
    }

    private static func balancedJSONEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        for i in start..<bytes.count {
            let b = bytes[i]
            if inString {
                if escaped { escaped = false }
                else if b == UInt8(ascii: "\\") { escaped = true }
                else if b == UInt8(ascii: "\"") { inString = false }
            } else if b == UInt8(ascii: "\"") {
                inString = true
            } else if b == UInt8(ascii: "{") {
                depth += 1
            } else if b == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { return i }
            }
        }
        return nil
    }

    private static func extractPayloadFromJSONObject(_ obj: [String: Any]) -> ParsedPayload? {
        // Support wrapper {"name":"click","arguments":{...}} too.
        let fields: [String: Any]
        if let args = obj["arguments"] as? [String: Any] {
            fields = args
        } else if let argsStr = obj["arguments"] as? String,
                  let parsedArgs = try? JSONSerialization.jsonObject(with: Data(argsStr.utf8)) as? [String: Any] {
            fields = parsedArgs
        } else {
            fields = obj
        }

        var result = ParsedPayload()
        if let label = (fields["label"] ?? obj["label"]) as? String,
           !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.label = label.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if let x = jsonDouble(fields["x"]), let y = jsonDouble(fields["y"]) {
            result.center = CGPoint(x: x, y: y)
            return result
        }

        for key in ["point", "coordinate", "bbox", "box"] {
            if let arr = fields[key] as? [Any] {
                let nums = arr.compactMap(jsonDouble)
                if nums.count == arr.count, let geometry = geometryFromNumbers(nums) {
                    result.center = geometry.center
                    result.box = geometry.box
                    return result
                }
            }
        }
        return nil
    }

    private static func jsonDouble(_ value: Any?) -> Double? {
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            let d = num.doubleValue
            return d.isFinite ? d : nil
        }
        if let s = value as? String, let d = Double(s.trimmingCharacters(in: .whitespaces)), d.isFinite {
            return d
        }
        return nil
    }

    // MARK: - Click(x, y) and <point>x y</point> fallbacks

    private static func parseClickOrPointMarkup(in response: String) -> PointingTag? {
        let patterns: [String] = [
            #"(?i)\bclick\s*\(\s*(?:x\s*=\s*)?(-?\d+(?:\.\d+)?)\s*,\s*(?:y\s*=\s*)?(-?\d+(?:\.\d+)?)\s*\)"#,
            #"(?i)<point\b[^>]*>\s*(-?\d+(?:\.\d+)?)\s*[,\s]\s*(-?\d+(?:\.\d+)?)\s*</point>"#,
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let fullRange = NSRange(response.startIndex..., in: response)
            let matches = regex.matches(in: response, range: fullRange)
            guard let last = matches.last,
                  let xRange = Range(last.range(at: 1), in: response),
                  let yRange = Range(last.range(at: 2), in: response),
                  let x = Double(response[xRange]),
                  let y = Double(response[yRange]),
                  x.isFinite, y.isFinite else {
                continue
            }
            let spokenText = stripAllTagRanges(matches.map(\.range), from: response)
            return PointingTag(
                spokenText: spokenText,
                centerInImagePixels: CGPoint(x: x, y: y),
                boundingBoxInImagePixels: nil,
                label: nil,
                screenNumber: nil
            )
        }
        return nil
    }

    private static func parseNumberList(from raw: String) -> [Double]? {
        let cleaned = raw
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .replacingOccurrences(of: "(", with: "")
            .replacingOccurrences(of: ")", with: "")
        let nums = cleaned
            .split(whereSeparator: { $0 == "," || $0.isWhitespace })
            .compactMap { Double($0) }
            .filter(\.isFinite)
        return nums.isEmpty ? nil : nums
    }

    private static func geometryFromNumbers(_ numbers: [Double]) -> (center: CGPoint, box: CGRect?)? {
        if numbers.count == 4 {
            let x1 = numbers[0], y1 = numbers[1], x2 = numbers[2], y2 = numbers[3]
            let minX = min(x1, x2), maxX = max(x1, x2)
            let minY = min(y1, y2), maxY = max(y1, y2)
            let box = CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
            return (CGPoint(x: (minX + maxX) / 2.0, y: (minY + maxY) / 2.0), box)
        }
        if numbers.count == 2 {
            return (CGPoint(x: numbers[0], y: numbers[1]), nil)
        }
        return nil
    }

    private static func cleanEmptyCodeFences(_ text: String) -> String {
        text.replacingOccurrences(
            of: #"(?is)```(?:json|xml)?\s*```"#,
            with: "",
            options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Shared payload parsing

    private struct ParsedPayload {
        var center: CGPoint?
        var box: CGRect?
        var label: String?
        var screenNumber: Int?
    }

    /// Parses a payload like "x,y:label", "x1,y1,x2,y2:label", or
    /// "x,y:label:screen2" into a center point (+ optional box, label, screen).
    private static func parseCoordinatePayload(_ payload: String) -> ParsedPayload {
        var result = ParsedPayload()

        // Pull out a trailing/anywhere "screenN" segment first.
        var working = payload
        if let screenRange = working.range(of: #"screen\s*\d+"#, options: [.regularExpression, .caseInsensitive]) {
            let screenToken = working[screenRange]
            if let digits = screenToken.range(of: #"\d+"#, options: .regularExpression) {
                result.screenNumber = Int(screenToken[digits])
            }
            working.removeSubrange(screenRange)
        }

        let segments = working.split(separator: ":", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: CharacterSet(charactersIn: " ,"))
        }

        // The coordinate segment is the segment holding the coordinate numbers (at least two numbers, or first with digits).
        let numberIndex = segments.firstIndex(where: {
            $0.split(whereSeparator: { $0 == "," || $0 == " " }).compactMap { Double($0) }.count >= 2
        }) ?? segments.firstIndex(where: { $0.range(of: #"\d"#, options: .regularExpression) != nil })
        let numberSegment = numberIndex.map { segments[$0] } ?? ""
        let numbers = numberSegment
            .split(whereSeparator: { $0 == "," || $0 == " " })
            .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }

        if numbers.count >= 4 {
            let box = CGRect(x: numbers[0], y: numbers[1],
                             width: numbers[2] - numbers[0], height: numbers[3] - numbers[1])
            result.box = box
            result.center = CGPoint(x: (numbers[0] + numbers[2]) / 2, y: (numbers[1] + numbers[3]) / 2)
        } else if numbers.count >= 2 {
            result.center = CGPoint(x: numbers[0], y: numbers[1])
        }

        // The label is the first non-empty, non-coordinate, non-screen segment (allowing short numeric labels like "7" or "404").
        if let labelIndex = segments.indices.first(where: { index in
            index != numberIndex
                && !segments[index].isEmpty
                && segments[index].lowercased().hasPrefix("screen") == false
        }) {
            result.label = segments[labelIndex]
        }

        return result
    }

    /// Removes every matched tag range from the response and tidies whitespace,
    /// leaving the clean text to be spoken aloud.
    private static func stripAllTagRanges(_ ranges: [NSRange], from response: String) -> String {
        var stripped = response
        // Remove from last to first so earlier ranges stay valid as we mutate.
        for nsRange in ranges.sorted(by: { $0.location > $1.location }) {
            if let swiftRange = Range(nsRange, in: stripped) {
                stripped.removeSubrange(swiftRange)
            }
        }
        return stripped.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
