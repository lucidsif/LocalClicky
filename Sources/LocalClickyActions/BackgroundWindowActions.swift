//
//  BackgroundWindowActions.swift
//  LocalClickyActions
//
//  Non-intrusive pure-Accessibility & ScreenCaptureKit primitives for Background-Window
//  Drive: window/Electron resolution, _AXUIElementGetWindow tree hit-testing &
//  AXScrollArea scrolling, AXSelectedTextAttribute text insertion, and TTL-cached
//  single-window ScreenCaptureKit capture. Zero synthetic key or mouse events.
//

import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import LocalBrainKit
import ScreenCaptureKit

@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: inout CGWindowID) -> AXError

/// Mouse button supported by background pointer injection.
public enum BackgroundMouseButton: String, Equatable, Sendable {
    case left
    case right
}

/// Outcome of a background window drive primitive.
public enum BackgroundActionResult: Equatable, Sendable {
    /// Accessibility write completed and succeeded (e.g., scrollbar value or AXSelectedText).
    case confirmed
    /// Synthetic event or AX action was dispatched; caller should verify via settle/capture.
    case unverifiable
    /// Target window/control cannot execute in background and needs foreground fallback.
    case needsFocus(String)
    /// Refused upfront by a safety gate (e.g., WeChat read-only guard or secure text field).
    case refused(String)
}

/// Resolves target windows, Electron/CEF framework presence, and read-only safety guards.
public enum BackgroundWindowResolver {
    private struct ElectronCacheKey: Hashable {
        let pid: pid_t
        let startSec: Int64
        let startUsec: Int32
        let bundlePath: String
    }

    private final class ElectronCache: @unchecked Sendable {
        private let lock = NSLock()
        private var entries: [ElectronCacheKey: Bool] = [:]

        func value(for key: ElectronCacheKey) -> Bool? {
            lock.lock(); defer { lock.unlock() }
            return entries[key]
        }

        func store(_ value: Bool, for key: ElectronCacheKey) {
            lock.lock(); defer { lock.unlock() }
            if entries.count > 256 {
                entries.removeAll(keepingCapacity: true)
            }
            entries[key] = value
        }
    }

    private static let electronCache = ElectronCache()
    private static let minimumPrimaryWindowDimension: CGFloat = 40

    /// True when the running process embeds `Electron Framework.framework` or
    /// `Chromium Embedded Framework.framework` inside `Contents/Frameworks/`.
    public static func isElectronApplication(pid: pid_t) -> Bool {
        guard pid > 0,
              let bundleURL = NSRunningApplication(processIdentifier: pid)?.bundleURL
        else {
            return false
        }
        let identity = AXElectronEnabler.processIdentity(for: pid)
        let key = ElectronCacheKey(
            pid: pid,
            startSec: identity?.startSec ?? 0,
            startUsec: identity?.startUsec ?? 0,
            bundlePath: bundleURL.path
        )
        if let cached = electronCache.value(for: key) {
            return cached
        }

        let frameworksDir = bundleURL
            .appendingPathComponent("Contents", isDirectory: true)
            .appendingPathComponent("Frameworks", isDirectory: true)
        let electronFramework = frameworksDir.appendingPathComponent("Electron Framework.framework", isDirectory: true)
        let cefFramework = frameworksDir.appendingPathComponent("Chromium Embedded Framework.framework", isDirectory: true)
        let detected = FileManager.default.fileExists(atPath: electronFramework.path)
            || FileManager.default.fileExists(atPath: cefFramework.path)

        electronCache.store(detected, for: key)
        return detected
    }

    /// True when `pid` belongs to an account-security guarded app (e.g., WeChat).
    public static func isReadOnlyGuarded(pid: pid_t) -> Bool {
        guard pid > 0 else { return false }
        let running = NSRunningApplication(processIdentifier: pid)
        return BackgroundDrivePolicy.isReadOnlyGuarded(
            bundleID: running?.bundleIdentifier,
            appName: running?.localizedName
        )
    }

