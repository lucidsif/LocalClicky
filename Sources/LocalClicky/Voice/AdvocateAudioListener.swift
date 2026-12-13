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

struct AdvocateAudioSegment: Sendable {
    /// 16 kHz mono 16-bit PCM WAV payload ready for `LocalSpeechServerClient.transcribe`.
    let wavData: Data
    /// 16 kHz mono samples normalized to `[-1, 1]` ready for in-process `SherpaWhisperTranscriptionProvider`.
    let floatSamples: [Float]
    let durationSeconds: TimeInterval
}

enum AdvocateAudioListenerError: LocalizedError {
    case microphonePermissionDenied
    case microphoneUnavailable

    var errorDescription: String? {
        switch self {
        case .microphonePermissionDenied:
            return "Microphone permission is required for live Advocate listening."
        case .microphoneUnavailable:
            return "Could not open the microphone input. Check your audio device and try again."
        }
    }
}

@MainActor
final class AdvocateAudioListener: ObservableObject {
    @Published private(set) var isListening = false
    @Published private(set) var currentLevel: CGFloat = 0

    private static let targetSampleRate: Double = 16_000
    private static let targetSampleRateInt = 16_000

    /// Nominal speech RMS reference (`0.015`) with hysteresis:
    /// speech onset triggers above `0.018` and continues above `0.010`.
    private static let speechStartRMSThreshold: Float = 0.018
    private static let speechContinueRMSThreshold: Float = 0.010
    private static let minimumNonSilenceRMS: Float = 0.003

    private static let preRollDurationSeconds: TimeInterval = 0.25
    private static let minSpeechDurationSeconds: TimeInterval = 0.45
    private static let silenceHangDurationSeconds: TimeInterval = 0.75
    private static let maxUtteranceDurationSeconds: TimeInterval = 11.0
    private static let minClipDurationSeconds: TimeInterval = 0.40

    private let engineController = EngineController()
    private var activeRunID = UUID()
    private var pendingPermissionTask: Task<Void, Never>?
    private var storedOnSegmentReady: (@MainActor (AdvocateAudioSegment) -> Void)?
    private var storedOnError: (@MainActor (String) -> Void)?

    deinit {
        engineController.tearDown()
    }

    func start(
        onSegmentReady: @escaping @MainActor (AdvocateAudioSegment) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) throws {
        // Ensure a clean slate if start() is called while already running or requesting access.
        stop()

        let runID = UUID()
        activeRunID = runID
        storedOnSegmentReady = onSegmentReady
        storedOnError = onError

        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            do {
                try startCaptureEngine(
                    runID: runID,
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

    func stop() {
        activeRunID = UUID()
        pendingPermissionTask?.cancel()
        pendingPermissionTask = nil
        storedOnSegmentReady = nil
        storedOnError = nil

        engineController.tearDown()

        isListening = false
        currentLevel = 0
    }

    private func startCaptureEngine(
        runID: UUID,
        onSegmentReady: @escaping @MainActor (AdvocateAudioSegment) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) throws {
        let pipeline = CapturePipeline(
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
            onLevelUpdate: { [weak self] boostedLevel in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening, self.activeRunID == runID else { return }
                    self.currentLevel = max(boostedLevel, self.currentLevel * 0.72)
                }
            },
            onSegmentReady: { [weak self] segment in
                Task { @MainActor [weak self] in
                    guard let self, self.isListening, self.activeRunID == runID else { return }
                    onSegmentReady(segment)
                }
            }
        )

        try engineController.start(
            pipeline: pipeline,
            onConfigurationChange: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.handleAudioConfigurationChange(for: runID)
                }
            }
        )

        isListening = true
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
        private var activePipeline: CapturePipeline?
        private var configObserver: NSObjectProtocol?

        var isEngineRunning: Bool {
            lock.lock()
            defer { lock.unlock() }
            return audioEngine.isRunning
        }

        func start(
            pipeline: CapturePipeline,
            onConfigurationChange: @escaping @Sendable () -> Void
        ) throws {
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

            audioEngine.reset()
        }
    }
}

// MARK: - Thread-Safe Energy + Silence-Hang VAD Pipeline

private extension AdvocateAudioListener {
    final class CapturePipeline: @unchecked Sendable {
        private let lock = NSLock()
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

