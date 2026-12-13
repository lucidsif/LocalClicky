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

/// User-configured context brief guiding the silent Conversational Advocate.
public struct AdvocateBrief: Equatable, Codable, Sendable {
    public var counterparty: String
    public var goal: String
    public var backgroundNotes: String
    public var calloutLanguage: SpokenLanguageMode
    public var preset: AdvocatePreset

    public init(
        counterparty: String = "",
        goal: String = "",
        backgroundNotes: String = "",
        calloutLanguage: SpokenLanguageMode = .auto,
        preset: AdvocatePreset = .custom
    ) {
        self.counterparty = counterparty
        self.goal = goal
        self.backgroundNotes = backgroundNotes
        self.calloutLanguage = calloutLanguage
        self.preset = preset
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

    public init(
        action: AdvocateAction,
        severity: AdvocateSeverity,
        claimSummary: String,
        verdictBadge: String,
        askPrompt: String? = nil,
        visualMark: AdvocateVisualMark? = nil,
        claimToRecord: String? = nil
    ) {
        self.action = action
        self.severity = severity
        self.claimSummary = claimSummary
        self.verdictBadge = verdictBadge
        self.askPrompt = askPrompt
        self.visualMark = visualMark ?? AdvocateVisualMark.defaultMark(for: action)
        self.claimToRecord = claimToRecord
    }

    enum CodingKeys: String, CodingKey {
        case action
        case severity
        case claimSummary = "claim_summary"
        case verdictBadge = "verdict_badge"
        case askPrompt = "ask_prompt"
        case visualMark = "visual_mark"
        case claimToRecord = "claim_to_record"
    }
}

/// One transcribed utterance in the live conversation rolling window.
public struct AdvocateTranscriptTurn: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let timestamp: Date
    public let speakerLabel: String
    public let text: String
    public let language: SpokenLanguage

    public init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        speakerLabel: String = "speaker",
        text: String,
        language: SpokenLanguage? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.speakerLabel = speakerLabel
        self.text = text
        self.language = language ?? SpokenLanguageDetector.detectSpeechLanguage(of: text)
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
    private static let whisperArtifactRegex = try! NSRegularExpression(
        pattern: #"(?i)(?:\[\s*(?:blank_audio|silence|music|inaudible|noise|applause|laughter|crosstalk|cough|sigh)\s*\]|\(\s*(?:blank_audio|blank audio|silence|music|inaudible|noise|applause|laughter|crosstalk|cough|sigh)\s*\))"#,
        options: []
    )

