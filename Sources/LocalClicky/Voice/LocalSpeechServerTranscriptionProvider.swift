//
//  LocalSpeechServerTranscriptionProvider.swift
//  LocalClicky
//
//  Loopback-only speech-to-text provider backed by the shared Mac Studio
//  speech sidecar (`http://127.0.0.1:8301/v1/audio/transcriptions`).
//  Checks `/health` in <=350 ms on push-to-talk press and delegates instantly
//  to an on-device fallback provider (CPU Whisper or Apple Speech) whenever
//  the speech server is offline or busy.
//

import AVFoundation
import Foundation
import LocalBrainKit

enum LocalSpeechServerTranscriptionError: LocalizedError {
    case serverUnavailable

    var errorDescription: String? {
        switch self {
        case .serverUnavailable:
            return "The local Speech Server (127.0.0.1:8301) is unavailable."
        }
    }
}

final class LocalSpeechServerTranscriptionProvider: BuddyTranscriptionProvider {
    private let serverURL: URL
    private let client: LocalSpeechServerClient
    private let fallbackProvider: (any BuddyTranscriptionProvider)?

    private let languageLock = NSLock()
    private var _languageHint: String

    init(
        baseURL: URL = LocalSpeechServerClient.defaultBaseURL,
        languageHint: String = "",
        fallbackProvider: (any BuddyTranscriptionProvider)? = nil
    ) {
        self.serverURL = baseURL
        self.client = LocalSpeechServerClient(baseURL: baseURL)
        self.fallbackProvider = fallbackProvider
        self._languageHint = Self.normalizeLanguageHint(languageHint)
    }

    var languageHint: String {
        get {
            languageLock.lock()
            defer { languageLock.unlock() }
            return _languageHint
        }
        set {
            let normalized = Self.normalizeLanguageHint(newValue)
            languageLock.lock()
            _languageHint = normalized
            languageLock.unlock()
        }
    }

    let displayName = "Speech Server (Whisper)"
    let requiresSpeechRecognitionPermission = false
    let isConfigured = true
    var unavailableExplanation: String? { nil }

    func startStreamingSession(
        keyterms: [String],
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) async throws -> any BuddyStreamingTranscriptionSession {
        let currentHint = self.languageHint

        if await client.checkHealth(timeoutSeconds: 0.35) == nil {
            if let fallbackProvider {
                if let whisperFallback = fallbackProvider as? SherpaWhisperTranscriptionProvider {
                    whisperFallback.languageHint = currentHint
                }
                return try await fallbackProvider.startStreamingSession(
                    keyterms: keyterms,
                    onTranscriptUpdate: onTranscriptUpdate,
                    onFinalTranscriptReady: onFinalTranscriptReady,
                    onError: onError
                )
            }
            throw LocalSpeechServerTranscriptionError.serverUnavailable
        }

        let whisperFallback = fallbackProvider as? SherpaWhisperTranscriptionProvider
        whisperFallback?.languageHint = currentHint

        return LocalSpeechServerTranscriptionSession(
            client: client,
            languageHint: currentHint,
            fallbackWhisper: whisperFallback,
            onTranscriptUpdate: onTranscriptUpdate,
            onFinalTranscriptReady: onFinalTranscriptReady,
            onError: onError
        )
    }

    /// One-shot loopback transcription helper for pre-recorded WAV audio
    /// (shared with conversational listener / batch callers).
    /// Returns `nil` when `serverURL` is non-loopback, the server is unreachable,
    /// or the returned transcript is empty.
    static func transcribeViaServer(
        wavData: Data,
        languageHint: String,
        serverURL: URL = LocalSpeechServerClient.defaultBaseURL,
        timeoutSeconds: TimeInterval = 10.0
    ) async -> LocalSpeechTranscriptionResult? {
        guard !wavData.isEmpty, LocalSpeechServerClient.isLoopbackURL(serverURL) else {
            return nil
        }

        let normalizedHint = normalizeLanguageHint(languageHint)
        let client = LocalSpeechServerClient(baseURL: serverURL)
        do {
            let result = try await client.transcribe(
                wavData: wavData,
                language: normalizedHint.isEmpty ? nil : normalizedHint,
                timeoutSeconds: timeoutSeconds
            )
            let cleanedText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !cleanedText.isEmpty else { return nil }
            return LocalSpeechTranscriptionResult(
                text: cleanedText,
                lang: result.lang,
                bengaliChars: result.bengaliChars,
                devanagariChars: result.devanagariChars,
                devanagariBleedRate: result.devanagariBleedRate,
                bengaliRatio: result.bengaliRatio
            )
        } catch {
            return nil
        }
    }

