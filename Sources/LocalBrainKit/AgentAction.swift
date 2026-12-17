//
//  AgentAction.swift
//  LocalBrainKit
//
//  The one action a drive-mode model may ask for per step. There is no case for a shell, AppleScript or
//  a file delete, so no reply can become one. Coordinates are 0...999 on the screenshot (999 is the far
//  edge), the range the Qwen family already emits; ScreenMapping turns them into a screen point.
//

import Foundation

public enum ScrollDirection: String, Equatable, Sendable, Codable {
    case up, down, left, right
}

public enum WaitCondition: Equatable, Sendable, Codable {
    case axContains(String)
    case axAbsent(String)
    case screenChanged
}

public enum AgentAction: Equatable, Sendable, Codable {
    case click(x: Int, y: Int, label: String)
    case doubleClick(x: Int, y: Int, label: String)
    case rightClick(x: Int, y: Int, label: String)
    /// Press an indexed Accessibility element (`"e1"`, `"e2"`, ...) directly by ref.
    case clickRef(ref: String, label: String)
    /// `into` is the label of the field the model means, when it said one.
    case type(text: String, into: String?)
    /// Type into an indexed Accessibility element (`"e1"`, `"e2"`, ...) directly by ref.
    case typeRef(ref: String, text: String, into: String?)
    case key(combo: String)
    case scroll(direction: ScrollDirection, amount: Int)
    /// Scroll targeted at a specific Accessibility ref and/or normalized coordinate.
    case scrollAt(direction: ScrollDirection, amount: Int, ref: String?, x: Int?, y: Int?)
    /// Choose a menu bar item by path, e.g. `"File > Export..."`.
    case menu(path: String)
    /// Drag from `(fromX, fromY)` to `(toX, toY)` in 0...1000 screenshot coordinates.
    case drag(fromX: Int, fromY: Int, toX: Int, toY: Int, label: String)
    /// Hover over a normalized coordinate or indexed Accessibility ref without clicking.
    case hover(x: Int, y: Int, ref: String?, label: String)
    case openApp(name: String)
    case openURL(String)
    case wait(seconds: Double)
    case waitUntil(condition: WaitCondition, timeoutSeconds: Double)
    case askUser(question: String)
    case done(summary: String)

    public static let coordinateRange = 0...1000

    /// The action's name in the model's JSON and in the run log. Never carries an argument.
    public var caseName: String {
        switch self {
        case .click: return "click"
        case .doubleClick: return "double_click"
        case .rightClick: return "right_click"
        case .clickRef: return "click_ref"
        case .type: return "type"
        case .typeRef: return "type_ref"
        case .key: return "key"
        case .scroll, .scrollAt: return "scroll"
        case .menu: return "menu"
        case .drag: return "drag"
        case .hover: return "hover"
        case .openApp: return "open_app"
        case .openURL: return "open_url"
        case .wait: return "wait"
        case .waitUntil: return "wait_until"
        case .askUser: return "ask_user"
        case .done: return "done"
        }
    }
}

/// A key combination in one canonical spelling, so "Command+Backspace" and "cmd+delete" compare equal.
public struct KeyCombo: Equatable, Sendable {
    /// In the fixed order cmd, ctrl, option, shift.
    public let modifiers: [String]
    public let key: String

    private static let modifierOrder = ["cmd", "ctrl", "option", "shift"]
    private static let aliases = [
        "command": "cmd", "meta": "cmd", "super": "cmd", "\u{2318}": "cmd",
        "control": "ctrl", "alt": "option", "opt": "option",
        "escape": "esc", "backspace": "delete", "enter": "return",
    ]

    public init(_ raw: String) {
        let parts = raw.lowercased().split(separator: "+").map { part -> String in
            let word = part.trimmingCharacters(in: .whitespaces)
            return Self.aliases[word] ?? word
        }.filter { !$0.isEmpty }
        modifiers = Self.modifierOrder.filter(parts.contains)
        key = parts.last { !Self.modifierOrder.contains($0) } ?? ""
    }

    public var canonical: String { (modifiers + [key]).joined(separator: "+") }
}
