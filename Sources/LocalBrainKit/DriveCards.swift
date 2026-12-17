//
//  DriveCards.swift
//  LocalBrainKit
//
//  The words and rules of the drive-mode cards, all pure so they can be tested: the question and its
//  labels, what the app voice says (fixed wording, never screen text), announcement priorities, the
//  step list, and the guard against a stray Return answering a card.
//
//  Two owner decisions are single switches here:
//  - `DriveNarration.appVoiceSpeaksScreenText`: false, the app voice says only fixed words ("press
//    this button?"). VoiceOver always gets the target's name.
//  - `InputInterlock.voiceOverKeysStopForegroundRun` (InputInterlock.swift): false, Control+Option
//    keys do not stop a foreground run.
//

import Foundation

public enum AnnouncementPriority: Equatable, Sendable { case medium, high }

public enum DriveNarration {
    public static let appVoiceSpeaksScreenText = false
    public static let foregroundStopNote = "Your mouse and other keys stop the run."
    static let maxLabelCharacters = 80

    // MARK: Steps and announcements

    /// The step as the card shows it ("click Send"). Coordinates are left out.
    public static func stepText(_ action: AgentAction) -> String {
        switch action {
        case .click(_, _, let label), .clickRef(_, let label): return label.isEmpty ? "click" : "click \(clip(label))"
        case .doubleClick(_, _, let label): return label.isEmpty ? "double-click" : "double-click \(clip(label))"
        case .rightClick(_, _, let label): return label.isEmpty ? "right-click" : "right-click \(clip(label))"
        case .type(let text, let into), .typeRef(_, let text, let into): return "type \"\(clip(text))\"" + (into.map { " into \(clip($0))" } ?? "")
        case .key(let combo): return "press \(combo)"
        case .scroll(let direction, _), .scrollAt(let direction, _, _, _, _): return "scroll \(direction.rawValue)"
        case .menu(let path): return "choose menu \(clip(path))"
        case .drag(_, _, _, _, let label): return label.isEmpty ? "drag" : "drag \(clip(label))"
        case .hover(_, _, _, let label): return label.isEmpty ? "hover" : "hover \(clip(label))"
        case .openApp(let name): return "open \(clip(name))"
        case .openURL(let url): return "open \(clip(RiskGate.host(of: url) ?? url))"
        case .wait(let seconds): return "wait \(Int(seconds.rounded())) seconds"
        case .waitUntil(let condition, _):
            switch condition {
            case .axContains(let text): return "wait for \"\(clip(text))\""
            case .axAbsent(let text): return "wait for \"\(clip(text))\" to clear"
            case .screenChanged: return "wait for screen change"
            }
        case .askUser: return "ask you a question"
        case .done: return "finish"
        }
    }

    /// Fixed words for the app voice.
    public static func spokenStep(_ action: AgentAction) -> String {
        switch action {
        case .click, .clickRef: return "clicking."
        case .doubleClick: return "double-clicking."
        case .rightClick: return "right-clicking."
        case .type, .typeRef: return "typing."
        case .key: return "pressing a key."
        case .scroll, .scrollAt: return "scrolling."
        case .menu: return "choosing a menu item."
        case .drag: return "dragging."
        case .hover: return "hovering."
        case .openApp: return "opening an app."
        case .openURL: return "opening a web page."
        case .wait, .waitUntil: return "waiting."
        case .askUser, .done: return ""
        }
    }

    /// The reason in a refusal line.
    public static func refusalReason(fromLine line: String) -> String {
        line.hasPrefix(AgentLoop.refusalPrefix) ? String(line.dropFirst(AgentLoop.refusalPrefix.count)) : line
    }

    public static func priority(of kind: AnnouncementKind) -> AnnouncementPriority {
        if case .step = kind { return .medium }
        return .high
    }

    /// With "Speak each step" off only the high-priority lines are delivered.
    public static func delivers(_ kind: AnnouncementKind, speakEachStep: Bool) -> Bool {
        speakEachStep || priority(of: kind) == .high
    }

    /// What VoiceOver is told: the step without its coordinates, the refusal as a row would say it.
    public static func voiceOverLine(_ line: String, kind: AnnouncementKind) -> String {
        switch kind {
        case .step(let action): return stepText(action)
        case .refusal: return "Not allowed: " + refusalReason(fromLine: line)
        case .notice, .end: return line
        }
    }

    /// What the app voice says for an announcement. Empty means nothing.
    public static func spoken(_ line: String, kind: AnnouncementKind) -> String {
        if appVoiceSpeaksScreenText { return line }
        switch kind {
        case .step(let action): return spokenStep(action)
        case .refusal: return "i won't do that. the reason is on the card."
        case .notice: return line
        case .end(let end):
            switch end {
            case .done: return "done."
            case .askedUser: return "i have a question. it is on the card."
            default: return line
            }
        }
    }

    // MARK: Questions

