//
//  SherpaSpeakerEmbeddingProvider.swift
//  LocalClicky
//
//  100% on-device neural speaker embedding extractor backed by sherpa-onnx
//  (e.g., 3D-Speaker CAM++ or WeSpeaker ResNet34). Produces L2-normalized
//  d-vectors from 16 kHz mono speech segments for automatic speaker
//  identification and multi-speaker diarization in Silent Advocate mode.
//

import CSherpaOnnx
import Foundation
import LocalBrainKit

public final class SherpaSpeakerEmbeddingProvider: @unchecked Sendable {
    /// Shared warm singleton so voice enrollment and live Advocate audio
    /// reuse a single resident ONNX speaker-embedding session in RAM.
    public static let shared = SherpaSpeakerEmbeddingProvider()

    private static let minimumSampleCount = 4_800 // ~0.3 s at 16 kHz

    private let engine = ExtractorEngine()

    private init() {}

    public static var isModelInstalled: Bool {
        locateModelFile() != nil
    }

    public static var modelDisplayName: String? {
        locateModelFile().map(displayName(for:))
    }

    public static func locateModelFile() -> URL? {
        SherpaModelLocator.findModel(subpath: "speaker-id") { directory in
            SherpaModelLocator.preferredOnnxFile(in: directory, preferInt8: false)
        }
    }

    public static func displayName(for modelURL: URL) -> String {
        let lower = modelURL.lastPathComponent.lowercased()
        if lower.contains("campplus") {
            return "CAM++ Neural"
        }
        if lower.contains("wespeaker") {
            return "WeSpeaker ResNet34"
        }
        return "Neural Speaker ID"
    }

    /// Preloads the ONNX speaker-embedding extractor asynchronously on utility
    /// priority so the first live utterance or enrollment phrase has no cold start.
    public func warmUp() {
        let engine = self.engine
        Task.detached(priority: .utility) {
            await engine.warmUp()
        }
    }

    /// Extracts an L2-normalized neural speaker embedding from 16 kHz mono float samples.
    /// Returns `nil` when no model is installed, audio is shorter than ~0.3 s, or extraction fails.
    public func extractEmbedding(
        from samples: [Float],
        sampleRate: Int32 = 16_000
    ) async -> (embedding: [Float], modelName: String)? {
        guard samples.count >= Self.minimumSampleCount,
              Self.locateModelFile() != nil else {
            return nil
        }

        let engine = self.engine
        return await Task.detached(priority: .userInitiated) {
            await engine.extract(samples: samples, sampleRate: sampleRate)
        }.value
    }
}

// MARK: - Warm Resident ONNX Extractor Actor

private actor ExtractorEngine {
    private struct ExtractorHandle: @unchecked Sendable {
        let pointer: OpaquePointer
        let dimension: Int
        let modelPath: String
        let modelName: String
    }

    private var handle: ExtractorHandle?

    deinit {
        if let handle {
            SherpaOnnxDestroySpeakerEmbeddingExtractor(handle.pointer)
        }
    }

    func warmUp() {
        _ = ensureExtractor()
    }

    func extract(
        samples: [Float],
        sampleRate: Int32
    ) -> (embedding: [Float], modelName: String)? {
        guard let extractor = ensureExtractor() else {
            return nil
        }

        guard let stream = SherpaOnnxSpeakerEmbeddingExtractorCreateStream(extractor.pointer) else {
            return nil
        }
        defer { SherpaOnnxDestroyOnlineStream(stream) }

        samples.withUnsafeBufferPointer { buffer in
            guard let baseAddress = buffer.baseAddress, !buffer.isEmpty else { return }
            SherpaOnnxOnlineStreamAcceptWaveform(
                stream,
                sampleRate,
                baseAddress,
                Int32(buffer.count)
            )
        }

        SherpaOnnxOnlineStreamInputFinished(stream)

        guard SherpaOnnxSpeakerEmbeddingExtractorIsReady(extractor.pointer, stream) != 0 else {
            return nil
        }

        guard let rawEmbedding = SherpaOnnxSpeakerEmbeddingExtractorComputeEmbedding(
            extractor.pointer,
            stream
        ) else {
            return nil
        }
        defer { SherpaOnnxSpeakerEmbeddingExtractorDestroyEmbedding(rawEmbedding) }

        let count = extractor.dimension
        guard count > 0 else { return nil }

        let rawVector = Array(UnsafeBufferPointer(start: rawEmbedding, count: count))
        guard let normalized = SpeakerVoiceProfile.l2Normalized(rawVector) else {
            return nil
        }

        return (normalized, extractor.modelName)
    }

    private func ensureExtractor() -> ExtractorHandle? {
        guard let modelURL = SherpaSpeakerEmbeddingProvider.locateModelFile() else {
            return nil
        }

        if let existing = handle, existing.modelPath == modelURL.path {
            return existing
        }

        if let stale = handle {
            SherpaOnnxDestroySpeakerEmbeddingExtractor(stale.pointer)
            handle = nil
        }

        let cModel = strdup(modelURL.path)
        let cProvider = strdup("cpu")
        defer {
            free(cModel)
            free(cProvider)
        }

        var config = SherpaOnnxSpeakerEmbeddingExtractorConfig()
        config.model = UnsafePointer(cModel)
        config.num_threads = 2
        config.debug = 0
        config.provider = UnsafePointer(cProvider)

        guard let pointer = withUnsafePointer(to: &config, {
            SherpaOnnxCreateSpeakerEmbeddingExtractor($0)
        }) else {
            print("⚠️ SherpaSpeakerID: failed to initialize extractor from \(modelURL.path)")
            return nil
        }

        let dim = Int(SherpaOnnxSpeakerEmbeddingExtractorDim(pointer))
        guard dim > 0 else {
            SherpaOnnxDestroySpeakerEmbeddingExtractor(pointer)
            print("⚠️ SherpaSpeakerID: invalid embedding dimension (\(dim)) for \(modelURL.lastPathComponent)")
            return nil
        }

        let modelName = SherpaSpeakerEmbeddingProvider.displayName(for: modelURL)
        let created = ExtractorHandle(
            pointer: pointer,
            dimension: dim,
            modelPath: modelURL.path,
            modelName: modelName
        )
        self.handle = created
        print("🗣️ SherpaSpeakerID: loaded \(modelName) (\(dim)-dim) from \(modelURL.lastPathComponent)")
        return created
    }
}
