//
//  AssistantMarksLayer.swift
//  LocalClicky
//
//  Draws the assistant's marks on one overlay window. It only strokes the
//  points MarkGeometry produced; there is no geometry decision here.
//
//  Painting order follows the contrast review: all white casings of every mark
//  first, then all dark casings, then all cores, so a core is never covered by
//  another mark's casing. Every mark is two sketchy passes of the same figure.
//  Round caps and joins, alpha 1.0 (the model's group opacity is the only fade),
//  no glow, blur or shadow. When Differentiate Without Colour (or the High
//  visibility preset) asks for it, only the cores are dashed 8 on, 5 off.
//
//  The draw-on is `progress`, animated by the model. The layer is decorative:
//  hidden from assistive technology (the assistant says what it marked out
//  loud) and from clicks.
//

import AppKit
import LocalBrainKit
import SwiftUI

extension SketchColor {
    var glassStrokeColor: Color {
        switch self {
        case .blue:
            return Color(red: 0x58 / 255.0, green: 0xA6 / 255.0, blue: 1.0)
        case .amber:
            return Color(red: 1.0, green: 0xC7 / 255.0, blue: 0x57 / 255.0)
        case .green:
            return Color(red: 0x5C / 255.0, green: 0xE0 / 255.0, blue: 0xA8 / 255.0)
        case .coral:
            return Color(red: 1.0, green: 0x7E / 255.0, blue: 0x8A / 255.0)
        case .violet:
            return Color(red: 0xC4 / 255.0, green: 0x9B / 255.0, blue: 1.0)
        }
    }

    var glassFillColor: Color {
        switch self {
        case .blue:
            return Color(red: 30.0 / 255.0, green: 107.0 / 255.0, blue: 1.0, opacity: 0.20)
        case .amber:
            return Color(red: 1.0, green: 193.0 / 255.0, blue: 77.0 / 255.0, opacity: 0.17)
        case .green:
            return Color(red: 92.0 / 255.0, green: 224.0 / 255.0, blue: 168.0 / 255.0, opacity: 0.17)
        case .coral:
            return Color(red: 1.0, green: 110.0 / 255.0, blue: 128.0 / 255.0, opacity: 0.18)
        case .violet:
            return Color(red: 176.0 / 255.0, green: 124.0 / 255.0, blue: 1.0, opacity: 0.18)
        }
    }
}

/// A set of polylines, trimmed to the fraction `progress` of its total length
/// for the draw-on animation. When `smoothCurves` is true, vertices are bridged
/// with midpoint quadratic Beziers so hand-drawn strokes read as fluid ink.
struct MarkShape: Shape {
    let subpaths: [MarkSubpath]
    var progress: Double
    var smoothCurves: Bool = false

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress > 0 else { return Path() }
        var path = Path()
        for subpath in subpaths {
            let points = subpath.points
            guard let first = points.first else { continue }
            if smoothCurves && points.count >= 3 {
                if subpath.isClosed {
                    let count = points.count
                    let firstMid = CGPoint(
                        x: (points[count - 1].x + points[0].x) * 0.5,
                        y: (points[count - 1].y + points[0].y) * 0.5
                    )
                    path.move(to: firstMid)
                    for index in 0..<count {
                        let next = points[(index + 1) % count]
                        let mid = CGPoint(
                            x: (points[index].x + next.x) * 0.5,
                            y: (points[index].y + next.y) * 0.5
                        )
                        path.addQuadCurve(to: mid, control: points[index])
                    }
                    path.closeSubpath()
                } else {
                    path.move(to: first)
                    for index in 1..<(points.count - 1) {
                        let mid = CGPoint(
                            x: (points[index].x + points[index + 1].x) * 0.5,
                            y: (points[index].y + points[index + 1].y) * 0.5
                        )
                        path.addQuadCurve(to: mid, control: points[index])
                    }
                    path.addLine(to: points[points.count - 1])
                }
            } else {
                path.move(to: first)
                for point in points.dropFirst() { path.addLine(to: point) }
                if subpath.isClosed { path.closeSubpath() }
            }
        }
        return progress >= 1 ? path : path.trimmedPath(from: 0, to: CGFloat(min(1, max(0, progress))))
    }
}

