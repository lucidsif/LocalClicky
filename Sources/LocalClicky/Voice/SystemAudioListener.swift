//
//  SystemAudioListener.swift
//  LocalClicky
//
//  100% local, macOS 14+ ScreenCaptureKit system audio listener for Silent
//  Conversational Advocate mode. Captures remote call audio (Zoom, Meet, Teams,
//  etc., excluding LocalClicky itself) as 16 kHz mono Int16 PCM and routes it
//  through the shared `AudioSegmentVADPipeline` tagged `.systemAudio`, giving
//  hardware-perfect separation between Mic (You) and Call Audio (Them) even
//  when wearing headphones.
//

import LocalVoiceKit
import AudioToolbox
import Combine
import CoreMedia
import Foundation
import LocalBrainKit
import ScreenCaptureKit

@MainActor
final class SystemAudioListener: ObservableObject {
    @Published private(set) var isCapturing = false
    @Published private(set) var currentLevel: CGFloat = 0

    private static let targetSampleRate: Double = 16_000
    private static let targetSampleRateInt = 16_000

    private var activeRunID = UUID()
    private let streamController = StreamController()
    private let sampleQueue = DispatchQueue(
        label: "com.localclicky.system-audio-capture",
        qos: .userInitiated
    )

    deinit {
        streamController.tearDown()
    }

    func start(
        onSegmentReady: @escaping @MainActor (AdvocateAudioSegment) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) async -> Bool {
        stop()

        let runID = UUID()
        activeRunID = runID

        do {
            let content = try await SCShareableContent.excludingDesktopWindows(
                false,
                onScreenWindowsOnly: false
            )
            guard activeRunID == runID, !Task.isCancelled else {
                return false
            }
            guard let display = content.displays.first else {
                onError("No display available for call audio capture — using Mic only.")
                return false
            }

            let ownBundleID = Bundle.main.bundleIdentifier
            let ownApps = content.applications.filter { app in
                guard let ownBundleID, !ownBundleID.isEmpty else { return false }
                return app.bundleIdentifier == ownBundleID
            }

            let filter = SCContentFilter(
                display: display,
                excludingApplications: ownApps,
                exceptingWindows: []
            )

            let config = SCStreamConfiguration()
            config.capturesAudio = true
            config.excludesCurrentProcessAudio = true
            config.sampleRate = Self.targetSampleRateInt
            config.channelCount = 1
            // Minimal dummy video configuration required by ScreenCaptureKit.
            config.width = 2
            config.height = 2
            config.minimumFrameInterval = CMTime(value: 1, timescale: 1)
            config.showsCursor = false

            let vadPipeline = AudioSegmentVADPipeline(
                source: .systemAudio,
                targetSampleRate: Self.targetSampleRate,
                targetSampleRateInt: Self.targetSampleRateInt,
                minSpeechDurationSeconds: 0.35,
                silenceHangDurationSeconds: 0.65,
                maxUtteranceDurationSeconds: 9.0,
                minClipDurationSeconds: 0.32,
                onLevelUpdate: { [weak self] boostedLevel in
                    Task { @MainActor [weak self] in
                        guard let self, self.isCapturing, self.activeRunID == runID else { return }
                        self.currentLevel = max(boostedLevel, self.currentLevel * 0.72)
                    }
                },
                onSegmentReady: { [weak self] segment in
                    Task { @MainActor [weak self] in
                        guard let self, self.isCapturing, self.activeRunID == runID else { return }
                        onSegmentReady(segment)
                    }
                }
            )

            let handler = StreamOutputHandler(
                pipeline: vadPipeline,
                targetSampleRate: Self.targetSampleRate,
                onStreamStoppedWithError: { [weak self] message in
                    Task { @MainActor [weak self] in
                        guard let self, self.activeRunID == runID else { return }
                        self.stop()
                        onError(message)
                    }
                }
            )

            let scStream = SCStream(filter: filter, configuration: config, delegate: handler)
            try scStream.addStreamOutput(handler, type: .audio, sampleHandlerQueue: sampleQueue)

            guard activeRunID == runID, !Task.isCancelled else {
                vadPipeline.invalidate()
                return false
            }

            self.streamController.install(
                stream: scStream,
                handler: handler,
                pipeline: vadPipeline
            )

            try await scStream.startCapture()

            guard activeRunID == runID, !Task.isCancelled else {
                self.streamController.tearDown()
                return false
            }

            isCapturing = true
            currentLevel = 0
            return true
        } catch {
            guard activeRunID == runID else { return false }
            stop()
            onError(Self.gentleErrorMessage(from: error))
            return false
        }
    }

    func stop() {
        activeRunID = UUID()
        streamController.tearDown()
        isCapturing = false
        currentLevel = 0
    }

