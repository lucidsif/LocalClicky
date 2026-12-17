//
//  AdvocateAudioListener.swift
//  LocalClicky
//
//  100% local, zero-audio-output continuous microphone listener for silent
//  Conversational Advocate mode (tts_enabled = false). Completely independent
//  from push-to-talk dictation (`BuddyDictationManager`), using its own
//  AVAudioEngine, 16 kHz mono PCM16 converter, and energy + silence-hang VAD.
//

import AVFoundation
import Combine
import Foundation
import LocalBrainKit

public struct AdvocateAudioSegment: Sendable {
    /// 16 kHz mono 16-bit PCM WAV payload ready for `LocalSpeechServerClient.transcribe`.
    public let wavData: Data
    /// 16 kHz mono samples normalized to `[-1, 1]` ready for in-process `SherpaWhisperTranscriptionProvider`.
    public let floatSamples: [Float]
    public let durationSeconds: TimeInterval
    public let source: AudioCaptureSource
    public let capturedAt: Date

    public init(
        wavData: Data,
        floatSamples: [Float],
        durationSeconds: TimeInterval,
        source: AudioCaptureSource = .microphone,
        capturedAt: Date = Date()
    ) {
        self.wavData = wavData
        self.floatSamples = floatSamples
        self.durationSeconds = durationSeconds
        self.source = source
        self.capturedAt = capturedAt
    }
}

public enum AdvocateAudioListenerError: LocalizedError {
    case microphonePermissionDenied
    case microphoneUnavailable

    public var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone permission is required for live Advocate listening."
        case .microphoneUnavailable:
            return "Could not open the microphone input. Check your audio device and try again."
        }
    }
}

@MainActor
public final class AdvocateAudioListener: ObservableObject {
    @Published public private(set) var isListening = false
    @Published public private(set) var currentLevel: CGFloat = 0
    @Published public private(set) var isVoiceProcessingActive = false

    private static let targetSampleRate: Double = 16_000
    private static let targetSampleRateInt = 16_000

    /// Nominal speech RMS reference (`0.015`) with hysteresis:
    /// speech onset triggers above `0.018` and continues above `0.010`.
    private static let speechStartRMSThreshold: Float = 0.018
    private static let speechContinueRMSThreshold: Float = 0.010
    private static let minimumNonSilenceRMS: Float = 0.003

    private static let preRollDurationSeconds: TimeInterval = 0.25
    private static let minSpeechDurationSeconds: TimeInterval = 0.35
    private static let silenceHangDurationSeconds: TimeInterval = 0.65
    private static let maxUtteranceDurationSeconds: TimeInterval = 9.0
    private static let minClipDurationSeconds: TimeInterval = 0.32

    private let engineController = EngineController()
    private var activeRunID = UUID()
    private var pendingPermissionTask: Task<Void, Never>?
    private var storedEnableVoiceProcessingAEC = false
    private var storedOnSpeechOnset: (@MainActor (Float, TimeInterval) -> Void)?
    private var storedOnSegmentReady: (@MainActor (AdvocateAudioSegment) -> Void)?
    private var storedOnError: (@MainActor (String) -> Void)?

    public init() {}

    deinit {
        engineController.tearDown()
    }