    /// Resolves the frontmost layer-0 window ID and Core Graphics bounds for `pid`,
    /// preferring on-screen windows and falling back to `.optionAll` if occluded.
    public static func primaryWindowInfo(pid: pid_t) -> (windowID: CGWindowID, frameCG: CGRect)? {
        guard pid > 0 else { return nil }
        if let onScreen = findWindow(
            pid: pid,
            targetWindowID: nil,
            minimumDimension: minimumPrimaryWindowDimension,
            options: [.optionOnScreenOnly, .excludeDesktopElements]
        ) {
            return onScreen
        }
        return findWindow(
            pid: pid,
            targetWindowID: nil,
            minimumDimension: minimumPrimaryWindowDimension,
            options: [.optionAll, .excludeDesktopElements]
        )
    }

    /// Resolves live Core Graphics bounds for a specific `windowID` belonging to `pid`.
    public static func windowInfo(pid: pid_t, windowID: CGWindowID) -> (windowID: CGWindowID, frameCG: CGRect)? {
        guard pid > 0, windowID != kCGNullWindowID else { return nil }
        if let onScreen = findWindow(
            pid: pid,
            targetWindowID: windowID,
            minimumDimension: 1,
            options: [.optionOnScreenOnly, .excludeDesktopElements]
        ) {
            return onScreen
        }
        return findWindow(
            pid: pid,
            targetWindowID: windowID,
            minimumDimension: 1,
            options: [.optionAll, .excludeDesktopElements]
        )
    }

    private static func findWindow(
        pid: pid_t,
        targetWindowID: CGWindowID?,
        minimumDimension: CGFloat,
        options: CGWindowListOption
    ) -> (windowID: CGWindowID, frameCG: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in list {
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (info[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let windowNumber = info[kCGWindowNumber as String] as? NSNumber,
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else {
                continue
            }
            let winID = CGWindowID(windowNumber.uint32Value)
            if let targetWindowID, winID != targetWindowID {
                continue
            }
            guard bounds.width >= minimumDimension, bounds.height >= minimumDimension else {
                continue
            }
            return (windowID: winID, frameCG: bounds)
        }
        return nil
    }
}

/// Scrolls background windows via Accessibility (`AXScrollArea` scrollbars and page actions).
public enum BackgroundWindowScroll {
    private static let messagingTimeoutSeconds: Float = 0.4
    private static let bfsMaxNodes = 300
    private static let bfsMaxDepth = 16
    private static let bfsDeadlineSeconds: TimeInterval = 0.65
    private static let bfsMaxChildrenPerNode = 45
    private static let maxAncestorWalk = 14

    private struct BFSNode {
        let element: AXUIElement
        let role: String?
        let frame: CGRect
        let depth: Int
        let parentIndex: Int?
    }

    public static func scrollAX(
        at globalCGPoint: CGPoint,
        pid: pid_t,
        windowID: CGWindowID,
        direction: ScrollDirection,
        pages: Double = 1.0
    ) -> BackgroundActionResult {
        if BackgroundWindowResolver.isReadOnlyGuarded(pid: pid) {
            return .refused("This app blocks synthesized input to protect your session; read-only observation only.")
        }
        guard pid > 0, AXIsProcessTrusted() else {
            return .needsFocus("Accessibility permission is required for background scroll.")
        }

        guard let targetWindow = resolveAXWindow(pid: pid, windowID: windowID) else {
            return .needsFocus("No matching AXWindow found for background scroll.")
        }

        let cache = AXSnapshotReadCache(perElementTimeoutSeconds: messagingTimeoutSeconds)
        let deadline = Date().addingTimeInterval(bfsDeadlineSeconds)

        let rootAttrs = cache.attributes(for: targetWindow)
        var visited: [BFSNode] = [
            BFSNode(
                element: targetWindow,
                role: rootAttrs.role,
                frame: rootAttrs.frame,
                depth: 0,
                parentIndex: nil
            ),
        ]

        var queueIndex = 0
        var bestMatchIndex = 0
        var bestMatchDepth = -1
        var bestMatchArea = CGFloat.greatestFiniteMagnitude

        while queueIndex < visited.count,
              visited.count < bfsMaxNodes,
              Date() < deadline
        {
            let current = visited[queueIndex]
            let currentIndex = queueIndex
            queueIndex += 1

            let attrs = (currentIndex == 0) ? rootAttrs : cache.attributes(for: current.element)
            let frame = attrs.frame
            let containsPoint = frame.width > 0 && frame.height > 0 && frame.contains(globalCGPoint)

            if containsPoint {
                let area = frame.width * frame.height
                if current.depth > bestMatchDepth || (current.depth == bestMatchDepth && area < bestMatchArea) {
                    bestMatchDepth = current.depth
                    bestMatchArea = area
                    bestMatchIndex = currentIndex
                }
            }

            let shouldExpand = current.depth < bfsMaxDepth
                && (current.depth == 0 || frame == .zero || containsPoint)
            guard shouldExpand else { continue }

            let children = attrs.children.isEmpty ? attrs.visibleChildren : attrs.children
            for child in children.prefix(bfsMaxChildrenPerNode) {
                guard visited.count < bfsMaxNodes, Date() < deadline else { break }
                let childAttrs = cache.attributes(for: child)
                if childAttrs.isSecure { continue }
                visited.append(
                    BFSNode(
                        element: child,
                        role: childAttrs.role,
                        frame: childAttrs.frame,
                        depth: current.depth + 1,
                        parentIndex: currentIndex
                    )
                )
            }
        }

        guard let scrollArea = findScrollArea(from: bestMatchIndex, in: visited, cache: cache) else {
            return .needsFocus("No scrollable AXScrollArea found for background scroll.")
        }

        if applyScrollBarValue(on: scrollArea, direction: direction, pages: pages) {
            return .confirmed
        }

        if performPageScrollAction(on: scrollArea, direction: direction) {
            return .unverifiable
        }

        return .needsFocus("No scrollable AXScrollArea found for background scroll.")
    }

    private static func resolveAXWindow(pid: pid_t, windowID: CGWindowID) -> AXUIElement? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeoutSeconds)

        let windows = AXBackend.elements(app, kAXWindowsAttribute)
        if windowID != kCGNullWindowID {
            for win in windows {
                AXUIElementSetMessagingTimeout(win, messagingTimeoutSeconds)
                var axWindowID: CGWindowID = kCGNullWindowID
                if _AXUIElementGetWindow(win, &axWindowID) == .success, axWindowID == windowID {
                    return win
                }
            }
        }

        return AXBackend.element(app, kAXFocusedWindowAttribute)
            ?? AXBackend.element(app, kAXMainWindowAttribute)
            ?? windows.first
    }

