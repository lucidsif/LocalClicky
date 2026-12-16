//
//  StreamingActionLineParser.swift
//  LocalBrainKit
//
//  Incremental, Sendable value-type parser for streamed Computer Use model replies.
//  Strips `<think>...</think>` / `<thought>...</thought>` blocks across arbitrary token
//  chunk boundaries and emits executable action batches as soon as each line completes.
//

import Foundation

public struct StreamingActionLineParser: Sendable {
    public enum StreamEvent: Equatable, Sendable {
        case actions([AgentAction])
        case refusedChannel(String)
    }

    public private(set) var emittedCount: Int = 0
    public private(set) var wasRefused: Bool = false
    public private(set) var refusedWord: String?
    public private(set) var haltedOnError: ParseError?
    public private(set) var accumulatedText: String = ""

    private let maxActions: Int
    private var pendingTagBuffer: String = ""
    private var insideThinkBlock: Bool = false
    private var activeThinkTag: String = "think"
    private var lineBuffer: String = ""
    private var jsonNestingDepth: Int = 0
    private var finished: Bool = false

    public init(maxActions: Int = ActionAdapter.maxBatchActions) {
        self.maxActions = max(0, maxActions)
    }

    /// Consumes the next streamed text delta and returns any action batches (or refusal)
    /// completed by this chunk.
    public mutating func consume(_ delta: String) -> [StreamEvent] {
        guard !finished, !delta.isEmpty else { return [] }
        accumulatedText.append(delta)
        pendingTagBuffer.append(delta)
        return drainTagBuffer()
    }

    /// Flushes any trailing line buffer after the stream ends.
    public mutating func finish() -> [StreamEvent] {
        guard !finished else { return [] }
        finished = true

        var events: [StreamEvent] = []
        if !insideThinkBlock && !pendingTagBuffer.isEmpty {
            if !Self.isUnclosedThinkingPrefix(pendingTagBuffer) {
                events.append(contentsOf: appendCleanText(pendingTagBuffer))
            }
        }
        pendingTagBuffer.removeAll(keepingCapacity: false)

        if !lineBuffer.isEmpty {
            let trailing = lineBuffer
            lineBuffer.removeAll(keepingCapacity: false)
            events.append(contentsOf: processCompletedLine(trailing))
        }
        return events
    }

    // MARK: - Streaming <think> / <thought> Filter

    private mutating func drainTagBuffer() -> [StreamEvent] {
        var events: [StreamEvent] = []

        while !pendingTagBuffer.isEmpty {
            if !insideThinkBlock {
                guard let ltIndex = pendingTagBuffer.firstIndex(of: "<") else {
                    let clean = pendingTagBuffer
                    pendingTagBuffer.removeAll(keepingCapacity: true)
                    events.append(contentsOf: appendCleanText(clean))
                    break
                }

                if ltIndex > pendingTagBuffer.startIndex {
                    let prefix = String(pendingTagBuffer[..<ltIndex])
                    pendingTagBuffer.removeSubrange(..<ltIndex)
                    events.append(contentsOf: appendCleanText(prefix))
                }

                // `pendingTagBuffer` now starts with `<`.
                if let match = Self.matchCompleteOpenThinkTag(in: pendingTagBuffer) {
                    insideThinkBlock = true
                    activeThinkTag = match.tagName
                    pendingTagBuffer.removeSubrange(..<match.endIndex)
                    continue
                }

                if Self.couldBePartialOpenThinkTag(pendingTagBuffer) {
                    // Hold buffer until more characters arrive.
                    break
                }

                // Not a `<think>` / `<thought>` tag (e.g. `<tool_call>` or `<`).
                let firstChar = String(pendingTagBuffer.removeFirst())
                events.append(contentsOf: appendCleanText(firstChar))
            } else {
                guard let ltIndex = pendingTagBuffer.firstIndex(of: "<") else {
                    pendingTagBuffer.removeAll(keepingCapacity: true)
                    break
                }

                if ltIndex > pendingTagBuffer.startIndex {
                    pendingTagBuffer.removeSubrange(..<ltIndex)
                }

                if let endIndex = Self.matchCompleteCloseThinkTag(in: pendingTagBuffer, tagName: activeThinkTag) {
                    insideThinkBlock = false
                    pendingTagBuffer.removeSubrange(..<endIndex)
                    continue
                }

                if Self.couldBePartialCloseThinkTag(pendingTagBuffer, tagName: activeThinkTag) {
                    break
                }

                pendingTagBuffer.removeFirst()
            }
        }

        return events
    }

    private static func matchCompleteOpenThinkTag(in text: String) -> (tagName: String, endIndex: String.Index)? {
        let lower = text.lowercased()
        for tag in ["think", "thought"] {
            let prefix = "<\(tag)"
            guard lower.hasPrefix(prefix) else { continue }
            let afterPrefix = text.index(text.startIndex, offsetBy: prefix.count)
            guard afterPrefix < text.endIndex else { return nil }
            let nextChar = text[afterPrefix]
            guard nextChar == ">" || nextChar.isWhitespace else { continue }
            guard let closeIdx = text[afterPrefix...].firstIndex(of: ">") else { return nil }
            return (tag, text.index(after: closeIdx))
        }
        return nil
    }

