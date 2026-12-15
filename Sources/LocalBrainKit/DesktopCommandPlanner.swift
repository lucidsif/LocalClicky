//
//  DesktopCommandPlanner.swift
//  LocalBrainKit
//
//  Deterministic planner for single-shot macOS desktop shortcuts, scrolling,
//  bare cursor clicks, and clipboard screenshot capture. Pure and side-effect-free
//  so it can be tested without accessibility permissions or GUI state.
//

import Foundation

/// A single-shot, reversible desktop shortcut or cursor action.
public enum DesktopCommand: Equatable, Sendable {
    case nextTab
    case previousTab
    case selectTab(Int)
    case goBack
    case goForward
    case zoomIn
    case zoomOut
    case resetZoom
    case scroll(direction: ScrollDirection, amount: Int)
    case doubleClickAtCursor
    case rightClickAtCursor
    case copyScreenshot
    case undo
    case redo

    /// Canonical keyboard shortcut for key-driven commands; `nil` for scroll, cursor clicks, and screenshot copy.
    public var keyCombo: String? {
        switch self {
        case .nextTab: return "ctrl+tab"
        case .previousTab: return "ctrl+shift+tab"
        case .selectTab(let number): return "cmd+\(number)"
        case .goBack: return "cmd+["
        case .goForward: return "cmd+]"
        case .zoomIn: return "cmd+="
        case .zoomOut: return "cmd+-"
        case .resetZoom: return "cmd+0"
        case .undo: return "cmd+z"
        case .redo: return "cmd+shift+z"
        case .scroll, .doubleClickAtCursor, .rightClickAtCursor, .copyScreenshot:
            return nil
        }
    }

    /// Short, crisp lowercase confirmation spoken after executing the command.
    public var spokenConfirmation: String {
        switch self {
        case .nextTab: return "next tab."
        case .previousTab: return "previous tab."
        case .selectTab(let number): return "tab \(number)."
        case .goBack: return "going back."
        case .goForward: return "going forward."
        case .zoomIn: return "zoomed in."
        case .zoomOut: return "zoomed out."
        case .resetZoom: return "zoom reset."
        case .scroll(let direction, _):
            switch direction {
            case .up: return "scrolling up."
            case .down: return "scrolling down."
            case .left: return "scrolling left."
            case .right: return "scrolling right."
            }
        case .doubleClickAtCursor: return "double clicked."
        case .rightClickAtCursor: return "right clicked."
        case .copyScreenshot: return "screenshot copied."
        case .undo: return "undid that."
        case .redo: return "redid that."
        }
    }
}

/// Recent scroll memory allowing follow-ups like "a little more" within a 15-second window.
public struct DesktopScrollRepeatState: Equatable, Sendable {
    public static let ttlSeconds: TimeInterval = 15.0

    public let direction: ScrollDirection
    public let amount: Int
    public let recordedAt: TimeInterval

    public init(direction: ScrollDirection, amount: Int, recordedAt: TimeInterval) {
        self.direction = direction
        self.amount = amount
        self.recordedAt = recordedAt
    }

    public func isValid(at now: TimeInterval) -> Bool {
        now >= recordedAt && (now - recordedAt) <= Self.ttlSeconds
    }
}

public enum DesktopCommandPlanner {
    private static let questionPrefixes: [String] = [
        "how ", "what ", "what's ", "whats ", "why ", "where ", "where's ", "wheres ",
        "who ", "who's ", "whos ", "when ", "when's ",
        "can you explain", "could you explain", "tell me", "explain ", "describe ",
        "do i ", "does ", "is there ", "is it ",
    ]

    private static let chainMarkers: [String] = [
        " and then ", " after that ", ", then ", " then ", " and ",
    ]

    private static let dangerousWords: Set<String> = [
        "send", "delete", "discard", "trash", "archive",
    ]

    private static let politeLeadIns: [String] = [
        "hey clicky, ", "hey clicky ", "clicky, ", "clicky ",
        "can you please ", "could you please ", "would you please ",
        "can you ", "could you ", "would you ",
        "please ", "just ",
    ]

