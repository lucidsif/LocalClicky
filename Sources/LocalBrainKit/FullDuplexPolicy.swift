//
//  FullDuplexPolicy.swift
//  LocalBrainKit
//
//  Pure, deterministic full-duplex voice barge-in and hands-free mid-Drive
//  steering policy (EN + Bengali). Decides:
//    1. When sustained user speech onset (~220 ms) should immediately flush
//       assistant TTS playback (AEC-aware RMS thresholds).
//    2. Whether a transcript captured during/right after TTS is assistant echo.
//    3. How a spoken interruption routes during active Drive runs (consent,
//       stop, pause, resume, undo, or mid-flight steering) vs normal chat turns.
//

import Foundation

/// Action to take when a full-duplex voice interruption arrives in Live Companion mode.
public enum FullDuplexAction: Equatable, Sendable {
    /// Answer an active Drive consent card (`yes` / `no` / `always`).
    case deliverConsent(ConsentAnswer)
    /// Immediately stop the active Drive run.
    case stopDrive
    /// Pause the active Drive run between steps.
    case pauseDrive
    /// Resume a paused Drive run.
    case resumeDrive
    /// Undo the last reversible step in the active Drive run.
    case undoLastStep
    /// Inject a spoken mid-flight steering correction into `DriveAgentRun.steer(_:)`.
    case steerDrive(String)
    /// Interrupt an ordinary assistant reply / TTS playback and start a fresh turn.
    case bargeInNewTurn(String)
    /// Ignore Whisper noise, pure filler, or likely TTS echo bleed.
    case ignore
}

/// Pure full-duplex barge-in and mid-flight Drive voice-steering classifier.
public enum FullDuplexPolicy: Sendable {
    /// Minimum sustained speech duration before cutting off assistant TTS on onset,
    /// filtering out transient clicks, coughs, and keyboard taps.
    public static let minOnsetDurationSeconds: TimeInterval = 0.22

    /// RMS threshold for instant TTS barge-in when macOS hardware Voice Processing AEC is active.
    public static let aecOnsetRMSThreshold: Float = 0.020

    /// Higher RMS threshold when Voice Processing AEC is unavailable on the current audio device,
    /// reducing false self-interruptions from speaker bleed.
    public static let fallbackOnsetRMSThreshold: Float = 0.042

    /// Word-overlap threshold (`>= 75%`) above which a transcript captured while the assistant
    /// was speaking is treated as assistant TTS echo bleed.
    public static let echoOverlapThreshold: Double = 0.75