    public static func timeoutLine(seconds: Double) -> String {
        seconds.isFinite ? "No answer in \(Int(seconds.rounded())) seconds counts as no." : "Waiting for your answer"
    }

    /// The question as the card shows it, with the target's name.
    public static func title(_ card: AgentCard) -> String {
        switch card.kind {
        case .foreground: return "Bring \(card.appName) to the front?"
        case .risk:
            switch card.action {
            case .click, .clickRef: return "Press \(target(card)) in \(card.appName)?"
            case .doubleClick: return "Double-click \(target(card)) in \(card.appName)?"
            case .rightClick: return "Right-click \(target(card)) in \(card.appName)?"
            case .type(_, let into), .typeRef(_, _, let into): return "Type into \(into.map(clip) ?? "this field") in \(card.appName)?"
            case .key(let combo): return "Press \(combo) in \(card.appName)?"
            case .scroll, .scrollAt: return "Scroll in \(card.appName)?"
            case .menu(let path): return "Choose \(clip(path)) in \(card.appName)?"
            case .drag: return "Drag \(target(card)) in \(card.appName)?"
            case .hover: return "Hover over \(target(card)) in \(card.appName)?"
            case .openApp(let name): return "Open \(clip(name))?"
            case .openURL(let url): return "Open \(clip(RiskGate.host(of: url) ?? url))?"
            case .wait, .waitUntil, .askUser, .done: return "Do this step?"
            }
        }
    }

    /// The line under the title: the gate's reason, or what the foreground needs.
    public static func detail(_ card: AgentCard) -> String {
        switch card.kind {
        case .foreground:
            return "This step needs the real keys or mouse: \(stepText(card.action)). \(foregroundStopNote)"
        case .risk: return card.reason.prefix(1).uppercased() + card.reason.dropFirst()
        }
    }

    /// The one VoiceOver label of the question: action, target, reason and timeout.
    public static func voiceOverLabel(_ card: AgentCard) -> String {
        [title(card), detail(card), timeoutLine(seconds: card.timeoutSeconds)].joined(separator: " ")
    }

    /// What the app voice says once: fixed words (the app name is not screen text), then how to answer.
    public static func spokenQuestion(_ card: AgentCard, keyboardAnswers: Bool) -> String {
        let how = keyboardAnswers ? "say yes, or press return." : "say yes or no."
        let head: String
        if appVoiceSpeaksScreenText {
            head = title(card).lowercased()
        } else {
            switch (card.kind, card.action) {
            case (.foreground, _): head = "bring \(card.appName) to the front?"
            case (_, .click), (_, .clickRef): head = "press this button?"
            case (_, .doubleClick): head = "double-click this control?"
            case (_, .rightClick): head = "right-click this control?"
            case (_, .type), (_, .typeRef): head = "type into this field?"
            case (_, .key): head = "press this key combination?"
            case (_, .scroll), (_, .scrollAt): head = "scroll?"
            case (_, .menu): head = "choose this menu item?"
            case (_, .drag): head = "drag this control?"
            case (_, .hover): head = "hover here?"
            case (_, .openApp): head = "open another app?"
            case (_, .openURL): head = "open a web page?"
            default: head = "do this step?"
            }
        }
        return "\(head) \(how)"
    }

    /// The buttons' accessible names. Each starts with the visible word (WCAG 2.5.3).
    public static func yesLabel(_ card: AgentCard) -> String {
        switch card.kind {
        case .foreground: return "Yes, bring \(card.appName) to the front"
        case .risk: return "Yes, \(phrase(card))"
        }
    }

    public static func noLabel(_ card: AgentCard) -> String {
        switch (card.kind, card.action) {
        case (.foreground, _): return "No, don't bring it to the front"
        case (_, .click), (_, .clickRef), (_, .doubleClick), (_, .rightClick), (_, .key): return "No, don't press it"
        case (_, .type), (_, .typeRef): return "No, don't type it"
        case (_, .menu): return "No, don't choose it"
        case (_, .drag): return "No, don't drag it"
        case (_, .openApp), (_, .openURL): return "No, don't open it"
        default: return "No, don't do it"
        }
    }

    private static func phrase(_ card: AgentCard) -> String {
        switch card.action {
        case .click, .clickRef: return "press \(target(card))"
        case .doubleClick: return "double-click \(target(card))"
        case .rightClick: return "right-click \(target(card))"
        case .type(_, let into), .typeRef(_, _, let into): return "type into \(into.map(clip) ?? "the field")"
        case .menu(let path): return "choose \(clip(path))"
        case .drag: return "drag \(target(card))"
        case .hover: return "hover over \(target(card))"
        default: return stepText(card.action)
        }
    }

    private static func target(_ card: AgentCard) -> String {
        if let label = card.targetLabel, !label.isEmpty { return clip(label) }
        switch card.action {
        case .click(_, _, let label), .clickRef(_, let label), .doubleClick(_, _, let label), .rightClick(_, _, let label),
             .drag(_, _, _, _, let label), .hover(_, _, _, let label):
            if !label.isEmpty { return clip(label) }
        default:
            break
        }
        return "this control"
    }

