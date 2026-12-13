//
//  SpokenLanguage.swift
//  LocalBrainKit
//
//  Pure language detection, user preference modes, and response-language
//  prompt instructions for bilingual English + Bengali (বাংলা) support.
//

import Foundation

/// Concrete spoken/written response language for a turn.
public enum SpokenLanguage: String, Codable, Equatable, Sendable {
    case english
    case bengali
}

/// User-selectable language mode in settings / panel.
public enum SpokenLanguageMode: String, CaseIterable, Codable, Equatable, Sendable {
    case auto
    case english
    case bengali

    public var displayName: String {
        switch self {
        case .auto: return "Auto (EN + বাংলা)"
        case .english: return "English"
        case .bengali: return "বাংলা (Bengali)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .english: return "EN"
        case .bengali: return "বাংলা"
        }
    }

    public var whisperLanguageHint: String {
        switch self {
        case .auto: return ""
        case .english: return "en"
        case .bengali: return "bn"
        }
    }
}

/// User-selectable speech-to-text (STT) engine preference.
/// Lets users pin CPU-only on-device models when Mac Studio GPU is loaded,
/// or prefer the shared loopback Speech Server (`127.0.0.1:8301`).
public enum VoiceSTTPreference: String, CaseIterable, Codable, Equatable, Sendable {
    case auto
    case speechServer
    case onDeviceCPU
    case appleBuiltIn

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Best Available)"
        case .speechServer: return "Studio Speech Server (8301)"
        case .onDeviceCPU: return "On-Device Whisper (CPU)"
        case .appleBuiltIn: return "Apple Speech (en-US)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .speechServer: return "Speech Server"
        case .onDeviceCPU: return "Whisper CPU"
        case .appleBuiltIn: return "Apple"
        }
    }

    public var allowsStudioSpeechServer: Bool {
        self == .auto || self == .speechServer
    }

    /// Resolves `.auto` strictly to `.onDeviceCPU` when `activeBackend == .piMaple`
    /// so Maple mode never defaults to Studio resources, while preserving explicit overrides.
    public func effectivePreference(activeBackend: InferenceBackend) -> VoiceSTTPreference {
        if self == .auto && activeBackend == .piMaple { return .onDeviceCPU }
        return self
    }

    public func effectiveAllowsStudioSpeechServer(activeBackend: InferenceBackend) -> Bool {
        effectivePreference(activeBackend: activeBackend).allowsStudioSpeechServer
    }
}

/// User-selectable text-to-speech (TTS) engine preference.
/// Lets users pin CPU-only on-device neural voices (`sherpa-onnx` Kokoro/Piper/VITS)
/// or Apple Voice with zero Mac Studio GPU load, or prefer loopback `svara-tts`.
public enum VoiceTTSPreference: String, CaseIterable, Codable, Equatable, Sendable {
    case auto
    case speechServer
    case onDeviceCPU
    case appleBuiltIn

    public var displayName: String {
        switch self {
        case .auto: return "Auto (Best Available)"
        case .speechServer: return "Studio Speech Server (svara-tts)"
        case .onDeviceCPU: return "On-Device Neural (CPU)"
        case .appleBuiltIn: return "Apple Voice (macOS)"
        }
    }

    public var shortLabel: String {
        switch self {
        case .auto: return "Auto"
        case .speechServer: return "Speech Server"
        case .onDeviceCPU: return "Neural CPU"
        case .appleBuiltIn: return "Apple"
        }
    }

    public var allowsStudioSpeechServer: Bool {
        self == .auto || self == .speechServer
    }

    /// Resolves `.auto` strictly to `.onDeviceCPU` when `activeBackend == .piMaple`
    /// so Maple mode never defaults to Studio resources, while preserving explicit overrides.
    public func effectivePreference(activeBackend: InferenceBackend) -> VoiceTTSPreference {
        if self == .auto && activeBackend == .piMaple { return .onDeviceCPU }
        return self
    }

    public func effectiveAllowsStudioSpeechServer(activeBackend: InferenceBackend) -> Bool {
        effectivePreference(activeBackend: activeBackend).allowsStudioSpeechServer
    }
}