/// One overlay window's share of the marks: those drawn for its own display.
struct AssistantMarksLayer: View {
    @ObservedObject var marks: AssistantMarksModel
    let style: ResolvedInkStyle
    let screenFrame: CGRect
    @Environment(\.accessibilityReduceMotion) private var envReduceMotion

    private var reduceMotion: Bool {
        envReduceMotion || NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }

    var body: some View {
        let mine = marks.marks.filter { $0.displayFrame == screenFrame }
        let myMotions = marks.motions.filter { $0.displayFrame == screenFrame }
        if !mine.isEmpty || !myMotions.isEmpty {
            let layers = style.assistantMark.layers
            let showsPlate = mine.contains(where: \.showsBackdropPlate)
            let plateRect = showsPlate
                ? SketchBackdropBounds.plateRect(for: mine.map(\.geometry), in: screenFrame.size)
                : nil
            let needsContinuousFrames = !myMotions.isEmpty
                || marks.hasActiveDrawAnimations(for: screenFrame, reduceMotion: reduceMotion)

            TimelineView(.animation(minimumInterval: nil, paused: marks.isPaused || reduceMotion || !needsContinuousFrames)) { timeline in
                ZStack(alignment: .topLeading) {
                    if let plate = plateRect {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(red: 0.05, green: 0.08, blue: 0.13).opacity(0.82))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(Color(red: 0.48, green: 0.75, blue: 1.0).opacity(0.28), lineWidth: 1.2)
                            )
                            .frame(width: plate.width, height: plate.height)
                            .position(x: plate.midX, y: plate.midY)
                    }

                    // Tinted rounded glass card fills underneath sketchy box casings and cores.
                    ForEach(mine) { mark in
                        if mark.isFilledBox, let rect = mark.boxRect {
                            let primary = marks.markDrawProgress(for: mark, at: timeline.date, reduceMotion: reduceMotion)
                            let fillOpacity = mark.handDrawn
                                ? SketchDrawPacing.fillOpacity(for: primary)
                                : primary
                            RoundedRectangle(cornerRadius: MarkGeometryBuilder.boxCornerRadius, style: .continuous)
                                .fill(mark.color.glassFillColor)
                                .frame(width: rect.width, height: rect.height)
                                .position(x: rect.midX, y: rect.midY)
                                .opacity(fillOpacity)
                        }
                    }

                    // Existing casing -> core painting order.
                    ForEach(0..<layers.count, id: \.self) { layerIndex in
                        let layer = layers[layerIndex]
                        let isCore = layerIndex == layers.count - 1
                        ForEach(mine) { mark in
                            let primary = marks.markDrawProgress(for: mark, at: timeline.date, reduceMotion: reduceMotion)
                            let strokeColor: Color = (isCore && (mark.showsBackdropPlate || mark.color != .blue))
                                ? mark.color.glassStrokeColor
                                : Color(layer)
                            ForEach(0..<mark.geometry.passes.count, id: \.self) { pass in
                                let isSecondaryHandDrawn = mark.handDrawn && pass > 0
                                let passProgress = isSecondaryHandDrawn
                                    ? SketchDrawPacing.secondaryPassProgress(primary: primary)
                                    : primary
                                let widthScale = isSecondaryHandDrawn
                                    ? SketchDrawPacing.secondaryPassWidthScale
                                    : 1.0
                                let passOpacity = isSecondaryHandDrawn
                                    ? SketchDrawPacing.secondaryPassOpacity
                                    : 1.0
                                MarkShape(
                                    subpaths: mark.geometry.passes[pass],
                                    progress: passProgress,
                                    smoothCurves: mark.handDrawn
                                )
                                .stroke(strokeColor, style: strokeStyle(for: layer, isCore: isCore, widthScale: widthScale))
                                .opacity(passOpacity)
                            }
                        }
                    }

                    if !myMotions.isEmpty && !reduceMotion {
                        SketchMotionsCanvas(motions: myMotions, date: timeline.date, size: screenFrame.size)
                    }

                    // A sketch's labels, over every stroke. They share the mark's draw-on (for hand-drawn
                    // marks fading in as the stroke finishes; with Reduce Motion immediately visible) and
                    // the group's fade.
                    ForEach(mine) { mark in
                        if let label = mark.label {
                            let primary = marks.markDrawProgress(for: mark, at: timeline.date, reduceMotion: reduceMotion)
                            let labelOpacity = mark.handDrawn
                                ? SketchDrawPacing.labelOpacity(for: primary)
                                : primary
                            SketchLabelView(label: label).opacity(labelOpacity)
                        }
                    }
                }
            }
            .frame(width: screenFrame.width, height: screenFrame.height, alignment: .topLeading)
            .compositingGroup()
            .opacity(marks.groupOpacity)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func strokeStyle(for layer: InkStrokeLayer, isCore: Bool, widthScale: Double = 1.0) -> StrokeStyle {
        let dashed = isCore && style.assistantDashed
        return StrokeStyle(lineWidth: layer.width * widthScale,
                           lineCap: .round,
                           lineJoin: .round,
                           dash: dashed ? style.assistantDashPattern.map { CGFloat($0) } : [])
    }
}

