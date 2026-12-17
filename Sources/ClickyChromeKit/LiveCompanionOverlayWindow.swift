//
//  LiveCompanionOverlayWindow.swift
//  LocalClicky
//
//  Compact, non-activating floating dark-glass HUD for Continuous Live Companion
//  (hands-free voice + optional screen-watching mode). Positioned top-right of
//  the active display, invisible to screen shares (`sharingType = .none`), and
//  never steals keyboard focus (`canBecomeKey = false`).
//

import AppKit
import Combine
import SwiftUI

// MARK: - Observable State Model

@MainActor
public final class LiveCompanionOverlayModel: ObservableObject {
    @Published public var isListening: Bool = false
    @Published public var isSpeaking: Bool = false
    @Published public var isThinking: Bool = false
    @Published public var isFullDuplex: Bool = true
    @Published public var isAECActive: Bool = false
    @Published public var watchScreen: Bool = true
    @Published public var audioLevel: CGFloat = 0
    @Published public var callsUsed: Int = 0
    @Published public var lastHeardPreview: String? = nil
    @Published public var backendLabel: String = ""

    public var onToggleWatchScreen: (@MainActor () -> Void)?
    public var onStopRequested: (@MainActor () -> Void)?

    public init(
        isListening: Bool = false,
        isSpeaking: Bool = false,
        isThinking: Bool = false,
        watchScreen: Bool = true,
        audioLevel: CGFloat = 0,
        callsUsed: Int = 0,
        lastHeardPreview: String? = nil,
        backendLabel: String = "",
        onToggleWatchScreen: (@MainActor () -> Void)? = nil,
        onStopRequested: (@MainActor () -> Void)? = nil
    ) {
        self.isListening = isListening
        self.isSpeaking = isSpeaking
        self.isThinking = isThinking
        self.watchScreen = watchScreen
        self.audioLevel = audioLevel
        self.callsUsed = callsUsed
        self.lastHeardPreview = lastHeardPreview
        self.backendLabel = backendLabel
        self.onToggleWatchScreen = onToggleWatchScreen
        self.onStopRequested = onStopRequested
    }
}

// MARK: - Palette

private enum LiveCompanionPalette {
    static let emerald = Color(hex: "#34D399")
    static let sky = Color(hex: "#38BDF8")
    static let violet = Color(hex: "#A78BFA")
    static let coral = Color(hex: "#F87171")
    static let glassFill = Color(red: 13.0 / 255.0, green: 18.0 / 255.0, blue: 28.0 / 255.0)
}

// MARK: - Compact Floating HUD View

