//
//  ConversationalAdvocate.swift
//  LocalBrainKit
//
//  Pure, deterministic 4-stage core for LocalClicky's silent real-time
//  Conversational Advocate:
//    1. Brief & typed evaluation contract
//    2. Deterministic noise gate (backchannel/filler/duplicate filtering)
//    3. Bounded session state, claims ledger, and visual cooldown/pinning
//    4. Prompt builder (0-image, cross-backend parity across Studio Broker,
//       T3 Pi, and T3 Maple) + lenient JSON response parser.
//

import Foundation

// MARK: - Models

/// Pre-filled coaching template for common live conversation settings.
public enum AdvocatePreset: String, CaseIterable, Codable, Equatable, Sendable {
    case medical
    case negotiation
    case technical
    case custom

    public var displayName: String {
        switch self {
        case .medical:
            return "Medical / Practitioner"
        case .negotiation:
            return "Negotiation / Sales"
        case .technical:
            return "Technical / Review"
        case .custom:
            return "Custom"
        }
    }

    public var exampleGoal: String {
        switch self {
        case .medical:
            return "Help me get safe, evidence-based care. Flag unusual or unsupported recommendations, especially without diagnosis or context, and suggest clear clarifying questions."
        case .negotiation:
            return "Spot pressure tactics, hidden costs, vague promises, or contradictions against earlier numbers, and suggest sharp clarifying questions."
        case .technical:
            return "Catch unstated assumptions, architectural trade-offs, security risks, or contradictions, and suggest precise follow-up questions."
        case .custom:
            return ""
        }
    }

    public var counterpartyPlaceholder: String {
        switch self {
        case .medical:
            return "e.g., Ayurvedic practitioner, specialist, clinician"
        case .negotiation:
            return "e.g., Sales rep, contractor, landlord"
        case .technical:
            return "e.g., Vendor engineer, architecture reviewer"
        case .custom:
            return "Who are you speaking with?"
        }
    }
}

/// Operating mode for the silent audio-only Conversational Advocate.
public enum AdvocateMode: String, CaseIterable, Codable, Equatable, Sendable {
    case coach
    case answerCue
    case hybrid

    public var displayName: String {
        switch self {
        case .coach:
            return "Coach"
        case .answerCue:
            return "Answer Cue"
        case .hybrid:
            return "Both"
        }
    }

    public var shortLabel: String {
        switch self {
        case .coach:
            return "Coach"
        case .answerCue:
            return "Answer"
        case .hybrid:
            return "Both"
        }
    }

    public var subtitle: String {
        switch self {
        case .coach:
            return "Flags unusual claims, contradictions & clarifying questions"
        case .answerCue:
            return "Snappy silent talking points for questions asked to you"
        case .hybrid:
            return "Answers incoming questions & flags risky claims"
        }
    }
}

/// User-configured context brief guiding the silent Conversational Advocate.
public struct AdvocateBrief: Equatable, Codable, Sendable {
    public var counterparty: String
    public var goal: String
    public var backgroundNotes: String
    public var calloutLanguage: SpokenLanguageMode
    public var preset: AdvocatePreset
    public var mode: AdvocateMode
    public var speakerMode: SpeakerAttributionMode
    public var captureSystemAudio: Bool

    public init(
        counterparty: String = "",
        goal: String = "",
        backgroundNotes: String = "",
        calloutLanguage: SpokenLanguageMode = .auto,
        preset: AdvocatePreset = .custom,
        mode: AdvocateMode = .coach,
        speakerMode: SpeakerAttributionMode = .autoFirstIsUser,
        captureSystemAudio: Bool = true
    ) {
        self.counterparty = counterparty
        self.goal = goal
        self.backgroundNotes = backgroundNotes
        self.calloutLanguage = calloutLanguage
        self.preset = preset
        self.mode = mode
        self.speakerMode = speakerMode
        self.captureSystemAudio = captureSystemAudio
    }

    enum CodingKeys: String, CodingKey {
        case counterparty
        case goal
        case backgroundNotes
        case calloutLanguage
        case preset
        case mode
        case speakerMode
        case captureSystemAudio
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.counterparty = try container.decodeIfPresent(String.self, forKey: .counterparty) ?? ""
        self.goal = try container.decodeIfPresent(String.self, forKey: .goal) ?? ""
        self.backgroundNotes = try container.decodeIfPresent(String.self, forKey: .backgroundNotes) ?? ""
        self.calloutLanguage = try container.decodeIfPresent(SpokenLanguageMode.self, forKey: .calloutLanguage) ?? .auto
        self.preset = try container.decodeIfPresent(AdvocatePreset.self, forKey: .preset) ?? .custom
        self.mode = try container.decodeIfPresent(AdvocateMode.self, forKey: .mode) ?? .coach
        self.speakerMode = try container.decodeIfPresent(SpeakerAttributionMode.self, forKey: .speakerMode) ?? .autoFirstIsUser
        self.captureSystemAudio = try container.decodeIfPresent(Bool.self, forKey: .captureSystemAudio) ?? true
    }

    public var isConfigured: Bool {
        !counterparty.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || !goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

/// Coaching decision emitted by the advocate model for a turn.
public enum AdvocateAction: String, Codable, Equatable, Sendable {
    case noop
    case support
    case verify
    case caution
    case contradiction
    case answer
}

/// Urgency / risk severity of an advocate evaluation.
public enum AdvocateSeverity: String, Codable, Equatable, Sendable {
    case low
    case medium
    case high
}

/// Visual cue paired with an advocate callout on screen.
public enum AdvocateVisualMark: String, Codable, Equatable, Sendable {
    case none
    case checkmark
    case underline
    case warningBox = "warning_box"
    case questionCallout = "question_callout"
    case answerCard = "answer_card"

    /// Sensible default visual cue when a model omits `visual_mark`.
    public static func defaultMark(for action: AdvocateAction) -> AdvocateVisualMark {
        switch action {
        case .noop:
            return .none
        case .support:
            return .checkmark
        case .verify:
            return .questionCallout
        case .caution, .contradiction:
            return .warningBox
        case .answer:
            return .answerCard
        }
    }
}

/// Tactical conversational move recommended by the silent Answer Cue prompter.
public enum AnswerCueMove: String, CaseIterable, Codable, Equatable, Sendable {
    case answer = "answer"
    case staySilent = "stay_silent"
    case pause = "pause"
    case slowDown = "slow_down"
    case askBack = "ask_back"
    case reframe = "reframe"

    public var badgeLabel: String {
        switch self {
        case .answer:
            return "ANSWER CUE"
        case .staySilent:
            return "STAY SILENT"
        case .pause:
            return "PAUSE · TAKE A BEAT"
        case .slowDown:
            return "SLOW DOWN"
        case .askBack:
            return "ASK BACK"
        case .reframe:
            return "REFRAME / DEFER"
        }
    }

    /// Parses canonical values and natural model aliases (case-insensitive,
    /// spaces/hyphens normalized to `_`).
    public static func parse(_ raw: String) -> AnswerCueMove? {
        let cleaned = raw
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?:;\"'`*")))
            .lowercased()
        guard !cleaned.isEmpty else { return nil }

        let underscored = cleaned
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
            .replacingOccurrences(of: "/", with: "_")
        var token = ""
        token.reserveCapacity(underscored.count)
        var lastWasUnderscore = false
        for char in underscored {
            if char == "_" {
                if !lastWasUnderscore && !token.isEmpty {
                    token.append("_")
                    lastWasUnderscore = true
                }
            } else {
                token.append(char)
                lastWasUnderscore = false
            }
        }
        if token.last == "_" {
            token.removeLast()
        }

        switch token {
        case "answer", "direct", "direct_answer", "answer_cue":
            return .answer
        case "stay_silent", "silent", "silence", "no_response", "dont_respond", "don't_respond", "hold", "hold_silence":
            return .staySilent
        case "pause", "take_a_beat", "wait":
            return .pause
        case "slow_down", "slow", "slow_response", "measured":
            return .slowDown
        case "ask_back", "question_back", "clarify", "flip", "ask":
            return .askBack
        case "reframe", "defer", "pivot", "deflect", "different_response", "reframe_defer":
            return .reframe
        default:
            return nil
        }
    }
}

/// Locked JSON output contract returned by the Conversational Advocate evaluator.
public struct AdvocateEvaluation: Equatable, Codable, Sendable {
    public let action: AdvocateAction
    public let severity: AdvocateSeverity
    public let claimSummary: String
    public let verdictBadge: String
    public let askPrompt: String?
    public let visualMark: AdvocateVisualMark
    public let claimToRecord: String?
    public let answerBullets: [String]
    public let cueMove: AnswerCueMove?
    public let reasoning: String?

