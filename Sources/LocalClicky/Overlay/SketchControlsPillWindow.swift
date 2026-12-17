//
//  SketchControlsPillWindow.swift
//  LocalClicky
//
//  Floating non-activating dark-glass controls pill shown just below an
//  unkept conceptual step-sketch's backdrop plate: Pause / Play, Replay, Keep,
//  and Esc (Clear). Lives in its own NSPanel because OverlayWindow is
//  click-through (`ignoresMouseEvents = true`).
//

import ClickyChromeKit
import AppKit
import LocalBrainKit
import SwiftUI

final class SketchControlsPanel: NSPanel {
    init(contentRect: CGRect) {
        super.init(
            contentRect: contentRect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        level = .screenSaver
        sharingType = .none
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hasShadow = false
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct SketchControlsPillView: View {
    @ObservedObject var marks: AssistantMarksModel
    let onTogglePause: () -> Void
    let onReplay: () -> Void
    let onKeep: () -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 6) {
            pillButton(
                title: marks.isPaused ? "Play" : "Pause",
                systemImage: marks.isPaused ? "play.fill" : "pause.fill",
                action: onTogglePause
            )
            pillButton(
                title: "Replay",
                systemImage: "arrow.counterclockwise",
                action: onReplay
            )
            pillButton(
                title: "Keep",
                systemImage: "pin.fill",
                action: onKeep
            )
            pillButton(
                title: "Esc",
                systemImage: "xmark",
                isSecondary: true,
                action: onClear
            )
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(
            Capsule(style: .continuous)
                .fill(Color(red: 0.05, green: 0.08, blue: 0.13).opacity(0.90))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(Color(red: 0.48, green: 0.75, blue: 1.0).opacity(0.28), lineWidth: 1.2)
                )
        )
        .shadow(color: Color.black.opacity(0.35), radius: 10, x: 0, y: 4)
        .opacity(marks.groupOpacity)
    }

    private func pillButton(
        title: String,
        systemImage: String,
        isSecondary: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 11, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: .semibold))
            }
            .foregroundColor(isSecondary ? Color.white.opacity(0.78) : .white)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(isSecondary ? 0.07 : 0.12))
            )
            .contentShape(Capsule(style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

@MainActor
final class SketchControlsPillWindowManager {
    private var panel: SketchControlsPanel?
    private var hostingView: NSHostingView<SketchControlsPillView>?

    func showOrUpdate(
        marks: AssistantMarksModel,
        plateRect: CGRect,
        screenFrame: CGRect,
        onTogglePause: @escaping @MainActor () -> Void,
        onReplay: @escaping @MainActor () -> Void,
        onKeep: @escaping @MainActor () -> Void,
        onClear: @escaping @MainActor () -> Void
    ) {
        let rootView = SketchControlsPillView(
            marks: marks,
            onTogglePause: onTogglePause,
            onReplay: onReplay,
            onKeep: onKeep,
            onClear: onClear
        )

        let hosting: NSHostingView<SketchControlsPillView>
        if let existingHosting = hostingView {
            existingHosting.rootView = rootView
            hosting = existingHosting
        } else {
            hosting = NSHostingView(rootView: rootView)
            hostingView = hosting
        }

        let pillSize = hosting.fittingSize
        guard pillSize.width > 0, pillSize.height > 0 else { return }

        let targetScreen = NSScreen.screens.first(where: { $0.frame == screenFrame })
        let visibleFrame = targetScreen?.visibleFrame ?? screenFrame
        let rawOrigin = CGPoint(
            x: screenFrame.origin.x + plateRect.midX - pillSize.width / 2,
            y: screenFrame.origin.y + (screenFrame.height - (plateRect.maxY + 10 + pillSize.height))
        )
        let clampedOrigin = AgentCardMargins.clampedOrigin(rawOrigin, size: pillSize, in: visibleFrame)
        let frame = CGRect(origin: clampedOrigin, size: pillSize)

        if let panel {
            panel.setFrame(frame, display: true)
            hosting.frame = CGRect(origin: .zero, size: pillSize)
            panel.orderFrontRegardless()
        } else {
            let newPanel = SketchControlsPanel(contentRect: frame)
            hosting.frame = CGRect(origin: .zero, size: pillSize)
            newPanel.contentView = hosting
            panel = newPanel
            newPanel.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
        hostingView = nil
    }
}
