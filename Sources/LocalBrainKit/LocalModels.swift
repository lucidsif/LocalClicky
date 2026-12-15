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

    /// True for vision models (Gemma 4 and Holo families) that emit pointing
    /// coordinates in a normalized `0...1000` coordinate space rather than raw screenshot pixels.
    public static func usesNormalized1000PointingCoordinates(_ model: String) -> Bool {
        let lower = model.lowercased()
        return lower.contains("gemma-4")
            || lower.contains("gemma4")
            || lower.contains("holo")
    }

    private static let dedicatedGroundingModelMarkers: [String] = [
        "holo",
        "ui-tars",
        "os-atlas",
        "uground",
        "showui",
        "aria-ui",
        "gta1",
    ]

    /// True for dedicated GUI-grounding model families trained specifically to emit
    /// UI element coordinates (Holo, UI-TARS, OS-Atlas, UGround, ShowUI, Aria-UI, GTA1).
    public static func isDedicatedGroundingModel(_ modelId: String) -> Bool {
        let lower = modelId.lowercased()
        return dedicatedGroundingModelMarkers.contains(where: lower.contains)
    }

    private static let visionModelIdMarkers: [String] = [
        "claude-",
        "gpt-4o",
        "gpt-5",
        "gemini",
        "vision",
        "-vl",
        "vl-",
        "2.5vl",
        "qwen2-vl",
        "qwen2.5-vl",
        "qwen-vl",
        "qwen3-vl",
        "qwen3.5",
        "qwen3.6",
        "qwen4",
        "holo",
        "ui-tars",
        "molmo",
        "smolvlm",
        "phi-4-multimodal",
        "llava",
        "moondream",
        "minicpm-v",
        "pixtral",
        "internvl",
        "gemma-3",
        "gemma3",
        "gemma-4",
        "gemma4",
        "kimi-k2.5",
        "kimi-k3",
        "llama-4",
        "llama4",
        "maverick",
        "scout",
        "mistral-small-3",
        "glm-4.5v",
        "glm-4.6v",
        "glm-4v",
        "glm-5v",
    ]

    /// Shared fallback heuristic for identifying multimodal/vision-capable models
    /// by ID across Studio Broker, T3 Pi, and T3 Maple when explicit capability
    /// or input metadata is absent.
    public static func looksLikeVisionModelId(_ model: String) -> Bool {
        let lower = model.lowercased()
        return visionModelIdMarkers.contains(where: lower.contains)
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
