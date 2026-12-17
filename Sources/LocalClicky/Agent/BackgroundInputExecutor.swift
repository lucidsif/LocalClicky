//
//  BackgroundInputExecutor.swift
//  LocalClicky
//
//  Off-focus background pointer & UTF-16 Unicode keyboard event synthesis for
//  native macOS windows using NSEvent -> CGEvent.postToPid without moving the
//  system cursor or stealing foreground focus.
//

import AppKit
import CoreGraphics
import Foundation
import LocalBrainKit
import LocalClickyActions

enum BackgroundInputExecutor {
    private static let hoverSettleNanoseconds: UInt64 = 8_000_000
    private static let unitsPerEvent = 20
    private static let keyPaceNanoseconds: UInt64 = 8_000_000
    private static let cgEventWindowNumberField = CGEventField(rawValue: 91)!
    private static let cgEventWindowIDField = CGEventField(rawValue: 92)!

    static func postClick(
        globalCGPoint: CGPoint,
        pid: pid_t,
        windowID: CGWindowID,
        windowFrameCG: CGRect,
        button: BackgroundMouseButton = .left,
        clickCount: Int = 1,
        holdMs: UInt32 = 22
    ) async -> BackgroundActionResult {
        if BackgroundWindowResolver.isReadOnlyGuarded(pid: pid) {
            return .refused("This app blocks synthesized input to protect your session; read-only observation only.")
        }
        guard pid > 0, windowID != kCGNullWindowID else {
            return .needsFocus("Target background window is unavailable.")
        }
        guard let localTopLeft = BackgroundPointerGeometry.globalToWindowLocal(
            globalCGPoint: globalCGPoint,
            windowFrameCG: windowFrameCG
        ) else {
            return .needsFocus("Click point is outside the target window frame.")
        }

        let primaryHeight = CGDisplayBounds(CGMainDisplayID()).height
        let compensated = BackgroundPointerGeometry.compensatedNSEventLocation(
            localTopLeft: localTopLeft,
            primaryScreenHeight: primaryHeight
        )

        guard postMouseEvent(
            type: .mouseMoved,
            location: compensated,
            pid: pid,
            windowID: windowID,
            clickCount: 0,
            pressure: 0.0
        ) else {
            return .needsFocus("Unable to construct background mouse-move event.")
        }
        try? await Task.sleep(nanoseconds: hoverSettleNanoseconds)

        let downType: NSEvent.EventType = (button == .right) ? .rightMouseDown : .leftMouseDown
        let upType: NSEvent.EventType = (button == .right) ? .rightMouseUp : .leftMouseUp
        let totalClicks = max(1, clickCount)
        let holdNanoseconds = UInt64(max(1, holdMs)) * 1_000_000

        for index in 1...totalClicks {
            guard postMouseEvent(
                type: downType,
                location: compensated,
                pid: pid,
                windowID: windowID,
                clickCount: index,
                pressure: 1.0
            ) else {
                return .needsFocus("Unable to construct background mouse-down event.")
            }

            try? await Task.sleep(nanoseconds: holdNanoseconds)

            guard postMouseEvent(
                type: upType,
                location: compensated,
                pid: pid,
                windowID: windowID,
                clickCount: index,
                pressure: 0.0
            ) else {
                return .needsFocus("Unable to construct background mouse-up event.")
            }

            if index < totalClicks {
                try? await Task.sleep(nanoseconds: hoverSettleNanoseconds)
            }
        }

        return .unverifiable
    }

    static func postUnicode(
        _ text: String,
        pid: pid_t,
        windowID: CGWindowID
    ) async -> BackgroundActionResult {
        if BackgroundWindowResolver.isReadOnlyGuarded(pid: pid) {
            return .refused("This app blocks synthesized input to protect your session; read-only observation only.")
        }
        guard pid > 0, windowID != kCGNullWindowID else {
            return .needsFocus("Target background window is unavailable for background typing.")
        }
        guard !text.isEmpty else {
            return .confirmed
        }

        let units = Array(text.utf16)
        var start = 0
        while start < units.count {
            var end = min(start + unitsPerEvent, units.count)
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) {
                end -= 1
            }
            if end <= start {
                end = min(start + 1, units.count)
            }
            let piece = Array(units[start..<end])
            let chunkString = String(utf16CodeUnits: piece, count: piece.count)

            for type in [NSEvent.EventType.keyDown, NSEvent.EventType.keyUp] {
                let nsEvent = NSEvent.keyEvent(
                    with: type,
                    location: .zero,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: Int(windowID),
                    context: nil,
                    characters: chunkString,
                    charactersIgnoringModifiers: chunkString,
                    isARepeat: false,
                    keyCode: 0
                )
                guard let cgEvent = nsEvent?.cgEvent else {
                    return .needsFocus("Unable to construct background keyboard event.")
                }
                cgEvent.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
                tagAndPost(cgEvent, pid: pid, windowID: windowID)
            }

            start = end
            try? await Task.sleep(nanoseconds: keyPaceNanoseconds)
        }

        return .unverifiable
    }

    private static func postMouseEvent(
        type: NSEvent.EventType,
        location: CGPoint,
        pid: pid_t,
        windowID: CGWindowID,
        clickCount: Int,
        pressure: Float
    ) -> Bool {
        let nsEvent = NSEvent.mouseEvent(
            with: type,
            location: location,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: Int(windowID),
            context: nil,
            eventNumber: 0,
            clickCount: clickCount,
            pressure: pressure
        )
        guard let cgEvent = nsEvent?.cgEvent else { return false }
        if clickCount > 0 {
            cgEvent.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
        }
        tagAndPost(cgEvent, pid: pid, windowID: windowID)
        return true
    }

    private static func tagAndPost(_ cgEvent: CGEvent, pid: pid_t, windowID: CGWindowID) {
        cgEvent.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        cgEvent.setIntegerValueField(cgEventWindowNumberField, value: Int64(windowID))
        cgEvent.setIntegerValueField(cgEventWindowIDField, value: Int64(windowID))
        cgEvent.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
        cgEvent.postToPid(pid)
    }
}
