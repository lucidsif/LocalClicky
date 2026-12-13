//
//  ScreenTextRecognizer.swift
//  LocalClicky
//
//  100% on-device Apple Vision OCR (`VNRecognizeTextRequest`) for reading text
//  inside a user's circled/underlined region or close-up crop. Never touches
//  the network, always executes off the main actor, and enforces a hard wall-
//  clock timeout so OCR can never stall a voice turn.
//

import AppKit
import CoreGraphics
import Foundation
import ImageIO
import LocalBrainKit
import Vision

enum ScreenTextRecognizer {
    /// Runs 100% on-device Apple Vision text recognition (`VNRecognizeTextRequest`) on a JPEG
    /// (optionally cropped to `cropRectInImagePixels` in top-left image pixel coordinates).
    /// Never touches the network, runs off the main actor, and returns reading-order text
    /// clipped to `maxCharacters` (or empty string on failure/timeout).
    static func recognizeText(
        inJPEG jpegData: Data,
        cropRectInImagePixels: CGRect? = nil,
        accurate: Bool = true,
        maxCharacters: Int = 800,
        timeoutSeconds: Double = 0.6
    ) async -> String {
        guard !jpegData.isEmpty, maxCharacters > 0, timeoutSeconds > 0 else { return "" }
        return await withCheckedContinuation { continuation in
            let gate = ResumeOnce<String>(continuation: continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                let text = recognizeSync(
                    inJPEG: jpegData,
                    cropRectInImagePixels: cropRectInImagePixels,
                    accurate: accurate,
                    maxCharacters: maxCharacters
                )
                gate.finish(text)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) {
                gate.finish("")
            }
        }
    }

    /// Runs 100% on-device Apple Vision text recognition (`VNRecognizeTextRequest`) on a JPEG
    /// and returns bounding-boxed OCR hits in top-left screenshot pixel coordinates, ordered
    /// top-to-bottom then left-to-right and capped at `maxBoxes` (or empty on failure/timeout).
    static func recognizeTextBoxes(
        inJPEG jpegData: Data,
        accurate: Bool = false,
        maxBoxes: Int = 90,
        timeoutSeconds: Double = 0.7
    ) async -> [OCRTextBox] {
        guard !jpegData.isEmpty, maxBoxes > 0, timeoutSeconds > 0 else { return [] }
        return await withCheckedContinuation { continuation in
            let gate = ResumeOnce<[OCRTextBox]>(continuation: continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                let boxes = recognizeBoxesSync(
                    inJPEG: jpegData,
                    accurate: accurate,
                    maxBoxes: maxBoxes
                )
                gate.finish(boxes)
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + timeoutSeconds) {
                gate.finish([])
            }
        }
    }

    // MARK: - Synchronous Vision pipeline (background queue only)