    private static func gentleErrorMessage(from error: Error) -> String {
        let nsError = error as NSError
        // ScreenCaptureKit user-declined / missing Screen Recording permission.
        if nsError.domain == "com.apple.ScreenCaptureKit.SCStreamErrorDomain" && nsError.code == -3801 {
            return "Call audio needs Screen Recording permission — continuing with Mic only."
        }
        return "Call audio unavailable — continuing with Mic only."
    }
}

// MARK: - Thread-Safe Stream Lifecycle Controller

private extension SystemAudioListener {
    final class StreamController: @unchecked Sendable {
        private let lock = NSLock()
        private var stream: SCStream?
        private var outputHandler: StreamOutputHandler?
        private var pipeline: AudioSegmentVADPipeline?

        func install(
            stream: SCStream,
            handler: StreamOutputHandler,
            pipeline: AudioSegmentVADPipeline
        ) {
            let staleStream: SCStream?
            lock.lock()
            self.pipeline?.invalidate()
            staleStream = self.stream
            self.stream = stream
            self.outputHandler = handler
            self.pipeline = pipeline
            lock.unlock()

            if let staleStream {
                Task {
                    try? await staleStream.stopCapture()
                }
            }
        }

        func tearDown() {
            let activeStream: SCStream?
            lock.lock()
            pipeline?.invalidate()
            pipeline = nil
            outputHandler = nil
            activeStream = stream
            stream = nil
            lock.unlock()

            if let activeStream {
                Task {
                    try? await activeStream.stopCapture()
                }
            }
        }
    }
}

// MARK: - SCStreamOutput & SCStreamDelegate Bridge

