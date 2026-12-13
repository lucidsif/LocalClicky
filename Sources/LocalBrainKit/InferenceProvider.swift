//
//  InferenceProvider.swift
//  LocalBrainKit
//
//  Shared inference abstraction across LocalClicky's local backends:
//  Studio Broker (default), T3 Pi (pi-t3), and T3 Maple (pi-maple).
//  Pure Swift, no AppKit, no cloud calls outside the configured local harnesses.
//

import Foundation

/// Supported inference backends for LocalClicky turns.
public enum InferenceBackend: String, CaseIterable, Codable, Sendable {
    case studioBroker = "studio-broker"
    case piT3 = "pi-t3"
    case piMaple = "pi-maple"

    public static let defaultBackend: InferenceBackend = .studioBroker

    public var displayName: String {
        switch self {
        case .studioBroker: return "Studio Broker"
        case .piT3: return "T3 Pi"
        case .piMaple: return "T3 Maple"
        }
    }

    public var shortName: String {
        switch self {
        case .studioBroker: return "Studio"
        case .piT3: return "T3 Pi"
        case .piMaple: return "T3 Maple"
        }
    }
}

/// Custom HTTP header and values sent to the Studio Broker to classify turn types.
public enum InferenceTurnHeader {
    public static let headerName = "X-Clicky-Turn"
    public static let inkDescribe = "ink-describe"
    public static let inkExplain = "ink-explain"
    public static let drive = "drive"
}

/// Reasoning/thinking budget preset for backends that support adjustable thinking.
public enum ThinkingLevel: String, CaseIterable, Codable, Sendable {
    case off
    case minimal
    case low
    case medium
    case high
}

/// Metadata describing one model discovered on an `InferenceBackend`.
public struct InferenceModelDescriptor: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let backend: InferenceBackend
    public let provider: String?
    public let supportsVision: Bool
    public let supportsReasoning: Bool
    public let contextWindow: Int?
    public let modelType: String?

    public init(
        id: String,
        name: String,
        backend: InferenceBackend,
        provider: String? = nil,
        supportsVision: Bool = false,
        supportsReasoning: Bool = false,
        contextWindow: Int? = nil,
        modelType: String? = nil
    ) {
        self.id = id
        self.name = name
        self.backend = backend
        self.provider = provider
        self.supportsVision = supportsVision
        self.supportsReasoning = supportsReasoning
        self.contextWindow = contextWindow
        self.modelType = modelType
    }
}

/// Health and model inventory snapshot for a single `InferenceBackend`.
public struct ProviderStatus: Equatable, Sendable {
    public let backend: InferenceBackend
    public let ready: Bool
    public let reason: String?
    public let models: [InferenceModelDescriptor]
    public let defaultModel: String?
    public let version: String?
    public let checkedAt: Date

    public init(
        backend: InferenceBackend,
        ready: Bool,
        reason: String? = nil,
        models: [InferenceModelDescriptor] = [],
        defaultModel: String? = nil,
        version: String? = nil,
        checkedAt: Date = Date()
    ) {
        self.backend = backend
        self.ready = ready
        self.reason = reason
        self.models = models
        self.defaultModel = defaultModel
        self.version = version
        self.checkedAt = checkedAt
    }
}

/// Aggregated status and model catalog across all probed backends.
public struct ProviderCatalog: Equatable, Sendable {
    public var statuses: [InferenceBackend: ProviderStatus]

    public init(statuses: [InferenceBackend: ProviderStatus] = [:]) {
        self.statuses = statuses
    }

    public func status(for backend: InferenceBackend) -> ProviderStatus? {
        statuses[backend]
    }

    public func models(for backend: InferenceBackend, role: ModelRole? = nil) -> [InferenceModelDescriptor] {
        guard let status = statuses[backend] else { return [] }
        guard let role else { return status.models }
        switch role {
        case .chat:
            return status.models
        case .vision:
            return status.models.filter(\.supportsVision)
        case .grounding:
            return status.models.filter { model in
                model.supportsVision && LocalModels.isLikelyGroundingCapable(model.id)
            }
        }
    }

    public func isModelAvailable(backend: InferenceBackend, modelId: String) -> Bool {
        guard let status = statuses[backend], status.ready else { return false }
        return status.models.contains { $0.id == modelId || $0.name == modelId }
    }

    /// Returns the first vision-capable model discovered for `backend`, preferring `defaultModel` if it supports vision.
    public func defaultVisionModel(for backend: InferenceBackend) -> String? {
        let visionModels = models(for: backend, role: .vision)
        if let defaultModel = statuses[backend]?.defaultModel,
           let match = visionModels.first(where: { $0.id == defaultModel }) {
            return match.id
        }
        return visionModels.first?.id
    }
}

