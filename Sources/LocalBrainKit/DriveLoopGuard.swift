//
//  DriveLoopGuard.swift
//  LocalBrainKit
//
//  Deterministic loop/stuck/oscillation detector and clock/ref-normalized
//  Accessibility screen-signature helper for Drive / Computer Use runs.
//

import Foundation

/// Normalizes Accessibility screen signatures and detects repeated stuck actions,
/// 2-/3-step oscillation cycles, repeated clicks on the same control, and empty scrolls.
public struct DriveLoopGuard: Sendable {
    public enum Intervention: Equatable, Sendable {
        case none
        case hint(String)
        case stop(String)
    }

    private struct Entry: Sendable {
        let actionKey: String
        let clickTargetKey: String?
        let isScroll: Bool
        let scrollDirection: ScrollDirection?
        let screen: String
        let effect: ActionEffect
    }

    public let stuckRepeatLimit: Int
    public let scopedClickLimit: Int
    public let emptyScrollLimit: Int

    private var entries: [Entry] = []

    public init(
        stuckRepeatLimit: Int = 3,
        scopedClickLimit: Int = 3,
        emptyScrollLimit: Int = 2
    ) {
        self.stuckRepeatLimit = max(2, stuckRepeatLimit)
        self.scopedClickLimit = max(2, scopedClickLimit)
        self.emptyScrollLimit = max(2, emptyScrollLimit)
    }

    /// Masks `HH:MM`, `HH:MM:SS`, `12:01 PM` clock stamps to `##:##` and strips
    /// `[eN]` / `[ref=eN]` index tokens outside quoted labels so clock ticks and
    /// shifted ref numbers produce identical normalized screen signatures.
    public static func normalizeScreenSignature(_ summary: String) -> String {
        guard !summary.isEmpty else { return "" }

        // 1) Mask clock timestamps everywhere (both inside and outside quotes).
        let clockMasked = maskClockTokens(in: summary)

        // 2) Strip `[eN]` and `[ref=eN]` outside quoted strings, preserving quoted labels.
        let refStripped = stripRefTokensOutsideQuotes(in: clockMasked)

        // 3) Normalize per-line whitespace and drop empty lines.
        let normalizedLines = refStripped
            .split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
            .map { line -> String in
                line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                    .joined(separator: " ")
            }
            .filter { !$0.isEmpty }

        return normalizedLines.joined(separator: "\n")
    }

    /// Records one executed step and returns whether the loop should continue normally,
    /// inject a corrective `.hint(...)` into history, or escalate to `.stop(...)`.
    public mutating func record(
        action: AgentAction,
        screenSignature: String,
        effect: ActionEffect
    ) -> Intervention {
        let normalizedScreen = Self.normalizeScreenSignature(screenSignature)
        let entry = Entry(
            actionKey: Self.actionKey(for: action),
            clickTargetKey: Self.clickTargetKey(for: action),
            isScroll: Self.isScrollAction(action),
            scrollDirection: Self.scrollDirection(of: action),
            screen: normalizedScreen,
            effect: effect
        )
        entries.append(entry)
        if entries.count > 32 {
            entries.removeFirst(entries.count - 32)
        }

        // Compute repeat metrics over trailing entries.
        let exactRepeats = trailingCount { $0.actionKey == entry.actionKey && $0.screen == entry.screen }
        let scopedClickRepeats: Int = {
            guard let targetKey = entry.clickTargetKey else { return 0 }
            return trailingCount { $0.clickTargetKey == targetKey && $0.screen == entry.screen }
        }()
        let emptyScrollRepeats: Int = {
            guard entry.isScroll else { return 0 }
            return trailingCount { $0.isScroll && $0.screen == entry.screen }
        }()

        // 1) Check stop escalations first.
        if exactRepeats > stuckRepeatLimit {
            return .stop("repeated the same action \(exactRepeats) times with no screen change.")
        }
        if scopedClickRepeats > scopedClickLimit {
            return .stop("clicked the same control \(scopedClickRepeats) times with no screen change.")
        }
        if emptyScrollRepeats > max(emptyScrollLimit, stuckRepeatLimit) {
            return .stop("scrolled \(emptyScrollRepeats) times with no screen change.")
        }
        if hasCycle(period: 2, repetitions: 3) {
            return .stop("detected a repeated 2-step oscillation loop with no progress.")
        }
        if hasCycle(period: 3, repetitions: 3) {
            return .stop("detected a repeated 3-step cycle with no progress.")
        }

        // 2) Check hint triggers.
        if exactRepeats == stuckRepeatLimit {
            return .hint("repeating the same action did not change the screen; try a different element, keyboard shortcut, or ask_user.")
        }
        if scopedClickRepeats == scopedClickLimit {
            return .hint("clicking that same target did not change the screen; try a different control, double_click, or ask_user.")
        }
        if emptyScrollRepeats >= emptyScrollLimit {
            let opposite = Self.oppositeDirectionName(entry.scrollDirection)
            return .hint("scrolling did not change the screen; try scrolling \(opposite) or targeting a different scrollable area or element.")
        }
        if hasCycle(period: 2, repetitions: 2) {
            return .hint("you are oscillating between the same two actions without progress; try a different approach or ask_user.")
        }
        if hasCycle(period: 3, repetitions: 2) {
            return .hint("you are cycling through the same three actions without progress; try a different approach or ask_user.")
        }

        return .none
    }

    // MARK: - Private helpers

    private func trailingCount(matching predicate: (Entry) -> Bool) -> Int {
        var count = 0
        for item in entries.reversed() {
            if predicate(item) {
                count += 1
            } else {
                break
            }
        }
        return count
    }

