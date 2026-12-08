//
//  StudioFailoverPolicy.swift
//  LocalBrainKit
//
//  Pure failover rules for automatically falling back from Studio Broker to
//  T3 Pi on a single turn when Mac Studio is saturated, stalled, or offline.
//

import Foundation

public enum StudioFailoverPolicy {
    /// If Studio Broker hasn't emitted a first token within this many seconds on
    /// a text turn (normal Studio TTFT is ~0.3-0.6s), treat Studio as overloaded.
    public static let defaultTextBusyTimeoutSeconds: Double = 6.0

    /// Vision and grounding turns prefill an image (normal Studio TTFT is ~0.6-2.5s),
    /// so give them a slightly wider window before declaring Studio saturated.
    public static let defaultVisionBusyTimeoutSeconds: Double = 9.0

    public static func busyTimeoutSeconds(for role: ModelRole) -> Double {
        switch role {
        case .chat:
            return defaultTextBusyTimeoutSeconds
        case .vision, .grounding:
            return defaultVisionBusyTimeoutSeconds
        }
    }

    /// True when a failed Studio Broker turn should transparently retry on T3 Pi.
    /// Never triggers after tokens have already streamed, never triggers on
    /// user cancellation or security violations, and never loops from non-Studio engines.
    public static func shouldFailoverToPiT3(
        error: InferenceError,
        backend: InferenceBackend,
        enabled: Bool,
        receivedAnyToken: Bool
    ) -> Bool {
        guard enabled, backend == .studioBroker, !receivedAnyToken else {
            return false
        }
        switch error {
        case .providerNotReady(.studioBroker, _), .transportFailure:
            return true
        case .providerNotReady, .modelNotFound, .visionUnsupported, .cancelled, .securityViolation:
            return false
        }
    }
}
