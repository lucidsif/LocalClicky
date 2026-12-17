//
//  RiskGate.swift
//  LocalBrainKit
//
//  Judges one drive-mode action before it runs: refuse it, ask the user first, or allow it. The card
//  shows only on `ask`, so the allow list is narrow: a press, scroll or return-style key inside the
//  task app, on an element that is known. Refuse is checked before ask, so a delete button in a
//  new app is refused, not asked about.
//
//  The gate reads the action, the element under it and the app, never instructions from the screen.
//  Its reasons are fixed phrases with no screen text in them, so they are safe to speak and to log.
//  `done`, `ask_user` and `wait` touch nothing and are always allowed.
//

import Foundation

public enum RiskVerdict: Equatable, Sendable {
    case refuse(String)
    case ask(String)
    case allow
}

/// What the gate knows about the step. The app fills it from the observation and the element hit test.
public struct StepContext: Equatable, Sendable {
    public var taskText: String
    /// The app the first openApp/openURL led to; nil before that.
    public var taskApp: String?
    public var frontAppName: String
    public var frontBundleID: String
    public var targetRole: String?
    public var targetLabel: String?
    public var targetIsSecureField: Bool
    /// The page's host, for browsers.
    public var pageHost: String?
    public var taskHost: String?
    public var isFirstActionInApp: Bool

    public init(taskText: String = "", taskApp: String? = nil, frontAppName: String = "", frontBundleID: String = "",
                targetRole: String? = nil, targetLabel: String? = nil, targetIsSecureField: Bool = false,
                pageHost: String? = nil, taskHost: String? = nil, isFirstActionInApp: Bool = false) {
        self.taskText = taskText
        self.taskApp = taskApp
        self.frontAppName = frontAppName
        self.frontBundleID = frontBundleID
        self.targetRole = targetRole
        self.targetLabel = targetLabel
        self.targetIsSecureField = targetIsSecureField
        self.pageHost = pageHost
        self.taskHost = taskHost
        self.isFirstActionInApp = isFirstActionInApp
    }

    /// Whether the task's own words name the target field (its label as whole words).
    public var taskNamesField: Bool {
        let label = SendGuard.normalize(targetLabel ?? "")
        return !label.isEmpty && " \(SendGuard.normalize(taskText)) ".contains(" \(label) ")
    }
}

/// Alias for `StepContext` used by trust-policy callers.
public typealias RiskContext = StepContext

public enum RiskGate {
    static let paymentWords = ["pay", "payment", "purchase", "buy", "checkout", "card number", "cvv", "password", "passcode"]
    static let deleteWords = ["delete", "erase", "trash", "empty trash"]
    static let menuDestructiveExtraWords = ["format", "reset"]
    static let menuQuitWords = ["quit", "sign out", "log out", "logout", "signout"]
    static let submitWords = ["submit", "post", "publish", "confirm"]