private struct SketchMotionsCanvas: View {
    let motions: [AssistantMarksModel.Motion]
    let date: Date
    let size: CGSize

    var body: some View {
        ZStack(alignment: .topLeading) {
            ForEach(motions) { motion in
                let elapsed = max(0, date.timeIntervalSince(motion.startDate))
                let period = max(0.1, motion.durationSeconds)
                let phase = (elapsed / period).truncatingRemainder(dividingBy: 1.0)
                let strokeColor = motion.color.glassStrokeColor

                switch motion.kind {
                case .flow:
                    ForEach(0..<3, id: \.self) { dotIndex in
                        let fraction = (phase + Double(dotIndex) / 3.0).truncatingRemainder(dividingBy: 1.0)
                        if let point = SketchPathSampler.point(along: motion.overlayPoints, fraction: fraction) {
                            ZStack {
                                Circle()
                                    .fill(strokeColor.opacity(0.32))
                                    .frame(width: 14, height: 14)
                                Circle()
                                    .fill(strokeColor)
                                    .frame(width: 7.5, height: 7.5)
                                    .shadow(color: strokeColor.opacity(0.9), radius: 4, x: 0, y: 0)
                            }
                            .position(point)
                        }
                    }

                case .pulse:
                    let wave = 0.5 - 0.5 * cos(phase * 2.0 * .pi)
                    let scale = 0.85 + 0.40 * wave
                    let opacity = 0.85 - 0.65 * wave
                    ForEach(Array(motion.overlayPoints.enumerated()), id: \.offset) { _, point in
                        Circle()
                            .stroke(strokeColor, lineWidth: 2.5)
                            .frame(width: 26, height: 26)
                            .scaleEffect(scale)
                            .opacity(opacity)
                            .position(point)
                    }

                case .move:
                    let pingPong = phase < 0.5 ? (phase * 2.0) : (2.0 - phase * 2.0)
                    let eased = SketchPathSampler.easeInOut(pingPong)
                    if let point = SketchPathSampler.point(along: motion.overlayPoints, fraction: eased) {
                        markerDot(color: strokeColor, at: point)
                    }

                case .orbit:
                    if motion.overlayPoints.count >= 2 {
                        let point = SketchPathSampler.orbitPoint(
                            center: motion.overlayPoints[0],
                            edgePoint: motion.overlayPoints[1],
                            fraction: phase
                        )
                        markerDot(color: strokeColor, at: point)
                    }
                }
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }

    @ViewBuilder
    private func markerDot(color: Color, at point: CGPoint) -> some View {
        ZStack {
            Circle()
                .fill(color.opacity(0.28))
                .frame(width: 20, height: 20)
            Circle()
                .fill(color)
                .overlay(Circle().stroke(Color.white.opacity(0.9), lineWidth: 1.5))
                .frame(width: 10, height: 10)
                .shadow(color: color.opacity(0.85), radius: 5, x: 0, y: 0)
        }
        .position(point)
    }
}

/// A label: white text on a dark translucent backing, a contrast of at least 4.5:1 over any background
/// (SketchLabelStyle.worstCaseContrast).
struct SketchLabelView: View {
    let label: MarkLabel

    var body: some View {
        Text(label.text)
            .font(.system(size: SketchLabelStyle.fontSize, weight: .semibold))
            .foregroundColor(.white)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, SketchLabelPlacement.backingPadding / 2)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(Color.black.opacity(SketchLabelStyle.backingOpacity)))
            .position(label.position)
    }
}
