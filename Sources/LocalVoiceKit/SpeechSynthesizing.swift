//
//  SpeechSynthesizing.swift
//  LocalClicky
//
//  A tiny abstraction over "say this out loud" so the app can prefer the
//  shared loopback Speech Server (svara-tts) or on-device CPU neural voices
//  (Kokoro-82M, Piper, Bengali VITS via sherpa-onnx) and transparently fall back
//  to Apple's AVSpeechSynthesizer if needed. Everything stays local either way.
//

import Foundation
import LocalBrainKit

/// Tracks how much of a streaming response has already been spoken, so each
/// `onText` update can emit only the newly-completed sentences. `onText` is
/// called serially by the streaming client, but the lock keeps it safe even so.
public final class StreamingSpeechProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var spokenLength = 0

    public init() {}

    /// Newly-complete sentence(s) from the speakable text, or nil if none yet.
    public func advance(speakable: String) -> (text: String, newSpokenLength: Int)? {
        lock.lock(); defer { lock.unlock() }
        guard let result = SpokenTextSegmenter.nextCompleteSentences(
            speakable: speakable, alreadySpoken: spokenLength) else { return nil }
        spokenLength = result.newSpokenLength
        return result
    }

    /// Whatever is left unspoken, called once after streaming completes.
    public func remainder(speakable: String) -> String {
        lock.lock(); defer { lock.unlock() }
        let text = SpokenTextSegmenter.remainder(speakable: speakable, alreadySpoken: spokenLength)
        spokenLength = Array(speakable).count
        return text
    }
}

/// A speech clip began playing.
public struct SpeechClipStart: Sendable, Equatable {
    /// The id the caller gave `speakText(_:clipID:)`.
    public let id: Int
    /// How long after this notification the first word is heard: the silence
    /// the client put in front of the clip, or 0 when it has none. Lets the
    /// caller time something to land just before the words.
    public let audibleIn: TimeInterval
}

/// Anything that can speak text aloud, with a pollable `isPlaying` flag (the
/// transient-cursor hide loop relies on it flipping back to false when speech
/// ends).
@MainActor
public protocol SpeechSynthesizing: AnyObject {
    var isPlaying: Bool { get }
    /// Called on the main actor when a clip that was queued with a `clipID`
    /// starts playing. Not called for clips queued without an id, and never for
    /// a clip that never plays (empty text, failed synthesis, a stop).
    var onClipStart: (@MainActor (SpeechClipStart) -> Void)? { get set }
    /// Speaks `text`. May be called repeatedly to queue successive sentences;
    /// clips play back in order. Returns once the clip is synthesized and queued.
    /// `clipID` names the clip in `onClipStart`.
    func speakText(_ text: String, clipID: Int?) async throws
    func stopPlayback()
}

extension SpeechSynthesizing {
    public func speakText(_ text: String) async throws {
        try await speakText(text, clipID: nil)
    }
}

/// Coordinates TTS across user-selected local engines:
/// 1) Optional shared loopback Speech Server (`http://127.0.0.1:8301`, `svara-tts`)
/// 2) On-device CPU neural voices via `sherpa-onnx` (Kokoro-82M English, Piper English, Bengali VITS)
/// 3) Apple's built-in `AVSpeechSynthesizer` fallback
///
/// Honors `ttsPreference` and `activeBackend`: when pinned to `.onDeviceCPU` or `.appleBuiltIn`,
/// or when `.auto` runs under `.piMaple`, `127.0.0.1:8301` is NEVER contacted (zero Mac Studio GPU load).
@MainActor
public final class SpeechSynthesisCoordinator: SpeechSynthesizing {
    public var activeBackend: InferenceBackend = .studioBroker
    public var ttsPreference: VoiceTTSPreference = .auto
    public var speechServerURL: URL = LocalSpeechServerClient.defaultBaseURL {
        didSet {
            guard speechServerURL != oldValue else { return }
            speechServerClient = LocalSpeechServerClient(baseURL: speechServerURL)
            speechServerRetryAfter = nil
            updateSpeechServerHealth(false)
        }
    }