    private func hasCycle(period: Int, repetitions: Int) -> Bool {
        let needed = period * repetitions
        guard entries.count >= needed else { return false }
        let slice = Array(entries.suffix(needed))
        let base = Array(slice.prefix(period))

        // Require at least two distinct actionKeys inside the period so a single
        // repeated action is classified under stuckRepeat rather than oscillation.
        if Set(base.map(\.actionKey)).count < 2 { return false }

        for rep in 1..<repetitions {
            for offset in 0..<period {
                let candidate = slice[rep * period + offset]
                let ref = base[offset]
                if candidate.actionKey != ref.actionKey || candidate.screen != ref.screen {
                    return false
                }
            }
        }
        return true
    }

    private static let clockRegex = try! NSRegularExpression(
        pattern: #"(?<!\d)\d{1,2}:\d{2}(?::\d{2})?(?:\s*[AaPp][Mm])?(?!\w)"#
    )
    private static let refTagRegex = try! NSRegularExpression(
        pattern: #"(?i)\[\s*(?:ref\s*=\s*)?e\d+\s*\]"#
    )

    private static func maskClockTokens(in text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return clockRegex.stringByReplacingMatches(in: text, range: range, withTemplate: "##:##")
    }

    private static func stripRefTokensOutsideQuotes(in text: String) -> String {
        var output = ""
        output.reserveCapacity(text.count)

        var segmentStart = text.startIndex
        var index = text.startIndex
        var inQuotes = false
        var escaped = false

        func flushUnquoted(upTo end: String.Index) {
            guard segmentStart < end else { return }
            let segment = String(text[segmentStart..<end])
            let range = NSRange(segment.startIndex..., in: segment)
            output += refTagRegex.stringByReplacingMatches(in: segment, range: range, withTemplate: "")
        }

        while index < text.endIndex {
            let ch = text[index]
            if inQuotes {
                output.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == "\"" {
                    inQuotes = false
                    segmentStart = text.index(after: index)
                }
            } else if ch == "\"" {
                flushUnquoted(upTo: index)
                output.append(ch)
                inQuotes = true
            }
            index = text.index(after: index)
        }

        if !inQuotes {
            flushUnquoted(upTo: text.endIndex)
        }

        return output
    }

    private static func isScrollAction(_ action: AgentAction) -> Bool {
        switch action {
        case .scroll, .scrollAt: return true
        default: return false
        }
    }

    private static func scrollDirection(of action: AgentAction) -> ScrollDirection? {
        switch action {
        case .scroll(let direction, _), .scrollAt(let direction, _, _, _, _): return direction
        default: return nil
        }
    }

    private static func oppositeDirectionName(_ direction: ScrollDirection?) -> String {
        switch direction {
        case .up: return "down"
        case .down: return "up"
        case .left: return "right"
        case .right: return "left"
        case nil: return "the opposite direction"
        }
    }

    private static func clickTargetKey(for action: AgentAction) -> String? {
        switch action {
        case .click(let x, let y, let label),
             .doubleClick(let x, let y, let label),
             .rightClick(let x, let y, let label):
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty { return "label:\(trimmed)" }
            return "pt:\(x / 10),\(y / 10)"
        case .clickRef(let ref, let label):
            let trimmed = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !trimmed.isEmpty { return "label:\(trimmed)" }
            return "ref:\(ref.lowercased())"
        default:
            return nil
        }
    }

    private static func actionKey(for action: AgentAction) -> String {
        switch action {
        case .click(let x, let y, let label):
            return "click:\(x),\(y):\(label.lowercased())"
        case .doubleClick(let x, let y, let label):
            return "double_click:\(x),\(y):\(label.lowercased())"
        case .rightClick(let x, let y, let label):
            return "right_click:\(x),\(y):\(label.lowercased())"
        case .clickRef(let ref, let label):
            return "click_ref:\(ref.lowercased()):\(label.lowercased())"
        case .type(let text, let into):
            return "type:\(text):\((into ?? "").lowercased())"
        case .typeRef(let ref, let text, let into):
            return "type_ref:\(ref.lowercased()):\(text):\((into ?? "").lowercased())"
        case .key(let combo):
            return "key:\(combo.lowercased())"
        case .scroll(let direction, let amount):
            return "scroll:\(direction.rawValue):\(amount)"
        case .scrollAt(let direction, let amount, let ref, let x, let y):
            let target = ref.map { "ref:\($0.lowercased())" }
                ?? (x != nil && y != nil ? "pt:\(x!),\(y!)" : "")
            return "scroll_at:\(direction.rawValue):\(amount):\(target)"
        case .menu(let path):
            return "menu:\(path.lowercased())"
        case .drag(let fx, let fy, let tx, let ty, let label):
            return "drag:\(fx),\(fy)->\(tx),\(ty):\(label.lowercased())"
        case .hover(let x, let y, let ref, let label):
            let target = ref.map { "ref:\($0.lowercased())" } ?? "pt:\(x),\(y)"
            return "hover:\(target):\(label.lowercased())"
        case .openApp(let name):
            return "open_app:\(name.lowercased())"
        case .openURL(let url):
            return "open_url:\(url.lowercased())"
        case .wait(let seconds):
            return "wait:\(seconds)"
        case .waitUntil(let condition, let timeoutSeconds):
            switch condition {
            case .axContains(let text): return "wait_ax_contains:\(text.lowercased()):\(timeoutSeconds)"
            case .axAbsent(let text): return "wait_ax_absent:\(text.lowercased()):\(timeoutSeconds)"
            case .screenChanged: return "wait_screen_changed:\(timeoutSeconds)"
            }
        case .askUser(let question):
            return "ask_user:\(question)"
        case .done(let summary):
            return "done:\(summary)"
        }
    }
}
