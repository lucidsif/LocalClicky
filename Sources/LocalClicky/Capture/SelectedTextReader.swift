//
//  SelectedTextReader.swift
//  LocalClicky
//
//  Strictly read-only helper that reads the currently highlighted text in the
//  frontmost application via macOS Accessibility under a tight 80 ms budget.
//  Never focuses, raises, activates, or posts synthetic events, and never
//  reads from secure text fields.
//

import AppKit
import ApplicationServices
import LocalBrainKit

enum SelectedTextReader {
    static let budgetSeconds: Double = 0.08
    private static let perCallTimeoutSeconds: Float = 0.04
    private static let maxRangeLength = 4000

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

        let role = string(focused, kAXRoleAttribute)
        let subrole = string(focused, kAXSubroleAttribute)
        if role == "AXSecureTextField" || subrole == kAXSecureTextFieldSubrole {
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