    public func start(
        enableVoiceProcessingAEC: Bool = false,
        onSpeechOnset: (@MainActor (Float, TimeInterval) -> Void)? = nil,
        onSegmentReady: @escaping @MainActor (AdvocateAudioSegment) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) throws {
        // Ensure a clean slate if start() is called while already running or requesting access.
        stop()

        let runID = UUID()
        activeRunID = runID
        storedEnableVoiceProcessingAEC = enableVoiceProcessingAEC
        storedOnSpeechOnset = onSpeechOnset
        storedOnSegmentReady = onSegmentReady
        storedOnError = onError

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            do {
                try startCaptureEngine(
                    runID: runID,
                    enableVoiceProcessingAEC: enableVoiceProcessingAEC,
                    onSpeechOnset: onSpeechOnset,
                    onSegmentReady: onSegmentReady,
                    onError: onError
                )
            } catch {
                stop()
                throw error
            }

        case .notDetermined:
            pendingPermissionTask = Task { @MainActor [weak self] in
                let granted = await Self.requestMicrophonePermission()
                guard let self, !Task.isCancelled, self.activeRunID == runID else { return }
                self.pendingPermissionTask = nil

                guard granted else {
                    let message = AdvocateAudioListenerError.microphonePermissionDenied.localizedDescription
                    self.stop()
                    onError(message)
                    return
                }

                do {
                    try self.startCaptureEngine(
                        runID: runID,
                        enableVoiceProcessingAEC: enableVoiceProcessingAEC,
                        onSpeechOnset: onSpeechOnset,
                        onSegmentReady: onSegmentReady,
                        onError: onError
                    )
                } catch {
                    let message = Self.userFacingMessage(from: error)
                    self.stop()
                    onError(message)
                }
            }

        case .denied, .restricted:
            stop()
            throw AdvocateAudioListenerError.microphonePermissionDenied

        @unknown default:
            stop()
            throw AdvocateAudioListenerError.microphonePermissionDenied
        }
    }

    public func stop() {
        activeRunID = UUID()
        pendingPermissionTask?.cancel()
        pendingPermissionTask = nil
        storedEnableVoiceProcessingAEC = false
        storedOnSpeechOnset = nil
        storedOnSegmentReady = nil
        storedOnError = nil

        engineController.tearDown()

        isListening = false
        isVoiceProcessingActive = false
        currentLevel = 0
    }

    private func startCaptureEngine(
        runID: UUID,
        enableVoiceProcessingAEC: Bool,
        onSpeechOnset: (@MainActor (Float, TimeInterval) -> Void)?,
        onSegmentReady: @escaping @MainActor (AdvocateAudioSegment) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) throws {
        let speechOnsetHandler: (@Sendable (Float, TimeInterval) -> Void)?
        if onSpeechOnset != nil {
            speechOnsetHandler = { [weak self] rms, duration in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening, self.activeRunID == runID else { return }
                    self.storedOnSpeechOnset?(rms, duration)
                }
            }
        } else {
            speechOnsetHandler = nil
        }

        let pipeline = AudioSegmentVADPipeline(
            source: .microphone,
            targetSampleRate: Self.targetSampleRate,
            targetSampleRateInt: Self.targetSampleRateInt,
            speechStartRMSThreshold: Self.speechStartRMSThreshold,
            speechContinueRMSThreshold: Self.speechContinueRMSThreshold,
            minimumNonSilenceRMS: Self.minimumNonSilenceRMS,
            preRollDurationSeconds: Self.preRollDurationSeconds,
            minSpeechDurationSeconds: Self.minSpeechDurationSeconds,
            silenceHangDurationSeconds: Self.silenceHangDurationSeconds,
            maxUtteranceDurationSeconds: Self.maxUtteranceDurationSeconds,
            minClipDurationSeconds: Self.minClipDurationSeconds,
            onsetNotifyDurationSeconds: FullDuplexPolicy.minOnsetDurationSeconds,
            onLevelUpdate: { [weak self] boostedLevel in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening, self.activeRunID == runID else { return }
                    self.currentLevel = max(boostedLevel, self.currentLevel * 0.72)
                }
            },
            onSpeechOnset: speechOnsetHandler,
            onSegmentReady: { [weak self] segment in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening, self.activeRunID == runID else { return }
                    onSegmentReady(segment)
                }
            }
        )

        let aecActive = try engineController.start(
            pipeline: pipeline,
            enableVoiceProcessingAEC: enableVoiceProcessingAEC,
            onConfigurationChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleAudioConfigurationChange(for: runID)
                }
            }
        )

        isListening = true
        isVoiceProcessingActive = aecActive
        currentLevel = 0
    }

    private func handleAudioConfigurationChange(for runID: UUID) {
        guard isListening, activeRunID == runID else { return }
        guard !engineController.isEngineRunning else { return }
        guard let onSegmentReady = storedOnSegmentReady,
              let onError = storedOnError else {
            stop()
            return
        }

        do {
            try startCaptureEngine(
                runID: runID,
                enableVoiceProcessingAEC: storedEnableVoiceProcessingAEC,
                onSpeechOnset: storedOnSpeechOnset,
                onSegmentReady: onSegmentReady,
                onError: onError
            )
        } catch {
            let message = Self.userFacingMessage(from: error)
            stop()
            onError(message)
        }
    }

    private static func requestMicrophonePermission() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    private static func userFacingMessage(from error: Error) -> String {
        if let localized = error as? LocalizedError,
           let description = localized.errorDescription?.trimmingCharacters(in: .whitespacesAndNewlines),
           !description.isEmpty {
            return description
        }
        let fallback = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "Live Advocate audio capture failed." : fallback
    }
}

