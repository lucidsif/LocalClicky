//
//  InputInterlock.swift
//  LocalBrainKit
//
//  When a run stops because the user took over. The agent never moves the real
//  cursor, so any real mouse travel is the user's. Keys the agent posts itself
//  carry a tag in their event user data and are ignored.
//

import CoreGraphics
import Foundation

/// Configurable sensitivity presets for the mouse-movement human-takeover interlock.
public enum InterlockSensitivity: String, CaseIterable, Codable, Sendable {
    case sensitive
    case standard
    case driftTolerant

    public var displayName: String {
        switch self {
        case .sensitive: return "Sensitive"
        case .standard: return "Standard"
        case .driftTolerant: return "Drift-Tolerant"
        }
    }

    /// Single-sample mouse travel (in points) that immediately stops a drive run.
    public var mouseMoveStopPoints: Double {
        switch self {
        case .sensitive: return 5
        case .standard: return 12
        case .driftTolerant: return 16
        }
    }

    /// Cumulative mouse travel cap (in points) across small drift samples before stopping.
    public var cumulativeDriftCapPoints: Double {
        switch self {
        case .sensitive: return 12
        case .standard: return 24
        case .driftTolerant: return 64
        }
    }
}

public enum InputInterlock {
    /// Stamped on every key event the agent posts ("LCLK").
    public static let agentEventTag: Int64 = 0x4C434C4B
    /// Mouse travel (in points) that counts as the user moving the mouse.
    public static let mouseMoveStopPoints: Double = 12

    public static func shouldStop(mouseTravel: Double) -> Bool {
        mouseTravel >= mouseMoveStopPoints
    }

    public static func shouldStop(mouseTravel: Double, sensitivity: InterlockSensitivity) -> Bool {
        mouseTravel >= sensitivity.mouseMoveStopPoints
    }

    public static func shouldStop(
        stepTravel: Double,
        cumulativeTravel: Double,
        sensitivity: InterlockSensitivity
    ) -> Bool {
        stepTravel >= sensitivity.mouseMoveStopPoints
            || cumulativeTravel >= sensitivity.cumulativeDriftCapPoints
    }

    public static func shouldStop(keyDownWithUserData userData: Int64) -> Bool {
        userData != agentEventTag
    }

    /// Owner decision: in the foreground a key pressed with Control and Option held (the VoiceOver
    /// keys) does not stop a run. Set this to true and every user key stops it.
    public static let voiceOverKeysStopForegroundRun = false

    /// The same, for a key press that also tells which modifier keys were held (CGEventFlags raw value).
    public static func shouldStop(keyDownWithUserData userData: Int64, modifierFlagsRawValue flags: UInt64) -> Bool {
        guard shouldStop(keyDownWithUserData: userData) else { return false }
        let voiceOverKeys = CGEventFlags.maskControl.rawValue | CGEventFlags.maskAlternate.rawValue
        return voiceOverKeysStopForegroundRun || flags & voiceOverKeys != voiceOverKeys
    }
}
