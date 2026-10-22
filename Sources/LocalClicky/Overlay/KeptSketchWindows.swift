//
//  KeptSketchWindows.swift
//  LocalClicky
//
//  Where a kept sketch lives: one click-through window per screen that holds only the kept marks,
//  with `sharingType = .none`. It is separate from OverlayWindow on purpose:
//    - `sharingType = .none` on the overlay would also hide the blue cursor from the user's own
//      screen sharing and recordings, which nobody asked for;
//    - OverlayWindowManager removes the overlay when the transient cursor hides, and a kept sketch
//      must survive that.
//  The sketch stays out of the screenshots the model sees twice over: CompanionScreenCaptureUtility
//  already excludes every window of this app from its capture filter, and `sharingType = .none`
//  keeps it out of any other capture. (Neither is checked live yet: the first build of this has
//  to be tried with a pointing turn while a sketch is kept.)
//
//  The window sits one level below the overlay, so the blue cursor and its bubbles stay on top.
//  A key press does not touch it; "clear" (AssistantMarksModel.clearNow on the kept model) does.
//

import AppKit
import SwiftUI

final class KeptSketchWindow: NSWindow {
    init(screen: NSScreen) {
        super.init(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        // One below the cursor overlay (.screenSaver).
        level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1)
        ignoresMouseEvents = true
        sharingType = .none
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        hasShadow = false
        hidesOnDeactivate = false
        setAccessibilityElement(false)
        setFrame(screen.frame, display: true)
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// One screen's kept marks: the marks layer over nothing.
struct KeptSketchView: View {
    @ObservedObject var marks: AssistantMarksModel
    @ObservedObject var inkTrail: InkTrailModel
    let screenFrame: CGRect

    var body: some View {
        AssistantMarksLayer(marks: marks, style: inkTrail.style, screenFrame: screenFrame)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

@MainActor
final class KeptSketchWindowManager {
    private var windows: [KeptSketchWindow] = []

    /// Opens a window on every screen if none is open. Safe to call repeatedly.
    func show(marks: AssistantMarksModel, inkTrail: InkTrailModel) {
        guard windows.isEmpty else { return }
        for screen in NSScreen.screens {
            let window = KeptSketchWindow(screen: screen)
            let hosting = NSHostingView(rootView: KeptSketchView(marks: marks, inkTrail: inkTrail, screenFrame: screen.frame))
            hosting.frame = screen.frame
            window.contentView = hosting
            windows.append(window)
            window.orderFrontRegardless()
        }
    }

    func hide() {
        for window in windows {
            window.orderOut(nil)
            window.contentView = nil
        }
        windows.removeAll()
    }
}
