//
//  DriveInputExecutor.swift
//  LocalClicky
//
//  The real keyboard and scroll wheel for a drive step in the foreground (a click is
//  ClickActionExecutor). Every event carries InputInterlock.agentEventTag in its source's user data, so
//  the run does not take its own keys for the user taking over. Only the foreground path calls this: a
//  background step uses Accessibility and posts nothing.
//

import AppKit
import CoreGraphics
import LocalBrainKit

enum DriveInputExecutor {
    /// Post one Unicode scalar (1 UTF-16 unit, or 2 for a surrogate pair) per keyboard event
    /// with cleared modifier flags so WebKit/Safari and Chromium `<input>` / `<textarea>` controls
    /// never truncate multi-character bursts or inherit stale push-to-talk modifiers.
    private static let unitsPerEvent = 1

    private final class DragState: @unchecked Sendable {
        let lock = NSLock()
        var activeDragStartPoint: CGPoint?
        var abortRequested = false
    }

    private static let dragState = DragState()

    private static func source() -> CGEventSource? {
        let source = CGEventSource(stateID: .combinedSessionState)
        source?.userData = InputInterlock.agentEventTag
        return source
    }

    /// Types the text into whatever has the keyboard focus, as unicode keystrokes.
    static func type(_ text: String) {
        let source = source()
        let units = Array(text.utf16)
        var start = 0
        while start < units.count {
            var end = min(start + unitsPerEvent, units.count)
            // Keep surrogate pairs intact in one event.
            if end < units.count, UTF16.isLeadSurrogate(units[end - 1]) { end += 1 }
            end = min(end, units.count)
            let piece = Array(units[start..<end])
            if let down = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: true) {
                down.flags = []
                down.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
                down.keyboardSetUnicodeString(stringLength: piece.count, unicodeString: piece)
                down.post(tap: .cghidEventTap)
            }
            if let up = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: false) {
                up.flags = []
                up.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
                up.post(tap: .cghidEventTap)
            }
            start = end
            usleep(3_000)
        }
    }

    /// Presses a key combination. False when its key is not in DriveKeyMap.
    @discardableResult
    static func press(_ combo: KeyCombo) -> Bool {
        guard let code = DriveKeyMap.keyCode(for: combo.key) else { return false }
        let source = source()
        let flags = DriveKeyMap.flags(for: combo.modifiers)
        for keyDown in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: keyDown)
            event?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
            event?.flags = flags
            event?.post(tap: .cghidEventTap)
            usleep(20_000)
        }
        return true
    }

    /// Scrolls by lines at the cursor, or at `cgGlobalPoint` when given (the cursor is moved there first).
    static func scroll(_ direction: ScrollDirection, amount: Int, atCGGlobalPoint cgGlobalPoint: CGPoint?) {
        if let cgGlobalPoint {
            CGWarpMouseCursorPosition(cgGlobalPoint)
            CGAssociateMouseAndMouseCursorPosition(boolean_t(1))
        }
        let lines = Int32(max(1, min(amount, 20)))
        var vertical: Int32 = 0
        var horizontal: Int32 = 0
        switch direction {
        case .up: vertical = lines
        case .down: vertical = -lines
        case .left: horizontal = lines
        case .right: horizontal = -lines
        }
        let event = CGEvent(scrollWheelEvent2Source: source(), units: .line, wheelCount: 2, wheel1: vertical, wheel2: horizontal,
                            wheel3: 0)
        event?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
        event?.post(tap: .cghidEventTap)
    }

    /// Synthesizes a real double left-click (clickCount 1 then 2) at `cgGlobalPoint`.
    static func doubleClick(atCGGlobalPoint cgGlobalPoint: CGPoint) {
        let source = source()
        CGWarpMouseCursorPosition(cgGlobalPoint)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))

        for clickState in Int64(1)...Int64(2) {
            let down = CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseDown,
                mouseCursorPosition: cgGlobalPoint,
                mouseButton: .left
            )
            let up = CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseUp,
                mouseCursorPosition: cgGlobalPoint,
                mouseButton: .left
            )
            down?.setIntegerValueField(.mouseEventClickState, value: clickState)
            up?.setIntegerValueField(.mouseEventClickState, value: clickState)
            down?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
            up?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
            down?.post(tap: .cghidEventTap)
            usleep(40_000)
            up?.post(tap: .cghidEventTap)
            if clickState == 1 {
                usleep(50_000)
            }
        }
    }

    /// Synthesizes a real right-click (context menu click) at `cgGlobalPoint`.
    static func rightClick(atCGGlobalPoint cgGlobalPoint: CGPoint) {
        let source = source()
        CGWarpMouseCursorPosition(cgGlobalPoint)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))

        let down = CGEvent(
            mouseEventSource: source,
            mouseType: .rightMouseDown,
            mouseCursorPosition: cgGlobalPoint,
            mouseButton: .right
        )
        let up = CGEvent(
            mouseEventSource: source,
            mouseType: .rightMouseUp,
            mouseCursorPosition: cgGlobalPoint,
            mouseButton: .right
        )
        down?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
        up?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
        down?.post(tap: .cghidEventTap)
        usleep(60_000)
        up?.post(tap: .cghidEventTap)
    }

    /// Synthesizes a smooth left-button drag from `start` to `end` in Core Graphics global coordinates.
    /// Tracks active drag state so `releaseAllHeldInputs()` or task cancellation mid-drag rolls back to
    /// `start` and releases the mouse button there instead of firing a click/drop at an intermediate point.
    static func drag(fromCGGlobalPoint start: CGPoint, toCGGlobalPoint end: CGPoint, steps: Int = 10) {
        guard !Task.isCancelled else { return }
        let source = source()
        let stepCount = max(1, steps)

        dragState.lock.lock()
        dragState.abortRequested = false
        dragState.activeDragStartPoint = start
        CGWarpMouseCursorPosition(start)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))

        let down = CGEvent(
            mouseEventSource: source,
            mouseType: .leftMouseDown,
            mouseCursorPosition: start,
            mouseButton: .left
        )
        down?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
        down?.post(tap: .cghidEventTap)
        dragState.lock.unlock()

        usleep(20_000)

        for step in 1...stepCount {
            if Task.isCancelled {
                releaseAllHeldInputs()
                return
            }

            let t = CGFloat(step) / CGFloat(stepCount)
            let point = CGPoint(
                x: start.x + (end.x - start.x) * t,
                y: start.y + (end.y - start.y) * t
            )

            dragState.lock.lock()
            let aborted = dragState.abortRequested || dragState.activeDragStartPoint == nil
            if !aborted {
                let dragged = CGEvent(
                    mouseEventSource: source,
                    mouseType: .leftMouseDragged,
                    mouseCursorPosition: point,
                    mouseButton: .left
                )
                dragged?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
                dragged?.post(tap: .cghidEventTap)
            }
            dragState.lock.unlock()

            if aborted {
                releaseAllHeldInputs()
                return
            }

            usleep(10_000)
        }

        if Task.isCancelled {
            releaseAllHeldInputs()
            return
        }

        dragState.lock.lock()
        let aborted = dragState.abortRequested || dragState.activeDragStartPoint == nil
        if !aborted {
            dragState.activeDragStartPoint = nil
            let up = CGEvent(
                mouseEventSource: source,
                mouseType: .leftMouseUp,
                mouseCursorPosition: end,
                mouseButton: .left
            )
            up?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
            up?.post(tap: .cghidEventTap)
        }
        dragState.lock.unlock()

        if aborted {
            releaseAllHeldInputs()
        }
    }

    /// Atomically aborts any in-flight drag and rolls the held left mouse button back to its start point
    /// before posting `.leftMouseUp`, preventing macOS from firing an unintended click or drop mid-drag.
    static func releaseAllHeldInputs() {
        dragState.lock.lock()
        dragState.abortRequested = true
        let rollbackStart = dragState.activeDragStartPoint
        dragState.activeDragStartPoint = nil
        if let start = rollbackStart {
            let rollbackSource = source()
            let dragBack = CGEvent(
                mouseEventSource: rollbackSource,
                mouseType: .leftMouseDragged,
                mouseCursorPosition: start,
                mouseButton: .left
            )
            dragBack?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
            dragBack?.post(tap: .cghidEventTap)

            let releaseUp = CGEvent(
                mouseEventSource: rollbackSource,
                mouseType: .leftMouseUp,
                mouseCursorPosition: start,
                mouseButton: .left
            )
            releaseUp?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
            releaseUp?.post(tap: .cghidEventTap)
        }
        dragState.lock.unlock()
    }

    /// Moves the pointer to `point` (Core Graphics global coordinates) and posts a tagged `.mouseMoved` event
    /// to trigger hover tooltips, menus, or popovers without clicking.
    static func hover(atCGGlobalPoint point: CGPoint) {
        let source = source()
        CGWarpMouseCursorPosition(point)
        CGAssociateMouseAndMouseCursorPosition(boolean_t(1))

        let moved = CGEvent(
            mouseEventSource: source,
            mouseType: .mouseMoved,
            mouseCursorPosition: point,
            mouseButton: .left
        )
        moved?.setIntegerValueField(.eventSourceUserData, value: InputInterlock.agentEventTag)
        moved?.post(tap: .cghidEventTap)
    }
}
