//
//  OnDeviceIconDetector.swift
//  LocalClicky
//
//  100% local, zero-cloud, zero-Studio-VRAM on-device UI icon & button detector
//  using Apple Core ML (ANE + GPU + CPU) when a local detector model is installed
//  and falling back to Vision's on-device ANE rectangle contour detector.
//  Always runs off the main actor under a strict wall-clock timeout guard.
//

import CoreGraphics
import CoreML
import Foundation
import ImageIO
import LocalBrainKit
import Vision

enum OnDeviceIconDetector {
    private static let modelCache = CoreMLModelCache()

    // MARK: - Model Discovery (100% local)

    /// Searches local Application Support model directories and the app bundle for
    /// an installed UI icon detector model without touching the network.
    static func installedCoreMLModelURL() -> URL? {
        let modelsDirectory = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library", isDirectory: true)
            .appendingPathComponent("Application Support", isDirectory: true)
            .appendingPathComponent("LocalClicky", isDirectory: true)
            .appendingPathComponent("models", isDirectory: true)

        let compiledURL = modelsDirectory.appendingPathComponent("ui-icon-detector.mlmodelc")
        if FileManager.default.fileExists(atPath: compiledURL.path) {
            return compiledURL
        }

        let packageURL = modelsDirectory.appendingPathComponent("ui-icon-detector.mlpackage")
        if FileManager.default.fileExists(atPath: packageURL.path) {
            return packageURL
        }

        if let bundleURL = Bundle.main.url(forResource: "ui-icon-detector", withExtension: "mlmodelc") {
            return bundleURL
        }

        return nil
    }

    // MARK: - Serial Inference Queue

    private static let inferenceQueue = DispatchQueue(
        label: "com.localclicky.on-device-icon-detector",
        qos: .userInitiated
    )

    // MARK: - Public Async APIs

    /// Detects UI icons/buttons in encoded JPEG bytes off the main actor within `timeoutSeconds`.
    static func detectIcons(
        inJPEG jpegData: Data,
        minConfidence: Float = 0.45,
        maxResults: Int = 24,
        timeoutSeconds: Double = 0.08
    ) async -> (elements: [DetectedUIElement], backend: VisualElementSource, elapsedMs: Double) {
        guard !jpegData.isEmpty, maxResults > 0, timeoutSeconds > 0 else {
            return ([], .visionContour, 0)
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<DetectionPayload, Never>) in
            let gate = ResumeOnce<DetectionPayload>(continuation: continuation)

            inferenceQueue.async {
                guard !gate.hasFinished else { return }
                guard let cgImage = decodeCGImage(from: jpegData) else {
                    gate.finish(DetectionPayload(
                        elements: [],
                        backend: .visionContour,
                        elapsedMs: elapsedMs(since: startNs)
                    ))
                    return
                }
                let detected = detectSync(
                    inCGImage: cgImage,
                    minConfidence: minConfidence,
                    maxResults: maxResults,
                    startNs: startNs
                )
                gate.finish(detected)
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) {
                gate.finish(DetectionPayload(
                    elements: [],
                    backend: .visionContour,
                    elapsedMs: elapsedMs(since: startNs)
                ))
            }
        }

