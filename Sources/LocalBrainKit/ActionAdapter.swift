//
//  ActionAdapter.swift
//  LocalBrainKit
//
//  Turns a model reply into one or more AgentActions (capped at `maxBatchActions`).
//  Reads flat JSON ({"action":"click","x":..,"y":..}), multi-action batches
//  ({"thought":"...","actions":[...]}), direct tool calls ({"name":"click","arguments":{...}}),
//  Qwen/Mage computer_use tool calls, and Holo/Qwen3.5 XML <tool_call><function=...>
//  blocks, bare, in a ```json fence or inside <tool_call> tags. A leading <think>
//  block is dropped first. A reply that asks for a shell, terminal or AppleScript
//  is an error, never an action, and so is anything this file cannot map.
//  Nothing is clamped: a coordinate outside 0...1000 is an error.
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

    /// Specific, actionable feedback fed back into `AgentLoop` history so the model can self-correct.
    public var modelFeedback: String {
        switch self {
        case .noAction:
            return "your last reply had no valid JSON action object. reply with {\"action\":...} or {\"actions\":[...]}."
        case .malformed(let field):
            if field == "text" {
                return "invalid, missing, or empty field 'text' in your last action (text must be non-empty). provide non-empty text and reply with valid JSON or compact action lines."
            }
            return "invalid or missing field '\(field)' in your last action. fix '\(field)' and reply with valid JSON."
        case .unknownAction(let name):
            return "unknown action '\(name)'. use an allowed action (click_ref, type_ref, click, double_click, right_click, type, key, scroll, menu, drag, hover, open_app, open_url, wait, ask_user, done)."
        case .refusedChannel(let word):
            return "'\(word)' is not allowed (no shell, terminal, or AppleScript). use GUI actions only."
        case .coordinateOutOfRange:
            return "coordinate out of range (0...1000). use integer x and y between 0 and 1000, or use click_ref with an [eN] ref."
        }
    }
}

/// One or more parsed actions from a single model reply (capped at `ActionAdapter.maxBatchActions`).
public struct ParsedReply: Equatable, Sendable {
    public let actions: [AgentAction]
    public let thought: String?
    public let extraActionsCount: Int

    public var action: AgentAction { actions[0] }
    public var actionCount: Int { actions.count }

    public init(actions: [AgentAction], thought: String? = nil, extraActionsCount: Int = 0) {
        self.actions = actions
        self.thought = thought
        self.extraActionsCount = extraActionsCount
    }

    public init(action: AgentAction, actionCount: Int = 1) {
        self.actions = [action]
        self.thought = nil
        self.extraActionsCount = max(0, actionCount - 1)
    }
}

public enum ActionAdapter {
    public static let maxBatchActions = 6

    static let refusedChannelWords = ["bash", "shell", "terminal", "applescript", "osascript"]
    static let maxWaitSeconds = 30.0
    public static let defaultWaitPredicateSeconds = 8.0
    static let minWaitPredicateSeconds = 0.5
    static let maxWaitPredicateSeconds = 15.0
    static let defaultScrollAmount = 3
    static let maxScrollAmount = 50
    /// Qwen scrolls in pixels; one of our steps is about this many.
    static let pixelsPerScrollStep = 100.0

    private static let directToolNames: Set<String> = [
        "click", "left_click", "double_click", "right_click", "click_ref",
        "type", "type_ref", "key", "scroll",
        "menu", "drag", "hover",
        "open_app", "open_url", "wait",
        "wait_ax_contains", "wait_ax_absent", "wait_screen_changed",
        "ask_user",
        "done", "terminate", "answer",
    ]

    private static let compactDSLVerbs: Set<String> = [
        "click_ref", "click", "left_click", "double_click", "right_click",
        "type_ref", "type", "key", "scroll",
        "menu", "drag", "hover",
        "open_app", "open_url", "wait",
        "wait_ax_contains", "wait_ax_absent", "wait_screen_changed",
        "ask_user",
        "done", "terminate", "answer",
    ]

    private static let commandDispatchVerbs: Set<String> = [
        "run", "exec", "execute", "call", "use", "invoke", "tool", "computer_use",
    ]

    public static func parse(_ reply: String) -> Result<AgentAction, ParseError> {
        parseReply(reply).map(\.action)
    }

    /// Parses one action or a bounded batch of actions (up to `maxBatchActions`).
    /// A refused channel anywhere in the reply fails the whole reply.
    public static func parseReply(_ reply: String) -> Result<ParsedReply, ParseError> {
        let cleaned = withoutThinking(reply)

        // 1) Try Holo / Qwen3.5 XML <tool_call><function=...> blocks first when present.
        let xmlObjects = xmlToolCallObjects(in: cleaned)
        let candidateObjects: [[String: Any]] = xmlObjects.isEmpty ? jsonObjects(in: cleaned) : xmlObjects

        if candidateObjects.isEmpty {
            var lineThought: String?
            var decodedLines: [Result<[AgentAction], ParseError>] = []
            for rawLine in cleaned.components(separatedBy: .newlines) {
                let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
                if lineThought == nil, trimmed.lowercased().hasPrefix("thought:") {
                    let body = String(trimmed.dropFirst("thought:".count))
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !body.isEmpty { lineThought = body }
                }
                if let result = parseActionLine(rawLine) {
                    decodedLines.append(result)
                }
            }
            return finalizeParsedBatches(decodedLines, thought: lineThought)
        }

        var thought: String?
        var decodedBatches: [Result<[AgentAction], ParseError>] = []

        for object in candidateObjects {
            if thought == nil,
               let rawThought = object["thought"] as? String {
                let trimmed = rawThought.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { thought = trimmed }
            }

            if let result = decodeObjectOrBatch(object) {
                decodedBatches.append(result)
            }
        }

        return finalizeParsedBatches(decodedBatches, thought: thought)
    }

