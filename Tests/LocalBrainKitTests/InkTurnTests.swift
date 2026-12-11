import XCTest
import CoreGraphics
import ImageIO
@testable import LocalBrainKit

final class InkTurnTests: XCTestCase {
    // Display 1000 x 600 points at AppKit (0, 0); screenshot 500 x 300 pixels.
    private let mapping = ScreenMapping(displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 600),
                                        displayWidthInPoints: 1000, displayHeightInPoints: 600,
                                        screenshotWidthInPixels: 500, screenshotHeightInPixels: 300)
    private let style = InkPalette.resolve(preset: .standard, increaseContrast: false,
                                           differentiateWithoutColor: false, reduceMotion: false,
                                           pointsToPixelsScale: 0.5).userInk

    /// A full circle in GLOBAL AppKit points (y up), centre (400, 300).
    private func circle(center: CGPoint = CGPoint(x: 400, y: 300), radius: Double = 80) -> [InkSample] {
        (0...48).map { step in
            let angle = 2 * Double.pi * Double(step) / 48
            return InkSample(point: CGPoint(x: center.x + radius * cos(angle), y: center.y + radius * sin(angle)),
                             time: Double(step) * 0.016)
        }
    }

    private func makeJPEG(width: Int, height: Int, gray: CGFloat = 0.5) -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(CGColor(colorSpace: space, components: [gray, gray, gray, 1])!)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!,
                                   [kCGImageDestinationLossyCompressionQuality: 0.95] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return data as Data
    }

    private func decode(_ data: Data) -> CGImage? {
        CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
    }

    func testCircleIsAnalysedAndWorded() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        XCTAssertEqual(result.markCount, 1)
        XCTAssertEqual(result.analysis.marks.first?.kind, .circle)
        XCTAssertEqual(result.singleMarkKind, .circle)
        XCTAssertEqual(result.gestureSummary, "The user drew 1 mark while speaking: circled an area in the center.")
    }

    func testRegionNamesUseTheTopLeftFlip() throws {
        // AppKit y 520 is near the TOP of a 600 pt display.
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(center: CGPoint(x: 120, y: 520), radius: 60),
                                                   mapping: mapping))
        XCTAssertEqual(result.gestureSummary, "The user drew 1 mark while speaking: circled an area in the top left.")
    }

    func testMarkPointsLandInScreenshotPixels() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        // Centre (400, 300) AppKit is display-local (400, 300), pixel (200, 150).
        let bounds = result.boundsInImagePixels
        XCTAssertEqual(bounds.midX, 200, accuracy: 1)
        XCTAssertEqual(bounds.midY, 150, accuracy: 1)
        XCTAssertEqual(bounds.width, 80, accuracy: 1)
        XCTAssertEqual(result.strokesInImagePixels.count, 1)
    }

    func testJiggleGivesNoInk() {
        let jiggle = (0..<6).map { InkSample(point: CGPoint(x: 300 + Double($0 % 2) * 3, y: 300), time: Double($0) * 0.02) }
        XCTAssertNil(InkTurn.analyze(globalSamples: jiggle, mapping: mapping))
    }

    func testEmptyAndOffDisplaySamplesGiveNoInk() {
        XCTAssertNil(InkTurn.analyze(globalSamples: [], mapping: mapping))
        XCTAssertNil(InkTurn.analyze(globalSamples: circle(center: CGPoint(x: 3000, y: 300)), mapping: mapping))
    }

    func testOnlySamplesOnThisDisplayCount() throws {
        let mixed = circle() + circle(center: CGPoint(x: 3000, y: 300))
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: mixed, mapping: mapping))
        XCTAssertEqual(result.markCount, 1)
        XCTAssertEqual(result.boundsInImagePixels.midX, 200, accuracy: 1)
    }

    func testProbePointsAreInsideTheDisplay() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        XCTAssertGreaterThanOrEqual(result.probePointsInDisplayPoints.count, 36)
        for point in result.probePointsInDisplayPoints {
            XCTAssertTrue(CGRect(x: 0, y: 0, width: 1000, height: 600).contains(point))
        }
    }

    func testRenderKeepsTheSizeAndAddsACrop() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        let source = makeJPEG(width: 500, height: 300)
        let images = try XCTUnwrap(InkTurn.render(jpegData: source, analysis: result, style: style))
        let composited = try XCTUnwrap(decode(images.compositedJPEG))
        XCTAssertEqual(composited.width, 500)
        XCTAssertEqual(composited.height, 300)
        XCTAssertNotEqual(images.compositedJPEG, source)
        let crop = try XCTUnwrap(images.cropJPEG.flatMap(decode))
        XCTAssertLessThanOrEqual(max(crop.width, crop.height), 768)
        XCTAssertGreaterThan(crop.width, 100)
    }

    func testInkLandsOnTheRingInTheComposite() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        let images = try XCTUnwrap(InkTurn.render(jpegData: makeJPEG(width: 500, height: 300), analysis: result, style: style))
        let image = try XCTUnwrap(decode(images.compositedJPEG))
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: 500 * 300 * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 500, height: 300, bitsPerComponent: 8, bytesPerRow: 2000,
                                    space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: 500, height: 300))
        }
        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let o = (y * 500 + x) * 4
            return (Int(bytes[o]), Int(bytes[o + 1]), Int(bytes[o + 2]))
        }
        // The ring's rightmost point is image pixel (240, 150): yellow core.
        let ring = rgb(240, 150)
        XCTAssertGreaterThan(ring.0, 180)
        XCTAssertGreaterThan(ring.1, 160)
        XCTAssertLessThan(ring.2, 150)
        // The centre of the circle is untouched grey.
        let centre = rgb(200, 150)
        XCTAssertEqual(centre.0, 128, accuracy: 6)
    }

    func testRenderFailsOnGarbageJPEG() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        XCTAssertNil(InkTurn.render(jpegData: Data([1, 2, 3]), analysis: result, style: style))
    }

    func testPauseOnlyStrokeStillComposites() throws {
        // A drift, a long hold, a drift: each moving piece is under 30 pt, so
        // there are no marks, but the hold is a dwell and the stroke is usable.
        var samples = (0...8).map { InkSample(point: CGPoint(x: 300 + Double($0) * 2, y: 300), time: Double($0) * 0.016) }
        samples += (1...30).map { InkSample(point: CGPoint(x: 316 + Double($0 % 2), y: 300), time: 0.2 + Double($0) * 0.05) }
        samples += (1...8).map { InkSample(point: CGPoint(x: 316 + Double($0) * 2, y: 300), time: 1.8 + Double($0) * 0.016) }
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: samples, mapping: mapping))
        XCTAssertEqual(result.markCount, 0)
        XCTAssertEqual(result.analysis.dwells.count, 1)
        XCTAssertEqual(result.strokesInImagePixels.count, 1)
        XCTAssertEqual(result.strokesInImagePixels[0].count, 1)
        XCTAssertTrue(result.gestureSummary.hasPrefix("The user paused about"))
        XCTAssertNotNil(InkTurn.render(jpegData: makeJPEG(width: 500, height: 300), analysis: result, style: style))
    }

    // MARK: - the model's copy of the ink

    /// Raw sRGB bytes of an image, 4 per pixel, top-left origin.
    private func pixels(of image: CGImage) -> [UInt8] {
        let width = image.width, height = image.height
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
        return bytes
    }

    /// Core-yellow, the standard preset's user ink core (0xF0E442), with room for JPEG.
    private func isCoreYellow(_ bytes: [UInt8], at offset: Int) -> Bool {
        bytes[offset] > 190 && bytes[offset + 1] > 180 && bytes[offset + 2] < 130
    }

    func testTheCoreIsAtLeastThreePixelsAtTheExternalDisplayScale() throws {
        // A 2560 pt display captured at 1152 px: points to pixels is 0.45, so the
        // 4 pt core is 1.8 px in the screenshot. The model's copy is floored at 3.
        let external = InkPalette.resolve(preset: .standard, increaseContrast: false,
                                          differentiateWithoutColor: false, reduceMotion: false,
                                          pointsToPixelsScale: 0.45).userInk
        XCTAssertEqual(try XCTUnwrap(external.layers.last).width, 1.8, accuracy: 1e-9)

        // A vertical stroke down the image column x = 200 on a 500 x 300 grey image.
        let samples = (0...40).map { InkSample(point: CGPoint(x: 400, y: 400 + Double($0) * 4), time: Double($0) * 0.016) }
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: samples, mapping: mapping))
        let images = try XCTUnwrap(InkTurn.render(jpegData: makeJPEG(width: 500, height: 300), analysis: result, style: external))
        let image = try XCTUnwrap(decode(images.compositedJPEG))
        let bytes = pixels(of: image)
        // Coverage of the yellow core along a row across the stroke, mid-way down
        // it. Each pixel counts by how yellow it is (red and green over blue: zero
        // for the grey ground and the white and dark casings, 168 for the full
        // core), so anti-aliased edges add up to the stroke's real width.
        let row = Int(result.boundsInImagePixels.midY)
        let rowStart = row * 500 * 4
        var width = 0.0
        for x in 0..<500 {
            let offset = rowStart + x * 4
            let yellowness = (Double(bytes[offset]) + Double(bytes[offset + 1])) / 2 - Double(bytes[offset + 2])
            width += min(1, max(0, yellowness / 168))
        }
        XCTAssertGreaterThanOrEqual(width, 2.7, "the core must be about 3 px wide in the model's copy")
        XCTAssertLessThanOrEqual(width, 3.5)
    }

    func testTheCloseUpIsCutFromTheCleanCaptureAndHasNoInk() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        let images = try XCTUnwrap(InkTurn.render(jpegData: makeJPEG(width: 500, height: 300), analysis: result, style: style))
        let crop = try XCTUnwrap(images.cropJPEG.flatMap(decode))
        let bytes = pixels(of: crop)
        var inked = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) {
            // The clean capture is flat grey (128); any pixel far from it is ink.
            let deviation = abs(Int(bytes[offset]) - 128) + abs(Int(bytes[offset + 1]) - 128) + abs(Int(bytes[offset + 2]) - 128)
            if deviation > 60 { inked += 1 }
        }
        XCTAssertEqual(inked, 0, "the close-up must show the marked area without the ink")
        // The full image keeps the ink.
        let full = pixels(of: try XCTUnwrap(decode(images.compositedJPEG)))
        var yellow = 0
        for offset in stride(from: 0, to: full.count, by: 4) where isCoreYellow(full, at: offset) { yellow += 1 }
        XCTAssertGreaterThan(yellow, 50)
    }

    func testMarkedCloseUpKeepsTheYellowRingInsideTheCroppedArea() throws {
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        let images = try XCTUnwrap(InkTurn.render(jpegData: makeJPEG(width: 500, height: 300), analysis: result, style: style))
        let markedCrop = try XCTUnwrap(images.markedCropJPEG.flatMap(decode))
        XCTAssertLessThanOrEqual(markedCrop.width, 500)
        XCTAssertLessThanOrEqual(markedCrop.height, 300)
        let bytes = pixels(of: markedCrop)
        var yellow = 0
        for offset in stride(from: 0, to: bytes.count, by: 4) where isCoreYellow(bytes, at: offset) { yellow += 1 }
        XCTAssertGreaterThan(yellow, 50, "the marked close-up must carry the highlight ring inside the focused crop")
    }

    // MARK: - Intentional selection marks & tight OCR crops

    private func oval(
        center: CGPoint = CGPoint(x: 400, y: 300),
        radiusX: Double,
        radiusY: Double,
        startDegrees: Double = 0,
        sweepDegrees: Double = 360,
        steps: Int = 48,
        startTime: Double = 0,
        dt: Double = 0.016
    ) -> [InkSample] {
        (0...steps).map { step in
            let fraction = Double(step) / Double(steps)
            let radians = (startDegrees + sweepDegrees * fraction) * Double.pi / 180
            return InkSample(
                point: CGPoint(x: center.x + radiusX * cos(radians), y: center.y + radiusY * sin(radians)),
                time: startTime + Double(step) * dt
            )
        }
    }

    private func straightLine(
        from start: CGPoint,
        to end: CGPoint,
        steps: Int = 20,
        startTime: Double = 0,
        dt: Double = 0.016
    ) -> [InkSample] {
        (0...steps).map { step in
            let t = CGFloat(step) / CGFloat(steps)
            return InkSample(
                point: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t),
                time: startTime + Double(step) * dt
            )
        }
    }

    func testFlatSingleLineOvalIsIntentionalSelectionMark() throws {
        // 110 x 16 pt oval circling a single-line phrase like "headless node".
        let closedFlatOval = oval(radiusX: 55, radiusY: 8, startDegrees: 0, sweepDegrees: 360)
        let closedResult = try XCTUnwrap(InkTurn.analyze(globalSamples: closedFlatOval, mapping: mapping))
        XCTAssertTrue(closedResult.hasIntentionalSelectionMark,
                      "A flat 110x16 pt oval around a single-line phrase must be accepted as intentional")

        // Slightly open ~305° hand-drawn 110 x 16 pt oval classified as .scribble.
        let openFlatOval = oval(radiusX: 55, radiusY: 8, startDegrees: 0, sweepDegrees: 305)
        let openResult = try XCTUnwrap(InkTurn.analyze(globalSamples: openFlatOval, mapping: mapping))
        XCTAssertEqual(openResult.singleMarkKind, .scribble)
        XCTAssertTrue(openResult.hasIntentionalSelectionMark,
                      "A slightly open flat 110x16 pt hand-drawn oval must still be accepted as intentional")
    }

    func testSlowPausedTwoHalfCircleIsIntentionalSelectionMark() throws {
        // Draw left half (90°..270°), pause 0.7 s (>= InkStroke.markSplitDuration), then right half (270°..450°).
        let center = CGPoint(x: 400, y: 300)
        let firstHalf = oval(center: center, radiusX: 55, radiusY: 22, startDegrees: 90, sweepDegrees: 180, steps: 24, startTime: 0, dt: 0.02)
        let pausePoint = try XCTUnwrap(firstHalf.last?.point)
        let pauseSamples = (1...14).map { step in
            InkSample(
                point: CGPoint(x: pausePoint.x + Double(step % 2) * 0.5, y: pausePoint.y),
                time: 0.48 + Double(step) * 0.05
            )
        }
        let secondHalf = oval(center: center, radiusX: 55, radiusY: 22, startDegrees: 270, sweepDegrees: 180, steps: 24, startTime: 1.20, dt: 0.02)

        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: firstHalf + pauseSamples + secondHalf, mapping: mapping))
        XCTAssertEqual(result.markCount, 2, "The 0.7 s pause should split the slow circle into 2 marks")
        XCTAssertTrue(result.analysis.marks.allSatisfy { !InkTurnAnalysis.isIntentionalSelectionMark($0) },
                      "Neither individual half-arc should qualify on its own")
        XCTAssertTrue(result.hasIntentionalSelectionMark,
                      "The combined two-half stroke encloses the phrase and must pass hasIntentionalSelectionMark")
    }

    func testIncidentalDriftSlidesTwitchesAndOpenArcsAreStillRejected() throws {
        // 1. Wandering multi-segment mouse drift.
        var drift = straightLine(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 250, y: 380), steps: 10, startTime: 0)
        drift += straightLine(from: CGPoint(x: 250, y: 380), to: CGPoint(x: 310, y: 260), steps: 10, startTime: 0.2).dropFirst()
        drift += straightLine(from: CGPoint(x: 310, y: 260), to: CGPoint(x: 360, y: 340), steps: 10, startTime: 0.4).dropFirst()
        let driftResult = try XCTUnwrap(InkTurn.analyze(globalSamples: drift, mapping: mapping))
        XCTAssertFalse(driftResult.hasIntentionalSelectionMark, "Wandering drift must be rejected")

        // 2. Steep straight slide.
        let steepSlide = straightLine(from: CGPoint(x: 200, y: 120), to: CGPoint(x: 245, y: 420), steps: 24)
        let steepResult = try XCTUnwrap(InkTurn.analyze(globalSamples: steepSlide, mapping: mapping))
        XCTAssertFalse(steepResult.hasIntentionalSelectionMark, "Steep straight slides must be rejected")

        // 3. Tiny twitch (< 24 pt major span for outline, < 18 pt for circle).
        let tinyCircle = oval(radiusX: 6, radiusY: 6, startDegrees: 0, sweepDegrees: 360, steps: 24)
        let tinyCircleResult = try XCTUnwrap(InkTurn.analyze(globalSamples: tinyCircle, mapping: mapping))
        XCTAssertFalse(tinyCircleResult.hasIntentionalSelectionMark, "Tiny circles under minimumCircleSpan must be rejected")

        let tinyScribble = oval(radiusX: 10, radiusY: 6, startDegrees: 0, sweepDegrees: 290, steps: 24)
        let tinyScribbleResult = try XCTUnwrap(InkTurn.analyze(globalSamples: tinyScribble, mapping: mapping))
        XCTAssertEqual(tinyScribbleResult.singleMarkKind, .scribble)
        XCTAssertFalse(tinyScribbleResult.hasIntentionalSelectionMark, "Tiny scribbles under 24 pt must be rejected")

        // 4. Open C-arc (< 240°).
        let openCArc = oval(radiusX: 60, radiusY: 60, startDegrees: 0, sweepDegrees: 200, steps: 32)
        let openCResult = try XCTUnwrap(InkTurn.analyze(globalSamples: openCArc, mapping: mapping))
        XCTAssertFalse(openCResult.hasIntentionalSelectionMark, "Open C-arcs under 240° must be rejected")

        // 5. Unclosed wide scribble (gap >= 0.42 * diagonal).
        let unclosedArc = oval(radiusX: 60, radiusY: 60, startDegrees: 0, sweepDegrees: 250, steps: 36)
        let unclosedResult = try XCTUnwrap(InkTurn.analyze(globalSamples: unclosedArc, mapping: mapping))
        XCTAssertFalse(unclosedResult.hasIntentionalSelectionMark, "Unclosed scribbles with gap >= 0.42 * diagonal must be rejected")

        // 6. Two unrelated steep drift lines separated by a 0.7 s pause.
        let driftA = straightLine(from: CGPoint(x: 200, y: 120), to: CGPoint(x: 230, y: 260), steps: 14, startTime: 0, dt: 0.02)
        let pauseEnd = try XCTUnwrap(driftA.last?.point)
        let driftPause = (1...14).map { step in
            InkSample(point: CGPoint(x: pauseEnd.x, y: pauseEnd.y + Double(step % 2) * 0.5), time: 0.28 + Double(step) * 0.05)
        }
        let driftB = straightLine(from: pauseEnd, to: CGPoint(x: 290, y: 140), steps: 14, startTime: 1.0, dt: 0.02)
        let twoDriftResult = try XCTUnwrap(InkTurn.analyze(globalSamples: driftA + driftPause + driftB, mapping: mapping))
        XCTAssertEqual(twoDriftResult.markCount, 2)
        XCTAssertFalse(twoDriftResult.hasIntentionalSelectionMark, "Two paused drift lines must still be rejected")
    }

    func testTightOCRRectAroundCircleAndClampedToImageBounds() throws {
        let imageSize = CGSize(width: 500, height: 300)
        let centerResult = try XCTUnwrap(InkTurn.analyze(globalSamples: circle(), mapping: mapping))
        let tight = InkTurn.tightOCRRect(for: centerResult, imageSize: imageSize)
        XCTAssertEqual(tight.width, 100, accuracy: 2)
        XCTAssertEqual(tight.height, 103, accuracy: 2)
        XCTAssertTrue(CGRect(origin: .zero, size: imageSize).contains(tight))
        XCTAssertLessThan(tight.width, 200, "Tight OCR rect must be much tighter than the 320 px visual close-up")

        // Small flat oval tucked near the top-left corner of the display (AppKit y near 600 -> pixel y near 0).
        let cornerOval = oval(center: CGPoint(x: 35, y: 592), radiusX: 24, radiusY: 6, steps: 32)
        let cornerResult = try XCTUnwrap(InkTurn.analyze(globalSamples: cornerOval, mapping: mapping))
        let clamped = InkTurn.tightOCRRect(for: cornerResult, imageSize: imageSize)
        XCTAssertGreaterThanOrEqual(clamped.width, 40)
        XCTAssertGreaterThanOrEqual(clamped.height, 28)
        XCTAssertGreaterThanOrEqual(clamped.minX, 0)
        XCTAssertGreaterThanOrEqual(clamped.minY, 0)
        XCTAssertLessThanOrEqual(clamped.maxX, imageSize.width)
        XCTAssertLessThanOrEqual(clamped.maxY, imageSize.height)
    }

    func testTightOCRRectForHorizontalUnderlineCapturesBandAboveLine() throws {
        let imageSize = CGSize(width: 500, height: 300)
        // AppKit (300, 300) -> (520, 300) maps to screenshot pixels (150, 150) -> (260, 150).
        let underline = straightLine(from: CGPoint(x: 300, y: 300), to: CGPoint(x: 520, y: 300), steps: 20)
        let result = try XCTUnwrap(InkTurn.analyze(globalSamples: underline, mapping: mapping))
        XCTAssertEqual(result.singleMarkKind, .line)

        let tight = InkTurn.tightOCRRect(for: result, imageSize: imageSize)
        XCTAssertEqual(tight.minX, 138, accuracy: 1)
        XCTAssertEqual(tight.maxX, 272, accuracy: 1)
        XCTAssertEqual(tight.minY, 108, accuracy: 1)
        XCTAssertEqual(tight.maxY, 160, accuracy: 1)
        XCTAssertTrue(CGRect(origin: .zero, size: imageSize).contains(tight))

        // Underline near top edge clamps cleanly at y = 0.
        let topUnderline = straightLine(from: CGPoint(x: 300, y: 580), to: CGPoint(x: 520, y: 580), steps: 20)
        let topResult = try XCTUnwrap(InkTurn.analyze(globalSamples: topUnderline, mapping: mapping))
        let topTight = InkTurn.tightOCRRect(for: topResult, imageSize: imageSize)
        XCTAssertEqual(topTight.minY, 0, accuracy: 1)
        XCTAssertTrue(CGRect(origin: .zero, size: imageSize).contains(topTight))
    }
}
