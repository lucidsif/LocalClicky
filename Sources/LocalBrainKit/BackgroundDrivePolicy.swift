//
//  BackgroundDrivePolicy.swift
//  LocalBrainKit
//
//  Pure-Swift capability classification, read-only account-security guards,
//  and background pointer/scrollbar geometry helpers for non-intrusive
//  Background-Window Drive.
//

import CoreGraphics
import Foundation

/// Execution strategy for driving a target application window.
public enum BackgroundDriveCapability: Equatable, Sendable {
    /// Native AppKit / SwiftUI / Mac Catalyst window that supports off-focus
    /// single-window capture and background pointer/AX/keyboard injection.
    case backgroundNative
    /// Requires foreground activation and HID event synthesis.
    case foregroundRequired(reason: String)
    /// App enforces account-security protections against synthesized input;
    /// read-only observation & OCR only.
    case readOnlyGuarded(reason: String)
}

/// Pure classification policy deciding when Background-Window Drive is safe,
/// when foreground Drive is required, and when synthesized input must be refused.
public enum BackgroundDrivePolicy {
    /// Account-security guarded bundle identifiers (e.g., Mac WeChat 4.x logs out
    /// accounts when synthesized keyboard or pointer input is detected).
    public static let readOnlyGuardedBundleIDs: Set<String> = [
        "com.tencent.xinwechat",
    ]

    /// Lowercased application names matching account-security guarded apps.
    public static let readOnlyGuardedAppNames: Set<String> = [
        "wechat",
        "weixin",
        "微信",
    ]

    /// Browser bundle identifiers / prefixes that require foreground/AX Drive
    /// for arbitrary clicks and typing.
    public static let browserBundleIDs: Set<String> = [
        "com.google.chrome",
        "com.apple.safari",
        "com.apple.safaritechnologypreview",
        "company.thebrowser.browser",
        "org.mozilla.firefox",
        "org.mozilla.firefoxdeveloperedition",
        "org.mozilla.nightly",
        "com.brave.browser",
        "com.microsoft.edgemac",
        "app.zen-browser.zen",
        "io.github.zen-browser.zen",
        "com.vivaldi.vivaldi",
        "com.operasoftware.opera",
        "com.operasoftware.operagx",
        "org.chromium.chromium",
        "com.kagi.kagimacos",
    ]

    private static let browserBundlePrefixes: [String] = [
        "com.google.chrome.",
        "com.apple.safari",
        "company.thebrowser.browser.",
        "org.mozilla.firefox",
        "com.brave.browser.",
        "com.microsoft.edgemac.",
        "app.zen-browser.zen",
        "com.vivaldi.vivaldi.",
        "com.operasoftware.opera",
        "org.chromium.chromium.",
        "com.kagi.kagimacos",
    ]

    /// True when the app protects user sessions against synthesized input and must
    /// remain strictly read-only.
    public static func isReadOnlyGuarded(bundleID: String?, appName: String?) -> Bool {
        if let bundleID = normalizedIdentifier(bundleID) {
            if readOnlyGuardedBundleIDs.contains(bundleID)
                || readOnlyGuardedBundleIDs.contains(where: { bundleID.hasPrefix($0 + ".") })
            {
                return true
            }
        }
        if var name = normalizedIdentifier(appName) {
            if name.hasSuffix(".app") {
                name.removeLast(4)
                name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if readOnlyGuardedAppNames.contains(name) {
                return true
            }
        }
        return false
    }

    /// True when `bundleID` belongs to a web browser that routes arbitrary
    /// clicks/typing through foreground or AX browser Drive.
    public static func isBrowser(bundleID: String?) -> Bool {
        guard let normalized = normalizedIdentifier(bundleID) else { return false }
        if browserBundleIDs.contains(normalized) {
            return true
        }
        return browserBundlePrefixes.contains(where: { normalized.hasPrefix($0) })
    }

    /// Classifies how a target app/action should be driven.
    public static func classify(
        bundleID: String?,
        appName: String?,
        isElectronBundle: Bool = false,
        isCanvasOrDragAction: Bool = false
    ) -> BackgroundDriveCapability {
        if isReadOnlyGuarded(bundleID: bundleID, appName: appName) {
            return .readOnlyGuarded(
                reason: "This app blocks synthesized input to protect your session; read-only observation only."
            )
        }
        if isCanvasOrDragAction {
            return .foregroundRequired(
                reason: "Canvas and drag actions require foreground HID mouse events."
            )
        }
        if isElectronBundle {
            return .foregroundRequired(
                reason: "Electron/CEF windows require foreground input."
            )
        }
        if isBrowser(bundleID: bundleID) {
            return .foregroundRequired(
                reason: "Browser windows use foreground/AX Drive."
            )
        }
        return .backgroundNative
    }

    private static func normalizedIdentifier(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty
        else {
            return nil
        }
        return trimmed.lowercased()
    }
}

/// Pure coordinate and scrollbar math for background window event injection.
public enum BackgroundPointerGeometry {
    /// Converts a Core Graphics global top-left point into window-local top-left
    /// coordinates when the point lies within `0...width` and `0...height`.
    public static func globalToWindowLocal(globalCGPoint: CGPoint, windowFrameCG: CGRect) -> CGPoint? {
        guard windowFrameCG.width > 0,
              windowFrameCG.height > 0,
              globalCGPoint.x.isFinite,
              globalCGPoint.y.isFinite,
              windowFrameCG.origin.x.isFinite,
              windowFrameCG.origin.y.isFinite
        else {
            return nil
        }
        let localX = globalCGPoint.x - windowFrameCG.origin.x
        let localY = globalCGPoint.y - windowFrameCG.origin.y
        guard localX >= 0, localX <= windowFrameCG.width,
              localY >= 0, localY <= windowFrameCG.height
        else {
            return nil
        }
        return CGPoint(x: localX, y: localY)
    }

    /// Compensates AppKit's foreign-window `windowLocation.y` flip so
    /// `NSEvent.mouseEvent` -> `.cgEvent` -> `.postToPid` lands on the exact pixel.
    public static func compensatedNSEventLocation(
        localTopLeft: CGPoint,
        primaryScreenHeight: CGFloat
    ) -> CGPoint {
        CGPoint(x: localTopLeft.x, y: primaryScreenHeight - localTopLeft.y)
    }

    /// Computes the next normalized `AXScrollBar` `AXValue` (`0.0...1.0`) for
    /// a directional scroll step of `pages`.
    public static func nextScrollBarValue(
        current: Double,
        direction: ScrollDirection,
        pages: Double
    ) -> Double {
        let safeCurrent = current.isFinite ? current : 0.0
        let safePages = pages.isFinite ? pages : 1.0
        let step = max(0.05, min(0.95, 0.25 * max(0.2, safePages)))
        let delta: Double
        switch direction {
        case .down, .right:
            delta = step
        case .up, .left:
            delta = -step
        }
        return max(0.0, min(1.0, safeCurrent + delta))
    }
}