    public init(
        action: AdvocateAction,
        severity: AdvocateSeverity,
        claimSummary: String,
        verdictBadge: String,
        askPrompt: String? = nil,
        visualMark: AdvocateVisualMark? = nil,
        claimToRecord: String? = nil,
        answerBullets: [String] = [],
        cueMove: AnswerCueMove? = nil,
        reasoning: String? = nil
    ) {
        self.action = action
        self.severity = severity
        self.claimSummary = claimSummary
        self.verdictBadge = verdictBadge
        self.askPrompt = askPrompt
        self.visualMark = visualMark ?? AdvocateVisualMark.defaultMark(for: action)
        self.claimToRecord = claimToRecord
        self.answerBullets = answerBullets
        self.cueMove = cueMove
        self.reasoning = reasoning
    }

    enum CodingKeys: String, CodingKey {
        case action
        case severity
        case claimSummary = "claim_summary"
        case verdictBadge = "verdict_badge"
        case askPrompt = "ask_prompt"
        case visualMark = "visual_mark"
        case claimToRecord = "claim_to_record"
        case answerBullets = "answer_bullets"
        case cueMove = "cue_move"
        case reasoning = "reasoning"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let action = try container.decode(AdvocateAction.self, forKey: .action)
        self.action = action
        self.severity = try container.decode(AdvocateSeverity.self, forKey: .severity)
        self.claimSummary = try container.decode(String.self, forKey: .claimSummary)
        self.verdictBadge = try container.decode(String.self, forKey: .verdictBadge)
        self.askPrompt = try container.decodeIfPresent(String.self, forKey: .askPrompt)
        self.visualMark = try container.decodeIfPresent(AdvocateVisualMark.self, forKey: .visualMark)
            ?? AdvocateVisualMark.defaultMark(for: action)
        self.claimToRecord = try container.decodeIfPresent(String.self, forKey: .claimToRecord)
        self.answerBullets = try container.decodeIfPresent([String].self, forKey: .answerBullets) ?? []
        self.cueMove = try container.decodeIfPresent(AnswerCueMove.self, forKey: .cueMove)
        self.reasoning = try container.decodeIfPresent(String.self, forKey: .reasoning)
    }
}

/// One transcribed utterance in the live conversation rolling window.
public struct AdvocateTranscriptTurn: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public var speakerLabel: String
    public let text: String
    public let language: SpokenLanguage
    public var speakerRole: SpeakerRole

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        speakerLabel: String = "speaker",
        text: String,
        language: SpokenLanguage? = nil,
        speakerRole: SpeakerRole = .unknown
    ) {
        self.id = id
        self.timestamp = timestamp
        let trimmedLabel = speakerLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmedLabel.isEmpty || trimmedLabel == "speaker") && speakerRole != .unknown {
            self.speakerLabel = speakerRole.promptTag
        } else {
            self.speakerLabel = speakerLabel
        }
        self.text = text
        self.language = language ?? SpokenLanguageDetector.detectSpeechLanguage(of: text)
        self.speakerRole = speakerRole
    }
}

/// A rendered silent visual callout card derived from an `AdvocateEvaluation`.
public struct AdvocateCallout: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let createdAt: Date
    public let evaluation: AdvocateEvaluation
    public let pinned: Bool
    public let expiresAt: Date?

    public init(
        id: UUID = UUID(),
        createdAt: Date = Date(),
        evaluation: AdvocateEvaluation,
        pinned: Bool,
        expiresAt: Date?
    ) {
        self.id = id
        self.createdAt = createdAt
        self.evaluation = evaluation
        self.pinned = pinned
        self.expiresAt = expiresAt
    }
}

// MARK: - Deterministic Noise Gate