        private let onLevelUpdate: @Sendable (CGFloat) -> Void
        private let onSegmentReady: @Sendable (AdvocateAudioSegment) -> Void

        private var isInvalidated = false
        private var preRollPCMData = Data()
        private var activeUtterancePCMData = Data()
        private var isInSpeech = false
        private var speechSampleCount = 0
        private var trailingSilenceSampleCount = 0
        private var lastLevelDispatchTime: CFAbsoluteTime = 0

        private static let bytesPerSample = MemoryLayout<Int16>.size
        private static let levelDispatchIntervalSeconds: CFAbsoluteTime = 0.045

        init(
            targetSampleRate: Double,
            targetSampleRateInt: Int,
            speechStartRMSThreshold: Float,
            speechContinueRMSThreshold: Float,
            minimumNonSilenceRMS: Float,
            preRollDurationSeconds: TimeInterval,
            minSpeechDurationSeconds: TimeInterval,
            silenceHangDurationSeconds: TimeInterval,
            maxUtteranceDurationSeconds: TimeInterval,
            minClipDurationSeconds: TimeInterval,
            onLevelUpdate: @escaping @Sendable (CGFloat) -> Void,
            onSegmentReady: @escaping @Sendable (AdvocateAudioSegment) -> Void
        ) {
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
            self.onLevelUpdate = onLevelUpdate
            self.onSegmentReady = onSegmentReady
        }

        func invalidate() {
            lock.lock()
            isInvalidated = true
            preRollPCMData.removeAll(keepingCapacity: false)
            activeUtterancePCMData.removeAll(keepingCapacity: false)
            isInSpeech = false
            speechSampleCount = 0
            trailingSilenceSampleCount = 0
            lock.unlock()
        }

        func process(buffer: AVAudioPCMBuffer) {
            var finalizedPCMData: Data?
            var levelToReport: CGFloat?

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

            let chunkSampleCount = pcm16Chunk.count / Self.bytesPerSample
            guard chunkSampleCount > 0 else {
                lock.unlock()
                return
            }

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
                } else {
                    appendPreRollLocked(pcm16Chunk)
                }
            } else {
                activeUtterancePCMData.append(pcm16Chunk)

                if chunkRMS > speechContinueRMSThreshold {
                    speechSampleCount += chunkSampleCount
                    trailingSilenceSampleCount = 0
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
                    // Utterance ended after silence hang; emit only if real speech lasted >= 0.45 s.
                    if speechSampleCount >= minSpeechSamples && totalSamples >= minClipSamples {
                        finalizedPCMData = activeUtterancePCMData
                    }
                    resetActiveUtteranceLocked()
                }
            }

            let stillValid = !isInvalidated
            lock.unlock()

            guard stillValid else { return }

            if let levelToReport {
                onLevelUpdate(levelToReport)
            }

            if let finalizedPCMData,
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
        }

        private func buildSegment(from pcm16Data: Data) -> AdvocateAudioSegment? {
            let sampleCount = pcm16Data.count / Self.bytesPerSample
            guard sampleCount >= minClipSamples else { return nil }

            let overallRMS = Self.rmsLevel(ofPCM16Data: pcm16Data)
            guard overallRMS >= minimumNonSilenceRMS else { return nil }

            let floatSamples = Self.pcm16ToFloatSamples(pcm16Data)
            let wavData = BuddyWAVFileBuilder.buildWAVData(
                fromPCM16MonoAudio: pcm16Data,
                sampleRate: sampleRateInt
            )
            let durationSeconds = Double(sampleCount) / sampleRate

            return AdvocateAudioSegment(
                wavData: wavData,
                floatSamples: floatSamples,
                durationSeconds: durationSeconds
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

        private static func pcm16ToFloatSamples(_ pcm16Data: Data) -> [Float] {
            let sampleCount = pcm16Data.count / bytesPerSample
            guard sampleCount > 0 else { return [] }

            var samples = [Float]()
            samples.reserveCapacity(sampleCount)
            pcm16Data.withUnsafeBytes { rawBuffer in
                for index in 0..<sampleCount {
                    let raw = rawBuffer.loadUnaligned(
                        fromByteOffset: index * bytesPerSample,
                        as: Int16.self
                    )
                    samples.append(Float(Int16(littleEndian: raw)) / 32768.0)
                }
            }
            return samples
        }
    }
}
