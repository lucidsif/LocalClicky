//
//  AdvocateOverlayWindow.swift
//  LocalClicky
//
//  Silent, real-time hand-drawn visual coaching overlay for Conversational
//  Advocate mode. Renders a compact floating dark-glass status pill and up to
//  three coaching callout cards with Rough/Excalidraw-style double-pass
//  animated ink glyphs and wavy ask-prompt underlines.
//
//  100% silent (zero audio output), non-activating (never steals focus from
//  Zoom/Meet/browsers), and invisible to screen shares (`sharingType = .none`).
//

import AppKit
import Combine
import LocalBrainKit
import SwiftUI

// MARK: - Top-Right HUD Coordination Registry

/// Lightweight `@MainActor` registry tracking active top-right HUD heights so
/// stacked overlays (`LiveCompanionOverlayWindowController`,
/// `AdvocateOverlayWindowController`, and Drive/Draft/Agent run panels) never
/// overlap each other in the top-right corner.
@MainActor
enum TopRightHUDRegistry {
    nonisolated static let liveCompanionID = "liveCompanion"
    nonisolated static let advocateID = "advocate"
    static let stackGap: CGFloat = 12
    static let maxReservedInset: CGFloat = 400
    static let didChangeNotification = Notification.Name("LocalClicky.TopRightHUDRegistryDidChange")

    private static var reservedHeights: [String: CGFloat] = [:]

    static func setReservedHeight(_ height: CGFloat, for id: String) {
        let clamped = max(0, ceil(height))
        let previous = reservedHeights[id] ?? 0
        if clamped <= 0 {
            guard reservedHeights.removeValue(forKey: id) != nil else { return }
        } else {
            guard abs(previous - clamped) > 0.5 else { return }
            reservedHeights[id] = clamped
        }
        NotificationCenter.default.post(
            name: didChangeNotification,
            object: nil,
            userInfo: ["id": id]
        )
    }

    static func totalReservedTopInset(excluding id: String? = nil) -> CGFloat {
        let activeHeights = reservedHeights.compactMap { key, value -> CGFloat? in
            if let id, key == id { return nil }
            return value > 0 ? value : nil
        }
        guard !activeHeights.isEmpty else { return 0 }
        let total = activeHeights.reduce(0, +) + CGFloat(activeHeights.count) * stackGap
        return min(maxReservedInset, total)
    }
}

// MARK: - Observable State Model

@MainActor
final class AdvocateOverlayModel: ObservableObject {
    @Published var isListening: Bool = false
    @Published var isEvaluating: Bool = false
    @Published var audioLevel: CGFloat = 0
    @Published var briefTitle: String = ""
    @Published var mode: AdvocateMode = .coach
    @Published var speakerMode: SpeakerAttributionMode = .autoFirstIsUser
    @Published var hasEnrolledUserVoice: Bool = false
    @Published var hasSavedVoiceprint: Bool = false
    @Published var enrolledAllyCount: Int = 0
    @Published var enrolledAllyNames: [String] = []
    @Published var isSystemAudioActive: Bool = false
    @Published var hasNeuralVoiceprint: Bool = false
    @Published var statusMessage: String? = nil
    @Published var claimsTrackedCount: Int = 0
    @Published var callsUsed: Int = 0
    @Published var streamingAnswerCue: StreamingAnswerCue? = nil
    @Published var streamingCoachCallout: StreamingCoachCallout? = nil
    @Published var callouts: [AdvocateCallout] = []
    @Published var maxPanelHeight: CGFloat = 720

    var onStopRequested: (@MainActor () -> Void)?
    var onDismissCallout: (@MainActor (UUID) -> Void)?
    var onDismissStreamingAnswerCue: (@MainActor () -> Void)?
    var onDismissStreamingCoachCallout: (@MainActor () -> Void)?
    var onClearAll: (@MainActor () -> Void)?
    var onSelectMode: (@MainActor (AdvocateMode) -> Void)?
    var onSelectSpeakerMode: (@MainActor (SpeakerAttributionMode) -> Void)?
    var onLayoutMetricsChanged: (@MainActor () -> Void)?

    init(
        isListening: Bool = false,
        isEvaluating: Bool = false,
        audioLevel: CGFloat = 0,
        briefTitle: String = "",
        mode: AdvocateMode = .coach,
        speakerMode: SpeakerAttributionMode = .autoFirstIsUser,
        hasEnrolledUserVoice: Bool = false,
        hasSavedVoiceprint: Bool = false,
        enrolledAllyCount: Int = 0,
        enrolledAllyNames: [String] = [],
        isSystemAudioActive: Bool = false,
        hasNeuralVoiceprint: Bool = false,
        statusMessage: String? = nil,
        claimsTrackedCount: Int = 0,
        callsUsed: Int = 0,
        streamingAnswerCue: StreamingAnswerCue? = nil,
        streamingCoachCallout: StreamingCoachCallout? = nil,
        callouts: [AdvocateCallout] = [],
        onStopRequested: (@MainActor () -> Void)? = nil,
        onDismissCallout: (@MainActor (UUID) -> Void)? = nil,
        onDismissStreamingAnswerCue: (@MainActor () -> Void)? = nil,
        onDismissStreamingCoachCallout: (@MainActor () -> Void)? = nil,
        onClearAll: (@MainActor () -> Void)? = nil,
        onSelectMode: (@MainActor (AdvocateMode) -> Void)? = nil,
        onSelectSpeakerMode: (@MainActor (SpeakerAttributionMode) -> Void)? = nil
    ) {
        self.isListening = isListening
        self.isEvaluating = isEvaluating
        self.audioLevel = audioLevel
        self.briefTitle = briefTitle
        self.mode = mode
        self.speakerMode = speakerMode
        self.hasEnrolledUserVoice = hasEnrolledUserVoice
        self.hasSavedVoiceprint = hasSavedVoiceprint
        self.enrolledAllyCount = enrolledAllyCount
        self.enrolledAllyNames = enrolledAllyNames
        self.isSystemAudioActive = isSystemAudioActive
        self.hasNeuralVoiceprint = hasNeuralVoiceprint
        self.statusMessage = statusMessage
        self.claimsTrackedCount = claimsTrackedCount
        self.callsUsed = callsUsed
        self.streamingAnswerCue = streamingAnswerCue
        self.streamingCoachCallout = streamingCoachCallout
        self.callouts = callouts
        self.onStopRequested = onStopRequested
        self.onDismissCallout = onDismissCallout
        self.onDismissStreamingAnswerCue = onDismissStreamingAnswerCue
        self.onDismissStreamingCoachCallout = onDismissStreamingCoachCallout
        self.onClearAll = onClearAll
        self.onSelectMode = onSelectMode
        self.onSelectSpeakerMode = onSelectSpeakerMode
    }
}

// MARK: - Visual Theme Helpers

private enum AdvocatePalette {
    static let emerald = Color(hex: "#34D399")
    static let coral = Color(hex: "#F87171")
    static let crimson = Color(hex: "#FF5A36")
    static let amber = Color(hex: "#FBBF24")
    static let sky = Color(hex: "#38BDF8")
    static let violet = Color(hex: "#A78BFA")
    static let glassFill = Color(red: 13.0 / 255.0, green: 18.0 / 255.0, blue: 28.0 / 255.0)
    static let cardFill = Color(red: 16.0 / 255.0, green: 21.0 / 255.0, blue: 32.0 / 255.0)

    static func accent(for action: AdvocateAction) -> Color {
        switch action {
        case .support:
            return emerald
        case .verify:
            return sky
        case .caution:
            return coral
        case .contradiction:
            return crimson
        case .answer:
            return violet
        case .noop:
            return DS.Colors.textSecondary
        }
    }

    static func underlineAccent(for action: AdvocateAction) -> Color {
        switch action {
        case .verify:
            return amber
        case .caution:
            return coral
        case .contradiction:
            return crimson
        case .support:
            return emerald
        case .answer:
            return violet
        case .noop:
            return DS.Colors.textSecondary
        }
    }