    private static let driveStopPhrases: Set<String> = Set([
        "stop", "stop it", "stop that", "stop now", "stop driving",
        "cancel", "cancel that", "cancel it", "abort", "abort that",
        "never mind", "nevermind", "wait stop", "hold on stop", "no stop",
        "থামো", "থামুন", "থামাও", "বন্ধ করো", "বন্ধ করুন", "বাদ দাও",
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let drivePausePhrases: Set<String> = Set([
        "pause", "pause it", "pause that", "hold on", "wait",
        "wait a second", "wait a sec", "one second", "one sec", "hang on",
        "একটু থামো", "একটু দাঁড়াও", "অপেক্ষা করো", "অপেক্ষা করুন",
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let driveResumePhrases: Set<String> = Set([
        "resume", "continue", "keep going", "go ahead", "carry on",
        "ok continue", "okay continue", "ok go ahead", "okay go ahead",
        "চালিয়ে যাও", "চালিয়ে যান", "এগিয়ে যাও",
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let driveUndoPhrases: Set<String> = Set([
        "undo", "undo that", "undo it", "undo last step", "undo the last step",
        "take that back", "go back a step",
        "আগেরটা বাদ দাও", "আনডু করো",
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let bengaliYesWords: Set<String> = Set([
        "হ্যাঁ", "হ্যা", "জি", "জ্বী", "ঠিক আছে", "করো", "করুন",
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let bengaliNoWords: Set<String> = Set([
        "না", "নাহ", "থামো", "বাদ দাও", "দরকার নেই",
    ].map(\.precomposedStringWithCanonicalMapping))

    /// Decides whether sustained speech onset during TTS playback or active streaming
    /// should immediately flush TTS audio (true full-duplex barge-in).
    public static func shouldTriggerBargeInOnSpeechOnset(
        fullDuplexEnabled: Bool,
        isAssistantBusy: Bool,
        rmsLevel: Float,
        sustainedSpeechSeconds: TimeInterval,
        voiceProcessingAECActive: Bool
    ) -> Bool {
        guard fullDuplexEnabled, isAssistantBusy else { return false }
        guard rmsLevel.isFinite, sustainedSpeechSeconds.isFinite else { return false }
        guard sustainedSpeechSeconds >= minOnsetDurationSeconds else { return false }
        let threshold = voiceProcessingAECActive ? aecOnsetRMSThreshold : fallbackOnsetRMSThreshold
        return rmsLevel >= threshold
    }

    /// Second-line defense behind hardware AEC: returns `true` when `transcript` was captured
    /// while the assistant was speaking and overwhelmingly overlaps with the assistant's own
    /// recent spoken text (unless it is an explicit stop/pause/consent command).
    public static func isLikelyAssistantEcho(
        transcript: String,
        recentAssistantUtterance: String?
    ) -> Bool {
        guard let recent = recentAssistantUtterance?.trimmingCharacters(in: .whitespacesAndNewlines),
              !recent.isEmpty else {
            return false
        }
        let cleaned = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
        let normalizedTranscript = normalize(cleaned)
        guard !normalizedTranscript.isEmpty else { return true }

        // Never drop explicit user control words as echo.
        if driveStopPhrases.contains(normalizedTranscript)
            || drivePausePhrases.contains(normalizedTranscript)
            || driveUndoPhrases.contains(normalizedTranscript)
            || parseBilingualConsent(cleaned) != nil {
            return false
        }

        let transcriptTokens = tokenize(normalizedTranscript)
        guard !transcriptTokens.isEmpty else { return true }
        let assistantTokenSet = Set(tokenize(normalize(recent)))
        guard !assistantTokenSet.isEmpty else { return false }

        let matchedCount = transcriptTokens.reduce(into: 0) { count, token in
            if assistantTokenSet.contains(token) {
                count += 1
            }
        }
        let ratio = Double(matchedCount) / Double(transcriptTokens.count)
        return ratio >= echoOverlapThreshold
    }

    /// Classifies a finalized spoken segment arriving during full-duplex Live Companion mode
    /// (whether idle, mid-TTS, mid-LLM response, or mid-Drive execution).
    public static func classifyInterruption(
        transcript: String,
        isDriving: Bool,
        isDrivePaused: Bool,
        isAwaitingConsent: Bool,
        recentAssistantUtterance: String?,
        capturedDuringAssistantSpeech: Bool
    ) -> FullDuplexAction {
        let stripped = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !stripped.isEmpty else { return .ignore }

        if isDriving && isAwaitingConsent, let consent = parseBilingualConsent(stripped) {
            return .deliverConsent(consent)
        }

        guard LiveCompanionPolicy.shouldProcessUtterance(stripped, previousUserUtterance: nil) else {
            return .ignore
        }

        if capturedDuringAssistantSpeech,
           isLikelyAssistantEcho(transcript: stripped, recentAssistantUtterance: recentAssistantUtterance) {
            return .ignore
        }

        let normalized = normalize(stripped)
        if isDriving {
            if driveStopPhrases.contains(normalized) {
                return .stopDrive
            }
            if driveUndoPhrases.contains(normalized) {
                return .undoLastStep
            }
            if isDrivePaused && driveResumePhrases.contains(normalized) {
                return .resumeDrive
            }
            if drivePausePhrases.contains(normalized) {
                return .pauseDrive
            }
            return .steerDrive(stripped)
        }

        return .bargeInNewTurn(stripped)
    }

    private static func parseBilingualConsent(_ text: String) -> ConsentAnswer? {
        if let parsed = ConsentAnswer.parse(text) {
            return parsed
        }
        let normalized = normalize(text)
        if bengaliYesWords.contains(normalized) { return .yes }
        if bengaliNoWords.contains(normalized) { return .no }
        return nil
    }

    private static func normalize(_ text: String) -> String {
        let precomposed = text.precomposedStringWithCanonicalMapping.lowercased()
        let cleaned = precomposed.unicodeScalars.map { scalar -> Character in
            let v = scalar.value
            if (v >= 0x0980 && v <= 0x09FF) || CharacterSet.alphanumerics.contains(scalar) || scalar == "'" {
                return Character(scalar)
            }
            return " "
        }
        return String(cleaned)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private static func tokenize(_ normalized: String) -> [String] {
        normalized
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
            .filter { !$0.isEmpty }
    }
}
