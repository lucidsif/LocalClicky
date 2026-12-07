import Foundation
import XCTest
@testable import LocalBrainKit

final class ModelProfileTests: XCTestCase {
    private var tempDirectory: URL!

    override func setUp() {
        super.setUp()
        let baseTemp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        tempDirectory = URL(fileURLWithPath: baseTemp, isDirectory: true)
            .appendingPathComponent("LocalBrainKit-ModelProfileTests-\(UUID().uuidString)", isDirectory: true)
    }

    override func tearDown() {
        if let tempDirectory {
            try? FileManager.default.removeItem(at: tempDirectory)
        }
        super.tearDown()
    }

    // MARK: - ModelProfileStore CRUD

    func testModelProfileStoreCRUDAndPersistence() throws {
        let fileURL = tempDirectory.appendingPathComponent("profiles.json", isDirectory: false)
        let store1 = ModelProfileStore(storageURL: fileURL)

        XCTAssertEqual(store1.load(), [])
        XCTAssertNil(store1.profile(id: "profile:missing"))

        let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)
        let chatProfile = ModelProfile(
            name: "Fast Chat",
            backend: .piT3,
            provider: "anthropic",
            baseModelId: "claude-haiku",
            roles: [.chat],
            thinkingLevel: .off,
            systemPrompt: "Be terse.",
            maxScreenshotEdge: nil,
            supportsVision: false,
            createdAt: fixedDate
        )
        XCTAssertEqual(chatProfile.id, "profile:fast-chat")

        let visionProfile = ModelProfile(
            name: "Screen Pointer",
            backend: .studioBroker,
            provider: "omlx",
            baseModelId: "Qwen2.5-VL-7B",
            roles: [.vision, .grounding],
            thinkingLevel: .low,
            systemPrompt: "Return [POINT:x,y].",
            maxScreenshotEdge: 1280,
            supportsVision: true,
            createdAt: fixedDate
        )

        try store1.upsert(chatProfile)
        try store1.upsert(visionProfile)

        XCTAssertEqual(store1.load().count, 2)
        XCTAssertEqual(store1.profile(id: "profile:fast-chat"), chatProfile)
        XCTAssertEqual(store1.profile(id: "profile:screen-pointer"), visionProfile)

        XCTAssertEqual(store1.profiles(for: .chat), [chatProfile])
        XCTAssertEqual(store1.profiles(for: .vision), [visionProfile])
        XCTAssertEqual(store1.profiles(for: .grounding), [visionProfile])

        // Update existing profile in place via upsert
        var updatedChat = chatProfile
        updatedChat.thinkingLevel = .medium
        updatedChat.roles = [.chat, .vision]
        updatedChat.supportsVision = true
        try store1.upsert(updatedChat)

        XCTAssertEqual(store1.load().count, 2)
        XCTAssertEqual(store1.profile(id: "profile:fast-chat")?.thinkingLevel, .medium)
        XCTAssertEqual(store1.profiles(for: .vision).count, 2)

        // Persistence across a fresh ModelProfileStore instance
        let store2 = ModelProfileStore(storageURL: fileURL)
        XCTAssertEqual(store2.load().count, 2)
        XCTAssertEqual(store2.profile(id: "profile:fast-chat"), updatedChat)
        XCTAssertEqual(store2.profile(id: "profile:screen-pointer"), visionProfile)

        // Delete
        try store2.delete(id: "profile:fast-chat")
        XCTAssertNil(store2.profile(id: "profile:fast-chat"))
        XCTAssertEqual(store2.load(), [visionProfile])

