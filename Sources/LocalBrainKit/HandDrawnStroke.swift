//
//  HandDrawnStroke.swift
//  LocalBrainKit
//
//  Deterministic Rough.js / Excalidraw-inspired hand-drawn ink geometry and
//  sequential pen-drawing pacing for conceptual sketches.
//
//  Unlike MarkGeometryBuilder (which keeps screen marks snappy and close to the
//  underlying UI bounds), HandDrawnStrokeBuilder replaces per-vertex jitter with
//  smooth organic cubic-Bezier bowing, subtle corner overshoot, asymmetric
//  felt-tip circle overlap, and low-frequency sinusoidal curve drift across two
//  independent ink passes:
//    - Pass 0: confident primary organic stroke
//    - Pass 1: looser, slightly offset sketch echo stroke
//
//  Pure CoreGraphics/Foundation math; zero global state; 100% deterministic.
//

import CoreGraphics
import Foundation

public enum HandDrawnStrokeBuilder {
    /// Target spacing between sampled polyline vertices in overlay points.
    private static let targetSampleSpacing: Double = 5.0
    private static let minimumLineSegments = 10
    private static let maximumLineSegments = 600
    private static let minimumCirclePoints = 36
    private static let maximumCirclePoints = 96
    private static let minimumBarbSegments = 6
    private static let minimumCurveSamplesPerSegment = 12
    private static let maximumCurveSamplesPerSegment = 128

    /// Mixing constant separating Pass 0 and Pass 1 PRNG streams.
    private static let secondaryPassSeedSalt: UInt64 = 0x9E37_79B9_7F4A_7C15

    /// Per-pass hand-drawn organic parameters.
    private struct PassStyle {
        let endpointJitter: Double
        let overshootMin: Double
        let overshootMax: Double
        let cornerOvershootMin: Double
        let cornerOvershootMax: Double
        let bowFactor: Double
        let bowCap: Double
        let circleRadiusVariance: Double
        let circleCenterJitter: Double
        let circleAngleOffsetRadians: Double
        let circleOverlapMinDegrees: Double
        let circleOverlapMaxDegrees: Double
        let curveDriftFactor: Double
        let curveDriftCap: Double
    }

    private static let primaryPassStyle = PassStyle(
        endpointJitter: 1.1,
        overshootMin: 1.5,
        overshootMax: 2.6,
        cornerOvershootMin: 1.8,
        cornerOvershootMax: 3.4,
        bowFactor: 0.025,
        bowCap: 5.8,
        circleRadiusVariance: 0.028,
        circleCenterJitter: 1.0,
        circleAngleOffsetRadians: 0.0,
        circleOverlapMinDegrees: 14.5,
        circleOverlapMaxDegrees: 19.0,
        curveDriftFactor: 0.018,
        curveDriftCap: 3.5
    )

    private static let secondaryPassStyle = PassStyle(
        endpointJitter: 1.6,
        overshootMin: 1.8,
        overshootMax: 3.5,
        cornerOvershootMin: 2.0,
        cornerOvershootMax: 4.0,
        bowFactor: 0.036,
        bowCap: 8.8,
        circleRadiusVariance: 0.04,
        circleCenterJitter: 2.2,
        circleAngleOffsetRadians: 0.34,
        circleOverlapMinDegrees: 14.0,
        circleOverlapMaxDegrees: 20.0,
        curveDriftFactor: 0.028,
        curveDriftCap: 5.5
    )

    // MARK: - Public API

    /// Deterministic Rough.js/Excalidraw-inspired two-pass hand-drawn ink geometry.
    /// Pass 0: confident primary organic ink stroke.
    /// Pass 1: looser, slightly offset sketch echo pass.
    public static func geometry(for drawing: OverlayDrawing) -> MarkGeometry {
        guard isValid(drawing) else {
            return MarkGeometry(passes: [[], []])
        }
        let baseSeed = MarkGeometryBuilder.seed(for: drawing)
        var primaryRng = SplitMix64(seed: baseSeed)
        var secondaryRng = SplitMix64(seed: baseSeed ^ secondaryPassSeedSalt)

        let pass0 = buildPass(for: drawing, style: primaryPassStyle, rng: &primaryRng)
        let pass1 = buildPass(for: drawing, style: secondaryPassStyle, rng: &secondaryRng)
        return MarkGeometry(passes: [pass0, pass1])
    }