// MARK: - Crash-Safe Audio Engine Controller

private extension AdvocateAudioListener {
    /// Holds the `AVAudioEngine`, active tap pipeline, and configuration-change
    /// observer behind an `NSLock` so `deinit` and `stop()` can tear down cleanly
    /// without violating `@MainActor` isolation or leaking taps.
    final class EngineController: @unchecked Sendable {
        private let lock = NSLock()
        private let audioEngine = AVAudioEngine()
        private var hasInstalledTap = false
        private var voiceProcessingEnabled = false
        private var activePipeline: AudioSegmentVADPipeline?
        private var configObserver: NSObjectProtocol?

        var isEngineRunning: Bool {
            lock.lock()
            defer { lock.unlock() }
            return audioEngine.isRunning
        }

        func start(
            pipeline: AudioSegmentVADPipeline,
            enableVoiceProcessingAEC: Bool,
            onConfigurationChange: @escaping @Sendable () -> Void
        ) throws -> Bool {
            lock.lock()
            defer { lock.unlock() }

            tearDownLocked()

            // Tear down any stale CoreAudio HAL graph state before inspecting
            // inputNode format. Calling installTap/start on a 0 Hz / 0 ch format
            // raises an uncatchable Objective-C exception that crashes the app.
            let inputNode = audioEngine.inputNode
            inputNode.removeTap(onBus: 0)
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            audioEngine.reset()

            var aecActive = false
            if enableVoiceProcessingAEC {
                do {
                    try inputNode.setVoiceProcessingEnabled(true)
                    let aecFormat = inputNode.outputFormat(forBus: 0)
                    if aecFormat.sampleRate > 0, aecFormat.channelCount > 0 {
                        aecActive = true
                        voiceProcessingEnabled = true
                    } else {
                        try? inputNode.setVoiceProcessingEnabled(false)
                        audioEngine.reset()
                    }
                } catch {
                    print("🎙️ Voice Processing AEC unavailable on current audio device; falling back to standard input: \(error.localizedDescription)")
                    try? inputNode.setVoiceProcessingEnabled(false)
                    audioEngine.reset()
                }
            }

            let inputFormat = inputNode.outputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                throw AdvocateAudioListenerError.microphoneUnavailable
            }

            // Capture `pipeline` strongly in the audio tap block so the audio
            // render thread never races with teardown on the main thread.
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: inputFormat) { buffer, _ in
                pipeline.process(buffer: buffer)
            }
            hasInstalledTap = true
            activePipeline = pipeline

            do {
                audioEngine.prepare()
                try audioEngine.start()
            } catch {
                pipeline.invalidate()
                inputNode.removeTap(onBus: 0)
                hasInstalledTap = false
                activePipeline = nil
                if voiceProcessingEnabled {
                    try? inputNode.setVoiceProcessingEnabled(false)
                    voiceProcessingEnabled = false
                }
                audioEngine.stop()
                audioEngine.reset()
                throw error
            }

            configObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: audioEngine,
                queue: nil
            ) { _ in
                onConfigurationChange()
            }
            return aecActive
        }

        func tearDown() {
            lock.lock()
            defer { lock.unlock() }
            tearDownLocked()
        }

        private func tearDownLocked() {
            if let observer = configObserver {
                NotificationCenter.default.removeObserver(observer)
                configObserver = nil
            }

            activePipeline?.invalidate()
            activePipeline = nil

            if hasInstalledTap {
                audioEngine.inputNode.removeTap(onBus: 0)
                hasInstalledTap = false
            }

            if audioEngine.isRunning {
                audioEngine.stop()
            }

            if voiceProcessingEnabled {
                try? audioEngine.inputNode.setVoiceProcessingEnabled(false)
                voiceProcessingEnabled = false
            }

            audioEngine.reset()
        }
    }
}

// MARK: - Thread-Safe Energy + Silence-Hang VAD Pipeline

public final class AudioSegmentVADPipeline: @unchecked Sendable {
    private let lock = NSLock()
    private let source: AudioCaptureSource
    private let converter: BuddyPCM16AudioConverter
    private let sampleRate: Double
    private let sampleRateInt: Int

    private let speechStartRMSThreshold: Float
    private let speechContinueRMSThreshold: Float
    private let minimumNonSilenceRMS: Float

    private let preRollMaxBytes: Int
    private let minSpeechSamples: Int
    private let silenceHangSamples: Int
    private let maxUtteranceSamples: Int
    private let minClipSamples: Int
    private let onsetNotifySamples: Int

    private let onLevelUpdate: @Sendable (CGFloat) -> Void
    private let onSpeechOnset: (@Sendable (Float, TimeInterval) -> Void)?
    private let onSegmentReady: @Sendable (AdvocateAudioSegment) -> Void

    private var isInvalidated = false
    private var preRollPCMData = Data()
    private var activeUtterancePCMData = Data()
    private var isInSpeech = false
    private var speechSampleCount = 0
    private var trailingSilenceSampleCount = 0
    private var peakSpeechRMS: Float = 0
    private var hasNotifiedOnset = false
    private var lastLevelDispatchTime: CFAbsoluteTime = 0

    private static let bytesPerSample = MemoryLayout<Int16>.size
    private static let levelDispatchIntervalSeconds: CFAbsoluteTime = 0.045

    public init(
        source: AudioCaptureSource = .microphone,
        targetSampleRate: Double = 16_000,
        targetSampleRateInt: Int = 16_000,
        speechStartRMSThreshold: Float = 0.018,
        speechContinueRMSThreshold: Float = 0.010,
        minimumNonSilenceRMS: Float = 0.003,
        preRollDurationSeconds: TimeInterval = 0.25,
        minSpeechDurationSeconds: TimeInterval = 0.35,
        silenceHangDurationSeconds: TimeInterval = 0.65,
        maxUtteranceDurationSeconds: TimeInterval = 9.0,
        minClipDurationSeconds: TimeInterval = 0.32,
        onsetNotifyDurationSeconds: TimeInterval = FullDuplexPolicy.minOnsetDurationSeconds,
        onLevelUpdate: @escaping @Sendable (CGFloat) -> Void,
        onSpeechOnset: (@Sendable (Float, TimeInterval) -> Void)? = nil,
        onSegmentReady: @escaping @Sendable (AdvocateAudioSegment) -> Void
    ) {
        self.source = source
        self.converter = BuddyPCM16AudioConverter(targetSampleRate: targetSampleRate)
        self.sampleRate = targetSampleRate
        self.sampleRateInt = targetSampleRateInt
        self.speechStartRMSThreshold = speechStartRMSThreshold
        self.speechContinueRMSThreshold = speechContinueRMSThreshold
        self.minimumNonSilenceRMS = minimumNonSilenceRMS
        self.preRollMaxBytes = Int((preRollDurationSeconds * targetSampleRate).rounded()) * Self.bytesPerSample
        self.minSpeechSamples = Int((minSpeechDurationSeconds * targetSampleRate).rounded())
        self.silenceHangSamples = Int((silenceHangDurationSeconds * targetSampleRate).rounded())
        self.maxUtteranceSamples = Int((maxUtteranceDurationSeconds * targetSampleRate).rounded())
        self.minClipSamples = Int((minClipDurationSeconds * targetSampleRate).rounded())
        self.onsetNotifySamples = max(1, Int((onsetNotifyDurationSeconds * targetSampleRate).rounded()))
        self.onLevelUpdate = onLevelUpdate
        self.onSpeechOnset = onSpeechOnset
        self.onSegmentReady = onSegmentReady
    }