    private static func findScrollArea(
        from hitIndex: Int,
        in visited: [BFSNode],
        cache: AXSnapshotReadCache
    ) -> AXUIElement? {
        var cursor: Int? = hitIndex
        var steps = 0
        while let idx = cursor, steps <= maxAncestorWalk {
            let node = visited[idx]
            if node.role == "AXScrollArea" {
                return node.element
            }
            cursor = node.parentIndex
            steps += 1
        }

        // Fallback via live AXParent if the matched node was near root or parent chain differed.
        var current: AXUIElement? = visited[hitIndex].element
        for _ in 0..<maxAncestorWalk {
            guard let element = current else { break }
            let attrs = cache.attributes(for: element)
            if attrs.role == "AXScrollArea" {
                return element
            }
            AXUIElementSetMessagingTimeout(element, messagingTimeoutSeconds)
            current = AXBackend.element(element, kAXParentAttribute)
        }
        return nil
    }

    private static func applyScrollBarValue(
        on scrollArea: AXUIElement,
        direction: ScrollDirection,
        pages: Double
    ) -> Bool {
        AXUIElementSetMessagingTimeout(scrollArea, messagingTimeoutSeconds)
        let barAttribute: String = switch direction {
        case .up, .down:
            kAXVerticalScrollBarAttribute
        case .left, .right:
            kAXHorizontalScrollBarAttribute
        }
        guard let scrollBar = AXBackend.element(scrollArea, barAttribute) else {
            return false
        }
        AXUIElementSetMessagingTimeout(scrollBar, messagingTimeoutSeconds)

        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(scrollBar, kAXValueAttribute as CFString, &settable) == .success,
              settable.boolValue
        else {
            return false
        }

        var rawValue: CFTypeRef?
        let currentValue: Double
        if AXUIElementCopyAttributeValue(scrollBar, kAXValueAttribute as CFString, &rawValue) == .success,
           let number = rawValue as? NSNumber
        {
            currentValue = number.doubleValue
        } else {
            currentValue = 0.0
        }

        let nextValue = BackgroundPointerGeometry.nextScrollBarValue(
            current: currentValue,
            direction: direction,
            pages: pages
        )
        return AXUIElementSetAttributeValue(
            scrollBar,
            kAXValueAttribute as CFString,
            NSNumber(value: nextValue)
        ) == .success
    }

