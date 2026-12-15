import XCTest
import CoreGraphics
@testable import LocalBrainKit

final class PointingTagTests: XCTestCase {
    func testClassicPointTag() {
        let tag = PointingTagParser.parse(from: "you'll want the color inspector. [POINT:1100,42:color inspector]")
        XCTAssertEqual(tag.spokenText, "you'll want the color inspector.")
        XCTAssertEqual(tag.centerInImagePixels, CGPoint(x: 1100, y: 42))
        XCTAssertEqual(tag.label, "color inspector")
        XCTAssertNil(tag.screenNumber)
    }

    func testPointTagWithScreenNumber() {
        let tag = PointingTagParser.parse(from: "that's on your other monitor. [POINT:400,300:terminal:screen2]")
        XCTAssertEqual(tag.centerInImagePixels, CGPoint(x: 400, y: 300))
        XCTAssertEqual(tag.label, "terminal")
        XCTAssertEqual(tag.screenNumber, 2)
    }

    func testPointTagNone() {
        let tag = PointingTagParser.parse(from: "html is the skeleton of a web page. [POINT:none]")
        XCTAssertFalse(tag.hasPoint)
        XCTAssertEqual(tag.spokenText, "html is the skeleton of a web page.")
        XCTAssertEqual(tag.label, "none")
    }

    func testBoundingBoxInsidePointTagCollapsesToCenter() {
        // Qwen-style box inside the requested tag → center.
        let tag = PointingTagParser.parse(from: "click record. [POINT:932,415,978,436:rec]")
        XCTAssertEqual(tag.centerInImagePixels, CGPoint(x: 955, y: 425.5))
        XCTAssertEqual(tag.label, "rec")
        XCTAssertNotNil(tag.boundingBoxInImagePixels)
    }

    func testBareBracketBoxFallback() {
        // Model ignored the format and emitted its native box form.
        let tag = PointingTagParser.parse(from: "here it is [589,714,692,750:Export]")
        XCTAssertEqual(tag.centerInImagePixels?.x, 640.5)
        XCTAssertEqual(tag.centerInImagePixels?.y, 732)
        XCTAssertEqual(tag.label, "Export")
        XCTAssertEqual(tag.spokenText, "here it is")
    }

    func testNoTagReturnsWholeText() {
        let tag = PointingTagParser.parse(from: "just a normal answer with no pointing")
        XCTAssertFalse(tag.hasPoint)
        XCTAssertEqual(tag.spokenText, "just a normal answer with no pointing")
        XCTAssertNil(tag.label)
    }

    func testStripsMultiplePointTags() {
        let tag = PointingTagParser.parse(from: "look here [POINT:10,20:a] and the final [POINT:30,40:b]")
        // Last tag wins for the coordinate; both tags are stripped from speech.
        XCTAssertEqual(tag.centerInImagePixels, CGPoint(x: 30, y: 40))
        XCTAssertFalse(tag.spokenText.contains("POINT"))
    }

    func testRescaledIfNeededForGemma4PointAndBox() {
        let pointTag = PointingTagParser.parse(from: "click settings. [POINT:617,630:open settings:screen2]")
        let scaledE4B = PointingTagParser.rescaledIfNeeded(
            pointTag,
            modelId: "gemma-4-e4b-it-OptiQ-4bit",
            imageWidth: 1440,
            imageHeight: 900
        )
        XCTAssertEqual(scaledE4B.centerInImagePixels, CGPoint(x: 888, y: 567))
        XCTAssertEqual(scaledE4B.spokenText, "click settings.")
        XCTAssertEqual(scaledE4B.label, "open settings")
        XCTAssertEqual(scaledE4B.screenNumber, 2)

        let scaled31B = PointingTagParser.rescaledIfNeeded(
            pointTag,
            modelId: "gemma4-31b",
            imageWidth: 1440,
            imageHeight: 900
        )
        XCTAssertEqual(scaled31B.centerInImagePixels, CGPoint(x: 888, y: 567))

        let boxTag = PointingTagParser.parse(from: "here [POINT:500,200,700,400:Export]")
        let scaledBox = PointingTagParser.rescaledIfNeeded(
            boxTag,
            modelId: "gemma-4-e4b-it-OptiQ-4bit",
            imageWidth: 1440,
            imageHeight: 900
        )
        XCTAssertEqual(scaledBox.centerInImagePixels, CGPoint(x: 864, y: 270))
        XCTAssertEqual(scaledBox.boundingBoxInImagePixels, CGRect(x: 720, y: 180, width: 288, height: 180))
    }

    func testRescaledIfNeededLeavesPixelModelsUntouched() {
        let tag = PointingTagParser.parse(from: "click settings. [POINT:617,630:open settings]")
        for modelId in ["Qwen4-35B-A3B-oQ8e-mtp", "qwen2.5-vl-7b"] {
            let result = PointingTagParser.rescaledIfNeeded(
                tag,
                modelId: modelId,
                imageWidth: 1440,
                imageHeight: 900
            )
            XCTAssertEqual(result, tag)
        }
    }

    func testRescaledIfNeededForHoloOnRetina2880x1800() {
        let tag = PointingTagParser.parse(from: "Click here. [POINT:750,600:Target]")
        for modelId in ["Holo-3.1-35B-A3B-MLX-4bit", "Holo2-7B", "Holo3-35B"] {
            let scaled = PointingTagParser.rescaledIfNeeded(
                tag,
                modelId: modelId,
                imageWidth: 2880,
                imageHeight: 1800
            )
            XCTAssertEqual(scaled.centerInImagePixels, CGPoint(x: 2160, y: 1080), modelId)
        }
    }

    func testRescaledIfNeededSkipsOutOfRangeCoordinatesEvenForGemma4() {
        let outOfRange = PointingTagParser.parse(from: "click here. [POINT:1200,500:export]")
        let result = PointingTagParser.rescaledIfNeeded(
            outOfRange,
            modelId: "gemma-4-e4b-it-OptiQ-4bit",
            imageWidth: 1440,
            imageHeight: 900
        )
        XCTAssertEqual(result, outOfRange)
        XCTAssertEqual(result.centerInImagePixels, CGPoint(x: 1200, y: 500))

        let boxOutOfRange = PointingTagParser.parse(from: "click here. [POINT:800,500,1200,600:export]")
        let boxResult = PointingTagParser.rescaledIfNeeded(
            boxOutOfRange,
            modelId: "gemma-4-e4b-it-OptiQ-4bit",
            imageWidth: 1440,
            imageHeight: 900
        )
        XCTAssertEqual(boxResult, boxOutOfRange)
    }

    func testRescaledIfNeededKeepsPointNoneAsNil() {
        let noneTag = PointingTagParser.parse(from: "it isn't on screen. [POINT:none]")
        let result = PointingTagParser.rescaledIfNeeded(
            noneTag,
            modelId: "gemma-4-e4b-it-OptiQ-4bit",
            imageWidth: 1440,
            imageHeight: 900
        )
        XCTAssertNil(result.centerInImagePixels)
        XCTAssertFalse(result.hasPoint)
        XCTAssertEqual(result, noneTag)
    }
}
