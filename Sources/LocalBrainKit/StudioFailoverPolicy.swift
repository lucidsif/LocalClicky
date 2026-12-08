//
//  StudioFailoverPolicy.swift
//  LocalBrainKit
//
//  Pure failover rules for automatically falling back from local Mac Studio
//  engines (Studio Broker or T3 Pi) to T3 Maple on a single turn when local
//  inference is saturated, stalled, or offline.
//

import Foundation

public enum StudioFailoverPolicy {
    /// If Studio Broker or T3 Pi hasn't emitted a first token within this many
    /// seconds on a text turn, treat local inference as overloaded and fail over
    /// to T3 Maple for that turn.
    public static let defaultTextBusyTimeoutSeconds: Double = 6.0

    /// Vision and grounding turns prefill an image, so give them a wider window
    /// before declaring local inference saturated.
    public static let defaultVisionBusyTimeoutSeconds: Double = 9.0

    public static func busyTimeoutSeconds(for role: ModelRole) -> Double {
        switch role {
        case .chat:
            return defaultTextBusyTimeoutSeconds
        case .vision, .grounding:
            return defaultVisionBusyTimeoutSeconds
        }
    }

    /// True when a failed Studio Broker or T3 Pi turn should transparently retry
    /// on T3 Maple. Never triggers after tokens have already streamed, never
    /// triggers on user cancellation or security violations, and never loops
    /// when already running on T3 Maple.
    public static func shouldFailoverToMaple(
        error: InferenceError,
        backend: InferenceBackend,
        enabled: Bool,
        receivedAnyToken: Bool
    ) -> Bool {
        guard enabled,
              (backend == .studioBroker || backend == .piT3),
              !receivedAnyToken else {
            return false
        }
        switch error {
        case .providerNotReady(let failedBackend, _):
            return failedBackend == .studioBroker || failedBackend == .piT3
        case .transportFailure:
            return true
        case .modelNotFound, .visionUnsupported, .cancelled, .securityViolation:
            return false
        }
    }

    /// Strict Maple isolation: when a role is explicitly configured for T3 Maple,
    /// LocalClicky must NEVER silently route vision or pointing turns to Studio
    /// Broker or T3 Pi behind the user's back.
    public static func allowsCrossBackendVisionFallback(from primaryBackend: InferenceBackend) -> Bool {
        primaryBackend != .piMaple
    }
}
