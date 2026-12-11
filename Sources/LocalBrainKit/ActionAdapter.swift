//
//  ActionAdapter.swift
//  LocalBrainKit
//
//  Turns a model reply into one AgentAction. Two shapes are read: our flat JSON object
//  ({"action":"click","x":..,"y":..}) and the Qwen/Mage computer_use tool call
//  ({"name":"computer_use","arguments":{"action":"left_click","coordinate":[x,y]}}), bare, in a ```json
//  fence or inside <tool_call> tags. A leading <think> block is dropped first. A reply that asks for a
//  shell, terminal or AppleScript is an error, never an action, and so is anything this file cannot map.
//  Nothing is clamped: a coordinate outside 0...999 is an error.
//

import Foundation

public enum ParseError: Error, Equatable, Sendable {
    /// The reply holds no action object.
    case noAction
    /// A required field is missing or has the wrong kind; the payload names the field.
    case malformed(String)
    /// An action name this adapter does not map; the payload is that name.
    case unknownAction(String)
    /// The reply asked for a shell, terminal or AppleScript channel; the payload is the word matched.
    case refusedChannel(String)
    case coordinateOutOfRange
}

/// The first action of a reply, and how many actions the reply held (the rest are dropped).
public struct ParsedReply: Equatable, Sendable {
    public let action: AgentAction
    public let actionCount: Int
}

public enum ActionAdapter {
    static let refusedChannelWords = ["bash", "shell", "terminal", "applescript", "osascript"]
    static let maxWaitSeconds = 30.0
    static let defaultScrollAmount = 3
    static let maxScrollAmount = 50
    /// Qwen scrolls in pixels; one of our steps is about this many.
    static let pixelsPerScrollStep = 100.0

    public static func parse(_ reply: String) -> Result<AgentAction, ParseError> {
        parseReply(reply).map(\.action)
    }

    /// Takes the first action. A refused channel anywhere in the reply fails the whole reply.
    public static func parseReply(_ reply: String) -> Result<ParsedReply, ParseError> {
        let results = jsonObjects(in: withoutThinking(reply)).compactMap(decode)
        for case .failure(.refusedChannel(let word)) in results { return .failure(.refusedChannel(word)) }
        switch results.first {
        case nil: return .failure(.noAction)
        case .failure(let error)?: return .failure(error)
        case .success(let action)?: return .success(ParsedReply(action: action, actionCount: results.count))
        }
    }

    // MARK: - Finding the objects

    /// Drops <think>...</think> blocks anywhere in the reply, unclosed trailing <think>, or a stray leading </think>.
    static func withoutThinking(_ reply: String) -> String {
        var text = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        while let open = text.range(of: "<think>") {
            if let close = text.range(of: "</think>", range: open.upperBound..<text.endIndex) {
                text.removeSubrange(open.lowerBound..<close.upperBound)
            } else {
                text.removeSubrange(open.lowerBound..<text.endIndex)
                break
            }
        }
        if let strayClose = text.range(of: "</think>") {
            text = String(text[strayClose.upperBound...])
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Every top-level {...} that parses as a JSON object, in order. Fences, tags, arrays and prose
    /// around them are skipped, and braces inside strings do not count.
    static func jsonObjects(in text: String) -> [[String: Any]] {
        let bytes = Array(text.utf8)
        var objects: [[String: Any]] = []
        var start = 0
        while start < bytes.count {
            guard bytes[start] == UInt8(ascii: "{"), let end = balancedEnd(bytes, from: start),
                  let object = try? JSONSerialization.jsonObject(with: Data(bytes[start...end])) as? [String: Any]
            else { start += 1; continue }
            objects.append(object)
            start = end + 1
        }
        return objects
    }

    private static func balancedEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var inString = false
        var escaped = false
        for index in start..<bytes.count {
            let byte = bytes[index]
            if inString {
                if escaped { escaped = false } else if byte == UInt8(ascii: "\\") { escaped = true }
                else if byte == UInt8(ascii: "\"") { inString = false }
            } else if byte == UInt8(ascii: "\"") {
                inString = true
            } else if byte == UInt8(ascii: "{") {
                depth += 1
            } else if byte == UInt8(ascii: "}") {
                depth -= 1
                if depth == 0 { return index }
            }
        }
        return nil
    }

    // MARK: - Reading one object

    /// Nil for an object that is not an action at all (no "action" and no "name").
    private static func decode(_ object: [String: Any]) -> Result<AgentAction, ParseError>? {
        // A top-level "action" makes it our flat shape, where "name" is an argument (open_app).
        let toolName = object["action"] == nil ? object["name"] as? String : nil
        var arguments = object
        if toolName != nil {
            if let dictionary = object["arguments"] as? [String: Any] {
                arguments = dictionary
            } else if let text = object["arguments"] as? String,
                      let dictionary = try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] {
                arguments = dictionary
            } else {
                arguments = [:]
            }
        }
        let actionName = arguments["action"] as? String
        guard toolName != nil || actionName != nil else { return nil }

        let named = [toolName, actionName].compactMap { $0?.lowercased() }
        if let word = refusedChannelWords.first(where: { word in named.contains { $0.contains(word) } }) {
            return .failure(.refusedChannel(word))
        }
        if let toolName, toolName != "computer_use" { return .failure(.unknownAction(toolName)) }
        guard let actionName else { return .failure(.malformed("action")) }
        return action(named: actionName.lowercased(), arguments)
    }

