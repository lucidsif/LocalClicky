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

/// Bridges raw byte-level BPE tokens in Whisper `tokens.txt` tables across
/// `sherpa-onnx`'s UTF-8 sanitization and provides pure helpers for Bengali/Auto
/// Whisper retry and audio-padding decisions.
public enum WhisperTokenUTF8Bridge {
    private static let puaByteBase: UInt32 = 0xE100
    private static let puaByteMax: UInt32 = 0xE1FF

    /// Rewrites any invalid-UTF-8 base64 token entries in a Whisper `tokens.txt`
    /// table into valid UTF-8 Private Use Area scalars (`U+E100 + byte`) so
    /// `sherpa-onnx` does not strip raw byte-level BPE pieces (e.g. multi-byte
    /// Bengali UTF-8 fragments). Valid UTF-8 tokens, blank lines, malformed
    /// lines, and `"="` token lines are preserved verbatim.
    public static func escapeInvalidUTF8TokensTable(_ rawTokensText: String) -> String {
        guard !rawTokensText.isEmpty else { return rawTokensText }
        let lines = rawTokensText.split(separator: "\n", omittingEmptySubsequences: false)
        var outputLines: [String] = []
        outputLines.reserveCapacity(lines.count)

        for rawLine in lines {
            let lineStr = String(rawLine)
            let hasCR = lineStr.hasSuffix("\r")
            let trimmedLine = hasCR ? String(lineStr.dropLast()) : lineStr

            if trimmedLine.trimmingCharacters(in: .whitespaces).isEmpty {
                outputLines.append(lineStr)
                continue
            }

            let parts = trimmedLine.split(separator: " ", omittingEmptySubsequences: true)
            guard parts.count == 2,
                  Int(parts[1]) != nil else {
                outputLines.append(lineStr)
                continue
            }

            let tokenB64 = String(parts[0])
            let idPart = parts[1]

            if tokenB64 == "=" {
                outputLines.append(lineStr)
                continue
            }

            guard let rawData = Data(base64Encoded: tokenB64) else {
                outputLines.append(lineStr)
                continue
            }

            if String(data: rawData, encoding: .utf8) != nil {
                outputLines.append(lineStr)
                continue
            }

            var escaped = String()
            escaped.unicodeScalars.reserveCapacity(rawData.count)
            for byte in rawData {
                escaped.unicodeScalars.append(UnicodeScalar(puaByteBase + UInt32(byte))!)
            }
            let escapedB64 = Data(escaped.utf8).base64EncodedString()
            outputLines.append("\(escapedB64) \(idPart)" + (hasCR ? "\r" : ""))
        }

        return outputLines.joined(separator: "\n")
    }

    /// Reassembles any PUA-escaped raw bytes (`U+E100...U+E1FF`) produced by
    /// `escapeInvalidUTF8TokensTable` back into valid UTF-8 text.
    public static func decodeEscapedBytes(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: { $0.value >= puaByteBase && $0.value <= puaByteMax }) else {
            return text
        }

        var output = String()
        output.reserveCapacity(text.count)
        var pendingBytes: [UInt8] = []

