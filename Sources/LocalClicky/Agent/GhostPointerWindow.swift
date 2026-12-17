//
//  GhostPointerWindow.swift
//  LocalClicky
//
//  A faint arrow that shows where the agent is about to press. It is only a picture:
//  clicks go through it, screen captures skip it, and assistive technology ignores it
//  (the step card says the same thing in words). The real cursor is never moved.
//

import ClickyChromeKit
import AppKit
import Combine
import SwiftUI

@MainActor
private final class GhostPointerModel: ObservableObject {
    @Published var isDryRun: Bool = false
}

@MainActor
final class GhostPointerWindow {
    private static let windowWidth: CGFloat = 96
    private static let windowHeight: CGFloat = 38
    /// Offset of the arrow's tip from the window's top-left corner (in SwiftUI coordinates),
    /// leaving room above and left of the tip for the dry-run dashed target ring.
    private static let tipOffsetX: CGFloat = 12
    private static let tipOffsetY: CGFloat = 12
    private static let liveAlpha: CGFloat = 0.45
    private static let dryRunAlpha: CGFloat = 0.92
    private static let moveSeconds = 0.25

    private let model = GhostPointerModel()

    private lazy var window: NSWindow = {
        let ghost = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight),
            styleMask: .borderless,
            backing: .buffered,
            defer: false
        )
        ghost.isOpaque = false
        ghost.backgroundColor = .clear
        ghost.hasShadow = false
        ghost.level = .floating
        ghost.alphaValue = Self.liveAlpha
        ghost.ignoresMouseEvents = true
        ghost.sharingType = .none
        ghost.isReleasedWhenClosed = false
        ghost.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        ghost.setAccessibilityElement(false)
        let arrow = NSHostingView(
            rootView: GhostArrowView(
                model: model,
                tipOffset: CGPoint(x: Self.tipOffsetX, y: Self.tipOffsetY)
            )
            .frame(width: Self.windowWidth, height: Self.windowHeight, alignment: .topLeading)
            .accessibilityHidden(true)
        )
        arrow.frame = NSRect(x: 0, y: 0, width: Self.windowWidth, height: Self.windowHeight)
        ghost.contentView = arrow
        return ghost
    }()

    /// Points the arrow's tip at a Core Graphics global point (origin top-left of the primary display).
    func show(atCGGlobalPoint point: CGPoint, isDryRun: Bool = false) {
        model.isDryRun = isDryRun
        // The inverse of ClickActionExecutor.cgGlobalPoint, anchored on the same primary screen.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        // Position the window so the arrow's tip at `(tipOffsetX, tipOffsetY)` from top-left
        // lands exactly on `(point.x, point.y)`.
        let origin = CGPoint(
            x: point.x - Self.tipOffsetX,
            y: primaryHeight - point.y - Self.windowHeight + Self.tipOffsetY
        )
        window.alphaValue = isDryRun ? Self.dryRunAlpha : Self.liveAlpha
        if window.isVisible, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = Self.moveSeconds
                window.animator().setFrameOrigin(origin)
            }
        } else {
            window.setFrameOrigin(origin)
        }
        window.orderFrontRegardless()
    }

    func hide() {
        window.orderOut(nil)
    }
}

/// A filled arrow with an outline whose tip sits at `tipOffset`. In dry-run mode it renders a
/// dashed amber ring centered on the tip, an amber-tinted arrow, and a compact `DRY-RUN` badge.
private struct GhostArrowView: View {
    @ObservedObject var model: GhostPointerModel
    let tipOffset: CGPoint

    var body: some View {
        ZStack(alignment: .topLeading) {
            if model.isDryRun {
                Circle()
                    .fill(DS.Colors.warning.opacity(0.14))
                    .overlay(
                        Circle()
                            .stroke(
                                DS.Colors.warning,
                                style: StrokeStyle(lineWidth: 1.75, dash: [3.5, 2.5])
                            )
                    )
                    .frame(width: 22, height: 22)
                    .position(x: tipOffset.x, y: tipOffset.y)
            }

            ArrowShape()
                .fill(model.isDryRun ? DS.Colors.warning : DS.Colors.overlayCursorBlue)
                .overlay(
                    ArrowShape()
                        .stroke(Color.white, lineWidth: 1.5)
                )
                .frame(width: 22, height: 22)
                .offset(x: tipOffset.x - 1, y: tipOffset.y - 1)

            if model.isDryRun {
                Text("DRY-RUN")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundColor(DS.Colors.warning)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(DS.Colors.surface1.opacity(0.94))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(DS.Colors.warning.opacity(0.85), lineWidth: 1)
                            )
                    )
                    .offset(x: tipOffset.x + 15, y: tipOffset.y + 7)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct ArrowShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: 1, y: 1))
        path.addLine(to: CGPoint(x: 1, y: 19))
        path.addLine(to: CGPoint(x: 6, y: 14.5))
        path.addLine(to: CGPoint(x: 12.5, y: 13))
        path.closeSubpath()
        return path
    }
}
