//
//  DriveFastChoiceSelector.swift
//  LocalBrainKit
//
//  Pure-Swift eligibility gate, request builder, threshold resolver, and JSON
//  formatter for System-1 fast UI choice selection over indexed AX elements.
//

import CoreGraphics
import Foundation

/// Confidence and top-1-vs-top-2 margin thresholds required to accept a
/// System-1 fast choice without escalating to the full Computer Use loop.
public struct FastChoiceThreshold: Equatable, Sendable {
    public let minConfidence: Double
    public let minMargin: Double

    public init(minConfidence: Double, minMargin: Double) {
        self.minConfidence = minConfidence
        self.minMargin = minMargin
    }

    public static let balanced = FastChoiceThreshold(minConfidence: 0.72, minMargin: 0.20)
    public static let strict = FastChoiceThreshold(minConfidence: 0.85, minMargin: 0.30)
    public static let fast = FastChoiceThreshold(minConfidence: 0.60, minMargin: 0.12)
}

/// Pure eligibility, request construction, and action resolution helpers for
/// System-1 fast choice selection in Drive mode.
public enum DriveFastChoiceSelector {
    public static let minCandidates = 2
    public static let maxCandidates = 52
    public static let shortlistLimit = 32
    public static let maxEligibleElements = 500
    public static let escalateChoice = "__escalate__"

    private static let shortlistStopwords: Set<String> = [
        "click", "press", "tap", "hit", "open", "select", "choose", "toggle",
        "check", "uncheck", "go", "to", "the", "a", "an", "on", "in", "at",
        "my", "this", "that", "please", "button", "link", "tab", "menu",
        "item", "icon", "option",
    ]

    private static let interactiveRoles: Set<String> = [
        "AXButton",
        "AXLink",
        "AXMenuItem",
        "AXTab",
        "AXRadioButton",
        "AXCheckBox",
        "AXPopUpButton",
        "AXDisclosureTriangle",
    ]

    private static let disallowedSubstrings: [String] = [
        "type ",
        "type into",
        "write ",
        "enter ",
        "fill ",
        "reply ",
        "email ",
        "message ",
        "search for ",
        "drag ",
        "scroll ",
        "press cmd",
        "press command",
        "press ctrl",
        "press control",
        "press option",
        "press alt",
        "press shift",
        "open url",
        "https://",
        "http://",
        " > ",
        "compose a",
        "compose an",
        "draft a",
        "draft an",
        "sign up",
    ]

    private static let disallowedWordTokens: Set<String> = [
        "type",
        "typing",
        "write",
        "enter",
        "fill",
        "form",
        "forms",
        "contact",
        "contacts",
        "bottom",
        "complete",
        "submit",
        "signup",
        "register",
        "checkout",
        "reply",
        "drag",
        "dragging",
        "scroll",
        "scrolling",
        "shortcut",
        "shortcuts",
        "hotkey",
        "hotkeys",
        "color",
        "colors",
        "colour",
        "image",
        "images",
        "photo",
        "photos",
        "screenshot",
        "screenshots",
        "chart",
        "charts",
        "draw",
        "drawing",
    ]

    /// True when the task and current indexed AX element count are suitable for
    /// single-step bounded fast choice selection rather than full VLM/AX planning.
    public static func isEligible(
        task: String,
        elements: [AXIndexedElement],
        history: [String] = []
    ) -> Bool {
        guard (minCandidates...maxEligibleElements).contains(elements.count) else {
            return false
        }

        let trimmed = task.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return false
        }

        let lower = trimmed.lowercased()
        for phrase in disallowedSubstrings where lower.contains(phrase) {
            return false
        }

        let tokens = lower.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        for token in tokens where disallowedWordTokens.contains(token) {
            return false
        }

