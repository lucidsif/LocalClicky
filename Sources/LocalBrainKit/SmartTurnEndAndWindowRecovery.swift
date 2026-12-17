//
//  SmartTurnEndAndWindowRecovery.swift
//  LocalBrainKit
//
//  Two pure-Swift latency & accuracy helpers:
//    1. `SmartTurnEndPolicy`: clause-aware adaptive silence hang for hands-free
//       Live Companion (~0.30s on crisp complete commands, 0.65s standard, 0.85s on
//       trailing mid-sentence connectors) so replies feel ~350 ms snappier without
//       cutting the user off mid-thought.
//    2. `WindowMoveDeltaReprojector`: re-projects planned CG screen coordinates when
//       a target window moved between `observe()` and `execute()`, and blocks clicks
//       if the window collapsed or vanished.
//

import CoreGraphics
import Foundation

public enum SmartTurnEndPolicy: Sendable {
    public static let fastCompleteHangSeconds: TimeInterval = 0.30
    public static let standardHangSeconds: TimeInterval = 0.65
    public static let midSentenceExtendedHangSeconds: TimeInterval = 0.85

    private static let trailingConnectors: Set<String> = [
        "and", "or", "but", "so", "to", "for", "with", "about", "in", "on", "at",
        "of", "from", "into", "onto", "that", "which", "who", "when", "where",
        "because", "if", "then", "also", "plus", "the", "a", "an", "my", "your",
        "এবং", "কিন্তু", "যে", "যদি", "কারণ", "জন্য", "থেকে",
    ]

    private static let completeShortCommandStarters: [String] = [
        "stop", "cancel", "pause", "resume", "continue", "undo", "redo",
        "scroll ", "next tab", "previous tab", "go back", "go forward",
        "zoom in", "zoom out", "reset zoom", "open ", "click ", "close ",
        "copy ", "yes", "no", "ok", "okay", "sure", "thanks", "thank you",
    ]

    /// Computes the recommended silence hang duration before finalizing an utterance.
    public static func recommendedSilenceHangSeconds(partialTranscript: String?) -> TimeInterval {
        guard let raw = partialTranscript?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return standardHangSeconds
        }

        let lowered = raw.lowercased()
        let cleanedWords = lowered
            .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}\s']+"#, with: " ", options: .regularExpression)
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)

        guard let lastWord = cleanedWords.last else {
            return standardHangSeconds
        }

        // Trailing mid-sentence connector or comma -> extend silence window so we don't cut off.
        if raw.hasSuffix(",") || raw.hasSuffix("...") || trailingConnectors.contains(lastWord) {
            return midSentenceExtendedHangSeconds
        }

        // Crisp complete command (1–5 words) or terminal sentence punctuation -> fast hang.
        if raw.hasSuffix("?") || raw.hasSuffix("!") {
            return fastCompleteHangSeconds
        }
        if cleanedWords.count <= 5,
           completeShortCommandStarters.contains(where: { lowered == $0 || lowered.hasPrefix($0) }) {
            return fastCompleteHangSeconds
        }

        return standardHangSeconds
    }
}

public enum WindowMoveDeltaReprojector: Sendable {
    public struct Result: Equatable, Sendable {
        public let adjustedPoint: CGPoint
        public let shiftedBy: CGVector
        public let didShift: Bool

        public init(adjustedPoint: CGPoint, shiftedBy: CGVector, didShift: Bool) {
            self.adjustedPoint = adjustedPoint
            self.shiftedBy = shiftedBy
            self.didShift = didShift
        }
    }

    /// Re-projects `plannedPoint` if the target window's origin moved between `observe()`
    /// and `execute()`. Returns `nil` if the window collapsed/vanished (`width < 20` or `height < 20`)
    /// or the projected point falls outside the current window bounds.
    public static func reproject(
        plannedPoint: CGPoint,
        observedWindowFrame: CGRect?,
        currentWindowFrame: CGRect?
    ) -> Result? {
        guard plannedPoint.x.isFinite, plannedPoint.y.isFinite else { return nil }
        guard let oldFrame = observedWindowFrame,
              let newFrame = currentWindowFrame else {
            return Result(adjustedPoint: plannedPoint, shiftedBy: .zero, didShift: false)
        }
        guard newFrame.width >= 20, newFrame.height >= 20,
              oldFrame.width >= 20, oldFrame.height >= 20 else {
            return nil
        }

        let dx = newFrame.origin.x - oldFrame.origin.x
        let dy = newFrame.origin.y - oldFrame.origin.y
        let moved = abs(dx) >= 2.0 || abs(dy) >= 2.0
        let adjusted = moved
            ? CGPoint(x: plannedPoint.x + dx, y: plannedPoint.y + dy)
            : plannedPoint

        // Keep clicks strictly inside the current window bounds (with 4pt tolerance).
        let toleranceRect = newFrame.insetBy(dx: -4, dy: -4)
        guard toleranceRect.contains(adjusted) else { return nil }

        return Result(
            adjustedPoint: adjusted,
            shiftedBy: moved ? CGVector(dx: dx, dy: dy) : .zero,
            didShift: moved
        )
    }
}
