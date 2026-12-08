import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

// MARK: - Local Mock Pi RPC Harness

private final class ParityMockPiRPCSession: PiRPCSession, @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<Data>.Continuation
    let incomingLines: AsyncStream<Data>

    private var _alive = true
    private var _sentLines: [Data] = []
    private let onCommand: (@Sendable ([String: Any], ParityMockPiRPCSession) -> Void)?

    init(onCommand: (@Sendable ([String: Any], ParityMockPiRPCSession) -> Void)? = nil) {
        var captured: AsyncStream<Data>.Continuation!
        self.incomingLines = AsyncStream<Data> { cont in
            captured = cont
        }
        self.continuation = captured
        self.onCommand = onCommand
    }

    var isAlive: Bool {
        get async {
            lock.withLock { _alive }
        }
    }

    var sentObjects: [[String: Any]] {
        lock.lock()
        let lines = _sentLines
        lock.unlock()
        return lines.compactMap { data in
            var trimmed = data
            if trimmed.last == 0x0A { trimmed.removeLast() }
            return (try? JSONSerialization.jsonObject(with: trimmed)) as? [String: Any]
        }
    }

    func sendLine(_ line: Data) async throws {
        let aliveNow: Bool = {
            lock.lock()
            defer { lock.unlock() }
            guard _alive else { return false }
            _sentLines.append(line)
            return true
        }()
        guard aliveNow else {
            throw InferenceError.transportFailure("Mock Pi session terminated")
        }

        var trimmed = line
        if trimmed.last == 0x0A { trimmed.removeLast() }
        if let json = try? JSONSerialization.jsonObject(with: trimmed) as? [String: Any] {
            onCommand?(json, self)
        }
    }

    func emitJSON(_ object: [String: Any]) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: []) {
            continuation.yield(data)
        }
    }

    func terminate() async {
        lock.withLock { _alive = false }
        continuation.finish()
    }

    func recentStderr() async -> String { "" }
}

private final class ParityMockPiRPCTransport: PiRPCTransport, @unchecked Sendable {
    private let version: String
    private let sessionFactory: @Sendable () -> ParityMockPiRPCSession

    init(
        version: String = "pi 1.0.0",
        sessionFactory: @escaping @Sendable () -> ParityMockPiRPCSession
    ) {
        self.version = version
        self.sessionFactory = sessionFactory
    }

    func probeVersion(executablePath: String, timeoutSeconds: Double) async -> Result<String, Error> {
        .success(version)
    }

    func spawn(
        executablePath: String,
        arguments: [String],
        workingDirectory: String,
        environment: [String: String]
    ) async throws -> PiRPCSession {
        sessionFactory()
    }
}

private final class ParityTokenCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String] = []

    func append(_ token: String) {
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return tokens.joined()
    }
}

// MARK: - Cross-Backend Parity Tests