        _ = history
        return true
    }

    /// Pure, deterministic Top-N lexical + interactive-role pre-shortlister for large
    /// Accessibility trees. Drops secure fields, returns unchanged order when `<= maxCount`,
    /// and preserves each element's original `ref` (`e147`, etc.).
    public static func shortlistCandidates(
        task: String,
        elements: [AXIndexedElement],
        maxCount: Int = shortlistLimit
    ) -> [AXIndexedElement] {
        guard maxCount > 0 else { return [] }

        let safeElements = elements.filter { !$0.isSecure }
        guard safeElements.count > maxCount else {
            return safeElements
        }

        let taskNorm = SendGuard.normalize(task)
        let taskTokens = taskNorm
            .split(separator: " ")
            .map(String.init)
            .filter { !shortlistStopwords.contains($0) }
        let targetPhrase = taskTokens.joined(separator: " ")

        var seenTokens = Set<String>()
        let uniqueTaskTokens = taskTokens.filter { seenTokens.insert($0).inserted }

        var scored: [(index: Int, score: Int, element: AXIndexedElement)] = []
        scored.reserveCapacity(safeElements.count)

        for (index, element) in safeElements.enumerated() {
            let labelNorm = SendGuard.normalize(element.label)
            let labelWords = labelNorm.isEmpty ? [] : labelNorm.split(separator: " ").map(String.init)

            let valueWords: [String]
            if let rawValue = element.value, !rawValue.isEmpty {
                let valueNorm = SendGuard.normalize(rawValue)
                valueWords = valueNorm.isEmpty ? [] : valueNorm.split(separator: " ").map(String.init)
            } else {
                valueWords = []
            }

            let candidateWords = labelWords + valueWords
            let candidateWordSet = Set(candidateWords)

            var score = 0
            if !labelNorm.isEmpty, !targetPhrase.isEmpty {
                if labelNorm == targetPhrase {
                    score += 100
                } else if " \(labelNorm) ".contains(" \(targetPhrase) ")
                    || " \(targetPhrase) ".contains(" \(labelNorm) ") {
                    score += 65
                }
            }

            for token in uniqueTaskTokens {
                if candidateWordSet.contains(token) {
                    score += 25
                } else if token.count >= 3,
                          candidateWords.contains(where: { word in
                              word.contains(token) || (word.count >= 3 && token.contains(word))
                          }) {
                    score += 12
                }
            }

            if interactiveRoles.contains(element.role) {
                score += 8
            }
            if element.canPress {
                score += 4
            }
            if element.label.contains(where: { !$0.isWhitespace && !$0.isNewline }) {
                score += 2
            }

            scored.append((index: index, score: score, element: element))
        }

        scored.sort { lhs, rhs in
            if lhs.score != rhs.score {
                return lhs.score > rhs.score
            }
            return lhs.index < rhs.index
        }

        return scored.prefix(maxCount).map(\.element)
    }

    /// Converts up to `min(shortlistLimit, maxCandidates)` (32) pre-shortlisted `AXIndexedElement`
    /// items into a `SystemOneRequest` with normalized `0...1000` bounding boxes (when
    /// `displayFrame` is non-empty), compact state text, and formatted options.
    public static func buildRequest(
        task: String,
        frontAppName: String,
        elements: [AXIndexedElement],
        history: [String] = [],
        displayFrame: CGRect? = nil,
        timeoutSeconds: Double = 0.35,
        preShortlistedElements: [AXIndexedElement]? = nil
    ) -> SystemOneRequest {
        let cappedElements: [AXIndexedElement]
        if let pre = preShortlistedElements, !pre.isEmpty {
            cappedElements = Array(pre.filter { !$0.isSecure }.prefix(min(shortlistLimit, maxCandidates)))
        } else {
            cappedElements = shortlistCandidates(
                task: task,
                elements: elements,
                maxCount: min(shortlistLimit, maxCandidates)
            )
        }

        var candidates: [SystemOneCandidate] = []
        candidates.reserveCapacity(cappedElements.count)

        var options: [String] = []
        options.reserveCapacity(cappedElements.count + 1)

        for element in cappedElements {
            let roleText = AccessibilitySummary.roleWords(AccessibilityElementRecord(role: element.role))
            let cleanedLabel = collapseWhitespace(element.label)
            let normBBox = normalizedBBox(for: element.frame, within: displayFrame)

            candidates.append(SystemOneCandidate(
                ref: element.ref,
                role: roleText,
                label: cleanedLabel,
                normalizedBBox: normBBox
            ))

            if cleanedLabel.isEmpty {
                options.append("[\(element.ref)] \(roleText)")
            } else {
                options.append("[\(element.ref)] \(roleText) \(cleanedLabel)")
            }
        }
        options.append(escalateChoice)

        var stateLines: [String] = []
        let trimmedApp = frontAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedApp.isEmpty {
            stateLines.append("Front app: \(trimmedApp)")
        }
        let recentHistory = history
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .suffix(4)
        if !recentHistory.isEmpty {
            stateLines.append("Recent steps: \(recentHistory.joined(separator: " -> "))")
        }
        let elementSummary = ComputerUseRefFormatter.formatSummary(cappedElements, maxCharacters: 1800)
        if !elementSummary.isEmpty {
            stateLines.append("Elements:\n\(elementSummary)")
        }

        return SystemOneRequest(
            task: task,
            frontAppName: frontAppName,
            state: stateLines.joined(separator: "\n"),
            candidates: candidates,
            options: options,
            timeoutSeconds: timeoutSeconds
        )
    }

    /// Resolves a `SystemOneChoiceResult` into `.clickRef` if and only if the choice
    /// is not `__escalate__`, meets both `minConfidence` and `minMargin`, and matched
    /// a concrete candidate.
    public static func resolveAction(
        result: SystemOneChoiceResult,
        threshold: FastChoiceThreshold = .balanced
    ) -> AgentAction? {
        guard result.choice != escalateChoice,
              result.confidence.isFinite,
              result.margin.isFinite,
              result.confidence >= threshold.minConfidence,
              result.margin >= threshold.minMargin,
              let cand = result.matchedCandidate,
              !cand.ref.isEmpty else {
            return nil
        }
        return .clickRef(ref: cand.ref, label: cand.label)
    }

    /// Encodes `.clickRef(ref:label:)` into `{"action":"click_ref","ref":...,"label":...}`
    /// using `JSONSerialization` for guaranteed escaping safety.
    public static func encodeJSONReply(for action: AgentAction) -> String? {
        guard case let .clickRef(ref, label) = action else {
            return nil
        }
        let object: [String: Any] = [
            "action": "click_ref",
            "ref": ref,
            "label": label,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return json
    }

    // MARK: - Private Helpers

    private static func normalizedBBox(for elementFrame: CGRect, within displayFrame: CGRect?) -> [Int]? {
        guard let displayFrame,
              displayFrame.origin.x.isFinite,
              displayFrame.origin.y.isFinite,
              displayFrame.size.width.isFinite,
              displayFrame.size.height.isFinite,
              displayFrame.size.width > 0,
              displayFrame.size.height > 0,
              elementFrame.origin.x.isFinite,
              elementFrame.origin.y.isFinite,
              elementFrame.size.width.isFinite,
              elementFrame.size.height.isFinite else {
            return nil
        }

        let rawX1 = ((elementFrame.minX - displayFrame.minX) / displayFrame.width) * 1000.0
        let rawY1 = ((elementFrame.minY - displayFrame.minY) / displayFrame.height) * 1000.0
        let rawX2 = ((elementFrame.maxX - displayFrame.minX) / displayFrame.width) * 1000.0
        let rawY2 = ((elementFrame.maxY - displayFrame.minY) / displayFrame.height) * 1000.0

        let x1 = clamp1000(rawX1)
        let y1 = clamp1000(rawY1)
        let x2 = max(x1, clamp1000(rawX2))
        let y2 = max(y1, clamp1000(rawY2))
        return [x1, y1, x2, y2]
    }

    private static func clamp1000(_ value: Double) -> Int {
        guard value.isFinite else { return 0 }
        return min(max(Int(value.rounded()), 0), 1000)
    }

    private static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}