public struct LiveCompanionOverlayView: View {
    @ObservedObject public var model: LiveCompanionOverlayModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorSchemeContrast) private var contrast

    public static let hudWidth: CGFloat = 320
    public static let outerPadding: CGFloat = 10

    private var trimmedHeardPreview: String? {
        guard let raw = model.lastHeardPreview?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        return raw
    }

    private var indicatorColor: Color {
        if model.isSpeaking { return LiveCompanionPalette.sky }
        if model.isThinking { return LiveCompanionPalette.violet }
        if model.isListening { return LiveCompanionPalette.emerald }
        return DS.Colors.textTertiary
    }

    private var statusSubtitle: String {
        var parts: [String] = []
        if model.isSpeaking {
            parts.append(model.isFullDuplex ? "Speaking · Interruptible" : "Speaking…")
        } else if model.isThinking {
            parts.append("Thinking…")
        } else if model.isListening {
            parts.append(model.isFullDuplex ? (model.isAECActive ? "Full-Duplex · AEC" : "Full-Duplex") : "Listening")
        } else {
            parts.append("Paused")
        }
        if model.callsUsed > 0 {
            let noun = model.callsUsed == 1 ? "call" : "calls"
            parts.append("\(model.callsUsed) \(noun)")
        }
        let backend = model.backendLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !backend.isEmpty {
            parts.append(backend)
        }
        return parts.joined(separator: " · ")
    }

    public var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            mainPill

            if let heard = trimmedHeardPreview {
                heardPreviewLine(heard)
                    .transition(.opacity)
            }
        }
        .frame(width: Self.hudWidth, alignment: .trailing)
        .padding(Self.outerPadding)
        .environment(\.colorScheme, .dark)
    }

    private var mainPill: some View {
        let clampedAudio = min(1.0, max(0.0, model.audioLevel))

        return HStack(spacing: 8) {
            // Leading status indicator: speaker / sparkle / audio-reactive pulsing mic dot
            ZStack {
                if model.isSpeaking {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(LiveCompanionPalette.sky)
                } else if model.isThinking {
                    Image(systemName: "sparkles")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(LiveCompanionPalette.violet)
                } else {
                    if model.isListening {
                        Circle()
                            .fill(indicatorColor.opacity(0.24))
                            .frame(width: 14, height: 14)
                            .scaleEffect(reduceMotion ? 1.0 : (1.0 + clampedAudio * 0.72))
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
            }
            .frame(width: 18, height: 18)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 1.5) {
                Text("Live Companion")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(DS.Colors.textPrimary)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if model.isThinking {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.62)
                            .frame(width: 10, height: 10)
                    }
                    Text(statusSubtitle)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(
                            model.isSpeaking
                                ? LiveCompanionPalette.sky
                                : (model.isThinking ? LiveCompanionPalette.violet : DS.Colors.textSecondary)
                        )
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            // Toggleable Screen pill button (blue when watching screen, muted when voice-only)
            Button {
                model.onToggleWatchScreen?()
            } label: {
                HStack(spacing: 3.5) {
                    Image(systemName: model.watchScreen ? "eye.fill" : "eye.slash")
                        .font(.system(size: 9, weight: .semibold))
                    Text("Screen")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundColor(
                    model.watchScreen ? DS.Colors.blue400 : DS.Colors.textTertiary
                )
                .padding(.horizontal, 8)
                .padding(.vertical, 4.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(
                            model.watchScreen
                                ? DS.Colors.blue500.opacity(0.20)
                                : Color.white.opacity(0.06)
                        )
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(
                                    model.watchScreen
                                        ? DS.Colors.blue400.opacity(0.45)
                                        : Color.white.opacity(0.10),
                                    lineWidth: 0.8
                                )
                        )
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help(model.watchScreen ? "Watching screen on each question (click for voice-only)" : "Voice-only mode (click to watch screen)")
            .accessibilityLabel("Watch screen")
            .accessibilityValue(model.watchScreen ? "On" : "Off")

            // Stop button
            Button {
                model.onStopRequested?()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 8.5, weight: .bold))
                    Text("Stop")
                        .font(.system(size: 10.5, weight: .semibold))
                }
                .foregroundColor(Color.white.opacity(0.92))
                .padding(.horizontal, 8.5)
                .padding(.vertical, 4.5)
                .background(
                    Capsule(style: .continuous)
                        .fill(LiveCompanionPalette.coral.opacity(0.20))
                        .overlay(
                            Capsule(style: .continuous)
                                .stroke(LiveCompanionPalette.coral.opacity(0.45), lineWidth: 0.85)
                        )
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .help("Stop Live Companion")
            .accessibilityLabel("Stop Live Companion")
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(LiveCompanionPalette.glassFill.opacity(0.92))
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

    private func heardPreviewLine(_ preview: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "waveform")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundColor(DS.Colors.textTertiary)
                .accessibilityHidden(true)

            Text("Heard: \(preview)")
                .font(.system(size: 10.5, weight: .regular))
                .foregroundColor(DS.Colors.textSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LiveCompanionPalette.glassFill.opacity(0.84))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(Color.white.opacity(0.08), lineWidth: 0.8)
                )
        )
        .shadow(color: Color.black.opacity(0.22), radius: 6, x: 0, y: 2)
    }
}

// MARK: - Floating Non-Activating NSPanel

public final class LiveCompanionOverlayPanel: NSPanel {
    public init(contentRect: CGRect) {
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
        // Invisible to Zoom / Meet / screen recordings.
        sharingType = .none
        isMovableByWindowBackground = true
        isExcludedFromWindowsMenu = true
        isReleasedWhenClosed = false
    }

    public override var canBecomeKey: Bool { false }
    public override var canBecomeMain: Bool { false }
}

// MARK: - Window Controller

@MainActor
public final class LiveCompanionOverlayWindowController {
    public init() {}
    private static let topRightMargin: CGFloat = 20

    private var panel: LiveCompanionOverlayPanel?
    private var hostingView: NSHostingView<LiveCompanionOverlayView>?
    private var modelChangeCancellable: AnyCancellable?
    private var screenObserver: NSObjectProtocol?
    private weak var observedModel: LiveCompanionOverlayModel?
    private var resizeScheduled = false

    public var isVisible: Bool {
        panel?.isVisible == true
    }

    deinit {
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if panel != nil {
            Task { @MainActor in
                TopRightHUDRegistry.setReservedHeight(0, for: TopRightHUDRegistry.liveCompanionID)
            }
        }
    }

