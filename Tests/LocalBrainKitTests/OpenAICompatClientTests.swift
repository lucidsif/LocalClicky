import Foundation
import XCTest
@testable import LocalBrainKit

final class OpenAICompatClientTests: XCTestCase {

    // MARK: - parseModelsResponse

    func testParseModelsResponseFiltersAudioAndEmbeddingAndDetectsVision() throws {
        let payload: [String: Any] = [
            "object": "list",
            "data": [
                [
                    "id": "mlx-community/Qwen2.5-VL-7B-Instruct-4bit",
                    "name": "Qwen2.5 VL 7B",
                    "owned_by": "omlx",
                    "model_type": "vlm",
                    "context_length": 32768,
                    "capabilities": ["vision"],
                ],
                [
                    "id": "mlx-community/Llama-3.2-3B-Instruct-4bit",
                    "name": "Llama 3.2 3B",
                    "owned_by": "omlx",
                    "model_type": "llm",
                    "context_length": 16384,
                ],
                [
                    "id": "mlx-community/Kokoro-82M-bf16",
                    "owned_by": "omlx",
                    "model_type": "audio_tts",
                ],
                [
                    "id": "mlx-community/whisper-large-v3-turbo",
                    "owned_by": "omlx",
                    "model_type": "audio_stt",
                ],
                [
                    "id": "mlx-community/bge-small-en-v1.5-bf16",
                    "owned_by": "omlx",
                    "model_type": "embedding",
                ],
                [
                    "id": "mlx-community/Qwen3-Thinking-8B",
                    "owned_by": "omlx",
                    "model_type": "llm",
                    "capabilities": ["thinking"],
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)

        let models = try OpenAICompatClient.parseModelsResponse(data)
        XCTAssertEqual(models.count, 3)

        let ids = Set(models.map(\.id))
        XCTAssertTrue(ids.contains("mlx-community/Qwen2.5-VL-7B-Instruct-4bit"))
        XCTAssertTrue(ids.contains("mlx-community/Llama-3.2-3B-Instruct-4bit"))
        XCTAssertTrue(ids.contains("mlx-community/Qwen3-Thinking-8B"))

        XCTAssertFalse(ids.contains("mlx-community/Kokoro-82M-bf16"))
        XCTAssertFalse(ids.contains("mlx-community/whisper-large-v3-turbo"))
        XCTAssertFalse(ids.contains("mlx-community/bge-small-en-v1.5-bf16"))

        let vlm = try XCTUnwrap(models.first { $0.id.contains("Qwen2.5-VL") })
        XCTAssertEqual(vlm.backend, .studioBroker)
        XCTAssertEqual(vlm.provider, "omlx")
        XCTAssertTrue(vlm.supportsVision)
        XCTAssertEqual(vlm.modelType, "vlm")
        XCTAssertEqual(vlm.contextWindow, 32768)

        let llm = try XCTUnwrap(models.first { $0.id.contains("Llama-3.2") })
        XCTAssertFalse(llm.supportsVision)
        XCTAssertFalse(llm.supportsReasoning)
        XCTAssertEqual(llm.modelType, "llm")

        let thinking = try XCTUnwrap(models.first { $0.id.contains("Qwen3-Thinking") })
        XCTAssertFalse(thinking.supportsVision)
        XCTAssertTrue(thinking.supportsReasoning)
    }

    func testParseModelsResponseRejectsMissingDataArray() {
        let bad = Data("{\"object\":\"list\"}".utf8)
        XCTAssertThrowsError(try OpenAICompatClient.parseModelsResponse(bad)) { error in
            XCTAssertEqual(
                error as? InferenceError,
                .transportFailure("Malformed /v1/models JSON: missing data array")
            )
        }
    }

    func testParseModelsResponseDetectsGemma4VisionWithoutModelType() throws {
        let payload: [String: Any] = [
            "object": "list",
            "data": [
                [
                    "id": "mlx-community/gemma-4-e4b-it-OptiQ-4bit",
                    "owned_by": "omlx",
                    "context_length": 32768,
                ],
            ],
        ]
        let data = try JSONSerialization.data(withJSONObject: payload)

        let models = try OpenAICompatClient.parseModelsResponse(data)
        XCTAssertEqual(models.count, 1)
        XCTAssertEqual(models[0].id, "mlx-community/gemma-4-e4b-it-OptiQ-4bit")
        XCTAssertTrue(models[0].supportsVision)
        XCTAssertEqual(models[0].modelType, "vlm")
    }

    // MARK: - parseSSEDelta

    func testParseSSEDeltaStandardLinesKeepalivesAndDone() {
        XCTAssertEqual(
            OpenAICompatClient.parseSSEDelta(line: #"data: {"choices":[{"delta":{"content":"hi"}}]}"#),
            "hi"
        )
        XCTAssertEqual(
            OpenAICompatClient.parseSSEDelta(line: #"data:{"choices":[{"delta":{"content":" there"}}]}"#),
            " there"
        )
        XCTAssertEqual(
            OpenAICompatClient.parseSSEDelta(line: #"data: {"choices":[{"message":{"content":"full"}}]}"#),
            "full"
        )

        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: ""))
        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: "   \t "))
        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: ": keepalive"))
        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: ": ping"))
        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: "event: message"))
        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: "data: [DONE]"))
        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: #"data: {"choices":[{"delta":{"content":""}}]}"#))
        XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: "data: {not-json"))
    }

    // MARK: - buildChatRequestBody

    func testBuildChatRequestBodyTextOnly() throws {
        let request = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "omlx/llama-3.2",
            messages: [
                .system("System prompt"),
                .user("Hello"),
            ],
            numCtx: 8192,
            temperature: 0.25
        )

        let bodyData = try OpenAICompatClient.buildChatRequestBody(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])

        XCTAssertEqual(json["model"] as? String, "omlx/llama-3.2")
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertEqual(json["temperature"] as? Double, 0.25)
        XCTAssertNil(json["max_tokens"])
        let templateKwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(templateKwargs["enable_thinking"] as? Bool, false)

        let thinkingRequest = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "omlx/qwen4",
            messages: [.user("Reason carefully")],
            thinkingLevel: .medium
        )
        let thinkingBody = try OpenAICompatClient.buildChatRequestBody(thinkingRequest)
        let thinkingJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: thinkingBody) as? [String: Any])
        let thinkingKwargs = try XCTUnwrap(thinkingJSON["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(thinkingKwargs["enable_thinking"] as? Bool, true)

        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"] as? String, "system")
        XCTAssertEqual(messages[0]["content"] as? String, "System prompt")
        XCTAssertEqual(messages[1]["role"] as? String, "user")
        XCTAssertEqual(messages[1]["content"] as? String, "Hello")
    }

    func testBuildChatRequestBodyMultimodalImageURIs() throws {
        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22])
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A])

        let request = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "omlx/qwen-vl",
            messages: [
                .user("Point at Save", images: [jpegBytes, pngBytes]),
            ],
            numCtx: 2048
        )

        let bodyData = try OpenAICompatClient.buildChatRequestBody(request)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(json["stream"] as? Bool, true)
        XCTAssertNil(json["max_tokens"])

        let messages = try XCTUnwrap(json["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 1)
        let parts = try XCTUnwrap(messages[0]["content"] as? [[String: Any]])
        XCTAssertEqual(parts.count, 3)

        XCTAssertEqual(parts[0]["type"] as? String, "text")
        XCTAssertEqual(parts[0]["text"] as? String, "Point at Save")

        XCTAssertEqual(parts[1]["type"] as? String, "image_url")
        let jpegImageURL = try XCTUnwrap(parts[1]["image_url"] as? [String: String])
        XCTAssertEqual(jpegImageURL["url"], "data:image/jpeg;base64,\(jpegBytes.base64EncodedString())")

        XCTAssertEqual(parts[2]["type"] as? String, "image_url")
        let pngImageURL = try XCTUnwrap(parts[2]["image_url"] as? [String: String])
        XCTAssertEqual(pngImageURL["url"], "data:image/png;base64,\(pngBytes.base64EncodedString())")
    }

    // MARK: - Loopback & Blocked Port Enforcement

    func testLoopbackAndBlockedPortEnforcement() async {
        XCTAssertTrue(OpenAICompatClient.isValidLoopbackURL(URL(string: "http://127.0.0.1:8895/v1")!))
        XCTAssertTrue(OpenAICompatClient.isValidLoopbackURL(URL(string: "http://localhost:8895/v1")!))
        XCTAssertTrue(OpenAICompatClient.isValidLoopbackURL(URL(string: "http://[::1]:8895/v1")!))
        XCTAssertTrue(OpenAICompatClient.isValidLoopbackURL(URL(string: "https://127.0.0.1:8443/v1")!))

        XCTAssertFalse(OpenAICompatClient.isValidLoopbackURL(URL(string: "https://api.openai.com/v1")!))
        XCTAssertFalse(OpenAICompatClient.isValidLoopbackURL(URL(string: "http://192.168.1.50:8895/v1")!))
        XCTAssertFalse(OpenAICompatClient.isValidLoopbackURL(URL(string: "ftp://127.0.0.1:8895/v1")!))
        XCTAssertFalse(OpenAICompatClient.isValidLoopbackURL(URL(string: "http://127.0.0.1:3773/v1")!))
        XCTAssertFalse(OpenAICompatClient.isValidLoopbackURL(URL(string: "http://localhost:3774/v1")!))

        let blockedPortClient = OpenAICompatClient(baseURL: URL(string: "http://127.0.0.1:3773/v1")!)
        let blockedProbe = await blockedPortClient.probe()
        XCTAssertFalse(blockedProbe.ready)
        XCTAssertTrue(blockedProbe.reason?.contains("Blocked") == true)

        let remoteClient = OpenAICompatClient(baseURL: URL(string: "https://example.com/v1")!)
        do {
            _ = try await remoteClient.streamChat(
                InferenceChatRequest(backend: .studioBroker, modelId: "x", messages: [.user("hi")])
            ) { _ in }
            XCTFail("Expected securityViolation for non-loopback URL")
        } catch let error as InferenceError {
            if case .securityViolation = error {
                // Expected
            } else {
                XCTFail("Expected securityViolation, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        do {
            _ = try await blockedPortClient.streamChat(
                InferenceChatRequest(backend: .studioBroker, modelId: "x", messages: [.user("hi")])
            ) { _ in }
            XCTFail("Expected securityViolation for blocked port 3773")
        } catch let error as InferenceError {
            if case .securityViolation = error {
                // Expected
            } else {
                XCTFail("Expected securityViolation, got \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
