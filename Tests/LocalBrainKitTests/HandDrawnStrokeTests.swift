import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class HandDrawnStrokeTests: XCTestCase {
    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(Double(b.x - a.x), Double(b.y - a.y))
    }

    /// Perpendicular distance from `point` to the infinite line through `start` and `end`.
    private func perpendicularDistance(from point: CGPoint, toLineFrom start: CGPoint, to end: CGPoint) -> Double {
        let dx = Double(end.x - start.x)
        let dy = Double(end.y - start.y)
        let length = hypot(dx, dy)
        guard length > 0 else { return distance(point, start) }
        return abs(dy * Double(point.x) - dx * Double(point.y) + Double(end.x) * Double(start.y) - Double(end.y) * Double(start.x)) / length
    }

    // MARK: - Determinism

    func testGeometryIsDeterministicAcrossRepeatedCalls() {
        let drawings: [OverlayDrawing] = [
            .shape(kind: .line, points: [CGPoint(x: 40, y: 80), CGPoint(x: 320, y: 120)]),
            .shape(kind: .arrow, points: [CGPoint(x: 100, y: 200), CGPoint(x: 340, y: 260)]),
            .shape(kind: .box, points: [CGPoint(x: 80, y: 90), CGPoint(x: 280, y: 190)]),
            .shape(kind: .circle, points: [CGPoint(x: 250, y: 250), CGPoint(x: 320, y: 250)]),
            .shape(kind: .curve, points: [CGPoint(x: 20, y: 100), CGPoint(x: 120, y: 40), CGPoint(x: 220, y: 140), CGPoint(x: 320, y: 80)]),
            .shape(kind: .polygon, points: [CGPoint(x: 100, y: 50), CGPoint(x: 200, y: 150), CGPoint(x: 40, y: 180)]),
            .highlight(rect: CGRect(x: 50, y: 60, width: 220, height: 80)),
        ]

        for drawing in drawings {
            let first = HandDrawnStrokeBuilder.geometry(for: drawing)
            let second = HandDrawnStrokeBuilder.geometry(for: drawing)
            XCTAssertEqual(first, second, "geometry must be 100% deterministic for \(drawing)")
        }

        let circleA = OverlayDrawing.shape(kind: .circle, points: [CGPoint(x: 250, y: 250), CGPoint(x: 320, y: 250)])
        let circleB = OverlayDrawing.shape(kind: .circle, points: [CGPoint(x: 251, y: 250), CGPoint(x: 320, y: 250)])
        XCTAssertNotEqual(HandDrawnStrokeBuilder.geometry(for: circleA), HandDrawnStrokeBuilder.geometry(for: circleB))
    }

    // MARK: - All Shape Kinds & Smoothness

    func testAllShapeKindsProduceTwoFiniteSmoothDistinctPasses() {
        let drawings: [(String, OverlayDrawing)] = [
            ("line", .shape(kind: .line, points: [CGPoint(x: 50, y: 100), CGPoint(x: 350, y: 100)])),
            ("arrow", .shape(kind: .arrow, points: [CGPoint(x: 60, y: 120), CGPoint(x: 300, y: 220)])),
            ("box-2pt", .shape(kind: .box, points: [CGPoint(x: 100, y: 80), CGPoint(x: 320, y: 200)])),
            ("box-4pt", .shape(kind: .box, points: [
                CGPoint(x: 100, y: 80),
                CGPoint(x: 320, y: 85),
                CGPoint(x: 315, y: 205),
                CGPoint(x: 95, y: 200),
            ])),
            ("circle", .shape(kind: .circle, points: [CGPoint(x: 240, y: 240), CGPoint(x: 320, y: 240)])),
            ("curve", .shape(kind: .curve, points: [
                CGPoint(x: 40, y: 200),
                CGPoint(x: 140, y: 120),
                CGPoint(x: 240, y: 240),
                CGPoint(x: 340, y: 150),
            ])),
            ("polygon", .shape(kind: .polygon, points: [
                CGPoint(x: 120, y: 40),
                CGPoint(x: 240, y: 160),
                CGPoint(x: 160, y: 240),
                CGPoint(x: 60, y: 140),
            ])),
            ("highlight", .highlight(rect: CGRect(x: 80, y: 110, width: 240, height: 64))),
        ]

        for (label, drawing) in drawings {
            let geometry = HandDrawnStrokeBuilder.geometry(for: drawing)
            XCTAssertEqual(geometry.passes.count, 2, "\(label) should have 2 passes")
            XCTAssertFalse(geometry.passes[0].isEmpty, "\(label) pass 0 should be non-empty")
            XCTAssertFalse(geometry.passes[1].isEmpty, "\(label) pass 1 should be non-empty")
            XCTAssertNotEqual(geometry.passes[0], geometry.passes[1], "\(label) pass 0 and pass 1 should differ")

            for (passIndex, pass) in geometry.passes.enumerated() {
                for subpath in pass {
                    XCTAssertGreaterThanOrEqual(subpath.points.count, 2, "\(label) pass \(passIndex) subpath needs >= 2 points")
                    for point in subpath.points {
                        XCTAssertTrue(point.x.isFinite && point.y.isFinite, "\(label) pass \(passIndex) has non-finite point \(point)")
                    }
                    for index in 1..<subpath.points.count {
                        let step = distance(subpath.points[index - 1], subpath.points[index])
                        XCTAssertLessThanOrEqual(
                            step,
                            25.0,
                            "\(label) pass \(passIndex) has an abrupt jump of \(step) pt between adjacent points"
                        )
                    }
                }
            }
        }
    }

    // MARK: - Shape-Specific Geometry Properties

    func testOrganicBowingOnLongStraightLines() {
        let testLines: [(CGPoint, CGPoint)] = [
            (CGPoint(x: 40, y: 150), CGPoint(x: 360, y: 150)),
            (CGPoint(x: 120, y: 40), CGPoint(x: 120, y: 340)),
            (CGPoint(x: 50, y: 50), CGPoint(x: 330, y: 290)),
        ]

        for (start, end) in testLines {
            let drawing = OverlayDrawing.shape(kind: .line, points: [start, end])
            let geometry = HandDrawnStrokeBuilder.geometry(for: drawing)
            XCTAssertEqual(geometry.passes[0].count, 1)
            XCTAssertEqual(geometry.passes[1].count, 1)
            XCTAssertNotEqual(geometry.passes[0], geometry.passes[1])

            for (passIndex, pass) in geometry.passes.enumerated() {
                let points = pass[0].points
                let midpoint = points[points.count / 2]
                let deviation = perpendicularDistance(from: midpoint, toLineFrom: start, to: end)
                XCTAssertGreaterThan(deviation, 0.2, "pass \(passIndex) midpoint should bow organically off the exact line")
                XCTAssertLessThan(deviation, 12.0, "pass \(passIndex) midpoint bow should stay subtle (< 12 pt)")
            }
        }
    }

    func testBoxAndHighlightDrawFourSeparateClockwiseEdges() {
        let rect = CGRect(x: 100, y: 100, width: 200, height: 120)
        let box = OverlayDrawing.shape(kind: .box, points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 220)])
        let highlight = OverlayDrawing.highlight(rect: rect)

        for drawing in [box, highlight] {
            let geometry = HandDrawnStrokeBuilder.geometry(for: drawing)
            let pass0 = geometry.passes[0]
            XCTAssertEqual(pass0.count, 4, "rectangles should be drawn as 4 separate hand-drawn edges")
            XCTAssertTrue(pass0.allSatisfy { !$0.isClosed })

            // Verify clockwise progression: top (rightward), right (downward), bottom (leftward), left (upward).
            XCTAssertGreaterThan(pass0[0].points.last!.x, pass0[0].points.first!.x)
            XCTAssertGreaterThan(pass0[1].points.last!.y, pass0[1].points.first!.y)
            XCTAssertLessThan(pass0[2].points.last!.x, pass0[2].points.first!.x)
            XCTAssertLessThan(pass0[3].points.last!.y, pass0[3].points.first!.y)
        }
    }

    func testPolygonDrawsEdgesInClockwiseOrderEvenForCounterClockwiseInput() {
        // Counter-clockwise square in y-down screen coordinates: (0,0) -> (0,100) -> (100,100) -> (100,0)
        let ccwCorners = [
            CGPoint(x: 100, y: 100),
            CGPoint(x: 100, y: 200),
            CGPoint(x: 200, y: 200),
            CGPoint(x: 200, y: 100),
        ]
        let geometry = HandDrawnStrokeBuilder.geometry(for: .shape(kind: .polygon, points: ccwCorners))
        let pass0 = geometry.passes[0]
        XCTAssertEqual(pass0.count, 4)
        // First edge should now go rightward (top edge, clockwise), not downward.
        XCTAssertGreaterThan(pass0[0].points.last!.x - pass0[0].points.first!.x, 50)
    }

    func testCircleIsOpenOverdrawnLoopWithFineSampling() {
        let centre = CGPoint(x: 200, y: 200)
        let ringPoint = CGPoint(x: 260, y: 200)
        let geometry = HandDrawnStrokeBuilder.geometry(for: .shape(kind: .circle, points: [centre, ringPoint]))

        for pass in geometry.passes {
            XCTAssertEqual(pass.count, 1)
            XCTAssertFalse(pass[0].isClosed, "hand-drawn circle uses an open overdrawn loop for smooth trim animation")
            XCTAssertGreaterThanOrEqual(pass[0].points.count, 36)
            XCTAssertLessThanOrEqual(pass[0].points.count, 96)
        }
        // Pass 1 starts offset in angle/radius from Pass 0.
        XCTAssertGreaterThan(distance(geometry.passes[0][0].points[0], geometry.passes[1][0].points[0]), 2.0)
    }

    func testArrowBuildsShaftAndTwoBarbSubpaths() {
        let arrow = OverlayDrawing.shape(kind: .arrow, points: [CGPoint(x: 40, y: 100), CGPoint(x: 260, y: 100)])
        let geometry = HandDrawnStrokeBuilder.geometry(for: arrow)
        XCTAssertEqual(geometry.passes[0].count, 3)
        XCTAssertEqual(geometry.passes[1].count, 3)
        XCTAssertTrue(geometry.passes[0].allSatisfy { !$0.isClosed })
    }

    // MARK: - Degenerate Inputs

    func testDegenerateInputsReturnEmptyWithoutCrashingOrNaNs() {
        let degenerateDrawings: [OverlayDrawing] = [
            .shape(kind: .line, points: []),
            .shape(kind: .line, points: [CGPoint(x: 10, y: 10)]),
            .shape(kind: .line, points: [CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 10)]),
            .shape(kind: .arrow, points: [CGPoint(x: 10, y: 10)]),
            .shape(kind: .arrow, points: [CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 10)]),
            .shape(kind: .circle, points: [CGPoint(x: 10, y: 10)]),
            .shape(kind: .curve, points: [CGPoint(x: 10, y: 10)]),
            .shape(kind: .polygon, points: [CGPoint(x: 0, y: 0), CGPoint(x: 10, y: 10)]),
            .shape(kind: .box, points: [CGPoint(x: 10, y: 10)]),
            .shape(kind: .box, points: [CGPoint(x: 10, y: 10), CGPoint(x: 10, y: 80)]),
            .highlight(rect: .zero),
            .highlight(rect: CGRect(x: 0, y: 0, width: 100, height: 0)),
            .shape(kind: .line, points: [CGPoint(x: CGFloat.nan, y: 10), CGPoint(x: 50, y: 50)]),
        ]

        for drawing in degenerateDrawings {
            let geometry = HandDrawnStrokeBuilder.geometry(for: drawing)
            XCTAssertEqual(geometry.passes.count, 2)
            XCTAssertTrue(geometry.passes[0].isEmpty, "expected empty pass 0 for degenerate \(drawing)")
            XCTAssertTrue(geometry.passes[1].isEmpty, "expected empty pass 1 for degenerate \(drawing)")
            XCTAssertEqual(HandDrawnStrokeBuilder.pathLength(of: geometry), 0)
        }
    }

    func testZeroRadiusCircleFallsBackToMinimumRadiusSafely() {
        let drawing = OverlayDrawing.shape(kind: .circle, points: [CGPoint(x: 50, y: 50), CGPoint(x: 50, y: 50)])
        let geometry = HandDrawnStrokeBuilder.geometry(for: drawing)
        XCTAssertEqual(geometry.passes[0].count, 1)
        XCTAssertGreaterThan(HandDrawnStrokeBuilder.pathLength(of: geometry), 20)
        for point in geometry.passes[0][0].points {
            XCTAssertTrue(point.x.isFinite && point.y.isFinite)
        }
    }

    // MARK: - Path Length

    func testPathLengthMatchesExpectedApproximateArcLength() {
        let line = HandDrawnStrokeBuilder.geometry(
            for: .shape(kind: .line, points: [CGPoint(x: 0, y: 0), CGPoint(x: 200, y: 0)])
        )
        let lineLength = HandDrawnStrokeBuilder.pathLength(of: line)
        XCTAssertEqual(lineLength, 204, accuracy: 12)

        let box = HandDrawnStrokeBuilder.geometry(
            for: .shape(kind: .box, points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 50)])
        )
        let boxLength = HandDrawnStrokeBuilder.pathLength(of: box)
        // Exact perimeter is 300 pt plus small corner overshoots across 4 edges.
        XCTAssertGreaterThan(boxLength, 295)
        XCTAssertLessThan(boxLength, 340)

        let circle = HandDrawnStrokeBuilder.geometry(
            for: .shape(kind: .circle, points: [CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 100)])
        )
        let circleLength = HandDrawnStrokeBuilder.pathLength(of: circle)
        // Exact circumference is 2*pi*50 ~= 314.16 pt plus ~14-19 deg overdraw (~15 pt).
        XCTAssertGreaterThan(circleLength, 305)
        XCTAssertLessThan(circleLength, 360)

        // Closed subpath includes closing segment in pathLength.
        let closedSquare = MarkGeometry(passes: [[
            MarkSubpath(
                points: [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 0), CGPoint(x: 50, y: 50), CGPoint(x: 0, y: 50)],
                isClosed: true
            ),
        ]])
        XCTAssertEqual(HandDrawnStrokeBuilder.pathLength(of: closedSquare), 200, accuracy: 1e-6)
    }

    // MARK: - SketchDrawPacing: Duration

    func testDurationForScreenMarkAndHandDrawnScaling() {
        let shortLine = HandDrawnStrokeBuilder.geometry(
            for: .shape(kind: .line, points: [CGPoint(x: 0, y: 0), CGPoint(x: 80, y: 0)])
        )
        let mediumLine = HandDrawnStrokeBuilder.geometry(
            for: .shape(kind: .line, points: [CGPoint(x: 0, y: 0), CGPoint(x: 420, y: 0)])
        )
        let largeBox = HandDrawnStrokeBuilder.geometry(
            for: .shape(kind: .box, points: [CGPoint(x: 0, y: 0), CGPoint(x: 400, y: 300)])
        )

        XCTAssertEqual(SketchDrawPacing.duration(for: shortLine, handDrawn: false), 0.35, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.duration(for: largeBox, handDrawn: false), 0.35, accuracy: 1e-9)

        let shortDuration = SketchDrawPacing.duration(for: shortLine, handDrawn: true)
        let mediumDuration = SketchDrawPacing.duration(for: mediumLine, handDrawn: true)
        let largeDuration = SketchDrawPacing.duration(for: largeBox, handDrawn: true)

        XCTAssertEqual(shortDuration, SketchDrawPacing.minSketchDurationSeconds, accuracy: 1e-9)
        XCTAssertGreaterThan(mediumDuration, shortDuration)
        XCTAssertLessThan(mediumDuration, largeDuration)
        XCTAssertEqual(largeDuration, SketchDrawPacing.maxSketchDurationSeconds, accuracy: 1e-9)
    }

    // MARK: - SketchDrawPacing: Sequential Scheduling

    func testScheduledStartQueuesSequentiallyAndCompressesHeavyBacklog() {
        let now = Date(timeIntervalSinceReferenceDate: 1_000)

        // Screen marks (non-hand-drawn) always start immediately.
        let future = now.addingTimeInterval(0.8)
        XCTAssertEqual(SketchDrawPacing.scheduledStart(after: future, now: now, handDrawn: false), now)

        // Hand-drawn with nil or past/equal previousEnd starts immediately.
        XCTAssertEqual(SketchDrawPacing.scheduledStart(after: nil, now: now, handDrawn: true), now)
        XCTAssertEqual(SketchDrawPacing.scheduledStart(after: now, now: now, handDrawn: true), now)
        XCTAssertEqual(SketchDrawPacing.scheduledStart(after: now.addingTimeInterval(-0.5), now: now, handDrawn: true), now)

        // Normal backlog <= 1.6s queues after previousEnd + penLiftSeconds.
        let normalPrevEnd = now.addingTimeInterval(0.9)
        let normalStart = SketchDrawPacing.scheduledStart(after: normalPrevEnd, now: now, handDrawn: true)
        XCTAssertEqual(
            normalStart.timeIntervalSince(normalPrevEnd),
            SketchDrawPacing.penLiftSeconds,
            accuracy: 1e-9
        )

        // Backlog exactly at 1.6s still uses the full pen-lift pause.
        let thresholdPrevEnd = now.addingTimeInterval(1.6)
        let thresholdStart = SketchDrawPacing.scheduledStart(after: thresholdPrevEnd, now: now, handDrawn: true)
        XCTAssertEqual(
            thresholdStart.timeIntervalSince(thresholdPrevEnd),
            SketchDrawPacing.penLiftSeconds,
            accuracy: 1e-9
        )

        // Backlog > 1.6s compresses the gap gracefully below penLiftSeconds while keeping sequential order.
        let heavyPrevEnd = now.addingTimeInterval(2.2)
        let heavyStart = SketchDrawPacing.scheduledStart(after: heavyPrevEnd, now: now, handDrawn: true)
        let heavyGap = heavyStart.timeIntervalSince(heavyPrevEnd)
        XCTAssertLessThan(heavyGap, SketchDrawPacing.penLiftSeconds)
        XCTAssertGreaterThanOrEqual(heavyGap, 0.0)
        XCTAssertGreaterThan(heavyStart, thresholdStart)
    }

    // MARK: - SketchDrawPacing: Easing & Reveal Curves

    func testHumanPenProgressBoundariesMonotonicityAndVelocityProfile() {
        XCTAssertEqual(SketchDrawPacing.humanPenProgress(linear: -0.5), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.humanPenProgress(linear: .nan), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.humanPenProgress(linear: 0.0), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.humanPenProgress(linear: 0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.humanPenProgress(linear: 1.0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.humanPenProgress(linear: 1.5), 1.0, accuracy: 1e-9)

        // Slower at touchdown and finish than through the middle.
        XCTAssertLessThan(SketchDrawPacing.humanPenProgress(linear: 0.1), 0.1)
        XCTAssertGreaterThan(SketchDrawPacing.humanPenProgress(linear: 0.9), 0.9)

        var previous = -1.0
        for step in 0...100 {
            let value = SketchDrawPacing.humanPenProgress(linear: Double(step) / 100.0)
            XCTAssertGreaterThanOrEqual(value, previous)
            previous = value
        }
    }

    func testSecondaryPassProgressLagClampingAndMonotonicity() {
        XCTAssertEqual(SketchDrawPacing.secondaryPassProgress(primary: -0.2), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.secondaryPassProgress(primary: .nan), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.secondaryPassProgress(primary: 0.0), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.secondaryPassProgress(primary: SketchDrawPacing.secondaryPassLag), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.secondaryPassProgress(primary: 1.0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.secondaryPassProgress(primary: 1.4), 1.0, accuracy: 1e-9)

        var previous = 0.0
        for step in 0...100 {
            let primary = Double(step) / 100.0
            let secondary = SketchDrawPacing.secondaryPassProgress(primary: primary)
            XCTAssertGreaterThanOrEqual(secondary, previous)
            XCTAssertLessThanOrEqual(secondary, primary + 1e-9, "secondary echo pass should trail Pass 0")
            previous = secondary
        }
    }

    func testFillAndLabelOpacityRevealWindows() {
        // Fill: 0 until 0.50, smoothly 0 -> 1 over 0.50...1.0
        XCTAssertEqual(SketchDrawPacing.fillOpacity(for: -0.1), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.fillOpacity(for: .nan), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.fillOpacity(for: 0.50), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.fillOpacity(for: 0.75), 0.5, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.fillOpacity(for: 1.0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.fillOpacity(for: 1.5), 1.0, accuracy: 1e-9)

        // Label: 0 until 0.62, smoothly 0 -> 1 over 0.62...1.0
        XCTAssertEqual(SketchDrawPacing.labelOpacity(for: -0.1), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.labelOpacity(for: .nan), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.labelOpacity(for: 0.62), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.labelOpacity(for: 0.81), 0.5, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.labelOpacity(for: 1.0), 1.0, accuracy: 1e-9)
        XCTAssertEqual(SketchDrawPacing.labelOpacity(for: 1.5), 1.0, accuracy: 1e-9)

        var prevFill = 0.0
        var prevLabel = 0.0
        for step in 0...100 {
            let p = Double(step) / 100.0
            let fill = SketchDrawPacing.fillOpacity(for: p)
            let label = SketchDrawPacing.labelOpacity(for: p)
            XCTAssertGreaterThanOrEqual(fill, prevFill)
            XCTAssertGreaterThanOrEqual(label, prevLabel)
            prevFill = fill
            prevLabel = label
        }
    }
}