    static let blockedAppNames: Set<String> = [
        "terminal", "iterm", "iterm2", "system settings", "system preferences",
        "keychain access", "disk utility", "activity monitor",
    ]
    static let blockedBundleIDs: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.apple.systempreferences",
        "com.apple.keychainaccess", "com.apple.diskutility", "com.apple.activitymonitor",
    ]
    /// Combinations with a command, control or option key that still run without a card.
    static let allowedCombos: Set<String> = ["cmd+f", "cmd+l", "cmd+t", "cmd+n"]
    /// Controls that are moved by dragging, which a click cannot do.
    static let dragLikeRoles: Set<String> = ["AXSlider", "AXScrollBar", "AXSplitter", "AXValueIndicator"]

    public static func judge(_ action: AgentAction, _ ctx: StepContext) -> RiskVerdict {
        switch action {
        case .done, .askUser, .wait, .waitUntil: return .allow
        default: break
        }
        if let reason = refusal(action, ctx) { return .refuse(reason) }
        if let reason = question(action, ctx) { return .ask(reason) }
        return .allow
    }

    // MARK: - Refuse

    private static func refusal(_ action: AgentAction, _ ctx: StepContext) -> String? {
        if actsOnFrontApp(action),
           BackgroundDrivePolicy.isReadOnlyGuarded(bundleID: ctx.frontBundleID, appName: ctx.frontAppName) {
            return "that app blocks synthesized input to protect your session."
        }
        // Hover is read-only and non-destructive; only blocked system apps (and read-only guarded apps above) are refused.
        if case .hover = action {
            return isBlockedApp(name: ctx.frontAppName, bundleID: ctx.frontBundleID)
                ? "that app is off limits."
                : nil
        }
        if ctx.targetIsSecureField { return "that field is secure." }
        // Typed text is not checked: "buy milk" is a fine reminder. What is pressed or opened is.
        let words = labels(of: action, ctx)
        if words.contains(where: { matches($0, paymentWords) }) { return "that looks like a payment or password step." }
        if words.contains(where: { matches($0, deleteWords) }) { return "that would delete something." }
        if case .menu(let path) = action {
            let leaf = menuLeaf(from: path)
            if matches(leaf, menuDestructiveExtraWords) {
                return "that would erase or reset something."
            }
        }
        if case .openApp(let name) = action, isBlockedApp(name: name, bundleID: "") { return "that app is off limits." }
        if actsOnFrontApp(action), isBlockedApp(name: ctx.frontAppName, bundleID: ctx.frontBundleID) {
            return "that app is off limits."
        }
        if case .key(let combo) = action {
            let key = KeyCombo(combo)
            let command = key.modifiers.contains("cmd")
            if (command && key.key == "delete") || (command && key.modifiers.contains("option") && key.key == "esc") {
                return "that key combination is not allowed."
            }
        }
        return nil
    }

    // MARK: - Ask

    private static func question(_ action: AgentAction, _ ctx: StepContext) -> String? {
        if case .hover = action { return nil }
        let words = labels(of: action, ctx)
        if words.contains(where: { !SendGuard.mayPress(label: $0) }) { return "that could send or discard something." }
        if words.contains(where: { matches($0, submitWords) }) { return "that could submit or publish something." }
        if case .menu(let path) = action, matches(menuLeaf(from: path), menuQuitWords) {
            return "that could quit or sign out of an app."
        }
        switch action {
        case .type(let text, _), .typeRef(_, let text, _):
            if containsTabThenSubmit(text) {
                return "typing a tab then pressing a key could activate another button."
            }
            if containsEmbeddedNewline(text) {
                return "typing a line break could send or submit the form."
            }
        case .openApp: return "that opens another app."
        case .openURL(let url): return sameHost(url, ctx.taskHost) ? nil : "that leaves the task's site."
        default: break
        }
        guard actsOnFrontApp(action) else { return nil }
        if let taskHost = ctx.taskHost, let pageHost = ctx.pageHost, !sameHost(pageHost, taskHost) { return "the page is not on the task's site." }
        if let taskApp = ctx.taskApp, SendGuard.normalize(taskApp) != SendGuard.normalize(ctx.frontAppName) {
            return "this is not the task's app."
        }
        if ctx.isFirstActionInApp { return "this is the first action in this app." }
        switch action {
        case .type, .typeRef:
            return ctx.targetRole == nil || !ctx.taskNamesField ? "that types into a field the task did not name." : nil
        case .key(let combo):
            let key = KeyCombo(combo)
            let held = !Set(key.modifiers).isDisjoint(with: ["cmd", "ctrl", "option"])
            return held && !allowedCombos.contains(key.canonical) ? "that key combination can change things." : nil
        case .click, .clickRef, .doubleClick, .rightClick:
            guard let role = ctx.targetRole else { return "nothing known is at that spot." }
            if role == VisualElementFusion.visualIconRole {
                return "that visual icon is not verified by accessibility."
            }
            return dragLikeRoles.contains(role) ? "that control needs dragging." : nil
        default:
            return nil
        }
    }

    // MARK: - Helpers

    /// True when `text` contains an embedded line break (`\n`, `\r`, Unicode line separator
    /// `U+2028`, or paragraph separator `U+2029`) that could submit a form or send a message.
    public static func containsEmbeddedNewline(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar == "\n" || scalar == "\r" || scalar == "\u{2028}" || scalar == "\u{2029}"
        }
    }

    /// True when `\t` appears followed later in `text` by a space or line break that could
    /// activate a focused button after Tab moves focus.
    public static func containsTabThenSubmit(_ text: String) -> Bool {
        var sawTab = false
        for scalar in text.unicodeScalars {
            if scalar == "\t" {
                sawTab = true
                continue
            }
            if sawTab {
                if scalar == " " || scalar == "\n" || scalar == "\r" || scalar == "\u{2028}" || scalar == "\u{2029}" {
                    return true
                }
            }
        }
        return false
    }

    /// click, doubleClick, rightClick, clickRef, type, typeRef, key, scroll, menu, drag and hover act on whatever app is in front; the others do not.
    private static func actsOnFrontApp(_ action: AgentAction) -> Bool {
        switch action {
        case .click, .clickRef, .doubleClick, .rightClick, .type, .typeRef, .key, .scroll, .scrollAt, .menu, .drag, .hover:
            return true
        default:
            return false
        }
    }

    /// Extracts the leaf item from a menu path separated by `>`, `→`, or `/`.
    public static func menuLeaf(from path: String) -> String {
        let separators = CharacterSet(charactersIn: ">\u{2192}/")
        let parts = path
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.last ?? path.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The labels the action points at: the element under it, what the model called it, and a URL's words.
    private static func labels(of action: AgentAction, _ ctx: StepContext) -> [String] {
        var labels = [ctx.targetLabel].compactMap { $0 }
        switch action {
        case .click(_, _, let label), .clickRef(_, let label), .doubleClick(_, _, let label), .rightClick(_, _, let label),
             .drag(_, _, _, _, let label), .hover(_, _, _, let label):
            labels.append(label)
        case .menu(let path):
            labels.append(menuLeaf(from: path))
        case .type(_, let into), .typeRef(_, _, let into): labels.append(contentsOf: [into].compactMap { $0 })
        case .openURL(let url):  // the address, not its query: a search for "buy milk" is not a purchase
            let parts = URLComponents(string: url.contains("://") ? url : "https://" + url)
            labels.append((parts?.host ?? "") + " " + (parts?.path ?? ""))
        default: break
        }
        return labels
    }

    /// Whether a keyword starts any word run of the text ("pay" matches "Payments", not "Spay").
    private static func matches(_ text: String, _ keywords: [String]) -> Bool {
        let padded = " \(SendGuard.normalize(text)) "
        return keywords.contains { padded.contains(" \($0)") }
    }

    /// Returns a fixed refusal reason when `bundleID` or `appName` is a blocked system app, else `nil`.
    public static func blockedAppReason(for bundleID: String?, appName: String = "") -> String? {
        isBlockedApp(name: appName, bundleID: bundleID ?? "") ? "that app is off limits." : nil
    }

    public static func isBlockedApp(name: String, bundleID: String) -> Bool {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastComponent = trimmedName.contains("/")
            ? URL(fileURLWithPath: trimmedName).lastPathComponent
            : trimmedName
        let strippedApp = lastComponent.lowercased().hasSuffix(".app")
            ? String(lastComponent.dropLast(4))
            : lastComponent
        return blockedAppNames.contains(SendGuard.normalize(strippedApp))
            || blockedBundleIDs.contains(trimmedName.lowercased())
            || blockedBundleIDs.contains(bundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased())
    }

    /// The host of a URL or a bare address, lowercase and without a leading "www.". Nil when there is none.
    public static func host(of address: String) -> String? {
        let text = address.trimmingCharacters(in: .whitespaces)
        let host = (URLComponents(string: text)?.host ?? URLComponents(string: "https://" + text)?.host)?.lowercased()
        guard let host, !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    private static func sameHost(_ address: String?, _ taskAddress: String?) -> Bool {
        guard let address, let taskAddress, let host = host(of: address) else { return false }
        return host == Self.host(of: taskAddress)
    }
}