    static func glyphColor(
        for mark: AdvocateVisualMark,
        action: AdvocateAction,
        cueMove: AnswerCueMove? = nil
    ) -> Color {
        if action == .answer {
            return moveAccent(for: cueMove ?? .answer)
        }
        switch mark {
        case .checkmark:
            return emerald
        case .warningBox:
            return action == .contradiction ? crimson : coral
        case .underline:
            return amber
        case .answerCard:
            return moveAccent(for: cueMove ?? .answer)
        case .questionCallout:
            switch action {
            case .contradiction:
                return crimson
            case .caution:
                return coral
            case .verify:
                return sky
            case .support:
                return emerald
            case .answer:
                return moveAccent(for: cueMove ?? .answer)
            case .noop:
                return sky
            }
        case .none:
            return action == .noop ? DS.Colors.textSecondary : accent(for: action)
        }
    }

    static func fallbackBadge(for action: AdvocateAction, cueMove: AnswerCueMove? = nil) -> String {
        switch action {
        case .support:
            return "LOOKS SOLID"
        case .verify:
            return "VERIFY"
        case .caution:
            return "CAUTION"
        case .contradiction:
            return "CONTRADICTION"
        case .answer:
            return (cueMove ?? .answer).badgeLabel
        case .noop:
            return "NOTE"
        }
    }

    static func moveAccent(for move: AnswerCueMove) -> Color {
        switch move {
        case .answer:
            return violet
        case .staySilent:
            return coral
        case .pause, .slowDown:
            return amber
        case .askBack, .reframe:
            return sky
        }
    }

    static func modeAccent(for mode: AdvocateMode) -> Color {
        switch mode {
        case .coach:
            return emerald
        case .answerCue:
            return violet
        case .hybrid:
            return sky
        }
    }

    static func formattedSayLine(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if trimmed.lowercased().hasPrefix("say:") {
            let rest = trimmed.dropFirst(4).trimmingCharacters(in: .whitespacesAndNewlines)
            return rest.isEmpty ? trimmed : "Say: \(rest)"
        }
        return "Say: \(trimmed)"
    }
}

// MARK: - Hand-Drawn Rough-Style Animated Marks

struct AdvocateHandDrawnGlyph: View {
    let mark: AdvocateVisualMark
    let action: AdvocateAction
    var cueMove: AnswerCueMove? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var primaryProgress: CGFloat = 0
    @State private var secondaryProgress: CGFloat = 0

    private var strokeColor: Color {
        AdvocatePalette.glyphColor(for: mark, action: action, cueMove: cueMove)
    }

    var body: some View {
        ZStack {
            Circle()
                .fill(strokeColor.opacity(action == .contradiction ? 0.16 : 0.11))
                .overlay(
                    Circle()
                        .stroke(strokeColor.opacity(0.24), lineWidth: 0.9)
                )

            // Secondary looser echo pass (drawn slightly trailing behind Pass 0)
            AdvocateGlyphPathShape(mark: mark, pass: .secondary)
                .trim(from: 0, to: secondaryProgress)
                .stroke(
                    strokeColor.opacity(0.52),
                    style: StrokeStyle(lineWidth: 1.45, lineCap: .round, lineJoin: .round)
                )
                .padding(4)

            // Primary confident organic felt-tip pass
            AdvocateGlyphPathShape(mark: mark, pass: .primary)
                .trim(from: 0, to: primaryProgress)
                .stroke(
                    strokeColor,
                    style: StrokeStyle(lineWidth: 2.2, lineCap: .round, lineJoin: .round)
                )
                .padding(4)
        }
        .frame(width: 28, height: 28)
        .onAppear {
            animateDrawOn()
        }
        .accessibilityHidden(true)
    }

    private func animateDrawOn() {
        if reduceMotion {
            primaryProgress = 1
            secondaryProgress = 1
            return
        }
        primaryProgress = 0
        secondaryProgress = 0
        withAnimation(.easeOut(duration: 0.42)) {
            primaryProgress = 1
        }
        withAnimation(.easeOut(duration: 0.46).delay(0.08)) {
            secondaryProgress = 1
        }
    }
}

private enum AdvocateStrokePass {
    case primary
    case secondary
}

/// Deterministic organic hand-drawn SVG-style paths normalized to `[0, 1] x [0, 1]`.
/// Pass `.primary` draws the confident ink stroke; `.secondary` draws a looser,
/// slightly bowed & offset echo inspired by Rough.js / `HandDrawnStrokeBuilder`.
private struct AdvocateGlyphPathShape: Shape {
    let mark: AdvocateVisualMark
    let pass: AdvocateStrokePass

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 0, h > 0 else { return Path() }

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + nx * w, y: rect.minY + ny * h)
        }

        var path = Path()

        switch mark {
        case .checkmark:
            if pass == .primary {
                path.move(to: pt(0.14, 0.54))
                path.addQuadCurve(to: pt(0.39, 0.78), control: pt(0.27, 0.69))
                path.addCurve(
                    to: pt(0.89, 0.21),
                    control1: pt(0.55, 0.62),
                    control2: pt(0.71, 0.37)
                )
            } else {
                path.move(to: pt(0.18, 0.49))
                path.addQuadCurve(to: pt(0.41, 0.75), control: pt(0.30, 0.63))
                path.addCurve(
                    to: pt(0.85, 0.25),
                    control1: pt(0.57, 0.56),
                    control2: pt(0.73, 0.38)
                )
            }

        case .warningBox:
            if pass == .primary {
                // Slightly tilted hand-drawn warning triangle with subtle corner overshoots
                // Edge 1: top apex -> bottom-right
                path.move(to: pt(0.47, 0.11))
                path.addQuadCurve(to: pt(0.90, 0.85), control: pt(0.71, 0.44))
                // Edge 2: bottom-right -> bottom-left
                path.move(to: pt(0.92, 0.82))
                path.addQuadCurve(to: pt(0.10, 0.86), control: pt(0.51, 0.89))
                // Edge 3: bottom-left -> top apex
                path.move(to: pt(0.12, 0.88))
                path.addQuadCurve(to: pt(0.51, 0.09), control: pt(0.28, 0.47))
                // Bold exclamation stroke
                path.move(to: pt(0.50, 0.34))
                path.addQuadCurve(to: pt(0.49, 0.60), control: pt(0.52, 0.47))
                // Hand-drawn exclamation dot
                path.move(to: pt(0.48, 0.72))
                path.addQuadCurve(to: pt(0.52, 0.73), control: pt(0.50, 0.70))
            } else {
                // Looser offset warning triangle echo
                path.move(to: pt(0.52, 0.13))
                path.addQuadCurve(to: pt(0.87, 0.83), control: pt(0.72, 0.49))
                path.move(to: pt(0.88, 0.85))
                path.addQuadCurve(to: pt(0.13, 0.83), control: pt(0.50, 0.81))
                path.move(to: pt(0.15, 0.85))
                path.addQuadCurve(to: pt(0.48, 0.14), control: pt(0.32, 0.50))
                // Light exclamation echo
                path.move(to: pt(0.51, 0.36))
                path.addQuadCurve(to: pt(0.50, 0.59), control: pt(0.48, 0.48))
            }

        case .underline:
            if pass == .primary {
                // Hand-drawn magnifying lens (asymmetric felt-tip loop with subtle overdraw)
                path.move(to: pt(0.58, 0.24))
                path.addCurve(
                    to: pt(0.25, 0.36),
                    control1: pt(0.48, 0.10),
                    control2: pt(0.25, 0.18)
                )
                path.addCurve(
                    to: pt(0.56, 0.52),
                    control1: pt(0.25, 0.53),
                    control2: pt(0.45, 0.58)
                )
                path.addCurve(
                    to: pt(0.54, 0.20),
                    control1: pt(0.67, 0.46),
                    control2: pt(0.66, 0.27)
                )
                // Magnifier handle
                path.move(to: pt(0.58, 0.49))
                path.addQuadCurve(to: pt(0.77, 0.65), control: pt(0.69, 0.56))
                // Wavy underline accent
                path.move(to: pt(0.12, 0.81))
                path.addCurve(
                    to: pt(0.52, 0.79),
                    control1: pt(0.25, 0.74),
                    control2: pt(0.38, 0.88)
                )
                path.addCurve(
                    to: pt(0.90, 0.78),
                    control1: pt(0.66, 0.71),
                    control2: pt(0.78, 0.86)
                )
            } else {
                // Second wavy underline echo + subtle lens echo
                path.move(to: pt(0.28, 0.31))
                path.addCurve(
                    to: pt(0.59, 0.46),
                    control1: pt(0.32, 0.15),
                    control2: pt(0.65, 0.22)
                )
                path.move(to: pt(0.16, 0.90))
                path.addCurve(
                    to: pt(0.86, 0.87),
                    control1: pt(0.40, 0.96),
                    control2: pt(0.64, 0.80)
                )
            }

        case .questionCallout:
            if pass == .primary {
                // Organic curved question hook
                path.move(to: pt(0.27, 0.34))
                path.addCurve(
                    to: pt(0.72, 0.31),
                    control1: pt(0.28, 0.12),
                    control2: pt(0.71, 0.10)
                )
                path.addCurve(
                    to: pt(0.49, 0.62),
                    control1: pt(0.73, 0.48),
                    control2: pt(0.49, 0.48)
                )
                // Hand-drawn dot
                path.move(to: pt(0.48, 0.79))
                path.addQuadCurve(to: pt(0.53, 0.80), control: pt(0.50, 0.77))
                // Subtle speech callout arc on bottom-left
                path.move(to: pt(0.14, 0.66))
                path.addQuadCurve(to: pt(0.27, 0.84), control: pt(0.15, 0.79))
            } else {
                // Looser offset question echo
                path.move(to: pt(0.30, 0.32))
                path.addCurve(
                    to: pt(0.69, 0.33),
                    control1: pt(0.33, 0.16),
                    control2: pt(0.68, 0.15)
                )
                path.addCurve(
                    to: pt(0.51, 0.60),
                    control1: pt(0.69, 0.47),
                    control2: pt(0.52, 0.49)
                )
                path.move(to: pt(0.76, 0.66))
                path.addQuadCurve(to: pt(0.87, 0.48), control: pt(0.86, 0.60))
            }

        case .answerCard:
            if pass == .primary {
                // Hand-drawn 4-point insight spark with slight organic asymmetry
                path.move(to: pt(0.50, 0.08))
                path.addQuadCurve(to: pt(0.91, 0.49), control: pt(0.55, 0.43))
                path.addQuadCurve(to: pt(0.49, 0.92), control: pt(0.56, 0.56))
                path.addQuadCurve(to: pt(0.09, 0.50), control: pt(0.44, 0.56))
                path.addQuadCurve(to: pt(0.52, 0.10), control: pt(0.45, 0.43))
                // Two subtle diagonal lightbulb/spark ray ticks
                path.move(to: pt(0.75, 0.16))
                path.addQuadCurve(to: pt(0.84, 0.24), control: pt(0.80, 0.19))
                path.move(to: pt(0.17, 0.76))
                path.addQuadCurve(to: pt(0.25, 0.84), control: pt(0.20, 0.81))
            } else {
                // Looser offset 4-point spark echo
                path.move(to: pt(0.48, 0.13))
                path.addQuadCurve(to: pt(0.86, 0.48), control: pt(0.54, 0.45))
                path.addQuadCurve(to: pt(0.52, 0.87), control: pt(0.54, 0.55))
                path.addQuadCurve(to: pt(0.14, 0.52), control: pt(0.46, 0.55))
                path.addQuadCurve(to: pt(0.49, 0.15), control: pt(0.46, 0.45))
            }

        case .none:
            if pass == .primary {
                path.move(to: pt(0.63, 0.50))
                path.addCurve(
                    to: pt(0.37, 0.50),
                    control1: pt(0.63, 0.35),
                    control2: pt(0.37, 0.35)
                )
                path.addCurve(
                    to: pt(0.62, 0.46),
                    control1: pt(0.37, 0.65),
                    control2: pt(0.64, 0.63)
                )
            } else {
                path.move(to: pt(0.58, 0.48))
                path.addCurve(
                    to: pt(0.41, 0.52),
                    control1: pt(0.56, 0.38),
                    control2: pt(0.42, 0.40)
                )
            }
        }

        return path
    }
}