        let store3 = ModelProfileStore(storageURL: fileURL)
        XCTAssertEqual(store3.load(), [visionProfile])
    }

    // MARK: - InferenceBackend & ProviderCatalog

    func testInferenceBackendDefaultAndOrder() {
        XCTAssertEqual(InferenceBackend.defaultBackend, .studioBroker)
        XCTAssertEqual(InferenceBackend.allCases, [.studioBroker, .piT3, .piMaple])
    }

    func testProviderCatalogAvailabilityAndRoleFiltering() {
        let studioModels = [
            InferenceModelDescriptor(id: "llama3.2-3b", name: "Llama 3.2 3B", backend: .studioBroker, supportsVision: false),
            InferenceModelDescriptor(id: "moondream-2b", name: "Moondream 2B", backend: .studioBroker, supportsVision: true),
            InferenceModelDescriptor(id: "qwen2.5-vl-7b", name: "Qwen2.5 VL 7B", backend: .studioBroker, supportsVision: true),
        ]
        let piModels = [
            InferenceModelDescriptor(id: "text-only", name: "Text Only", backend: .piT3, provider: "local", supportsVision: false),
            InferenceModelDescriptor(id: "claude-sonnet-4", name: "Claude Sonnet 4", backend: .piT3, provider: "anthropic", supportsVision: true),
        ]
        let mapleOffline = ProviderStatus(
            backend: .piMaple,
            ready: false,
            reason: "Offline",
            models: [
                InferenceModelDescriptor(id: "vlm-offline", name: "VLM Offline", backend: .piMaple, supportsVision: true),
            ]
        )

        let catalog = ProviderCatalog(statuses: [
            .studioBroker: ProviderStatus(backend: .studioBroker, ready: true, models: studioModels, defaultModel: "qwen2.5-vl-7b"),
            .piT3: ProviderStatus(backend: .piT3, ready: true, models: piModels),
            .piMaple: mapleOffline,
        ])

        // Availability
        XCTAssertTrue(catalog.isModelAvailable(backend: .studioBroker, modelId: "qwen2.5-vl-7b"))
        XCTAssertTrue(catalog.isModelAvailable(backend: .studioBroker, modelId: "Qwen2.5 VL 7B"))
        XCTAssertFalse(catalog.isModelAvailable(backend: .studioBroker, modelId: "missing:7b"))

        XCTAssertTrue(catalog.isModelAvailable(backend: .piT3, modelId: "claude-sonnet-4"))
        XCTAssertTrue(catalog.isModelAvailable(backend: .piT3, modelId: "Claude Sonnet 4"))
        XCTAssertFalse(catalog.isModelAvailable(backend: .piT3, modelId: "unknown"))

        XCTAssertFalse(catalog.isModelAvailable(backend: .piMaple, modelId: "vlm-offline"))

        // Role filtering
        XCTAssertEqual(catalog.models(for: .studioBroker, role: .chat).map(\.id), ["llama3.2-3b", "moondream-2b", "qwen2.5-vl-7b"])
        XCTAssertEqual(catalog.models(for: .studioBroker, role: .vision).map(\.id), ["moondream-2b", "qwen2.5-vl-7b"])
        XCTAssertEqual(catalog.models(for: .studioBroker, role: .grounding).map(\.id), ["qwen2.5-vl-7b"])

        XCTAssertEqual(catalog.models(for: .piT3, role: .chat).map(\.id), ["text-only", "claude-sonnet-4"])
        XCTAssertEqual(catalog.models(for: .piT3, role: .vision).map(\.id), ["claude-sonnet-4"])
        XCTAssertEqual(catalog.models(for: .piT3, role: .grounding).map(\.id), ["claude-sonnet-4"])

        // defaultVisionModel helper
        XCTAssertEqual(catalog.defaultVisionModel(for: .studioBroker), "qwen2.5-vl-7b")
        XCTAssertEqual(catalog.defaultVisionModel(for: .piT3), "claude-sonnet-4")
    }

    // MARK: - DriveModelGuard Multi-Backend

    func testDriveModelGuardAcrossBackends() {
        let piVisionProfile = ModelProfile(
            name: "Pi Drive",
            backend: .piT3,
            baseModelId: "claude-sonnet-4",
            roles: [.vision],
            supportsVision: true
        )
        let piTextProfile = ModelProfile(
            name: "Pi Text",
            backend: .piT3,
            baseModelId: "text-only",
            roles: [.chat],
            supportsVision: false
        )

        // Studio Broker, Pi T3, and Pi Maple allow explicit vision models or matching vision profiles.
        for backend in InferenceBackend.allCases {
            XCTAssertTrue(DriveModelGuard.allows(model: "vision-model", backend: backend, profile: nil, isVisionCapable: true))
            XCTAssertFalse(DriveModelGuard.allows(model: "text-model", backend: backend, profile: nil, isVisionCapable: false))
            XCTAssertFalse(DriveModelGuard.allows(model: "   ", backend: backend, profile: nil, isVisionCapable: true))

            XCTAssertNil(DriveModelGuard.refusalReason(model: "vision-model", backend: backend, isVisionCapable: true))
            let refusal = DriveModelGuard.refusalReason(model: "text-model", backend: backend, isVisionCapable: false)
            XCTAssertNotNil(refusal)
            XCTAssertTrue(refusal?.contains(backend.displayName) == true)
            XCTAssertTrue(refusal?.contains("vision") == true)
        }

        // Profile checks: must match backend AND support vision.
        XCTAssertTrue(DriveModelGuard.allows(model: "claude-sonnet-4", backend: .piT3, profile: piVisionProfile, isVisionCapable: false))
        XCTAssertFalse(DriveModelGuard.allows(model: "text-only", backend: .piT3, profile: piTextProfile, isVisionCapable: true))
        XCTAssertFalse(DriveModelGuard.allows(model: "claude-sonnet-4", backend: .piMaple, profile: piVisionProfile, isVisionCapable: true))
    }
}