    private static func normalizeLanguageHint(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }
}

// MARK: - Buffered Loopback Push-to-Talk Session

private final class LocalSpeechServerTranscriptionSession: BuddyStreamingTranscriptionSession {
    let finalTranscriptFallbackDelaySeconds: TimeInterval = 10.0

    private static let targetSampleRate = 16_000
    private static let bytesPerSample = MemoryLayout<Int16>.size
    private static let minimumPCMByteCount = 1_600 * bytesPerSample       // ~0.1 s at 16 kHz
    private static let maximumPCMByteCount = 16_000 * 60 * bytesPerSample // 60 s safety cap

    private let client: LocalSpeechServerClient
    private let languageHint: String
    private let fallbackWhisper: SherpaWhisperTranscriptionProvider?
    private let onTranscriptUpdate: (String) -> Void
    private let onFinalTranscriptReady: (String) -> Void
    private let onError: (Error) -> Void

    private let lock = NSLock()
    private let converter = BuddyPCM16AudioConverter(targetSampleRate: Double(LocalSpeechServerTranscriptionSession.targetSampleRate))
    private var pcmBuffer = Data()
    private var isCancelled = false
    private var hasRequestedFinalTranscript = false
    private var decodeTask: Task<Void, Never>?
    private var activeFallbackSession: (any BuddyStreamingTranscriptionSession)?

    init(
        client: LocalSpeechServerClient,
        languageHint: String,
        fallbackWhisper: SherpaWhisperTranscriptionProvider?,
        onTranscriptUpdate: @escaping (String) -> Void,
        onFinalTranscriptReady: @escaping (String) -> Void,
        onError: @escaping (Error) -> Void
    ) {
        self.client = client
        self.languageHint = languageHint
        self.fallbackWhisper = fallbackWhisper
        self.onTranscriptUpdate = onTranscriptUpdate
        self.onFinalTranscriptReady = onFinalTranscriptReady
        self.onError = onError
        self.pcmBuffer.reserveCapacity(16_000 * 4 * Self.bytesPerSample)
    }

    func appendAudioBuffer(_ audioBuffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }

        guard !isCancelled, !hasRequestedFinalTranscript else { return }
        guard pcmBuffer.count < Self.maximumPCMByteCount else { return }

        guard let converted = converter.convertToPCM16Data(from: audioBuffer), !converted.isEmpty else {
            return
        }

        let remainingBytes = Self.maximumPCMByteCount - pcmBuffer.count
        let alignedRemaining = remainingBytes - (remainingBytes % Self.bytesPerSample)
        let bytesToAppend = min(converted.count, alignedRemaining)
        guard bytesToAppend > 0 else { return }

