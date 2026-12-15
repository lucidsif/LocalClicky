//
//  LiveCompanion.swift
//  LocalBrainKit
//
//  Pure, deterministic core models and policies for:
//    1. DictationTriggerMode (hold-to-talk vs tap-to-toggle dictation)
//    2. LiveCompanionEchoGate (prevents continuous hands-free mode from hearing
//       LocalClicky's own TTS output or immediate post-speech echo tail)
//    3. LiveCompanionPolicy (conversational utterance gating, EN/BN stop-command
//       detection, and screen-watching context attachment across all backends).
//

import Foundation

/// How the push-to-talk dictation shortcut activates and ends a recording.
public enum DictationTriggerMode: String, CaseIterable, Codable, Equatable, Sendable {
    case hold
    case tapToToggle

    public var displayName: String {
        switch self {
        case .hold:
            return "Hold to talk"
        case .tapToToggle:
            return "Press to start / stop"
        }
    }

    public var shortLabel: String {
        switch self {
        case .hold:
            return "Hold"
        case .tapToToggle:
            return "Tap toggle"
        }
    }

    public var hintText: String {
        switch self {
        case .hold:
            return "Hold shortcut while speaking, release to send"
        case .tapToToggle:
            return "Press once to start speaking, press again to stop"
        }
    }
}

/// Echo gate that prevents continuous Live Companion mode from feeding
/// LocalClicky's own spoken audio (or its trailing room reverb / buffer tail)
/// back into the speech recognizer as a new user turn.
public struct LiveCompanionEchoGate: Equatable, Sendable {
    public static let defaultPostSpeechGuardSeconds: TimeInterval = 0.55

    public private(set) var lastSpeechEndedAt: Date?

    public init(lastSpeechEndedAt: Date? = nil) {
        self.lastSpeechEndedAt = lastSpeechEndedAt
    }

    public mutating func recordSpeechEnded(at now: Date = Date()) {
        lastSpeechEndedAt = now
    }

    public mutating func reset() {
        lastSpeechEndedAt = nil
    }

    /// Returns `true` only when an audio segment was captured while the
    /// assistant was not speaking and strictly outside the post-speech echo guard window.
    public func shouldAcceptAudioSegment(
        isAssistantSpeaking: Bool,
        segmentStartedAt: Date,
        now: Date = Date(),
        guardSeconds: TimeInterval = defaultPostSpeechGuardSeconds
    ) -> Bool {
        _ = now
        if isAssistantSpeaking {
            return false
        }
        if let ended = lastSpeechEndedAt {
            let safeGuard = max(0, guardSeconds)
            if segmentStartedAt < ended.addingTimeInterval(safeGuard) {
                return false
            }
        }
        return true
    }
}

/// Pure conversational gating, stop-command recognition, and screen-watching
/// context policy for continuous Live Companion mode.
public enum LiveCompanionPolicy {
    public static let liveScreenWatchingHint: String =
        "You are in continuous hands-free live companion mode watching the user's screen with them. Keep replies crisp, natural, and conversational (1-3 short sentences unless they ask for detail). Use the attached webpage/screen context naturally when relevant to what they asked, and ignore unrelated screen clutter when they ask a general question."

