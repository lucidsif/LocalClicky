//
//  AdaptiveCapturePolicy.swift
//  LocalBrainKit
//
//  Adaptive screenshot resolution (1024px routine / 1280px detail & retry) and
//  static-screen observation reuse keys so Drive turns cut VLM vision patch tokens
//  nearly in half without sacrificing accuracy on dense or low-AX surfaces.
//

import Foundation

public enum AdaptiveCapturePolicy {
    /// Routine AX-indexed Drive step long-edge cap (~2x fewer vision patch tokens than 1440px).
    public static let routineDriveEdge = 1024
    /// Escalated long-edge cap for low-AX screens, retries, unchanged-screen recoveries, or detail turns.
    public static let detailDriveEdge = 1280
    /// Minimum interactive AX elements before a screen is treated as sparse/canvas-like.
    public static let minHealthyAXElements = 3

    /// Computes the effective `maxLongEdge` (in pixels, or `nil` for unscaled) for a capture turn.
    public static func effectiveLongEdge(
        userCap: Int?,
        stepNumber: Int,
        knownElementCount: Int? = nil,
        previousStepHadRetryOrNoChange: Bool = false,
        isDetailOrPointingTurn: Bool = false
    ) -> Int? {
        let isSparseAX: Bool
        if let count = knownElementCount {
            isSparseAX = count < minHealthyAXElements
        } else {
            isSparseAX = false
        }

        let needsDetail = isDetailOrPointingTurn || previousStepHadRetryOrNoChange || isSparseAX
        let desired = needsDetail ? detailDriveEdge : routineDriveEdge

        if let cap = userCap, cap > 0 {
            return min(cap, desired)
        }
        return needsDetail ? nil : routineDriveEdge
    }
}

/// Identifies a static observation state so redundant ANE icon detection or post-capture
/// indexing can be skipped when neither the window pixels nor the AX tree changed.
public struct StaticScreenReuseKey: Equatable, Sendable {
    public let pid: Int32
    public let bundleID: String
    public let frameHash: UInt32
    public let axSignature: String

    public init(pid: Int32, bundleID: String, frameHash: UInt32, axSignature: String) {
        self.pid = pid
        self.bundleID = bundleID
        self.frameHash = frameHash
        self.axSignature = axSignature
    }

    public func matches(_ other: StaticScreenReuseKey?) -> Bool {
        guard let other,
              pid > 0,
              frameHash != 0,
              !axSignature.isEmpty else {
            return false
        }
        return self == other
    }
}