private final class StreamOutputHandler: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let pipeline: AudioSegmentVADPipeline
    private let targetSampleRate: Double
    private let onStreamStoppedWithError: @Sendable (String) -> Void

    init(
        pipeline: AudioSegmentVADPipeline,
        targetSampleRate: Double,
        onStreamStoppedWithError: @escaping @Sendable (String) -> Void
    ) {
        self.pipeline = pipeline
        self.targetSampleRate = targetSampleRate
        self.onStreamStoppedWithError = onStreamStoppedWithError
        super.init()
    }

    func stream(
        _ stream: SCStream,
        didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
        of type: SCStreamOutputType
    ) {
        guard type == .audio else { return }
        guard CMSampleBufferDataIsReady(sampleBuffer),
              CMSampleBufferGetNumSamples(sampleBuffer) > 0 else {
            return
        }

        guard let pcm16Data = Self.extractMonoPCM16Data(
            from: sampleBuffer,
            targetSampleRate: targetSampleRate
        ), !pcm16Data.isEmpty else {
            return
        }

        pipeline.process(pcm16Data: pcm16Data)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamStoppedWithError("Call audio stream stopped — continuing with Mic only.")
    }

    /// Safely extracts Linear PCM audio from a `CMSampleBuffer` (supporting both
    /// 32-bit float and 16-bit signed integer, interleaved and non-interleaved),
    /// downmixes to mono, resamples if needed, and packs little-endian Int16 PCM data.
    private static func extractMonoPCM16Data(
        from sampleBuffer: CMSampleBuffer,
        targetSampleRate: Double
    ) -> Data? {
        guard let formatDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(formatDesc) else {
            return nil
        }

        let asbd = asbdPtr.pointee
        guard asbd.mFormatID == kAudioFormatLinearPCM else { return nil }

        var bufferListSizeNeeded = 0
        let sizeStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: &bufferListSizeNeeded,
            bufferListOut: nil,
            bufferListSize: 0,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: nil
        )
        guard sizeStatus == noErr, bufferListSizeNeeded >= MemoryLayout<AudioBufferList>.size else {
            return nil
        }

        let rawMemory = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSizeNeeded,
            alignment: 16
        )
        defer { rawMemory.deallocate() }
        let audioBufferListPtr = rawMemory.bindMemory(to: AudioBufferList.self, capacity: 1)

        var blockBuffer: CMBlockBuffer?
        let fetchStatus = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: audioBufferListPtr,
            bufferListSize: bufferListSizeNeeded,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard fetchStatus == noErr else { return nil }
        defer { _ = blockBuffer }

        let buffers = UnsafeMutableAudioBufferListPointer(audioBufferListPtr)
        guard !buffers.isEmpty else { return nil }

        let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0
        let isSignedInt = (asbd.mFormatFlags & kAudioFormatFlagIsSignedInteger) != 0
        let isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
        let bitsPerChannel = Int(asbd.mBitsPerChannel)
        let channelsPerFrame = max(1, Int(asbd.mChannelsPerFrame))

        var monoFloats: [Float] = []

        if isFloat && bitsPerChannel == 32 {
            let sampleSize = MemoryLayout<Float>.size
            if isNonInterleaved {
                var validBuffers: [(UnsafePointer<Float>, Int)] = []
                validBuffers.reserveCapacity(buffers.count)
                for buf in buffers {
                    guard let dataPtr = buf.mData else { continue }
                    let count = Int(buf.mDataByteSize) / sampleSize
                    guard count > 0 else { continue }
                    validBuffers.append((UnsafePointer(dataPtr.assumingMemoryBound(to: Float.self)), count))
                }
                guard let minCount = validBuffers.map(\.1).min(), minCount > 0 else { return nil }
                let invChannels = 1.0 / Float(validBuffers.count)
                monoFloats.reserveCapacity(minCount)
                for i in 0..<minCount {
                    var sum: Float = 0
                    for (ptr, _) in validBuffers {
                        sum += ptr[i]
                    }
                    monoFloats.append(sum * invChannels)
                }
            } else {
                guard let dataPtr = buffers[0].mData else { return nil }
                let totalSamples = Int(buffers[0].mDataByteSize) / sampleSize
                let frameCount = totalSamples / channelsPerFrame
                guard frameCount > 0 else { return nil }
                let floatPtr = dataPtr.assumingMemoryBound(to: Float.self)
                let invChannels = 1.0 / Float(channelsPerFrame)
                monoFloats.reserveCapacity(frameCount)
                for frame in 0..<frameCount {
                    let base = frame * channelsPerFrame
                    var sum: Float = 0
                    for ch in 0..<channelsPerFrame {
                        sum += floatPtr[base + ch]
                    }
                    monoFloats.append(sum * invChannels)
                }
            }
        } else if isSignedInt && bitsPerChannel == 16 {
            let sampleSize = MemoryLayout<Int16>.size
            if isNonInterleaved {
                var validBuffers: [(UnsafePointer<Int16>, Int)] = []
                validBuffers.reserveCapacity(buffers.count)
                for buf in buffers {
                    guard let dataPtr = buf.mData else { continue }
                    let count = Int(buf.mDataByteSize) / sampleSize
                    guard count > 0 else { continue }
                    validBuffers.append((UnsafePointer(dataPtr.assumingMemoryBound(to: Int16.self)), count))
                }
                guard let minCount = validBuffers.map(\.1).min(), minCount > 0 else { return nil }
                let invScale = 1.0 / (32768.0 * Float(validBuffers.count))
                monoFloats.reserveCapacity(minCount)
                for i in 0..<minCount {
                    var sum: Float = 0
                    for (ptr, _) in validBuffers {
                        sum += Float(ptr[i])
                    }
                    monoFloats.append(sum * invScale)
                }
            } else {
                guard let dataPtr = buffers[0].mData else { return nil }
                let totalSamples = Int(buffers[0].mDataByteSize) / sampleSize
                let frameCount = totalSamples / channelsPerFrame
                guard frameCount > 0 else { return nil }
                let intPtr = dataPtr.assumingMemoryBound(to: Int16.self)
                let invScale = 1.0 / (32768.0 * Float(channelsPerFrame))
                monoFloats.reserveCapacity(frameCount)
                for frame in 0..<frameCount {
                    let base = frame * channelsPerFrame
                    var sum: Float = 0
                    for ch in 0..<channelsPerFrame {
                        sum += Float(intPtr[base + ch])
                    }
                    monoFloats.append(sum * invScale)
                }
            }
        } else {
            return nil
        }

        guard !monoFloats.isEmpty else { return nil }

        let sourceRate = asbd.mSampleRate
        let resampled: [Float]
        if sourceRate > 0 && abs(sourceRate - targetSampleRate) > 1.0 {
            resampled = linearResample(monoFloats, from: sourceRate, to: targetSampleRate)
        } else {
            resampled = monoFloats
        }

        var pcm16Data = Data(capacity: resampled.count * MemoryLayout<Int16>.size)
        for sample in resampled {
            let clamped = min(1.0, max(-1.0, sample.isFinite ? sample : 0))
            let scaled = Int16(max(-32768, min(32767, Int((clamped * 32767.0).rounded()))))
            var littleEndian = scaled.littleEndian
            withUnsafeBytes(of: &littleEndian) { pcm16Data.append(contentsOf: $0) }
        }

        return pcm16Data
    }

    private static func linearResample(
        _ input: [Float],
        from sourceRate: Double,
        to targetRate: Double
    ) -> [Float] {
        guard input.count > 1, sourceRate > 0, targetRate > 0 else { return input }
        let ratio = sourceRate / targetRate
        let outputCount = max(1, Int((Double(input.count) / ratio).rounded()))
        var output = [Float]()
        output.reserveCapacity(outputCount)

        let lastIndex = input.count - 1
        for i in 0..<outputCount {
            let srcPos = Double(i) * ratio
            let idx0 = min(lastIndex, Int(srcPos))
            let idx1 = min(lastIndex, idx0 + 1)
            let frac = Float(srcPos - Double(idx0))
            output.append(input[idx0] * (1.0 - frac) + input[idx1] * frac)
        }
        return output
    }
}