/// Animated double-pass hand-drawn wavy underline rendered beneath the
/// `"Pause & ask: …"` prompt line on caution / contradiction / verify cards.
private struct AdvocateHandDrawnUnderline: View {
    let color: Color
    let emphasize: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var primaryProgress: CGFloat = 0
    @State private var secondaryProgress: CGFloat = 0

    var body: some View {
        ZStack {
            WavyUnderlineShape(pass: .secondary)
                .trim(from: 0, to: secondaryProgress)
                .stroke(
                    color.opacity(emphasize ? 0.48 : 0.36),
                    style: StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
                )

            WavyUnderlineShape(pass: .primary)
                .trim(from: 0, to: primaryProgress)
                .stroke(
                    color.opacity(emphasize ? 0.92 : 0.78),
                    style: StrokeStyle(lineWidth: emphasize ? 1.9 : 1.6, lineCap: .round, lineJoin: .round)
                )
        }
        .frame(height: 8)
        .onAppear {
            if reduceMotion {
                primaryProgress = 1
                secondaryProgress = 1
                return
            }
            primaryProgress = 0
            secondaryProgress = 0
            withAnimation(.easeOut(duration: 0.48).delay(0.14)) {
                primaryProgress = 1
            }
            withAnimation(.easeOut(duration: 0.50).delay(0.22)) {
                secondaryProgress = 1
            }
        }
        .accessibilityHidden(true)
    }
}

private struct WavyUnderlineShape: Shape {
    let pass: AdvocateStrokePass

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        guard w > 4, h > 0 else { return Path() }

        func pt(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + nx * w, y: rect.minY + ny * h)
        }

        var path = Path()
        if pass == .primary {
            path.move(to: pt(0.01, 0.56))
            path.addCurve(
                to: pt(0.35, 0.44),
                control1: pt(0.12, 0.24),
                control2: pt(0.23, 0.78)
            )
            path.addCurve(
                to: pt(0.70, 0.48),
                control1: pt(0.47, 0.16),
                control2: pt(0.58, 0.76)
            )
            path.addQuadCurve(
                to: pt(0.99, 0.34),
                control: pt(0.84, 0.26)
            )
        } else {
            path.move(to: pt(0.05, 0.74))
            path.addCurve(
                to: pt(0.52, 0.64),
                control1: pt(0.22, 0.92),
                control2: pt(0.36, 0.42)
            )
            path.addCurve(
                to: pt(0.95, 0.56),
                control1: pt(0.68, 0.86),
                control2: pt(0.82, 0.44)
            )
        }
        return path
    }
}

// MARK: - HUD & Card Layout

private struct AdvocateTopChromeHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

private struct AdvocateCardsContentHeightKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

struct AdvocateOverlayView: View {
    @ObservedObject var model: AdvocateOverlayModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    @State private var topChromeHeight: CGFloat = 96
    @State private var cardsContentHeight: CGFloat = 0
    @State private var dismissedCurrentStreamingCue: Bool = false
    @State private var dismissedCurrentStreamingCoach: Bool = false

    static let stackWidth: CGFloat = 388
    static let outerPadding: CGFloat = 10

    private var visibleCallouts: [AdvocateCallout] {
        Array(model.callouts.prefix(AdvocateSessionState.maxActiveCallouts))
    }

    private var hasStreamingCue: Bool {
        !dismissedCurrentStreamingCue && model.streamingAnswerCue?.hasRenderableContent == true
    }

    private var hasStreamingCoach: Bool {
        !dismissedCurrentStreamingCoach && model.streamingCoachCallout?.hasRenderableContent == true
    }

    private var hasAnyCards: Bool {
        hasStreamingCue || hasStreamingCoach || !visibleCallouts.isEmpty
    }