    private static func decodeCGImage(from jpegData: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil) else {
            return nil
        }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func runVisionTextRequest(
        on targetImage: CGImage,
        accurate: Bool
    ) -> [VNRecognizedTextObservation] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: targetImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        return request.results ?? []
    }

    private static func recognizeSync(
        inJPEG jpegData: Data,
        cropRectInImagePixels: CGRect?,
        accurate: Bool,
        maxCharacters: Int
    ) -> String {
        guard let cgImage = decodeCGImage(from: jpegData) else { return "" }

        let targetImage: CGImage
        if let cropRectInImagePixels {
            let imageRect = CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height)
            let clamped = cropRectInImagePixels.integral.intersection(imageRect)
            guard !clamped.isNull, clamped.width >= 1, clamped.height >= 1,
                  let cropped = cgImage.cropping(to: clamped) else {
                return ""
            }
            targetImage = cropped
        } else {
            targetImage = cgImage
        }

        let observations = runVisionTextRequest(on: targetImage, accurate: accurate)
        guard !observations.isEmpty else { return "" }
        return formatObservations(observations, maxCharacters: maxCharacters)
    }

    private static func recognizeBoxesSync(
        inJPEG jpegData: Data,
        accurate: Bool,
        maxBoxes: Int
    ) -> [OCRTextBox] {
        guard let cgImage = decodeCGImage(from: jpegData),
              cgImage.width > 0,
              cgImage.height > 0 else {
            return []
        }

        let observations = runVisionTextRequest(on: cgImage, accurate: accurate)
        guard !observations.isEmpty else { return [] }

        let imageWidth = CGFloat(cgImage.width)
        let imageHeight = CGFloat(cgImage.height)

        struct RankedBox {
            let band: Int
            let box: OCRTextBox
        }

        var ranked: [RankedBox] = []
        ranked.reserveCapacity(observations.count)

        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let collapsed = collapseInlineWhitespace(candidate.string)
            guard !collapsed.isEmpty else { continue }

            let bbox = observation.boundingBox
            let x = bbox.minX * imageWidth
            let y = (1.0 - bbox.maxY) * imageHeight
            let w = bbox.width * imageWidth
            let h = bbox.height * imageHeight
            guard w >= 1, h >= 1 else { continue }

            let band = Int(floor((1.0 - bbox.midY) * 40.0))
            let rect = CGRect(x: x, y: y, width: w, height: h)
            ranked.append(RankedBox(band: band, box: OCRTextBox(text: collapsed, rectInImagePixels: rect)))
        }

        guard !ranked.isEmpty else { return [] }

        ranked.sort { lhs, rhs in
            if lhs.band != rhs.band { return lhs.band < rhs.band }
            if lhs.box.rectInImagePixels.minX != rhs.box.rectInImagePixels.minX {
                return lhs.box.rectInImagePixels.minX < rhs.box.rectInImagePixels.minX
            }
            return lhs.box.rectInImagePixels.minY < rhs.box.rectInImagePixels.minY
        }

        return Array(ranked.prefix(maxBoxes).map(\.box))
    }

    private struct RecognizedPiece {
        let band: Int
        let minX: CGFloat
        let text: String
    }

    /// Orders Vision observations top-to-bottom, left-to-right (accounting for
    /// Vision's bottom-left normalized coordinate system), joins same-line pieces
    /// with spaces and distinct lines with newlines, collapses redundant
    /// whitespace, and clips to `maxCharacters`.
    private static func formatObservations(
        _ observations: [VNRecognizedTextObservation],
        maxCharacters: Int
    ) -> String {
        var pieces: [RecognizedPiece] = []
        pieces.reserveCapacity(observations.count)

        for observation in observations {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let collapsed = collapseInlineWhitespace(candidate.string)
            guard !collapsed.isEmpty else { continue }
            let band = Int(floor((1.0 - observation.boundingBox.midY) * 40.0))
            pieces.append(RecognizedPiece(band: band, minX: observation.boundingBox.minX, text: collapsed))
        }

        guard !pieces.isEmpty else { return "" }

        pieces.sort { lhs, rhs in
            if lhs.band != rhs.band { return lhs.band < rhs.band }
            return lhs.minX < rhs.minX
        }

        var lines: [String] = []
        var currentBand = pieces[0].band
        var currentLineParts: [String] = [pieces[0].text]

        for piece in pieces.dropFirst() {
            if piece.band == currentBand {
                currentLineParts.append(piece.text)
            } else {
                let line = collapseInlineWhitespace(currentLineParts.joined(separator: " "))
                if !line.isEmpty { lines.append(line) }
                currentBand = piece.band
                currentLineParts = [piece.text]
            }
        }
        let lastLine = collapseInlineWhitespace(currentLineParts.joined(separator: " "))
        if !lastLine.isEmpty { lines.append(lastLine) }

        let combined = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard combined.count > maxCharacters else { return combined }
        return String(combined.prefix(maxCharacters)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func collapseInlineWhitespace(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - Timeout gate

    /// Resumes the caller exactly once: when Vision finishes or the timeout
    /// fires, whichever comes first.
    private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?

        init(continuation: CheckedContinuation<Value, Never>) {
            self.continuation = continuation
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