    private static let repeatScrollPhrases: Set<String> = [
        "a little more",
        "a bit more",
        "scroll more",
        "keep scrolling",
        "more",
        "scroll a little more",
        "scroll a bit more",
    ]

    private static let numberWords: [String: Int] = [
        "one": 1, "1": 1,
        "two": 2, "2": 2,
        "three": 3, "3": 3,
        "four": 4, "4": 4,
        "five": 5, "5": 5,
        "six": 6, "6": 6,
        "seven": 7, "7": 7,
        "eight": 8, "8": 8,
        "nine": 9, "9": 9,
    ]

    private static let ordinalWords: [String: Int] = [
        "first": 1, "1st": 1,
        "second": 2, "2nd": 2,
        "third": 3, "3rd": 3,
        "fourth": 4, "4th": 4,
        "fifth": 5, "5th": 5,
        "sixth": 6, "6th": 6,
        "seventh": 7, "7th": 7,
        "eighth": 8, "8th": 8,
        "ninth": 9, "9th": 9,
    ]

    /// True when the trimmed, lowercased transcript is a bare repeat-scroll follow-up phrase.
    public static func isRepeatScrollPhrase(_ transcript: String) -> Bool {
        let raw = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty, !raw.contains("?") else { return false }
        let cleaned = normalizePhrase(raw)
        return repeatScrollPhrases.contains(cleaned)
    }

    /// Maps an unambiguous spoken desktop command to a `DesktopCommand`, or returns `nil`.
    public static func plan(
        transcript: String,
        lastScroll: DesktopScrollRepeatState? = nil,
        now: TimeInterval = 0
    ) -> DesktopCommand? {
        let raw = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }

        // Reject questions immediately before punctuation stripping.
        if raw.contains("?") { return nil }
        if questionPrefixes.contains(where: raw.hasPrefix) { return nil }

        // Reject multi-step chains and any dangerous / destructive / send verbs.
        let paddedRaw = " \(collapseWhitespace(raw)) "
        if raw.hasPrefix("then ") || chainMarkers.contains(where: paddedRaw.contains) {
            return nil
        }
        let tokens = wordTokens(raw)
        if tokens.contains(where: { dangerousWords.contains($0) }) {
            return nil
        }

        let normalized = normalizePhrase(raw)
        guard !normalized.isEmpty else { return nil }

        // 1) Stateful repeat scroll ("a little more", "a bit more", "scroll more", "keep scrolling", "more").
        if repeatScrollPhrases.contains(normalized) {
            guard let lastScroll, lastScroll.isValid(at: now) else { return nil }
            return .scroll(direction: lastScroll.direction, amount: lastScroll.amount)
        }

        // 2) Tab navigation (never matches "new tab" or "reopen closed tab").
        if let tabCmd = parseTabCommand(normalized) {
            return tabCmd
        }

        // 3) History back / forward.
        if let navCmd = parseBackForwardCommand(normalized) {
            return navCmd
        }

        // 4) Zoom controls.
        if let zoomCmd = parseZoomCommand(normalized) {
            return zoomCmd
        }

        // 5) Directional scrolling.
        if let scrollCmd = parseScrollCommand(normalized) {
            return scrollCmd
        }

        // 6) Bare cursor double-click / right-click (never matches named targets).
        if let clickCmd = parseBareCursorClick(normalized) {
            return clickCmd
        }

        // 7) Screenshot to clipboard.
        if parseCopyScreenshot(normalized) {
            return .copyScreenshot
        }

        // 8) Undo / Redo.
        if let undoRedoCmd = parseUndoRedoCommand(normalized) {
            return undoRedoCmd
        }