    private static func couldBePartialOpenThinkTag(_ text: String) -> Bool {
        let lower = text.lowercased()
        for tag in ["think", "thought"] {
            let openPrefix = "<\(tag)"
            if openPrefix.hasPrefix(lower) { return true }
            if lower.hasPrefix(openPrefix) {
                let afterPrefix = lower.index(lower.startIndex, offsetBy: openPrefix.count)
                if afterPrefix == lower.endIndex { return true }
                let nextChar = lower[afterPrefix]
                if nextChar.isWhitespace && !lower[afterPrefix...].contains(">") {
                    return true
                }
            }
        }
        return false
    }

    private static func matchCompleteCloseThinkTag(in text: String, tagName: String) -> String.Index? {
        let lower = text.lowercased()
        let prefix = "</\(tagName)"
        guard lower.hasPrefix(prefix) else { return nil }
        var cursor = text.index(text.startIndex, offsetBy: prefix.count)
        while cursor < text.endIndex, text[cursor].isWhitespace {
            cursor = text.index(after: cursor)
        }
        guard cursor < text.endIndex, text[cursor] == ">" else { return nil }
        return text.index(after: cursor)
    }

    private static func couldBePartialCloseThinkTag(_ text: String, tagName: String) -> Bool {
        let lower = text.lowercased()
        let closePrefix = "</\(tagName)"
        if closePrefix.hasPrefix(lower) { return true }
        if lower.hasPrefix(closePrefix) {
            let rest = lower.dropFirst(closePrefix.count)
            return rest.allSatisfy(\.isWhitespace)
        }
        return false
    }

    private static func isUnclosedThinkingPrefix(_ text: String) -> Bool {
        let lower = text.lowercased()
        for tag in ["think", "thought"] {
            let prefix = "<\(tag)"
            if lower == prefix { return true }
            if lower.hasPrefix(prefix) {
                let next = lower[lower.index(lower.startIndex, offsetBy: prefix.count)]
                if next.isWhitespace { return true }
            }
        }
        return false
    }

    // MARK: - Line Splitting & Dispatch

    private mutating func appendCleanText(_ clean: String) -> [StreamEvent] {
        guard !clean.isEmpty else { return [] }
        lineBuffer.append(clean)

        var events: [StreamEvent] = []
        while let newlineIndex = lineBuffer.firstIndex(of: "\n") {
            let line = String(lineBuffer[..<newlineIndex])
            lineBuffer.removeSubrange(...newlineIndex)
            events.append(contentsOf: processCompletedLine(line))
        }
        return events
    }

    private mutating func processCompletedLine(_ rawLine: String) -> [StreamEvent] {
        guard !wasRefused, haltedOnError == nil else { return [] }

        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        // Defer multi-line JSON objects / arrays so `AgentLoop` falls back to `ActionAdapter.parseReply(fullReply)`.
        if jsonNestingDepth > 0 {
            jsonNestingDepth = Self.updatedJSONNestingDepth(for: trimmed, startingDepth: jsonNestingDepth)
            return []
        }

        if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") {
            let endDepth = Self.updatedJSONNestingDepth(for: trimmed, startingDepth: 0)
            if endDepth > 0 {
                jsonNestingDepth = endDepth
                return []
            }
        }

        guard let parsed = ActionAdapter.parseActionLine(rawLine) else {
            return []
        }

        switch parsed {
        case .failure(.refusedChannel(let word)):
            wasRefused = true
            refusedWord = word
            return [.refusedChannel(word)]
        case .failure(let error):
            // Stop emitting subsequent lines (e.g., a trailing `done`) once a completed
            // non-JSON-fragment line fails validation (such as `coordinateOutOfRange`).
            if emittedCount > 0 {
                haltedOnError = error
            }
            return []
        case .success(let actions):
            let remaining = maxActions - emittedCount
            guard remaining > 0 else { return [] }
            let kept = Array(actions.prefix(remaining))
            guard !kept.isEmpty else { return [] }
            emittedCount += kept.count
            return [.actions(kept)]
        }
    }

    private static func updatedJSONNestingDepth(for line: String, startingDepth: Int) -> Int {
        var depth = startingDepth
        var inString = false
        var escaped = false

        for byte in line.utf8 {
            if inString {
                if escaped {
                    escaped = false
                } else if byte == UInt8(ascii: "\\") {
                    escaped = true
                } else if byte == UInt8(ascii: "\"") {
                    inString = false
                }
                continue
            }

            switch byte {
            case UInt8(ascii: "\""):
                inString = true
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                depth += 1
            case UInt8(ascii: "}"), UInt8(ascii: "]"):
                depth = max(0, depth - 1)
            default:
                break
            }
        }
        return depth
    }
}
