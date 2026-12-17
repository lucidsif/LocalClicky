//
//  SpeculativeIntentRouter.swift
//  LocalBrainKit
//
//  Strictly read-only, zero-side-effect speculative intent pre-scorer for
//  partial ASR transcripts while push-to-talk is still held. Never executes
//  actions; only predicts the likely route and pre-ranks Accessibility
//  candidates before speech endpointing completes.
//

import Foundation

/// Immutable, strictly non-executable snapshot produced from a partial ASR
/// transcript during push-to-talk.
public struct SpeculativeIntentSnapshot: Equatable, Sendable {
    public let partialTranscript: String
    public let normalizedTokens: [String]
    public let capturedAtNanoseconds: UInt64
    public let predictedRoute: ConversationRoute
    public let shortlistedElements: [AXIndexedElement]
    public let sourceElementCount: Int
    public let likelyNeedsScreen: Bool
    public let likelyNeedsDrive: Bool
    public let evaluationLatencyMs: Double

    /// Explicit compile-time/runtime invariant: a speculative snapshot is NEVER
    /// executable until speech endpointing produces the final transcript.
    public var mayExecuteActions: Bool { false }

    public init(
        partialTranscript: String,
        normalizedTokens: [String],
        capturedAtNanoseconds: UInt64,
        predictedRoute: ConversationRoute,
        shortlistedElements: [AXIndexedElement],
        sourceElementCount: Int = 0,
        likelyNeedsScreen: Bool,
        likelyNeedsDrive: Bool,
        evaluationLatencyMs: Double
    ) {
        self.partialTranscript = partialTranscript
        self.normalizedTokens = normalizedTokens
        self.capturedAtNanoseconds = capturedAtNanoseconds
        self.predictedRoute = predictedRoute
        self.shortlistedElements = shortlistedElements
        self.sourceElementCount = sourceElementCount
        self.likelyNeedsScreen = likelyNeedsScreen
        self.likelyNeedsDrive = likelyNeedsDrive
        self.evaluationLatencyMs = evaluationLatencyMs
    }
}

/// Pure, read-only speculative router and candidate pre-ranker for partial
/// push-to-talk transcripts.
public enum SpeculativeIntentRouter: Sendable {
    public static let minPartialCharacters: Int = 4
    public static let minDebounceSeconds: Double = 0.12
    public static let maxReuseAgeSeconds: Double = SpeculativePrefetchPolicy.maxReuseAgeSeconds

    /// Stopwords matching `DriveFastChoiceSelector.shortlistStopwords` so
    /// token extraction and shortlist scoring share identical target words.
    private static let shortlistStopwords: Set<String> = [
        "click", "press", "tap", "hit", "open", "select", "choose", "toggle",
        "check", "uncheck", "go", "to", "the", "a", "an", "on", "in", "at",
        "my", "this", "that", "please", "button", "link", "tab", "menu",
        "item", "icon", "option",
    ]

    private static let reversalMarkers: [String] = [
        "wait no",
        "actually",
        "never mind",
        "nevermind",
        "cancel that",
        "scratch that",
        "instead",
    ]

    /// Gates partial-transcript speculative evaluation by minimum length,
    /// transcript change, and debounce interval.
    public static func shouldEvaluate(
        partialTranscript: String,
        previousTranscript: String?,
        elapsedSinceLastEvalSeconds: Double
    ) -> Bool {
        let trimmed = partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minPartialCharacters else {
            return false
        }
        if let previousTranscript {
            let previousTrimmed = previousTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.caseInsensitiveCompare(previousTrimmed) == .orderedSame {
                return false
            }
            guard elapsedSinceLastEvalSeconds.isFinite,
                  elapsedSinceLastEvalSeconds >= minDebounceSeconds else {
                return false
            }
        }
        return true
    }

    /// Purely predicts the likely route and pre-ranks Top-32 Accessibility
    /// candidates for a partial transcript without triggering any side effects.
    public static func evaluate(
        partialTranscript: String,
        context: ConversationRouter.Context,
        elements: [AXIndexedElement],
        capturedAtNanoseconds: UInt64
    ) -> SpeculativeIntentSnapshot? {
        let trimmed = partialTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minPartialCharacters else {
            return nil
        }

        let startUptime = ProcessInfo.processInfo.systemUptime
        let route = ConversationRouter.route(transcript: trimmed, context: context)
        let likelyNeedsDrive = (route == .computerUse || route == .screenClick)
        let likelyNeedsScreen: Bool
        switch route {
        case .screen, .screenPoint, .screenClick, .screenDraw, .screenSketch, .extendSketch, .computerUse:
            likelyNeedsScreen = true
        default:
            likelyNeedsScreen = false
        }

        let shortlistedElements: [AXIndexedElement]
        if (likelyNeedsDrive || route == .screenPoint), !elements.isEmpty {
            shortlistedElements = DriveFastChoiceSelector.shortlistCandidates(
                task: trimmed,
                elements: elements
            )
        } else {
            shortlistedElements = []
        }

        let tokens = contentTokens(for: trimmed)
        let evaluationLatencyMs = max(0, (ProcessInfo.processInfo.systemUptime - startUptime) * 1000.0)

        return SpeculativeIntentSnapshot(
            partialTranscript: trimmed,
            normalizedTokens: tokens,
            capturedAtNanoseconds: capturedAtNanoseconds,
            predictedRoute: route,
            shortlistedElements: shortlistedElements,
            sourceElementCount: elements.filter { !$0.isSecure }.count,
            likelyNeedsScreen: likelyNeedsScreen,
            likelyNeedsDrive: likelyNeedsDrive,
            evaluationLatencyMs: evaluationLatencyMs
        )
    }

    /// Returns true only when a speculative shortlist is fresh, free of
    /// mid-sentence reversals, and matches the finalized transcript's exact
    /// set of significant content tokens.
    public static func canReuseShortlist(
        snapshot: SpeculativeIntentSnapshot,
        finalTranscript: String,
        nowNanoseconds: UInt64
    ) -> Bool {
        guard !snapshot.shortlistedElements.isEmpty else {
            return false
        }
        guard nowNanoseconds >= snapshot.capturedAtNanoseconds else {
            return false
        }
        let ageSeconds = Double(nowNanoseconds - snapshot.capturedAtNanoseconds) / 1_000_000_000.0
        guard ageSeconds.isFinite, ageSeconds <= maxReuseAgeSeconds else {
            return false
        }

        let normalizedFinal = SendGuard.normalize(finalTranscript)
        guard !normalizedFinal.isEmpty else {
            return false
        }
        let paddedFinal = " \(normalizedFinal) "
        for marker in reversalMarkers where paddedFinal.contains(" \(marker) ") {
            return false
        }

        let finalTokens = contentTokens(for: finalTranscript)
        guard !finalTokens.isEmpty, !snapshot.normalizedTokens.isEmpty else {
            return false
        }

        let snapshotTokenSet = Set(snapshot.normalizedTokens)
        return Set(finalTokens) == snapshotTokenSet
    }

    /// Extracts ordered, deduplicated significant non-stopword content tokens
    /// via `SendGuard.normalize`.
    public static func contentTokens(for transcript: String) -> [String] {
        let normalized = SendGuard.normalize(transcript)
        guard !normalized.isEmpty else {
            return []
        }
        let filtered = normalized
            .split(separator: " ")
            .map(String.init)
            .filter { !shortlistStopwords.contains($0) }
        var seen = Set<String>()
        return filtered.filter { seen.insert($0).inserted }
    }
}