    private var cardTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .opacity
            )
    }

    private var maxScrollCardsHeight: CGFloat {
        let chrome = max(72, topChromeHeight) + Self.outerPadding * 2 + 8
        return max(160, floor(model.maxPanelHeight - chrome))
    }

    private var shouldScrollCards: Bool {
        hasAnyCards && cardsContentHeight > maxScrollCardsHeight + 2
    }

    private var trimmedBriefTitle: String {
        model.briefTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedStatusMessage: String? {
        guard let raw = model.statusMessage?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            VStack(alignment: .trailing, spacing: 8) {
                statusPill

                if let statusLine = trimmedStatusMessage {
                    latestHeardLine(statusLine)
                        .transition(.opacity)
                }
            }
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(key: AdvocateTopChromeHeightKey.self, value: proxy.size.height)
                }
            )

            if hasAnyCards {
                if shouldScrollCards {
                    ZStack(alignment: .bottom) {
                        ScrollView(.vertical, showsIndicators: true) {
                            cardsStack
                                .padding(.trailing, 2)
                                .padding(.bottom, 26)
                        }
                        .frame(height: maxScrollCardsHeight)

                        LinearGradient(
                            colors: [
                                Color.clear,
                                AdvocatePalette.glassFill.opacity(0.86),
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        .frame(height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .allowsHitTesting(false)

                        Text("↓ More cards")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundColor(DS.Colors.textSecondary)
                            .padding(.horizontal, 9)
                            .padding(.vertical, 3.5)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(AdvocatePalette.glassFill.opacity(0.94))
                                    .overlay(
                                        Capsule(style: .continuous)
                                            .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
                                    )
                            )
                            .shadow(color: Color.black.opacity(0.32), radius: 5, x: 0, y: 2)
                            .padding(.bottom, 4)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                } else {
                    cardsStack
                }
            }
        }
        .frame(width: Self.stackWidth, alignment: .trailing)
        .padding(Self.outerPadding)
        .environment(\.colorScheme, .dark)
        .onPreferenceChange(AdvocateTopChromeHeightKey.self) { measured in
            guard abs(measured - topChromeHeight) > 0.5 else { return }
            topChromeHeight = measured
            model.onLayoutMetricsChanged?()
        }
        .onPreferenceChange(AdvocateCardsContentHeightKey.self) { measured in
            guard abs(measured - cardsContentHeight) > 0.5 else { return }
            cardsContentHeight = measured
            model.onLayoutMetricsChanged?()
        }
        .onChange(of: hasAnyCards) { _, hasCards in
            if !hasCards {
                cardsContentHeight = 0
            }
            model.onLayoutMetricsChanged?()
        }
        .onChange(of: model.isEvaluating) { _, evaluating in
            if !evaluating {
                dismissedCurrentStreamingCue = false
                dismissedCurrentStreamingCoach = false
            }
        }
    }

    private var cardsStack: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !dismissedCurrentStreamingCue,
               let streaming = model.streamingAnswerCue,
               streaming.hasRenderableContent {
                AdvocateStreamingAnswerCardView(
                    cue: streaming,
                    highContrast: contrast == .increased,
                    onDismiss: {
                        if model.isEvaluating {
                            dismissedCurrentStreamingCue = true
                        }
                        model.streamingAnswerCue = nil
                        model.onDismissStreamingAnswerCue?()
                    }
                )
                .transition(cardTransition)
            }

            if !dismissedCurrentStreamingCoach,
               let streamingCoach = model.streamingCoachCallout,
               streamingCoach.hasRenderableContent {
                StreamingCoachCardView(
                    callout: streamingCoach,
                    highContrast: contrast == .increased,
                    onDismiss: {
                        if model.isEvaluating {
                            dismissedCurrentStreamingCoach = true
                        }
                        model.streamingCoachCallout = nil
                        model.onDismissStreamingCoachCallout?()
                    }
                )
                .transition(cardTransition)
            }

            if !visibleCallouts.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(visibleCallouts) { callout in
                        AdvocateCalloutCardView(
                            callout: callout,
                            highContrast: contrast == .increased,
                            onDismiss: {
                                model.onDismissCallout?(callout.id)
                            }
                        )
                        .transition(cardTransition)
                    }
                }
                .animation(
                    reduceMotion ? nil : .spring(response: 0.34, dampingFraction: 0.84),
                    value: visibleCallouts.map(\.id)
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            GeometryReader { proxy in
                Color.clear.preference(key: AdvocateCardsContentHeightKey.self, value: proxy.size.height)
            }
        )
    }

    // MARK: Top Status Pill

    private var defaultModeTitle: String {
        switch model.mode {
        case .answerCue:
            return "Answer Cue · Silent"
        case .hybrid:
            return "Advocate + Cue · Silent"
        case .coach:
            return "Advocate · Silent"
        }
    }

    private var statusPill: some View {
        let clampedAudio = min(1.0, max(0.0, model.audioLevel))
        let indicatorColor: Color = {
            if let streaming = model.streamingAnswerCue {
                return AdvocatePalette.moveAccent(for: streaming.move)
            }
            if let streamingCoach = model.streamingCoachCallout, streamingCoach.hasRenderableContent {
                return AdvocatePalette.accent(for: streamingCoach.action)
            }
            if model.isEvaluating {
                return model.mode == .answerCue
                    ? AdvocatePalette.violet
                    : AdvocatePalette.sky
            }
            if model.isListening {
                return AdvocatePalette.emerald
            }
            return DS.Colors.textTertiary
        }()

        let titleText = trimmedBriefTitle.isEmpty ? defaultModeTitle : trimmedBriefTitle
        let showSilentBadge = !trimmedBriefTitle.isEmpty && !trimmedBriefTitle.localizedCaseInsensitiveContains("silent")

        let stateText: String = {
            var parts: [String] = [
                model.isEvaluating
                    ? (model.mode == .answerCue || model.streamingAnswerCue != nil
                        ? "Answering…"
                        : (model.streamingCoachCallout != nil ? "Coaching…" : "Evaluating…"))
                    : (model.isListening ? "Listening" : "Paused")
            ]
            if model.claimsTrackedCount > 0 {
                let noun = model.claimsTrackedCount == 1 ? "claim" : "claims"
                parts.append("\(model.claimsTrackedCount) \(noun)")
            }
            if model.callsUsed > 0 {
                let callNoun = model.callsUsed == 1 ? "call" : "calls"
                parts.append("\(model.callsUsed) \(callNoun) · 0 img")
            }
            return parts.joined(separator: " · ")
        }()

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                // Pulsing audio-reactive mic dot
                ZStack {
                    if model.isListening || model.isEvaluating {
                        Circle()
                            .fill(indicatorColor.opacity(0.24))
                            .frame(width: 14, height: 14)
                            .scaleEffect(reduceMotion ? 1.0 : (1.0 + clampedAudio * 0.7))
                            .animation(
                                reduceMotion ? nil : .easeOut(duration: 0.12),
                                value: clampedAudio
                            )
                    }

                    Circle()
                        .fill(indicatorColor)
                        .frame(width: 7.5, height: 7.5)
                        .shadow(color: indicatorColor.opacity(0.65), radius: 3, x: 0, y: 0)
                }
                .frame(width: 18, height: 18)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 1.5) {
                    HStack(spacing: 5) {
                        Text(titleText)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(DS.Colors.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if showSilentBadge {
                            Text("SILENT")
                                .font(.system(size: 8.5, weight: .bold))
                                .tracking(0.5)
                                .foregroundColor(AdvocatePalette.emerald)
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    Capsule(style: .continuous)
                                        .fill(AdvocatePalette.emerald.opacity(0.14))
                                )
                        }
                    }

                    HStack(spacing: 5) {
                        if model.isEvaluating {
                            ProgressView()
                                .controlSize(.mini)
                                .scaleEffect(0.65)
                                .frame(width: 10, height: 10)
                        }
                        Text(stateText)
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundColor(
                                model.isEvaluating ? indicatorColor : DS.Colors.textSecondary
                            )
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if !visibleCallouts.isEmpty, let onClearAll = model.onClearAll {
                    Button(action: onClearAll) {
                        Text("Clear")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundColor(DS.Colors.textSecondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 4)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(Color.white.opacity(0.08))
                            )
                            .contentShape(Capsule(style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .help("Clear all cards")
                    .accessibilityLabel("Clear all cards")
                }

                Button {
                    model.onStopRequested?()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 9, weight: .bold))
                        Text("Stop")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundColor(Color.white.opacity(0.92))
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(AdvocatePalette.coral.opacity(0.20))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(AdvocatePalette.coral.opacity(0.45), lineWidth: 0.9)
                            )
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help("Stop Conversational Advocate")
                .accessibilityLabel("Stop Conversational Advocate")
            }

            // Compact 1-click inline mode switcher strip (Coach | Answer | Both)
            modeSwitcherStrip

            // Compact live diarization status pill
            speakerIdStrip
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(AdvocatePalette.glassFill.opacity(0.92))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            contrast == .increased
                                ? DS.Colors.borderStrong
                                : indicatorColor.opacity(0.32),
                            lineWidth: contrast == .increased ? 1.6 : 1.0
                        )
                )
        )
        .shadow(color: Color.black.opacity(0.36), radius: 12, x: 0, y: 4)
    }

    private var modeSwitcherStrip: some View {
        HStack(spacing: 4) {
            ForEach(AdvocateMode.allCases, id: \.self) { option in
                let isSelected = model.mode == option
                let accent = AdvocatePalette.modeAccent(for: option)
                Button {
                    model.onSelectMode?(option)
                } label: {
                    Text(option.shortLabel)
                        .font(.system(size: 10, weight: isSelected ? .bold : .medium))
                        .foregroundColor(isSelected ? .white : DS.Colors.textSecondary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 3.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isSelected ? accent.opacity(0.24) : Color.clear)
                                .overlay(
                                    Capsule(style: .continuous)
                                        .stroke(
                                            isSelected ? accent.opacity(0.55) : Color.clear,
                                            lineWidth: 0.8
                                        )
                                )
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .help(option.subtitle)
                .accessibilityLabel("Switch to \(option.displayName) mode")
                .accessibilityAddTraits(isSelected ? [.isSelected] : [])
            }
        }
        .padding(2.5)
        .background(
            Capsule(style: .continuous)
                .fill(Color.white.opacity(0.05))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.7)
                )
        )
    }

    private var speakerIdStrip: some View {
        let isSoloTest = model.speakerMode == .alwaysCounterparty
        let nextMode: SpeakerAttributionMode = isSoloTest ? .autoFirstIsUser : .alwaysCounterparty
        let allyCount = model.enrolledAllyCount
        let (pillText, pillAccent, iconName): (String, Color, String) = {
            if isSoloTest {
                return ("Solo Test (All = Them)", AdvocatePalette.amber, "person.2.fill")
            }
            if model.isSystemAudioActive {
                if allyCount > 1 {
                    return ("Mic + Call · \(allyCount) Voices", AdvocatePalette.emerald, "headphones")
                }
                if model.hasNeuralVoiceprint {
                    return ("Mic + Call · Neural ID", AdvocatePalette.emerald, "headphones")
                }
                return ("Mic + Call · Diarized", AdvocatePalette.emerald, "headphones")
            }
            if model.hasNeuralVoiceprint {
                if allyCount > 1 {
                    return ("Neural ID · \(allyCount) Voices", AdvocatePalette.emerald, "person.2.wave.2.fill")
                }
                return ("Neural Voice ID", AdvocatePalette.emerald, "person.wave.2.fill")
            }
            if model.hasSavedVoiceprint {
                if allyCount > 1 {
                    return ("Voice ID · \(allyCount) Voices", AdvocatePalette.emerald, "person.2.wave.2.fill")
                }
                return ("Voice ID · Trained", AdvocatePalette.emerald, "person.wave.2.fill")
            }
            return ("Mic Only · Train Voice", AdvocatePalette.amber, "person.wave.2.fill")
        }()
        let tooltipText: String = {
            if !model.enrolledAllyNames.isEmpty {
                let names = model.enrolledAllyNames.joined(separator: ", ")
                return "Our Side: \(names) · Click to toggle Solo Test (All = Them)"
            }
            return "Click to toggle between automatic speaker separation and Solo Test (All = Them)"
        }()

        return HStack(spacing: 6) {
            Button {
                model.onSelectSpeakerMode?(nextMode)
            } label: {
                HStack(spacing: 4.5) {
                    Image(systemName: iconName)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(pillAccent)

                    Text(pillText)
                        .font(.system(size: 9.5, weight: .semibold))
                        .foregroundColor(Color.white.opacity(0.88))
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(pillAccent.opacity(0.14))
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(pillAccent.opacity(0.36), lineWidth: 0.75)
                        )
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help(tooltipText)
            .accessibilityLabel("Speaker diarization: \(pillText). Click to toggle Solo Test mode.")

            Spacer(minLength: 4)
        }
    }

    // MARK: Subtle Latest-Heard Line

    private func latestHeardLine(_ message: String) -> some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "waveform")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(DS.Colors.textTertiary)
                .padding(.top, 2)
                .accessibilityHidden(true)

            Text(message)
                .font(.system(size: 10.5, weight: .regular))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(2)
                .truncationMode(.tail)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(AdvocatePalette.glassFill.opacity(0.84))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
                )
        )
        .shadow(color: Color.black.opacity(0.22), radius: 6, x: 0, y: 2)
    }
}

