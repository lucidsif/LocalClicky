//
//  DualSystemDispatcher.swift
//  LocalBrainKit
//
//  Dual-system foreground/background dispatcher (inspired by Doppio & Qwen-Live-Harness):
//  while a multi-step background Drive run executes asynchronously, classifies new
//  spoken or typed user turns into:
//    - `.stopBackground` (halt Drive immediately)
//    - `.statusCheck` (0-LLM instant reply from `BackgroundTaskSnapshot`)
//    - `.steerBackground(instruction:requiresFreshReGround:)` (invalidate stale cache,
//       re-ground at 1280px, and steer the active Drive run)
//    - `.foregroundConversation(query:)` (answer concurrently in the foreground on the
//       Chat backend without interrupting or hijacking the background Drive run)
//

import Foundation

/// Live snapshot of an active background Drive / Computer Use task for 0-LLM status checks
/// and foreground HUD pills.
public struct BackgroundTaskSnapshot: Equatable, Sendable {
    public let isRunning: Bool
    public let isPaused: Bool
    public let taskSummary: String
    public let activeAppName: String
    public let currentStep: Int
    public let totalSteps: Int
    public let lastActionLabel: String?
    public let elapsedSeconds: Int

    public init(
        isRunning: Bool,
        isPaused: Bool = false,
        taskSummary: String,
        activeAppName: String,
        currentStep: Int,
        totalSteps: Int,
        lastActionLabel: String? = nil,
        elapsedSeconds: Int = 0
    ) {
        self.isRunning = isRunning
        self.isPaused = isPaused
        self.taskSummary = taskSummary
        self.activeAppName = activeAppName
        self.currentStep = max(0, currentStep)
        self.totalSteps = max(1, totalSteps)
        self.lastActionLabel = lastActionLabel
        self.elapsedSeconds = max(0, elapsedSeconds)
    }

    /// Concise 0-LLM spoken/text progress line for `.statusCheck` turns.
    public var spokenStatusLine: String {
        guard isRunning else { return "no background task is running right now." }
        let appPart = activeAppName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? ""
            : " in \(activeAppName)"
        let stepPart = currentStep > 0 ? "step \(currentStep) of \(totalSteps)" : "getting started"
        let actionPart: String
        if let last = lastActionLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !last.isEmpty {
            actionPart = " — \(last)"
        } else {
            actionPart = ""
        }
        if isPaused {
            return "paused on \(stepPart)\(appPart)\(actionPart). say continue when you're ready."
        }
        return "working on \(stepPart)\(appPart)\(actionPart)."
    }

    /// Compact badge label for top-right / notch HUD display while foreground chat is active.
    public var compactBadgeText: String {
        guard isRunning else { return "" }
        let stepText = currentStep > 0 ? "Step \(currentStep)/\(totalSteps)" : "Starting"
        let state = isPaused ? "Paused" : stepText
        if activeAppName.isEmpty {
            return state
        }
        return "\(activeAppName) · \(state)"
    }
}

/// How a new user utterance or typed message should dispatch while a background task is active.
public enum DualSystemTurnDisposition: Equatable, Sendable {
    case stopBackground
    case statusCheck
    case steerBackground(instruction: String, requiresFreshReGround: Bool)
    case foregroundConversation(query: String)
}