    public func invalidate() {
        lock.lock()
        isInvalidated = true
        preRollPCMData.removeAll(keepingCapacity: false)
        activeUtterancePCMData.removeAll(keepingCapacity: false)
        isInSpeech = false
        speechSampleCount = 0
        trailingSilenceSampleCount = 0
        peakSpeechRMS = 0
        hasNotifiedOnset = false
        lock.unlock()
    }

    /// Converts an `AVAudioPCMBuffer` (from `AVAudioEngine`) to 16 kHz mono Int16 PCM
    /// and feeds the shared hysteresis RMS VAD pipeline.
    public func process(buffer: AVAudioPCMBuffer) {
        lock.lock()
        if isInvalidated {
            lock.unlock()
            return
        }

        guard let pcm16Chunk = converter.convertToPCM16Data(from: buffer),
              !pcm16Chunk.isEmpty else {
            lock.unlock()
            return
        }

        let outcome = ingestPCM16Locked(pcm16Chunk)
        lock.unlock()

        dispatchOutcome(outcome)
    }

    /// Directly feeds 16 kHz mono little-endian Int16 PCM data (e.g. from `SystemAudioListener`)
    /// through the shared hysteresis RMS VAD pipeline.
    public func process(pcm16Data: Data) {
        guard !pcm16Data.isEmpty else { return }

        lock.lock()
        if isInvalidated {
            lock.unlock()
            return
        }

        let outcome = ingestPCM16Locked(pcm16Data)
        lock.unlock()

        dispatchOutcome(outcome)
    }

    private struct IngestOutcome {
        let stillValid: Bool
        let levelToReport: CGFloat?
        let speechOnset: (rms: Float, duration: TimeInterval)?
        let finalizedPCMData: Data?
    }

    private func ingestPCM16Locked(_ pcm16Chunk: Data) -> IngestOutcome {
        let chunkSampleCount = pcm16Chunk.count / Self.bytesPerSample
        guard chunkSampleCount > 0 else {
            return IngestOutcome(stillValid: !isInvalidated, levelToReport: nil, speechOnset: nil, finalizedPCMData: nil)
        }

        var finalizedPCMData: Data?
        var levelToReport: CGFloat?
        var speechOnset: (rms: Float, duration: TimeInterval)?

        let chunkRMS = Self.rmsLevel(ofPCM16Data: pcm16Chunk)

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastLevelDispatchTime >= Self.levelDispatchIntervalSeconds {
            lastLevelDispatchTime = now
            levelToReport = min(max(CGFloat(chunkRMS) * 10.2, 0), 1)
        }

        if !isInSpeech {
            if chunkRMS > speechStartRMSThreshold {
                isInSpeech = true
                activeUtterancePCMData.removeAll(keepingCapacity: true)
                activeUtterancePCMData.append(preRollPCMData)
                activeUtterancePCMData.append(pcm16Chunk)
                preRollPCMData.removeAll(keepingCapacity: true)
                speechSampleCount = chunkSampleCount
                trailingSilenceSampleCount = 0
                peakSpeechRMS = chunkRMS
                hasNotifiedOnset = false
            } else {
                appendPreRollLocked(pcm16Chunk)
            }
        } else {
            activeUtterancePCMData.append(pcm16Chunk)

            if chunkRMS > speechContinueRMSThreshold {
                speechSampleCount += chunkSampleCount
                trailingSilenceSampleCount = 0
                if chunkRMS > peakSpeechRMS {
                    peakSpeechRMS = chunkRMS
                }
                if !hasNotifiedOnset, speechSampleCount >= onsetNotifySamples {
                    hasNotifiedOnset = true
                    speechOnset = (rms: peakSpeechRMS, duration: Double(speechSampleCount) / sampleRate)
                }
            } else {
                trailingSilenceSampleCount += chunkSampleCount
            }

            let totalSamples = activeUtterancePCMData.count / Self.bytesPerSample

            if totalSamples >= maxUtteranceSamples {
                // Forced mid-stream flush for long uninterrupted monologues.
                if speechSampleCount >= minSpeechSamples && totalSamples >= minClipSamples {
                    finalizedPCMData = activeUtterancePCMData
                }
                resetActiveUtteranceLocked()
            } else if trailingSilenceSampleCount >= silenceHangSamples {
                // Utterance ended after silence hang; emit only if real speech lasted >= 0.35 s.
                if speechSampleCount >= minSpeechSamples && totalSamples >= minClipSamples {
                    finalizedPCMData = activeUtterancePCMData
                }
                resetActiveUtteranceLocked()
            }
        }

        return IngestOutcome(
            stillValid: !isInvalidated,
            levelToReport: levelToReport,
            speechOnset: speechOnset,
            finalizedPCMData: finalizedPCMData
        )
    }