/// User-defined role profile for a model on any backend (custom system prompt,
/// thinking preset, and screenshot size cap).
public struct ModelProfile: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public var name: String
    public var backend: InferenceBackend
    public var provider: String?
    public var baseModelId: String
    public var roles: [ModelRole]
    public var thinkingLevel: ThinkingLevel
    public var systemPrompt: String?
    public var maxScreenshotEdge: Int?
    public var supportsVision: Bool
    public var createdAt: Date

    public init(
        id: String? = nil,
        name: String,
        backend: InferenceBackend,
        provider: String? = nil,
        baseModelId: String,
        roles: [ModelRole],
        thinkingLevel: ThinkingLevel = .off,
        systemPrompt: String? = nil,
        maxScreenshotEdge: Int? = nil,
        supportsVision: Bool,
        createdAt: Date = Date()
    ) {
        self.id = id ?? Self.makeSlugId(from: name)
        self.name = name
        self.backend = backend
        self.provider = provider
        self.baseModelId = baseModelId
        self.roles = roles
        self.thinkingLevel = thinkingLevel
        self.systemPrompt = systemPrompt
        self.maxScreenshotEdge = maxScreenshotEdge
        self.supportsVision = supportsVision
        self.createdAt = createdAt
    }

    /// Generates a stable `profile:<slug>` identifier from a display name.
    public static func makeSlugId(from name: String) -> String {
        let lowered = name.lowercased()
        var slug = ""
        var lastWasDash = false
        for scalar in lowered.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                slug.unicodeScalars.append(scalar)
                lastWasDash = false
            } else if !lastWasDash && !slug.isEmpty {
                slug.append("-")
                lastWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = UUID().uuidString.lowercased() }
        return "profile:\(slug)"
    }

    /// Generates a backend-scoped `profile:<backend>:<slug>` identifier to avoid cross-backend collisions.
    public static func makeSlugId(from name: String, backend: InferenceBackend) -> String {
        let base = makeSlugId(from: name)
        let slug = base.hasPrefix("profile:") ? String(base.dropFirst("profile:".count)) : base
        return "profile:\(backend.rawValue):\(slug)"
    }
}

/// Thread-safe JSON file store for user-created `ModelProfile` entries.
public final class ModelProfileStore: @unchecked Sendable {
    public let storageURL: URL
    private let lock = NSLock()

    public static func defaultStorageURL(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("LocalClicky", isDirectory: true)
            .appendingPathComponent("model-profiles.json", isDirectory: false)
    }

    public init(storageURL: URL = ModelProfileStore.defaultStorageURL()) {
        self.storageURL = storageURL
    }

    public func load() -> [ModelProfile] {
        lock.lock()
        defer { lock.unlock() }
        return loadLocked()
    }

    public func loadStrict() throws -> [ModelProfile] {
        lock.lock()
        defer { lock.unlock() }
        return try loadStrictLocked()
    }

    public func save(_ profiles: [ModelProfile]) throws {
        lock.lock()
        defer { lock.unlock() }
        try saveLocked(profiles)
    }

    public func upsert(_ profile: ModelProfile) throws {
        lock.lock()
        defer { lock.unlock() }
        var profiles = try loadStrictLocked()
        var candidate = profile
        if let existing = profiles.first(where: { $0.id == candidate.id }), existing.backend != candidate.backend {
            candidate = ModelProfile(
                id: ModelProfile.makeSlugId(from: candidate.name, backend: candidate.backend),
                name: candidate.name,
                backend: candidate.backend,
                provider: candidate.provider,
                baseModelId: candidate.baseModelId,
                roles: candidate.roles,
                thinkingLevel: candidate.thinkingLevel,
                systemPrompt: candidate.systemPrompt,
                maxScreenshotEdge: candidate.maxScreenshotEdge,
                supportsVision: candidate.supportsVision,
                createdAt: candidate.createdAt
            )
        }
        if let index = profiles.firstIndex(where: { $0.id == candidate.id }) {
            profiles[index] = candidate
        } else {
            profiles.append(candidate)
        }
        try saveLocked(profiles)
    }

    public func delete(id: String) throws {
        lock.lock()
        defer { lock.unlock() }
        var profiles = try loadStrictLocked()
        profiles.removeAll { $0.id == id }
        try saveLocked(profiles)
    }

    public func profile(id: String) -> ModelProfile? {
        load().first { $0.id == id }
    }

    public func profiles(for role: ModelRole) -> [ModelProfile] {
        load().filter { $0.roles.contains(role) }
    }

    private func loadLocked() -> [ModelProfile] {
        (try? loadStrictLocked()) ?? []
    }

    private func loadStrictLocked() throws -> [ModelProfile] {
        guard FileManager.default.fileExists(atPath: storageURL.path) else { return [] }
        let data = try Data(contentsOf: storageURL)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([ModelProfile].self, from: data)
    }