/// Pure helpers for detecting Bengali script, explicit language switches,
/// sticky conversation language, and response-language system instructions.
public enum SpokenLanguageDetector {
    private static let bengaliStrongPhrases: [String] = [
        "to bengali", "into bengali", "to bangla", "into bangla",
        "speak bengali", "speak bangla", "speak in bengali", "speak in bangla",
        "respond in bengali", "respond in bangla",
        "reply in bengali", "reply in bangla",
        "answer in bengali", "answer in bangla",
        "talk in bengali", "talk in bangla",
        "talk to me in bengali", "talk to me in bangla",
        "say it in bengali", "say that in bengali",
        "say it in bangla", "say that in bangla",
        "switch to bengali", "switch to bangla",
        "use bengali", "use bangla",
        "বাংলা বলো", "বাংলা বল", "বাংলায় বলো", "বাংলায় বল",
        "বাংলায় উত্তর", "বাংলায় কথা"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let bengaliWeakPhrases: [String] = [
        "in bengali", "in bangla", "বাংলায়", "বাংলাতে"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let englishStrongPhrases: [String] = [
        "to english", "back to english", "switch to english",
        "speak english", "speak in english",
        "respond in english", "reply in english",
        "answer in english", "talk in english",
        "ইংরেজিতে বলো", "ইংরেজিতে বল", "ইংরেজিতে উত্তর"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let englishWeakPhrases: [String] = [
        "in english", "ইংরেজিতে"
    ].map(\.precomposedStringWithCanonicalMapping)

    /// Returns `true` if `text` contains any Unicode scalar in the Bengali block (`U+0980...U+09FF`).
    public static func containsBengaliScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value >= 0x0980 && scalar.value <= 0x09FF
        }
    }

    /// Detects the speech synthesis language for a given piece of text.
    public static func detectSpeechLanguage(of text: String) -> SpokenLanguage {
        containsBengaliScript(text) ? .bengali : .english
    }

    /// Detects an explicit user request to respond in Bengali or English.
    public static func requestedResponseLanguage(in transcript: String) -> SpokenLanguage? {
        let normalized = normalizeTranscript(transcript)
        guard !normalized.isEmpty else { return nil }

        let bengaliMatch = bestPhraseMatch(
            strong: bengaliStrongPhrases,
            weak: bengaliWeakPhrases,
            in: normalized
        )
        let englishMatch = bestPhraseMatch(
            strong: englishStrongPhrases,
            weak: englishWeakPhrases,
            in: normalized
        )

        switch (bengaliMatch, englishMatch) {
        case (.some, .none):
            return .bengali
        case (.none, .some):
            return .english
        case (.none, .none):
            return nil
        case let (.some(bn), .some(en)):
            if bn.isStrong != en.isStrong {
                return bn.isStrong ? .bengali : .english
            }
            return bn.endOffset >= en.endOffset ? .bengali : .english
        }
    }

    /// Resolves the effective response language for a turn given user mode,
    /// current transcript, and prior conversation history.
    public static func effectiveResponseLanguage(
        mode: SpokenLanguageMode,
        transcript: String,
        conversationHistory: [TurnHistoryExchange] = []
    ) -> SpokenLanguage {
        if let explicit = requestedResponseLanguage(in: transcript) {
            return explicit
        }
        if containsBengaliScript(transcript) {
            return .bengali
        }
        if mode == .bengali {
            return .bengali
        }
        if mode == .english {
            return .english
        }
        if let last = conversationHistory.last,
           requestedResponseLanguage(in: last.userTranscript) == .bengali
            || containsBengaliScript(last.assistantResponse) {
            return .bengali
        }
        return .english
    }

    /// Optional system-prompt instruction for non-English response languages.
    public static func responseLanguageInstruction(for language: SpokenLanguage) -> String? {
        switch language {
        case .english:
            return nil
        case .bengali:
            return "Respond in natural, clear spoken Bengali (বাংলা) using Bengali script. Keep sentences short and conversational for speech, end sentences with Bengali dari (।), and avoid markdown, bullet symbols, or Latin transliteration except for unavoidable technical names or brands."
        }
    }

    /// Appends the non-English response-language instruction to `systemPrompt` when needed,
    /// returning `systemPrompt` unchanged for `.english` or when the instruction is already present.
    public static func appendingResponseLanguageInstruction(
        to systemPrompt: String,
        for language: SpokenLanguage
    ) -> String {
        guard let instruction = responseLanguageInstruction(for: language),
              !systemPrompt.contains(instruction) else {
            return systemPrompt
        }
        return systemPrompt + "\n\n" + instruction
    }

    private static let whisperControlTokenRegex = try! NSRegularExpression(
        pattern: #"<\|[^|]*\|>"#,
        options: []
    )

    private static let whisperBracketArtifactRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\[\s*(?:blank[\s_]+audio|silence|no[\s_]+speech|music|applause|laughter|cough|sigh|crosstalk|inaudible|sound|noise|typing|clicking)\s*\]|\(\s*(?:blank[\s_]+audio|silence|no[\s_]+speech|music|applause|laughter|cough|sigh|crosstalk|inaudible|sound|noise|typing|clicking)\s*\))"#,
        options: []
    )

    /// Strips Whisper control tokens (`<|...|>`) and bracketed/parenthesized silence or
    /// non-speech artifacts, then collapses whitespace and trims.
    public static func stripWhisperArtifacts(_ text: String) -> String {
        var cleaned = whisperControlTokenRegex.stringByReplacingMatches(
            in: text,
            options: [],
            range: NSRange(text.startIndex..., in: text),
            withTemplate: " "
        )
        cleaned = whisperBracketArtifactRegex.stringByReplacingMatches(
            in: cleaned,
            options: [],
            range: NSRange(cleaned.startIndex..., in: cleaned),
            withTemplate: " "
        )
        return cleaned
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Private helpers

    private struct PhraseMatch {
        let isStrong: Bool
        let endOffset: Int
    }

    private static func normalizeTranscript(_ transcript: String) -> String {
        var text = transcript.precomposedStringWithCanonicalMapping.lowercased()
        let quoteReplacements: [(String, String)] = [
            ("\u{2018}", "'"), ("\u{2019}", "'"),
            ("\u{201C}", "\""), ("\u{201D}", "\"")
        ]
        for (source, target) in quoteReplacements {
            text = text.replacingOccurrences(of: source, with: target)
        }

        var collapsed = String()
        collapsed.reserveCapacity(text.count)
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace {
                    collapsed.append(" ")
                    lastWasSpace = true
                }
            } else {
                collapsed.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        if collapsed.last == " " {
            collapsed.removeLast()
        }
        return collapsed
    }

    private static func bestPhraseMatch(
        strong: [String],
        weak: [String],
        in normalized: String
    ) -> PhraseMatch? {
        var bestStrongEnd: Int? = nil
        for phrase in strong {
            if let end = lastWholePhraseEndOffset(of: phrase, in: normalized) {
                bestStrongEnd = max(bestStrongEnd ?? -1, end)
            }
        }
        if let bestStrongEnd {
            return PhraseMatch(isStrong: true, endOffset: bestStrongEnd)
        }

        var bestWeakEnd: Int? = nil
        for phrase in weak {
            if let end = lastWholePhraseEndOffset(of: phrase, in: normalized) {
                bestWeakEnd = max(bestWeakEnd ?? -1, end)
            }
        }
        if let bestWeakEnd {
            return PhraseMatch(isStrong: false, endOffset: bestWeakEnd)
        }

        return nil
    }

    private static func lastWholePhraseEndOffset(of phrase: String, in normalized: String) -> Int? {
        guard !phrase.isEmpty else { return nil }
        var searchStart = normalized.startIndex
        var lastEnd: Int? = nil
        while searchStart < normalized.endIndex,
              let range = normalized.range(of: phrase, range: searchStart..<normalized.endIndex) {
            if hasWordBoundaries(range: range, in: normalized) {
                let offset = normalized.unicodeScalars.distance(
                    from: normalized.unicodeScalars.startIndex,
                    to: range.upperBound
                )
                lastEnd = offset
            }
            searchStart = range.upperBound
        }
        return lastEnd
    }

    private static func hasWordBoundaries(range: Range<String.Index>, in text: String) -> Bool {
        let scalars = text.unicodeScalars
        if range.lowerBound > scalars.startIndex {
            let prev = scalars[scalars.index(before: range.lowerBound)]
            if isWordScalar(prev) { return false }
        }
        if range.upperBound < scalars.endIndex {
            let next = scalars[range.upperBound]
            if isWordScalar(next) { return false }
        }
        return true
    }

    private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if v >= 0x0980 && v <= 0x09FF { return true }
        return CharacterSet.alphanumerics.contains(scalar)
            || CharacterSet.nonBaseCharacters.contains(scalar)
    }
}