    private static let backchannelPhrases: Set<String> = Set([
        // English backchannels & greetings
        "yeah", "yes", "yep", "yup", "no", "nope", "ok", "okay", "k",
        "right", "alright", "all right", "mm", "mmm", "mm-hm", "mmhm", "mhm",
        "uh-huh", "uhhuh", "uh huh", "huh", "hmm", "hm", "sure", "got it",
        "i see", "see", "thanks", "thank you", "hello", "hi", "hey", "bye",
        "goodbye", "great", "cool", "nice", "fine", "wow", "really",
        "exactly", "totally", "agreed", "makes sense", "sounds good",
        "no problem", "of course",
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

    /// Returns `true` only when `transcript` contains enough substantive new
    /// signal to justify an advocate LLM evaluation.
    public static func shouldEvaluate(
        _ transcript: String,
        previousEvaluatedText: String? = nil
    ) -> Bool {
        let strippedArtifacts = stripWhisperArtifacts(transcript)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !strippedArtifacts.isEmpty else { return false }

        let normalized = normalizeForComparison(strippedArtifacts)
        guard !normalized.isEmpty else { return false }

        // Reject pure backchannels / greetings (exact phrase or all-backchannel sequence).
        if backchannelPhrases.contains(normalized) {
            return false
        }

        // Reject near-duplicates of the previously evaluated utterance.
        if let previousEvaluatedText {
            let prevNormalized = normalizeForComparison(stripWhisperArtifacts(previousEvaluatedText))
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
        if contentWords.count >= 4 {
            return true
        }
        if hasStrongCue && contentWords.count >= 3 {
            return true
        }
        return false
    }

    // MARK: - Private helpers

    private static func stripWhisperArtifacts(_ text: String) -> String {
        let range = NSRange(text.startIndex..., in: text)
        return whisperArtifactRegex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: " ")
    }

    private static func normalizeForComparison(_ text: String) -> String {
        let precomposed = text.precomposedStringWithCanonicalMapping.lowercased()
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
    public static let maxActiveCallouts = 3
    public static let visualCooldownSeconds: TimeInterval = 5.0
    public static let ephemeralCalloutLifetimeSeconds: TimeInterval = 12.0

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
    /// - Suppresses low/medium non-contradiction callouts during the 5-second visual cooldown.
    /// - Pins `.high` severity, `.caution`, and `.contradiction` callouts; expires ephemeral
    ///   callouts after 12 seconds; caps active callouts at 3 while preserving pinned
    ///   high-severity cards over older low-severity ones.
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

        let bypassesCooldown = (evaluation.severity == .high || evaluation.action == .contradiction)
        if let lastTimestamp = lastCalloutTimestamp,
           now.timeIntervalSince(lastTimestamp) < Self.visualCooldownSeconds,
           !bypassesCooldown {
            return nil
        }

        let isPinned = (evaluation.severity == .high
            || evaluation.action == .caution
            || evaluation.action == .contradiction)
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
        latestUtterance: String
    ) -> [InferenceChatMessage] {
        let language = effectiveCalloutLanguage(brief: state.brief, latestUtterance: latestUtterance)
        let systemPrompt = buildSystemPrompt(language: language)
        let userPrompt = buildUserPrompt(state: state, latestUtterance: latestUtterance)
        return [
            .system(systemPrompt),
            .user(userPrompt),
        ]
    }

    // MARK: - Private prompt builders

    private static func buildSystemPrompt(language: SpokenLanguage) -> String {
        let languageDirective: String
        switch language {
        case .bengali:
            languageDirective = """
            LANGUAGE: Write `claim_summary`, `verdict_badge`, and `ask_prompt` in concise, natural Bengali (বাংলা) script so the user can glance at them mid-conversation. Keep all JSON keys and enum values (`action`, `severity`, `visual_mark`) in exact lowercase English.
            """
        case .english:
            languageDirective = """
            LANGUAGE: Write `claim_summary`, `verdict_badge`, and `ask_prompt` in concise, plain English so the user can glance at them mid-conversation.
            """
        }

        return """
        You are LocalClicky's silent real-time Conversational Advocate. You listen to a live conversation and coach the user visually through compact on-screen callouts—never interrupt out loud.

        SILENCE BIAS:
        - Default heavily to `"action": "noop"` (~75% of utterances).
        - Stay silent for small talk, routine transitions, vague filler, or ordinary statements that do not affect the user's goal.
        - Trigger a callout ONLY when there is a meaningful factual/actionable claim, an unusual or unsupported recommendation, missing diagnosis or context, a pressure tactic or hidden cost, a contradiction with the Claims Ledger, or a reassuring update/confirmation of an earlier concern.

        CALIBRATION & SAFETY:
        - Never claim medical, legal, or absolute certainty. Instead give calibrated context and a practical clarifying question phrased as `"Pause & ask: ..."` (or its concise Bengali equivalent when in Bengali mode).
        - Example 1 (missing context / unusual recommendation): If a practitioner recommends an unusual treatment like blood leech therapy before taking a diagnosis or context, emit `"action": "caution"`, `"severity": "high"`, `"visual_mark": "warning_box"`, `"ask_prompt": "Pause & ask: Why recommend this before diagnosing what we're treating?"`, and record the recommendation in `"claim_to_record"`.
        - Example 2 (subsequent plausible justification): If the speaker later explains a narrow, rare-case rationale (e.g., a ~1% specific clinical scenario), update calmly with `"action": "support"` or `"verify"`, `"severity": "low"`, `"visual_mark": "checkmark"`, noting it is a rare edge case to verify rather than routine care.
        - Always check the Claims Ledger for contradictions against earlier promises, numbers, diagnoses, or conditions; emit `"action": "contradiction"` when a clear conflict occurs.
        - Even on `"action": "noop"`, populate `"claim_to_record"` with a brief factual note whenever the speaker states a concrete number, condition, promise, or recommendation worth remembering.

        \(languageDirective)

        OUTPUT FORMAT:
        Return ONLY ONE compact JSON object with NO markdown fences, NO commentary, and NO extra text:
        {"action":"noop|support|verify|caution|contradiction","severity":"low|medium|high","claim_summary":"short glanceable summary","verdict_badge":"2-4 word badge","ask_prompt":"Pause & ask: ... or null","visual_mark":"none|checkmark|underline|warning_box|question_callout","claim_to_record":"short factual note for Claims Ledger or null"}
        """
    }

    private static func buildUserPrompt(
        state: AdvocateSessionState,
        latestUtterance: String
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

        // 2. Claims Ledger
        let ledgerSlice = state.claimsLedger.suffix(AdvocateSessionState.maxClaimsLedgerItems)
        if ledgerSlice.isEmpty {
            sections.append("CLAIMS LEDGER:\n(none yet)")
        } else {
            let formattedLedger = ledgerSlice.enumerated().map { idx, claim in
                "\(idx + 1). \(claim)"
            }.joined(separator: "\n")
            sections.append("CLAIMS LEDGER:\n\(formattedLedger)")
        }

        // 3. Rolling recent turns (bounded)
        let recentTurns = state.rollingTurns.suffix(AdvocateSessionState.maxRollingTurns)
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
        sections.append("LATEST UTTERANCE:\n\(trimmedUtterance)")

        return sections.joined(separator: "\n\n")
    }
}

// MARK: - Lenient JSON Response Parser

/// Parses raw LLM output (potentially wrapped in `<think>` reasoning blocks,
/// markdown code fences, or extra prose) into a validated `AdvocateEvaluation`.
public enum AdvocateResponseParser {
    public static func parse(_ raw: String) -> AdvocateEvaluation? {
        let withoutThinking = SpokenTextSanitizer.stripThinkingBlocks(raw)
        let withoutFences = stripCodeFences(withoutThinking)
        guard let jsonSubstring = extractFirstBalancedJSONObject(in: withoutFences),
              let data = jsonSubstring.data(using: .utf8),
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
            case .caution, .contradiction:
                severity = .medium
            case .noop, .support, .verify:
                severity = .low
            }
        }

        let claimSummary = stringValue(in: object, keys: ["claim_summary", "claimSummary"]) ?? ""
        let verdictBadge = stringValue(in: object, keys: ["verdict_badge", "verdictBadge"]) ?? ""
        let askPrompt = nonEmptyStringValue(in: object, keys: ["ask_prompt", "askPrompt"])
        let claimToRecord = nonEmptyStringValue(in: object, keys: ["claim_to_record", "claimToRecord"])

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
            claimToRecord: claimToRecord
        )
    }

    // MARK: - Private helpers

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
}