// MARK: - Live Streaming Answer Cue Card

private struct AdvocateStreamingAnswerCardView: View {
    let cue: StreamingAnswerCue
    let highContrast: Bool
    var onDismiss: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseLiveDot: Bool = false

    private var accentColor: Color {
        AdvocatePalette.moveAccent(for: cue.move)
    }

    private var liveBadgeText: String {
        cue.move == .answer ? "LIVE CUE" : cue.move.badgeLabel
    }

    private var trimmedTitle: String? {
        let raw = cue.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private var cleanBullets: [String] {
        cue.bullets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var formattedSayLine: String? {
        guard let raw = cue.sayLine else { return nil }
        let formatted = AdvocatePalette.formattedSayLine(raw)
        return formatted.isEmpty ? nil : formatted
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AdvocateHandDrawnGlyph(
                mark: .answerCard,
                action: .answer,
                cueMove: cue.move
            )
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 6, height: 6)
                            .scaleEffect(reduceMotion ? 1.0 : (pulseLiveDot ? 1.3 : 0.85))
                            .opacity(reduceMotion ? 1.0 : (pulseLiveDot ? 1.0 : 0.55))

                        Text(liveBadgeText)
                            .font(.system(size: 9.5, weight: .heavy))
                            .tracking(0.5)
                            .foregroundColor(accentColor)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(accentColor.opacity(0.18))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(accentColor.opacity(0.42), lineWidth: 0.8)
                            )
                    )

                    Spacer(minLength: 4)

                    if let onDismiss {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(DS.Colors.textSecondary)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.white.opacity(0.08)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .help("Dismiss live answer cue")
                        .accessibilityLabel("Dismiss live answer cue")
                    }
                }

                if let title = trimmedTitle {
                    Text(title)
                        .font(.system(size: 12.5, weight: .bold))
                        .foregroundColor(.white)
                        .fixedSize(horizontal: false, vertical: true)
                }

                if !cleanBullets.isEmpty {
                    VStack(alignment: .leading, spacing: 4.5) {
                        ForEach(Array(cleanBullets.enumerated()), id: \.offset) { _, bullet in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(accentColor)
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 5.5)

                                Text(bullet)
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundColor(.white)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }
                }

                if let sayLine = formattedSayLine {
                    Text(sayLine)
                        .font(.system(size: 11, weight: .regular))
                        .italic()
                        .foregroundColor(Color.white.opacity(0.84))
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(accentColor.opacity(0.12))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(accentColor.opacity(0.28), lineWidth: 0.7)
                                )
                        )
                        .padding(.top, 1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            accentColor.opacity(0.14),
                            AdvocatePalette.cardFill.opacity(0.95),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AdvocatePalette.cardFill.opacity(0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(
                            accentColor.opacity(highContrast ? 0.95 : 0.65),
                            lineWidth: highContrast ? 2.0 : 1.25
                        )
                )
        )
        .shadow(color: accentColor.opacity(0.26), radius: 13, x: 0, y: 4)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                pulseLiveDot = true
            }
        }
    }
}

// MARK: - Live Streaming Coach Callout Card

private struct StreamingCoachCardView: View {
    let callout: StreamingCoachCallout
    let highContrast: Bool
    var onDismiss: (() -> Void)? = nil

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var pulseLiveDot: Bool = false

    private var action: AdvocateAction { callout.action }

    private var accentColor: Color {
        AdvocatePalette.accent(for: action)
    }

    private var trimmedBadge: String {
        let raw = callout.verdictBadge.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? AdvocatePalette.fallbackBadge(for: action) : raw
    }