    private static func clip(_ text: String) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > maxLabelCharacters ? String(flat.prefix(maxLabelCharacters)) + "..." : flat
    }

    // MARK: End cards

    /// The headline and body of the card a run leaves behind.
    public static func endCard(_ end: AgentRunEnd, driveKey: String) -> (title: String, body: String) {
        switch end {
        case .done(let summary): return ("Done", summary.isEmpty ? "The task is finished." : summary)
        case .askedUser(let question):
            return ("Clicky has a question", "\(question)\nTo answer, hold \(driveKey) and speak.")
        default: return ("Stopped", AgentLoop.line(for: end))
        }
    }

    /// The progress card's note on how to stop.
    public static func stopNote(foreground: Bool, talkKey: String, driveKey: String) -> String {
        if foreground { return foregroundStopNote }
        let trimmedTalk = talkKey.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedDrive = driveKey.trimmingCharacters(in: .whitespacesAndNewlines)
        switch (trimmedTalk.isEmpty, trimmedDrive.isEmpty) {
        case (true, true):
            return "To stop, press Stop or the talk key."
        case (false, true):
            return "To stop, press Stop or the talk key (\(trimmedTalk))."
        case (true, false):
            return "To stop, press Stop or the talk key (\(trimmedDrive))."
        case (false, false):
            if trimmedTalk.caseInsensitiveCompare(trimmedDrive) == .orderedSame {
                return "To stop, press Stop or the talk key (\(trimmedTalk))."
            }
            return "To stop, press Stop or the talk key (\(trimmedTalk) or \(trimmedDrive))."
        }
    }
}

// MARK: - Step list

public struct DriveStepRow: Equatable, Identifiable, Sendable {
    public enum State: String, Sendable {
        case doing = "Doing", done = "Done", skipped = "Skipped", stopped = "Stopped", notAllowed = "Not allowed"
    }
    public let id: Int
    public let text: String
    public fileprivate(set) var state: State
}

/// The rows of the progress card. Rows are only appended; a row's text never changes, only its state.
public struct DriveStepList: Equatable, Sendable {
    public let total: Int
    public private(set) var rows: [DriveStepRow] = []

    public init(total: Int) { self.total = total }

    /// A step starts: the one before it was done.
    public mutating func begin(_ text: String) {
        closeDoing(as: .done)
        rows.append(DriveStepRow(id: rows.count, text: text, state: .doing))
    }

    /// The gate refused a step: a row of its own.
    public mutating func refuse(reason: String) {
        closeDoing(as: .done)
        rows.append(DriveStepRow(id: rows.count, text: reason, state: .notAllowed))
    }

    /// The step in progress was not run.
    public mutating func skipCurrent() { closeDoing(as: .skipped) }

    /// The run is over: the step in progress was done, or stopped when the run did not end well.
    public mutating func finish(completed: Bool) { closeDoing(as: completed ? .done : .stopped) }

    private mutating func closeDoing(as state: DriveStepRow.State) {
        guard let last = rows.indices.last, rows[last].state == .doing else { return }
        rows[last].state = state
    }

    /// "Step 3 of 20, done: click Send".
    public func label(_ row: DriveStepRow) -> String {
        "Step \(row.id + 1) of \(total), \(row.state.rawValue.lowercased()): \(row.text)"
    }
}

// MARK: - Stray keys

/// Decides whether a key press answers the card. A card that has just become key can be hit by a
/// Return that was meant for the app underneath: key repeats, anything in the first 400 ms, and any key
/// that was already down when the card became key (until it is let go) are ignored.
public struct CardKeyGuard: Sendable {
    public static let settleSeconds = 0.4
    public static let returnKeyCodes: Set<UInt16> = [36, 76]
    public static let escapeKeyCode: UInt16 = 53
    /// The keys worth sampling when the card becomes key.
    public static let answerKeyCodes: [UInt16] = [36, 76, 53]

    private let becameKeyAt: Double
    private var heldAtStart: Set<UInt16>

    public init(becameKeyAt: Double, keysDown: Set<UInt16>) {
        self.becameKeyAt = becameKeyAt
        self.heldAtStart = keysDown
    }

    public mutating func keyUp(_ keyCode: UInt16) { heldAtStart.remove(keyCode) }

    /// Yes for Return or Enter, No for Escape, nil for a key that answers nothing or must be ignored.
    public mutating func answer(keyCode: UInt16, isRepeat: Bool, at now: Double) -> ConsentAnswer? {
        guard !isRepeat, now - becameKeyAt >= Self.settleSeconds, !heldAtStart.contains(keyCode) else { return nil }
        if Self.returnKeyCodes.contains(keyCode) { return .yes }
        return keyCode == Self.escapeKeyCode ? .no : nil
    }
}
