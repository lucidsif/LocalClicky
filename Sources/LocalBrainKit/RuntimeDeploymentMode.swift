//
//  RuntimeDeploymentMode.swift
//  LocalBrainKit
//
//  1-click runtime deployment presets so users can switch cleanly between:
//  - `localOnly` ("100% Local"): Mac Studio Broker only, zero Maple failover
//  - `mapleOnly` ("100% Maple"): T3 Maple only, 0% Mac Studio GPU/VRAM load
//  - `hybrid` ("Hybrid"): Studio Broker primary + transparent Maple failover + System-1 fast choice
//

import Foundation

public enum RuntimeDeploymentMode: String, CaseIterable, Codable, Equatable, Sendable {
    case localOnly
    case mapleOnly
    case hybrid

    public var displayName: String {
        switch self {
        case .localOnly: return "100% Local"
        case .mapleOnly: return "100% Maple"
        case .hybrid: return "Hybrid"
        }
    }

    public var subtitle: String {
        switch self {
        case .localOnly:
            return "Studio Broker only · System-1 fast choice · zero Maple calls"
        case .mapleOnly:
            return "T3 Maple only · 0% Studio GPU/VRAM load · on-device voice"
        case .hybrid:
            return "Studio Broker primary · System-1 fast choice · auto-failover to Maple"
        }
    }

    public struct Configuration: Equatable, Sendable {
        public let primaryBackend: InferenceBackend
        public let driveBackend: InferenceBackend
        public let autoFailoverToMaple: Bool
        public let systemOneBackendMode: SystemOneBackendMode
        public let clearPerRoleBackendOverrides: Bool

        public init(
            primaryBackend: InferenceBackend,
            driveBackend: InferenceBackend,
            autoFailoverToMaple: Bool,
            systemOneBackendMode: SystemOneBackendMode,
            clearPerRoleBackendOverrides: Bool
        ) {
            self.primaryBackend = primaryBackend
            self.driveBackend = driveBackend
            self.autoFailoverToMaple = autoFailoverToMaple
            self.systemOneBackendMode = systemOneBackendMode
            self.clearPerRoleBackendOverrides = clearPerRoleBackendOverrides
        }
    }

    public var configuration: Configuration {
        switch self {
        case .localOnly:
            return Configuration(
                primaryBackend: .studioBroker,
                driveBackend: .studioBroker,
                autoFailoverToMaple: false,
                systemOneBackendMode: .auto,
                clearPerRoleBackendOverrides: true
            )
        case .mapleOnly:
            return Configuration(
                primaryBackend: .piMaple,
                driveBackend: .piMaple,
                autoFailoverToMaple: false,
                systemOneBackendMode: .off,
                clearPerRoleBackendOverrides: true
            )
        case .hybrid:
            return Configuration(
                primaryBackend: .studioBroker,
                driveBackend: .studioBroker,
                autoFailoverToMaple: true,
                systemOneBackendMode: .auto,
                clearPerRoleBackendOverrides: false
            )
        }
    }

    /// Infers which deployment preset matches the current runtime configuration.
    public static func infer(
        activeBackend: InferenceBackend,
        roleBackends: [ModelRole: InferenceBackend],
        driveBackend: InferenceBackend,
        autoFailoverToMaple: Bool
    ) -> RuntimeDeploymentMode {
        let allBackends = Set([activeBackend, driveBackend] + Array(roleBackends.values))
        if allBackends == [.piMaple] {
            return .mapleOnly
        }
        if allBackends == [.studioBroker] && !autoFailoverToMaple {
            return .localOnly
        }
        return .hybrid
    }
}