    private var trimmedClaimSummary: String? {
        let raw = callout.claimSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private var trimmedReasoning: String? {
        guard let raw = callout.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var trimmedAskPrompt: String? {
        guard let raw = callout.askPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var reasoningHeaderLabel: String {
        switch action {
        case .support:
            return "FOR YOU · WHY IT LOOKS OK"
        case .verify:
            return "FOR YOU · WHY TO CHECK"
        case .caution, .contradiction, .answer, .noop:
            return "FOR YOU · WHY IT'S A FLAG"
        }
    }

    private var showsHandDrawnUnderline: Bool {
        switch action {
        case .caution, .contradiction, .verify:
            return true
        case .answer, .support, .noop:
            return false
        }
    }

    private var borderStrokeWidth: CGFloat {
        if highContrast { return 2.0 }
        switch action {
        case .contradiction:
            return 1.55
        case .caution:
            return 1.35
        case .verify, .support, .answer, .noop:
            return 1.2
        }
    }

    private var borderColor: Color {
        switch action {
        case .contradiction:
            return AdvocatePalette.crimson.opacity(highContrast ? 0.95 : 0.78)
        case .caution:
            return AdvocatePalette.coral.opacity(highContrast ? 0.92 : 0.64)
        case .verify:
            return AdvocatePalette.amber.opacity(highContrast ? 0.88 : 0.56)
        case .support:
            return AdvocatePalette.emerald.opacity(highContrast ? 0.88 : 0.52)
        case .answer:
            return AdvocatePalette.violet.opacity(highContrast ? 0.92 : 0.60)
        case .noop:
            return DS.Colors.borderSubtle
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AdvocateHandDrawnGlyph(
                mark: callout.visualMark,
                action: action
            )
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(accentColor)
                            .frame(width: 6, height: 6)
                            .scaleEffect(reduceMotion ? 1.0 : (pulseLiveDot ? 1.3 : 0.85))
                            .opacity(reduceMotion ? 1.0 : (pulseLiveDot ? 1.0 : 0.55))

                        Text(action == .contradiction ? trimmedBadge.uppercased() : trimmedBadge)
                            .font(.system(size: 9.5, weight: .heavy))
                            .tracking(0.45)
                            .foregroundColor(accentColor)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2.5)
                    .background(
                        Capsule(style: .continuous)
                            .fill(accentColor.opacity(action == .contradiction ? 0.22 : 0.16))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(accentColor.opacity(0.42), lineWidth: 0.8)
                            )
                    )

                    Text("LIVE")
                        .font(.system(size: 8.5, weight: .bold))
                        .tracking(0.5)
                        .foregroundColor(accentColor.opacity(0.88))

                    Spacer(minLength: 4)

                    if let onDismiss {
                        Button(action: onDismiss) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundColor(DS.Colors.textSecondary)
                                .frame(width: 18, height: 18)
                                .background(Circle().fill(Color.white.opacity(0.08)))
                                .contentShape(Circle())
                        }
                        .buttonStyle(.plain)
                        .pointerCursor()
                        .help("Dismiss live coaching card")
                        .accessibilityLabel("Dismiss live coaching card")
                    }
                }

                if let claimSummary = trimmedClaimSummary {
                    Text(claimSummary)
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(DS.Colors.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                // Section 1 — FOR YOU (why this matters / red flag explanation)
                if let reasoning = trimmedReasoning {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(reasoningHeaderLabel)
                            .font(.system(size: 9, weight: .semibold))
                            .tracking(0.5)
                            .foregroundColor(accentColor)

                        Text(reasoning)
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundColor(Color.white.opacity(0.90))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.white.opacity(0.05))
                            .overlay(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .stroke(accentColor.opacity(0.24), lineWidth: 0.75)
                            )
                    )
                    .padding(.top, 2)
                }

                // Section 2 — SAY TO THEM (suggested question / pushback)
                if let askPrompt = trimmedAskPrompt {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("SAY TO THEM")
                            .font(.system(size: 9, weight: .bold))
                            .tracking(0.5)
                            .foregroundColor(accentColor.opacity(0.95))

                        Text(askPrompt)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white)
                            .fixedSize(horizontal: false, vertical: true)

                        if showsHandDrawnUnderline {
                            AdvocateHandDrawnUnderline(
                                color: AdvocatePalette.underlineAccent(for: action),
                                emphasize: action == .contradiction || action == .caution
                            )
                        }
                    }
                    .padding(.top, 3)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            accentColor.opacity(action == .contradiction ? 0.16 : 0.12),
                            AdvocatePalette.cardFill.opacity(0.95),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AdvocatePalette.cardFill.opacity(0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(borderColor, lineWidth: borderStrokeWidth)
                )
        )
        .shadow(color: accentColor.opacity(0.26), radius: 13, x: 0, y: 4)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true)) {
                pulseLiveDot = true
            }
        }
    }
}

// MARK: - Coaching Callout Card

private struct AdvocateCalloutCardView: View {
    let callout: AdvocateCallout
    let highContrast: Bool
    let onDismiss: () -> Void

    @State private var didCopy: Bool = false
    @State private var copyResetTask: Task<Void, Never>?

    private var evaluation: AdvocateEvaluation { callout.evaluation }
    private var action: AdvocateAction { evaluation.action }
    private var resolvedCueMove: AnswerCueMove { evaluation.cueMove ?? .answer }

    private var accentColor: Color {
        if action == .answer {
            return AdvocatePalette.moveAccent(for: resolvedCueMove)
        }
        return AdvocatePalette.accent(for: action)
    }

    private var trimmedBadge: String {
        let raw = evaluation.verdictBadge.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? AdvocatePalette.fallbackBadge(for: action, cueMove: evaluation.cueMove) : raw
    }

    private var needsSeparateContradictionTag: Bool {
        action == .contradiction && !trimmedBadge.localizedCaseInsensitiveContains("contradict")
    }

    private var trimmedClaimSummary: String? {
        let raw = evaluation.claimSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.isEmpty ? nil : raw
    }