        return nil
    }

    // MARK: - Command Parsers

    private static func parseTabCommand(_ text: String) -> DesktopCommand? {
        let nextTabPhrases: Set<String> = [
            "next tab",
            "switch to next tab",
            "switch to the next tab",
            "go to next tab",
            "go to the next tab",
            "move to next tab",
            "move to the next tab",
            "tab right",
        ]
        if nextTabPhrases.contains(text) {
            return .nextTab
        }

        let previousTabPhrases: Set<String> = [
            "previous tab",
            "prev tab",
            "last tab",
            "switch to previous tab",
            "switch to the previous tab",
            "go to previous tab",
            "go to the previous tab",
            "move to previous tab",
            "move to the previous tab",
            "tab left",
            "back a tab",
        ]
        if previousTabPhrases.contains(text) {
            return .previousTab
        }

        // Strip optional tab-switching prefixes for numbered/ordinal tabs.
        var body = text
        let tabPrefixes = [
            "switch to the ", "switch to ",
            "go to the ", "go to ",
            "jump to the ", "jump to ",
            "select the ", "select ",
            "open the ", "open ",
        ]
        for prefix in tabPrefixes where body.hasPrefix(prefix) {
            body = String(body.dropFirst(prefix.count))
            break
        }

        // "tab 3", "tab #3", "tab three"
        if body.hasPrefix("tab ") {
            var arg = String(body.dropFirst("tab ".count)).trimmingCharacters(in: .whitespaces)
            if arg.hasPrefix("#") {
                arg = String(arg.dropFirst()).trimmingCharacters(in: .whitespaces)
            }
            if arg.hasPrefix("number ") {
                arg = String(arg.dropFirst("number ".count)).trimmingCharacters(in: .whitespaces)
            }
            if let num = numberWords[arg], (1...9).contains(num) {
                return .selectTab(num)
            }
            return nil
        }

        // "first tab" .. "ninth tab", "1st tab" .. "9th tab"
        if body.hasSuffix(" tab") {
            let ordinal = String(body.dropLast(" tab".count)).trimmingCharacters(in: .whitespaces)
            if let num = ordinalWords[ordinal], (1...9).contains(num) {
                return .selectTab(num)
            }
        }

        return nil
    }

    private static func parseBackForwardCommand(_ text: String) -> DesktopCommand? {
        let backPhrases: Set<String> = [
            "go back",
            "navigate back",
            "go back a page",
            "back a page",
            "previous page",
            "page back",
        ]
        if backPhrases.contains(text) {
            return .goBack
        }

        let forwardPhrases: Set<String> = [
            "go forward",
            "navigate forward",
            "go forward a page",
            "forward a page",
            "next page",
            "page forward",
        ]
        if forwardPhrases.contains(text) {
            return .goForward
        }

        return nil
    }

    private static func parseZoomCommand(_ text: String) -> DesktopCommand? {
        let zoomInPhrases: Set<String> = [
            "zoom in",
            "zoom in a bit",
            "zoom in a little",
            "zoom in a little bit",
            "zoom in more",
            "increase zoom",
            "zoom closer",
        ]
        if zoomInPhrases.contains(text) {
            return .zoomIn
        }

        let zoomOutPhrases: Set<String> = [
            "zoom out",
            "zoom out a bit",
            "zoom out a little",
            "zoom out a little bit",
            "zoom out more",
            "decrease zoom",
        ]
        if zoomOutPhrases.contains(text) {
            return .zoomOut
        }

        let resetZoomPhrases: Set<String> = [
            "reset zoom",
            "reset the zoom",
            "reset zoom level",
            "zoom reset",
            "actual size",
            "normal zoom",
            "default zoom",
            "zoom 100",
            "zoom 100%",
        ]
        if resetZoomPhrases.contains(text) {
            return .resetZoom
        }

        return nil
    }

    private static func parseScrollCommand(_ text: String) -> DesktopCommand? {
        if text == "page down" {
            return .scroll(direction: .down, amount: 10)
        }
        if text == "page up" {
            return .scroll(direction: .up, amount: 10)
        }
        if text == "scroll back up" {
            return .scroll(direction: .up, amount: 5)
        }
        if text == "scroll back down" {
            return .scroll(direction: .down, amount: 5)
        }

        guard text.hasPrefix("scroll ") else { return nil }
        let rest = String(text.dropFirst("scroll ".count)).trimmingCharacters(in: .whitespaces)

        let directions: [(prefix: String, direction: ScrollDirection)] = [
            ("down", .down),
            ("up", .up),
            ("left", .left),
            ("right", .right),
        ]

        for entry in directions {
            if rest == entry.prefix {
                return .scroll(direction: entry.direction, amount: 5)
            }
            if rest.hasPrefix(entry.prefix + " ") {
                let modifier = String(rest.dropFirst(entry.prefix.count + 1))
                    .trimmingCharacters(in: .whitespaces)
                if let amount = scrollModifierAmount(modifier) {
                    return .scroll(direction: entry.direction, amount: amount)
                }
                return nil
            }
        }

        return nil
    }

    private static func scrollModifierAmount(_ modifier: String) -> Int? {
        let smallModifiers: Set<String> = [
            "a bit", "a little", "a little bit", "slightly", "some", "here",
        ]
        if smallModifiers.contains(modifier) {
            return 3
        }

        let mediumModifiers: Set<String> = [
            "more", "further", "farther", "the page",
        ]
        if mediumModifiers.contains(modifier) {
            return 5
        }

        let largeModifiers: Set<String> = [
            "a lot", "a page", "one page", "way down", "way up", "all the way",
            "all the way down", "all the way up",
        ]
        if largeModifiers.contains(modifier) {
            return 8
        }

        return nil
    }

    private static func parseBareCursorClick(_ text: String) -> DesktopCommand? {
        let doubleClickPhrases: Set<String> = [
            "double click",
            "double-click",
            "doubleclick",
            "double click here",
            "double-click here",
            "double click right here",
            "double-click right here",
            "double click at cursor",
            "double click at the cursor",
        ]
        if doubleClickPhrases.contains(text) {
            return .doubleClickAtCursor
        }

        let rightClickPhrases: Set<String> = [
            "right click",
            "right-click",
            "rightclick",
            "right click here",
            "right-click here",
            "right click right here",
            "right-click right here",
            "right click at cursor",
            "right click at the cursor",
            "context click",
            "secondary click",
        ]
        if rightClickPhrases.contains(text) {
            return .rightClickAtCursor
        }

        return nil
    }

    private static func parseCopyScreenshot(_ text: String) -> Bool {
        let phrases: Set<String> = [
            "copy screenshot",
            "copy a screenshot",
            "copy the screenshot",
            "copy screenshot to clipboard",
            "copy a screenshot to clipboard",
            "copy the screenshot to clipboard",
            "copy screenshot to the clipboard",
            "screenshot to clipboard",
            "copy screen",
            "copy the screen",
            "copy my screen",
            "copy screen to clipboard",
        ]
        return phrases.contains(text)
    }

    private static func parseUndoRedoCommand(_ text: String) -> DesktopCommand? {
        let undoPhrases: Set<String> = [
            "undo",
            "undo that",
            "undo it",
            "undo last",
            "undo last action",
            "undo the last action",
            "undo last step",
            "undo the last step",
            "undo my last action",
            "undo my last step",
        ]
        if undoPhrases.contains(text) {
            return .undo
        }

        let redoPhrases: Set<String> = [
            "redo",
            "redo that",
            "redo it",
            "redo last",
            "redo last action",
            "redo the last action",
            "redo last step",
            "redo the last step",
            "redo my last action",
            "redo my last step",
        ]
        if redoPhrases.contains(text) {
            return .redo
        }

        return nil
    }

    // MARK: - Normalization

    private static func normalizePhrase(_ raw: String) -> String {
        var text = collapseWhitespace(raw)
        text = text.trimmingCharacters(in: CharacterSet(charactersIn: ".!,;"))
        text = collapseWhitespace(text)

        for _ in 0..<2 {
            var stripped = false
            for leadIn in politeLeadIns where text.hasPrefix(leadIn) {
                text = String(text.dropFirst(leadIn.count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                stripped = true
                break
            }
            if !stripped { break }
        }

        for suffix in [" please", " now"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return text.trimmingCharacters(in: CharacterSet(charactersIn: ".!,;"))
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }

    private static func wordTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
}