    private static let speechServerRetryCooldownSeconds: TimeInterval = 30.0
    private var speechServerClient: LocalSpeechServerClient
    private var lastSpeechServerHealthy = false
    private var speechServerRetryAfter: Date? = nil
    private var speechServerGeneration: UInt64 = 0
    private let serverAudioQueue = SequentialWAVAudioPlayer()

    /// Called on the main actor whenever `isSpeechServerHealthy` transitions between
    /// healthy and unhealthy (e.g. transient server error or post-cooldown recovery).
    public var onSpeechServerHealthChanged: (@MainActor (Bool) -> Void)?

    private var kokoroEnglish: PiperSpeechSynthesisClient?
    private var neural: PiperSpeechSynthesisClient?
    private var bengaliNeural: PiperSpeechSynthesisClient?
    private let fallback: AppleSpeechSynthesisClient

    private var hasDisabledKokoroEnglish = false
    private var consecutiveKokoroFailures = 0
    private var hasDisabledNeuralVoice = false
    private var consecutiveNeuralFailures = 0
    private var hasDisabledBengaliNeuralVoice = false
    private var consecutiveBengaliNeuralFailures = 0
    /// Only give up on a neural voice for the rest of the session after this
    /// many *consecutive* failures. A single slow or stalled synthesis — e.g. the
    /// one-time graph warm-up cost on the very first utterance, or a momentary CPU
    /// spike — must not be enough to lose the good-sounding voice for good.
    private let neuralFailureToleranceBeforeFallback = 3

    /// True when the last health probe of the loopback Speech Server succeeded.
    public var isSpeechServerHealthy: Bool { lastSpeechServerHealthy }

    /// Probes the loopback Speech Server (`GET /health`) and caches the result.
    /// On failure, enters a 30-second cooldown before subsequent utterances re-probe.
    @discardableResult
    public func refreshSpeechServerHealth() async -> Bool {
        let healthy = await speechServerClient.checkHealth(timeoutSeconds: 0.5) != nil
        if healthy {
            speechServerRetryAfter = nil
        } else {
            speechServerRetryAfter = Date().addingTimeInterval(Self.speechServerRetryCooldownSeconds)
        }
        updateSpeechServerHealth(healthy)
        return healthy
    }

    private func updateSpeechServerHealth(_ healthy: Bool) {
        let changed = (lastSpeechServerHealthy != healthy)
        lastSpeechServerHealthy = healthy
        if changed {
            onSpeechServerHealthChanged?(healthy)
        }
    }