    private static let fillerTokens: Set<String> = Set([
        "um", "umm", "ummm",
        "uh", "uhh", "uhhh",
        "er", "erm", "err",
        "ah", "ahh", "eh",
        "oh", "ohh",
        "hm", "hmm", "hmmm",
        "mm", "mmm",
        "mm-hm", "mmhm", "mhm",
        "uh-huh", "uhhuh", "uh-uh",
        "হুঁ", "হু"
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let fillerPhrases: Set<String> = Set([
        "mm hm",
        "uh huh",
        "uh uh"
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let stopPhrases: [String] = [
        // English stop commands
        "stop listening",
        "pause listening",
        "stop live mode",
        "stop live companion",
        "exit live mode",
        "exit live companion",
        "turn off live mode",
        "turn off live companion",
        "disable live mode",
        "disable live companion",
        "end live mode",
        "end live companion",
        "leave live mode",
        "leave live companion",
        "pause live mode",
        "pause live companion",
        "quit live mode",
        "quit live companion",
        // Bengali stop commands
        "লাইভ মোড বন্ধ করো",
        "লাইভ মোড বন্ধ কর",
        "লাইভ মোড বন্ধ করুন",
        "লাইভ মোড থামাও",
        "লাইভ মোড থামান",
        "শোনা বন্ধ করো",
        "শোনা বন্ধ কর",
        "শোনা বন্ধ করুন",
        "লাইভ কম্প্যানিয়ন বন্ধ করো",
        "লাইভ কম্প্যানিয়ন বন্ধ করুন"
    ].map(\.precomposedStringWithCanonicalMapping)

    /// Returns `true` when `transcript` represents a real conversational
    /// utterance worth answering in continuous Live Companion mode.
    ///
    /// Drops Whisper control/silence artifacts, empty or sub-2-character noise,
    /// pure filler backchannels (`"um"`, `"uh"`, `"hmm"`, `"mm-hm"`, `"হুঁ"`, …),
    /// and exact normalized immediate duplicates of `previousUserUtterance`,
    /// while preserving short real questions and commands (`"why?"`, `"what's that?"`,
    /// `"stop"`, `"yes"`, `"no"`, `"কেমন আছো?"`, `"হ্যাঁ"`, `"না"`).
    public static func shouldProcessUtterance(
        _ transcript: String,
        previousUserUtterance: String? = nil
    ) -> Bool {
        let stripped = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
        let nonWhitespaceScalarCount = stripped.unicodeScalars.reduce(into: 0) { count, scalar in
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                count += 1
            }
        }
        guard nonWhitespaceScalarCount >= 2 else { return false }

        let normalized = normalizeForComparison(stripped)
        guard !normalized.isEmpty else { return false }

        let meaningfulScalarCount = normalized.unicodeScalars.reduce(into: 0) { count, scalar in
            let v = scalar.value
            if (v >= 0x0980 && v <= 0x09FF) || CharacterSet.alphanumerics.contains(scalar) {
                count += 1
            }
        }
        guard meaningfulScalarCount >= 2 else { return false }

        if fillerPhrases.contains(normalized) {
            return false
        }

        let tokens = tokenizeWords(normalized)
        guard !tokens.isEmpty else { return false }
        if tokens.allSatisfy({ fillerTokens.contains($0) }) {
            return false
        }

        if let previousUserUtterance {
            let prevNormalized = normalizeForComparison(
                SpokenLanguageDetector.stripWhisperArtifacts(previousUserUtterance)
            )
            if !prevNormalized.isEmpty && normalized == prevNormalized {
                return false
            }
        }

        return true
    }

    /// Returns `true` for explicit spoken commands to stop or pause continuous
    /// Live Companion mode (in English or Bengali).
    public static func wantsStopLiveCompanion(_ transcript: String) -> Bool {
        let stripped = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
        let normalized = normalizeForComparison(stripped)
        guard !normalized.isEmpty else { return false }

        let padded = " \(normalized) "
        for phrase in stopPhrases {
            if padded.contains(" \(phrase) ") {
                return true
            }
        }
        return false
    }

    /// Returns `true` when Live Companion should proactively attach screen/page
    /// context for `route` while screen watching is enabled.
    public static func shouldAttachLiveScreenContext(
        route: ConversationRoute,
        watchScreenEnabled: Bool
    ) -> Bool {
        guard watchScreenEnabled else { return false }
        switch route {
        case .text, .screen:
            return true
        case .screenPoint,
             .screenClick,
             .screenDraw,
             .screenSketch,
             .visualStage,
             .clearMarks,
             .keepSketch,
             .undoSketch,
             .describeSketch,
             .extendSketch,
             .browserCommand,
             .openApp,
             .copyLastAnswer,
             .showText,
             .webReach,
             .setTimer,
             .spotify,
             .playMedia,
             .draftEmail,
             .bearNote,
             .refuseSend,
             .computerUse,
             .desktopCommand,
             .directDictate,
             .rewriteSelection:
            return false
        }
    }

    // MARK: - Private helpers

    private static func normalizeForComparison(_ text: String) -> String {
        var precomposed = text.precomposedStringWithCanonicalMapping.lowercased()
        precomposed = precomposed
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")

        var out = String()
        out.reserveCapacity(precomposed.count)
        var lastWasSpace = true

        for scalar in precomposed.unicodeScalars {
            let v = scalar.value
            let isBengali = (v >= 0x0980 && v <= 0x09FF)
            let isWordChar = isBengali
                || CharacterSet.alphanumerics.contains(scalar)
                || scalar == "-"
                || scalar == "'"
                || scalar == "\u{200C}"
                || scalar == "\u{200D}"
            if isWordChar {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                out.append(" ")
                lastWasSpace = true
            }
        }
        if out.last == " " {
            out.removeLast()
        }
        return out
    }

    private static func tokenizeWords(_ normalized: String) -> [String] {
        normalized
            .split(separator: " ", omittingEmptySubsequences: true)
            .map { token -> String in
                String(token).trimmingCharacters(in: CharacterSet(charactersIn: "-'"))
            }
            .filter { !$0.isEmpty }
    }
}
