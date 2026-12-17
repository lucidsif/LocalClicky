//
//  AppleSpeechSynthesisClient.swift
//  LocalClicky
//
//  On-device text-to-speech, backed by AVSpeechSynthesizer. This is the local
//  replacement for the cloud TTS in the original Clicky — the spoken answer is
//  synthesized entirely on the Mac, so the whole push-to-talk → answer → voice
//  loop works with the network off and nothing you hear was generated remotely.
//

import AVFoundation
import Foundation
import LocalBrainKit

@MainActor
public final class AppleSpeechSynthesisClient: NSObject, SpeechSynthesizing {
    /// Must stay strongly referenced for the whole utterance — if the
    /// synthesizer deallocates, speech stops and didFinish never fires.
    private let speechSynthesizer = AVSpeechSynthesizer()

    /// True from speech start until the utterance finishes or is stopped. The
    /// transient-cursor hide loop polls this, so it must reliably flip back to
    /// false when playback ends.
    public private(set) var isPlaying = false

    /// Called when an utterance queued with an id starts speaking (see SpeechSynthesizing).
    public var onClipStart: (@MainActor (SpeechClipStart) -> Void)?
    /// Clip ids of utterances that have not started yet, keyed by the utterance.
    private var pendingClipIDs: [ObjectIdentifier: Int] = [:]
    /// All utterances queued on `speechSynthesizer` that have neither finished nor been cancelled.
    private var activeUtterances: Set<ObjectIdentifier> = []

    public override init() {
        super.init()
        speechSynthesizer.delegate = self
    }

    /// True if at least one Bengali (`bn-BD` / `bn-IN`) Apple system voice is
    /// installed on this Mac.
    public static var hasInstalledBengaliVoice: Bool {
        bestAvailableVoice(for: .bengali) != nil
    }

    /// Speaks `text` with the best installed voice for the detected script
    /// (English or Bengali). Returns as soon as speech is queued (the "returns
    /// when playback starts" contract the rest of the app relies on for state
    /// transitions).
    public func speakText(_ text: String, clipID: Int?) async throws {
        try Task.checkCancellation()

        // Nothing to say — return without arming isPlaying, or the empty
        // utterance never fires didFinish and the transient-hide loop hangs.
        let cleaned = SpokenTextSanitizer.sanitize(text)
        guard !cleaned.isEmpty else { return }

        let language = SpokenLanguageDetector.detectSpeechLanguage(of: cleaned)
        guard let voice = Self.bestAvailableVoice(for: language) else { return }

        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = voice

        let key = ObjectIdentifier(utterance)
        activeUtterances.insert(key)
        if let clipID { pendingClipIDs[key] = clipID }
        isPlaying = !activeUtterances.isEmpty
        speechSynthesizer.speak(utterance)
    }

    public func stopPlayback() {
        speechSynthesizer.stopSpeaking(at: .immediate)
        pendingClipIDs.removeAll()
        activeUtterances.removeAll()
        isPlaying = false
    }

    /// Highest-quality installed voice for `language`.
    /// - For `.english`: prefers `en-US` premium, then enhanced, then the system
    ///   `en-US` default.
    /// - For `.bengali`: matches installed `bn*` voices (`bn-BD` / `bn-IN`, e.g.
    ///   macOS Piya), preferring `.premium` > `.enhanced` > `.default` and
    ///   `bn-BD` / `bn-IN` if multiple exist. Returns `nil` when no Bengali
    ///   voice is installed (never falls back to an English voice, which skips
    ///   Bengali Unicode silently).
    public static func bestAvailableVoice(for language: SpokenLanguage) -> AVSpeechSynthesisVoice? {
        switch language {
        case .english:
            let englishVoices = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language == "en-US" }
            let premiumVoice = englishVoices.first { $0.quality == .premium }
            let enhancedVoice = englishVoices.first { $0.quality == .enhanced }
            return premiumVoice ?? enhancedVoice ?? AVSpeechSynthesisVoice(language: "en-US")

        case .bengali:
            let bengaliVoices = AVSpeechSynthesisVoice.speechVoices()
                .filter { $0.language.lowercased().hasPrefix("bn") }
            guard !bengaliVoices.isEmpty else { return nil }
            return bengaliVoices.max { bengaliVoiceRank($0) < bengaliVoiceRank($1) }
        }
    }

    private static func bengaliVoiceRank(_ voice: AVSpeechSynthesisVoice) -> (Int, Int) {
        let qualityRank: Int
        switch voice.quality {
        case .premium: qualityRank = 3
        case .enhanced: qualityRank = 2
        default: qualityRank = 1
        }

        let normalizedLocale = voice.language.lowercased()
        let localeRank: Int
        if normalizedLocale == "bn-bd" {
            localeRank = 3
        } else if normalizedLocale == "bn-in" {
            localeRank = 2
        } else {
            localeRank = 1
        }
        return (qualityRank, localeRank)
    }
}

extension AppleSpeechSynthesisClient: AVSpeechSynthesizerDelegate {
    // Delegate callbacks arrive on an arbitrary queue — hop to the main actor
    // before touching isPlaying.
    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            // Spoken text starts right away, so there is no silence to report.
            guard let id = self.pendingClipIDs.removeValue(forKey: key) else { return }
            self.onClipStart?(SpeechClipStart(id: id, audibleIn: 0))
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            self.pendingClipIDs.removeValue(forKey: key)
            self.activeUtterances.remove(key)
            self.isPlaying = !self.activeUtterances.isEmpty
        }
    }

    public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        let key = ObjectIdentifier(utterance)
        Task { @MainActor in
            self.pendingClipIDs.removeValue(forKey: key)
            self.activeUtterances.remove(key)
            self.isPlaying = !self.activeUtterances.isEmpty
        }
    }
}