    /// True if a neural voice (Speech Server, Kokoro-82M, or Piper) is active for English.
    public var isUsingNeuralVoice: Bool {
        let effective = ttsPreference.effectivePreference(activeBackend: activeBackend)
        if effective == .appleBuiltIn {
            return false
        }
        if ttsPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend) && lastSpeechServerHealthy {
            return true
        }
        return (kokoroEnglish != nil && !hasDisabledKokoroEnglish)
            || (neural != nil && !hasDisabledNeuralVoice)
    }

    /// True if at least one local Bengali voice (Speech Server when allowed & healthy,
    /// sherpa-onnx Bengali VITS, or installed Apple Bengali voice) is currently available.
    public var hasBengaliVoice: Bool {
        let effective = ttsPreference.effectivePreference(activeBackend: activeBackend)
        if effective == .appleBuiltIn {
            return AppleSpeechSynthesisClient.hasInstalledBengaliVoice
        }
        if ttsPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend) && lastSpeechServerHealthy {
            return true
        }
        return (bengaliNeural != nil && !hasDisabledBengaliNeuralVoice)
            || AppleSpeechSynthesisClient.hasInstalledBengaliVoice
    }

    /// Human-readable status of the active English voice for settings/panel display.
    public var activeEnglishVoiceDescription: String {
        let effective = ttsPreference.effectivePreference(activeBackend: activeBackend)
        if effective == .appleBuiltIn {
            return "Apple Voice"
        }
        if ttsPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend) && lastSpeechServerHealthy {
            return "Studio Speech Server (svara-tts)"
        }
        if kokoroEnglish != nil && !hasDisabledKokoroEnglish {
            return "Kokoro-82M (CPU)"
        }
        if neural != nil && !hasDisabledNeuralVoice {
            return "Piper Ryan (CPU)"
        }
        return "Apple Voice"
    }

    /// Human-readable status of the Bengali voice for settings/panel display.
    public var bengaliVoiceDescription: String {
        let effective = ttsPreference.effectivePreference(activeBackend: activeBackend)
        if effective == .appleBuiltIn {
            return AppleSpeechSynthesisClient.hasInstalledBengaliVoice ? "Apple Voice" : "Not installed"
        }
        if ttsPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend) && lastSpeechServerHealthy {
            return "Studio Speech Server (svara-tts)"
        }
        if bengaliNeural != nil && !hasDisabledBengaliNeuralVoice {
            return "Bengali VITS (CPU)"
        }
        if AppleSpeechSynthesisClient.hasInstalledBengaliVoice {
            return "Apple Voice"
        }
        return "Not installed"
    }

    /// Called when an utterance needs a language with no installed local voice
    /// (e.g. Bengali when neither the Speech Server, sherpa-onnx Bengali model,
    /// nor an Apple Bengali voice is available), so the UI can show the text visibly
    /// instead of going silent.
    public var onMissingVoiceForLanguage: (@MainActor (SpokenLanguage, String) -> Void)?

    public init() {
        speechServerClient = LocalSpeechServerClient(baseURL: LocalSpeechServerClient.defaultBaseURL)
        kokoroEnglish = PiperSpeechSynthesisClient.makeKokoroEnglish()
        neural = PiperSpeechSynthesisClient.make()
        bengaliNeural = PiperSpeechSynthesisClient.makeBengali()
        fallback = AppleSpeechSynthesisClient()

        if kokoroEnglish != nil {
            print("🔊 Using Kokoro-82M neural voice (CPU, via sherpa-onnx).")
        } else if neural != nil {
            print("🔊 Using Piper neural voice (en_US-ryan, via sherpa-onnx).")
        } else {
            print("⚠️ On-device neural English voice unavailable — using Apple voice fallback.")
        }
        if bengaliNeural != nil {
            print("🔊 Using Bengali neural voice (via sherpa-onnx).")
        } else if AppleSpeechSynthesisClient.hasInstalledBengaliVoice {
            print("🔊 Bengali neural voice not installed — using Apple Bengali voice.")
        }
    }

    public var isPlaying: Bool {
        serverAudioQueue.isPlaying
            || (kokoroEnglish?.isPlaying ?? false)
            || (neural?.isPlaying ?? false)
            || (bengaliNeural?.isPlaying ?? false)
            || fallback.isPlaying
    }

    /// Forwarded to all voices, so a clip's start is reported whichever one
    /// speaks it.
    public var onClipStart: (@MainActor (SpeechClipStart) -> Void)? {
        didSet {
            serverAudioQueue.onClipStart = onClipStart
            kokoroEnglish?.onClipStart = onClipStart
            neural?.onClipStart = onClipStart
            bengaliNeural?.onClipStart = onClipStart
            fallback.onClipStart = onClipStart
        }
    }

    /// Re-scans disk for optional neural voices (Kokoro-82M English and Bengali
    /// sherpa-onnx VITS) without restarting the app.
    public func reloadOptionalVoices() {
        if kokoroEnglish == nil, let loaded = PiperSpeechSynthesisClient.makeKokoroEnglish() {
            loaded.onClipStart = onClipStart
            kokoroEnglish = loaded
            hasDisabledKokoroEnglish = false
            consecutiveKokoroFailures = 0
            print("🔊 Loaded Kokoro-82M English voice (via sherpa-onnx).")
        }
        if bengaliNeural == nil, let loaded = PiperSpeechSynthesisClient.makeBengali() {
            loaded.onClipStart = onClipStart
            bengaliNeural = loaded
            hasDisabledBengaliNeuralVoice = false
            consecutiveBengaliNeuralFailures = 0
            print("🔊 Loaded Bengali neural voice (via sherpa-onnx).")
        }
    }

    public func speakText(_ text: String, clipID: Int?) async throws {
        try Task.checkCancellation()
        let cleaned = SpokenTextSanitizer.sanitize(text)
        guard !cleaned.isEmpty else { return }

        let language = SpokenLanguageDetector.detectSpeechLanguage(of: cleaned)
        let effective = ttsPreference.effectivePreference(activeBackend: activeBackend)

        // Explicit Apple Built-In preference: skip Speech Server and CPU neural voices.
        if effective == .appleBuiltIn {
            try await speakWithAppleFallback(cleaned: cleaned, language: language, clipID: clipID)
            return
        }

        // Studio Speech Server (loopback 127.0.0.1:8301 svara-tts) when allowed & healthy
        // (or when a previous transient-failure cooldown has elapsed).
        let allowsServer = ttsPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend)
        if allowsServer {
            var serverReady = lastSpeechServerHealthy
            if !serverReady, let retryAfter = speechServerRetryAfter, Date() >= retryAfter {
                serverReady = await refreshSpeechServerHealth()
                try Task.checkCancellation()
            }
            if serverReady {
                let handled = try await trySpeakViaSpeechServer(
                    cleaned: cleaned,
                    language: language,
                    clipID: clipID
                )
                if handled {
                    return
                }
            }
        }

        // On-device CPU neural (sherpa-onnx) -> Apple Voice fallback.
        // When effective == .onDeviceCPU (including `.auto` in Maple mode), 127.0.0.1:8301 is never contacted.
        try await speakOnDevice(cleaned: cleaned, language: language, clipID: clipID)
    }

    // MARK: - Studio Speech Server (loopback WAV)

    private func trySpeakViaSpeechServer(
        cleaned: String,
        language: SpokenLanguage,
        clipID: Int?
    ) async throws -> Bool {
        try Task.checkCancellation()
        await drainLocalVoicesIfPlaying(maxSeconds: 8)
        try Task.checkCancellation()

        let chunks = SpokenTextSanitizer.chunkForSynthesis(cleaned)
        guard !chunks.isEmpty else { return true }

        let generation = speechServerGeneration
        let voice = LocalSpeechServerClient.recommendedVoice(for: language)

        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            guard generation == speechServerGeneration else { throw CancellationError() }

            do {
                let wav = try await speechServerClient.synthesizeSpeech(
                    text: chunk,
                    voice: voice,
                    responseFormat: "wav",
                    timeoutSeconds: 8.0
                )
                try Task.checkCancellation()
                guard generation == speechServerGeneration else { throw CancellationError() }

                let chunkClipID = (index == 0) ? clipID : nil
                guard playWAVData(wav, clipID: chunkClipID) else {
                    throw SpeechSynthesisError.serverPlaybackFailed
                }
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                speechServerRetryAfter = Date().addingTimeInterval(Self.speechServerRetryCooldownSeconds)
                updateSpeechServerHealth(false)
                print("⚠️ Studio Speech Server TTS failed (\(error)); cooling down for \(Int(Self.speechServerRetryCooldownSeconds))s and falling back to on-device voice.")
                if index == 0 {
                    // Nothing queued yet — let the caller speak the entire utterance on-device.
                    return false
                }
                // Earlier chunks were already queued on the server player; speak only the remaining chunks on-device.
                await waitForServerPlaybackToDrain(maxSeconds: 8)
                try Task.checkCancellation()
                let remainder = chunks[index...].joined(separator: " ")
                let remainderCleaned = SpokenTextSanitizer.sanitize(remainder)
                if !remainderCleaned.isEmpty {
                    try await speakOnDevice(
                        cleaned: remainderCleaned,
                        language: language,
                        clipID: nil
                    )
                }
                return true
            }
        }
        return true
    }

    @discardableResult
    private func playWAVData(_ wav: Data, clipID: Int?) -> Bool {
        serverAudioQueue.enqueue(wav: wav, clipID: clipID)
    }

    // MARK: - On-device CPU neural & Apple fallback

    private func speakOnDevice(
        cleaned: String,
        language: SpokenLanguage,
        clipID: Int?
    ) async throws {
        if serverAudioQueue.isPlaying {
            await waitForServerPlaybackToDrain(maxSeconds: 8)
            try Task.checkCancellation()
        }
        switch language {
        case .bengali:
            try await speakBengaliText(cleaned, clipID: clipID)
        case .english:
            try await speakEnglishText(cleaned, clipID: clipID)
        }
    }

    private func speakWithAppleFallback(
        cleaned: String,
        language: SpokenLanguage,
        clipID: Int?
    ) async throws {
        if serverAudioQueue.isPlaying {
            await waitForServerPlaybackToDrain(maxSeconds: 8)
            try Task.checkCancellation()
        }
        await drainLocalVoicesIfPlaying(maxSeconds: 8)
        try Task.checkCancellation()

        switch language {
        case .bengali:
            if AppleSpeechSynthesisClient.hasInstalledBengaliVoice {
                try await fallback.speakText(cleaned, clipID: clipID)
            } else {
                onMissingVoiceForLanguage?(.bengali, cleaned)
            }
        case .english:
            try await fallback.speakText(cleaned, clipID: clipID)
        }
    }

    private func speakBengaliText(_ cleaned: String, clipID: Int?) async throws {
        if let bengaliNeural, !hasDisabledBengaliNeuralVoice {
            await drainEnglishNeuralIfPlaying(maxSeconds: 8)
            try Task.checkCancellation()
            do {
                try await speakWithNeuralTimeout(bengaliNeural, text: cleaned, clipID: clipID)
                consecutiveBengaliNeuralFailures = 0
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let previousBengaliNeural = bengaliNeural
                consecutiveBengaliNeuralFailures += 1
                if consecutiveBengaliNeuralFailures >= neuralFailureToleranceBeforeFallback {
                    print("⚠️ Bengali neural TTS failed \(consecutiveBengaliNeuralFailures)× in a row (\(error)); disabling Bengali neural voice for the rest of this session.")
                    self.bengaliNeural = nil
                    hasDisabledBengaliNeuralVoice = true
                } else {
                    print("⚠️ Bengali neural TTS hiccup #\(consecutiveBengaliNeuralFailures) (\(error)); falling back for this line.")
                }
                await waitForNeuralPlaybackToDrain(previousBengaliNeural, maxSeconds: 8)
                try Task.checkCancellation()
            }
        }

        if AppleSpeechSynthesisClient.hasInstalledBengaliVoice {
            await drainEnglishNeuralIfPlaying(maxSeconds: 8)
            try Task.checkCancellation()
            if let bengaliNeural, bengaliNeural.isPlaying {
                await waitForNeuralPlaybackToDrain(bengaliNeural, maxSeconds: 8)
                try Task.checkCancellation()
            }
            try await fallback.speakText(cleaned, clipID: clipID)
        } else {
            onMissingVoiceForLanguage?(.bengali, cleaned)
        }
    }

    private func speakEnglishText(_ cleaned: String, clipID: Int?) async throws {
        if let bengaliNeural, bengaliNeural.isPlaying {
            await waitForNeuralPlaybackToDrain(bengaliNeural, maxSeconds: 8)
            try Task.checkCancellation()
        }

        // Prefer Kokoro-82M (CPU) when installed and healthy.
        if let kokoroEnglish, !hasDisabledKokoroEnglish {
            if let neural, neural.isPlaying {
                await waitForNeuralPlaybackToDrain(neural, maxSeconds: 8)
                try Task.checkCancellation()
            }
            do {
                try await speakWithNeuralTimeout(kokoroEnglish, text: cleaned, clipID: clipID)
                consecutiveKokoroFailures = 0
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                let previousKokoro = kokoroEnglish
                consecutiveKokoroFailures += 1
                if consecutiveKokoroFailures >= neuralFailureToleranceBeforeFallback {
                    print("⚠️ Kokoro-82M TTS failed \(consecutiveKokoroFailures)× in a row (\(error)); disabling Kokoro for the rest of this session.")
                    self.kokoroEnglish = nil
                    hasDisabledKokoroEnglish = true
                } else {
                    print("⚠️ Kokoro-82M TTS hiccup #\(consecutiveKokoroFailures) (\(error)); falling back for this line.")
                }
                await waitForNeuralPlaybackToDrain(previousKokoro, maxSeconds: 8)
                try Task.checkCancellation()
            }
        }

        if let neural, !hasDisabledNeuralVoice {
            do {
                try await speakWithNeuralTimeout(neural, text: cleaned, clipID: clipID)
                consecutiveNeuralFailures = 0
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                // Neural synthesis hiccuped or stalled on THIS line — speak just
                // this one with the Apple voice so we never go silent, but keep the
                // neural voice for the next line. Crucially we do NOT stop neural
                // playback here: the failed line never got synthesized/enqueued, so
                // the earlier neural clips are still good and must finish — calling
                // stopPlayback would wipe the whole queue and cut the answer off
                // mid-sentence. Only after several consecutive failures (a genuinely
                // broken path) do we switch away for the rest of this session.
                let previousNeural = neural
                consecutiveNeuralFailures += 1
                if consecutiveNeuralFailures >= neuralFailureToleranceBeforeFallback {
                    print("⚠️ Neural TTS failed \(consecutiveNeuralFailures)× in a row (\(error)); using the Apple voice for the rest of this session.")
                    self.neural = nil
                    hasDisabledNeuralVoice = true
                } else {
                    print("⚠️ Neural TTS hiccup #\(consecutiveNeuralFailures) (\(error)); speaking this line with the Apple voice.")
                }
                // Let any already-queued neural clips finish before the Apple voice
                // speaks this line, so the two never overlap and order is preserved.
                await waitForNeuralPlaybackToDrain(previousNeural, maxSeconds: 8)
            }
        }
        try await fallback.speakText(cleaned, clipID: clipID)
    }

    private func drainEnglishNeuralIfPlaying(maxSeconds: Double) async {
        if let kokoroEnglish, kokoroEnglish.isPlaying {
            await waitForNeuralPlaybackToDrain(kokoroEnglish, maxSeconds: maxSeconds)
        }
        if let neural, neural.isPlaying {
            await waitForNeuralPlaybackToDrain(neural, maxSeconds: maxSeconds)
        }
    }

    private func drainLocalVoicesIfPlaying(maxSeconds: Double) async {
        await drainEnglishNeuralIfPlaying(maxSeconds: maxSeconds)
        if let bengaliNeural, bengaliNeural.isPlaying {
            await waitForNeuralPlaybackToDrain(bengaliNeural, maxSeconds: maxSeconds)
        }
    }

    private func waitForServerPlaybackToDrain(maxSeconds: Double) async {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while serverAudioQueue.isPlaying && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
    }

    /// Waits (capped) until the neural voice isn't actively playing, so a fallback
    /// or cross-language line doesn't overlap neural clips that are still draining.
    private func waitForNeuralPlaybackToDrain(_ client: PiperSpeechSynthesisClient, maxSeconds: Double) async {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while client.isPlaying && Date() < deadline {
            try? await Task.sleep(nanoseconds: 100_000_000)
            if Task.isCancelled { return }
        }
    }

    private func speakWithNeuralTimeout(_ neural: PiperSpeechSynthesisClient, text: String, clipID: Int?) async throws {
        // The timeout budget scales with how much text we're synthesizing and is
        // generous enough to absorb the one-time graph warm-up on the first
        // utterance. Real synthesis runs ~20× faster than real time on Apple
        // silicon, so this only ever trips on a genuine stall — not on normal
        // (even cold) use, which is what used to wrongly drop us to the Apple voice.
        let timeoutSeconds = min(20.0, 6.0 + Double(text.count) * 0.05)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                try await neural.speakText(text, clipID: clipID)
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                throw SpeechSynthesisError.neuralTimedOut
            }

            do {
                _ = try await group.next()
                group.cancelAll()
            } catch {
                group.cancelAll()
                throw error
            }
        }
    }

    public func stopPlayback() {
        speechServerGeneration &+= 1
        serverAudioQueue.stopPlayback()
        kokoroEnglish?.stopPlayback()
        neural?.stopPlayback()
        bengaliNeural?.stopPlayback()
        fallback.stopPlayback()
    }

    /// Pays the one-time graph warm-up for the preferred on-device English neural
    /// voice so the first real answer speaks instantly; Bengali warms up lazily.
    public func warmUp() {
        guard ttsPreference.effectivePreference(activeBackend: activeBackend) != .appleBuiltIn else { return }
        if let kokoroEnglish, !hasDisabledKokoroEnglish {
            kokoroEnglish.warmUp()
        } else {
            neural?.warmUp()
        }
    }

    public enum SpeechSynthesisError: Error {
        case neuralTimedOut
        case serverPlaybackFailed
    }
}
