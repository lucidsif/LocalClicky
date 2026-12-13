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

protocol BuddyStreamingTranscriptionSession: AnyObject {
    var finalTranscriptFallbackDelaySeconds: TimeInterval { get }
    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer)
    func requestFinalTranscript()
    func cancel()
}

protocol BuddyTranscriptionProvider {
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

enum BuddyTranscriptionProviderFactory {
    /// Selects the local speech-to-text backend for `mode`, user `sttPreference`, and `activeBackend`.
    /// There is no cloud transcription backend — nothing you say ever leaves the machine.
    static func makeProvider(
        for mode: SpokenLanguageMode,
        sttPreference: VoiceSTTPreference,
        activeBackend: InferenceBackend = .studioBroker,
        speechServerURL: URL = LocalSpeechServerClient.defaultBaseURL
    ) -> any BuddyTranscriptionProvider {
        let localFallback: any BuddyTranscriptionProvider = makeLocalFallback(for: mode)
        let effective = sttPreference.effectivePreference(activeBackend: activeBackend)
        let provider: any BuddyTranscriptionProvider

        switch effective {
        case .appleBuiltIn:
            provider = AppleSpeechTranscriptionProvider()
        case .onDeviceCPU:
            if SherpaWhisperTranscriptionProvider.isModelInstalled {
                provider = SherpaWhisperTranscriptionProvider(languageHint: mode.whisperLanguageHint)
            } else {
                provider = AppleSpeechTranscriptionProvider()
            }
        case .speechServer:
            provider = LocalSpeechServerTranscriptionProvider(
                baseURL: speechServerURL,
                languageHint: mode.whisperLanguageHint,
                fallbackProvider: localFallback
            )
        case .auto:
            provider = LocalSpeechServerTranscriptionProvider(
                baseURL: speechServerURL,
                languageHint: mode.whisperLanguageHint,
                fallbackProvider: localFallback
            )
        }

        print("🎙️ Transcription: using \(provider.displayName) (pref: \(sttPreference.rawValue), effective: \(effective.rawValue), backend: \(activeBackend.rawValue), mode: \(mode.rawValue))")
        return provider
    }

    /// Selects the local speech-to-text backend for `mode` using `.auto` preference.
    static func makeProvider(for mode: SpokenLanguageMode) -> any BuddyTranscriptionProvider {
        makeProvider(for: mode, sttPreference: .auto, activeBackend: ModelPreferences.activeBackend)
    }

    static func makeDefaultProvider() -> any BuddyTranscriptionProvider {
        makeProvider(
            for: ModelPreferences.spokenLanguageMode,
            sttPreference: ModelPreferences.voiceSTTPreference,
            activeBackend: ModelPreferences.activeBackend,
            speechServerURL: ModelPreferences.resolvedSpeechServerURL
        )
    }

    private static func makeLocalFallback(for mode: SpokenLanguageMode) -> any BuddyTranscriptionProvider {
        switch mode {
        case .english:
            return AppleSpeechTranscriptionProvider()
        case .auto, .bengali:
            if SherpaWhisperTranscriptionProvider.isModelInstalled {
                return SherpaWhisperTranscriptionProvider(languageHint: mode.whisperLanguageHint)
            } else {
                return AppleSpeechTranscriptionProvider()
            }
        }
    }
}
