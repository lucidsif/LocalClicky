//
//  SelectedTextReader.swift
//  LocalClicky
//
//  Accessibility helper for reading highlighted text in the frontmost app under
//  a tight 80 ms budget and inserting/replacing text in the focused external
//  control (direct AXSelectedText write with secure-field gating and a safe
//  clipboard-paste fallback for Electron/Chromium/web editors).
//

import AppKit
import ApplicationServices
import LocalBrainKit
import LocalClickyActions

enum TextInsertionOutcome: Equatable, Sendable {
    case appliedDirectAX
    case appliedClipboardPaste
    case refusedSecureField
    case noAccessibilityPermission
    case noFocusedElement
    case failed
}

enum SelectedTextReader {
    static let budgetSeconds: Double = 0.08
    private static let perCallTimeoutSeconds: Float = 0.04
    private static let writeTimeoutSeconds: Float = 0.15
    private static let clipboardPasteRestoreDelayNanoseconds: UInt64 = 180_000_000
    private static let maxRangeLength = 4000

    private enum DirectAXWriteAttempt: Sendable {
        case appliedDirectAX
        case refusedSecureField
        case noAccessibilityPermission
        case noFocusedElement
        case failed
        case needsClipboardFallback
    }

    static func readFrontmostSelection(
        budgetSeconds: Double = SelectedTextReader.budgetSeconds
    ) async -> SelectedTextSnapshot? {
        guard AXIsProcessTrusted() else { return nil }
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != ownProcess else {
            return nil
        }
        let pid = frontApp.processIdentifier
        let appName = frontApp.localizedName

        return await withCheckedContinuation { continuation in
            let gate = ResumeOnce(continuation: continuation)
            DispatchQueue.global(qos: .userInitiated).async {
                gate.finish(readSelection(pid: pid, appName: appName))
            }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + budgetSeconds) {
                gate.finish(nil)
            }
        }
    }

    /// Fast synchronous check for non-empty highlighted text in the frontmost
    /// external app. Strictly returns `false` for `AXSecureTextField` /
    /// `kAXSecureTextFieldSubrole` and when Accessibility permission is missing.
    static func hasNonEmptySelection() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        guard let frontApp = NSWorkspace.shared.frontmostApplication,
              frontApp.processIdentifier != ownProcess else {
            return false
        }
        return readSelection(pid: frontApp.processIdentifier, appName: frontApp.localizedName) != nil
    }

    /// True when the currently focused external Accessibility element is a
    /// password / secure text field.
    static func isFocusedElementSecure() -> Bool {
        guard AXIsProcessTrusted() else { return false }
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        let frontAppPID: pid_t? = {
            guard let frontApp = NSWorkspace.shared.frontmostApplication,
                  frontApp.processIdentifier != ownProcess else {
                return nil
            }
            return frontApp.processIdentifier
        }()
        guard let focused = focusedExternalElement(
            ownProcess: ownProcess,
            frontAppPID: frontAppPID,
            timeoutSeconds: perCallTimeoutSeconds
        ) else {
            return false
        }
        return isSecureElement(focused)
    }

    /// Inserts `text` at the caret or replaces the active selection in the
    /// currently focused external Accessibility element. Strictly refuses
    /// secure/password fields before attempting any write or clipboard paste.
    static func insertOrReplaceFocusedText(_ text: String) async -> TextInsertionOutcome {
        guard AXIsProcessTrusted() else {
            return .noAccessibilityPermission
        }
        let ownProcess = ProcessInfo.processInfo.processIdentifier
        let frontAppPID: pid_t? = await MainActor.run {
            guard let frontApp = NSWorkspace.shared.frontmostApplication,
                  frontApp.processIdentifier != ownProcess else {
                return nil
            }
            return frontApp.processIdentifier
        }

        let attempt: DirectAXWriteAttempt = await Task.detached(priority: .userInitiated) {
            guard let focused = focusedExternalElement(
                ownProcess: ownProcess,
                frontAppPID: frontAppPID,
                timeoutSeconds: writeTimeoutSeconds
            ) else {
                return .noFocusedElement
            }
            if isSecureElement(focused) {
                return .refusedSecureField
            }
            guard !text.isEmpty else {
                return .failed
            }

            let writeErr = AXUIElementSetAttributeValue(
                focused,
                kAXSelectedTextAttribute as CFString,
                text as CFTypeRef
            )
            if writeErr == .success {
                return .appliedDirectAX
            }
            if writeErr == .apiDisabled {
                return .noAccessibilityPermission
            }
            return .needsClipboardFallback
        }.value

        switch attempt {
        case .appliedDirectAX:
            return .appliedDirectAX
        case .refusedSecureField:
            return .refusedSecureField
        case .noAccessibilityPermission:
            return .noAccessibilityPermission
        case .noFocusedElement:
            return .noFocusedElement
        case .failed:
            return .failed
        case .needsClipboardFallback:
            return await applyViaClipboardPaste(text)
        }
    }

    private static func applyViaClipboardPaste(_ text: String) async -> TextInsertionOutcome {
        let snapshot: (previousString: String?, changeCountAfterSet: Int)? = await MainActor.run {
            let pasteboard = NSPasteboard.general
            let previousString = pasteboard.string(forType: .string)
            pasteboard.clearContents()
            guard pasteboard.setString(text, forType: .string) else {
                return nil
            }
            return (previousString, pasteboard.changeCount)
        }
        guard let snapshot else { return .failed }

        let pressed = await Task.detached(priority: .userInitiated) {
            DriveInputExecutor.press(KeyCombo("cmd+v"))
        }.value

        if pressed {
            try? await Task.sleep(nanoseconds: clipboardPasteRestoreDelayNanoseconds)
        }

        await MainActor.run {
            let pasteboard = NSPasteboard.general
            guard pasteboard.changeCount == snapshot.changeCountAfterSet else { return }
            pasteboard.clearContents()
            if let previousString = snapshot.previousString {
                pasteboard.setString(previousString, forType: .string)
            }
        }

        return pressed ? .appliedClipboardPaste : .failed
    }

    private static func focusedExternalElement(
        ownProcess: pid_t,
        frontAppPID: pid_t?,
        timeoutSeconds: Float
    ) -> AXUIElement? {
        let systemWide = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(systemWide, timeoutSeconds)

        var focusedRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(systemWide, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
           let focusedRef,
           CFGetTypeID(focusedRef) == AXUIElementGetTypeID() {
            let focused = focusedRef as! AXUIElement
            var focusedPID: pid_t = 0
            if AXUIElementGetPid(focused, &focusedPID) != .success || focusedPID != ownProcess {
                AXUIElementSetMessagingTimeout(focused, timeoutSeconds)
                return focused
            }
        }

        guard let frontAppPID, frontAppPID != ownProcess else {
            return nil
        }
        let appElement = AXUIElementCreateApplication(frontAppPID)
        AXUIElementSetMessagingTimeout(appElement, timeoutSeconds)
        var appFocusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &appFocusedRef) == .success,
              let appFocusedRef,
              CFGetTypeID(appFocusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let focused = appFocusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, timeoutSeconds)
        return focused
    }

    private static func isSecureElement(_ element: AXUIElement) -> Bool {
        let role = string(element, kAXRoleAttribute)
        let subrole = string(element, kAXSubroleAttribute)
        if AXSecureFieldGate.isSecureTextField(role: role, subrole: subrole) {
            return true
        }
        var parentRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXParentAttribute as CFString, &parentRef) == .success,
           let parentRef,
           CFGetTypeID(parentRef) == AXUIElementGetTypeID() {
            let parent = parentRef as! AXUIElement
            let parentRole = string(parent, kAXRoleAttribute)
            let parentSubrole = string(parent, kAXSubroleAttribute)
            if AXSecureFieldGate.isSecureTextField(role: parentRole, subrole: parentSubrole) {
                return true
            }
        }
        return false
    }

    private static func readSelection(pid: pid_t, appName: String?) -> SelectedTextSnapshot? {
        let appElement = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(appElement, perCallTimeoutSeconds)

        var focusedRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(appElement, kAXFocusedUIElementAttribute as CFString, &focusedRef) == .success,
              let focusedRef,
              CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let focused = focusedRef as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, perCallTimeoutSeconds)

        if isSecureElement(focused) {
            return nil
        }

        if let raw = string(focused, kAXSelectedTextAttribute), !raw.isEmpty {
            return SelectionContext.clipped(raw, appName: appName)
        }

        // Fallback for web/Electron views where kAXSelectedTextAttribute is empty.
        var rangeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
              let rangeRef,
              CFGetTypeID(rangeRef) == AXValueGetTypeID() else {
            return nil
        }
        let rangeValue = rangeRef as! AXValue
        var range = CFRange()
        guard AXValueGetValue(rangeValue, .cfRange, &range),
              range.length > 0,
              range.length <= maxRangeLength else {
            return nil
        }

        var strRef: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            focused,
            kAXStringForRangeParameterizedAttribute as CFString,
            rangeValue,
            &strRef
        ) == .success,
              let raw = strRef as? String else {
            return nil
        }
        return SelectionContext.clipped(raw, appName: appName)
    }

    private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success else {
            return nil
        }
        return raw as? String
    }

    private final class ResumeOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<SelectedTextSnapshot?, Never>?

        init(continuation: CheckedContinuation<SelectedTextSnapshot?, Never>) {
            self.continuation = continuation
        }

        func finish(_ snapshot: SelectedTextSnapshot?) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: snapshot)
        }
    }
}
