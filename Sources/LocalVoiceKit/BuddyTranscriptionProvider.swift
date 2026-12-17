//
//  BuddyTranscriptionProvider.swift
//  LocalClicky
//
//  Shared protocol surface for voice transcription backends. LocalClicky only
//  uses on-device recognizers (Apple's on-device Speech framework and optional
//  on-device Whisper via sherpa-onnx), so push-to-talk transcription runs
//  entirely on the Mac with no network and no cloud transcription service.
//

import AVFoundation
import Foundation
import LocalBrainKit

public protocol BuddyStreamingTranscriptionSession: AnyObject {
    var finalTranscriptFallbackDelaySeconds: TimeInterval { get }
    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer)
    func requestFinalTranscript()
    func cancel()
}

public protocol BuddyTranscriptionProvider {
    var displayName: String { get }
    var requiresSpeechRecognitionPermission: Bool { get }
    var isConfigured: Bool { get }
    var unavailableExplanation: String? { get }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession
}

public enum BuddyTranscriptionProviderFactory {
    /// Selects the local speech-to-text backend for `mode`, user `sttPreference`, and `activeBackend`.
    /// There is no cloud transcription backend — nothing you say ever leaves the machine.
    public static func makeProvider(
        for mode: SpokenLanguageMode,
        sttPreference: VoiceSTTPreference,
        activeBackend: InferenceBackend = .studioBroker,
        speechServerURL: URL = LocalSpeechServerClient.defaultBaseURL
    ) -> any BuddyTranscriptionProvider {
        let effective = sttPreference.effectivePreference(activeBackend: activeBackend)
        let provider: any BuddyTranscriptionProvider

        // English-first fast path: in Auto STT + English mode, prefer streaming on-device
        // Apple Speech (Neural Engine, live partials for SpeculativeIntentRouter, 0 ms
        // post-release CPU Whisper wait, 0% Studio load) across Local, Maple, and Hybrid.
        // Bengali / Auto (EN + বাংলা) or explicit Speech Server / Whisper CPU picks still
        // use Whisper / Speech Server seamlessly.
        if sttPreference == .auto && mode == .english {
            provider = AppleSpeechTranscriptionProvider()
        } else {
            switch effective {
            case .appleBuiltIn:
                provider = AppleSpeechTranscriptionProvider()
            case .onDeviceCPU:
                if SherpaWhisperTranscriptionProvider.isModelInstalled {
                    let whisper = SherpaWhisperTranscriptionProvider.shared
                    whisper.languageHint = mode.whisperLanguageHint
                    provider = whisper
                } else {
                    provider = AppleSpeechTranscriptionProvider()
                }
            case .speechServer, .auto:
                let localFallback: any BuddyTranscriptionProvider = makeLocalFallback(for: mode)
                provider = LocalSpeechServerTranscriptionProvider(
                    baseURL: speechServerURL,
                    languageHint: mode.whisperLanguageHint,
                    fallbackProvider: localFallback
                )
            }
        }

        print("🎙️ Transcription: using \(provider.displayName) (pref: \(sttPreference.rawValue), effective: \(effective.rawValue), backend: \(activeBackend.rawValue), mode: \(mode.rawValue))")
        return provider
    }

    private static func makeLocalFallback(for mode: SpokenLanguageMode) -> any BuddyTranscriptionProvider {
        switch mode {
        case .english:
            return AppleSpeechTranscriptionProvider()
        case .auto, .bengali:
            if SherpaWhisperTranscriptionProvider.isModelInstalled {
                let whisper = SherpaWhisperTranscriptionProvider.shared
                whisper.languageHint = mode.whisperLanguageHint
                return whisper
            } else {
                return AppleSpeechTranscriptionProvider()
            }
        }
    }
}
