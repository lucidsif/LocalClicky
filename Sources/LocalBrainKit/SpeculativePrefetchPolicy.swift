//
//  SpeculativePrefetchPolicy.swift
//  LocalBrainKit
//
//  Rules for speculative read-only Accessibility, browser host, and screenshot
//  prefetching started on push-to-talk key down and reused on Drive Step 1.
//

import Foundation

public enum SpeculativePrefetchPolicy: Sendable {
    /// Maximum age of a key-press prefetch that Drive Step 1 may reuse without
    /// re-capturing or re-walking Accessibility.
    public static let maxReuseAgeSeconds: Double = 3.0

    /// Bounded budget for the speculative read-only Accessibility tree walk.
    public static let axWalkBudgetSeconds: Double = 0.30

    /// Returns true only when Accessibility is granted and the frontmost app is
    /// identified and not on `RiskGate`'s blocked-app list.
    public static func shouldPrefetchAX(
        accessibilityGranted: Bool,
        frontBundleID: String,
        frontAppName: String = ""
    ) -> Bool {
        guard accessibilityGranted else { return false }
        let trimmedBundleID = frontBundleID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBundleID.isEmpty else { return false }
        return RiskGate.blockedAppReason(for: trimmedBundleID, appName: frontAppName) == nil
    }

    /// Returns true when a key-press prefetch is fresh, belongs to the same active
    /// process and bundle ID, and satisfies the turn's screenshot requirement.
    public static func shouldReuse(
        ageSeconds: Double,
        capturedPid: Int32,
        currentPid: Int32,
        capturedBundleID: String,
        currentBundleID: String,
        requiresCapture: Bool,
        hasCapture: Bool
    ) -> Bool {
        guard ageSeconds.isFinite, ageSeconds >= 0, ageSeconds <= maxReuseAgeSeconds else {
            return false
        }
        guard capturedPid > 0, capturedPid == currentPid else {
            return false
        }
        if !capturedBundleID.isEmpty,
           !currentBundleID.isEmpty,
           capturedBundleID.lowercased() != currentBundleID.lowercased() {
            return false
        }
        if requiresCapture && !hasCapture {
            return false
        }
        return true
    }
}