        return (result.elements, result.backend, result.elapsedMs)
    }

    /// Detects UI icons/buttons in a `CGImage` off the main actor within `timeoutSeconds`.
    static func detectIcons(
        inCGImage cgImage: CGImage,
        minConfidence: Float = 0.45,
        maxResults: Int = 24,
        timeoutSeconds: Double = 0.08
    ) async -> (elements: [DetectedUIElement], backend: VisualElementSource, elapsedMs: Double) {
        guard cgImage.width > 0, cgImage.height > 0, maxResults > 0, timeoutSeconds > 0 else {
            return ([], .visionContour, 0)
        }

        let startNs = DispatchTime.now().uptimeNanoseconds
        let result = await withCheckedContinuation { (continuation: CheckedContinuation<DetectionPayload, Never>) in
            let gate = ResumeOnce<DetectionPayload>(continuation: continuation)

            inferenceQueue.async {
                guard !gate.hasFinished else { return }
                let detected = detectSync(
                    inCGImage: cgImage,
                    minConfidence: minConfidence,
                    maxResults: maxResults,
                    startNs: startNs
                )
                gate.finish(detected)
            }

            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) {
                gate.finish(DetectionPayload(
                    elements: [],
                    backend: .visionContour,
                    elapsedMs: elapsedMs(since: startNs)
                ))
            }
        }

        return (result.elements, result.backend, result.elapsedMs)
    }

    // MARK: - Synchronous Pipeline (Background Queue Only)

    private static func decodeCGImage(from jpegData: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func detectSync(
        inCGImage cgImage: CGImage,
        minConfidence: Float,
        maxResults: Int,
        startNs: UInt64
    ) -> DetectionPayload {
        if let modelURL = installedCoreMLModelURL(),
           let coreMLDetections = runTier1CoreML(
               on: cgImage,
               modelURL: modelURL,
               minConfidence: minConfidence,
               maxResults: maxResults
           ) {
            return DetectionPayload(
                elements: coreMLDetections,
                backend: .coreMLANE,
                elapsedMs: elapsedMs(since: startNs)
            )
        }

        let contourDetections = runTier2VisionContour(
            on: cgImage,
            minConfidence: minConfidence,
            maxResults: maxResults
        )
        return DetectionPayload(
            elements: contourDetections,
            backend: .visionContour,
            elapsedMs: elapsedMs(since: startNs)
        )
    }

    // MARK: - Tier 1: Core ML ANE Object Detector

    private static func runTier1CoreML(
        on cgImage: CGImage,
        modelURL: URL,
        minConfidence: Float,
        maxResults: Int
    ) -> [DetectedUIElement]? {
        guard let visionModel = modelCache.loadVisionModel(from: modelURL) else {
            return nil
        }

        let request = VNCoreMLRequest(model: visionModel)
        request.imageCropAndScaleOption = .scaleFill

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return nil
        }

        guard let observations = request.results as? [VNRecognizedObjectObservation] else {
            return nil
        }

        let imageWidth = CGFloat(cgImage.width)
        let imageHeight = CGFloat(cgImage.height)

        var raw: [DetectedUIElement] = []
        raw.reserveCapacity(observations.count)

        for observation in observations {
            guard observation.confidence >= minConfidence else { continue }
            guard let rect = topLeftPixelRect(
                fromVisionNormalizedBox: observation.boundingBox,
                imageWidth: imageWidth,
                imageHeight: imageHeight
            ) else {
                continue
            }

            let rawLabel = observation.labels.first?.identifier
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let label = rawLabel.isEmpty ? "icon" : rawLabel

            raw.append(DetectedUIElement(
                boxInImagePixels: rect,
                confidence: observation.confidence,
                label: label,
                source: .coreMLANE
            ))
        }

        return VisualElementNMS.suppress(raw, maxResults: maxResults)
    }

    // MARK: - Tier 2: Zero-Dependency Apple Vision ANE Rectangle Fallback

    private static func runTier2VisionContour(
        on cgImage: CGImage,
        minConfidence: Float,
        maxResults: Int
    ) -> [DetectedUIElement] {
        let request = VNDetectRectanglesRequest()
        request.maximumObservations = 32
        request.minimumConfidence = max(0.55, minConfidence)
        request.minimumAspectRatio = 0.45
        request.maximumAspectRatio = 1.0
        request.minimumSize = 0.012
        request.quadratureTolerance = 20

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        guard let observations = request.results, !observations.isEmpty else {
            return []
        }

        let imageWidth = CGFloat(cgImage.width)
        let imageHeight = CGFloat(cgImage.height)
        let imageArea = imageWidth * imageHeight
        guard imageArea > 0 else { return [] }

        var raw: [DetectedUIElement] = []
        raw.reserveCapacity(observations.count)

        for observation in observations {
            guard observation.confidence >= minConfidence else { continue }
            guard let rect = topLeftPixelRect(
                fromVisionNormalizedBox: observation.boundingBox,
                imageWidth: imageWidth,
                imageHeight: imageHeight
            ) else {
                continue
            }

            guard rect.width >= 14, rect.width <= 140,
                  rect.height >= 14, rect.height <= 140 else {
                continue
            }
            guard (rect.width * rect.height) < (imageArea * 0.18) else {
                continue
            }

            raw.append(DetectedUIElement(
                boxInImagePixels: rect,
                confidence: observation.confidence,
                label: "icon",
                source: .visionContour
            ))
        }

        return VisualElementNMS.suppress(raw, maxResults: maxResults)
    }

    // MARK: - Coordinate & Timing Helpers

    private static func topLeftPixelRect(
        fromVisionNormalizedBox bbox: CGRect,
        imageWidth: CGFloat,
        imageHeight: CGFloat
    ) -> CGRect? {
        let x = bbox.minX * imageWidth
        let y = (1.0 - bbox.maxY) * imageHeight
        let w = bbox.width * imageWidth
        let h = bbox.height * imageHeight

        guard x.isFinite, y.isFinite, w.isFinite, h.isFinite, w >= 1, h >= 1 else {
            return nil
        }

        return CGRect(x: x, y: y, width: w, height: h)
    }

    private static func elapsedMs(since startNs: UInt64) -> Double {
        let endNs = DispatchTime.now().uptimeNanoseconds
        return Double(endNs >= startNs ? endNs - startNs : 0) / 1_000_000.0
    }

    // MARK: - Thread-Safe Cache & Timeout Gate

    private struct DetectionPayload: Sendable {
        let elements: [DetectedUIElement]
        let backend: VisualElementSource
        let elapsedMs: Double
    }

    private final class CoreMLModelCache: @unchecked Sendable {
        private let lock = NSLock()
        private var cachedPath: String?
        private var cachedModDate: Date?
        private var cachedModel: VNCoreMLModel?
        private var failedSignature: (path: String, modDate: Date?)?

        func loadVisionModel(from url: URL) -> VNCoreMLModel? {
            let modDate = (try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate]) as? Date
            lock.lock()
            defer { lock.unlock() }

            if cachedPath == url.path, cachedModDate == modDate, let cachedModel {
                return cachedModel
            }
            if let failed = failedSignature, failed.path == url.path, failed.modDate == modDate {
                return nil
            }

            let compiledURL: URL
            var createdTempCompiledURL = false
            if url.pathExtension.lowercased() == "mlmodelc" {
                compiledURL = url
            } else {
                do {
                    compiledURL = try MLModel.compileModel(at: url)
                    createdTempCompiledURL = true
                } catch {
                    failedSignature = (path: url.path, modDate: modDate)
                    return nil
                }
            }

            let config = MLModelConfiguration()
            config.computeUnits = .all

            do {
                let mlModel = try MLModel(contentsOf: compiledURL, configuration: config)
                let vnModel = try VNCoreMLModel(for: mlModel)
                cachedPath = url.path
                cachedModDate = modDate
                cachedModel = vnModel
                failedSignature = nil
                return vnModel
            } catch {
                if createdTempCompiledURL {
                    try? FileManager.default.removeItem(at: compiledURL)
                }
                failedSignature = (path: url.path, modDate: modDate)
                return nil
            }
        }
    }

    /// Resumes the caller exactly once: when detection finishes or the timeout
    /// fires, whichever comes first.
    private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?

        init(continuation: CheckedContinuation<Value, Never>) {
            self.continuation = continuation
        }

        var hasFinished: Bool {
            lock.lock()
            defer { lock.unlock() }
            return continuation == nil
        }

        func finish(_ value: Value) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }
}