final class CrossBackendParityTests: XCTestCase {
    private let allBackends: [InferenceBackend] = [.studioBroker, .piT3, .piMaple]
    private let fullScreenshotJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x11, 0x22, 0x33])
    private let markedCropJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x44, 0x55, 0x66])
    private let cleanCropJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x77, 0x88, 0x99])
    private let envContext = "for reference, the user's current local date and time is Tuesday, December 8, 2026 at 2:00 PM."

    private let screenContext = ConversationRouter.Context(
        visionModeSelected: true,
        screenAvailable: true,
        previousTurnUsedScreen: false,
        hasConversationHistory: false
    )

    private func makeCatalog(mapleHasVision: Bool = true) -> ProviderCatalog {
        let studioModels = [
            InferenceModelDescriptor(id: "gemma-4-e4b-it-OptiQ-4bit", name: "Gemma 4 E4B", backend: .studioBroker, provider: "omlx", supportsVision: true),
            InferenceModelDescriptor(id: "Qwen4-35B-A3B-oQ8e-mtp", name: "Qwen4 35B", backend: .studioBroker, provider: "omlx", supportsVision: true),
            InferenceModelDescriptor(id: "llama-3.3-70b-instruct", name: "Llama 3.3 70B", backend: .studioBroker, provider: "omlx", supportsVision: false),
        ]
        let piT3Models = [
            InferenceModelDescriptor(id: "claude-sonnet-4", name: "Claude Sonnet 4", backend: .piT3, provider: "anthropic", supportsVision: true),
            InferenceModelDescriptor(id: "gemma-4-31b", name: "Gemma 4 31B", backend: .piT3, provider: "google", supportsVision: true),
            InferenceModelDescriptor(id: "qwen-2.5-72b", name: "Qwen 2.5 72B", backend: .piT3, provider: "local", supportsVision: false),
        ]
        let piMapleModels: [InferenceModelDescriptor] = mapleHasVision ? [
            InferenceModelDescriptor(id: "kimi-k2.5", name: "Kimi K2.5", backend: .piMaple, provider: "maple", supportsVision: true),
            InferenceModelDescriptor(id: "gemma-4-31b", name: "Gemma 4 31B", backend: .piMaple, provider: "maple", supportsVision: true),
            InferenceModelDescriptor(id: "llama-3.3-70b", name: "Llama 3.3 70B", backend: .piMaple, provider: "maple", supportsVision: false),
        ] : [
            InferenceModelDescriptor(id: "llama-3.3-70b", name: "Llama 3.3 70B", backend: .piMaple, provider: "maple", supportsVision: false),
            InferenceModelDescriptor(id: "deepseek-r1", name: "DeepSeek R1", backend: .piMaple, provider: "maple", supportsVision: false),
        ]

        return ProviderCatalog(statuses: [
            .studioBroker: ProviderStatus(backend: .studioBroker, ready: true, models: studioModels, defaultModel: "gemma-4-e4b-it-OptiQ-4bit"),
            .piT3: ProviderStatus(backend: .piT3, ready: true, models: piT3Models, defaultModel: "claude-sonnet-4"),
            .piMaple: ProviderStatus(backend: .piMaple, ready: true, models: piMapleModels, defaultModel: piMapleModels.first?.id),
        ])
    }

    /// Runs a planned request through the backend's real encoder/RPC client:
    /// - For Studio Broker: encodes with `OpenAICompatClient.buildChatURLRequest`, parses simulated SSE chunks via `OpenAICompatClient.parseSSEDelta`.
    /// - For T3 Pi / T3 Maple: executes `PiHarnessClient.streamChat` against a `ParityMockPiRPCSession` that emits a realistic `role: "user"` `message_end` prompt echo before the assistant chunks.
    private func dispatchThroughBackend(
        backend: InferenceBackend,
        target: PlannedRoleTarget,
        messages: [InferenceChatMessage],
        resetSession: Bool = false,
        turnHeader: String? = nil,
        replyChunks: [String]
    ) async throws -> (
        finalText: String,
        streamedText: String,
        studioURLRequest: URLRequest?,
        piPromptCommand: [String: Any]?
    ) {
        let request = InferenceChatRequest(
            backend: backend,
            provider: target.providerName,
            modelId: target.modelId,
            messages: messages,
            thinkingLevel: .off,
            numCtx: LocalModels.defaultContextWindow,
            temperature: 0.3,
            resetSession: resetSession,
            turn: turnHeader
        )

        switch backend {
        case .studioBroker:
            let urlRequest = try OpenAICompatClient.buildChatURLRequest(request)
            var streamed = ""
            for chunk in replyChunks {
                let payloadData = try JSONSerialization.data(withJSONObject: [
                    "choices": [["delta": ["content": chunk]]],
                ])
                let sseLine = "data: " + String(decoding: payloadData, as: UTF8.self)
                if let delta = OpenAICompatClient.parseSSEDelta(line: sseLine) {
                    streamed += delta
                }
            }
            XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: "data: [DONE]"))
            return (
                streamed.trimmingCharacters(in: .whitespacesAndNewlines),
                streamed,
                urlRequest,
                nil
            )

        case .piT3, .piMaple:
            let fullReply = replyChunks.joined()
            let session = ParityMockPiRPCSession { cmd, session in
                let type = cmd["type"] as? String
                let id = cmd["id"] as? String
                switch type {
                case "new_session", "set_model", "set_thinking_level":
                    session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
                case "prompt":
                    let promptBody = cmd["message"] as? String ?? ""
                    session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                    // Realistic Pi echo: emits user's full prompt (containing "you are localclicky") first.
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "user", "content": promptBody],
                    ])
                    for chunk in replyChunks {
                        session.emitJSON([
                            "type": "message_update",
                            "assistantMessageEvent": ["type": "text_delta", "delta": chunk],
                        ])
                    }
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "assistant", "content": fullReply, "stopReason": "stop"],
                    ])
                    session.emitJSON(["type": "agent_settled"])
                default:
                    break
                }
            }

            let transport = ParityMockPiRPCTransport(version: "\(backend.rawValue) 1.0.0") { session }
            let client = PiHarnessClient(
                backend: backend,
                transport: transport,
                workingDirectory: "/Users/tester/code/LocalClicky",
                homeDirectory: "/Users/tester"
            )
            let collector = ParityTokenCollector()
            let result = try await client.streamChat(request) { token in
                collector.append(token)
            }
            let promptCommand = session.sentObjects.first { ($0["type"] as? String) == "prompt" }
            await client.shutdown()
            return (result.text, collector.text, nil, promptCommand)
        }
    }

    private func speakableFromStream(_ rawResponse: String) -> String {
        let prefix = SpokenTextSegmenter.speakablePrefix(rawResponse)
        var alreadySpoken = 0
        var spoken: [String] = []
        if let (sentence, newLength) = SpokenTextSegmenter.nextCompleteSentences(
            speakable: prefix,
            alreadySpoken: alreadySpoken
        ) {
            spoken.append(sentence)
            alreadySpoken = newLength
        }
        let remainder = SpokenTextSegmenter.remainder(speakable: prefix, alreadySpoken: alreadySpoken)
        if !remainder.isEmpty {
            spoken.append(remainder)
        }
        return SpokenTextSanitizer.sanitize(spoken.joined(separator: " "))
    }

    // MARK: - 1. Plain non-vision questions across all backends

    func testPlainNonVisionQuestionsRouteToTextAndAnswerCleanlyAcrossAllBackends() async throws {
        let prompts = [
            "is there a quick way to learn rust",
            "where do penguins live",
            "what is a magnetic field",
            "help me plan this week",
            "what makes the beatles iconic",
        ]
        // Even with zero vision models on Maple, plain text questions must work seamlessly.
        let catalog = makeCatalog(mapleHasVision: false)

        for transcript in prompts {
            let route = DrawingRouting.route(
                transcript: transcript,
                context: screenContext,
                hasUsableInk: false,
                drawingEnabled: true
            )
            XCTAssertEqual(route, .text, "Expected .text for \(transcript)")

            for backend in allBackends {
                let status = try XCTUnwrap(catalog.status(for: backend))
                let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                    role: .chat,
                    backend: backend,
                    requiresVision: false,
                    status: status,
                    catalog: catalog,
                    selectedModelId: nil,
                    selectedProfile: nil
                )

                let planned = TurnPromptPlanner.build(
                    TurnPromptInput(
                        transcript: transcript,
                        modelId: target.modelId,
                        environmentContext: envContext,
                        baseTurnLabel: TurnPromptPlanner.baseTurnLabel(
                            wantsPointing: false,
                            performClick: false,
                            wantsDrawing: false,
                            wantsSketch: false,
                            useScreen: false
                        )
                    )
                )
                XCTAssertTrue(planned.userImages.isEmpty)
                XCTAssertEqual(planned.turnLabel, "Chat")
                XCTAssertEqual(planned.messages.count, 2)
                XCTAssertTrue(planned.messages[0].content.hasPrefix(LocalPrompts.textVoiceResponse))
                XCTAssertEqual(planned.messages[1].content, transcript)

                let dispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: planned.messages,
                    replyChunks: ["here is ", "a quick answer."]
                )

                if let urlRequest = dispatched.studioURLRequest {
                    XCTAssertNil(urlRequest.value(forHTTPHeaderField: InferenceTurnHeader.headerName))
                    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
                    let jsonMessages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                    XCTAssertEqual(jsonMessages[1]["content"] as? String, transcript)
                }
                if let promptCmd = dispatched.piPromptCommand {
                    XCTAssertNil(promptCmd["images"])
                    let sentMessage = promptCmd["message"] as? String ?? ""
                    XCTAssertTrue(sentMessage.contains(transcript))
                }

                XCTAssertEqual(dispatched.finalText, "here is a quick answer.")
                XCTAssertFalse(dispatched.streamedText.lowercased().contains("you are localclicky"))
                XCTAssertEqual(speakableFromStream(dispatched.finalText), "here is a quick answer.")
            }
        }
    }

    // MARK: - 2. Circled question sends marked crop and answers directly

    func testCircledQuestionSendsMarkedCropAndAnswersDirectlyAcrossAllBackends() async throws {
        let transcript = "how do I fix this timeout?"
        let route = DrawingRouting.route(
            transcript: transcript,
            context: screenContext,
            hasUsableInk: true,
            drawingEnabled: true
        )
        XCTAssertEqual(route, .screen)

        let inkPlan = try XCTUnwrap(InkTurnPolicy.plan(transcript: transcript, hasUsableInk: true, wantsGrounding: false))
        XCTAssertEqual(inkPlan.kind, .explain)
        XCTAssertEqual(inkPlan.turnHeader, InferenceTurnHeader.inkExplain)
        XCTAssertTrue(inkPlan.sendsHistory)
        XCTAssertTrue(inkPlan.sendsAccessibilityBlock)

        let catalog = makeCatalog(mapleHasVision: true)
        let history = [TurnHistoryExchange(userTranscript: "what time is it", assistantResponse: "it is two pm")]
        let inkInput = TurnInkInput(
            markKind: .circle,
            markerColourName: "yellow",
            gestureSummary: "circled near the center",
            accessibilityBlock: "- static text \"ETIMEDOUT connecting to 127.0.0.1:8895\"",
            markedCropImageData: markedCropJPEG,
            cleanCropImageData: cleanCropJPEG
        )

        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .grounding,
                backend: backend,
                requiresVision: true,
                status: status,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )

            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: transcript,
                    inkPlan: inkPlan,
                    usableInk: inkInput,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    environmentContext: envContext,
                    conversationHistory: history,
                    baseTurnLabel: "Screen"
                )
            )

            XCTAssertEqual(planned.userImages, [markedCropJPEG])
            XCTAssertFalse(planned.inkCloseUpAttached)
            XCTAssertEqual(planned.turnLabel, "Ink (1 img)")
            XCTAssertEqual(planned.messages.count, 4)
            XCTAssertEqual(planned.messages[0].content, SelectionContext.inkQuestionSystemPrompt)
            XCTAssertEqual(planned.messages[1].content, "what time is it")
            XCTAssertEqual(planned.messages[2].content, "it is two pm")
            XCTAssertTrue(planned.messages[3].content.hasPrefix("Question to answer about the circled item: how do I fix this timeout?"))
            XCTAssertTrue(planned.messages[3].content.contains("ETIMEDOUT connecting to 127.0.0.1:8895"))

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                resetSession: true,
                turnHeader: inkPlan.turnHeader,
                replyChunks: ["make sure the local broker is running on port 8895, ", "then retry the request."]
            )

            if let urlRequest = dispatched.studioURLRequest {
                XCTAssertEqual(urlRequest.value(forHTTPHeaderField: InferenceTurnHeader.headerName), "ink-explain")
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
                let jsonMessages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                XCTAssertEqual(jsonMessages.count, 4)
                let contentParts = try XCTUnwrap(jsonMessages[3]["content"] as? [[String: Any]])
                let imagePart = try XCTUnwrap(contentParts.first { ($0["type"] as? String) == "image_url" })
                let imageURL = try XCTUnwrap((imagePart["image_url"] as? [String: String])?["url"])
                XCTAssertEqual(imageURL, "data:image/jpeg;base64,\(markedCropJPEG.base64EncodedString())")
            }

            if let promptCmd = dispatched.piPromptCommand {
                let sentMessage = promptCmd["message"] as? String ?? ""
                XCTAssertTrue(sentMessage.contains("[LocalClicky instructions"))
                XCTAssertTrue(sentMessage.contains("[Prior conversation]"))
                XCTAssertTrue(sentMessage.contains("user: what time is it"))
                XCTAssertTrue(sentMessage.contains("[Current user request"))
                XCTAssertTrue(sentMessage.contains("Question to answer about the circled item: how do I fix this timeout?"))

                let images = try XCTUnwrap(promptCmd["images"] as? [[String: Any]])
                XCTAssertEqual(images.count, 1)
                XCTAssertEqual(images[0]["mimeType"] as? String, "image/jpeg")
                XCTAssertEqual(images[0]["data"] as? String, markedCropJPEG.base64EncodedString())
            }

            XCTAssertFalse(dispatched.streamedText.lowercased().contains("you are localclicky"))
            XCTAssertEqual(
                speakableFromStream(dispatched.finalText),
                "make sure the local broker is running on port 8895, then retry the request."
            )
        }
    }

    // MARK: - 3. Circled naming preserves pinned inkDescribe

    func testCircledNamingPreservesPinnedInkDescribeAcrossAllBackends() async throws {
        let transcript = "what is this?"
        let route = DrawingRouting.route(
            transcript: transcript,
            context: screenContext,
            hasUsableInk: true,
            drawingEnabled: true
        )
        XCTAssertEqual(route, .screen)

        let inkPlan = try XCTUnwrap(InkTurnPolicy.plan(transcript: transcript, hasUsableInk: true, wantsGrounding: false))
        XCTAssertEqual(inkPlan.kind, .naming)
        XCTAssertEqual(inkPlan.turnHeader, InferenceTurnHeader.inkDescribe)
        XCTAssertFalse(inkPlan.sendsHistory)
        XCTAssertFalse(inkPlan.sendsAccessibilityBlock)

        let catalog = makeCatalog(mapleHasVision: true)
        let history = [TurnHistoryExchange(userTranscript: "earlier question", assistantResponse: "earlier reply")]
        let inkInput = TurnInkInput(
            markKind: .circle,
            markerColourName: "yellow",
            gestureSummary: "circled near the top right",
            accessibilityBlock: "- button \"Save\" (AXButton)",
            markedCropImageData: markedCropJPEG,
            cleanCropImageData: cleanCropJPEG
        )

        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .vision,
                backend: backend,
                requiresVision: true,
                status: status,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )

            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: transcript,
                    inkPlan: inkPlan,
                    usableInk: inkInput,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    environmentContext: envContext,
                    customSystemPrompt: "extra custom instruction that naming must omit",
                    conversationHistory: history,
                    baseTurnLabel: "Screen"
                )
            )

            XCTAssertEqual(planned.messages.count, 2, "Naming must omit conversation history")
            XCTAssertEqual(planned.messages[0].content, LocalPrompts.inkDescribe)
            XCTAssertEqual(planned.userImages, [markedCropJPEG])
            XCTAssertFalse(planned.messages[1].content.contains("AXButton"), "Naming must omit Accessibility block")
            XCTAssertTrue(planned.messages[1].content.contains("the marked thing is inside the ring."))

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                resetSession: true,
                turnHeader: inkPlan.turnHeader,
                replyChunks: ["that's the ", "save button."]
            )

            if let urlRequest = dispatched.studioURLRequest {
                XCTAssertEqual(urlRequest.value(forHTTPHeaderField: InferenceTurnHeader.headerName), "ink-describe")
            }
            if let promptCmd = dispatched.piPromptCommand {
                let sentMessage = promptCmd["message"] as? String ?? ""
                XCTAssertFalse(sentMessage.contains("[Prior conversation]"))
                let images = try XCTUnwrap(promptCmd["images"] as? [[String: Any]])
                XCTAssertEqual(images.count, 1)
                XCTAssertEqual(images[0]["data"] as? String, markedCropJPEG.base64EncodedString())
            }

            XCTAssertEqual(speakableFromStream(dispatched.finalText), "that's the save button.")
        }
    }

    // MARK: - 4. Plain & circled pointing across backends and coordinate spaces

    func testCircledPointingAndScreenPointingWorkAcrossAllBackendsAndCoordinateSpaces() async throws {
        let catalog = makeCatalog(mapleHasVision: true)
        let history = [TurnHistoryExchange(userTranscript: "hi", assistantResponse: "hello")]
        let inkInput = TurnInkInput(
            markKind: .circle,
            markerColourName: "yellow",
            gestureSummary: "circled near the bottom",
            accessibilityBlock: "- button \"Save\"",
            markedCropImageData: markedCropJPEG,
            cleanCropImageData: cleanCropJPEG
        )

        let rawPixelModels: [InferenceBackend: String] = [
            .studioBroker: "Qwen4-35B-A3B-oQ8e-mtp",
            .piT3: "claude-sonnet-4",
            .piMaple: "kimi-k2.5",
        ]
        let norm1000Models: [InferenceBackend: String] = [
            .studioBroker: "gemma-4-e4b-it-OptiQ-4bit",
            .piT3: "gemma-4-31b",
            .piMaple: "gemma-4-31b",
        ]

        let scenarios: [(label: String, transcript: String, ink: TurnInkInput?)] = [
            ("plain-pointing", "where is the settings button", nil),
            ("circled-pointing", "point at the save button here", inkInput),
        ]

        for scenario in scenarios {
            let route = DrawingRouting.route(
                transcript: scenario.transcript,
                context: screenContext,
                hasUsableInk: scenario.ink != nil,
                drawingEnabled: true
            )
            XCTAssertEqual(route, .screenPoint, "Expected .screenPoint for \(scenario.label)")

            let inkPlan = InkTurnPolicy.plan(
                transcript: scenario.transcript,
                hasUsableInk: scenario.ink != nil,
                wantsGrounding: true
            )
            XCTAssertNil(inkPlan)

            for backend in allBackends {
                let status = try XCTUnwrap(catalog.status(for: backend))

                for isNorm1000 in [false, true] {
                    let chosenModelId = try XCTUnwrap(isNorm1000 ? norm1000Models[backend] : rawPixelModels[backend])
                    let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                        role: .grounding,
                        backend: backend,
                        requiresVision: true,
                        status: status,
                        catalog: catalog,
                        selectedModelId: chosenModelId,
                        selectedProfile: nil
                    )
                    XCTAssertEqual(target.modelId, chosenModelId)

                    let planned = TurnPromptPlanner.build(
                        TurnPromptInput(
                            transcript: scenario.transcript,
                            wantsPointing: true,
                            inkPlan: nil,
                            usableInk: scenario.ink,
                            screenshotImageData: fullScreenshotJPEG,
                            screenshotWidthInPixels: 1920,
                            screenshotHeightInPixels: 1080,
                            modelId: target.modelId,
                            environmentContext: envContext,
                            conversationHistory: history,
                            baseTurnLabel: "Point"
                        )
                    )

                    // Both plain and circled pointing MUST attach the full screenshot (not cropped!) and omit history.
                    XCTAssertEqual(planned.userImages, [fullScreenshotJPEG], "\(scenario.label) on \(backend)")
                    XCTAssertEqual(planned.messages.count, 2, "Pointing must omit history")
                    XCTAssertEqual(
                        planned.messages[0].content,
                        LocalPrompts.screenPointResponse(imageWidthInPixels: 1920, imageHeightInPixels: 1080)
                    )
                    if scenario.ink != nil {
                        XCTAssertTrue(planned.messages[1].content.contains("the user drew on the screen with a yellow marker"))
                    }

                    let replyWithTag = isNorm1000
                        ? "click the save button. [POINT:750,500:save button]"
                        : "click the save button. [POINT:1440,540:save button]"

                    let dispatched = try await dispatchThroughBackend(
                        backend: backend,
                        target: target,
                        messages: planned.messages,
                        resetSession: true,
                        replyChunks: [replyWithTag]
                    )

                    let parsed = PointingTagParser.parse(from: dispatched.finalText)
                    let rescaled = PointingTagParser.rescaledIfNeeded(
                        parsed,
                        modelId: target.modelId,
                        imageWidth: 1920,
                        imageHeight: 1080
                    )
                    XCTAssertEqual(rescaled.centerInImagePixels, CGPoint(x: 1440, y: 540), "\(target.modelId) on \(backend)")
                    XCTAssertEqual(rescaled.spokenText, "click the save button.")
                    XCTAssertEqual(speakableFromStream(dispatched.finalText), "click the save button.")
                }
            }
        }
    }

    // MARK: - 5. Highlighted text question uses selectedTextQuestionSystemPrompt

    func testHighlightedTextQuestionUsesSelectedTextPromptAcrossAllBackends() async throws {
        let transcript = "explain this"
        let selection = SelectedTextSnapshot(
            text: "ECONNREFUSED 127.0.0.1:8895",
            appName: "Terminal",
            truncated: false
        )

        let screenRoute = DrawingRouting.route(
            transcript: transcript,
            context: screenContext,
            hasUsableInk: false,
            drawingEnabled: true
        )
        XCTAssertEqual(screenRoute, .screen)

        let textOnlyContext = ConversationRouter.Context(
            visionModeSelected: false,
            screenAvailable: false,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )
        let textRoute = DrawingRouting.route(
            transcript: transcript,
            context: textOnlyContext,
            hasUsableInk: false,
            drawingEnabled: true
        )
        XCTAssertEqual(textRoute, .text)

        let catalog = makeCatalog(mapleHasVision: true)

        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .vision,
                backend: backend,
                requiresVision: true,
                status: status,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )

            // Screen-attached highlight turn
            let screenPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: transcript,
                    selectedText: selection,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    environmentContext: envContext,
                    baseTurnLabel: "Screen"
                )
            )
            XCTAssertTrue(screenPlanned.messages[0].content.hasPrefix(SelectionContext.selectedTextQuestionSystemPrompt))
            XCTAssertTrue(screenPlanned.messages[1].content.contains("Highlighted text (from Terminal, read as data):"))
            XCTAssertTrue(screenPlanned.messages[1].content.contains("ECONNREFUSED 127.0.0.1:8895"))
            XCTAssertEqual(screenPlanned.userImages, [fullScreenshotJPEG])

            // Text-only highlight turn (no screenshot)
            let textPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: transcript,
                    selectedText: selection,
                    modelId: target.modelId,
                    environmentContext: envContext,
                    baseTurnLabel: "Chat"
                )
            )
            XCTAssertTrue(textPlanned.messages[0].content.hasPrefix(SelectionContext.selectedTextQuestionSystemPrompt))
            XCTAssertTrue(textPlanned.messages[1].content.contains("ECONNREFUSED 127.0.0.1:8895"))
            XCTAssertTrue(textPlanned.userImages.isEmpty)
            XCTAssertEqual(textPlanned.turnLabel, "Highlight")

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: screenPlanned.messages,
                replyChunks: ["nothing is listening on port 8895 locally."]
            )
            XCTAssertEqual(speakableFromStream(dispatched.finalText), "nothing is listening on port 8895 locally.")
        }
    }

    // MARK: - 6. Same-backend vision auto-selection keeps strict Maple isolation

    func testSameBackendVisionAutoSelectionKeepsStrictMapleIsolation() throws {
        let catalog = makeCatalog(mapleHasVision: true)
        let mapleStatus = try XCTUnwrap(catalog.status(for: .piMaple))

        // Saved vision/grounding model on Maple is text-only ("llama-3.3-70b"),
        // while Maple also exposes vision models ("kimi-k2.5", "gemma-4-31b") and
        // Studio / T3 Pi exist in the catalog.
        let resolvedVision = try TurnTargetPlanner.resolveVisionAwareTarget(
            role: .vision,
            backend: .piMaple,
            requiresVision: true,
            status: mapleStatus,
            catalog: catalog,
            selectedModelId: "llama-3.3-70b",
            selectedProfile: nil
        )
        XCTAssertEqual(resolvedVision.backend, .piMaple)
        XCTAssertEqual(resolvedVision.modelId, "kimi-k2.5")
        XCTAssertTrue(resolvedVision.supportsVision)

        let resolvedGrounding = try TurnTargetPlanner.resolveVisionAwareTarget(
            role: .grounding,
            backend: .piMaple,
            requiresVision: true,
            status: mapleStatus,
            catalog: catalog,
            selectedModelId: "llama-3.3-70b",
            selectedProfile: nil
        )
        XCTAssertEqual(resolvedGrounding.backend, .piMaple)
        XCTAssertEqual(resolvedGrounding.modelId, "kimi-k2.5")
        XCTAssertTrue(resolvedGrounding.supportsVision)

        // An explicit text-only ModelProfile on Maple must NOT silently switch away from the user's profile or cross backends.
        let textOnlyProfile = ModelProfile(
            name: "Maple Text Only",
            backend: .piMaple,
            provider: "maple",
            baseModelId: "llama-3.3-70b",
            roles: [.vision],
            supportsVision: false
        )
        XCTAssertThrowsError(
            try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .vision,
                backend: .piMaple,
                requiresVision: true,
                status: mapleStatus,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: textOnlyProfile
            )
        ) { error in
            XCTAssertEqual(error as? InferenceError, .visionUnsupported("Maple Text Only does not support vision."))
        }

        XCTAssertFalse(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .piMaple))
    }

    // MARK: - 7. Maple with zero vision models fallback matrix

    func testMapleWithZeroVisionModelsFallbackMatrix() async throws {
        let catalog = makeCatalog(mapleHasVision: false)
        let mapleStatus = try XCTUnwrap(catalog.status(for: .piMaple))

        // Verify vision resolution throws visionUnsupported on Maple even though Studio & Pi T3 have vision models.
        XCTAssertThrowsError(
            try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .vision,
                backend: .piMaple,
                requiresVision: true,
                status: mapleStatus,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
        ) { error in
            XCTAssertEqual(error as? InferenceError, .visionUnsupported("llama-3.3-70b on T3 Maple does not support vision."))
        }
        XCTAssertFalse(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .piMaple))

        let chatTarget = try TurnTargetPlanner.resolveVisionAwareTarget(
            role: .chat,
            backend: .piMaple,
            requiresVision: false,
            status: mapleStatus,
            catalog: catalog,
            selectedModelId: nil,
            selectedProfile: nil
        )
        XCTAssertEqual(chatTarget.backend, .piMaple)
        XCTAssertEqual(chatTarget.modelId, "llama-3.3-70b")

        // 1) Plain question (routed to .screen by "what is this" without ink) -> answerAsText(showAppTextNotice: false)
        XCTAssertEqual(
            TurnTargetPlanner.decideMapleNoVisionFallback(
                wantsGrounding: false,
                wantsSketch: false,
                hasUsableInk: false,
                hasSelectedText: false,
                inkAccessibilityBlock: nil
            ),
            .answerAsText(showAppTextNotice: false)
        )
        let plainFallback = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "what is three times five",
                modelId: chatTarget.modelId,
                mapleTextOnlyFallbackFromScreen: true,
                environmentContext: envContext,
                baseTurnLabel: "Screen"
            )
        )
        XCTAssertTrue(plainFallback.userImages.isEmpty)
        XCTAssertEqual(plainFallback.turnLabel, "Chat (no vision)")
        XCTAssertTrue(plainFallback.messages[0].content.hasPrefix(LocalPrompts.textVoiceResponse))

        let plainDispatched = try await dispatchThroughBackend(
            backend: .piMaple,
            target: chatTarget,
            messages: plainFallback.messages,
            replyChunks: ["fifteen."]
        )
        XCTAssertEqual(plainDispatched.finalText, "fifteen.")

        // 2) Highlighted text question -> answerAsText + selectedTextQuestionSystemPrompt
        let selection = SelectedTextSnapshot(text: "Error: port 8895 already in use", appName: "Terminal")
        XCTAssertEqual(
            TurnTargetPlanner.decideMapleNoVisionFallback(
                wantsGrounding: false,
                wantsSketch: false,
                hasUsableInk: false,
                hasSelectedText: true,
                inkAccessibilityBlock: nil
            ),
            .answerAsText(showAppTextNotice: false)
        )
        let highlightFallback = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "explain this",
                selectedText: selection,
                modelId: chatTarget.modelId,
                mapleTextOnlyFallbackFromScreen: true,
                environmentContext: envContext,
                baseTurnLabel: "Screen"
            )
        )
        XCTAssertTrue(highlightFallback.userImages.isEmpty)
        XCTAssertTrue(highlightFallback.messages[0].content.hasPrefix(SelectionContext.selectedTextQuestionSystemPrompt))
        XCTAssertTrue(highlightFallback.messages[1].content.contains("Error: port 8895 already in use"))

        // 3) Circled area with trivial AX ("T3 Code" < 24 chars) -> refuse
        let trivialDecision = TurnTargetPlanner.decideMapleNoVisionFallback(
            wantsGrounding: false,
            wantsSketch: false,
            hasUsableInk: true,
            hasSelectedText: false,
            inkAccessibilityBlock: "T3 Code"
        )
        if case .refuse(let message) = trivialDecision {
            XCTAssertTrue(message.contains("highlight the text directly"))
        } else {
            XCTFail("Expected .refuse for trivial AX without selection, got \(trivialDecision)")
        }

        // 4) Circled area with substantive AX (>= 24 chars) -> answerAsText(showAppTextNotice: true) + hasScreenshot: false
        let substantiveAX = "- static text \"ETIMEDOUT: connection timed out after 5000 ms\""
        XCTAssertEqual(
            TurnTargetPlanner.decideMapleNoVisionFallback(
                wantsGrounding: false,
                wantsSketch: false,
                hasUsableInk: true,
                hasSelectedText: false,
                inkAccessibilityBlock: substantiveAX
            ),
            .answerAsText(showAppTextNotice: true)
        )
        let axInkPlan = InkTurnPolicy.plan(transcript: "why did this fail?", hasUsableInk: true, wantsGrounding: false)
        let axFallback = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "why did this fail?",
                inkPlan: axInkPlan,
                usableInk: TurnInkInput(
                    markKind: .circle,
                    markerColourName: "yellow",
                    gestureSummary: "circled near center",
                    accessibilityBlock: substantiveAX,
                    markedCropImageData: markedCropJPEG
                ),
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: chatTarget.modelId,
                mapleTextOnlyFallbackFromScreen: true,
                environmentContext: envContext,
                baseTurnLabel: "Screen"
            )
        )
        XCTAssertTrue(axFallback.userImages.isEmpty)
        XCTAssertEqual(axFallback.turnLabel, "Ink→Text")
        XCTAssertEqual(axFallback.messages[0].content, SelectionContext.selectedTextQuestionSystemPrompt)
        XCTAssertFalse(axFallback.messages[1].content.contains("screenshot"))
        XCTAssertTrue(axFallback.messages[1].content.contains("ETIMEDOUT: connection timed out after 5000 ms"))

        // 5) Pointing or sketching -> refuse
        let pointingDecision = TurnTargetPlanner.decideMapleNoVisionFallback(
            wantsGrounding: true,
            wantsSketch: false,
            hasUsableInk: false,
            hasSelectedText: false,
            inkAccessibilityBlock: substantiveAX
        )
        if case .refuse(let message) = pointingDecision {
            XCTAssertTrue(message.contains("pointing or drawing"))
        } else {
            XCTFail("Expected .refuse for pointing on Maple without vision")
        }

        let sketchDecision = TurnTargetPlanner.decideMapleNoVisionFallback(
            wantsGrounding: false,
            wantsSketch: true,
            hasUsableInk: false,
            hasSelectedText: false,
            inkAccessibilityBlock: nil
        )
        if case .refuse(let message) = sketchDecision {
            XCTAssertTrue(message.contains("pointing or drawing"))
        } else {
            XCTFail("Expected .refuse for sketching on Maple without vision")
        }
    }

    // MARK: - 8. SendGuard and SpokenTextSanitizer parity across all backends

    func testSendGuardAndSpokenSanitizerParityAcrossAllBackends() async throws {
        for sendPhrase in ["click send", "press the send button", "tap send"] {
            XCTAssertEqual(
                DrawingRouting.route(transcript: sendPhrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .refuseSend
            )
            XCTAssertEqual(
                DrawingRouting.route(transcript: sendPhrase, context: screenContext, hasUsableInk: true, drawingEnabled: true),
                .refuseSend
            )
        }
        XCTAssertFalse(SendGuard.mayPress(label: "Send"))
        XCTAssertFalse(SendGuard.mayPress(label: "Send (⌘Enter)"))
        XCTAssertFalse(SendGuard.mayPress(label: "Schedule send"))
        XCTAssertFalse(SendGuard.mayPress(label: "Discard draft"))

        let catalog = makeCatalog(mapleHasVision: true)
        let noisyChunks = [
            "<think>check internal notes first</think>",
            "**here is** the [status page](https://example.com/docs) ",
            "and see https://example.com/raw -> ",
            "it means port_8895 is ready! 🚀",
        ]
        let streamingNoisyChunks = [
            "<think>check internal notes</think>",
            "**here is** the status at https://example.com/raw -> ",
            "port_8895 is ready! 🚀 [POINT:120,240:status]",
        ]

        var sanitizedResults: [InferenceBackend: String] = [:]
        var streamedSanitizedResults: [InferenceBackend: String] = [:]
        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .chat,
                backend: backend,
                requiresVision: false,
                status: status,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: "summarize the status",
                    modelId: target.modelId,
                    environmentContext: envContext,
                    baseTurnLabel: "Chat"
                )
            )
            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                replyChunks: noisyChunks
            )
            let cleaned = SpokenTextSanitizer.sanitize(dispatched.finalText)
            sanitizedResults[backend] = cleaned

            XCTAssertFalse(cleaned.contains("<think>"))
            XCTAssertFalse(cleaned.contains("internal notes"))
            XCTAssertFalse(cleaned.contains("**"))
            XCTAssertFalse(cleaned.contains("https://"))
            XCTAssertFalse(cleaned.contains("🚀"))
            XCTAssertTrue(cleaned.contains("here is the status page"))
            XCTAssertTrue(cleaned.contains("to it means port 8895 is ready!"))

            let streamedDispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                replyChunks: streamingNoisyChunks
            )
            let streamedCleaned = speakableFromStream(streamedDispatched.finalText)
            streamedSanitizedResults[backend] = streamedCleaned
            XCTAssertFalse(streamedCleaned.contains("POINT"))
            XCTAssertFalse(streamedCleaned.contains("https://"))
            XCTAssertFalse(streamedCleaned.contains("<think>"))
            XCTAssertTrue(streamedCleaned.contains("here is the status at to port 8895 is ready!"))
        }

        XCTAssertEqual(sanitizedResults[.studioBroker], sanitizedResults[.piT3])
        XCTAssertEqual(sanitizedResults[.piT3], sanitizedResults[.piMaple])
        XCTAssertEqual(streamedSanitizedResults[.studioBroker], streamedSanitizedResults[.piT3])
        XCTAssertEqual(streamedSanitizedResults[.piT3], streamedSanitizedResults[.piMaple])
    }
}