    /// Total arc length in overlay points of Pass 0 (used to scale natural drawing duration).
    public static func pathLength(of geometry: MarkGeometry) -> Double {
        guard let primaryPass = geometry.passes.first else { return 0 }
        var total: Double = 0
        for subpath in primaryPass {
            let count = subpath.points.count
            guard count > 1 else { continue }
            for index in 1..<count {
                let segment = segmentLength(subpath.points[index - 1], subpath.points[index])
                if segment.isFinite {
                    total += segment
                }
            }
            if subpath.isClosed {
                let closing = segmentLength(subpath.points[count - 1], subpath.points[0])
                if closing.isFinite {
                    total += closing
                }
            }
        }
        return total
    }

    // MARK: - Pass Construction

    private static func buildPass(
        for drawing: OverlayDrawing,
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [MarkSubpath] {
        switch drawing {
        case .shape(let kind, let points, _):
            switch kind {
            case .line:
                guard points.count == 2 else { return [] }
                let stroke = handDrawnSegment(
                    from: points[0],
                    to: points[1],
                    overshootStart: true,
                    overshootEnd: true,
                    useCornerOvershoot: false,
                    style: style,
                    rng: &rng
                )
                return stroke.isEmpty ? [] : [MarkSubpath(points: stroke, isClosed: false)]

            case .arrow:
                guard points.count == 2 else { return [] }
                return handDrawnArrow(tail: points[0], tip: points[1], style: style, rng: &rng)

            case .circle:
                guard points.count == 2 else { return [] }
                let loop = handDrawnCircle(centre: points[0], ringPoint: points[1], style: style, rng: &rng)
                return loop.isEmpty ? [] : [MarkSubpath(points: loop, isClosed: false)]

            case .curve:
                guard points.count >= 2 else { return [] }
                let stroke = handDrawnCurve(points: points, style: style, rng: &rng)
                return stroke.isEmpty ? [] : [MarkSubpath(points: stroke, isClosed: false)]

            case .polygon:
                guard points.count >= 3 else { return [] }
                return handDrawnPolygonEdges(corners: points, style: style, rng: &rng)

            case .box:
                if points.count == 2 {
                    let rect = CGRect(
                        x: min(points[0].x, points[1].x),
                        y: min(points[0].y, points[1].y),
                        width: abs(points[1].x - points[0].x),
                        height: abs(points[1].y - points[0].y)
                    )
                    guard rect.width > 0, rect.height > 0 else { return [] }
                    return handDrawnRectEdges(rect: rect, style: style, rng: &rng)
                } else if points.count >= 3 {
                    return handDrawnPolygonEdges(corners: points, style: style, rng: &rng)
                }
                return []
            }

        case .highlight(let rect):
            guard rect.width > 0, rect.height > 0 else { return [] }
            return handDrawnRectEdges(rect: rect, style: style, rng: &rng)
        }
    }

    // MARK: - Organic Primitives

    /// Samples a smooth cubic-Bezier hand-drawn segment with subtle endpoint
    /// jitter, natural overshoot, and gentle perpendicular wrist bowing.
    private static func handDrawnSegment(
        from start: CGPoint,
        to end: CGPoint,
        overshootStart: Bool,
        overshootEnd: Bool,
        useCornerOvershoot: Bool,
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [CGPoint] {
        let dx = Double(end.x - start.x)
        let dy = Double(end.y - start.y)
        let length = hypot(dx, dy)
        guard length.isFinite, length > 1e-4 else { return [] }

        let ux = dx / length
        let uy = dy / length
        let nx = -uy
        let ny = ux

        let jitterLimit = min(style.endpointJitter, length * 0.06)
        let j0x = rng.nextSigned() * jitterLimit
        let j0y = rng.nextSigned() * jitterLimit
        let j3x = rng.nextSigned() * jitterLimit
        let j3y = rng.nextSigned() * jitterLimit

        let overMin = useCornerOvershoot ? style.cornerOvershootMin : style.overshootMin
        let overMax = useCornerOvershoot ? style.cornerOvershootMax : style.overshootMax
        let maxScaledOver = length * (useCornerOvershoot ? 0.12 : 0.08)
        let startOver = overshootStart ? min(rng.nextRange(overMin, overMax), maxScaledOver) : 0.0
        let endOver = overshootEnd ? min(rng.nextRange(overMin, overMax), maxScaledOver) : 0.0

        let p0x = Double(start.x) - ux * startOver + j0x
        let p0y = Double(start.y) - uy * startOver + j0y
        let p3x = Double(end.x) + ux * endOver + j3x
        let p3y = Double(end.y) + uy * endOver + j3y

        // Non-zero organic bow magnitude so straight lines always carry a subtle hand arc.
        let maxBow = min(style.bowCap, length * style.bowFactor)
        let bowSign: Double = rng.nextUnit() < 0.5 ? -1.0 : 1.0
        let primaryBow = bowSign * maxBow * rng.nextRange(0.35, 1.0)

        let t1 = rng.nextRange(0.28, 0.38)
        let t2 = rng.nextRange(0.62, 0.72)
        let off1 = primaryBow * rng.nextRange(0.75, 1.05)
        let off2 = primaryBow * rng.nextRange(0.65, 1.00)

        let c1x = p0x + (p3x - p0x) * t1 + nx * off1
        let c1y = p0y + (p3y - p0y) * t1 + ny * off1
        let c2x = p0x + (p3x - p0x) * t2 + nx * off2
        let c2y = p0y + (p3y - p0y) * t2 + ny * off2

        let effectiveLength = hypot(p3x - p0x, p3y - p0y) + abs(primaryBow) * 0.5
        let segments = max(
            minimumLineSegments,
            min(maximumLineSegments, Int(ceil(effectiveLength / targetSampleSpacing)))
        )

        return sampleCubicBezier(
            p0: CGPoint(x: p0x, y: p0y),
            c1: CGPoint(x: c1x, y: c1y),
            c2: CGPoint(x: c2x, y: c2y),
            p3: CGPoint(x: p3x, y: p3y),
            segments: segments
        )
    }

    /// Hand-drawn arrow: bowed shaft plus two smooth curved barb strokes starting near the tip.
    private static func handDrawnArrow(
        tail: CGPoint,
        tip: CGPoint,
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [MarkSubpath] {
        let length = Double(InkGeometry.distance(tail, tip))
        guard length.isFinite, length > 1e-4 else { return [] }

        let shaft = handDrawnSegment(
            from: tail,
            to: tip,
            overshootStart: true,
            overshootEnd: false,
            useCornerOvershoot: false,
            style: style,
            rng: &rng
        )
        guard let shaftTip = shaft.last else { return [] }

        let headLength = min(24.0, max(10.0, length * 0.25))
        let backAngle = atan2(Double(tail.y - tip.y), Double(tail.x - tip.x))
        let baseSpread = MarkGeometryBuilder.arrowheadAngleDegrees * Double.pi / 180.0

        let leftSpread = baseSpread + rng.nextRange(-3.0, 5.0) * Double.pi / 180.0
        let rightSpread = baseSpread + rng.nextRange(-3.0, 5.0) * Double.pi / 180.0
        let leftLength = headLength * rng.nextRange(0.92, 1.08)
        let rightLength = headLength * rng.nextRange(0.92, 1.08)

        let leftEnd = CGPoint(
            x: Double(shaftTip.x) + leftLength * cos(backAngle + leftSpread),
            y: Double(shaftTip.y) + leftLength * sin(backAngle + leftSpread)
        )
        let rightEnd = CGPoint(
            x: Double(shaftTip.x) + rightLength * cos(backAngle - rightSpread),
            y: Double(shaftTip.y) + rightLength * sin(backAngle - rightSpread)
        )

        let leftBarb = handDrawnBarb(from: shaftTip, to: leftEnd, flareSign: 1.0, style: style, rng: &rng)
        let rightBarb = handDrawnBarb(from: shaftTip, to: rightEnd, flareSign: -1.0, style: style, rng: &rng)

        var subpaths: [MarkSubpath] = [MarkSubpath(points: shaft, isClosed: false)]
        if !leftBarb.isEmpty {
            subpaths.append(MarkSubpath(points: leftBarb, isClosed: false))
        }
        if !rightBarb.isEmpty {
            subpaths.append(MarkSubpath(points: rightBarb, isClosed: false))
        }
        return subpaths
    }

    private static func handDrawnBarb(
        from origin: CGPoint,
        to end: CGPoint,
        flareSign: Double,
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [CGPoint] {
        let dx = Double(end.x - origin.x)
        let dy = Double(end.y - origin.y)
        let length = hypot(dx, dy)
        guard length.isFinite, length > 1e-4 else { return [] }

        let nx = -dy / length
        let ny = dx / length
        let tipJitter = min(0.75, style.endpointJitter * 0.5)
        let p0 = CGPoint(
            x: Double(origin.x) + rng.nextSigned() * tipJitter,
            y: Double(origin.y) + rng.nextSigned() * tipJitter
        )
        let p3 = CGPoint(
            x: Double(end.x) + rng.nextSigned() * min(style.endpointJitter, length * 0.08),
            y: Double(end.y) + rng.nextSigned() * min(style.endpointJitter, length * 0.08)
        )

        let bow = flareSign * min(2.6, length * 0.10) * rng.nextRange(0.4, 1.0)
        let c1 = CGPoint(
            x: Double(p0.x) + (Double(p3.x) - Double(p0.x)) * 0.35 + nx * bow,
            y: Double(p0.y) + (Double(p3.y) - Double(p0.y)) * 0.35 + ny * bow
        )
        let c2 = CGPoint(
            x: Double(p0.x) + (Double(p3.x) - Double(p0.x)) * 0.70 + nx * (bow * 0.7),
            y: Double(p0.y) + (Double(p3.y) - Double(p0.y)) * 0.70 + ny * (bow * 0.7)
        )
        let segments = max(minimumBarbSegments, Int(ceil(length / 4.0)))
        return sampleCubicBezier(p0: p0, c1: c1, c2: c2, p3: p3, segments: segments)
    }

    /// Four separate clockwise hand-drawn edges (top -> right -> bottom -> left)
    /// with subtle corner overshoot so boxes read like Excalidraw sketches.
    private static func handDrawnRectEdges(
        rect: CGRect,
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [MarkSubpath] {
        let topLeft = CGPoint(x: rect.minX, y: rect.minY)
        let topRight = CGPoint(x: rect.maxX, y: rect.minY)
        let bottomRight = CGPoint(x: rect.maxX, y: rect.maxY)
        let bottomLeft = CGPoint(x: rect.minX, y: rect.maxY)
        let edges: [(CGPoint, CGPoint)] = [
            (topLeft, topRight),
            (topRight, bottomRight),
            (bottomRight, bottomLeft),
            (bottomLeft, topLeft),
        ]

        var subpaths: [MarkSubpath] = []
        subpaths.reserveCapacity(4)
        for (start, end) in edges {
            let points = handDrawnSegment(
                from: start,
                to: end,
                overshootStart: true,
                overshootEnd: true,
                useCornerOvershoot: true,
                style: style,
                rng: &rng
            )
            if !points.isEmpty {
                subpaths.append(MarkSubpath(points: points, isClosed: false))
            }
        }
        return subpaths
    }

    /// Polygon drawn edge-by-edge in clockwise order (screen coordinates, y-down).
    private static func handDrawnPolygonEdges(
        corners: [CGPoint],
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [MarkSubpath] {
        guard corners.count >= 3 else { return [] }
        let ordered = clockwiseOrder(corners)
        var subpaths: [MarkSubpath] = []
        subpaths.reserveCapacity(ordered.count)
        for index in ordered.indices {
            let start = ordered[index]
            let end = ordered[(index + 1) % ordered.count]
            let points = handDrawnSegment(
                from: start,
                to: end,
                overshootStart: true,
                overshootEnd: true,
                useCornerOvershoot: true,
                style: style,
                rng: &rng
            )
            if !points.isEmpty {
                subpaths.append(MarkSubpath(points: points, isClosed: false))
            }
        }
        return subpaths
    }

    /// Ensures clockwise vertex ordering in screen-space (top-left origin, y-down)
    /// while keeping the first vertex fixed.
    private static func clockwiseOrder(_ corners: [CGPoint]) -> [CGPoint] {
        guard corners.count >= 3 else { return corners }
        var twiceSignedArea: Double = 0
        for index in corners.indices {
            let current = corners[index]
            let next = corners[(index + 1) % corners.count]
            twiceSignedArea += Double(current.x) * Double(next.y) - Double(next.x) * Double(current.y)
        }
        // In y-down screen coordinates, positive shoelace area is clockwise.
        if twiceSignedArea < 0 {
            return [corners[0]] + corners.dropFirst().reversed()
        }
        return corners
    }

    /// Smooth slightly-asymmetric hand-drawn ellipse/loop with a natural felt-tip
    /// overdraw overlap (14°–20° past 360°) returned as an open subpath.
    private static func handDrawnCircle(
        centre: CGPoint,
        ringPoint: CGPoint,
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [CGPoint] {
        let rawDistance = Double(InkGeometry.distance(centre, ringPoint))
        let baseRadius = max(MarkGeometryBuilder.minimumCircleRadius, rawDistance)
        let baseStartAngle: Double = rawDistance > 1e-4
            ? atan2(Double(ringPoint.y - centre.y), Double(ringPoint.x - centre.x))
            : 0.0

        let centerJitter = min(style.circleCenterJitter, baseRadius * 0.06)
        let cx = Double(centre.x) + rng.nextSigned() * centerJitter
        let cy = Double(centre.y) + rng.nextSigned() * centerJitter

        // Asymmetric rx / ry varied by ~2–4% plus gentle low-frequency radial modulation.
        let rxScale = 1.0 + rng.nextSigned() * style.circleRadiusVariance
        let ryScale = 1.0 + rng.nextSigned() * style.circleRadiusVariance
        let rx = baseRadius * rxScale
        let ry = baseRadius * ryScale

        let harmonic2Amp = baseRadius * rng.nextRange(0.005, 0.014)
        let harmonic3Amp = baseRadius * rng.nextRange(0.002, 0.008)
        let phase2 = rng.nextRange(0.0, 2.0 * Double.pi)
        let phase3 = rng.nextRange(0.0, 2.0 * Double.pi)

        let tilt = rng.nextSigned() * 0.07
        let cosTilt = cos(tilt)
        let sinTilt = sin(tilt)

        let overlapDegrees = rng.nextRange(style.circleOverlapMinDegrees, style.circleOverlapMaxDegrees)
        let totalSweep = 2.0 * Double.pi + overlapDegrees * Double.pi / 180.0
        let startAngle = baseStartAngle + style.circleAngleOffsetRadians + rng.nextSigned() * 0.12

        // Subtle radial lift-off drift over the final overdraw overlap.
        let overlapDrift = rng.nextSigned() * min(2.2, baseRadius * 0.035)

        let approxLength = totalSweep * 0.5 * (rx + ry)
        let pointCount = max(
            minimumCirclePoints,
            min(maximumCirclePoints, Int((approxLength / targetSampleSpacing).rounded()) + 1)
        )

        var output: [CGPoint] = []
        output.reserveCapacity(pointCount)
        let denominator = Double(pointCount - 1)
        for index in 0..<pointCount {
            let u = Double(index) / denominator
            let theta = startAngle + totalSweep * u
            let radialMod = harmonic2Amp * sin(2.0 * theta + phase2)
                + harmonic3Amp * sin(3.0 * theta + phase3)
                + overlapDrift * u * u

            let localX = (rx + radialMod) * cos(theta)
            let localY = (ry + radialMod) * sin(theta)

            let rotatedX = localX * cosTilt - localY * sinTilt
            let rotatedY = localX * sinTilt + localY * cosTilt
            output.append(CGPoint(x: cx + rotatedX, y: cy + rotatedY))
        }
        return output
    }

    /// Smooth Catmull-Rom spline with gentle low-frequency sinusoidal perpendicular
    /// hand drift (no jagged per-vertex noise).
    private static func handDrawnCurve(
        points: [CGPoint],
        style: PassStyle,
        rng: inout SplitMix64
    ) -> [CGPoint] {
        guard points.count >= 2 else { return [] }
        if points.count == 2 {
            return handDrawnSegment(
                from: points[0],
                to: points[1],
                overshootStart: true,
                overshootEnd: true,
                useCornerOvershoot: false,
                style: style,
                rng: &rng
            )
        }

        let dense = adaptiveCatmullRom(points)
        guard dense.count >= 2 else { return [] }

        var cumulativeLengths: [Double] = [0.0]
        cumulativeLengths.reserveCapacity(dense.count)
        var totalLength: Double = 0.0
        for index in 1..<dense.count {
            totalLength += segmentLength(dense[index - 1], dense[index])
            cumulativeLengths.append(totalLength)
        }
        guard totalLength.isFinite, totalLength > 1e-4 else { return [] }

        let freq1 = rng.nextRange(1.0, 2.2)
        let freq2 = rng.nextRange(2.2, 3.6)
        let phase1 = rng.nextRange(0.0, 2.0 * Double.pi)
        let phase2 = rng.nextRange(0.0, 2.0 * Double.pi)

        let maxAmp = min(style.curveDriftCap, totalLength * style.curveDriftFactor)
        let amp1 = maxAmp * rng.nextRange(0.45, 1.0)
        let amp2 = amp1 * rng.nextRange(0.2, 0.45)

        let endpointShift = min(style.endpointJitter, totalLength * 0.02)
        let baseShiftX = rng.nextSigned() * endpointShift * 0.5
        let baseShiftY = rng.nextSigned() * endpointShift * 0.5

        var output: [CGPoint] = []
        output.reserveCapacity(dense.count)
        for index in dense.indices {
            let u = cumulativeLengths[index] / totalLength
            let (nx, ny) = normalAt(index: index, in: dense)
            let envelope = 0.35 + 0.65 * sin(Double.pi * u)
            let drift = (amp1 * sin(freq1 * Double.pi * u + phase1)
                + amp2 * sin(freq2 * Double.pi * u + phase2)) * envelope
            let point = dense[index]
            output.append(
                CGPoint(
                    x: Double(point.x) + nx * drift + baseShiftX,
                    y: Double(point.y) + ny * drift + baseShiftY
                )
            )
        }
        return output
    }

    private static func adaptiveCatmullRom(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count >= 3 else { return points }
        let padded = [points[0]] + points + [points[points.count - 1]]
        var output: [CGPoint] = [points[0]]
        for index in 1..<(padded.count - 2) {
            let p0 = padded[index - 1]
            let p1 = padded[index]
            let p2 = padded[index + 1]
            let p3 = padded[index + 2]
            let chord = segmentLength(p1, p2)
            let samples = max(
                minimumCurveSamplesPerSegment,
                min(maximumCurveSamplesPerSegment, Int(ceil(chord / targetSampleSpacing)))
            )
            for step in 1...samples {
                let t = Double(step) / Double(samples)
                let t2 = t * t
                let t3 = t2 * t
                func axis(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> Double {
                    let da = Double(a), db = Double(b), dc = Double(c), dd = Double(d)
                    return 0.5 * (
                        (2.0 * db)
                        + (-da + dc) * t
                        + (2.0 * da - 5.0 * db + 4.0 * dc - dd) * t2
                        + (-da + 3.0 * db - 3.0 * dc + dd) * t3
                    )
                }
                output.append(
                    CGPoint(
                        x: axis(p0.x, p1.x, p2.x, p3.x),
                        y: axis(p0.y, p1.y, p2.y, p3.y)
                    )
                )
            }
        }
        return output
    }

    private static func normalAt(index: Int, in points: [CGPoint]) -> (Double, Double) {
        let last = points.count - 1
        var prevIndex = max(0, index - 1)
        var nextIndex = min(last, index + 1)

        var dx = Double(points[nextIndex].x - points[prevIndex].x)
        var dy = Double(points[nextIndex].y - points[prevIndex].y)
        var length = hypot(dx, dy)

        // Expand window if neighbouring samples coincide.
        while length <= 1e-6 && (prevIndex > 0 || nextIndex < last) {
            if prevIndex > 0 { prevIndex -= 1 }
            if nextIndex < last { nextIndex += 1 }
            dx = Double(points[nextIndex].x - points[prevIndex].x)
            dy = Double(points[nextIndex].y - points[prevIndex].y)
            length = hypot(dx, dy)
        }

        guard length > 1e-6 else { return (0.0, 1.0) }
        return (-dy / length, dx / length)
    }

    private static func sampleCubicBezier(
        p0: CGPoint,
        c1: CGPoint,
        c2: CGPoint,
        p3: CGPoint,
        segments: Int
    ) -> [CGPoint] {
        let count = max(1, segments)
        var output: [CGPoint] = []
        output.reserveCapacity(count + 1)
        for step in 0...count {
            let t = Double(step) / Double(count)
            let mt = 1.0 - t
            let mt2 = mt * mt
            let mt3 = mt2 * mt
            let t2 = t * t
            let t3 = t2 * t
            let x = mt3 * Double(p0.x)
                + 3.0 * mt2 * t * Double(c1.x)
                + 3.0 * mt * t2 * Double(c2.x)
                + t3 * Double(p3.x)
            let y = mt3 * Double(p0.y)
                + 3.0 * mt2 * t * Double(c1.y)
                + 3.0 * mt * t2 * Double(c2.y)
                + t3 * Double(p3.y)
            output.append(CGPoint(x: x, y: y))
        }
        return output
    }

    // MARK: - Validation & Helpers

    private static func isValid(_ drawing: OverlayDrawing) -> Bool {
        switch drawing {
        case .shape(_, let points, _):
            guard !points.isEmpty else { return false }
            return points.allSatisfy { $0.x.isFinite && $0.y.isFinite }
        case .highlight(let rect):
            return rect.origin.x.isFinite
                && rect.origin.y.isFinite
                && rect.size.width.isFinite
                && rect.size.height.isFinite
                && rect.width > 0
                && rect.height > 0
        }
    }

    private static func segmentLength(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot(Double(b.x - a.x), Double(b.y - a.y))
    }

    /// Deterministic SplitMix64 PRNG (zero global state).
    private struct SplitMix64 {
        private var state: UInt64

        init(seed: UInt64) {
            self.state = seed
        }

        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }

        /// Uniform value in `[0, 1)`.
        mutating func nextUnit() -> Double {
            Double(next() >> 11) / Double(1 << 53)
        }

        /// Uniform value in `[-1, 1)`.
        mutating func nextSigned() -> Double {
            nextUnit() * 2.0 - 1.0
        }

        /// Uniform value in `[lower, upper)`.
        mutating func nextRange(_ lower: Double, _ upper: Double) -> Double {
            lower + (upper - lower) * nextUnit()
        }
    }
}

// MARK: - Sequential Pen Pacing

public enum SketchDrawPacing {
    public static let screenMarkDurationSeconds: Double = 0.35
    public static let minSketchDurationSeconds: Double = 0.55
    public static let maxSketchDurationSeconds: Double = 1.45
    public static let targetPointsPerSecond: Double = 420
    public static let penLiftSeconds: Double = 0.10
    public static let secondaryPassLag: Double = 0.14
    public static let secondaryPassOpacity: Double = 0.62
    public static let secondaryPassWidthScale: Double = 0.82

    private static let backlogCompressionThresholdSeconds: Double = 1.6
    private static let backlogCompressionRampSeconds: Double = 0.4
    private static let compressedPenLiftSeconds: Double = 0.03
    private static let fillRevealStart: Double = 0.50
    private static let labelRevealStart: Double = 0.62

    /// Natural drawing duration: snappy 0.35s for screen marks; length-proportional 0.55...1.45s for hand-drawn sketches.
    public static func duration(for geometry: MarkGeometry, handDrawn: Bool) -> Double {
        guard handDrawn else { return screenMarkDurationSeconds }
        let length = HandDrawnStrokeBuilder.pathLength(of: geometry)
        guard length.isFinite, length > 0 else { return minSketchDurationSeconds }
        let naturalDuration = length / targetPointsPerSecond
        return min(maxSketchDurationSeconds, max(minSketchDurationSeconds, naturalDuration))
    }

    /// Sequential start timestamp so shapes stream one-by-one like a real hand instead of flashing simultaneously.
    /// If queued backlog exceeds 1.6s ahead of `now`, gently compresses the pen-lift pause (e.g., to 0.03s or slight overlap)
    /// so visual drawing stays naturally synced with narration.
    public static func scheduledStart(after previousEnd: Date?, now: Date, handDrawn: Bool) -> Date {
        guard handDrawn, let previousEnd else { return now }
        let backlog = previousEnd.timeIntervalSince(now)
        guard backlog > 0 else { return now }

        if backlog <= backlogCompressionThresholdSeconds {
            return previousEnd.addingTimeInterval(penLiftSeconds)
        }

        let excess = backlog - backlogCompressionThresholdSeconds
        let blend = min(1.0, excess / backlogCompressionRampSeconds)
        let pause = penLiftSeconds + (compressedPenLiftSeconds - penLiftSeconds) * blend
        return previousEnd.addingTimeInterval(pause)
    }

    /// Smooth human pen velocity curve (0...1 -> 0...1): gentle touchdown, fluid glide, soft finish (smooth easeInOut).
    public static func humanPenProgress(linear: Double) -> Double {
        let x = clampUnit(linear)
        return x * x * (3.0 - 2.0 * x)
    }

    /// Trailing Pass 1 (echo stroke) progress (0...1 -> 0...1): starts once primary reaches `secondaryPassLag`,
    /// smoothly catches up to 1.0 as primary reaches 1.0.
    public static func secondaryPassProgress(primary: Double) -> Double {
        let p = clampUnit(primary)
        guard p > secondaryPassLag else { return 0.0 }
        if p >= 1.0 { return 1.0 }
        let u = (p - secondaryPassLag) / (1.0 - secondaryPassLag)
        // Gently convex ease-in so the echo stroke stays trailing behind Pass 0
        // and catches up cleanly to 1.0 as Pass 0 finishes.
        return u * (0.35 + 0.65 * u)
    }

    /// Delayed glass fill opacity (0...1): 0 until primary 0.50, smoothly eases 0 -> 1 over 0.50...1.0.
    public static func fillOpacity(for primary: Double) -> Double {
        let p = clampUnit(primary)
        guard p > fillRevealStart else { return 0.0 }
        if p >= 1.0 { return 1.0 }
        let u = (p - fillRevealStart) / (1.0 - fillRevealStart)
        return smoothstep(u)
    }

    /// Delayed label reveal opacity (0...1): 0 until primary 0.62, smoothly eases 0 -> 1 over 0.62...1.0.
    public static func labelOpacity(for primary: Double) -> Double {
        let p = clampUnit(primary)
        guard p > labelRevealStart else { return 0.0 }
        if p >= 1.0 { return 1.0 }
        let u = (p - labelRevealStart) / (1.0 - labelRevealStart)
        return smoothstep(u)
    }

    private static func clampUnit(_ value: Double) -> Double {
        guard value.isFinite else { return 0.0 }
        return min(1.0, max(0.0, value))
    }

    private static func smoothstep(_ u: Double) -> Double {
        let clamped = clampUnit(u)
        return clamped * clamped * (3.0 - 2.0 * clamped)
    }
}