        for scalar in text.unicodeScalars {
            let value = scalar.value
            if value >= puaByteBase && value <= puaByteMax {
                pendingBytes.append(UInt8(value - puaByteBase))
            } else {
                if !pendingBytes.isEmpty {
                    output.append(String(decoding: pendingBytes, as: UTF8.self))
                    pendingBytes.removeAll(keepingCapacity: true)
                }
                output.unicodeScalars.append(scalar)
            }
        }
        if !pendingBytes.isEmpty {
            output.append(String(decoding: pendingBytes, as: UTF8.self))
        }
        return output
    }

    /// Returns `true` when an Auto-mode Whisper pass should be retried with an
    /// explicit `"bn"` language hint (Devanagari script bleed, non-EN/BN 3rd-language
    /// misdetection, or empty `"bn"` decode).
    public static func shouldRetryAutoWhisperAsBengali(
        detectedLanguage: String,
        transcript: String
    ) -> Bool {
        let lang = detectedLanguage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmed = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
        if SpokenLanguageDetector.containsDevanagariScript(trimmed) {
            return true
        }
        if !lang.isEmpty && lang != "en" && lang != "bn" {
            return true
        }
        if lang == "bn" && trimmed.isEmpty {
            return true
        }
        return false
    }

    /// Computes a padded PCM sample count so `sherpa-onnx` Whisper's ~6 tok/s
    /// duration cap does not truncate high-token-density Bengali utterances.
    public static func paddedSampleCountForWhisper(
        sampleCount: Int,
        sampleRate: Int,
        languageHint: String
    ) -> Int {
        if sampleCount <= 0 || sampleRate <= 0 {
            return max(0, sampleCount)
        }
        let hint = languageHint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if hint == "en" {
            return sampleCount
        }
        let minSamples = sampleRate * 12
        let maxSamples = sampleRate * 28
        if sampleCount >= maxSamples {
            return sampleCount
        }
        let scaled = sampleCount * 4
        return max(sampleCount, min(maxSamples, max(minSamples, scaled)))
    }
}

