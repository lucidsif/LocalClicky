//
//  LocalModels.swift
//  LocalBrainKit
//
//  Shared model configuration, role definitions, and context window sizing for
//  LocalClicky's three local engines: Studio Broker (default), T3 Pi, and T3 Maple.
//  All inference runs locally — nothing here ever touches a network service
//  outside of localhost or the configured local harness.
//

import Foundation

/// Shared defaults and context-window helpers across LocalClicky's local inference engines.
public enum LocalModels {
    /// Default inference backend when none is explicitly chosen.
    public static let defaultBackend = InferenceBackend.studioBroker

    /// Default context window when a single value is used across text and vision turns.
    public static let defaultContextWindow = 8192

    /// Per-role context windows: pure text turns keep a compact window for faster
    /// prefill, while vision turns keep a roomier window for screenshots + history.
    public static let textContextWindow = 4096
    public static let visionContextWindow = 8192

    /// Whether a vision model can plausibly return pixel coordinates for pointing.
    /// Excludes known non-grounding families (such as Moondream) so pointing turns
    /// do not ask a model for coordinates it cannot emit.
    public static func isLikelyGroundingCapable(_ model: String) -> Bool {
        !model.lowercased().contains("moondream")
    }

    /// True for vision models (currently Gemma 4) that emit `[POINT:x,y]` in a
    /// normalized `0...1000` coordinate space rather than raw screenshot pixels.
    public static func usesNormalized1000PointingCoordinates(_ model: String) -> Bool {
        let lower = model.lowercased()
        return lower.contains("gemma-4") || lower.contains("gemma4")
    }
}

/// What a model must be able to do to fill a given LocalClicky role.
public enum ModelRole: String, CaseIterable, Codable, Sendable {
    /// The text reasoning model (no screen). Needs ordinary text completion.
    case chat
    /// The screen vision + describing model. Needs image input ("vision").
    case vision
    /// The pointing model: grounds a UI element to pixel coordinates (the blue
    /// cursor) and draws shapes. Needs image input, like the vision role.
    case grounding

    /// The capability string this role requires a model to support.
    public var requiredCapability: String {
        switch self {
        case .chat: return "completion"
        case .vision, .grounding: return "vision"
        }
    }

    /// Human-readable name for UI.
    public var displayName: String {
        switch self {
        case .chat: return "Text model"
        case .vision: return "Vision model"
        case .grounding: return "Pointing model"
        }
    }
}
