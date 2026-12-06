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

    // MARK: - ProviderCatalog

    func testProviderCatalogAvailabilityAndRoleFiltering() {
        let ollamaModels = [
            InferenceModelDescriptor(id: "llama3.2:3b", name: "llama3.2:3b", backend: .ollama, supportsVision: false),
            InferenceModelDescriptor(id: "moondream:latest", name: "moondream:latest", backend: .ollama, supportsVision: true),
            InferenceModelDescriptor(id: "qwen2.5vl:3b", name: "qwen2.5vl:3b", backend: .ollama, supportsVision: true),
        ]
        let piModels = [
            InferenceModelDescriptor(id: "text-only", name: "Text Only", backend: .piT3, provider: "local", supportsVision: false),
            InferenceModelDescriptor(id: "claude-sonnet-4", name: "Claude Sonnet 4", backend: .piT3, provider: "anthropic", supportsVision: true),
        ]
        let studioOffline = ProviderStatus(
            backend: .studioBroker,
            ready: false,
            reason: "Offline",
            models: [
                InferenceModelDescriptor(id: "vlm-offline", name: "VLM Offline", backend: .studioBroker, supportsVision: true),
            ]
        )

        let catalog = ProviderCatalog(statuses: [
            .ollama: ProviderStatus(backend: .ollama, ready: true, models: ollamaModels),
            .piT3: ProviderStatus(backend: .piT3, ready: true, models: piModels),
            .studioBroker: studioOffline,
        ])

        // Availability
        XCTAssertTrue(catalog.isModelAvailable(backend: .ollama, modelId: "moondream"))
        XCTAssertTrue(catalog.isModelAvailable(backend: .ollama, modelId: "qwen2.5vl:3b"))
        XCTAssertFalse(catalog.isModelAvailable(backend: .ollama, modelId: "missing:7b"))

        XCTAssertTrue(catalog.isModelAvailable(backend: .piT3, modelId: "claude-sonnet-4"))
        XCTAssertTrue(catalog.isModelAvailable(backend: .piT3, modelId: "Claude Sonnet 4"))
        XCTAssertFalse(catalog.isModelAvailable(backend: .piT3, modelId: "unknown"))

        XCTAssertFalse(catalog.isModelAvailable(backend: .studioBroker, modelId: "vlm-offline"))
        XCTAssertFalse(catalog.isModelAvailable(backend: .piMaple, modelId: "anything"))

        // Role filtering
        XCTAssertEqual(catalog.models(for: .ollama, role: .chat).map(\.id), ["llama3.2:3b", "moondream:latest", "qwen2.5vl:3b"])
        XCTAssertEqual(catalog.models(for: .ollama, role: .vision).map(\.id), ["moondream:latest", "qwen2.5vl:3b"])
        XCTAssertEqual(catalog.models(for: .ollama, role: .grounding).map(\.id), ["qwen2.5vl:3b"])

        XCTAssertEqual(catalog.models(for: .piT3, role: .chat).map(\.id), ["text-only", "claude-sonnet-4"])
        XCTAssertEqual(catalog.models(for: .piT3, role: .vision).map(\.id), ["claude-sonnet-4"])
        XCTAssertEqual(catalog.models(for: .piT3, role: .grounding).map(\.id), ["claude-sonnet-4"])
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

        // Ollama keeps the strict `drive:` prefix requirement even when vision-capable.
        XCTAssertTrue(DriveModelGuard.allows(model: "drive:holo35", backend: .ollama, profile: nil, isVisionCapable: true))
        XCTAssertFalse(DriveModelGuard.allows(model: "qwen2.5vl:3b", backend: .ollama, profile: nil, isVisionCapable: true))
        XCTAssertFalse(DriveModelGuard.allows(model: "qwen2.5vl:3b", backend: .ollama, profile: piVisionProfile, isVisionCapable: true))
        XCTAssertEqual(
            DriveModelGuard.refusalReason(model: "qwen2.5vl:3b", backend: .ollama, isVisionCapable: true),
            DriveModelGuard.refusalLine
        )
        XCTAssertNil(DriveModelGuard.refusalReason(model: "drive:holo35", backend: .ollama, isVisionCapable: false))

        // Pi T3, Pi Maple, and Studio Broker allow explicit vision models or matching vision profiles.
        for backend in [InferenceBackend.piT3, .piMaple, .studioBroker] {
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

    // MARK: - OllamaClient /api/create Helpers

    func testBuildCreatePayloadEncodesAllFieldsAndOmitsEmptyOptionalOnes() throws {
        let data = try OllamaClient.buildCreatePayload(
            name: "clicky-grounder",
            from: "qwen2.5vl:3b",
            system: "  You ground UI elements.  ",
            parameters: ["temperature": 0.1, "num_ctx": 8192]
        )
        let decoded = try JSONDecoder().decode(OllamaCreateRequest.self, from: data)
        XCTAssertEqual(decoded.model, "clicky-grounder")
        XCTAssertEqual(decoded.from, "qwen2.5vl:3b")
        XCTAssertEqual(decoded.system, "You ground UI elements.")
        XCTAssertEqual(decoded.parameters, ["temperature": 0.1, "num_ctx": 8192])
        XCTAssertTrue(decoded.stream)

        let minimalData = try OllamaClient.buildCreatePayload(
            name: "clicky-plain",
            from: "llama3.2:3b",
            system: "   \n ",
            parameters: [:]
        )
        let rawObj = try XCTUnwrap(JSONSerialization.jsonObject(with: minimalData) as? [String: Any])
        XCTAssertEqual(rawObj["model"] as? String, "clicky-plain")
        XCTAssertEqual(rawObj["from"] as? String, "llama3.2:3b")
        XCTAssertEqual(rawObj["stream"] as? Bool, true)
        XCTAssertNil(rawObj["system"])
        XCTAssertNil(rawObj["parameters"])
    }

    func testParseCreateLineHandlesStatusSuccessErrorAndMalformedLines() {
        let reading = OllamaClient.parseCreateLine(#"{"status":"reading model metadata"}"#)
        XCTAssertEqual(reading.progress, OllamaCreateProgress(status: "reading model metadata"))
        XCTAssertEqual(reading.progress?.isComplete, false)
        XCTAssertNil(reading.error)

        let success = OllamaClient.parseCreateLine(#"{"status":"success"}"#)
        XCTAssertEqual(success.progress, OllamaCreateProgress(status: "success"))
        XCTAssertEqual(success.progress?.isComplete, true)
        XCTAssertNil(success.error)

        let failure = OllamaClient.parseCreateLine(#"{"error":"pull model manifest: file does not exist"}"#)
        XCTAssertNil(failure.progress)
        XCTAssertEqual(failure.error, "pull model manifest: file does not exist")

        let blank = OllamaClient.parseCreateLine("   ")
        XCTAssertNil(blank.progress)
        XCTAssertNil(blank.error)

        let garbage = OllamaClient.parseCreateLine("not-json")
        XCTAssertNil(garbage.progress)
        XCTAssertNil(garbage.error)
    }
}
