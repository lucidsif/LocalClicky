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
    /// Selects the on-device speech-to-text backend for `mode`. There is no
    /// cloud transcription backend to fall back to (or leak audio to) — nothing
    /// you say ever leaves the machine.
    static func makeProvider(for mode: SpokenLanguageMode) -> any BuddyTranscriptionProvider {
        let provider: any BuddyTranscriptionProvider
        switch mode {
        case .english:
            provider = AppleSpeechTranscriptionProvider()
        case .auto, .bengali:
            if SherpaWhisperTranscriptionProvider.isModelInstalled {
                provider = SherpaWhisperTranscriptionProvider(languageHint: mode.whisperLanguageHint)
            } else {
                provider = AppleSpeechTranscriptionProvider()
            }
        }
        print("🎙️ Transcription: using \(provider.displayName) (on-device, mode: \(mode.rawValue))")
        return provider
    }

    static func makeDefaultProvider() -> any BuddyTranscriptionProvider {
        makeProvider(for: ModelPreferences.spokenLanguageMode)
    }
}