/// Pure helpers for detecting Bengali script, explicit language switches,
/// sticky conversation language, and response-language system instructions.
public enum SpokenLanguageDetector {
    private static let bengaliStrongPhrases: [String] = [
        "to bengali", "into bengali", "to bangla", "into bangla",
        "speak bengali", "speak bangla", "speak in bengali", "speak in bangla",
        "speak to me in bengali", "speak to me in bangla",
        "respond in bengali", "respond in bangla",
        "respond to me in bengali", "respond to me in bangla",
        "reply in bengali", "reply in bangla",
        "reply to me in bengali", "reply to me in bangla",
        "answer in bengali", "answer in bangla",
        "answer me in bengali", "answer me in bangla",
        "answer to me in bengali", "answer to me in bangla",
        "talk in bengali", "talk in bangla",
        "talk to me in bengali", "talk to me in bangla",
        "talk with me in bengali", "talk with me in bangla",
        "chat in bengali", "chat in bangla",
        "chat with me in bengali", "chat with me in bangla",
        "converse in bengali", "converse in bangla",
        "say it in bengali", "say that in bengali",
        "say it in bangla", "say that in bangla",
        "switch to bengali", "switch to bangla",
        "use bengali", "use bangla",
        "bengali please", "bangla please",
        "in bengali from now on", "in bangla from now on",
        "respond to me in bangladeshi", "respond in bangladeshi", "speak bangladeshi",
        "bangla te bolo", "banglay bolo", "bangla te kotha bolo", "banglay kotha bolo",
        "respond in bangalore", "respond to me in bangalore",
        "reply in bangalore", "reply to me in bangalore",
        "speak in bangalore", "speak bangalore", "speak to me in bangalore",
        "talk to me in bangalore", "talk in bangalore",
        "answer in bangalore", "answer me in bangalore",
        "switch to bangalore",
        "বাংলা বলো", "বাংলা বল", "বাংলা বলুন",
        "বাংলায় বলো", "বাংলায় বল", "বাংলায় বলুন",
        "বাংলাতে বলো", "বাংলাতে বল", "বাংলাতে বলুন",
        "বাংলায় উত্তর", "বাংলায় উত্তর দাও", "বাংলায় উত্তর দিন",
        "বাংলাতে উত্তর", "বাংলাতে উত্তর দাও", "বাংলাতে উত্তর দিন",
        "বাংলায় কথা", "বাংলায় কথা বল", "বাংলায় কথা বলো", "বাংলায় কথা বলুন",
        "বাংলাতে কথা", "বাংলাতে কথা বল", "বাংলাতে কথা বলো", "বাংলাতে কথা বলুন",
        "বাংলায় জবাব", "বাংলাতে জবাব"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let bengaliWeakPhrases: [String] = [
        "in bengali", "in bangla", "বাংলায়", "বাংলাতে"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let englishStrongPhrases: [String] = [
        "to english", "back to english", "switch to english",
        "speak english", "speak in english", "speak to me in english",
        "respond in english", "respond to me in english",
        "reply in english", "reply to me in english",
        "answer in english", "answer me in english", "answer to me in english",
        "talk in english", "talk to me in english", "talk with me in english",
        "chat in english", "chat with me in english", "converse in english",
        "use english", "english please", "in english from now on",
        "ইংরেজিতে বলো", "ইংরেজিতে বল", "ইংরেজিতে বলুন",
        "ইংরেজিতে উত্তর", "ইংরেজিতে উত্তর দাও", "ইংরেজিতে উত্তর দিন",
        "ইংরেজিতে কথা বলো", "ইংরেজিতে কথা বলুন"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let englishWeakPhrases: [String] = [
        "in english", "ইংরেজিতে"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let romanizedBengaliPhrases: [String] = [
        "kemon acho", "kemon aso", "kamun aso", "kamun acho", "kemon achen", "kemon achhen",
        "tumi kemon", "apni kemon",
        "bhalo achi", "valo achi", "bhalo acho", "valo acho", "bhalo achen", "valo achen",
        "ki khobor", "ki obostha",
        "amar naam", "tomar naam", "apnar naam",
        "bangla te", "banglay",
        "dhonnobad", "kotha bolo", "uttor dao", "shuno"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let oneOffTranslationMarkers: [String] = [
        "translate", "translation", "translated",
        "how do you say", "how to say", "how would you say",
        "what is the word", "what's the word", "whats the word",
        "what does", "meaning of", "mean in",
        "অনুবাদ", "মানে কী", "মানে কি", "অর্থ কী", "অর্থ কি"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let bengaliModeSwitchPhrases: [String] = [
        "speak bengali", "speak bangla", "speak in bengali", "speak in bangla",
        "speak to me in bengali", "speak to me in bangla",
        "respond in bengali", "respond in bangla",
        "respond to me in bengali", "respond to me in bangla",
        "reply in bengali", "reply in bangla",
        "reply to me in bengali", "reply to me in bangla",
        "answer in bengali", "answer in bangla",
        "answer me in bengali", "answer me in bangla",
        "answer to me in bengali", "answer to me in bangla",
        "talk in bengali", "talk in bangla",
        "talk to me in bengali", "talk to me in bangla",
        "talk with me in bengali", "talk with me in bangla",
        "chat in bengali", "chat in bangla",
        "chat with me in bengali", "chat with me in bangla",
        "converse in bengali", "converse in bangla",
        "switch to bengali", "switch to bangla",
        "switch back to bengali", "switch back to bangla",
        "back to bengali", "back to bangla",
        "use bengali", "use bangla",
        "in bengali please", "in bangla please",
        "bengali please", "bangla please",
        "in bengali from now on", "in bangla from now on",
        "bengali from now on", "bangla from now on",
        "respond to me in bangladeshi", "respond in bangladeshi", "speak bangladeshi",
        "bangla te bolo", "banglay bolo", "bangla te kotha bolo", "banglay kotha bolo",
        "respond in bangalore", "respond to me in bangalore",
        "reply in bangalore", "reply to me in bangalore",
        "speak in bangalore", "speak bangalore", "speak to me in bangalore",
        "talk to me in bangalore", "talk in bangalore",
        "answer in bangalore", "answer me in bangalore",
        "switch to bangalore",
        "বাংলা বলো", "বাংলা বল", "বাংলা বলুন",
        "বাংলায় বলো", "বাংলায় বল", "বাংলায় বলুন",
        "বাংলাতে বলো", "বাংলাতে বল", "বাংলাতে বলুন",
        "বাংলায় উত্তর", "বাংলায় উত্তর দাও", "বাংলায় উত্তর দিন",
        "বাংলাতে উত্তর", "বাংলাতে উত্তর দাও", "বাংলাতে উত্তর দিন",
        "বাংলায় কথা", "বাংলায় কথা বল", "বাংলায় কথা বলো", "বাংলায় কথা বলুন",
        "বাংলাতে কথা", "বাংলাতে কথা বল", "বাংলাতে কথা বলো", "বাংলাতে কথা বলুন",
        "বাংলায় জবাব", "বাংলাতে জবাব"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let englishModeSwitchPhrases: [String] = [
        "back to english", "switch to english", "switch back to english",
        "speak english", "speak in english", "speak to me in english",
        "respond in english", "respond to me in english",
        "reply in english", "reply to me in english",
        "answer in english", "answer me in english", "answer to me in english",
        "talk in english", "talk to me in english", "talk with me in english",
        "chat in english", "chat with me in english", "converse in english",
        "use english", "in english please", "english please",
        "in english from now on", "english from now on",
        "ইংরেজিতে বলো", "ইংরেজিতে বল", "ইংরেজিতে বলুন",
        "ইংরেজিতে উত্তর", "ইংরেজিতে উত্তর দাও", "ইংরেজিতে উত্তর দিন",
        "ইংরেজিতে কথা", "ইংরেজিতে কথা বল", "ইংরেজিতে কথা বলো", "ইংরেজিতে কথা বলুন"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let contrastClausePhrases: [String] = [
        "speaking in bengali", "speaking bengali", "speaking in bangla", "speaking bangla",
        "speaking in english", "speaking english",
        "talking in bengali", "talking in bangla", "talking in english",
        "responding in bengali", "responding in bangla", "responding in english",
        "replying in bengali", "replying in bangla", "replying in english"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let negationLeadWords: Set<String> = [
        "don't", "dont", "not", "stop", "never", "no"
    ]

    private static let standaloneSwitchFillerTokens: Set<String> = [
        // English polite / conversational framing
        "hey", "hi", "hello", "ok", "okay", "alright", "clicky", "localclicky",
        "please", "plz", "thanks", "thank", "you", "just", "only", "always",
        "can", "could", "would", "will", "i", "i'd", "want", "need", "like", "prefer",
        "let", "lets", "let's", "to", "for", "me", "us", "with",
        "from", "now", "on", "go", "back", "language", "mode", "again", "instead", "rather", "then", "right",
        "don't", "dont", "not", "no", "stop", "never",
        // Bengali polite / conversational framing
        "তুমি", "আপনি", "আমাকে", "আমার", "সাথে", "সঙ্গে",
        "দয়া", "করে", "প্লিজ", "এখন", "থেকে", "শুধু", "সবসময়", "সব", "সময়",
        "হ্যালো", "হাই", "ওকে", "ঠিক", "আছে", "আবার", "ফিরে", "যাও", "যান", "ক্লিকি", "নয়", "না"
    ].reduce(into: Set<String>()) { result, token in
        result.insert(token.precomposedStringWithCanonicalMapping)
    }

    /// Returns `true` if `text` contains any Unicode scalar in the Bengali block (`U+0980...U+09FF`).
    public static func containsBengaliScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            scalar.value >= 0x0980 && scalar.value <= 0x09FF
        }
    }

    /// Returns `true` if `text` contains any Unicode scalar in the Devanagari block
    /// (`U+0900...U+097F`), excluding dari (`U+0964`) and double dari (`U+0965`) which
    /// are shared with Bengali punctuation.
    public static func containsDevanagariScript(_ text: String) -> Bool {
        text.unicodeScalars.contains { scalar in
            let v = scalar.value
            return v >= 0x0900 && v <= 0x097F && v != 0x0964 && v != 0x0965
        }
    }

    /// Detects unambiguous Romanized Bengali ("Banglish") phrases via whole-phrase boundary matching.
    public static func containsRomanizedBengali(_ text: String) -> Bool {
        let normalized = normalizeTranscript(text)
        guard !normalized.isEmpty else { return false }
        return romanizedBengaliPhrases.contains { phrase in
            lastWholePhraseEndOffset(of: phrase, in: normalized) != nil
        }
    }

    /// Detects the speech synthesis language for a given piece of text.
    /// Requires at least 25% Bengali letters (or zero Latin letters) when Bengali
    /// characters appear so a single stray Bengali glyph in an English reply never
    /// routes an English sentence into Bengali VITS.
    public static func detectSpeechLanguage(of text: String) -> SpokenLanguage {
        var bengaliLetters = 0
        var latinLetters = 0
        for scalar in text.unicodeScalars {
            let v = scalar.value
            if v >= 0x0980 && v <= 0x09FF && CharacterSet.letters.contains(scalar) {
                bengaliLetters += 1
            } else if (v >= 0x41 && v <= 0x5A) || (v >= 0x61 && v <= 0x7A) {
                latinLetters += 1
            }
        }
        if bengaliLetters > 0 && (latinLetters == 0 || bengaliLetters * 4 >= (bengaliLetters + latinLetters)) {
            return .bengali
        }
        return .english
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

    /// Returns `.bengali` or `.english` when `transcript` contains an explicit
    /// conversation-language switch directive (and not a one-off translation or
    /// word-lookup query).
    public static func explicitConversationModeSwitch(in transcript: String) -> SpokenLanguage? {
        guard let requested = requestedResponseLanguage(in: transcript) else {
            return nil
        }
        let normalized = normalizeTranscript(transcript)
        guard !normalized.isEmpty else { return nil }

        if oneOffTranslationMarkers.contains(where: { lastWholePhraseEndOffset(of: $0, in: normalized) != nil }) {
            return nil
        }

        let targetPhrases = requested == .bengali ? bengaliModeSwitchPhrases : englishModeSwitchPhrases
        let targetRanges = wholePhraseRanges(ofAny: targetPhrases, in: normalized)
        guard !targetRanges.isEmpty else { return nil }

        // Require at least one non-negated target switch directive (e.g. avoid switching
        // to English on "don't respond in English").
        let hasPositiveDirective = targetRanges.contains { range in
            !isPrecededByNegation(range: range, in: normalized)
        }
        return hasPositiveDirective ? requested : nil
    }

    /// Returns the target language ONLY when `transcript` is a standalone conversation
    /// language switch command with no separate substantive question or command attached.
    /// Conservative: returns `nil` whenever extra content is present so the LLM answers
    /// the user's question in the newly switched language.
    public static func isStandaloneLanguageSwitchCommand(_ transcript: String) -> SpokenLanguage? {
        guard let target = explicitConversationModeSwitch(in: transcript) else {
            return nil
        }
        let normalized = normalizeTranscript(transcript)
        guard !normalized.isEmpty else { return nil }

        let allStrippable = bengaliModeSwitchPhrases + englishModeSwitchPhrases + contrastClausePhrases
        let matchedRanges = wholePhraseRanges(ofAny: allStrippable, in: normalized)
        guard !matchedRanges.isEmpty else { return nil }

        let remainder = removingRanges(matchedRanges, from: normalized)
        let tokens = tokenizeForStandaloneCheck(remainder)
        guard tokens.count <= 10 else { return nil }
        guard tokens.allSatisfy({ standaloneSwitchFillerTokens.contains($0) }) else {
            return nil
        }
        return target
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
        if mode != .english && containsRomanizedBengali(transcript) {
            return .bengali
        }
        if mode == .bengali {
            return .bengali
        }
        if mode == .english {
            return .english
        }
        for exchange in conversationHistory.suffix(3).reversed() {
            let priorRequested = requestedResponseLanguage(in: exchange.userTranscript)
            if priorRequested == .english {
                return .english
            }
            if priorRequested == .bengali
                || containsBengaliScript(exchange.assistantResponse)
                || containsBengaliScript(exchange.userTranscript) {
                return .bengali
            }
        }
        return .english
    }

    /// Optional system-prompt instruction for non-English response languages.
    public static func responseLanguageInstruction(for language: SpokenLanguage) -> String? {
        switch language {
        case .english:
            return nil
        case .bengali:
            return "CRITICAL LANGUAGE RULE: You MUST reply ONLY in natural, clear spoken Bengali (বাংলা) using Bengali Unicode script. NEVER reply in English and NEVER use Romanized Banglish (Latin letters for Bengali words), even if earlier conversation turns or prompt examples are in English. Keep sentences short and conversational for speech, end sentences with Bengali dari (।), and avoid markdown or bullet symbols (keep only unavoidable product/technical names if no Bengali word exists)."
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

    /// Optional user-turn reminder reinforcing the response language at the end of
    /// the current user message.
    public static func userTurnLanguageReminder(for language: SpokenLanguage) -> String? {
        switch language {
        case .english:
            return nil
        case .bengali:
            return "[Respond ONLY in spoken Bengali Unicode script (বাংলা) — never English or Romanized Banglish.]"
        }
    }

    /// Idempotently appends `userTurnLanguageReminder(for:)` to `userText` when needed,
    /// returning `userText` unchanged for `.english` or when already present.
    public static func appendingUserTurnLanguageReminder(
        to userText: String,
        for language: SpokenLanguage
    ) -> String {
        guard let reminder = userTurnLanguageReminder(for: language),
              !userText.contains(reminder) else {
            return userText
        }
        return userText + "\n\n" + reminder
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

    private static func wholePhraseRanges(
        ofAny phrases: [String],
        in normalized: String
    ) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        for phrase in phrases where !phrase.isEmpty {
            var searchStart = normalized.startIndex
            while searchStart < normalized.endIndex,
                  let range = normalized.range(of: phrase, range: searchStart..<normalized.endIndex) {
                if hasWordBoundaries(range: range, in: normalized) {
                    ranges.append(range)
                }
                searchStart = range.upperBound
            }
        }
        return ranges
    }

    private static func isPrecededByNegation(
        range: Range<String.Index>,
        in normalized: String
    ) -> Bool {
        let prefix = normalized[..<range.lowerBound].trimmingCharacters(in: .whitespaces)
        guard let lastChar = prefix.last else { return false }
        if ",.;:!?।॥".contains(lastChar) {
            return false
        }
        let lastWord = prefix.split(separator: " ").last.map(String.init) ?? ""
        return negationLeadWords.contains(lastWord)
    }

    private static func removingRanges(
        _ ranges: [Range<String.Index>],
        from text: String
    ) -> String {
        guard !ranges.isEmpty else { return text }
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for r in sorted {
            if let last = merged.last, r.lowerBound <= last.upperBound {
                merged[merged.count - 1] = last.lowerBound..<max(last.upperBound, r.upperBound)
            } else {
                merged.append(r)
            }
        }
        var output = String()
        output.reserveCapacity(text.count)
        var cursor = text.startIndex
        for r in merged {
            if cursor < r.lowerBound {
                output.append(contentsOf: text[cursor..<r.lowerBound])
            }
            output.append(" ")
            cursor = r.upperBound
        }
        if cursor < text.endIndex {
            output.append(contentsOf: text[cursor..<text.endIndex])
        }
        return output
    }

    private static func tokenizeForStandaloneCheck(_ text: String) -> [String] {
        var cleaned = String()
        cleaned.reserveCapacity(text.count)
        for scalar in text.unicodeScalars {
            if isWordScalar(scalar) || scalar == "'" {
                cleaned.unicodeScalars.append(scalar)
            } else {
                cleaned.append(" ")
            }
        }
        return cleaned
            .split(separator: " ")
            .map { token in
                String(token).trimmingCharacters(in: CharacterSet(charactersIn: "'"))
            }
            .filter { !$0.isEmpty }
    }
}