    private static func performPageScrollAction(
        on scrollArea: AXUIElement,
        direction: ScrollDirection
    ) -> Bool {
        AXUIElementSetMessagingTimeout(scrollArea, messagingTimeoutSeconds)
        let actionName: String = switch direction {
        case .up:
            "AXScrollUpByPage"
        case .down:
            "AXScrollDownByPage"
        case .left:
            "AXScrollLeftByPage"
        case .right:
            "AXScrollRightByPage"
        }
        return AXUIElementPerformAction(scrollArea, actionName as CFString) == .success
    }
}

/// Inserts text into focused native Accessibility text controls via `kAXSelectedTextAttribute`.
public enum BackgroundWindowAXText {
    private static let messagingTimeoutSeconds: Float = 0.4

    public static func typeSelectedText(
        _ text: String,
        pid: pid_t
    ) -> BackgroundActionResult {
        if BackgroundWindowResolver.isReadOnlyGuarded(pid: pid) {
            return .refused("This app blocks synthesized input to protect your session; read-only observation only.")
        }
        guard pid > 0, AXIsProcessTrusted() else {
            return .needsFocus("Accessibility permission is required for background AX text insertion.")
        }
        guard !text.isEmpty else {
            return .confirmed
        }

        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeoutSeconds)
        guard let focused = AXBackend.element(app, kAXFocusedUIElementAttribute) else {
            return .needsFocus("No focused Accessibility element available.")
        }
        AXUIElementSetMessagingTimeout(focused, messagingTimeoutSeconds)
        let role = AXBackend.string(focused, kAXRoleAttribute)
        let subrole = AXBackend.string(focused, kAXSubroleAttribute)
        if AXSecureFieldGate.isSecureTextField(role: role, subrole: subrole) {
            return .refused("that field is secure.")
        }

        if role == "AXTextArea" || role == "AXTextField" {
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(
                focused,
                kAXSelectedTextAttribute as CFString,
                &settable
            ) == .success, settable.boolValue {
                if AXUIElementSetAttributeValue(
                    focused,
                    kAXSelectedTextAttribute as CFString,
                    text as CFTypeRef
                ) == .success {
                    return .confirmed
                }
            }
        }
        return .needsFocus("Focused element does not support kAXSelectedTextAttribute.")
    }

    /// Bounded read-only snapshot of window title plus non-secure static text, headings,
    /// sheets, dialogs, and progress/busy indicators for inline `wait_ax_contains` /
    /// `wait_ax_absent` predicates. Strictly skips secure fields via `AXSecureFieldGate`.
    public static func visibleWindowTextSnapshot(
        pid: pid_t,
        budget: TimeInterval = 0.25
    ) -> String {
        guard pid > 0, AXIsProcessTrusted() else { return "" }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, messagingTimeoutSeconds)
        let deadline = ProcessInfo.processInfo.systemUptime + max(0.05, min(budget, 1.0))

        var roots: [AXUIElement] = []
        if let focusedWin = AXBackend.element(app, kAXFocusedWindowAttribute) {
            roots.append(focusedWin)
        }
        if let mainWin = AXBackend.element(app, kAXMainWindowAttribute),
           !roots.contains(where: { CFEqual($0, mainWin) }) {
            roots.append(mainWin)
        }
        guard !roots.isEmpty else { return "" }

        let textRoles: Set<String> = [
            "AXWindow", "AXSheet", "AXDialog", "AXStaticText",
            "AXHeading", "AXBusyIndicator", "AXProgressIndicator",
        ]
        var snippets: [String] = []
        var seen: Set<String> = []
        var queue: [(AXUIElement, Int)] = roots.map { ($0, 0) }
        var index = 0
        var visited = 0
        let maxNodes = 220
        let maxDepth = 12
        let maxChildrenPerNode = 45

        func record(_ raw: String?) {
            guard let raw else { return }
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= 240 else { return }
            if seen.insert(trimmed.lowercased()).inserted {
                snippets.append(trimmed)
            }
        }

        let cache = AXSnapshotReadCache(perElementTimeoutSeconds: 0.2)
        while index < queue.count,
              visited < maxNodes,
              ProcessInfo.processInfo.systemUptime < deadline {
            let (node, depth) = queue[index]
            index += 1
            visited += 1

            let attrs = cache.attributes(for: node)
            if attrs.isSecure {
                continue
            }
            let role = attrs.role ?? ""
            if textRoles.contains(role) {
                record(attrs.title)
                record(attrs.description)
                if AXSecureFieldGate.allowsValueRead(role: attrs.role, subrole: attrs.subrole) {
                    record(AXBackend.string(node, kAXValueAttribute))
                }
            }

            if depth < maxDepth {
                let kids = attrs.children.isEmpty ? attrs.visibleChildren : attrs.children
                for child in kids.prefix(maxChildrenPerNode) {
                    queue.append((child, depth + 1))
                }
            }
        }

        return snippets.joined(separator: "\n")
    }
}