    /// Parses a single completed line as either a single-line JSON/XML action object or a compact
    /// one-line action DSL command (e.g. `click_ref e3 "Compose"`).
    ///
    /// Returns `nil` for blank lines, markdown fences, comments, `thought:` lines, partial
    /// multi-line JSON/XML fragments, or non-action prose.
    public static func parseActionLine(_ rawLine: String) -> Result<[AgentAction], ParseError>? {
        let cleaned = rawLine.contains("<")
            ? withoutThinking(rawLine)
            : rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.hasPrefix("```") || cleaned.hasPrefix("//") || cleaned.hasPrefix("#") {
            return nil
        }
        if cleaned.lowercased().hasPrefix("thought:") {
            return nil
        }

        if cleaned.range(of: "<function=", options: .caseInsensitive) != nil {
            let xmlObjects = xmlToolCallObjects(in: cleaned)
            guard !xmlObjects.isEmpty else { return nil }
            return decodeCandidateObjects(xmlObjects)
        }

        if cleaned.hasPrefix("{") || cleaned.range(of: "<tool_call", options: .caseInsensitive) != nil {
            let objects = jsonObjects(in: cleaned)
            guard !objects.isEmpty else { return nil }
            return decodeCandidateObjects(objects)
        }

        return parseCompactActionLine(cleaned)
    }

    private static func decodeObjectOrBatch(_ object: [String: Any]) -> Result<[AgentAction], ParseError>? {
        if let rawBatch = object["actions"] {
            guard let items = rawBatch as? [[String: Any]], !items.isEmpty else {
                return .failure(.malformed("actions"))
            }
            let itemResults = items.map { decode($0) ?? .failure(.malformed("action")) }
            for case .failure(.refusedChannel(let word)) in itemResults {
                return .failure(.refusedChannel(word))
            }
            var batchActions: [AgentAction] = []
            var batchFailure: ParseError?
            for res in itemResults {
                switch res {
                case .success(let expanded):
                    batchActions.append(contentsOf: expanded)
                case .failure(let err):
                    if batchFailure == nil { batchFailure = err }
                }
            }
            if let batchFailure {
                return .failure(batchFailure)
            } else if !batchActions.isEmpty {
                return .success(batchActions)
            }
            return nil
        }
        return decode(object)
    }

    private static func decodeCandidateObjects(_ objects: [[String: Any]]) -> Result<[AgentAction], ParseError>? {
        let decoded = objects.compactMap { decodeObjectOrBatch($0) }
        guard !decoded.isEmpty else { return nil }
        for case .failure(.refusedChannel(let word)) in decoded {
            return .failure(.refusedChannel(word))
        }
        if case .failure(let error) = decoded[0] {
            return .failure(error)
        }
        var actions: [AgentAction] = []
        for entry in decoded {
            if case .success(let list) = entry {
                actions.append(contentsOf: list)
            }
        }
        return actions.isEmpty ? nil : .success(actions)
    }

    private static func finalizeParsedBatches(
        _ decodedBatches: [Result<[AgentAction], ParseError>],
        thought: String?
    ) -> Result<ParsedReply, ParseError> {
        for case .failure(.refusedChannel(let word)) in decodedBatches {
            return .failure(.refusedChannel(word))
        }

        guard let first = decodedBatches.first else {
            return .failure(.noAction)
        }
        if case .failure(let error) = first {
            return .failure(error)
        }

        var allActions: [AgentAction] = []
        for batchResult in decodedBatches {
            if case .success(let actions) = batchResult {
                allActions.append(contentsOf: actions)
            }
        }
        guard !allActions.isEmpty else {
            return .failure(.noAction)
        }

        let kept: [AgentAction]
        let extra: Int
        if allActions.count > maxBatchActions {
            kept = Array(allActions.prefix(maxBatchActions))
            extra = allActions.count - maxBatchActions
        } else {
            kept = allActions
            extra = 0
        }

        return .success(ParsedReply(actions: kept, thought: thought, extraActionsCount: extra))
    }

    // MARK: - Finding the objects