    private var trimmedReasoning: String? {
        guard let raw = evaluation.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var reasoningHeaderLabel: String {
        switch action {
        case .support:
            return "FOR YOU · WHY IT LOOKS OK"
        case .verify:
            return "FOR YOU · WHY TO CHECK"
        case .caution, .contradiction, .answer, .noop:
            return "FOR YOU · WHY IT'S A FLAG"
        }
    }

    private var trimmedAnswerBullets: [String] {
        evaluation.answerBullets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var trimmedAskPrompt: String? {
        guard let raw = evaluation.askPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var copyableText: String? {
        if action == .answer, !trimmedAnswerBullets.isEmpty {
            var lines = trimmedAnswerBullets.map { "• \($0)" }
            if let askPrompt = trimmedAskPrompt {
                lines.append(AdvocatePalette.formattedSayLine(askPrompt))
            }
            return lines.joined(separator: "\n")
        }
        if let askPrompt = trimmedAskPrompt {
            return askPrompt
        }
        return nil
    }

    private var showsHandDrawnUnderline: Bool {
        switch action {
        case .caution, .contradiction, .verify:
            return true
        case .answer, .support, .noop:
            return false
        }
    }

    private var borderStrokeWidth: CGFloat {
        if highContrast { return 2.0 }
        switch action {
        case .contradiction:
            return 1.55
        case .caution:
            return 1.35
        case .answer:
            return resolvedCueMove == .staySilent ? 1.4 : 1.25
        case .verify, .support, .noop:
            return 1.0
        }
    }

    private var borderColor: Color {
        switch action {
        case .contradiction:
            return AdvocatePalette.crimson.opacity(highContrast ? 0.95 : 0.72)
        case .caution:
            return AdvocatePalette.coral.opacity(highContrast ? 0.90 : 0.56)
        case .answer:
            return accentColor.opacity(highContrast ? 0.92 : (resolvedCueMove == .staySilent ? 0.68 : 0.56))
        case .verify:
            return AdvocatePalette.amber.opacity(highContrast ? 0.85 : 0.44)
        case .support:
            return AdvocatePalette.emerald.opacity(highContrast ? 0.85 : 0.42)
        case .noop:
            return DS.Colors.borderSubtle
        }
    }

    private var cardGlowColor: Color {
        switch action {
        case .contradiction:
            return AdvocatePalette.crimson.opacity(0.28)
        case .caution:
            return AdvocatePalette.coral.opacity(0.20)
        case .answer:
            return accentColor.opacity(resolvedCueMove == .staySilent ? 0.26 : 0.22)
        case .verify, .support, .noop:
            return Color.black.opacity(0.36)
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            AdvocateHandDrawnGlyph(
                mark: evaluation.visualMark,
                action: action,
                cueMove: evaluation.cueMove
            )
            .padding(.top, 1)

            VStack(alignment: .leading, spacing: 5) {
                headerRow

                if action == .answer, !trimmedAnswerBullets.isEmpty {
                    if let claimSummary = trimmedClaimSummary {
                        Text(claimSummary)
                            .font(.system(size: 12.5, weight: .bold))
                            .foregroundColor(.white)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    VStack(alignment: .leading, spacing: 4.5) {
                        ForEach(Array(trimmedAnswerBullets.enumerated()), id: \.offset) { _, bullet in
                            HStack(alignment: .top, spacing: 6) {
                                Circle()
                                    .fill(accentColor)
                                    .frame(width: 5, height: 5)
                                    .padding(.top, 5.5)

                                Text(bullet)
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.white)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                    .padding(.top, 1)

                    if let askPrompt = trimmedAskPrompt {
                        Text(AdvocatePalette.formattedSayLine(askPrompt))
                            .font(.system(size: 11, weight: .regular))
                            .italic()
                            .foregroundColor(Color.white.opacity(0.84))
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(accentColor.opacity(0.11))
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(accentColor.opacity(0.26), lineWidth: 0.7)
                                    )
                            )
                            .padding(.top, 2)
                    }
                } else {
                    if let claimSummary = trimmedClaimSummary {
                        Text(claimSummary)
                            .font(.system(size: 11, weight: .regular))
                            .foregroundColor(DS.Colors.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }

                    // Section 1 — FOR YOU (why this matters / red flag explanation)
                    if let reasoning = trimmedReasoning {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(reasoningHeaderLabel)
                                .font(.system(size: 9, weight: .semibold))
                                .tracking(0.5)
                                .foregroundColor(accentColor)

                            Text(reasoning)
                                .font(.system(size: 11.5, weight: .regular))
                                .foregroundColor(Color.white.opacity(0.90))
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.white.opacity(0.05))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                                        .stroke(accentColor.opacity(0.24), lineWidth: 0.75)
                                )
                        )
                        .padding(.top, 2)
                    }

                    // Section 2 — SAY TO THEM (suggested question / pushback)
                    if let askPrompt = trimmedAskPrompt {
                        VStack(alignment: .leading, spacing: 3) {
                            Text("SAY TO THEM")
                                .font(.system(size: 9, weight: .bold))
                                .tracking(0.5)
                                .foregroundColor(accentColor.opacity(0.95))

                            Text(askPrompt)
                                .font(.system(size: 12.5, weight: .bold))
                                .foregroundColor(.white)
                                .fixedSize(horizontal: false, vertical: true)
                                .textSelection(.enabled)

                            if showsHandDrawnUnderline {
                                AdvocateHandDrawnUnderline(
                                    color: AdvocatePalette.underlineAccent(for: action),
                                    emphasize: action == .contradiction || action == .caution
                                )
                            }
                        }
                        .padding(.top, 3)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(
                    LinearGradient(
                        colors: [
                            accentColor.opacity(action == .contradiction ? 0.14 : (action == .answer ? 0.11 : 0.08)),
                            AdvocatePalette.cardFill.opacity(0.95),
                        ],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    )
                )
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(AdvocatePalette.cardFill.opacity(0.94))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(borderColor, lineWidth: borderStrokeWidth)
                )
        )
        .shadow(
            color: cardGlowColor,
            radius: (action == .caution || action == .contradiction || action == .answer) ? 13 : 10,
            x: 0,
            y: 4
        )
        .onDisappear {
            copyResetTask?.cancel()
            copyResetTask = nil
        }
    }

    private var headerRow: some View {
        HStack(spacing: 6) {
            if needsSeparateContradictionTag {
                Text("CONTRADICTION")
                    .font(.system(size: 9, weight: .heavy))
                    .tracking(0.5)
                    .foregroundColor(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(AdvocatePalette.crimson.opacity(0.88))
                    )
            }

            Text(action == .contradiction ? trimmedBadge.uppercased() : trimmedBadge)
                .font(.system(size: 10, weight: .bold))
                .tracking(action == .contradiction ? 0.4 : 0.2)
                .foregroundColor(accentColor)
                .lineLimit(1)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(accentColor.opacity(action == .contradiction ? 0.20 : 0.14))
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(accentColor.opacity(0.32), lineWidth: 0.75)
                        )
                )

            if callout.pinned {
                Image(systemName: "pin.fill")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(accentColor.opacity(0.85))
                    .help("Pinned until dismissed")
                    .accessibilityLabel("Pinned")
            }

            Spacer(minLength: 4)

            if let textToCopy = copyableText {
                Button {
                    copyToPasteboard(textToCopy)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: didCopy ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 8.5, weight: .bold))
                        if didCopy {
                            Text("Copied")
                                .font(.system(size: 9, weight: .semibold))
                        }
                    }
                    .foregroundColor(didCopy ? AdvocatePalette.emerald : DS.Colors.textSecondary)
                    .padding(.horizontal, didCopy ? 6 : 0)
                    .frame(minWidth: 20, minHeight: 20)
                    .background(
                        Capsule(style: .continuous)
                            .fill(didCopy ? AdvocatePalette.emerald.opacity(0.16) : Color.white.opacity(0.08))
                    )
                    .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .pointerCursor()
                .help(action == .answer ? "Copy answer cue" : "Copy prompt")
                .accessibilityLabel(didCopy ? "Copied" : (action == .answer ? "Copy answer cue" : "Copy say-to-them prompt"))
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundColor(DS.Colors.textSecondary)
                    .frame(width: 20, height: 20)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .pointerCursor()
            .help("Dismiss coaching card")
            .accessibilityLabel("Dismiss coaching card")
        }
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        copyResetTask?.cancel()
        didCopy = true
        copyResetTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            didCopy = false
        }
    }
}

// MARK: - Floating Non-Activating NSPanel

final class AdvocateOverlayPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        level = .statusBar
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        backgroundColor = .clear
        isOpaque = false
        hasShadow = false
        // Never appear in Zoom / Meet / screen recordings.
        sharingType = .none
        isMovableByWindowBackground = true
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

// MARK: - Window Controller

@MainActor
final class AdvocateOverlayWindowController {
    private static let topRightMargin: CGFloat = 20

    private var panel: AdvocateOverlayPanel?
    private var hostingView: NSHostingView<AdvocateOverlayView>?
    private var modelChangeCancellable: AnyCancellable?
    private var calloutsCancellable: AnyCancellable?
    private var screenObserver: NSObjectProtocol?
    private var hudRegistryObserver: NSObjectProtocol?
    private weak var observedModel: AdvocateOverlayModel?
    private var announcedCalloutIDs: Set<UUID> = []
    private var lastAppliedTopOffset: CGFloat = 0
    private var resizeScheduled = false

    var isVisible: Bool {
        panel?.isVisible == true
    }

    deinit {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = hudRegistryObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if panel != nil {
            Task { @MainActor in
                TopRightHUDRegistry.setReservedHeight(0, for: TopRightHUDRegistry.advocateID)
            }
        }
    }

    func show(model: AdvocateOverlayModel) {
        let rootView = AdvocateOverlayView(model: model)

        if let panel, let hostingView {
            hostingView.rootView = rootView
            observeModelIfNeeded(model)
            installScreenChangeObserverIfNeeded()
            installHUDRegistryObserverIfNeeded()
            resizePanelPreservingTopEdge(forceReposition: true)
            panel.orderFrontRegardless()
            TopRightHUDRegistry.setReservedHeight(panel.frame.height, for: TopRightHUDRegistry.advocateID)
            scheduleResizePass()
            return
        }

        let screen = screenContainingCursor()
        let visibleFrame = AgentCardMargins.visibleFrame(for: screen)
        let topOffset = TopRightHUDRegistry.totalReservedTopInset(excluding: TopRightHUDRegistry.advocateID)
        updateMaxPanelHeight(for: model, visibleFrame: visibleFrame, topOffset: topOffset)

        let hosting = NSHostingView(rootView: rootView)
        hosting.layoutSubtreeIfNeeded()

        let size = fittedSize(for: hosting, in: visibleFrame, topOffset: topOffset)
        let origin = topRightOrigin(for: size, in: visibleFrame, topOffset: topOffset)
        let frame = CGRect(origin: origin, size: size)

        let newPanel = AdvocateOverlayPanel(contentRect: frame)
        hosting.frame = CGRect(origin: .zero, size: size)
        newPanel.contentView = hosting
        newPanel.setFrame(frame, display: true)

        self.hostingView = hosting
        self.panel = newPanel
        self.lastAppliedTopOffset = topOffset
        observeModelIfNeeded(model)
        installScreenChangeObserverIfNeeded()
        installHUDRegistryObserverIfNeeded()
        newPanel.orderFrontRegardless()
        TopRightHUDRegistry.setReservedHeight(frame.height, for: TopRightHUDRegistry.advocateID)
        scheduleResizePass()
    }

