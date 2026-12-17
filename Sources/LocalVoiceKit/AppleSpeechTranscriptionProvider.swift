//
//  AppleSpeechTranscriptionProvider.swift
//  leanring-buddy
//
//  Local fallback transcription provider backed by Apple's Speech framework.
//

import AVFoundation
import Foundation
import Speech

public struct AppleSpeechTranscriptionProviderError: LocalizedError {
    public let message: String

    public var errorDescription: String? {
        message
    }
}

public final class AppleSpeechTranscriptionProvider: BuddyTranscriptionProvider {
    public let displayName = "Apple Speech"
    public let requiresSpeechRecognitionPermission = true
    public let isConfigured = true
    public let unavailableExplanation: String? = nil

    public func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        guard let speechRecognizer = Self.makeBestAvailableSpeechRecognizer() else {
            throw AppleSpeechTranscriptionProviderError(message: "dictation is not available on this mac.")
        }

        return try AppleSpeechTranscriptionSession(
            speechRecognizer: speechRecognizer,
            keyterms: keyterms,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }

    private static func makeBestAvailableSpeechRecognizer() -> SFSpeechRecognizer? {
        let preferredLocales = [
            Locale.autoupdatingCurrent,
            Locale(identifier: "en-US")
        ]

        for preferredLocale in preferredLocales {
            if let speechRecognizer = SFSpeechRecognizer(locale: preferredLocale) {
                return speechRecognizer
            }
        }

        return SFSpeechRecognizer()
    }
}

private final class AppleSpeechTranscriptionSession: NSObject, BuddyStreamingTranscriptionSession {
    /// Tight fallback grace window after `endAudio()` so sluggish `isFinal`
    /// callbacks don't stall push-to-talk submission when partial text is already ready.
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 0.55

    private static let defaultContextualStrings: [String] = [
        "Bengali", "Bangla", "LocalClicky", "Maple", "Safari", "Chrome", "YouTube", "Gmail", "Notes", "Bear"
    ]

    private let recognitionRequest: SFSpeechAudioBufferRecognitionRequest
    private var recognitionTask: SFSpeechRecognitionTask?
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let lock = NSLock()
    private var isCancelled = false
    private var latestRecognizedText = ""
    private var hasRequestedFinalTranscript = false
    private var hasDeliveredFinalTranscript = false

    init(
        speechRecognizer: SFSpeechRecognizer,
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) throws {
        self.recognitionRequest = SFSpeechAudioBufferRecognitionRequest()
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError

        super.init()

        recognitionRequest.shouldReportPartialResults = true
        recognitionRequest.taskHint = .dictation
        recognitionRequest.addsPunctuation = true
        var mergedKeyterms: [String] = []
        var seen = Set<String>()
        for term in keyterms + Self.defaultContextualStrings {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = trimmed.lowercased()
            if seen.insert(key).inserted {
                mergedKeyterms.append(trimmed)
            }
        }
        if !mergedKeyterms.isEmpty {
            recognitionRequest.contextualStrings = Array(mergedKeyterms.prefix(64))
        }

        // LocalClicky's core promise is that nothing you say leaves the machine,
        // so we ALWAYS require on-device recognition — never only "if supported."
        // The previous conditional silently let Apple's *cloud* speech servers
        // handle audio on any config where on-device wasn't available, which would
        // ship the user's microphone audio off-device. Forcing it means that on an
        // unsupported locale recognition fails locally (the dictation manager shows
        // "try again") instead of quietly leaking audio — the right trade-off for a
        // no-cloud app. On Apple-silicon macOS 14+ (en-US, our target) on-device is
        // supported, so this doesn't change the normal path.
        recognitionRequest.requiresOnDeviceRecognition = true

        recognitionTask = speechRecognizer.recognitionTask(with: recognitionRequest) { [weak self] result, error in
            self?.handleRecognitionEvent(result: result, error: error)
        }
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        lock.lock()
        let shouldAppend = !isCancelled && !hasRequestedFinalTranscript
        lock.unlock()
        guard shouldAppend else { return }
        recognitionRequest.append(audioBuffer)
    }

    func requestFinalTranscript() {
        lock.lock()
        let shouldEnd = !isCancelled && !hasRequestedFinalTranscript
        if shouldEnd {
            hasRequestedFinalTranscript = true
        }
        lock.unlock()
        guard shouldEnd else { return }
        recognitionRequest.endAudio()
    }

    func cancel() {
        lock.lock()
        let alreadyCancelled = isCancelled
        isCancelled = true
        let task = recognitionTask
        recognitionTask = nil
        lock.unlock()
        guard !alreadyCancelled else { return }
        task?.cancel()
    }

    private func handleRecognitionEvent(
        result: SFSpeechRecognitionResult?,
        error: Error?
    ) {
        var transcriptUpdate: String?
        var finalTranscriptToDeliver: String?
        var errorToDeliver: Error?

        lock.lock()
        if !isCancelled {
            if let result {
                latestRecognizedText = result.bestTranscription.formattedString
                transcriptUpdate = latestRecognizedText

                if result.isFinal {
                    if !hasDeliveredFinalTranscript {
                        hasDeliveredFinalTranscript = true
                        finalTranscriptToDeliver = latestRecognizedText
                    }
                    lock.unlock()
                    onTranscriptUpdate(transcriptUpdate!)
                    if let finalTranscriptToDeliver {
                        onFinalTranscriptReady(finalTranscriptToDeliver)
                    }
                    return
                }
            }

            if let error {
                if hasRequestedFinalTranscript && !latestRecognizedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    if !hasDeliveredFinalTranscript {
                        hasDeliveredFinalTranscript = true
                        finalTranscriptToDeliver = latestRecognizedText
                    }
                } else {
                    errorToDeliver = error
                }
            }
        }
        lock.unlock()

        if let transcriptUpdate {
            onTranscriptUpdate(transcriptUpdate)
        }
        if let finalTranscriptToDeliver {
            onFinalTranscriptReady(finalTranscriptToDeliver)
            return
        }
        if let errorToDeliver {
            onError(errorToDeliver)
        }
    }

    deinit {
        cancel()
    }
}
