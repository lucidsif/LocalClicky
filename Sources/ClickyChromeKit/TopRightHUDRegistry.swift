//
//  TopRightHUDRegistry.swift
//  ClickyChromeKit
//
//  Shared multi-monitor HUD margin clamping (`AgentCardMargins`) and top-right
//  vertical stack coordinator (`TopRightHUDRegistry`) so floating overlays never
//  collide across displays. Pure AppKit — zero privileged TCC APIs.
//

import AppKit
import Foundation
import LocalBrainKit

/// Safe screen margin and origin clamping helpers for floating macOS HUD panels.
public enum AgentCardMargins {
    public static let edgeMargin: CGFloat = 16

    /// Returns a visible frame on the requested screen (falling back to main/first).
    @MainActor
    public static func visibleFrame(for screen: NSScreen?) -> CGRect {
        (screen ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
    }

    /// Clamps a panel origin so a card of `size` remains fully within `visibleFrame`
    /// inset by `margin` across multi-monitor setups.
    public static func clampedOrigin(
        _ origin: CGPoint,
        size: CGSize,
        in visibleFrame: CGRect,
        margin: CGFloat = edgeMargin
    ) -> CGPoint {
        guard !visibleFrame.isEmpty else { return origin }
        let minX = visibleFrame.minX + margin
        let maxX = max(minX, visibleFrame.maxX - size.width - margin)
        let minY = visibleFrame.minY + margin
        let maxY = max(minY, visibleFrame.maxY - size.height - margin)
        return CGPoint(
            x: min(max(origin.x, minX), maxX),
            y: min(max(origin.y, minY), maxY)
        )
    }

    /// Returns a top-right frame for `size` inside `visibleFrame`, clamped to stay on screen.
    public static func safeFrame(
        size: CGSize,
        in visibleFrame: CGRect,
        margin: CGFloat = edgeMargin
    ) -> CGRect {
        let desired = CGPoint(
            x: visibleFrame.maxX - size.width - margin,
            y: visibleFrame.maxY - size.height - margin
        )
        return CGRect(
            origin: clampedOrigin(desired, size: size, in: visibleFrame, margin: margin),
            size: size
        )
    }

    /// Returns a clamped frame for the given `CardPlacement.Corner` inside `visibleFrame`.
    public static func safeFrame(
        for corner: CardPlacement.Corner,
        cardSize: CGSize,
        in visibleFrame: CGRect,
        margin: CGFloat = edgeMargin
    ) -> CGRect {
        let raw = CardPlacement.rect(for: corner, cardSize: cardSize, in: visibleFrame, margin: margin)
        return CGRect(
            origin: clampedOrigin(raw.origin, size: cardSize, in: visibleFrame, margin: margin),
            size: cardSize
        )
    }
}

/// Lightweight `@MainActor` registry tracking active top-right HUD heights so
/// stacked overlays (`LiveCompanionOverlayWindowController`,
/// `AdvocateOverlayWindowController`, and run/recap panels) never overlap each
/// other in the top-right corner.
@MainActor
public enum TopRightHUDRegistry {
    nonisolated public static let liveCompanionID = "liveCompanion"
    nonisolated public static let advocateID = "advocate"
    public static let stackGap: CGFloat = 12
    public static let maxReservedInset: CGFloat = 400
    public static let didChangeNotification = Notification.Name("LocalClicky.TopRightHUDRegistryDidChange")

    private static var reservedHeights: [String: CGFloat] = [:]

    public static func setReservedHeight(_ height: CGFloat, for id: String) {
        let clamped = max(0, ceil(height))
        let previous = reservedHeights[id] ?? 0
        if clamped <= 0 {
            guard reservedHeights.removeValue(forKey: id) != nil else { return }
        } else {
            guard abs(previous - clamped) > 0.5 else { return }
            reservedHeights[id] = clamped
        }
        NotificationCenter.default.post(
            name: didChangeNotification,
            object: nil,
            userInfo: ["id": id]
        )
    }

    public static func totalReservedTopInset(excluding id: String? = nil) -> CGFloat {
        let activeHeights = reservedHeights.compactMap { key, value -> CGFloat? in
            if let id, key == id { return nil }
            return value > 0 ? value : nil
        }
        guard !activeHeights.isEmpty else { return 0 }
        let total = activeHeights.reduce(0, +) + CGFloat(activeHeights.count) * stackGap
        return min(maxReservedInset, total)
    }
}