    private func saveLocked(_ profiles: [ModelProfile]) throws {
        let directory = storageURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(profiles)
        try data.write(to: storageURL, options: .atomic)
    }
}

/// Latency and throughput telemetry from a completed inference turn.
public struct InferenceTurnMetrics: Equatable, Sendable {
    public let backend: InferenceBackend
    public let modelId: String
    public let ttftMs: Double?
    public let totalMs: Double
    public let tokensPerSecond: Double?
    public let outputCharacters: Int

    public init(
        backend: InferenceBackend,
        modelId: String,
        ttftMs: Double?,
        totalMs: Double,
        tokensPerSecond: Double?,
        outputCharacters: Int
    ) {
        self.backend = backend
        self.modelId = modelId
        self.ttftMs = ttftMs
        self.totalMs = totalMs
        self.tokensPerSecond = tokensPerSecond
        self.outputCharacters = outputCharacters
    }
}

/// One message in a backend-agnostic chat request. `images` holds raw JPEG or PNG bytes.
public struct InferenceChatMessage: Equatable, Sendable {
    public let role: String
    public let content: String
    public let images: [Data]

    public init(role: String, content: String, images: [Data] = []) {
        self.role = role
        self.content = content
        self.images = images
    }

    public static func system(_ content: String) -> InferenceChatMessage {
        InferenceChatMessage(role: "system", content: content)
    }

    public static func user(_ content: String, images: [Data] = []) -> InferenceChatMessage {
        InferenceChatMessage(role: "user", content: content, images: images)
    }

    public static func assistant(_ content: String) -> InferenceChatMessage {
        InferenceChatMessage(role: "assistant", content: content)
    }

    /// Detects the image MIME type from raw bytes (`image/png` for PNG magic bytes,
    /// defaulting to `image/jpeg`).
    public static func imageMimeType(for data: Data) -> String {
        if data.count >= 4,
           data[data.startIndex] == 0x89,
           data[data.index(data.startIndex, offsetBy: 1)] == 0x50,
           data[data.index(data.startIndex, offsetBy: 2)] == 0x4E,
           data[data.index(data.startIndex, offsetBy: 3)] == 0x47 {
            return "image/png"
        }
        return "image/jpeg"
    }
}

/// Backend-agnostic streaming chat request.
public struct InferenceChatRequest: Equatable, Sendable {
    public let backend: InferenceBackend
    public let provider: String?
    public let modelId: String
    public let messages: [InferenceChatMessage]
    public let thinkingLevel: ThinkingLevel
    public let numCtx: Int
    public let temperature: Double?
    public let maxTokens: Int?
    public let resetSession: Bool
    public let turn: String?

    public init(
        backend: InferenceBackend,
        provider: String? = nil,
        modelId: String,
        messages: [InferenceChatMessage],
        thinkingLevel: ThinkingLevel = .off,
        numCtx: Int = LocalModels.defaultContextWindow,
        temperature: Double? = nil,
        maxTokens: Int? = nil,
        resetSession: Bool = false,
        turn: String? = nil
    ) {
        self.backend = backend
        self.provider = provider
        self.modelId = modelId
        self.messages = messages
        self.thinkingLevel = thinkingLevel
        self.numCtx = numCtx
        self.temperature = temperature
        self.maxTokens = maxTokens
        self.resetSession = resetSession
        self.turn = turn
    }
}

/// Errors surfaced by `InferenceProvider` implementations.
public enum InferenceError: Error, LocalizedError, Equatable, Sendable {
    case providerNotReady(InferenceBackend, String)
    case modelNotFound(InferenceBackend, String)
    case visionUnsupported(String)
    case transportFailure(String)
    case cancelled
    case securityViolation(String)

    public var errorDescription: String? {
        switch self {
        case .providerNotReady(let backend, let reason):
            return "\(backend.displayName) is not ready: \(reason)"
        case .modelNotFound(let backend, let modelId):
            return "Model \"\(modelId)\" was not found on \(backend.displayName)."
        case .visionUnsupported(let detail):
            return "Vision is not supported: \(detail)"
        case .transportFailure(let detail):
            return "Inference transport failed: \(detail)"
        case .cancelled:
            return "Inference request was cancelled."
        case .securityViolation(let detail):
            return "Security policy blocked inference request: \(detail)"
        }
    }
}

/// Shared streaming inference interface across Studio Broker, T3 Pi, and T3 Maple.
public protocol InferenceProvider: Sendable {
    var backend: InferenceBackend { get }
    func probe() async -> ProviderStatus
    func streamChat(
        _ request: InferenceChatRequest,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, metrics: InferenceTurnMetrics)
    func abortActiveRequest() async
}