    /// Drops `<think>` / `<thought>` blocks (case-insensitive), unclosed trailing thinking blocks,
    /// and stray closing tags consistently across all backends.
    static func withoutThinking(_ reply: String) -> String {
        SpokenTextSanitizer.stripThinkingBlocks(reply)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Extracts Holo / Qwen3.5 XML `<function=NAME><parameter=K>V</parameter>...</function>` calls
    /// (whether wrapped in `<tool_call>...</tool_call>` or standalone) into tool-call dictionaries.
    private static func xmlToolCallObjects(in text: String) -> [[String: Any]] {
        guard text.range(of: "<function=", options: .caseInsensitive) != nil else { return [] }
        let fnPattern = #"(?is)<function\s*=\s*([a-z0-9_.\-]+)\s*>(.*?)</function>"#
        let paramPattern = #"(?is)<parameter\s*=\s*([a-z0-9_.\-]+)\s*>(.*?)</parameter>"#
        guard let fnRegex = try? NSRegularExpression(pattern: fnPattern),
              let paramRegex = try? NSRegularExpression(pattern: paramPattern) else {
            return []
        }
        let fullRange = NSRange(text.startIndex..., in: text)
        let fnMatches = fnRegex.matches(in: text, range: fullRange)
        guard !fnMatches.isEmpty else { return [] }

        var objects: [[String: Any]] = []
        for fnMatch in fnMatches {
            guard let nameRange = Range(fnMatch.range(at: 1), in: text),
                  let bodyRange = Range(fnMatch.range(at: 2), in: text) else {
                continue
            }
            let functionName = text[nameRange].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = String(text[bodyRange])
            let paramMatches = paramRegex.matches(in: body, range: NSRange(body.startIndex..., in: body))

            var arguments: [String: Any] = [:]
            for pMatch in paramMatches {
                guard let keyRange = Range(pMatch.range(at: 1), in: body),
                      let valRange = Range(pMatch.range(at: 2), in: body) else {
                    continue
                }
                let key = body[keyRange].trimmingCharacters(in: .whitespacesAndNewlines)
                let rawValue = body[valRange].trimmingCharacters(in: .whitespacesAndNewlines)
                arguments[key] = parseXMLParameterValue(rawValue)
            }
            objects.append([
                "name": functionName,
                "arguments": arguments,
            ])
        }
        return objects
    }

    private static func parseXMLParameterValue(_ raw: String) -> Any {
        let lower = raw.lowercased()
        if lower == "true" { return true }
        if lower == "false" { return false }
        if (raw.hasPrefix("[") && raw.hasSuffix("]")) || (raw.hasPrefix("{") && raw.hasSuffix("}")),
           let parsed = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) {
            return parsed
        }
        return raw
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
    private static func decode(_ object: [String: Any]) -> Result<[AgentAction], ParseError>? {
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
        let explicitActionName = arguments["action"] as? String
        guard toolName != nil || explicitActionName != nil else { return nil }

        let named = [toolName, explicitActionName].compactMap { $0?.lowercased() }
        if let word = refusedChannelWords.first(where: { word in named.contains { $0.contains(word) } }) {
            return .failure(.refusedChannel(word))
        }

        let resolvedActionName: String
        if let toolName {
            let lowerTool = toolName.lowercased()
            if lowerTool == "computer_use" {
                guard let explicitActionName else { return .failure(.malformed("action")) }
                resolvedActionName = explicitActionName.lowercased()
            } else if directToolNames.contains(lowerTool) {
                resolvedActionName = lowerTool
            } else {
                return .failure(.unknownAction(toolName))
            }
        } else {
            guard let explicitActionName else { return .failure(.malformed("action")) }
            resolvedActionName = explicitActionName.lowercased()
        }

        return actions(named: resolvedActionName, arguments)
    }

    private static func actions(named name: String, _ fields: [String: Any]) -> Result<[AgentAction], ParseError> {
        switch name {
        case "click_ref":
            guard let ref = normalizedRef(fields["ref"]) else { return .failure(.malformed("ref")) }
            return .success([.clickRef(ref: ref, label: fields["label"] as? String ?? "")])
        case "click", "left_click":
            if let ref = normalizedRef(fields["ref"]) {
                return .success([.clickRef(ref: ref, label: fields["label"] as? String ?? "")])
            }
            if fields["ref"] != nil, !hasPointFields(fields) {
                return .failure(.malformed("ref"))
            }
            return point(fields).map { [.click(x: $0.x, y: $0.y, label: fields["label"] as? String ?? "")] }
        case "double_click":
            return point(fields).map { [.doubleClick(x: $0.x, y: $0.y, label: fields["label"] as? String ?? "")] }
        case "right_click":
            return point(fields).map { [.rightClick(x: $0.x, y: $0.y, label: fields["label"] as? String ?? "")] }
        case "type_ref":
            guard let ref = normalizedRef(fields["ref"]) else { return .failure(.malformed("ref")) }
            guard let text = fields["text"] as? String, !text.isEmpty else { return .failure(.malformed("text")) }
            let primary = AgentAction.typeRef(ref: ref, text: text, into: fields["into"] as? String)
            return .success(isTruthyBool(fields["submit"]) ? [primary, .key(combo: "return")] : [primary])
        case "type":
            if fields["ref"] != nil {
                guard let ref = normalizedRef(fields["ref"]) else { return .failure(.malformed("ref")) }
                guard let text = fields["text"] as? String, !text.isEmpty else { return .failure(.malformed("text")) }
                let primary = AgentAction.typeRef(ref: ref, text: text, into: fields["into"] as? String)
                return .success(isTruthyBool(fields["submit"]) ? [primary, .key(combo: "return")] : [primary])
            }
            guard let text = fields["text"] as? String else { return .failure(.malformed("text")) }
            let primary = AgentAction.type(text: text, into: fields["into"] as? String)
            return .success(isTruthyBool(fields["submit"]) ? [primary, .key(combo: "return")] : [primary])
        case "key":
            let raw = fields["combo"] as? String ?? (fields["keys"] as? [String])?.joined(separator: "+")
            guard let raw, !KeyCombo(raw).key.isEmpty else { return .failure(.malformed("combo")) }
            return .success([.key(combo: KeyCombo(raw).canonical)])
        case "scroll":
            return scroll(fields).map { [$0] }
        case "menu":
            let rawPath = (fields["path"] ?? fields["menu_path"] ?? fields["item"]) as? String
            let trimmed = rawPath?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmed.isEmpty else { return .failure(.malformed("path")) }
            return .success([.menu(path: trimmed)])
        case "drag":
            return drag(fields).map { [$0] }
        case "hover":
            return hover(fields).map { [$0] }
        case "open_app":
            guard let appName = fields["name"] as? String, !appName.isEmpty else { return .failure(.malformed("name")) }
            return .success([.openApp(name: appName)])
        case "open_url":
            guard let url = fields["url"] as? String, !url.isEmpty else { return .failure(.malformed("url")) }
            return .success([.openURL(url)])
        case "wait":
            if fields["ax_contains"] != nil || fields["contains"] != nil {
                guard let rawText = (fields["ax_contains"] ?? fields["contains"]) as? String else {
                    return .failure(.malformed("text"))
                }
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return .failure(.malformed("text")) }
                return waitPredicateTimeout(from: fields).map {
                    [.waitUntil(condition: .axContains(trimmed), timeoutSeconds: $0)]
                }
            }
            if fields["ax_absent"] != nil || fields["absent"] != nil {
                guard let rawText = (fields["ax_absent"] ?? fields["absent"]) as? String else {
                    return .failure(.malformed("text"))
                }
                let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return .failure(.malformed("text")) }
                return waitPredicateTimeout(from: fields).map {
                    [.waitUntil(condition: .axAbsent(trimmed), timeoutSeconds: $0)]
                }
            }
            if fields["screen_changed"] != nil {
                if isTruthyBool(fields["screen_changed"]) {
                    return waitPredicateTimeout(from: fields).map {
                        [.waitUntil(condition: .screenChanged, timeoutSeconds: $0)]
                    }
                }
                if fields["seconds"] == nil && fields["time"] == nil {
                    return .failure(.malformed("screen_changed"))
                }
            }
            guard let seconds = number(fields["seconds"] ?? fields["time"]), seconds >= 0, seconds <= maxWaitSeconds
            else { return .failure(.malformed("seconds")) }
            return .success([.wait(seconds: seconds)])
        case "wait_ax_contains":
            guard let rawText = (fields["text"] ?? fields["ax_contains"] ?? fields["contains"]) as? String else {
                return .failure(.malformed("text"))
            }
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.malformed("text")) }
            return waitPredicateTimeout(from: fields).map {
                [.waitUntil(condition: .axContains(trimmed), timeoutSeconds: $0)]
            }
        case "wait_ax_absent":
            guard let rawText = (fields["text"] ?? fields["ax_absent"] ?? fields["absent"]) as? String else {
                return .failure(.malformed("text"))
            }
            let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.malformed("text")) }
            return waitPredicateTimeout(from: fields).map {
                [.waitUntil(condition: .axAbsent(trimmed), timeoutSeconds: $0)]
            }
        case "wait_screen_changed":
            return waitPredicateTimeout(from: fields).map {
                [.waitUntil(condition: .screenChanged, timeoutSeconds: $0)]
            }
        case "ask_user":
            guard let question = fields["question"] as? String else { return .failure(.malformed("question")) }
            return .success([.askUser(question: question)])
        case "done", "terminate", "answer":
            return .success([.done(summary: (fields["summary"] ?? fields["text"] ?? fields["status"]) as? String ?? "")])
        default:
            return .failure(.unknownAction(name))
        }
    }

    private static func hasPointFields(_ fields: [String: Any]) -> Bool {
        fields["x"] != nil
            || fields["y"] != nil
            || fields["coordinate"] != nil
            || fields["bbox"] != nil
            || fields["box"] != nil
            || fields["point"] != nil
    }

    private static func point(_ fields: [String: Any]) -> Result<(x: Int, y: Int), ParseError> {
        let range = Double(AgentAction.coordinateRange.lowerBound)...Double(AgentAction.coordinateRange.upperBound)

        for key in ["coordinate", "bbox", "box", "point"] {
            if let arr = fields[key] as? [Any] {
                if arr.count == 2 {
                    guard let x = number(arr[0]) else { return .failure(.malformed("x")) }
                    guard let y = number(arr[1]) else { return .failure(.malformed("y")) }
                    guard range.contains(x.rounded()), range.contains(y.rounded()) else {
                        return .failure(.coordinateOutOfRange)
                    }
                    return .success((Int(x.rounded()), Int(y.rounded())))
                }
                if arr.count == 4 {
                    guard let x1 = number(arr[0]),
                          let y1 = number(arr[1]),
                          let x2 = number(arr[2]),
                          let y2 = number(arr[3]) else {
                        return .failure(.malformed(key))
                    }
                    guard range.contains(x1.rounded()),
                          range.contains(y1.rounded()),
                          range.contains(x2.rounded()),
                          range.contains(y2.rounded()) else {
                        return .failure(.coordinateOutOfRange)
                    }
                    let cx = ((x1 + x2) / 2.0).rounded()
                    let cy = ((y1 + y2) / 2.0).rounded()
                    return .success((Int(cx), Int(cy)))
                }
            }
        }

        guard let x = number(fields["x"]) else { return .failure(.malformed("x")) }
        guard let y = number(fields["y"]) else { return .failure(.malformed("y")) }
        guard range.contains(x.rounded()), range.contains(y.rounded()) else {
            return .failure(.coordinateOutOfRange)
        }
        return .success((Int(x.rounded()), Int(y.rounded())))
    }

    /// Our form is direction and amount; Qwen's is pixels, positive up and negative down.
    /// Preserves optional `ref` and/or `x`/`y` (`coordinate`/`bbox`/`box`) via `.scrollAt(...)`.
    private static func scroll(_ fields: [String: Any]) -> Result<AgentAction, ParseError> {
        let direction: ScrollDirection
        let amount: Int

        if let rawPixels = fields["pixels"] {
            guard let pixels = number(rawPixels), pixels.isFinite else {
                return .failure(.malformed("pixels"))
            }
            if pixels != 0 {
                let rawSteps = (abs(pixels) / pixelsPerScrollStep).rounded()
                amount = rawSteps >= Double(maxScrollAmount) ? maxScrollAmount : max(1, Int(rawSteps))
                direction = pixels > 0 ? .up : .down
            } else {
                guard let word = fields["direction"] as? String, let parsedDir = ScrollDirection(rawValue: word.lowercased())
                else { return .failure(.malformed("direction")) }
                direction = parsedDir
                amount = defaultScrollAmount
            }
        } else {
            guard let word = fields["direction"] as? String, let parsedDir = ScrollDirection(rawValue: word.lowercased())
            else { return .failure(.malformed("direction")) }
            direction = parsedDir

            if let rawAmount = fields["amount"] {
                guard let parsedAmount = number(rawAmount), parsedAmount.isFinite else {
                    return .failure(.malformed("amount"))
                }
                let rounded = parsedAmount.rounded()
                guard rounded > 0 else { return .failure(.malformed("amount")) }
                amount = rounded >= Double(maxScrollAmount) ? maxScrollAmount : Int(rounded)
            } else {
                amount = defaultScrollAmount
            }
        }

        let hasRefKey = fields["ref"] != nil
        let ref = normalizedRef(fields["ref"])
        let hasCoords = hasPointFields(fields)

        if hasRefKey && ref == nil && !hasCoords {
            return .failure(.malformed("ref"))
        }

        var targetX: Int?
        var targetY: Int?
        if hasCoords {
            switch point(fields) {
            case .success(let pt):
                targetX = pt.x
                targetY = pt.y
            case .failure(let error):
                return .failure(error)
            }
        }

        if ref != nil || targetX != nil || targetY != nil {
            return .success(.scrollAt(direction: direction, amount: amount, ref: ref, x: targetX, y: targetY))
        }
        return .success(.scroll(direction: direction, amount: amount))
    }

    private static func drag(_ fields: [String: Any]) -> Result<AgentAction, ParseError> {
        let label = fields["label"] as? String ?? ""
        let startResult = dragEndpoint(
            fields,
            pairKeys: ["start_coordinate", "from"],
            xKeys: ["from_x", "start_x"],
            yKeys: ["from_y", "start_y"],
            xFieldName: "from_x",
            yFieldName: "from_y"
        )
        let start: (x: Int, y: Int)
        switch startResult {
        case .success(let pt): start = pt
        case .failure(let error): return .failure(error)
        }

        let endResult = dragEndpoint(
            fields,
            pairKeys: ["end_coordinate", "to"],
            xKeys: ["to_x", "end_x"],
            yKeys: ["to_y", "end_y"],
            xFieldName: "to_x",
            yFieldName: "to_y"
        )
        let end: (x: Int, y: Int)
        switch endResult {
        case .success(let pt): end = pt
        case .failure(let error): return .failure(error)
        }

        return .success(.drag(fromX: start.x, fromY: start.y, toX: end.x, toY: end.y, label: label))
    }

    private static func dragEndpoint(
        _ fields: [String: Any],
        pairKeys: [String],
        xKeys: [String],
        yKeys: [String],
        xFieldName: String,
        yFieldName: String
    ) -> Result<(x: Int, y: Int), ParseError> {
        let range = Double(AgentAction.coordinateRange.lowerBound)...Double(AgentAction.coordinateRange.upperBound)

        for key in pairKeys {
            if let arr = fields[key] as? [Any] {
                guard arr.count == 2 else { return .failure(.malformed(key)) }
                guard let x = number(arr[0]) else { return .failure(.malformed(xFieldName)) }
                guard let y = number(arr[1]) else { return .failure(.malformed(yFieldName)) }
                guard range.contains(x.rounded()), range.contains(y.rounded()) else {
                    return .failure(.coordinateOutOfRange)
                }
                return .success((Int(x.rounded()), Int(y.rounded())))
            }
        }

        let rawX = xKeys.compactMap { fields[$0] }.first
        let rawY = yKeys.compactMap { fields[$0] }.first
        guard let x = number(rawX) else { return .failure(.malformed(xFieldName)) }
        guard let y = number(rawY) else { return .failure(.malformed(yFieldName)) }
        guard range.contains(x.rounded()), range.contains(y.rounded()) else {
            return .failure(.coordinateOutOfRange)
        }
        return .success((Int(x.rounded()), Int(y.rounded())))
    }

    private static func hover(_ fields: [String: Any]) -> Result<AgentAction, ParseError> {
        let label = fields["label"] as? String ?? ""
        let hasRefKey = fields["ref"] != nil
        let ref = normalizedRef(fields["ref"])
        let hasCoords = hasPointFields(fields)

        if hasCoords {
            switch point(fields) {
            case .success(let pt):
                return .success(.hover(x: pt.x, y: pt.y, ref: ref, label: label))
            case .failure(let error):
                return .failure(error)
            }
        }
        if let ref {
            return .success(.hover(x: 0, y: 0, ref: ref, label: label))
        }
        if hasRefKey {
            return .failure(.malformed("ref"))
        }
        switch point(fields) {
        case .success(let pt):
            return .success(.hover(x: pt.x, y: pt.y, ref: nil, label: label))
        case .failure(let error):
            return .failure(error)
        }
    }

    private static func normalizedRef(_ value: Any?) -> String? {
        guard let raw = value as? String else { return nil }
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isTruthyBool(_ value: Any?) -> Bool {
        if let num = value as? NSNumber, CFGetTypeID(num) == CFBooleanGetTypeID() {
            return num.boolValue
        }
        if let boolVal = value as? Bool {
            return boolVal
        }
        if let text = value as? String {
            return text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == "true"
        }
        return false
    }

    private static func number(_ value: Any?) -> Double? {
        if let text = value as? String {
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        if let num = value as? NSNumber {
            if CFGetTypeID(num) == CFBooleanGetTypeID() { return nil }
            return num.doubleValue
        }
        return nil
    }

    private static func waitPredicateTimeout(from fields: [String: Any]) -> Result<Double, ParseError> {
        if let rawMs = fields["timeout_ms"] {
            guard let ms = number(rawMs), ms.isFinite, ms >= 0 else {
                return .failure(.malformed("timeout_ms"))
            }
            return .success(clampWaitPredicateSeconds(ms / 1000.0))
        }
        for key in ["seconds", "timeout", "time"] {
            if let rawSeconds = fields[key] {
                guard let seconds = number(rawSeconds), seconds.isFinite, seconds >= 0 else {
                    return .failure(.malformed(key))
                }
                return .success(clampWaitPredicateSeconds(seconds))
            }
        }
        return .success(defaultWaitPredicateSeconds)
    }

    private static func clampWaitPredicateSeconds(_ rawSeconds: Double) -> Double {
        min(maxWaitPredicateSeconds, max(minWaitPredicateSeconds, rawSeconds))
    }

    // MARK: - Compact one-line action DSL

    private struct LineToken {
        let text: String
        let isQuoted: Bool
    }

    private static func parseCompactActionLine(_ line: String) -> Result<[AgentAction], ParseError>? {
        let (tokens, hasUnclosedQuote) = tokenizeCompactLine(line)
        guard let first = tokens.first, !first.isQuoted else { return nil }

        let rawVerb = first.text.lowercased()
        let verbForChannel = rawVerb.hasSuffix(":") ? String(rawVerb.dropLast()) : rawVerb

        if let word = refusedChannelWords.first(where: { verbForChannel.contains($0) }) {
            return .failure(.refusedChannel(word))
        }

        if rawVerb != "open_app" && (compactDSLVerbs.contains(rawVerb) || commandDispatchVerbs.contains(verbForChannel) || verbForChannel.contains("_")) {
            for token in tokens.dropFirst() where !token.isQuoted {
                let lowered = token.text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ":;,()"))
                let parts = lowered.split(whereSeparator: { $0 == "_" || $0 == "-" }).map(String.init)
                if let word = refusedChannelWords.first(where: { lowered == $0 || parts.contains($0) }) {
                    return .failure(.refusedChannel(word))
                }
            }
        }

        guard compactDSLVerbs.contains(rawVerb) else { return nil }
        if hasUnclosedQuote { return .failure(.malformed("quote")) }

        let args = Array(tokens.dropFirst())
        switch rawVerb {
        case "click_ref":
            guard let firstArg = args.first, let ref = normalizedRef(firstArg.text) else {
                return .failure(.malformed("ref"))
            }
            return .success([.clickRef(ref: ref, label: labelFrom(args.dropFirst()))])

        case "click", "left_click":
            if let firstArg = args.first,
               isRefLiteral(firstArg.text),
               args.count == 1 || Double(args[1].text.trimmingCharacters(in: .whitespacesAndNewlines)) == nil {
                guard let ref = normalizedRef(firstArg.text) else { return .failure(.malformed("ref")) }
                return .success([.clickRef(ref: ref, label: labelFrom(args.dropFirst()))])
            }
            return parsePointArgs(args).map { [.click(x: $0.x, y: $0.y, label: $0.label)] }

        case "double_click":
            return parsePointArgs(args).map { [.doubleClick(x: $0.x, y: $0.y, label: $0.label)] }

        case "right_click":
            return parsePointArgs(args).map { [.rightClick(x: $0.x, y: $0.y, label: $0.label)] }

        case "type_ref":
            guard let refArg = args.first, let ref = normalizedRef(refArg.text) else {
                return .failure(.malformed("ref"))
            }
            guard args.count >= 2, !args[1].text.isEmpty else {
                return .failure(.malformed("text"))
            }
            let (into, shouldSubmit) = parseTypeTrailingArgs(Array(args.dropFirst(2)))
            let primary = AgentAction.typeRef(ref: ref, text: args[1].text, into: into)
            return .success(shouldSubmit ? [primary, .key(combo: "return")] : [primary])

        case "type":
            guard let textArg = args.first else {
                return .failure(.malformed("text"))
            }
            let (into, shouldSubmit) = parseTypeTrailingArgs(Array(args.dropFirst(1)))
            let primary = AgentAction.type(text: textArg.text, into: into)
            return .success(shouldSubmit ? [primary, .key(combo: "return")] : [primary])

        case "key":
            guard !args.isEmpty else { return .failure(.malformed("combo")) }
            let raw = args.count == 1 ? args[0].text : args.map(\.text).joined(separator: "+")
            let combo = KeyCombo(raw)
            guard !combo.key.isEmpty else { return .failure(.malformed("combo")) }
            return .success([.key(combo: combo.canonical)])

        case "scroll":
            return parseCompactScroll(args).map { [$0] }

        case "menu":
            let rawPath = args.count == 1 ? args[0].text : args.map(\.text).joined(separator: " ")
            let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.malformed("path")) }
            return .success([.menu(path: trimmed)])

        case "drag":
            guard args.count >= 1 else { return .failure(.malformed("from_x")) }
            let fx: Int
            switch parseCoordinate(args[0].text, field: "from_x") {
            case .success(let val): fx = val
            case .failure(let err): return .failure(err)
            }
            guard args.count >= 2 else { return .failure(.malformed("from_y")) }
            let fy: Int
            switch parseCoordinate(args[1].text, field: "from_y") {
            case .success(let val): fy = val
            case .failure(let err): return .failure(err)
            }
            guard args.count >= 3 else { return .failure(.malformed("to_x")) }
            let tx: Int
            switch parseCoordinate(args[2].text, field: "to_x") {
            case .success(let val): tx = val
            case .failure(let err): return .failure(err)
            }
            guard args.count >= 4 else { return .failure(.malformed("to_y")) }
            let ty: Int
            switch parseCoordinate(args[3].text, field: "to_y") {
            case .success(let val): ty = val
            case .failure(let err): return .failure(err)
            }
            return .success([.drag(fromX: fx, fromY: fy, toX: tx, toY: ty, label: labelFrom(args.dropFirst(4)))])

        case "hover":
            guard let firstArg = args.first else { return .failure(.malformed("x")) }
            if Double(firstArg.text.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
                return parsePointArgs(args).map { [.hover(x: $0.x, y: $0.y, ref: nil, label: $0.label)] }
            }
            guard let ref = normalizedRef(firstArg.text) else { return .failure(.malformed("ref")) }
            return .success([.hover(x: 0, y: 0, ref: ref, label: labelFrom(args.dropFirst()))])

        case "open_app":
            let rawName = args.count == 1 ? args[0].text : args.map(\.text).joined(separator: " ")
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.malformed("name")) }
            return .success([.openApp(name: trimmed)])

        case "open_url":
            guard let firstArg = args.first else { return .failure(.malformed("url")) }
            let trimmed = firstArg.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return .failure(.malformed("url")) }
            return .success([.openURL(trimmed)])

        case "wait":
            guard let firstArg = args.first,
                  let seconds = number(firstArg.text),
                  seconds.isFinite,
                  seconds >= 0,
                  seconds <= maxWaitSeconds else {
                return .failure(.malformed("seconds"))
            }
            return .success([.wait(seconds: seconds)])

        case "wait_ax_contains":
            return parseCompactWaitText(args).map {
                [.waitUntil(condition: .axContains($0.text), timeoutSeconds: $0.timeout)]
            }

        case "wait_ax_absent":
            return parseCompactWaitText(args).map {
                [.waitUntil(condition: .axAbsent($0.text), timeoutSeconds: $0.timeout)]
            }

        case "wait_screen_changed":
            return parseCompactWaitScreenChanged(args).map {
                [.waitUntil(condition: .screenChanged, timeoutSeconds: $0)]
            }

        case "ask_user":
            guard !args.isEmpty else { return .failure(.malformed("question")) }
            let question = args.count == 1 ? args[0].text : args.map(\.text).joined(separator: " ")
            return .success([.askUser(question: question)])

        case "done", "terminate", "answer":
            let summary = args.isEmpty ? "" : (args.count == 1 ? args[0].text : args.map(\.text).joined(separator: " "))
            return .success([.done(summary: summary)])

        default:
            return nil
        }
    }

    private static func tokenizeCompactLine(_ line: String) -> (tokens: [LineToken], hasUnclosedQuote: Bool) {
        var tokens: [LineToken] = []
        var index = line.startIndex
        while index < line.endIndex {
            while index < line.endIndex, line[index].isWhitespace {
                index = line.index(after: index)
            }
            guard index < line.endIndex else { break }

            let ch = line[index]
            if ch == "\"" || ch == "'" {
                let quote = ch
                index = line.index(after: index)
                var buffer = ""
                var closed = false
                while index < line.endIndex {
                    let current = line[index]
                    if current == "\\" {
                        let next = line.index(after: index)
                        if next < line.endIndex {
                            switch line[next] {
                            case "n": buffer.append("\n")
                            case "r": buffer.append("\r")
                            case "t": buffer.append("\t")
                            case "\"": buffer.append("\"")
                            case "'": buffer.append("'")
                            case "\\": buffer.append("\\")
                            case let other:
                                buffer.append("\\")
                                buffer.append(other)
                            }
                            index = line.index(after: next)
                            continue
                        }
                    }
                    if current == quote {
                        closed = true
                        index = line.index(after: index)
                        break
                    }
                    buffer.append(current)
                    index = line.index(after: index)
                }
                guard closed else {
                    return (tokens, true)
                }
                tokens.append(LineToken(text: buffer, isQuoted: true))
            } else {
                var buffer = ""
                while index < line.endIndex, !line[index].isWhitespace {
                    buffer.append(line[index])
                    index = line.index(after: index)
                }
                tokens.append(LineToken(text: buffer, isQuoted: false))
            }
        }
        return (tokens, false)
    }

    private static func isRefLiteral(_ raw: String) -> Bool {
        var trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") && trimmed.count >= 2 {
            trimmed = String(trimmed.dropFirst().dropLast()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard trimmed.count >= 2 else { return false }
        let lower = trimmed.lowercased()
        guard lower.first == "e" else { return false }
        return lower.dropFirst().allSatisfy(\.isNumber)
    }

    private static func labelFrom(_ tokens: ArraySlice<LineToken>) -> String {
        guard !tokens.isEmpty else { return "" }
        if tokens.count == 1 { return tokens[tokens.startIndex].text }
        return tokens.map(\.text).joined(separator: " ")
    }

    private static func parseTypeTrailingArgs(_ trailing: [LineToken]) -> (into: String?, submit: Bool) {
        guard !trailing.isEmpty else { return (nil, false) }
        var shouldSubmit = false
        var remaining: [LineToken] = []
        for token in trailing {
            let lowered = token.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !token.isQuoted && (lowered == "submit" || lowered == "submit=true") {
                shouldSubmit = true
            } else {
                remaining.append(token)
            }
        }
        guard !remaining.isEmpty else { return (nil, shouldSubmit) }
        if remaining.count == 1 {
            let text = remaining[0].text
            return (text.isEmpty ? nil : text, shouldSubmit)
        }
        return (remaining.map(\.text).joined(separator: " "), shouldSubmit)
    }

    private static func parseCoordinate(_ raw: String, field: String) -> Result<Int, ParseError> {
        guard let value = Double(raw.trimmingCharacters(in: .whitespacesAndNewlines)), !value.isNaN else {
            return .failure(.malformed(field))
        }
        let range = Double(AgentAction.coordinateRange.lowerBound)...Double(AgentAction.coordinateRange.upperBound)
        let rounded = value.rounded()
        guard range.contains(rounded) else {
            return .failure(.coordinateOutOfRange)
        }
        return .success(Int(rounded))
    }

    private static func parsePointArgs(_ args: [LineToken]) -> Result<(x: Int, y: Int, label: String), ParseError> {
        guard args.count >= 1 else { return .failure(.malformed("x")) }
        let x: Int
        switch parseCoordinate(args[0].text, field: "x") {
        case .success(let val): x = val
        case .failure(let err): return .failure(err)
        }
        guard args.count >= 2 else { return .failure(.malformed("y")) }
        let y: Int
        switch parseCoordinate(args[1].text, field: "y") {
        case .success(let val): y = val
        case .failure(let err): return .failure(err)
        }
        return .success((x, y, labelFrom(args.dropFirst(2))))
    }

    private static func parseCompactScroll(_ args: [LineToken]) -> Result<AgentAction, ParseError> {
        guard let dirArg = args.first,
              let direction = ScrollDirection(rawValue: dirArg.text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()) else {
            return .failure(.malformed("direction"))
        }
        var idx = 1
        var amount = defaultScrollAmount
        if idx < args.count,
           let parsedAmount = Double(args[idx].text.trimmingCharacters(in: .whitespacesAndNewlines)) {
            let rounded = parsedAmount.rounded()
            guard parsedAmount.isFinite, rounded > 0 else {
                return .failure(.malformed("amount"))
            }
            amount = rounded >= Double(maxScrollAmount) ? maxScrollAmount : Int(rounded)
            idx += 1
        }

        let rest = Array(args.dropFirst(idx))
        if rest.isEmpty {
            return .success(.scroll(direction: direction, amount: amount))
        }
        if rest.count == 1 {
            if Double(rest[0].text.trimmingCharacters(in: .whitespacesAndNewlines)) != nil {
                return .failure(.malformed("y"))
            }
            guard let ref = normalizedRef(rest[0].text) else {
                return .failure(.malformed("ref"))
            }
            return .success(.scrollAt(direction: direction, amount: amount, ref: ref, x: nil, y: nil))
        }
        if rest.count == 2 {
            let x: Int
            switch parseCoordinate(rest[0].text, field: "x") {
            case .success(let val): x = val
            case .failure(let err): return .failure(err)
            }
            let y: Int
            switch parseCoordinate(rest[1].text, field: "y") {
            case .success(let val): y = val
            case .failure(let err): return .failure(err)
            }
            return .success(.scrollAt(direction: direction, amount: amount, ref: nil, x: x, y: y))
        }
        if Double(rest[0].text.trimmingCharacters(in: .whitespacesAndNewlines)) == nil,
           let ref = normalizedRef(rest[0].text) {
            let x: Int
            switch parseCoordinate(rest[1].text, field: "x") {
            case .success(let val): x = val
            case .failure(let err): return .failure(err)
            }
            let y: Int
            switch parseCoordinate(rest[2].text, field: "y") {
            case .success(let val): y = val
            case .failure(let err): return .failure(err)
            }
            return .success(.scrollAt(direction: direction, amount: amount, ref: ref, x: x, y: y))
        }
        return .failure(.malformed("scroll"))
    }

    private static func parseCompactWaitText(_ args: [LineToken]) -> Result<(text: String, timeout: Double), ParseError> {
        guard !args.isEmpty else { return .failure(.malformed("text")) }
        var timeout = defaultWaitPredicateSeconds
        var textTokens = args
        if args.count >= 2, let last = args.last, !last.isQuoted, let num = number(last.text) {
            guard num.isFinite, num >= 0 else {
                return .failure(.malformed("timeout"))
            }
            let rawSeconds = num >= 100 ? (num / 1000.0) : num
            timeout = clampWaitPredicateSeconds(rawSeconds)
            textTokens = Array(args.dropLast())
        }
        let text = textTokens.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.malformed("text")) }
        return .success((text, timeout))
    }

    private static func parseCompactWaitScreenChanged(_ args: [LineToken]) -> Result<Double, ParseError> {
        guard !args.isEmpty else { return .success(defaultWaitPredicateSeconds) }
        guard args.count == 1, let num = number(args[0].text), num.isFinite, num >= 0 else {
            return .failure(.malformed("timeout"))
        }
        let rawSeconds = num >= 100 ? (num / 1000.0) : num
        return .success(clampWaitPredicateSeconds(rawSeconds))
    }
}
