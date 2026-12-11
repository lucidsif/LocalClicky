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
            let gate = ResumeOnce(continuation: continuation)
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

    // MARK: - Synchronous Vision pipeline (background queue only)

    private static func recognizeSync(
        inJPEG jpegData: Data,
        cropRectInImagePixels: CGRect?,
        accurate: Bool,
        maxCharacters: Int
    ) -> String {
        guard let source = CGImageSourceCreateWithData(jpegData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            return ""
        }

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

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = accurate ? .accurate : .fast
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        let handler = VNImageRequestHandler(cgImage: targetImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return ""
        }

        guard let observations = request.results, !observations.isEmpty else { return "" }
        return formatObservations(observations, maxCharacters: maxCharacters)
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
    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<String, Never>?

        init(continuation: CheckedContinuation<String, Never>) {
            self.continuation = continuation
        }

        func finish(_ text: String) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: text)
        }
    }
}