    func hide() {
        observedModel?.onLayoutMetricsChanged = nil
        modelChangeCancellable?.cancel()
        modelChangeCancellable = nil
        calloutsCancellable?.cancel()
        calloutsCancellable = nil
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        if let observer = hudRegistryObserver {
            NotificationCenter.default.removeObserver(observer)
            hudRegistryObserver = nil
        }
        observedModel = nil
        announcedCalloutIDs.removeAll()
        lastAppliedTopOffset = 0
        resizeScheduled = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        hostingView = nil
        TopRightHUDRegistry.setReservedHeight(0, for: TopRightHUDRegistry.advocateID)
    }

    // MARK: - Private Layout & Accessibility Helpers

    private func observeModelIfNeeded(_ model: AdvocateOverlayModel) {
        model.onLayoutMetricsChanged = { [weak self] in
            self?.scheduleResizePass()
        }
        guard observedModel !== model else { return }
        observedModel = model
        modelChangeCancellable?.cancel()
        modelChangeCancellable = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleResizePass()
            }
        calloutsCancellable?.cancel()
        calloutsCancellable = model.$callouts
            .receive(on: DispatchQueue.main)
            .sink { [weak self] callouts in
                self?.announceHighSeverityCalloutsIfNeeded(in: callouts)
            }
    }

    private func installScreenChangeObserverIfNeeded() {
        guard screenObserver == nil else { return }
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.resizePanelPreservingTopEdge(forceReposition: true)
            }
        }
    }

    private func installHUDRegistryObserverIfNeeded() {
        guard hudRegistryObserver == nil else { return }
        hudRegistryObserver = NotificationCenter.default.addObserver(
            forName: TopRightHUDRegistry.didChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            let changedID = note.userInfo?["id"] as? String
            guard changedID != TopRightHUDRegistry.advocateID else { return }
            Task { @MainActor [weak self] in
                self?.resizePanelPreservingTopEdge(forceReposition: true)
            }
        }
    }

    private func announceHighSeverityCalloutsIfNeeded(in callouts: [AdvocateCallout]) {
        let activeIDs = Set(callouts.map(\.id))
        announcedCalloutIDs.formIntersection(activeIDs)

        let newlyArrivedHighSeverity = callouts.filter { callout in
            guard !announcedCalloutIDs.contains(callout.id) else { return false }
            let eval = callout.evaluation
            guard eval.action != .answer, eval.action != .noop else { return false }
            return eval.severity == .high || eval.action == .contradiction
        }

        for callout in callouts {
            announcedCalloutIDs.insert(callout.id)
        }

        guard NSWorkspace.shared.isVoiceOverEnabled else { return }

        for callout in newlyArrivedHighSeverity {
            let eval = callout.evaluation
            let trimmedBadge = eval.verdictBadge.trimmingCharacters(in: .whitespacesAndNewlines)
            let badgeLabel = trimmedBadge.isEmpty
                ? AdvocatePalette.fallbackBadge(for: eval.action, cueMove: eval.cueMove)
                : trimmedBadge
            let detail = [
                eval.claimSummary.trimmingCharacters(in: .whitespacesAndNewlines),
                eval.reasoning?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
                eval.askPrompt?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "",
            ].first(where: { !$0.isEmpty }) ?? ""
            let summary = detail.isEmpty ? badgeLabel : "\(badgeLabel): \(detail)"

            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: summary,
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        }
    }

    private func updateMaxPanelHeight(
        for model: AdvocateOverlayModel,
        visibleFrame: CGRect,
        topOffset: CGFloat = 0
    ) {
        let maxAllowedHeight = visibleFrame.isEmpty
            ? CGFloat(720)
            : max(220, floor(visibleFrame.height - Self.topRightMargin * 2 - topOffset))
        if abs(model.maxPanelHeight - maxAllowedHeight) > 1.0 {
            model.maxPanelHeight = maxAllowedHeight
        }
    }

    private func scheduleResizePass() {
        guard !resizeScheduled else { return }
        resizeScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.resizeScheduled = false
            self.resizePanelPreservingTopEdge()
        }
    }

    private func resolvedActiveScreen(for panel: NSPanel) -> NSScreen? {
        if let currentScreen = panel.screen,
           NSScreen.screens.contains(where: { $0 === currentScreen }) {
            return currentScreen
        }
        return screenContainingCursor()
    }

    private func resizePanelPreservingTopEdge(forceReposition: Bool = false) {
        guard let panel, let hostingView else { return }
        let targetScreen = resolvedActiveScreen(for: panel)
        let visibleFrame = AgentCardMargins.visibleFrame(for: targetScreen)
        let newTopOffset = TopRightHUDRegistry.totalReservedTopInset(excluding: TopRightHUDRegistry.advocateID)
        let offsetDelta = newTopOffset - lastAppliedTopOffset

        if let observedModel {
            updateMaxPanelHeight(for: observedModel, visibleFrame: visibleFrame, topOffset: newTopOffset)
        }
        hostingView.layoutSubtreeIfNeeded()

        let desiredSize = fittedSize(for: hostingView, in: visibleFrame, topOffset: newTopOffset)

        let currentFrame = panel.frame
        let sizeChanged =
            abs(currentFrame.width - desiredSize.width) > 0.5
            || abs(currentFrame.height - desiredSize.height) > 0.5
        let offsetChanged = abs(offsetDelta) > 0.5
        guard sizeChanged || offsetChanged || forceReposition else { return }

        let targetOrigin: CGPoint
        if forceReposition && !visibleFrame.isEmpty && !currentFrame.intersects(visibleFrame) {
            targetOrigin = topRightOrigin(for: desiredSize, in: visibleFrame, topOffset: newTopOffset)
        } else {
            // Anchor the panel's top edge so cards expand/collapse smoothly downward
            // whether in the default top-right spot or after the user drags the stack.
            let anchoredOrigin = CGPoint(
                x: currentFrame.origin.x,
                y: currentFrame.maxY - offsetDelta - desiredSize.height
            )
            targetOrigin = AgentCardMargins.clampedOrigin(
                anchoredOrigin,
                size: desiredSize,
                in: visibleFrame,
                margin: Self.topRightMargin
            )
        }
        lastAppliedTopOffset = newTopOffset

        let targetFrame = CGRect(origin: targetOrigin, size: desiredSize)
        let frameChanged =
            abs(currentFrame.origin.x - targetFrame.origin.x) > 0.5
            || abs(currentFrame.origin.y - targetFrame.origin.y) > 0.5
            || sizeChanged

        if frameChanged {
            hostingView.frame = CGRect(origin: .zero, size: desiredSize)
            panel.setFrame(targetFrame, display: true)
        }
        TopRightHUDRegistry.setReservedHeight(panel.frame.height, for: TopRightHUDRegistry.advocateID)
    }

    private func fittedSize(
        for hosting: NSHostingView<AdvocateOverlayView>,
        in visibleFrame: CGRect,
        topOffset: CGFloat = 0
    ) -> CGSize {
        let fitting = hosting.fittingSize
        let width = max(AdvocateOverlayView.stackWidth + AdvocateOverlayView.outerPadding * 2, ceil(fitting.width))
        let maxAllowedHeight = visibleFrame.isEmpty
            ? CGFloat(720)
            : max(120, floor(visibleFrame.height - Self.topRightMargin * 2 - topOffset))
        let height = min(maxAllowedHeight, max(64, ceil(fitting.height)))
        return CGSize(width: width, height: height)
    }

    private func screenContainingCursor() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func topRightOrigin(
        for size: CGSize,
        in visibleFrame: CGRect,
        topOffset: CGFloat = 0
    ) -> CGPoint {
        guard !visibleFrame.isEmpty else { return .zero }
        let desired = CGPoint(
            x: visibleFrame.maxX - size.width - Self.topRightMargin,
            y: visibleFrame.maxY - size.height - Self.topRightMargin - topOffset
        )
        return AgentCardMargins.clampedOrigin(
            desired,
            size: size,
            in: visibleFrame,
            margin: Self.topRightMargin
        )
    }
}
