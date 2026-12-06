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

public enum InputInterlock {
    /// Stamped on every key event the agent posts ("LCLK").
    public static let agentEventTag: Int64 = 0x4C434C4B
    /// Mouse travel (in points) that counts as the user moving the mouse.
    public static let mouseMoveStopPoints: Double = 12

    public static func shouldStop(mouseTravel: Double) -> Bool {
        mouseTravel >= mouseMoveStopPoints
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