    private static func action(named name: String, _ fields: [String: Any]) -> Result<AgentAction, ParseError> {
        switch name {
        case "click_ref":
            guard let ref = normalizedRef(fields["ref"]) else { return .failure(.malformed("ref")) }
            return .success(.clickRef(ref: ref, label: fields["label"] as? String ?? ""))
        case "click", "left_click":
            if let ref = normalizedRef(fields["ref"]) {
                return .success(.clickRef(ref: ref, label: fields["label"] as? String ?? ""))
            }
            if fields["ref"] != nil, fields["x"] == nil, fields["coordinate"] == nil {
                return .failure(.malformed("ref"))
            }
            return point(fields).map { .click(x: $0.x, y: $0.y, label: fields["label"] as? String ?? "") }
        case "type_ref":
            guard let ref = normalizedRef(fields["ref"]) else { return .failure(.malformed("ref")) }
            guard let text = fields["text"] as? String, !text.isEmpty else { return .failure(.malformed("text")) }
            return .success(.typeRef(ref: ref, text: text, into: fields["into"] as? String))
        case "type":
            if fields["ref"] != nil {
                guard let ref = normalizedRef(fields["ref"]) else { return .failure(.malformed("ref")) }
                guard let text = fields["text"] as? String, !text.isEmpty else { return .failure(.malformed("text")) }
                return .success(.typeRef(ref: ref, text: text, into: fields["into"] as? String))
            }
            guard let text = fields["text"] as? String else { return .failure(.malformed("text")) }
            return .success(.type(text: text, into: fields["into"] as? String))
        case "key":
            let raw = fields["combo"] as? String ?? (fields["keys"] as? [String])?.joined(separator: "+")
            guard let raw, !KeyCombo(raw).key.isEmpty else { return .failure(.malformed("combo")) }
            return .success(.key(combo: KeyCombo(raw).canonical))
        case "scroll":
            return scroll(fields)
        case "open_app":
            guard let appName = fields["name"] as? String, !appName.isEmpty else { return .failure(.malformed("name")) }
            return .success(.openApp(name: appName))
        case "open_url":
            guard let url = fields["url"] as? String, !url.isEmpty else { return .failure(.malformed("url")) }
            return .success(.openURL(url))
        case "wait":
            guard let seconds = number(fields["seconds"] ?? fields["time"]), seconds >= 0, seconds <= maxWaitSeconds
            else { return .failure(.malformed("seconds")) }
            return .success(.wait(seconds: seconds))
        case "ask_user":
            guard let question = fields["question"] as? String else { return .failure(.malformed("question")) }
            return .success(.askUser(question: question))
        case "done", "terminate", "answer":
            return .success(.done(summary: (fields["summary"] ?? fields["text"] ?? fields["status"]) as? String ?? ""))
        default:
            return .failure(.unknownAction(name))
        }
    }

    private static func point(_ fields: [String: Any]) -> Result<(x: Int, y: Int), ParseError> {
        let pair = (fields["coordinate"] as? [Any]).flatMap { $0.count == 2 ? $0 : nil }
        guard let x = number(pair?[0] ?? fields["x"]) else { return .failure(.malformed("x")) }
        guard let y = number(pair?[1] ?? fields["y"]) else { return .failure(.malformed("y")) }
        let range = Double(AgentAction.coordinateRange.lowerBound)...Double(AgentAction.coordinateRange.upperBound)
        guard range.contains(x.rounded()), range.contains(y.rounded()) else { return .failure(.coordinateOutOfRange) }
        return .success((Int(x.rounded()), Int(y.rounded())))
    }

    /// Our form is direction and amount; Qwen's is pixels, positive up and negative down.
    private static func scroll(_ fields: [String: Any]) -> Result<AgentAction, ParseError> {
        if let rawPixels = fields["pixels"] {
            guard let pixels = number(rawPixels), pixels.isFinite else {
                return .failure(.malformed("pixels"))
            }
            if pixels != 0 {
                let rawSteps = (abs(pixels) / pixelsPerScrollStep).rounded()
                let steps = rawSteps >= Double(maxScrollAmount) ? maxScrollAmount : max(1, Int(rawSteps))
                return .success(.scroll(direction: pixels > 0 ? .up : .down, amount: steps))
            }
        }
        guard let word = fields["direction"] as? String, let direction = ScrollDirection(rawValue: word.lowercased())
        else { return .failure(.malformed("direction")) }
        if let rawAmount = fields["amount"] {
            guard let parsedAmount = number(rawAmount), parsedAmount.isFinite else {
                return .failure(.malformed("amount"))
            }
            let rounded = parsedAmount.rounded()
            guard rounded > 0 else { return .failure(.malformed("amount")) }
            let clamped = rounded >= Double(maxScrollAmount) ? maxScrollAmount : Int(rounded)
            return .success(.scroll(direction: direction, amount: clamped))
        }
        return .success(.scroll(direction: direction, amount: defaultScrollAmount))
    }

    private static func normalizedRef(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func number(_ value: Any?) -> Double? {
        if let text = value as? String { return Double(text) }
        return (value as? NSNumber)?.doubleValue
    }
}