public enum DualSystemDispatcher: Sendable {
    private static let stopPhrases: Set<String> = Set([
        "stop", "stop it", "stop that", "stop now", "stop driving",
        "cancel", "cancel that", "cancel it", "abort", "abort that",
        "never mind", "nevermind", "wait stop", "hold on stop", "no stop",
        "থামো", "থামুন", "থামাও", "বন্ধ করো", "বন্ধ করুন", "বাদ দাও",
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let statusPhrases: Set<String> = Set([
        "status", "progress", "update", "how is it going", "hows it going",
        "how's it going", "what are you doing", "what are you working on",
        "what step", "what step are you on", "where are you", "are you done",
        "are you done yet", "almost done", "how far along", "how far along are you",
        "কি অবস্থা", "কতদূর হলো", "কত দূর হলো", "কাজ কি শেষ", "শেষ হয়েছে",
    ].map(\.precomposedStringWithCanonicalMapping))

    /// Explicit steering / UI-editing markers that mean the user is redirecting the active
    /// background Drive task rather than asking an unrelated foreground question.
    private static let steeringMarkers: [String] = [
        "instead", "actually ", "wait ", "change ", "keep ", "skip ", "dont ", "don't ",
        "do not ", "use ", "put ", "enter ", "type ", "click ", "tap ", "press ", "scroll ",
        "select ", "choose ", "open ", "close ", "fill ", "delete ", "remove ", "replace ",
        "back up", "go back", "try ", "submit", "send it", "save it",
        "the field", "that field", "the button", "that button", "the form", "that form",
        "the title", "paragraph", "second ", "first ", "bottom", "top ",
        "পরিবর্তে", "ওটা না", "বদলে", "ক্লিক", "টাইপ", "স্ক্রল",
    ]

    /// Standalone conversational question starters that cleanly indicate a foreground chat turn
    /// when no steering / UI-editing markers are present.
    private static let foregroundQuestionStarters: [String] = [
        "what is ", "what's ", "whats ", "what are ", "what time ", "what does ",
        "who is ", "who's ", "who was ", "who wrote ", "who made ",
        "when is ", "when was ", "when did ",
        "where is ", "where's ", "where are ",
        "why is ", "why does ", "why do ", "why did ",
        "how is ", "how does ", "how do ", "how many ", "how much ", "how long ", "how old ",
        "explain ", "define ", "tell me about ", "summarize ", "translate ",
        "can you explain ", "could you explain ", "quick question", "by the way",
        "while you do that", "while that runs", "in the meantime",
        "কীভাবে ", "কেন ", "কত ", "কোথায় ", "কে ", "ব্যাখ্যা করো", "অনুবাদ করো",
    ]

    /// Classifies `transcript` arriving while a background Drive run (`activeTask`) is running.
    public static func classify(
        transcript: String,
        activeTask: BackgroundTaskSnapshot?
    ) -> DualSystemTurnDisposition {
        let trimmed = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .statusCheck
        }

        let normalized = normalize(trimmed)
        if stopPhrases.contains(normalized) {
            return .stopBackground
        }
        if statusPhrases.contains(normalized) || matchesStatusPattern(normalized) {
            return .statusCheck
        }

        // If no background task is actually running, treat as foreground conversation.
        guard let activeTask, activeTask.isRunning else {
            return .foregroundConversation(query: trimmed)
        }

        let padded = " \(normalized) "
        let hasSteeringMarker = steeringMarkers.contains { marker in
            if marker.hasSuffix(" ") {
                return normalized.hasPrefix(marker) || padded.contains(" \(marker)")
            }
            return normalized.contains(marker)
        }

        // Explicit foreground-while-running phrasing ("while you do that, what is...") wins
        // unless the clause after the comma clearly steers the UI.
        let startsWithForegroundQuestion = foregroundQuestionStarters.contains { starter in
            normalized.hasPrefix(starter)
        }
        let endsWithQuestionMark = trimmed.hasSuffix("?")

        if startsWithForegroundQuestion && !hasSteeringMarker {
            return .foregroundConversation(query: trimmed)
        }
        if endsWithQuestionMark && !hasSteeringMarker {
            return .foregroundConversation(query: trimmed)
        }

        // Everything else while Drive is active is a live course-correction / steering directive
        // that triggers fresh re-grounding so Drive never acts on stale refs.
        return .steerBackground(instruction: trimmed, requiresFreshReGround: true)
    }

    private static func matchesStatusPattern(_ normalized: String) -> Bool {
        normalized.hasPrefix("what step")
            || normalized.hasPrefix("how far along")
            || normalized.hasPrefix("are you done")
            || normalized.hasPrefix("status of")
            || normalized == "status check"
    }

    private static func normalize(_ raw: String) -> String {
        raw.precomposedStringWithCanonicalMapping
            .lowercased()
            .replacingOccurrences(of: #"[^\p{L}\p{M}\p{N}\s']+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