/// Pure, deterministic TTL table keyed by `CGWindowID` for unit-testing cache hits,
/// expiration, and explicit invalidation without touching ScreenCaptureKit.
public struct WindowCacheTTLTable<Value: Sendable>: Sendable {
    private struct Entry: Sendable {
        let value: Value
        let cachedAt: TimeInterval
    }

    public let ttlSeconds: TimeInterval
    private var entries: [CGWindowID: Entry] = [:]

    public init(ttlSeconds: TimeInterval = 30.0) {
        self.ttlSeconds = max(0, ttlSeconds)
    }

    public var count: Int { entries.count }

    public mutating func get(windowID: CGWindowID, now: TimeInterval) -> Value? {
        guard let entry = entries[windowID] else { return nil }
        if now < entry.cachedAt || (now - entry.cachedAt) >= ttlSeconds {
            entries.removeValue(forKey: windowID)
            return nil
        }
        return entry.value
    }

    public mutating func set(_ value: Value, for windowID: CGWindowID, now: TimeInterval) {
        entries[windowID] = Entry(value: value, cachedAt: now)
    }

    public mutating func invalidate(windowID: CGWindowID) {
        entries.removeValue(forKey: windowID)
    }

    public mutating func invalidateAll() {
        entries.removeAll()
    }
}