    public func show(model: LiveCompanionOverlayModel) {
        let rootView = LiveCompanionOverlayView(model: model)

        if let panel, let hostingView {
            hostingView.rootView = rootView
            observeModelIfNeeded(model)
            installScreenChangeObserverIfNeeded()
            resizePanelPreservingTopEdge(forceReposition: true)
            panel.orderFrontRegardless()
            TopRightHUDRegistry.setReservedHeight(panel.frame.height, for: TopRightHUDRegistry.liveCompanionID)
            scheduleResizePass()
            return
        }

        let hosting = NSHostingView(rootView: rootView)
        hosting.layoutSubtreeIfNeeded()

        let screen = screenContainingCursor()
        let visibleFrame = AgentCardMargins.visibleFrame(for: screen)
        let size = fittedSize(for: hosting, in: visibleFrame)
        let origin = topRightOrigin(for: size, in: visibleFrame)
        let frame = CGRect(origin: origin, size: size)

        let newPanel = LiveCompanionOverlayPanel(contentRect: frame)
        hosting.frame = CGRect(origin: .zero, size: size)
        newPanel.contentView = hosting
        newPanel.setFrame(frame, display: true)

        self.hostingView = hosting
        self.panel = newPanel
        observeModelIfNeeded(model)
        installScreenChangeObserverIfNeeded()
        newPanel.orderFrontRegardless()
        TopRightHUDRegistry.setReservedHeight(frame.height, for: TopRightHUDRegistry.liveCompanionID)
        scheduleResizePass()
    }

    public func hide() {
        modelChangeCancellable?.cancel()
        modelChangeCancellable = nil
        if let observer = screenObserver {
            NotificationCenter.default.removeObserver(observer)
            screenObserver = nil
        }
        observedModel = nil
        resizeScheduled = false
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        hostingView = nil
        TopRightHUDRegistry.setReservedHeight(0, for: TopRightHUDRegistry.liveCompanionID)
    }

    // MARK: - Private Layout Helpers

    private func observeModelIfNeeded(_ model: LiveCompanionOverlayModel) {
        guard observedModel !== model else { return }
        observedModel = model
        modelChangeCancellable?.cancel()
        modelChangeCancellable = model.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.scheduleResizePass()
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
        hostingView.layoutSubtreeIfNeeded()

        let visibleFrame = AgentCardMargins.visibleFrame(for: resolvedActiveScreen(for: panel))
        let desiredSize = fittedSize(for: hostingView, in: visibleFrame)

        let currentFrame = panel.frame
        let sizeChanged =
            abs(currentFrame.width - desiredSize.width) > 0.5
            || abs(currentFrame.height - desiredSize.height) > 0.5
        guard sizeChanged || forceReposition else { return }

        let targetOrigin: CGPoint
        if forceReposition && !visibleFrame.isEmpty && !currentFrame.intersects(visibleFrame) {
            targetOrigin = topRightOrigin(for: desiredSize, in: visibleFrame)
        } else {
            let anchoredOrigin = CGPoint(
                x: currentFrame.origin.x,
                y: currentFrame.maxY - desiredSize.height
            )
            targetOrigin = AgentCardMargins.clampedOrigin(
                anchoredOrigin,
                size: desiredSize,
                in: visibleFrame,
                margin: Self.topRightMargin
            )
        }
        let targetFrame = CGRect(origin: targetOrigin, size: desiredSize)
        let frameChanged =
            abs(currentFrame.origin.x - targetFrame.origin.x) > 0.5
            || abs(currentFrame.origin.y - targetFrame.origin.y) > 0.5
            || sizeChanged

        if frameChanged {
            hostingView.frame = CGRect(origin: .zero, size: desiredSize)
            panel.setFrame(targetFrame, display: true)
        }
        TopRightHUDRegistry.setReservedHeight(panel.frame.height, for: TopRightHUDRegistry.liveCompanionID)
    }

    private func fittedSize(
        for hosting: NSHostingView<LiveCompanionOverlayView>,
        in visibleFrame: CGRect
    ) -> CGSize {
        let fitting = hosting.fittingSize
        let width = max(LiveCompanionOverlayView.hudWidth + LiveCompanionOverlayView.outerPadding * 2, ceil(fitting.width))
        let maxAllowedHeight = visibleFrame.isEmpty
            ? CGFloat(240)
            : max(80, floor(visibleFrame.height - Self.topRightMargin * 2))
        let height = min(maxAllowedHeight, max(64, ceil(fitting.height)))
        return CGSize(width: width, height: height)
    }

    private func screenContainingCursor() -> NSScreen? {
        let mouseLocation = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouseLocation, $0.frame, false) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
    }

    private func topRightOrigin(for size: CGSize, in visibleFrame: CGRect) -> CGPoint {
        guard !visibleFrame.isEmpty else { return .zero }
        let desired = CGPoint(
            x: visibleFrame.maxX - size.width - Self.topRightMargin,
            y: visibleFrame.maxY - size.height - Self.topRightMargin
        )
        return AgentCardMargins.clampedOrigin(
            desired,
            size: size,
            in: visibleFrame,
            margin: Self.topRightMargin
        )
    }
}