    private func dispatchOutcome(_ outcome: IngestOutcome) {
        guard outcome.stillValid else { return }

        if let levelToReport = outcome.levelToReport {
            onLevelUpdate(levelToReport)
        }

        if let onset = outcome.speechOnset {
            onSpeechOnset?(onset.rms, onset.duration)
        }

        if let finalizedPCMData = outcome.finalizedPCMData,
           let segment = buildSegment(from: finalizedPCMData) {
            onSegmentReady(segment)
        }
    }

    private func appendPreRollLocked(_ chunk: Data) {
        preRollPCMData.append(chunk)
        if preRollPCMData.count > preRollMaxBytes {
            let overflow = preRollPCMData.count - preRollMaxBytes
            // Keep alignment to 16-bit PCM sample boundaries.
            let alignedOverflow = overflow - (overflow % Self.bytesPerSample)
            if alignedOverflow > 0 {
                preRollPCMData.removeFirst(alignedOverflow)
            }
        }
    }

    private func resetActiveUtteranceLocked() {
        isInSpeech = false
        activeUtterancePCMData.removeAll(keepingCapacity: true)
        speechSampleCount = 0
        trailingSilenceSampleCount = 0
        peakSpeechRMS = 0
        hasNotifiedOnset = false
    }

    private func buildSegment(from pcm16Data: Data) -> AdvocateAudioSegment? {
        let sampleCount = pcm16Data.count / Self.bytesPerSample
        guard sampleCount >= minClipSamples else { return nil }

        let overallRMS = Self.rmsLevel(ofPCM16Data: pcm16Data)
        guard overallRMS >= minimumNonSilenceRMS else { return nil }

        let floatSamples = BuddyPCM16AudioConverter.floatSamples(fromPCM16Data: pcm16Data)
        let wavData = BuddyWAVFileBuilder.buildWAVData(
            fromPCM16MonoAudio: pcm16Data,
            sampleRate: sampleRateInt
        )
        let durationSeconds = Double(sampleCount) / sampleRate

        return AdvocateAudioSegment(
            wavData: wavData,
            floatSamples: floatSamples,
            durationSeconds: durationSeconds,
            source: source,
            capturedAt: Date()
        )
    }

    private static func rmsLevel(ofPCM16Data pcm16Data: Data) -> Float {
        let sampleCount = pcm16Data.count / bytesPerSample
        guard sampleCount > 0 else { return 0 }

        var summedSquares: Double = 0
        pcm16Data.withUnsafeBytes { rawBuffer in
            for index in 0..<sampleCount {
                let raw = rawBuffer.loadUnaligned(
                    fromByteOffset: index * bytesPerSample,
                    as: Int16.self
                )
                let normalized = Double(Int16(littleEndian: raw)) / 32768.0
                summedSquares += normalized * normalized
            }
        }
        return Float(sqrt(summedSquares / Double(sampleCount)))
    }
}