        if bytesToAppend == converted.count {
            pcmBuffer.append(converted)
        } else {
            pcmBuffer.append(converted.prefix(bytesToAppend))
        }
    }

    func requestFinalTranscript() {
        let capturedPCM: Data
        lock.lock()
        guard !isCancelled, !hasRequestedFinalTranscript else {
            lock.unlock()
            return
        }
        hasRequestedFinalTranscript = true
        capturedPCM = pcmBuffer
        pcmBuffer.removeAll(keepingCapacity: false)
        lock.unlock()

        guard capturedPCM.count >= Self.minimumPCMByteCount else {
            deliverFinalTranscript("")
            return
        }

        let wavData = BuddyWAVFileBuilder.buildWAVData(
            fromPCM16MonoAudio: capturedPCM,
            sampleRate: Self.targetSampleRate
        )
        let client = self.client
        let languageHint = self.languageHint
        let fallbackWhisper = self.fallbackWhisper

        let task = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let result = try await client.transcribe(
                    wavData: wavData,
                    language: languageHint.isEmpty ? nil : languageHint,
                    timeoutSeconds: 10.0
                )
                guard !Task.isCancelled else { return }
                let cleaned = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                self.deliverFinalTranscript(cleaned)
            } catch {
                guard !Task.isCancelled else { return }
                print("⚠️ Speech Server transcription failed (\(error)); checking on-device Whisper fallback.")
                if let fallbackWhisper, fallbackWhisper.isConfigured {
                    await self.runWhisperFallback(
                        provider: fallbackWhisper,
                        pcm16Data: capturedPCM,
                        originalError: error
                    )
                } else {
                    self.deliverError(error)
                }
            }
        }

        lock.lock()
        if isCancelled {
            lock.unlock()
            task.cancel()
        } else {
            decodeTask = task
            lock.unlock()
        }
    }

    func cancel() {
        lock.lock()
        let alreadyCancelled = isCancelled
        isCancelled = true
        let taskToCancel = decodeTask
        decodeTask = nil
        let fallbackToCancel = activeFallbackSession
        activeFallbackSession = nil
        pcmBuffer.removeAll(keepingCapacity: false)
        lock.unlock()

        guard !alreadyCancelled else { return }
        taskToCancel?.cancel()
        fallbackToCancel?.cancel()
    }

    private func runWhisperFallback(
        provider: SherpaWhisperTranscriptionProvider,
        pcm16Data: Data,
        originalError: Error
    ) async {
        guard let buffer = Self.makePCM16Buffer(from: pcm16Data, sampleRate: Double(Self.targetSampleRate)) else {
            deliverError(originalError)
            return
        }

        do {
            let fallbackSession = try await provider.startStreamingSession(
                keyterms: [],
                onTranscriptUpdate: { [weak self] text in
                    self?.deliverTranscriptUpdate(text)
                },
                onFinalTranscriptReady: { [weak self] text in
                    self?.deliverFinalTranscript(text)
                },
                onError: { [weak self] fallbackError in
                    self?.deliverError(fallbackError)
                }
            )

            if !registerFallbackSession(fallbackSession) {
                fallbackSession.cancel()
                return
            }

            fallbackSession.appendAudioBuffer(buffer)
            fallbackSession.requestFinalTranscript()
        } catch {
            deliverError(originalError)
        }
    }

    private func registerFallbackSession(_ session: any BuddyStreamingTranscriptionSession) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isCancelled else { return false }
        activeFallbackSession = session
        return true
    }

    private static func makePCM16Buffer(from pcm16Data: Data, sampleRate: Double) -> AVAudioPCMBuffer? {
        let frameCount = pcm16Data.count / Self.bytesPerSample
        guard frameCount > 0,
              let format = AVAudioFormat(
                commonFormat: .pcmFormatInt16,
                sampleRate: sampleRate,
                channels: 1,
                interleaved: true
              ),
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
              ),
              let channelData = buffer.int16ChannelData else {
            return nil
        }

        buffer.frameLength = AVAudioFrameCount(frameCount)
        pcm16Data.withUnsafeBytes { rawBytes in
            guard let baseAddress = rawBytes.baseAddress else { return }
            memcpy(channelData[0], baseAddress, frameCount * Self.bytesPerSample)
        }
        return buffer
    }

    private func deliverTranscriptUpdate(_ text: String) {
        lock.lock()
        let cancelled = isCancelled
        lock.unlock()
        guard !cancelled else { return }
        onTranscriptUpdate(text)
    }

    private func deliverFinalTranscript(_ text: String) {
        lock.lock()
        let cancelled = isCancelled
        decodeTask = nil
        activeFallbackSession = nil
        lock.unlock()
        guard !cancelled else { return }

        onTranscriptUpdate(text)
        onFinalTranscriptReady(text)
    }

    private func deliverError(_ error: Error) {
        lock.lock()
        let cancelled = isCancelled
        decodeTask = nil
        activeFallbackSession = nil
        lock.unlock()
        guard !cancelled else { return }

        onError(error)
    }

    deinit {
        cancel()
    }
}