/// Fast, deterministic pre-LLM filter that drops silence tokens, EN/BN
/// backchannels, filler fragments, and near-duplicate repeats before paying
/// for an inference turn.
public enum AdvocateNoiseGate {
    private static let backchannelPhrases: Set<String> = Set([
        // English backchannels & greetings
        "yeah", "yes", "yep", "yup", "no", "nope", "ok", "okay", "k",
        "right", "alright", "all right", "mm", "mmm", "mm-hm", "mmhm", "mhm",
        "uh-huh", "uhhuh", "uh huh", "huh", "hmm", "hm", "sure", "got it",
        "i see", "see", "thanks", "thank you", "hello", "hi", "hey", "bye",
        "goodbye", "great", "cool", "nice", "fine", "wow", "really",
        "exactly", "totally", "agreed", "makes sense", "sounds good",
        "no problem", "of course", "how are you",
        // Bengali backchannels & greetings
        "হুঁ", "হু", "হ্যাঁ", "হ্যা", "না", "আচ্ছা", "ঠিক আছে", "ঠিক",
        "ওকে", "ধন্যবাদ", "হ্যালো", "হাই", "নমস্কার", "সালাম", "বাহ", "বেশ",
        "বুঝলাম", "বুঝেছি", "তাই", "তাই নাকি"
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let fillerWords: Set<String> = Set([
        // English fillers & tiny function words
        "um", "uh", "er", "ah", "eh", "oh", "like", "so", "well",
        "and", "or", "but", "the", "a", "an", "to", "of", "in", "on", "at", "for",
        "is", "it", "this", "that", "am", "are", "was", "be", "do", "can",
        "i", "we", "you", "very", "just", "actually", "basically",
        "yeah", "yes", "ok", "okay", "right", "mm", "mmm", "hm", "hmm",
        "uh-huh", "mm-hm", "sure", "hi", "hello", "hey", "thanks",
        // Bengali fillers & tiny demonstratives
        "এটা", "ওটা", "এই", "ওই", "আর", "তো", "হ্যাঁ", "হুঁ", "হু",
        "আচ্ছা", "ওকে", "মানে", "যে", "তা", "ও", "ঠিক", "আছে"
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let strongCueWords: Set<String> = Set([
        // Clinical / medical cues
        "therapy", "treatment", "surgery", "medication", "medicine", "drug",
        "dose", "dosage", "mg", "ml", "prescribe", "prescription", "leech",
        "leeches", "injection", "vaccine", "steroid", "antibiotic", "cure",
        "diagnosis", "diagnose", "supplement", "herb", "herbal", "fasting",
        "bleed", "blood", "bloodletting", "detox",
        // Commercial / negotiation / legal cues
        "contract", "sign", "signature", "pay", "payment", "price", "cost",
        "fee", "fees", "deposit", "nonrefundable", "warranty", "guarantee",
        "interest", "apr", "deadline", "discount", "offer", "binding",
        // Bengali clinical & commercial cues
        "থেরাপি", "ওষুধ", "চিকিৎসা", "অপারেশন", "ডোজ", "ইনজেকশন",
        "রক্ত", "জোঁক", "টাকা", "দাম", "চুক্তি", "সই", "স্বাক্ষর", "জমা"
    ].map(\.precomposedStringWithCanonicalMapping))

    private static let englishQuestionCues: [String] = [
        "how does", "how do", "how did", "how is", "how are", "how would", "how can",
        "what is", "what's", "whats", "what are", "what was", "what were",
        "what years", "what year", "when did", "when was", "where did", "where is",
        "why does", "why did", "why is", "who is", "who was",
        "can you explain", "could you explain", "walk me through", "tell me about",
        "do you know", "do you remember", "difference between",
        "explain how", "explain what", "what does", "how long"
    ]

    private static let bengaliQuestionCues: [String] = [
        "কিভাবে", "কীভাবে", "কী", "কবে", "কোথায়", "কেন", "কোন", "কত",
        "বলো তো", "জানো কি", "জানেন কি", "কী করে"
    ].map(\.precomposedStringWithCanonicalMapping)

    /// Returns `true` when `transcript` looks like an EN or BN question or
    /// prompt asking the user to explain or recall something.
    public static func looksLikeQuestion(_ transcript: String) -> Bool {
        let stripped = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
        guard !stripped.isEmpty else { return false }

        if stripped.contains("?") || stripped.contains("？") {
            return true
        }

        let normalized = normalizeForComparison(stripped)
        guard !normalized.isEmpty else { return false }
        let padded = " \(normalized) "

        if normalized.hasPrefix("which ") || padded.contains(" which ") {
            if !normalized.hasSuffix("which") {
                return true
            }
        }

        for cue in englishQuestionCues {
            if padded.contains(" \(cue) ") {
                return true
            }
        }

        for cue in bengaliQuestionCues {
            if padded.contains(" \(cue) ") {
                return true
            }
        }

        return false
    }

    /// Returns `true` only when `transcript` contains enough substantive new
    /// signal to justify an advocate LLM evaluation.
    public static func shouldEvaluate(
        _ transcript: String,
        previousEvaluatedText: String? = nil,
        mode: AdvocateMode = .coach
    ) -> Bool {
        let strippedArtifacts = SpokenLanguageDetector.stripWhisperArtifacts(transcript)
        guard !strippedArtifacts.isEmpty else { return false }

        let normalized = normalizeForComparison(strippedArtifacts)
        guard !normalized.isEmpty else { return false }

        // Reject pure backchannels / greetings (exact phrase or all-backchannel sequence).
        if backchannelPhrases.contains(normalized) {
            return false
        }

        // Reject near-duplicates of the previously evaluated utterance.
        if let previousEvaluatedText {
            let prevNormalized = normalizeForComparison(SpokenLanguageDetector.stripWhisperArtifacts(previousEvaluatedText))
            if !prevNormalized.isEmpty && isNearDuplicate(normalized, prevNormalized) {
                return false
            }
        }

        let words = tokenizeWords(normalized)
        guard !words.isEmpty else { return false }

        // If every single token is a backchannel or filler word, drop it.
        let contentWords = words.filter { !fillerWords.contains($0) && !backchannelPhrases.contains($0) }
        guard !contentWords.isEmpty else { return false }

        let hasStrongCue = containsStrongCue(raw: strippedArtifacts, words: words)
        let passesCoach = (contentWords.count >= 4) || (hasStrongCue && contentWords.count >= 3)

        switch mode {
        case .coach:
            return passesCoach
        case .answerCue:
            if looksLikeQuestion(strippedArtifacts) {
                return contentWords.count >= 2 || (words.count >= 3 && contentWords.count >= 1)
            }
            return contentWords.count >= 4
        case .hybrid:
            if passesCoach { return true }
            if looksLikeQuestion(strippedArtifacts) {
                return contentWords.count >= 2 || (words.count >= 3 && contentWords.count >= 1)
            }
            return contentWords.count >= 4
        }
    }

    // MARK: - Private helpers

    private static func normalizeForComparison(_ text: String) -> String {
        let precomposed = text
            .replacingOccurrences(of: "\u{2018}", with: "'")
            .replacingOccurrences(of: "\u{2019}", with: "'")
            .precomposedStringWithCanonicalMapping
            .lowercased()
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

    private static func containsStrongCue(raw: String, words: [String]) -> Bool {
        for scalar in raw.unicodeScalars {
            let v = scalar.value
            // ASCII digits, Bengali digits (০-৯), or currency / percent symbols.
            if (v >= 0x30 && v <= 0x39)
                || (v >= 0x09E6 && v <= 0x09EF)
                || scalar == "%"
                || scalar == "$"
                || scalar == "€"
                || scalar == "£"
                || scalar == "৳" {
                return true
            }
        }

        for word in words {
            if strongCueWords.contains(word) {
                return true
            }
            // Handle hyphenated clinical/commercial compounds like "blood-leech".
            if word.contains("-") {
                for part in word.split(separator: "-") {
                    if strongCueWords.contains(String(part)) {
                        return true
                    }
                }
            }
        }
        return false
    }

    private static func isNearDuplicate(_ lhs: String, _ rhs: String) -> Bool {
        if lhs == rhs { return true }
        let a = Array(lhs.unicodeScalars)
        let b = Array(rhs.unicodeScalars)
        let maxLen = max(a.count, b.count)
        guard maxLen > 0 else { return false }

        var commonPrefix = 0
        let limit = min(a.count, b.count)
        while commonPrefix < limit && a[commonPrefix] == b[commonPrefix] {
            commonPrefix += 1
        }
        return Double(commonPrefix) / Double(maxLen) >= 0.90
    }
}

// MARK: - Session State, Claims Ledger & Visual Cooldown

/// Pure state machine tracking rolling conversation turns, factual claims ledger,
/// active visual callouts, cooldown throttling, and pinning/expiry.
public struct AdvocateSessionState: Equatable, Sendable {
    public static let maxRollingTurns = 12
    public static let maxClaimsLedgerItems = 24
    public static let promptRollingTurnsLimit = 8
    public static let promptClaimsLedgerLimit = 16
    public static let maxActiveCallouts = 5
    public static let visualCooldownSeconds: TimeInterval = 2.0
    public static let ephemeralCalloutLifetimeSeconds: TimeInterval = 60.0

    public var brief: AdvocateBrief
    public var rollingTurns: [AdvocateTranscriptTurn]
    public var claimsLedger: [String]
    public var activeCallouts: [AdvocateCallout]
    public var lastCalloutTimestamp: Date?
    public var lastEvaluatedTranscript: String?

    public init(
        brief: AdvocateBrief = AdvocateBrief(),
        rollingTurns: [AdvocateTranscriptTurn] = [],
        claimsLedger: [String] = [],
        activeCallouts: [AdvocateCallout] = [],
        lastCalloutTimestamp: Date? = nil,
        lastEvaluatedTranscript: String? = nil
    ) {
        self.brief = brief
        self.rollingTurns = rollingTurns
        self.claimsLedger = claimsLedger
        self.activeCallouts = activeCallouts
        self.lastCalloutTimestamp = lastCalloutTimestamp
        self.lastEvaluatedTranscript = lastEvaluatedTranscript
    }

    /// Appends a transcript turn and trims the rolling window to `maxRollingTurns`.
    public mutating func appendTurn(_ turn: AdvocateTranscriptTurn) {
        rollingTurns.append(turn)
        if rollingTurns.count > Self.maxRollingTurns {
            rollingTurns.removeFirst(rollingTurns.count - Self.maxRollingTurns)
        }
    }

    /// Applies an `AdvocateEvaluation` to session state:
    /// - Always records `claimToRecord` (trimmed, deduplicated, capped at 24) even on
    ///   `.noop` or cooldown suppression.
    /// - Suppresses low/medium non-contradiction callouts during the 2-second visual cooldown.
    /// - Pins `.high` severity, `.caution`, `.contradiction`, `.answer`, and medium/high
    ///   `.verify` callouts; expires ephemeral low-severity callouts after 60 seconds; caps
    ///   active callouts at 5 while preserving pinned high-severity cards over older
    ///   low-severity ones.
    @discardableResult
    public mutating func apply(
        _ evaluation: AdvocateEvaluation,
        now: Date = Date()
    ) -> AdvocateCallout? {
        recordClaimIfPresent(evaluation.claimToRecord)
        pruneExpiredCallouts(now: now)

        guard evaluation.action != .noop else {
            return nil
        }

        let bypassesCooldown = (evaluation.severity == .high
            || evaluation.action == .contradiction
            || evaluation.action == .answer)
        if let lastTimestamp = lastCalloutTimestamp,
           now.timeIntervalSince(lastTimestamp) < Self.visualCooldownSeconds,
           !bypassesCooldown {
            return nil
        }

        let isPinned = (evaluation.severity == .high
            || evaluation.action == .caution
            || evaluation.action == .contradiction
            || evaluation.action == .answer
            || (evaluation.action == .verify && evaluation.severity != .low))
        let expiresAt: Date? = isPinned
            ? nil
            : now.addingTimeInterval(Self.ephemeralCalloutLifetimeSeconds)

        let callout = AdvocateCallout(
            createdAt: now,
            evaluation: evaluation,
            pinned: isPinned,
            expiresAt: expiresAt
        )

        activeCallouts.insert(callout, at: 0)
        pruneExpiredCallouts(now: now)
        trimActiveCalloutsToLimit()
        lastCalloutTimestamp = now
        return callout
    }

    /// Removes non-pinned callouts whose `expiresAt` has elapsed at `now`.
    public mutating func pruneExpiredCallouts(now: Date = Date()) {
        activeCallouts.removeAll { callout in
            guard !callout.pinned, let expiresAt = callout.expiresAt else { return false }
            return expiresAt <= now
        }
    }

    /// Manually dismisses a callout card by its identifier.
    public mutating func dismissCallout(id: UUID) {
        activeCallouts.removeAll { $0.id == id }
    }

    /// Flips `.user` ↔ `.counterparty` speaker roles and labels across recorded
    /// rolling turns so recent context reflects a manual speaker swap.
    public mutating func swapRecordedSpeakers() {
        for idx in rollingTurns.indices {
            switch rollingTurns[idx].speakerRole {
            case .user:
                rollingTurns[idx].speakerRole = .counterparty
                rollingTurns[idx].speakerLabel = SpeakerRole.counterparty.promptTag
            case .counterparty:
                rollingTurns[idx].speakerRole = .user
                rollingTurns[idx].speakerLabel = SpeakerRole.user.promptTag
            case .unknown:
                break
            }
        }
    }

    // MARK: - Private helpers

    private mutating func recordClaimIfPresent(_ rawClaim: String?) {
        guard let rawClaim else { return }
        let trimmed = rawClaim.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let key = trimmed.precomposedStringWithCanonicalMapping.lowercased()
        let alreadyRecorded = claimsLedger.contains {
            $0.precomposedStringWithCanonicalMapping.lowercased() == key
        }
        guard !alreadyRecorded else { return }

        claimsLedger.append(trimmed)
        if claimsLedger.count > Self.maxClaimsLedgerItems {
            claimsLedger.removeFirst(claimsLedger.count - Self.maxClaimsLedgerItems)
        }
    }

    private mutating func trimActiveCalloutsToLimit() {
        while activeCallouts.count > Self.maxActiveCallouts {
            guard activeCallouts.count > 1 else { break }
            // Never evict index 0 (the newly inserted callout).
            let candidateIndices = Array((1..<activeCallouts.count).reversed())

            // 1. Prefer evicting the oldest unpinned (ephemeral) card.
            if let unpinnedIdx = candidateIndices.first(where: { !activeCallouts[$0].pinned }) {
                activeCallouts.remove(at: unpinnedIdx)
                continue
            }

            // 2. Next prefer evicting the oldest pinned card that is NOT high severity or contradiction.
            if let lowIdx = candidateIndices.first(where: {
                let eval = activeCallouts[$0].evaluation
                return eval.severity == .low && eval.action != .contradiction
            }) {
                activeCallouts.remove(at: lowIdx)
                continue
            }

            if let medIdx = candidateIndices.first(where: {
                let eval = activeCallouts[$0].evaluation
                return eval.severity == .medium && eval.action != .contradiction
            }) {
                activeCallouts.remove(at: medIdx)
                continue
            }

            // 3. All remaining older cards are high-severity/contradiction; drop the oldest.
            activeCallouts.removeLast()
        }
    }
}

// MARK: - Prompt Builder

/// Constructs pure text-only (0-image) system + user messages for the
/// Conversational Advocate, ensuring full parity across Studio Broker, T3 Pi,
/// and T3 Maple.
public enum AdvocatePromptBuilder {
    /// Resolves the target display language for `claim_summary`, `verdict_badge`,
    /// and `ask_prompt`.
    public static func effectiveCalloutLanguage(
        brief: AdvocateBrief,
        latestUtterance: String
    ) -> SpokenLanguage {
        switch brief.calloutLanguage {
        case .bengali:
            return .bengali
        case .english:
            return .english
        case .auto:
            return SpokenLanguageDetector.containsBengaliScript(latestUtterance) ? .bengali : .english
        }
    }

    /// Builds `[system, user]` chat messages with zero images.
    public static func buildMessages(
        state: AdvocateSessionState,
        latestUtterance: String,
        personalFacts: String = "",
        latestSpeaker: SpeakerRole = .counterparty,
        latestSpeakerLabel: String? = nil
    ) -> [InferenceChatMessage] {
        let language = effectiveCalloutLanguage(brief: state.brief, latestUtterance: latestUtterance)
        let systemPrompt = buildSystemPrompt(language: language)
        let userPrompt = buildUserPrompt(
            state: state,
            latestUtterance: latestUtterance,
            personalFacts: personalFacts,
            latestSpeaker: latestSpeaker,
            latestSpeakerLabel: latestSpeakerLabel
        )
        return [
            .system(systemPrompt),
            .user(userPrompt),
        ]
    }

    /// Builds `[system, user]` chat messages with zero images for the ultra-snappy
    /// streaming Answer Cue live meeting prompter.
    public static func buildAnswerCueMessages(
        state: AdvocateSessionState,
        latestUtterance: String,
        personalFacts: String = "",
        latestSpeaker: SpeakerRole = .counterparty,
        latestSpeakerLabel: String? = nil
    ) -> [InferenceChatMessage] {
        let language = effectiveCalloutLanguage(brief: state.brief, latestUtterance: latestUtterance)
        let systemPrompt = buildAnswerCueSystemPrompt(language: language)
        let userPrompt = buildAnswerCueUserPrompt(
            state: state,
            latestUtterance: latestUtterance,
            personalFacts: personalFacts,
            latestSpeaker: latestSpeaker,
            latestSpeakerLabel: latestSpeakerLabel
        )
        return [
            .system(systemPrompt),
            .user(userPrompt),
        ]
    }

    // MARK: - Private prompt builders

    private static func buildAnswerCueSystemPrompt(language: SpokenLanguage) -> String {
        let languageDirective: String
        let missingFactExample: String
        switch language {
        case .bengali:
            languageDirective = "LANGUAGE: Keep ASCII prefixes (`MOVE:`, `TITLE:`, `- `, `SAY:`, `NOOP`, and the `MOVE:` token) in ASCII; write all text after them in concise, natural Bengali (বাংলা) Unicode script."
            missingFactExample = """
            MOVE: REFRAME
            TITLE: নোটে এই তথ্য নেই
            - লাইভ উত্তরের জন্য Personal Facts-এ এটি যোগ করুন।
            """
        case .english:
            languageDirective = "LANGUAGE: Write title, bullets, and optional `SAY:` in crisp, plain English."
            missingFactExample = """
            MOVE: REFRAME
            TITLE: Not in your notes
            - Add this under Personal Facts to recall it live.
            """
        }

        return """
        Silent real-time Answer Cue teleprompter. Never speak out loud; display concise tactical cues.

        USER-ONLY LOYALTY RULE:
        - You advocate EXCLUSIVELY for [You] and any [Our Side · ...] allies, NEVER for [Counterparty].
        - NEVER critique, push back on, or suggest questions against [You] or [Our Side · ...]. If the latest utterance is from [You] or [Our Side · ...] (or [Speaker (unverified)] clearly speaking on our side), output ONLY `NOOP`.

        IDLE RULE:
        - On small talk, filler, or non-questions that do not invite a response, output ONLY `NOOP` as the first token.

        PICK THE SMARTEST `MOVE:` FIRST:
        - `ANSWER`: straightforward technical, general, or personal-fact question.
        - `STAY_SILENT`: pressure, bait, or awkward-silence trap (omit `SAY:`).
        - `PAUSE`: loaded or high-stakes question—take a 2–3s beat first.
        - `SLOW_DOWN`: rapid-fire or multi-part pressure—give a measured reply.
        - `ASK_BACK`: premature or leading trap (budget/salary/commitment)—flip a clarifying question back.
        - `REFRAME`: false premise or missing info—reframe or defer.

        GROUNDING:
        - General/technical: 2–4 crisp bullets (<=14 words each).
        - Personal (work history, health, meds, dates): answer STRICTLY from `PERSONAL FACTS (LOCAL)`, `BACKGROUND NOTES`, or `RECENT TURNS`. NEVER invent, guess, or hallucinate personal facts. If missing:
        \(missingFactExample)

        \(languageDirective)

        FORMAT (NO JSON, NO fences, NO `<think>`):
        MOVE: ANSWER|STAY_SILENT|PAUSE|SLOW_DOWN|ASK_BACK|REFRAME
        TITLE: <2-5 word topic>
        - <crisp bullet 1>
        - <crisp bullet 2>
        SAY: <optional 1-sentence phrasing; omit for STAY_SILENT>
        """
    }

    private static func buildAnswerCueUserPrompt(
        state: AdvocateSessionState,
        latestUtterance: String,
        personalFacts: String,
        latestSpeaker: SpeakerRole = .counterparty,
        latestSpeakerLabel: String? = nil
    ) -> String {
        var sections: [String] = []

        let counterparty = state.brief.counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        let goal = state.brief.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = state.brief.backgroundNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        var briefLines: [String] = []
        if !counterparty.isEmpty {
            briefLines.append("Counterparty: \(counterparty)")
        }
        if !goal.isEmpty {
            briefLines.append("User Goal: \(goal)")
        }
        if !notes.isEmpty {
            briefLines.append("BACKGROUND NOTES: \(notes)")
        }
        if !briefLines.isEmpty {
            sections.append("BRIEF:\n" + briefLines.joined(separator: "\n"))
        }

        let trimmedFacts = personalFacts.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedFacts.isEmpty {
            sections.append("PERSONAL FACTS (LOCAL):\n(none provided)")
        } else {
            sections.append("PERSONAL FACTS (LOCAL):\n\(trimmedFacts)")
        }

        let recentTurns = state.rollingTurns.suffix(AdvocateSessionState.promptRollingTurnsLimit)
        if recentTurns.isEmpty {
            sections.append("RECENT TURNS:\n(none yet)")
        } else {
            let formattedTurns = recentTurns.map { turn in
                "[\(turn.speakerLabel)] \(turn.text)"
            }.joined(separator: "\n")
            sections.append("RECENT TURNS:\n\(formattedTurns)")
        }

        let trimmedUtterance = latestUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let speakerTag = resolvedSpeakerTag(latestSpeaker: latestSpeaker, customLabel: latestSpeakerLabel)
        sections.append("LATEST UTTERANCE [\(speakerTag)]:\n\(trimmedUtterance)")

        return sections.joined(separator: "\n\n")
    }

    private static func buildSystemPrompt(language: SpokenLanguage) -> String {
        let languageDirective: String
        switch language {
        case .bengali:
            languageDirective = "LANGUAGE: Keep ASCII keys (`NOOP`, `ACTION:`, `SEVERITY:`, `SUMMARY:`, `BADGE:`, `WHY:`, `ASK:`, `CLAIM:`) and lowercase action/severity values in English; write all text after `SUMMARY:`, `BADGE:`, `WHY:`, `ASK:`, and `CLAIM:` in concise, natural Bengali (বাংলা) Unicode script."
        case .english:
            languageDirective = "LANGUAGE: Write `SUMMARY:`, `BADGE:`, `WHY:`, and `ASK:` in concise, plain English."
        }

        return """
        Silent real-time Conversational Advocate. Coach visually with compact on-screen callouts—never speak out loud.

        USER-ONLY LOYALTY RULE:
        - You advocate EXCLUSIVELY for [You] and any [Our Side · ...] allies, NEVER for [Counterparty].
        - NEVER critique, push back on, or suggest questions against [You] or [Our Side · ...]. If the latest utterance is from [You] or [Our Side · ...] (or [Speaker (unverified)] clearly speaking on our side), output ONLY `NOOP`.

        SILENCE BIAS (~75% NOOP):
        - Output ONLY `NOOP` on small talk, routine transitions, or statements that do not affect our goal (add a second line `CLAIM: <fact>` only if a concrete number/promise/recommendation should be logged silently).
        - Trigger a callout ONLY for meaningful claims, unusual/unsupported recommendations, missing diagnosis/context, pressure tactics, hidden costs, Claims Ledger contradictions, or reassuring updates.

        TWO DISTINCT ROLES ON EVERY CALLOUT:
        1. `WHY:` (FOR THE USER THEMSELVES): 1–3 concrete sentences explaining WHY this is a flag (or looks reasonable/needs verification), naming the specific clinical, safety, financial, or logical risk and missing standard of care (e.g., prescribing oxycodone or penicillin without history/allergies/diagnosis risks dependence/overdose, severe anaphylaxis, and antibiotic resistance; blood leech therapy without diagnosis carries infection and bleeding risks). Never claim absolute certainty.
        2. `ASK:` (WHAT TO SAY OUT LOUD TO THE COUNTERPARTY): 1 clear, practical sentence phrased as `Pause & ask: ...` (or concise Bengali equivalent), or `none`.
        - Check Claims Ledger for conflicts (`ACTION: contradiction`). If an earlier concern is reasonably explained as a narrow rare edge case, update calmly (`ACTION: support` or `verify`, `SEVERITY: low`).

        \(languageDirective)

        STRICT COMPACT STREAMING FORMAT (NO JSON, NO fences, NO `<think>`):
        Idle turn (1 token):
        NOOP
        (optional second line: CLAIM: <1-line factual note>)

        Flag turn:
        ACTION: support|verify|caution|contradiction
        SEVERITY: low|medium|high
        SUMMARY: <short glanceable summary>
        BADGE: <2-4 word verdict badge>
        WHY: <1-3 concrete sentences for the user>
        ASK: <Pause & ask: ... or none>
        CLAIM: <1-line factual note for Claims Ledger, or none>
        """
    }

    private static func buildUserPrompt(
        state: AdvocateSessionState,
        latestUtterance: String,
        personalFacts: String = "",
        latestSpeaker: SpeakerRole = .counterparty,
        latestSpeakerLabel: String? = nil
    ) -> String {
        var sections: [String] = []

        // 1. Brief
        var briefLines: [String] = ["Preset: \(state.brief.preset.displayName)"]
        let counterparty = state.brief.counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        let goal = state.brief.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = state.brief.backgroundNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        briefLines.append("Counterparty: \(counterparty.isEmpty ? "(unspecified)" : counterparty)")
        briefLines.append("User Goal: \(goal.isEmpty ? "(unspecified)" : goal)")
        if !notes.isEmpty {
            briefLines.append("Background Notes: \(notes)")
        }
        sections.append("BRIEF:\n" + briefLines.joined(separator: "\n"))

        // 1b. Optional Personal Facts (local only)
        let trimmedFacts = personalFacts.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedFacts.isEmpty {
            sections.append("PERSONAL FACTS (LOCAL):\n\(trimmedFacts)")
        }

        // 2. Claims Ledger (lean prompt window)
        let ledgerSlice = state.claimsLedger.suffix(AdvocateSessionState.promptClaimsLedgerLimit)
        if ledgerSlice.isEmpty {
            sections.append("CLAIMS LEDGER:\n(none yet)")
        } else {
            let formattedLedger = ledgerSlice.enumerated().map { idx, claim in
                "\(idx + 1). \(claim)"
            }.joined(separator: "\n")
            sections.append("CLAIMS LEDGER:\n\(formattedLedger)")
        }

        // 3. Rolling recent turns (lean prompt window)
        let recentTurns = state.rollingTurns.suffix(AdvocateSessionState.promptRollingTurnsLimit)
        if recentTurns.isEmpty {
            sections.append("RECENT TURNS:\n(none yet)")
        } else {
            let formattedTurns = recentTurns.map { turn in
                "[\(turn.speakerLabel)] \(turn.text)"
            }.joined(separator: "\n")
            sections.append("RECENT TURNS:\n\(formattedTurns)")
        }

        // 4. Latest utterance
        let trimmedUtterance = latestUtterance.trimmingCharacters(in: .whitespacesAndNewlines)
        let speakerTag = resolvedSpeakerTag(latestSpeaker: latestSpeaker, customLabel: latestSpeakerLabel)
        sections.append("LATEST UTTERANCE [\(speakerTag)]:\n\(trimmedUtterance)")

        return sections.joined(separator: "\n\n")
    }

    private static func resolvedSpeakerTag(latestSpeaker: SpeakerRole, customLabel: String?) -> String {
        if let custom = customLabel?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return latestSpeaker.promptTag
    }
}

// MARK: - Lenient Response Parser (JSON + Streaming Keyed Coach Format)

/// Parses raw LLM output (potentially wrapped in `<think>` reasoning blocks,
/// markdown code fences, or extra prose) into a validated `AdvocateEvaluation`.
/// Supports both legacy JSON objects and the low-latency keyed streaming Coach format.
public enum AdvocateResponseParser {
    public static func parse(_ raw: String) -> AdvocateEvaluation? {
        let withoutThinking = SpokenTextSanitizer.stripThinkingBlocks(raw)
        let withoutFences = stripCodeFences(withoutThinking)
        if let jsonSubstring = extractFirstBalancedJSONObject(in: withoutFences) {
            return parseJSONSubstring(jsonSubstring)
        }
        return AdvocateCoachStreamParser.finalizeKeyed(raw)
    }

    internal static func parseJSONOnly(_ raw: String) -> AdvocateEvaluation? {
        let withoutThinking = SpokenTextSanitizer.stripThinkingBlocks(raw)
        let withoutFences = stripCodeFences(withoutThinking)
        guard let jsonSubstring = extractFirstBalancedJSONObject(in: withoutFences) else {
            return nil
        }
        return parseJSONSubstring(jsonSubstring)
    }

    // MARK: - Private helpers

    private static func parseJSONSubstring(_ jsonSubstring: String) -> AdvocateEvaluation? {
        guard let data = jsonSubstring.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return nil
        }

        guard let rawAction = stringValue(in: object, keys: ["action"]),
              let action = parseAction(rawAction) else {
            return nil
        }

        let severity: AdvocateSeverity
        if let rawSeverity = stringValue(in: object, keys: ["severity"]),
           let parsedSeverity = AdvocateSeverity(rawValue: normalizedEnumToken(rawSeverity)) {
            severity = parsedSeverity
        } else {
            switch action {
            case .caution, .contradiction, .answer:
                severity = .medium
            case .noop, .support, .verify:
                severity = .low
            }
        }

        let claimSummary = stringValue(in: object, keys: ["claim_summary", "claimSummary"]) ?? ""
        let verdictBadge = stringValue(in: object, keys: ["verdict_badge", "verdictBadge"]) ?? ""
        let askPrompt = nonEmptyStringValue(in: object, keys: ["ask_prompt", "askPrompt"])
        let claimToRecord = nonEmptyStringValue(in: object, keys: ["claim_to_record", "claimToRecord"])
        let answerBullets = stringArrayValue(in: object, keys: ["answer_bullets", "answerBullets"])
        let cueMove = stringValue(in: object, keys: ["cue_move", "cueMove"]).flatMap { AnswerCueMove.parse($0) }
        let reasoning = nonEmptyStringValue(
            in: object,
            keys: ["reasoning", "explanation", "why_it_matters", "whyItMatters", "user_explanation", "userExplanation"]
        )

        let visualMark: AdvocateVisualMark
        if let rawMark = stringValue(in: object, keys: ["visual_mark", "visualMark"]),
           let parsedMark = AdvocateVisualMark(rawValue: normalizedEnumToken(rawMark)) {
            visualMark = parsedMark
        } else {
            visualMark = AdvocateVisualMark.defaultMark(for: action)
        }

        return AdvocateEvaluation(
            action: action,
            severity: severity,
            claimSummary: claimSummary,
            verdictBadge: verdictBadge,
            askPrompt: askPrompt,
            visualMark: visualMark,
            claimToRecord: claimToRecord,
            answerBullets: answerBullets,
            cueMove: cueMove,
            reasoning: reasoning
        )
    }

    private static func stripCodeFences(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        let filtered = lines.filter { line in
            !line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
        }
        return filtered.joined(separator: "\n")
    }

    /// Extracts the first balanced `{ ... }` JSON object while respecting string
    /// literals and escape sequences.
    private static func extractFirstBalancedJSONObject(in text: String) -> String? {
        var startIndex: String.Index? = nil
        var depth = 0
        var inString = false
        var escaped = false

        var index = text.startIndex
        while index < text.endIndex {
            let char = text[index]
            if inString {
                if escaped {
                    escaped = false
                } else if char == "\\" {
                    escaped = true
                } else if char == "\"" {
                    inString = false
                }
            } else {
                if char == "\"" {
                    inString = true
                } else if char == "{" {
                    if depth == 0 {
                        startIndex = index
                    }
                    depth += 1
                } else if char == "}" {
                    if depth > 0 {
                        depth -= 1
                        if depth == 0, let start = startIndex {
                            return String(text[start...index])
                        }
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private static func normalizedEnumToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }

    private static func parseAction(_ raw: String) -> AdvocateAction? {
        let token = normalizedEnumToken(raw)
        if token == "no_op" {
            return .noop
        }
        return AdvocateAction(rawValue: token)
    }

    private static func stringValue(in dict: [String: Any], keys: [String]) -> String? {
        for key in keys {
            if let value = dict[key] as? String {
                return value.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func nonEmptyStringValue(in dict: [String: Any], keys: [String]) -> String? {
        guard let value = stringValue(in: dict, keys: keys), !value.isEmpty else {
            return nil
        }
        return value
    }

    private static func stringArrayValue(in dict: [String: Any], keys: [String]) -> [String] {
        for key in keys {
            if let values = dict[key] as? [Any] {
                return values.compactMap { item -> String? in
                    guard let s = item as? String else { return nil }
                    let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
                    return trimmed.isEmpty ? nil : trimmed
                }
            }
        }
        return []
    }
}

// MARK: - Streaming Answer Cue Parser

/// Incremental snapshot of a streaming silent Answer Cue card.
public struct StreamingAnswerCue: Equatable, Sendable {
    public let move: AnswerCueMove
    public let title: String
    public let bullets: [String]
    public let sayLine: String?
    public let isNoop: Bool
    public let isPartial: Bool

    public init(
        move: AnswerCueMove = .answer,
        title: String,
        bullets: [String],
        sayLine: String? = nil,
        isNoop: Bool = false,
        isPartial: Bool = true
    ) {
        self.move = move
        self.title = title
        self.bullets = bullets
        self.sayLine = sayLine
        self.isNoop = isNoop
        self.isPartial = isPartial
    }

    public var hasRenderableContent: Bool {
        !isNoop && (!title.isEmpty || !bullets.isEmpty || !(sayLine ?? "").isEmpty)
    }
}

/// Parses ultra-compact streaming Answer Cue output (`MOVE:`, `TITLE:`, `-` bullets,
/// `SAY:`, or `NOOP`) incrementally as tokens arrive, holding back partial `NOOP` /
/// header prefixes so nothing flickers on screen.
public enum AnswerCueStreamParser {
    private static let maxBullets = 4
    private static let numberedBulletRegex = try! NSRegularExpression(
        pattern: #"^\d+[\.\)]\s+(.+)$"#,
        options: []
    )

    /// Parses an in-flight streaming buffer. Returns `nil` when nothing should
    /// render yet (empty, inside `<think>`, or ambiguous short prefix like `"NO"` or `"MO"`).
    public static func parsePartial(_ raw: String) -> StreamingAnswerCue? {
        parse(raw, isPartial: true)
    }

    /// Finalizes a completed streaming buffer into an `AdvocateEvaluation`.
    /// Returns a `.noop` evaluation on `NOOP`, an `.answer` evaluation with
    /// `.answerCard` visual mark, `cueMove`, and `move.badgeLabel` on valid content,
    /// or `nil` if unrenderable.
    public static func finalize(_ raw: String) -> AdvocateEvaluation? {
        guard let cue = parse(raw, isPartial: false) else {
            return nil
        }
        if cue.isNoop {
            return AdvocateEvaluation(
                action: .noop,
                severity: .low,
                claimSummary: "",
                verdictBadge: "",
                askPrompt: nil,
                visualMark: AdvocateVisualMark.none,
                claimToRecord: nil,
                answerBullets: [],
                cueMove: nil
            )
        }
        guard cue.hasRenderableContent else {
            return nil
        }
        return AdvocateEvaluation(
            action: .answer,
            severity: .medium,
            claimSummary: cue.title,
            verdictBadge: cue.move.badgeLabel,
            askPrompt: cue.sayLine,
            visualMark: .answerCard,
            claimToRecord: nil,
            answerBullets: cue.bullets,
            cueMove: cue.move
        )
    }

    // MARK: - Private helpers

    private static func parse(_ raw: String, isPartial: Bool) -> StreamingAnswerCue? {
        let withoutThinking = SpokenTextSanitizer.stripThinkingBlocks(raw)
        let withoutFences = stripCodeFences(withoutThinking)
        let trimmed = withoutFences.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Hold back incomplete leading `<think` / `<thought` / code-fence tokens while streaming.
        if isPartial {
            let lower = trimmed.lowercased()
            if lower.hasPrefix("<") && ("<think>".hasPrefix(lower) || "<thought>".hasPrefix(lower)) {
                return nil
            }
            if trimmed == "`" || trimmed == "``" {
                return nil
            }
        }

        let rawLines = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let firstRawLine = rawLines.first else { return nil }

        let firstCleanedLine = stripBoldMarkers(firstRawLine).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !firstCleanedLine.isEmpty else { return nil }

        let firstTokenRaw = firstCleanedLine
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""
        let firstTokenUpper = firstTokenRaw
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;\"'`()-"))
            .uppercased()

        if firstTokenUpper == "NOOP" || firstTokenUpper == "NO_OP" || firstTokenUpper == "NO-OP" {
            return StreamingAnswerCue(
                move: .answer,
                title: "",
                bullets: [],
                sayLine: nil,
                isNoop: true,
                isPartial: isPartial
            )
        }

        let hasNewline = rawLines.count > 1 || withoutFences.contains("\n")
        if isPartial && !hasNewline {
            let upper = firstCleanedLine.uppercased()
            let hasKnownPrefix = hasRecognizedLinePrefix(firstCleanedLine)
            if !hasKnownPrefix {
                // Hold back ambiguous prefixes of NOOP / MOVE: / TITLE: / SAY: and very short fragments.
                if "NOOP".hasPrefix(upper)
                    || "MOVE:".hasPrefix(upper)
                    || "TITLE:".hasPrefix(upper)
                    || "SAY:".hasPrefix(upper)
                    || firstCleanedLine.count <= 4 {
                    return nil
                }
            }
        }

        var move: AnswerCueMove = .answer
        var title = ""
        var bullets: [String] = []
        var sayLine: String? = nil
        var plainLines: [String] = []

        for rawLine in rawLines {
            let cleanedLine = stripBoldMarkers(rawLine).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedLine.isEmpty else { continue }

            if let value = extractKeyedValue(prefix: "MOVE:", from: cleanedLine) {
                if let parsedMove = AnswerCueMove.parse(value) {
                    move = parsedMove
                }
                continue
            }

            if let value = extractKeyedValue(prefix: "TITLE:", from: cleanedLine) {
                if title.isEmpty && !value.isEmpty {
                    title = value
                }
                continue
            }

            if let value = extractKeyedValue(prefix: "SAY:", from: cleanedLine) {
                if !isEmptyOrPlaceholderSayValue(value) {
                    sayLine = value
                } else {
                    sayLine = nil
                }
                continue
            }

            if let bullet = extractBulletValue(from: cleanedLine) {
                if bullets.count < maxBullets && !bullet.isEmpty {
                    bullets.append(bullet)
                }
                continue
            }

            // Skip bare incomplete label lines like "MOVE:", "TITLE:", or "SAY:" with no value yet.
            let upperLine = cleanedLine.uppercased()
            if upperLine == "MOVE:" || upperLine == "TITLE:" || upperLine == "SAY:" {
                continue
            }

            plainLines.append(cleanedLine)
        }

        if move == .staySilent {
            sayLine = nil
        }

        // Graceful fallback when a small model omits `TITLE:` / `- ` prefixes.
        if title.isEmpty && bullets.isEmpty && sayLine == nil {
            if let firstPlain = plainLines.first {
                let firstPlainUpper = firstPlain.uppercased()
                if ("NOOP".hasPrefix(firstPlainUpper) && firstPlainUpper.count < 4)
                    || ("MOVE:".hasPrefix(firstPlainUpper) && firstPlainUpper.count < 5) {
                    return nil
                }
                if isPartial {
                    guard firstPlain.count >= 8 else { return nil }
                } else {
                    guard firstPlain.count >= 3 else { return nil }
                }
                bullets.append(firstPlain)
            }
        }

        let cue = StreamingAnswerCue(
            move: move,
            title: title,
            bullets: bullets,
            sayLine: sayLine,
            isNoop: false,
            isPartial: isPartial
        )
        return cue.hasRenderableContent ? cue : nil
    }

    private static func isEmptyOrPlaceholderSayValue(_ value: String) -> Bool {
        let normalized = value
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?:;\"'`()[]")))
            .lowercased()
        return normalized.isEmpty
            || normalized == "none"
            || normalized == "null"
            || normalized == "-"
            || normalized == "—"
            || normalized == "n/a"
    }

    private static func stripCodeFences(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        let filtered = lines.filter { line in
            !line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
        }
        return filtered.joined(separator: "\n")
    }

    private static func stripBoldMarkers(_ text: String) -> String {
        text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
    }

    private static func hasRecognizedLinePrefix(_ line: String) -> Bool {
        let upper = line.uppercased()
        if upper.hasPrefix("MOVE:") || upper.hasPrefix("TITLE:") || upper.hasPrefix("SAY:") {
            return true
        }
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("•") {
            return true
        }
        let range = NSRange(line.startIndex..., in: line)
        return numberedBulletRegex.firstMatch(in: line, range: range) != nil
    }

    private static func extractKeyedValue(prefix: String, from line: String) -> String? {
        guard line.count >= prefix.count else { return nil }
        let head = line.prefix(prefix.count)
        guard head.caseInsensitiveCompare(prefix) == .orderedSame else { return nil }
        let rest = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
        return rest
    }

    private static func extractBulletValue(from line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") {
            return String(line.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if line.hasPrefix("•") {
            return String(line.dropFirst(1)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let range = NSRange(line.startIndex..., in: line)
        if let match = numberedBulletRegex.firstMatch(in: line, range: range),
           match.numberOfRanges >= 2,
           let captureRange = Range(match.range(at: 1), in: line) {
            return String(line[captureRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }
}

// MARK: - Streaming Coach Parser

/// Incremental snapshot of a streaming silent Conversational Advocate (Coach) card.
public struct StreamingCoachCallout: Equatable, Sendable {
    public let action: AdvocateAction
    public let severity: AdvocateSeverity
    public let claimSummary: String
    public let verdictBadge: String
    public let reasoning: String?
    public let askPrompt: String?
    public let claimToRecord: String?
    public let visualMark: AdvocateVisualMark
    public let isNoop: Bool
    public let isPartial: Bool

    public init(
        action: AdvocateAction,
        severity: AdvocateSeverity,
        claimSummary: String,
        verdictBadge: String,
        reasoning: String? = nil,
        askPrompt: String? = nil,
        claimToRecord: String? = nil,
        visualMark: AdvocateVisualMark? = nil,
        isNoop: Bool = false,
        isPartial: Bool = true
    ) {
        self.action = action
        self.severity = severity
        self.claimSummary = claimSummary
        self.verdictBadge = verdictBadge
        self.reasoning = reasoning
        self.askPrompt = askPrompt
        self.claimToRecord = claimToRecord
        self.visualMark = visualMark ?? AdvocateVisualMark.defaultMark(for: action)
        self.isNoop = isNoop
        self.isPartial = isPartial
    }

    public var hasRenderableContent: Bool {
        !isNoop && action != .noop && (
            !claimSummary.isEmpty
                || !verdictBadge.isEmpty
                || !(reasoning ?? "").isEmpty
                || !(askPrompt ?? "").isEmpty
        )
    }
}

/// Parses compact keyed Coach streaming output (`ACTION:`, `SEVERITY:`, `SUMMARY:`,
/// `BADGE:`, `WHY:`, `ASK:`, `CLAIM:`, or 1-token `NOOP`) incrementally as tokens
/// arrive, holding back ambiguous/thinking/JSON prefixes so nothing flickers on screen.
public enum AdvocateCoachStreamParser {
    private enum ActiveField {
        case summary
        case badge
        case reasoning
        case askPrompt
        case claim
    }

    private static let holdbackHeaders: [String] = [
        "NOOP", "NO_OP", "NO-OP",
        "ACTION:", "SEVERITY:", "SUMMARY:", "CLAIM_SUMMARY:", "TITLE:",
        "BADGE:", "VERDICT_BADGE:", "VERDICT:",
        "WHY:", "REASONING:", "EXPLANATION:", "WHY_IT_MATTERS:", "USER_EXPLANATION:",
        "ASK:", "SAY:", "ASK_PROMPT:",
        "CLAIM:", "CLAIM_TO_RECORD:", "RECORD:",
        "MARK:", "VISUAL_MARK:"
    ]

    /// Parses an in-flight streaming Coach buffer. Returns `nil` while empty, inside
    /// `<think>`, on ambiguous short prefixes (`"NO"`, `"AC"`, `"ACTION"`, `"{"`), or
    /// before any renderable content has arrived.
    public static func parsePartial(_ raw: String) -> StreamingCoachCallout? {
        parse(raw, isPartial: true)
    }

    /// Finalizes a completed streaming Coach buffer into an `AdvocateEvaluation`.
    /// Preserves `claimToRecord` even on `NOOP`, and falls back cleanly to JSON parsing
    /// if the model emitted a `{...}` JSON object.
    public static func finalize(_ raw: String) -> AdvocateEvaluation? {
        if let jsonEval = AdvocateResponseParser.parseJSONOnly(raw) {
            return jsonEval
        }
        return finalizeKeyed(raw)
    }

    internal static func finalizeKeyed(_ raw: String) -> AdvocateEvaluation? {
        guard let callout = parse(raw, isPartial: false) else {
            return nil
        }
        if callout.isNoop || callout.action == .noop {
            return AdvocateEvaluation(
                action: .noop,
                severity: .low,
                claimSummary: "",
                verdictBadge: "",
                askPrompt: nil,
                visualMark: AdvocateVisualMark.none,
                claimToRecord: callout.claimToRecord,
                answerBullets: [],
                cueMove: nil,
                reasoning: nil
            )
        }
        guard callout.hasRenderableContent else {
            return nil
        }
        return AdvocateEvaluation(
            action: callout.action,
            severity: callout.severity,
            claimSummary: callout.claimSummary,
            verdictBadge: callout.verdictBadge,
            askPrompt: callout.askPrompt,
            visualMark: callout.visualMark,
            claimToRecord: callout.claimToRecord,
            answerBullets: [],
            cueMove: nil,
            reasoning: callout.reasoning
        )
    }

    // MARK: - Private helpers

    private static func parse(_ raw: String, isPartial: Bool) -> StreamingCoachCallout? {
        let withoutThinking = SpokenTextSanitizer.stripThinkingBlocks(raw)
        let withoutFences = stripCodeFences(withoutThinking)
        let trimmed = withoutFences.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Hold back JSON payloads (handled by JSON parser on finalize), incomplete `<think` /
        // `<thought`, and partial code-fence tokens.
        if trimmed.hasPrefix("{") {
            return nil
        }
        if isPartial {
            let lower = trimmed.lowercased()
            if lower.hasPrefix("<") && ("<think>".hasPrefix(lower) || "<thought>".hasPrefix(lower)) {
                return nil
            }
            if trimmed == "`" || trimmed == "``" {
                return nil
            }
        }

        let rawLines = trimmed
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard let firstRawLine = rawLines.first else { return nil }

        let firstCleanedLine = cleanKeyLine(firstRawLine)
        guard !firstCleanedLine.isEmpty else { return nil }

        let firstTokenRaw = firstCleanedLine
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""
        let firstTokenUpper = firstTokenRaw
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;\"'`()-"))
            .uppercased()

        if firstTokenUpper == "NOOP" || firstTokenUpper == "NO_OP" || firstTokenUpper == "NO-OP" {
            var claimToRecord: String? = nil
            for rawLine in rawLines.dropFirst() {
                let cleaned = cleanKeyLine(rawLine)
                if let value = extractKeyedValue(prefixes: ["CLAIM:", "CLAIM_TO_RECORD:", "RECORD:"], from: cleaned) {
                    claimToRecord = nonPlaceholderValue(value)
                }
            }
            return StreamingCoachCallout(
                action: .noop,
                severity: .low,
                claimSummary: "",
                verdictBadge: "",
                reasoning: nil,
                askPrompt: nil,
                claimToRecord: claimToRecord,
                visualMark: AdvocateVisualMark.none,
                isNoop: true,
                isPartial: isPartial
            )
        }

        let hasNewline = rawLines.count > 1 || withoutFences.contains("\n")
        if isPartial && !hasNewline {
            let upper = firstCleanedLine.uppercased()
            if !hasRecognizedKeyPrefix(firstCleanedLine) {
                if holdbackHeaders.contains(where: { $0.hasPrefix(upper) }) || firstCleanedLine.count <= 6 {
                    return nil
                }
            }
        }

        var parsedAction: AdvocateAction? = nil
        var sawInvalidAction = false
        var parsedSeverity: AdvocateSeverity? = nil
        var parsedVisualMark: AdvocateVisualMark? = nil
        var claimSummary = ""
        var verdictBadge = ""
        var reasoning: String? = nil
        var askPrompt: String? = nil
        var claimToRecord: String? = nil
        var sawAnyRecognizedKey = false
        var activeField: ActiveField? = nil

        for rawLine in rawLines {
            let cleaned = cleanKeyLine(rawLine)
            guard !cleaned.isEmpty else { continue }

            if let value = extractKeyedValue(prefixes: ["ACTION:"], from: cleaned) {
                sawAnyRecognizedKey = true
                activeField = nil
                if !value.isEmpty {
                    if let action = parseActionToken(value) {
                        parsedAction = action
                        sawInvalidAction = false
                    } else {
                        sawInvalidAction = true
                    }
                }
                continue
            }

            if let value = extractKeyedValue(prefixes: ["SEVERITY:"], from: cleaned) {
                sawAnyRecognizedKey = true
                activeField = nil
                if let severity = AdvocateSeverity(rawValue: normalizedEnumToken(value)) {
                    parsedSeverity = severity
                }
                continue
            }

            if let value = extractKeyedValue(prefixes: ["MARK:", "VISUAL_MARK:"], from: cleaned) {
                sawAnyRecognizedKey = true
                activeField = nil
                if let mark = AdvocateVisualMark(rawValue: normalizedEnumToken(value)) {
                    parsedVisualMark = mark
                }
                continue
            }

            if let value = extractKeyedValue(prefixes: ["SUMMARY:", "CLAIM_SUMMARY:", "TITLE:"], from: cleaned) {
                sawAnyRecognizedKey = true
                if let valid = nonPlaceholderValue(value) {
                    claimSummary = valid
                    activeField = .summary
                } else {
                    activeField = nil
                }
                continue
            }

            if let value = extractKeyedValue(prefixes: ["BADGE:", "VERDICT_BADGE:", "VERDICT:"], from: cleaned) {
                sawAnyRecognizedKey = true
                if let valid = nonPlaceholderValue(value) {
                    verdictBadge = valid
                    activeField = .badge
                } else {
                    activeField = nil
                }
                continue
            }

            if let value = extractKeyedValue(
                prefixes: ["WHY:", "REASONING:", "EXPLANATION:", "WHY_IT_MATTERS:", "USER_EXPLANATION:"],
                from: cleaned
            ) {
                sawAnyRecognizedKey = true
                if let valid = nonPlaceholderValue(value) {
                    reasoning = valid
                    activeField = .reasoning
                } else {
                    reasoning = nil
                    activeField = nil
                }
                continue
            }

            if let value = extractKeyedValue(prefixes: ["ASK:", "SAY:", "ASK_PROMPT:"], from: cleaned) {
                sawAnyRecognizedKey = true
                if let valid = nonPlaceholderValue(value) {
                    askPrompt = valid
                    activeField = .askPrompt
                } else {
                    askPrompt = nil
                    activeField = nil
                }
                continue
            }

            if let value = extractKeyedValue(prefixes: ["CLAIM:", "CLAIM_TO_RECORD:", "RECORD:"], from: cleaned) {
                sawAnyRecognizedKey = true
                if let valid = nonPlaceholderValue(value) {
                    claimToRecord = valid
                    activeField = .claim
                } else {
                    claimToRecord = nil
                    activeField = nil
                }
                continue
            }

            // Hold back partial trailing header keys on the last line while streaming.
            let upper = cleaned.uppercased()
            if isPartial && holdbackHeaders.contains(where: { $0.hasPrefix(upper) }) {
                continue
            }

            // Append multi-line continuation text to the currently active free-text field.
            if let field = activeField, parsedAction != .noop {
                switch field {
                case .summary:
                    claimSummary = claimSummary.isEmpty ? cleaned : "\(claimSummary) \(cleaned)"
                case .badge:
                    verdictBadge = verdictBadge.isEmpty ? cleaned : "\(verdictBadge) \(cleaned)"
                case .reasoning:
                    reasoning = (reasoning?.isEmpty ?? true) ? cleaned : "\(reasoning!) \(cleaned)"
                case .askPrompt:
                    askPrompt = (askPrompt?.isEmpty ?? true) ? cleaned : "\(askPrompt!) \(cleaned)"
                case .claim:
                    claimToRecord = (claimToRecord?.isEmpty ?? true) ? cleaned : "\(claimToRecord!) \(cleaned)"
                }
            }
        }

        guard sawAnyRecognizedKey else {
            return nil
        }

        if sawInvalidAction && parsedAction == nil {
            return nil
        }

        if parsedAction == .noop {
            return StreamingCoachCallout(
                action: .noop,
                severity: .low,
                claimSummary: "",
                verdictBadge: "",
                reasoning: nil,
                askPrompt: nil,
                claimToRecord: claimToRecord,
                visualMark: AdvocateVisualMark.none,
                isNoop: true,
                isPartial: isPartial
            )
        }

        let resolvedAction = parsedAction ?? .verify
        let resolvedSeverity: AdvocateSeverity
        if let parsedSeverity {
            resolvedSeverity = parsedSeverity
        } else {
            switch resolvedAction {
            case .caution, .contradiction, .answer:
                resolvedSeverity = .medium
            case .noop, .support, .verify:
                resolvedSeverity = .low
            }
        }
        let resolvedMark = parsedVisualMark ?? AdvocateVisualMark.defaultMark(for: resolvedAction)

        let callout = StreamingCoachCallout(
            action: resolvedAction,
            severity: resolvedSeverity,
            claimSummary: claimSummary,
            verdictBadge: verdictBadge,
            reasoning: reasoning,
            askPrompt: askPrompt,
            claimToRecord: claimToRecord,
            visualMark: resolvedMark,
            isNoop: false,
            isPartial: isPartial
        )
        return callout.hasRenderableContent ? callout : nil
    }

    private static func stripCodeFences(_ text: String) -> String {
        let lines = text.components(separatedBy: .newlines)
        let filtered = lines.filter { line in
            !line.trimmingCharacters(in: .whitespaces).hasPrefix("```")
        }
        return filtered.joined(separator: "\n")
    }

    private static func cleanKeyLine(_ line: String) -> String {
        let strippedBold = line
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Strip optional leading bullet only when it prefixes a recognized key.
        if strippedBold.hasPrefix("- ") || strippedBold.hasPrefix("* ") {
            let candidate = String(strippedBold.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
            if hasRecognizedKeyPrefix(candidate) {
                return candidate
            }
        } else if strippedBold.hasPrefix("•") {
            let candidate = String(strippedBold.dropFirst(1)).trimmingCharacters(in: .whitespacesAndNewlines)
            if hasRecognizedKeyPrefix(candidate) {
                return candidate
            }
        }
        return strippedBold
    }

    private static func hasRecognizedKeyPrefix(_ line: String) -> Bool {
        let upper = line.uppercased()
        for header in holdbackHeaders where header.hasSuffix(":") {
            if upper.hasPrefix(header) {
                return true
            }
        }
        return false
    }

    private static func extractKeyedValue(prefixes: [String], from line: String) -> String? {
        for prefix in prefixes {
            guard line.count >= prefix.count else { continue }
            let head = line.prefix(prefix.count)
            if head.caseInsensitiveCompare(prefix) == .orderedSame {
                return line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return nil
    }

    private static func nonPlaceholderValue(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let normalized = trimmed
            .trimmingCharacters(in: CharacterSet(charactersIn: ".,!?:;\"'`()[]"))
            .lowercased()
        if normalized.isEmpty
            || normalized == "none"
            || normalized == "null"
            || normalized == "-"
            || normalized == "—"
            || normalized == "n/a" {
            return nil
        }
        return trimmed
    }

    private static func normalizedEnumToken(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,!?:;\"'`()[]")))
            .lowercased()
            .replacingOccurrences(of: "-", with: "_")
            .replacingOccurrences(of: " ", with: "_")
    }

    private static func parseActionToken(_ raw: String) -> AdvocateAction? {
        let token = normalizedEnumToken(raw)
        if token == "no_op" {
            return .noop
        }
        return AdvocateAction(rawValue: token)
    }
}