/// Caches `SCWindow` lookups for `30 s` to eliminate the ~`130 ms` `SCShareableContent`
/// enumeration cost while always reading fresh window bounds via `CGWindowListCopyWindowInfo`.
public actor BackgroundWindowCaptureCache {
    private struct CachedSCWindow: @unchecked Sendable {
        let window: SCWindow
    }

    public enum CaptureError: Error, LocalizedError, Sendable {
        case windowNotFound(pid_t)
        case shareableWindowNotFound(CGWindowID)

        public var errorDescription: String? {
            switch self {
            case .windowNotFound(let pid):
                return "No capturable layer-0 window found for PID \(pid)."
            case .shareableWindowNotFound(let windowID):
                return "ScreenCaptureKit could not find window ID \(windowID)."
            }
        }
    }

    public static let shared = BackgroundWindowCaptureCache()
    public nonisolated let ttlSeconds: TimeInterval
    private var cache: WindowCacheTTLTable<CachedSCWindow>

    public init(ttlSeconds: TimeInterval = 30.0) {
        self.ttlSeconds = max(0, ttlSeconds)
        self.cache = WindowCacheTTLTable<CachedSCWindow>(ttlSeconds: ttlSeconds)
    }

    public func invalidateAll() {
        cache.invalidateAll()
    }

    public func invalidate(windowID: CGWindowID) {
        cache.invalidate(windowID: windowID)
    }

    public func captureSingleWindow(
        pid: pid_t,
        windowID: CGWindowID? = nil,
        maxLongEdge: Int? = nil
    ) async throws -> (cgImage: CGImage, windowID: CGWindowID, windowFrameCG: CGRect) {
        let resolvedInfo: (windowID: CGWindowID, frameCG: CGRect)
        if let explicitID = windowID, explicitID != kCGNullWindowID {
            if let live = BackgroundWindowResolver.windowInfo(pid: pid, windowID: explicitID) {
                resolvedInfo = live
            } else if let primary = BackgroundWindowResolver.primaryWindowInfo(pid: pid) {
                resolvedInfo = primary
            } else {
                throw CaptureError.windowNotFound(pid)
            }
        } else if let primary = BackgroundWindowResolver.primaryWindowInfo(pid: pid) {
            resolvedInfo = primary
        } else {
            throw CaptureError.windowNotFound(pid)
        }

        let targetWindowID = resolvedInfo.windowID
        let frameCG = resolvedInfo.frameCG

        let scWindow = try await resolveSCWindow(windowID: targetWindowID)
        let config = makeStreamConfiguration(frameCG: frameCG, maxLongEdge: maxLongEdge)

        do {
            let image = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: scWindow),
                configuration: config
            )
            return (cgImage: image, windowID: targetWindowID, windowFrameCG: frameCG)
        } catch {
            // Invalidate stale cached SCWindow, re-resolve live window/bounds, and perform 1 fresh capture retry.
            cache.invalidate(windowID: targetWindowID)
            let retryInfo: (windowID: CGWindowID, frameCG: CGRect)
            if let explicitID = windowID, explicitID != kCGNullWindowID {
                if let live = BackgroundWindowResolver.windowInfo(pid: pid, windowID: explicitID) {
                    retryInfo = live
                } else if let primary = BackgroundWindowResolver.primaryWindowInfo(pid: pid) {
                    retryInfo = primary
                } else {
                    throw CaptureError.windowNotFound(pid)
                }
            } else if let primary = BackgroundWindowResolver.primaryWindowInfo(pid: pid) {
                retryInfo = primary
            } else {
                throw CaptureError.windowNotFound(pid)
            }
            cache.invalidate(windowID: retryInfo.windowID)
            let refreshedWindow = try await resolveSCWindow(windowID: retryInfo.windowID)
            let retryConfig = makeStreamConfiguration(frameCG: retryInfo.frameCG, maxLongEdge: maxLongEdge)
            let retryImage = try await SCScreenshotManager.captureImage(
                contentFilter: SCContentFilter(desktopIndependentWindow: refreshedWindow),
                configuration: retryConfig
            )
            return (cgImage: retryImage, windowID: retryInfo.windowID, windowFrameCG: retryInfo.frameCG)
        }
    }

    private func resolveSCWindow(windowID: CGWindowID) async throws -> SCWindow {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = cache.get(windowID: windowID, now: now) {
            return cached.window
        }

        let content = try await SCShareableContent.excludingDesktopWindows(
            false,
            onScreenWindowsOnly: false
        )
        let refreshTime = ProcessInfo.processInfo.systemUptime
        for window in content.windows where window.windowID != kCGNullWindowID {
            cache.set(CachedSCWindow(window: window), for: window.windowID, now: refreshTime)
        }

        guard let matched = content.windows.first(where: { $0.windowID == windowID }) else {
            throw CaptureError.shareableWindowNotFound(windowID)
        }
        return matched
    }

    private func makeStreamConfiguration(frameCG: CGRect, maxLongEdge: Int?) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.showsCursor = false
        config.capturesAudio = false
        config.ignoreShadowsSingleWindow = true

        let scale = backingScaleFactor(for: frameCG)
        let rawWidth = max(1.0, frameCG.width * scale)
        let rawHeight = max(1.0, frameCG.height * scale)

        if let maxLongEdge, maxLongEdge > 0 {
            let longEdge = max(rawWidth, rawHeight)
            if longEdge > CGFloat(maxLongEdge) {
                let factor = CGFloat(maxLongEdge) / longEdge
                config.width = max(1, Int((rawWidth * factor).rounded()))
                config.height = max(1, Int((rawHeight * factor).rounded()))
                return config
            }
        }

        config.width = max(1, Int(rawWidth.rounded()))
        config.height = max(1, Int(rawHeight.rounded()))
        return config
    }

    private func backingScaleFactor(for frameCG: CGRect) -> CGFloat {
        var displayID = CGMainDisplayID()
        var displayCount: UInt32 = 0
        if CGGetDisplaysWithRect(frameCG, 1, &displayID, &displayCount) == .success,
           displayCount > 0,
           let mode = CGDisplayCopyDisplayMode(displayID),
           mode.width > 0
        {
            return max(1.0, CGFloat(mode.pixelWidth) / CGFloat(mode.width))
        }
        if let mainMode = CGDisplayCopyDisplayMode(CGMainDisplayID()), mainMode.width > 0 {
            return max(1.0, CGFloat(mainMode.pixelWidth) / CGFloat(mainMode.width))
        }
        return 2.0
    }
}
