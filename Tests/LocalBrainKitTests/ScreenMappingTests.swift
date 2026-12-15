import XCTest
import CoreGraphics
@testable import LocalBrainKit

final class ScreenMappingTests: XCTestCase {
    private func assertPoint(_ a: CGPoint, _ b: CGPoint, accuracy: CGFloat = 1e-6,
                             _ message: String = "", file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.x, b.x, accuracy: accuracy, message, file: file, line: line)
        XCTAssertEqual(a.y, b.y, accuracy: accuracy, message, file: file, line: line)
    }

    /// The math of CompanionManager.globalScreenLocation(forImagePoint:in:),
    /// copied verbatim, so any drift in ScreenMapping shows up here.
    private func referenceForward(_ point: CGPoint, frame: CGRect, displayW: Int, displayH: Int,
                                  shotW: Int, shotH: Int) -> CGPoint {
        let screenshotWidth = CGFloat(shotW)
        let screenshotHeight = CGFloat(shotH)
        let displayWidth = CGFloat(displayW)
        let displayHeight = CGFloat(displayH)
        let clampedX = max(0, min(point.x, screenshotWidth))
        let clampedY = max(0, min(point.y, screenshotHeight))
        let displayLocalX = clampedX * (displayWidth / screenshotWidth)
        let displayLocalY = clampedY * (displayHeight / screenshotHeight)
        let appKitY = displayHeight - displayLocalY
        return CGPoint(x: displayLocalX + frame.origin.x, y: appKitY + frame.origin.y)
    }

    private let primary = ScreenMapping(displayFrame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                        displayWidthInPoints: 1512, displayHeightInPoints: 982,
                                        screenshotWidthInPixels: 1152, screenshotHeightInPixels: 748)
    /// A second monitor to the left of the primary.
    private let left = ScreenMapping(displayFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                                     displayWidthInPoints: 1920, displayHeightInPoints: 1080,
                                     screenshotWidthInPixels: 1280, screenshotHeightInPixels: 720)
    /// A monitor sitting above the primary (AppKit y grows upward).
    private let above = ScreenMapping(displayFrame: CGRect(x: 0, y: 982, width: 1512, height: 982),
                                      displayWidthInPoints: 1512, displayHeightInPoints: 982,
                                      screenshotWidthInPixels: 1152, screenshotHeightInPixels: 748)
    /// A second monitor to the left of primary with a vertical Y-offset (fractional aspect scaling).
    private let leftOffset = ScreenMapping(displayFrame: CGRect(x: -2560, y: 126, width: 2560, height: 1415),
                                           displayWidthInPoints: 2560, displayHeightInPoints: 1415,
                                           screenshotWidthInPixels: 1440, screenshotHeightInPixels: 796)

    func testForwardMatchesCompanionManagerMath() {
        let samples = [CGPoint(x: 0, y: 0), CGPoint(x: 576, y: 374), CGPoint(x: 1152, y: 748),
                       CGPoint(x: 100.5, y: 33.25), CGPoint(x: -40, y: 900), CGPoint(x: 5000, y: -3)]
        for mapping in [primary, left, above] {
            for point in samples {
                let expected = referenceForward(point, frame: mapping.displayFrame,
                                                displayW: mapping.displayWidthInPoints,
                                                displayH: mapping.displayHeightInPoints,
                                                shotW: mapping.screenshotWidthInPixels,
                                                shotH: mapping.screenshotHeightInPixels)
                XCTAssertEqual(mapping.globalPoint(forImagePoint: point), expected)
            }
        }
    }

    func testForwardCornersOnPrimary() {
        // Top-left pixel is the display's top-left, which is AppKit y = height.
        assertPoint(primary.globalPoint(forImagePoint: .zero), CGPoint(x: 0, y: 982))
        assertPoint(primary.globalPoint(forImagePoint: CGPoint(x: 1152, y: 748)), CGPoint(x: 1512, y: 0))
        assertPoint(primary.globalPoint(forImagePoint: CGPoint(x: 576, y: 374)), CGPoint(x: 756, y: 491))
    }

    func testForwardOnLeftMonitorUsesNegativeOrigin() {
        assertPoint(left.globalPoint(forImagePoint: .zero), CGPoint(x: -1920, y: 1080))
        assertPoint(left.globalPoint(forImagePoint: CGPoint(x: 1280, y: 720)), CGPoint(x: 0, y: 0))
        assertPoint(left.globalPoint(forImagePoint: CGPoint(x: 640, y: 360)), CGPoint(x: -960, y: 540))
    }

    func testForwardOnMonitorAboveAddsOriginY() {
        assertPoint(above.globalPoint(forImagePoint: .zero), CGPoint(x: 0, y: 982 + 982))
        assertPoint(above.globalPoint(forImagePoint: CGPoint(x: 1152, y: 748)), CGPoint(x: 1512, y: 982))
    }

    func testForwardClampsOutOfRangePixels() {
        assertPoint(primary.globalPoint(forImagePoint: CGPoint(x: -50, y: -50)),
                    primary.globalPoint(forImagePoint: .zero))
        assertPoint(primary.globalPoint(forImagePoint: CGPoint(x: 9999, y: 9999)),
                    primary.globalPoint(forImagePoint: CGPoint(x: 1152, y: 748)))
    }

    func testRoundTripImageToGlobalAndBack() {
        // Fractions of each mapping's own screenshot, corners included.
        let fractions = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0.279, y: 0.856), CGPoint(x: 0.78, y: 0.016)]
        for mapping in [primary, left, above] {
            for fraction in fractions {
                let point = CGPoint(x: fraction.x * CGFloat(mapping.screenshotWidthInPixels),
                                    y: fraction.y * CGFloat(mapping.screenshotHeightInPixels))
                let global = mapping.globalPoint(forImagePoint: point)
                assertPoint(mapping.imagePoint(forGlobalPoint: global), point, accuracy: 1e-9)
            }
        }
    }

    func testRoundTripGlobalToImageAndBack() {
        for mapping in [primary, left, above] {
            let origin = mapping.displayFrame.origin
            let global = CGPoint(x: origin.x + 400.5, y: origin.y + 123.75)
            let image = mapping.imagePoint(forGlobalPoint: global)
            assertPoint(mapping.globalPoint(forImagePoint: image), global, accuracy: 1e-9)
        }
    }

    func testOverlayPointToImageAndBack() {
        // Overlay space is the display-local top-left space: (0,0) is the
        // screenshot's (0,0), and the far corner is the far corner.
        assertPoint(primary.imagePoint(forOverlayPoint: .zero), .zero)
        assertPoint(primary.imagePoint(forOverlayPoint: CGPoint(x: 1512, y: 982)), CGPoint(x: 1152, y: 748))
        let image = primary.imagePoint(forOverlayPoint: CGPoint(x: 756, y: 491))
        assertPoint(image, CGPoint(x: 576, y: 374))
        assertPoint(primary.overlayPoint(forImagePoint: image), CGPoint(x: 756, y: 491), accuracy: 1e-9)
        assertPoint(left.imagePoint(forOverlayPoint: CGPoint(x: 960, y: 540)), CGPoint(x: 640, y: 360))
    }

    func testOverlayAndGlobalAgree() {
        // The same physical spot, expressed both ways, lands on the same pixel.
        let overlay = CGPoint(x: 300, y: 200)
        let global = CGPoint(x: left.displayFrame.origin.x + 300, y: left.displayFrame.origin.y + 1080 - 200)
        assertPoint(left.imagePoint(forGlobalPoint: global), left.imagePoint(forOverlayPoint: overlay), accuracy: 1e-9)
    }

    func testContainsGlobalPoint() {
        XCTAssertTrue(left.containsGlobalPoint(CGPoint(x: -100, y: 500)))
        XCTAssertFalse(left.containsGlobalPoint(CGPoint(x: 100, y: 500)))
        XCTAssertFalse(above.containsGlobalPoint(CGPoint(x: 100, y: 500)))
    }

    func testDisplaySize() {
        XCTAssertEqual(primary.displaySizeInPoints, CGSize(width: 1512, height: 982))
    }

    // MARK: - Display-local conversions (ink)

    func testGlobalToDisplayLocalAndBack() {
        for mapping in [primary, left, above] {
            let global = mapping.globalPoint(forImagePoint: CGPoint(x: 300, y: 200))
            let local = mapping.displayLocalPoint(forGlobalPoint: global)
            assertPoint(local, mapping.displayLocalPoint(forImagePoint: CGPoint(x: 300, y: 200)))
            assertPoint(mapping.globalPoint(forDisplayLocalPoint: local), global)
        }
    }

    func testDisplayLocalFlipsYInsideTheDisplay() {
        // Top-left of the left monitor in AppKit space is (-1920, 1080).
        assertPoint(left.displayLocalPoint(forGlobalPoint: CGPoint(x: -1920, y: 1080)), .zero)
        assertPoint(left.displayLocalPoint(forGlobalPoint: CGPoint(x: 0, y: 0)), CGPoint(x: 1920, y: 1080))
    }

    func testDisplayLocalIsNotClamped() {
        // A point on the primary is off the left monitor's display.
        let local = left.displayLocalPoint(forGlobalPoint: CGPoint(x: 100, y: 100))
        XCTAssertGreaterThan(local.x, left.displaySizeInPoints.width)
    }

    func testCGGlobalPointOnThePrimaryDisplay() {
        // Primary is 982 tall: its top-left is CG (0, 0), bottom-left CG (0, 982).
        assertPoint(primary.cgGlobalPoint(forDisplayLocalPoint: .zero, primaryScreenHeight: 982), .zero)
        assertPoint(primary.cgGlobalPoint(forDisplayLocalPoint: CGPoint(x: 10, y: 982), primaryScreenHeight: 982),
                    CGPoint(x: 10, y: 982))
    }

    func testCGGlobalPointForADisplayAbovePrimaryIsNegative() {
        // The monitor above the primary sits at CG y -982 ..< 0.
        assertPoint(above.cgGlobalPoint(forDisplayLocalPoint: .zero, primaryScreenHeight: 982), CGPoint(x: 0, y: -982))
        assertPoint(above.cgGlobalPoint(forDisplayLocalPoint: CGPoint(x: 5, y: 982), primaryScreenHeight: 982),
                    CGPoint(x: 5, y: 0))
    }

    func testCGGlobalPointForADisplayLeftOfPrimary() {
        // Left monitor (1080 tall, origin y 0) against a 982 tall primary: its
        // top is AppKit y 1080, which is CG y 982 - 1080 = -98.
        assertPoint(left.cgGlobalPoint(forDisplayLocalPoint: .zero, primaryScreenHeight: 982), CGPoint(x: -1920, y: -98))
    }

    // MARK: - Drive mode: a model point in 0...1000 on the screenshot

    func testNormalizedPointCornersAndCenterOnEachDisplay() {
        let primaryHeight: CGFloat = 982
        for mapping in [primary, left, above] {
            let width = CGFloat(mapping.displayWidthInPoints), height = CGFloat(mapping.displayHeightInPoints)
            // The Core Graphics origin of this display: its AppKit top-left, flipped on the primary height.
            let origin = CGPoint(x: mapping.displayFrame.minX, y: primaryHeight - (mapping.displayFrame.minY + height))
            assertPoint(mapping.cgGlobalPoint(forNormalizedPoint: .zero, primaryScreenHeight: primaryHeight), origin)
            assertPoint(mapping.cgGlobalPoint(forNormalizedPoint: CGPoint(x: 1000, y: 1000), primaryScreenHeight: primaryHeight),
                        CGPoint(x: origin.x + width, y: origin.y + height))
            assertPoint(mapping.cgGlobalPoint(forNormalizedPoint: CGPoint(x: 500, y: 500), primaryScreenHeight: primaryHeight),
                        CGPoint(x: origin.x + width / 2, y: origin.y + height / 2))
            // Out-of-range coordinates clamp cleanly to valid display bounds.
            assertPoint(mapping.cgGlobalPoint(forNormalizedPoint: CGPoint(x: -50, y: 1500), primaryScreenHeight: primaryHeight),
                        CGPoint(x: origin.x, y: origin.y + height))
        }
    }

    func testNormalizedPointMatchesTheImagePixelChain() {
        // 500/1000 of the 1152 x 748 screenshot, through the existing pixel functions.
        let pixel = CGPoint(x: 500.0 / 1000.0 * 1152, y: 250.0 / 1000.0 * 748)
        let expected = primary.cgGlobalPoint(forDisplayLocalPoint: primary.displayLocalPoint(forImagePoint: pixel),
                                             primaryScreenHeight: 982)
        assertPoint(primary.cgGlobalPoint(forNormalizedPoint: CGPoint(x: 500, y: 250), primaryScreenHeight: 982), expected)
    }

    // MARK: - Multi-monitor negative-origin + Y-offset display

    func testNegativeOriginYOffsetFullRoundTrip() {
        let primaryHeight: CGFloat = 982
        let samples = [
            CGPoint(x: 0, y: 0),
            CGPoint(x: 720, y: 398),
            CGPoint(x: 320.5, y: 610.25),
            CGPoint(x: 1440, y: 796),
        ]

        for image in samples {
            let global = leftOffset.globalPoint(forImagePoint: image)
            assertPoint(leftOffset.imagePoint(forGlobalPoint: global), image, accuracy: 1e-9)

            let overlay = leftOffset.overlayPoint(forImagePoint: image)
            assertPoint(leftOffset.imagePoint(forOverlayPoint: overlay), image, accuracy: 1e-9)
            assertPoint(leftOffset.displayLocalPoint(forGlobalPoint: global), overlay, accuracy: 1e-9)
            assertPoint(leftOffset.globalPoint(forDisplayLocalPoint: overlay), global, accuracy: 1e-9)

            let cg = leftOffset.cgGlobalPoint(forDisplayLocalPoint: overlay, primaryScreenHeight: primaryHeight)
            assertPoint(leftOffset.displayLocalPoint(forCGGlobalPoint: cg, primaryScreenHeight: primaryHeight),
                        overlay, accuracy: 1e-9)
            assertPoint(leftOffset.imagePoint(forCGGlobalPoint: cg, primaryScreenHeight: primaryHeight),
                        image, accuracy: 1e-9)
        }

        // Top-left of leftOffset is AppKit (-2560, 126 + 1415) -> CG (-2560, 982 - 1541 = -559).
        assertPoint(leftOffset.cgGlobalPoint(forDisplayLocalPoint: .zero, primaryScreenHeight: primaryHeight),
                    CGPoint(x: -2560, y: 982 - (126 + 1415)))
    }

    func testGemma4NormalizedTagOnNegativeOriginYOffsetDisplay() {
        let parsed = PointingTagParser.parse(from: "Click Settings. [POINT:500,500:Settings]")
        let rescaled = PointingTagParser.rescaledIfNeeded(
            parsed,
            modelId: "gemma-4-31b-it",
            imageWidth: leftOffset.screenshotWidthInPixels,
            imageHeight: leftOffset.screenshotHeightInPixels
        )
        guard let imagePoint = rescaled.centerInImagePixels else {
            return XCTFail("Expected rescaled centerInImagePixels")
        }
        assertPoint(imagePoint, CGPoint(x: 720, y: 398))

        let global = leftOffset.globalPoint(forImagePoint: imagePoint)
        assertPoint(global, CGPoint(x: -1280, y: 126 + 707.5))
        XCTAssertTrue(leftOffset.containsGlobalPoint(global))
        XCTAssertFalse(primary.containsGlobalPoint(global))
    }

    func testOutOfRangeCoordinatesClampToNegativeOriginYOffsetFrame() {
        let frame = leftOffset.displayFrame
        let low = leftOffset.globalPoint(forImagePoint: CGPoint(x: -50, y: -50))
        let high = leftOffset.globalPoint(forImagePoint: CGPoint(x: 5000, y: 5000))

        assertPoint(low, leftOffset.globalPoint(forImagePoint: .zero))
        assertPoint(low, CGPoint(x: -2560, y: 1541))
        assertPoint(high, leftOffset.globalPoint(forImagePoint: CGPoint(x: 1440, y: 796)))
        assertPoint(high, CGPoint(x: 0, y: 126))
        XCTAssertFalse(primary.containsGlobalPoint(low))

        assertPoint(leftOffset.displayLocalPoint(forImagePoint: CGPoint(x: -50, y: -50)), .zero)
        assertPoint(leftOffset.displayLocalPoint(forImagePoint: CGPoint(x: 5000, y: 5000)),
                    CGPoint(x: frame.width, y: frame.height))

        for point in [low, high] {
            XCTAssertGreaterThanOrEqual(point.x, frame.minX)
            XCTAssertLessThanOrEqual(point.x, frame.maxX)
            XCTAssertGreaterThanOrEqual(point.y, frame.minY)
            XCTAssertLessThanOrEqual(point.y, frame.maxY)
        }
    }
}
