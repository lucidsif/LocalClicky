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
    private var accumulated = ""

    func append(_ token: String) -> String {
        lock.lock()
        tokens.append(token)
        accumulated += token
        let snapshot = accumulated
        lock.unlock()
        return snapshot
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
        thinkingLevel: ThinkingLevel = .off,
        resetSession: Bool = false,
        turnHeader: String? = nil,
        replyChunks: [String],
        onAccumulated: (@Sendable (String) -> Void)? = nil
    ) async throws -> (
        finalText: String,
        streamedText: String,
        studioURLRequest: URLRequest?,
        piPromptCommand: [String: Any]?,
        piSentCommands: [[String: Any]]
    ) {
        let request = InferenceChatRequest(
            backend: backend,
            provider: target.providerName,
            modelId: target.modelId,
            messages: messages,
            thinkingLevel: thinkingLevel,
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
                    onAccumulated?(streamed)
                }
            }
            XCTAssertNil(OpenAICompatClient.parseSSEDelta(line: "data: [DONE]"))
            return (
                streamed.trimmingCharacters(in: .whitespacesAndNewlines),
                streamed,
                urlRequest,
                nil,
                []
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
                let snapshot = collector.append(token)
                onAccumulated?(snapshot)
            }
            let sentCommands = session.sentObjects
            let promptCommand = sentCommands.first { ($0["type"] as? String) == "prompt" }
            await client.shutdown()
            return (result.text, collector.text, nil, promptCommand, sentCommands)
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
                        LocalPrompts.screenPointResponse(
                            imageWidthInPixels: 1920,
                            imageHeightInPixels: 1080,
                            normalized1000: isNorm1000
                        )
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

        // 4) Circled area with substantive AX (>= 24 chars) -> answerAsText(showAppTextNotice: false) + hasScreenshot: false
        // Never flash a contradictory "text-only" blue popup when Maple successfully answers from extracted app text.
        let substantiveAX = "- static text \"ETIMEDOUT: connection timed out after 5000 ms\""
        XCTAssertEqual(
            TurnTargetPlanner.decideMapleNoVisionFallback(
                wantsGrounding: false,
                wantsSketch: false,
                hasUsableInk: true,
                hasSelectedText: false,
                inkAccessibilityBlock: substantiveAX
            ),
            .answerAsText(showAppTextNotice: false)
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

    // MARK: - 9. Reasoning <think> blocks never leak into speech, pointing, or history

    func testReasoningThinkBlocksNeverLeakIntoSpeechPointingOrHistoryAcrossAllBackends() async throws {
        final class StreamTracker: @unchecked Sendable {
            private let lock = NSLock()
            var earlyPoints: [(accumulated: String, tag: PointingTag)] = []
            var emittedSentences: [String] = []
            var previousPrefix = ""
            var alreadySpoken = 0
            var sawEarlyDuringThink = false
            var sawSentenceDuringThink = false

            func record(accumulated: String, pointDetector: StreamingPointDetector) {
                lock.lock(); defer { lock.unlock() }
                let insideThink = !accumulated.contains("</think>")
                if let tag = pointDetector.feed(accumulated: accumulated) {
                    if insideThink { sawEarlyDuringThink = true }
                    earlyPoints.append((accumulated, tag))
                }
                let prefix = SpokenTextSegmenter.speakablePrefix(accumulated)
                XCTAssertTrue(prefix.hasPrefix(previousPrefix), "Non-monotonic prefix: \(prefix) vs \(previousPrefix)")
                XCTAssertFalse(prefix.contains("<"))
                XCTAssertFalse(prefix.lowercased().contains("think"))
                XCTAssertFalse(prefix.contains("example"))
                previousPrefix = prefix
                if let (sentence, nextLength) = SpokenTextSegmenter.nextCompleteSentences(
                    speakable: prefix,
                    alreadySpoken: alreadySpoken
                ) {
                    if insideThink { sawSentenceDuringThink = true }
                    emittedSentences.append(sentence)
                    alreadySpoken = nextLength
                }
            }

            func finish(finalText: String) -> [String] {
                lock.lock(); defer { lock.unlock() }
                let prefix = SpokenTextSegmenter.speakablePrefix(finalText)
                let rem = SpokenTextSegmenter.remainder(speakable: prefix, alreadySpoken: alreadySpoken)
                if !rem.isEmpty { emittedSentences.append(rem) }
                return emittedSentences
            }
        }

        let catalog = makeCatalog(mapleHasVision: true)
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
        let chunks = [
            "<th",
            "ink>Let me check. ",
            "Example [POINT:1100,42:example]. ",
            "Now look closely.</th",
            "ink>",
            "\nclick the ",
            "export button. ",
            "[POINT:750,500:export]",
        ]

        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            for isNorm1000 in [false, true] {
                let modelId = try XCTUnwrap(isNorm1000 ? norm1000Models[backend] : rawPixelModels[backend])
                let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                    role: .grounding,
                    backend: backend,
                    requiresVision: true,
                    status: status,
                    catalog: catalog,
                    selectedModelId: modelId,
                    selectedProfile: nil
                )
                let planned = TurnPromptPlanner.build(
                    TurnPromptInput(
                        transcript: "where is the export button",
                        wantsPointing: true,
                        screenshotImageData: fullScreenshotJPEG,
                        screenshotWidthInPixels: 1920,
                        screenshotHeightInPixels: 1080,
                        modelId: target.modelId,
                        environmentContext: envContext,
                        baseTurnLabel: "Point"
                    )
                )

                let pointDetector = StreamingPointDetector()
                let tracker = StreamTracker()
                let dispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: planned.messages,
                    resetSession: true,
                    replyChunks: chunks
                ) { accumulated in
                    tracker.record(accumulated: accumulated, pointDetector: pointDetector)
                }

                XCTAssertFalse(tracker.sawEarlyDuringThink, "\(backend) fired early point inside <think>")
                XCTAssertFalse(tracker.sawSentenceDuringThink, "\(backend) spoke sentence inside <think>")
                XCTAssertEqual(tracker.earlyPoints.count, 1)
                XCTAssertEqual(tracker.earlyPoints.first?.tag.centerInImagePixels, CGPoint(x: 750, y: 500))
                XCTAssertEqual(tracker.earlyPoints.first?.tag.label, "export")

                let spokenSentences = tracker.finish(finalText: dispatched.finalText)
                XCTAssertEqual(spokenSentences, ["click the export button."])

                let parsed = PointingTagParser.parse(from: dispatched.finalText)
                XCTAssertEqual(parsed.spokenText, "click the export button.")
                XCTAssertFalse(parsed.spokenText.contains("<think>"))
                XCTAssertFalse(parsed.spokenText.contains("Let me check"))
                let rescaled = PointingTagParser.rescaledIfNeeded(
                    parsed,
                    modelId: target.modelId,
                    imageWidth: 1920,
                    imageHeight: 1080
                )
                let expectedPoint = isNorm1000 ? CGPoint(x: 1440, y: 540) : CGPoint(x: 750, y: 500)
                XCTAssertEqual(rescaled.centerInImagePixels, expectedPoint, "\(target.modelId) on \(backend)")
            }
        }
    }

    // MARK: - 10. Streaming shapes and step sketches ignore <think> across all backends

    func testStreamingShapesAndStepSketchesIgnoreThinkingAcrossAllBackends() async throws {
        final class SketchStreamCollector: @unchecked Sendable {
            private let lock = NSLock()
            var streamedSteps: [SketchStep] = []
            var streamedDrawings: [InkDrawing] = []
            var leakedDuringThink = false

            func feed(accumulated: String, stepStream: SketchStepStream, shapeDetector: StreamingShapeDetector) {
                lock.lock(); defer { lock.unlock() }
                let insideThink = !accumulated.contains("</think>")
                let newSteps = stepStream.feed(accumulated: accumulated)
                let newDrawings = shapeDetector.feed(accumulated: accumulated)
                if insideThink && (!newSteps.isEmpty || !newDrawings.isEmpty) {
                    leakedDuringThink = true
                }
                streamedSteps.append(contentsOf: newSteps)
                streamedDrawings.append(contentsOf: newDrawings)
            }

            func finish(finalText: String, stepStream: SketchStepStream, shapeDetector: StreamingShapeDetector) {
                lock.lock(); defer { lock.unlock() }
                streamedSteps.append(contentsOf: stepStream.finish(accumulated: finalText))
                streamedDrawings.append(contentsOf: shapeDetector.feed(accumulated: finalText))
            }
        }

        let catalog = makeCatalog(mapleHasVision: true)
        let chunks = [
            "<th",
            "ink>[STEP] internal thought\n",
            "[SHAPE:line:0,0;10,10]</th",
            "ink>",
            "[STEP] first draw the box\n",
            "[SHAPE:polygon:200,200;800,200;800,800;200,800:box]\n",
            "[STEP] now add the roof\n",
            "[SHAPE:line:200,200;500,100:roof]",
        ]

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
                    transcript: "draw a house",
                    wantsDrawing: true,
                    wantsSketch: true,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    environmentContext: envContext,
                    baseTurnLabel: "Sketch"
                )
            )

            let stepStream = SketchStepStream()
            let shapeDetector = StreamingShapeDetector()
            let collector = SketchStreamCollector()

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                resetSession: true,
                replyChunks: chunks
            ) { accumulated in
                collector.feed(accumulated: accumulated, stepStream: stepStream, shapeDetector: shapeDetector)
            }
            collector.finish(finalText: dispatched.finalText, stepStream: stepStream, shapeDetector: shapeDetector)

            XCTAssertFalse(collector.leakedDuringThink, "\(backend) emitted sketch items during <think>")
            XCTAssertEqual(collector.streamedSteps.count, 2)
            XCTAssertEqual(collector.streamedSteps.map(\.sentence), ["first draw the box", "now add the roof"])
            XCTAssertEqual(collector.streamedDrawings.count, 2)

            let parsedReply = SketchStepParser.parse(dispatched.finalText)
            XCTAssertEqual(parsedReply.steps, collector.streamedSteps)
            XCTAssertEqual(parsedReply.tagCount, 2)
            XCTAssertEqual(parsedReply.steps[0].shapes.first?.kind, .polygon)
            XCTAssertEqual(parsedReply.steps[0].shapes.first?.label, "box")
            XCTAssertEqual(parsedReply.steps[1].shapes.first?.kind, .line)
            XCTAssertEqual(parsedReply.steps[1].shapes.first?.label, "roof")
        }
    }

    // MARK: - 11. Email DraftWriter strips <think> and falls back cleanly across all backends

    func testEmailDraftWriterStripsThinkingAndFallsBackCleanlyAcrossAllBackends() async throws {
        let catalog = makeCatalog(mapleHasVision: false)
        let recipient = Recipient.nameOnly("Bob")
        let gist = "i will send the deck tonight"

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

            let body = await DraftWriter.write(gist: gist, recipient: recipient, userName: "Tawsif") { system, user in
                let dispatched = try await self.dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: [.system(system), .user(user)],
                    replyChunks: ["<think>make it brief</think>Hi Bob,\n\n", "I will send the deck tonight."]
                )
                return dispatched.finalText
            }
            XCTAssertTrue(body.usedModel)
            XCTAssertNil(body.fallbackReason)
            XCTAssertEqual(body.text, "Hi Bob,\n\nI will send the deck tonight.")
            XCTAssertFalse(body.text.contains("<think>"))

            let fallback = await DraftWriter.write(gist: gist, recipient: recipient, userName: "Tawsif") { _, _ in
                throw InferenceError.providerNotReady(backend, "\(backend.displayName) offline")
            }
            XCTAssertFalse(fallback.usedModel)
            XCTAssertEqual(fallback.fallbackReason, .studioOff)
            XCTAssertEqual(fallback.text, "I will send the deck tonight.")

            let notReadyFallback = await DraftWriter.write(gist: gist, recipient: recipient, userName: "Tawsif") { _, _ in
                throw InferenceError.providerNotReady(backend, "Provider is not ready")
            }
            XCTAssertFalse(notReadyFallback.usedModel)
            XCTAssertEqual(notReadyFallback.fallbackReason, .studioOff)

            let transportFailureFallback = await DraftWriter.write(gist: gist, recipient: recipient, userName: "Tawsif") { _, _ in
                throw InferenceError.transportFailure("connection reset")
            }
            XCTAssertFalse(transportFailureFallback.usedModel)
            XCTAssertEqual(transportFailureFallback.fallbackReason, .failed)

            let studioOffFallback = await DraftWriter.write(gist: gist, recipient: recipient, userName: "Tawsif") { _, _ in
                throw InferenceError.providerNotReady(backend, "studio connection is off")
            }
            XCTAssertFalse(studioOffFallback.usedModel)
            XCTAssertEqual(studioOffFallback.fallbackReason, .studioOff)
            XCTAssertEqual(studioOffFallback.text, DraftWriter.fallbackBody(gist: gist))
        }
    }

    // MARK: - 12. Drive mode action parsing, guard, and RiskGate parity across all backends

    func testDriveModeActionParsingGuardAndRiskGateParityAcrossAllBackends() async throws {
        let catalog = makeCatalog(mapleHasVision: true)
        let drivePayloads: [(chunks: [String], expected: Result<AgentAction, ParseError>)] = [
            (
                ["<think>need to click next</think>", #"{"action":"click","x":420,"y":610,"label":"Next"}"#],
                .success(.click(x: 420, y: 610, label: "Next"))
            ),
            (
                ["<thought>use computer_use</thought>", #"<tool_call>{"name":"computer_use","arguments":{"action":"left_click","coordinate":[300,400]}}</tool_call>"#],
                .success(.click(x: 300, y: 400, label: ""))
            ),
            (
                ["<think>run a script</think>", #"{"name":"bash","arguments":{"action":"run","command":"ls"}}"#],
                .failure(.refusedChannel("bash"))
            ),
        ]

        var parsedByBackend: [InferenceBackend: [Result<AgentAction, ParseError>]] = [:]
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

            XCTAssertTrue(DriveModelGuard.allows(
                model: target.modelId,
                backend: backend,
                profile: nil,
                isVisionCapable: target.supportsVision
            ))
            XCTAssertFalse(DriveModelGuard.allows(
                model: "",
                backend: backend,
                profile: nil,
                isVisionCapable: true
            ))
            XCTAssertFalse(DriveModelGuard.allows(
                model: "text-only-model",
                backend: backend,
                profile: nil,
                isVisionCapable: false
            ))
            let mismatchedBackend: InferenceBackend = backend == .piMaple ? .studioBroker : .piMaple
            let wrongBackendProfile = ModelProfile(
                name: "Wrong Backend Vision",
                backend: mismatchedBackend,
                provider: "test",
                baseModelId: target.modelId,
                roles: [.vision],
                supportsVision: true
            )
            XCTAssertFalse(DriveModelGuard.allows(
                model: target.modelId,
                backend: backend,
                profile: wrongBackendProfile,
                isVisionCapable: true
            ))

            var backendResults: [Result<AgentAction, ParseError>] = []
            for payload in drivePayloads {
                let dispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: [.system("drive"), .user("click next")],
                    replyChunks: payload.chunks
                )
                let parsed = ActionAdapter.parse(dispatched.finalText)
                XCTAssertEqual(parsed, payload.expected, "\(backend) mismatch for \(payload.chunks)")
                backendResults.append(parsed)
            }
            parsedByBackend[backend] = backendResults

            // RiskGate parity
            let safeContext = StepContext(
                taskText: "go to next page",
                taskApp: "Safari",
                frontAppName: "Safari",
                frontBundleID: "com.apple.Safari",
                targetRole: "AXButton",
                targetLabel: "Next",
                isFirstActionInApp: false
            )
            XCTAssertEqual(RiskGate.judge(.click(x: 420, y: 610, label: "Next"), safeContext), .allow)

            let submitContext = StepContext(
                taskText: "fill the form",
                taskApp: "Safari",
                frontAppName: "Safari",
                frontBundleID: "com.apple.Safari",
                targetRole: "AXButton",
                targetLabel: "Submit",
                isFirstActionInApp: false
            )
            if case .ask = RiskGate.judge(.click(x: 420, y: 610, label: "Submit"), submitContext) {
                // Expected .ask
            } else {
                XCTFail("Expected .ask on Submit button")
            }

            let deleteContext = StepContext(
                taskText: "clean up",
                taskApp: "Finder",
                frontAppName: "Finder",
                frontBundleID: "com.apple.finder",
                targetRole: "AXButton",
                targetLabel: "Delete",
                isFirstActionInApp: false
            )
            if case .refuse = RiskGate.judge(.click(x: 420, y: 610, label: "Delete"), deleteContext) {
                // Expected .refuse
            } else {
                XCTFail("Expected .refuse on Delete button")
            }

            if case .refuse = RiskGate.judge(.openApp(name: "Terminal"), safeContext) {
                // Expected .refuse
            } else {
                XCTFail("Expected .refuse for Terminal app")
            }
        }

        XCTAssertEqual(parsedByBackend[.studioBroker], parsedByBackend[.piT3])
        XCTAssertEqual(parsedByBackend[.piT3], parsedByBackend[.piMaple])
    }

    // MARK: - 13. Busy failover to Maple and strict Maple isolation matrix

    func testBusyFailoverToMapleAndStrictMapleIsolationMatrix() {
        let studioBusyErrors: [InferenceError] = [
            .providerNotReady(.studioBroker, "busy"),
            .transportFailure("timed out waiting for studio"),
        ]
        for err in studioBusyErrors {
            XCTAssertTrue(StudioFailoverPolicy.shouldFailoverToMaple(
                error: err,
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            ))
            XCTAssertFalse(StudioFailoverPolicy.shouldFailoverToMaple(
                error: err,
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: true
            ))
            XCTAssertFalse(StudioFailoverPolicy.shouldFailoverToMaple(
                error: err,
                backend: .studioBroker,
                enabled: false,
                receivedAnyToken: false
            ))
        }

        let piT3BusyErrors: [InferenceError] = [
            .providerNotReady(.piT3, "busy"),
            .transportFailure("pi-t3 RPC timeout"),
        ]
        for err in piT3BusyErrors {
            XCTAssertTrue(StudioFailoverPolicy.shouldFailoverToMaple(
                error: err,
                backend: .piT3,
                enabled: true,
                receivedAnyToken: false
            ))
            XCTAssertFalse(StudioFailoverPolicy.shouldFailoverToMaple(
                error: err,
                backend: .piT3,
                enabled: true,
                receivedAnyToken: true
            ))
        }

        let nonFailoverErrors: [InferenceError] = [
            .visionUnsupported("no vision"),
            .modelNotFound(.studioBroker, "missing"),
            .cancelled,
            .securityViolation("blocked"),
        ]
        for backend in [InferenceBackend.studioBroker, .piT3] {
            for err in nonFailoverErrors {
                XCTAssertFalse(StudioFailoverPolicy.shouldFailoverToMaple(
                    error: err,
                    backend: backend,
                    enabled: true,
                    receivedAnyToken: false
                ))
            }
        }

        // Strict Maple isolation: Maple NEVER fails over or crosses backends for vision.
        for err in studioBusyErrors + piT3BusyErrors + nonFailoverErrors {
            XCTAssertFalse(StudioFailoverPolicy.shouldFailoverToMaple(
                error: err,
                backend: .piMaple,
                enabled: true,
                receivedAnyToken: false
            ))
        }
        XCTAssertTrue(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .studioBroker))
        XCTAssertTrue(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .piT3))
        XCTAssertFalse(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .piMaple))
    }

    // MARK: - 14. Pointing follow-up and negative-origin multi-monitor mapping parity

    func testPointingFollowUpAndNegativeOriginMultiMonitorMappingParityAcrossAllBackends() async throws {
        let initial = PointingFollowUp.resolve(transcript: "where is the search bar", lastObject: nil)
        XCTAssertEqual(initial.object, "the search bar")
        let followUp = PointingFollowUp.resolve(transcript: "point out to me again", lastObject: initial.object)
        XCTAssertEqual(followUp.transcript, "point out the search bar")
        XCTAssertEqual(followUp.substitutedObject, "the search bar")
        XCTAssertEqual(followUp.object, "the search bar")

        let primaryFrame = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let externalFrame = CGRect(x: -2560, y: 126, width: 2560, height: 1415)
        let mapping = ScreenMapping(
            displayFrame: externalFrame,
            displayWidthInPoints: 2560,
            displayHeightInPoints: 1415,
            screenshotWidthInPixels: 1440,
            screenshotHeightInPixels: 796
        )

        let catalog = makeCatalog(mapleHasVision: true)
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

        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            for isNorm1000 in [false, true] {
                let modelId = try XCTUnwrap(isNorm1000 ? norm1000Models[backend] : rawPixelModels[backend])
                let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                    role: .grounding,
                    backend: backend,
                    requiresVision: true,
                    status: status,
                    catalog: catalog,
                    selectedModelId: modelId,
                    selectedProfile: nil
                )
                let planned = TurnPromptPlanner.build(
                    TurnPromptInput(
                        transcript: followUp.transcript,
                        wantsPointing: true,
                        screenshotImageData: fullScreenshotJPEG,
                        screenshotWidthInPixels: 1440,
                        screenshotHeightInPixels: 796,
                        modelId: target.modelId,
                        environmentContext: envContext,
                        baseTurnLabel: "Point"
                    )
                )
                XCTAssertEqual(planned.messages.count, 2)
                XCTAssertTrue(planned.messages[1].content.contains("point out the search bar"))

                // Target center of the external 1440x796 screenshot:
                // normalized (500, 500) -> pixel (720, 398)
                let reply = isNorm1000
                    ? "<think>locating search bar</think>right there. [POINT:500,500:search bar]"
                    : "<think>locating search bar</think>right there. [POINT:720,398:search bar]"

                let dispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: planned.messages,
                    resetSession: true,
                    replyChunks: [reply]
                )

                let parsed = PointingTagParser.parse(from: dispatched.finalText)
                let rescaled = PointingTagParser.rescaledIfNeeded(
                    parsed,
                    modelId: target.modelId,
                    imageWidth: 1440,
                    imageHeight: 796
                )
                let imagePoint = try XCTUnwrap(rescaled.centerInImagePixels)
                XCTAssertEqual(imagePoint, CGPoint(x: 720, y: 398))

                let global = mapping.globalPoint(forImagePoint: imagePoint)
                XCTAssertTrue(externalFrame.contains(global), "Expected \(global) inside \(externalFrame)")
                XCTAssertFalse(primaryFrame.contains(global), "Expected \(global) outside primary \(primaryFrame)")
                XCTAssertEqual(global.x, -1280, accuracy: 0.5)
                XCTAssertEqual(global.y, 833.5, accuracy: 0.5)
            }
        }
    }

    // MARK: - 15. Max tokens forwarding, unified vision heuristics, and text-only failover retargeting

    func testMaxTokensForwardedIntoStudioChatRequestBody() throws {
        for cap in [48, 64, 130] {
            let request = InferenceChatRequest(
                backend: .studioBroker,
                modelId: "gemma-4-e4b-it-OptiQ-4bit",
                messages: [.user("hi")],
                temperature: 0.2,
                maxTokens: cap
            )
            let data = try OpenAICompatClient.buildChatRequestBody(request)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            XCTAssertEqual(json["max_tokens"] as? Int, cap)
        }

        let uncapped = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "gemma-4-e4b-it-OptiQ-4bit",
            messages: [.user("hi")],
            maxTokens: nil
        )
        let uncappedData = try OpenAICompatClient.buildChatRequestBody(uncapped)
        let uncappedJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: uncappedData) as? [String: Any])
        XCTAssertNil(uncappedJSON["max_tokens"])
    }

    func testUnifiedVisionModelHeuristicsMatchAcrossStudioAndPi() throws {
        let visionIds = ["gemma4-31b", "kimi-k3-1-pro", "qwen4-35b", "llama-4-maverick"]
        let textOnlyIds = ["llama-3.3-70b", "deepseek-v4-1-flash"]

        let entriesPayload: [[String: Any]] = (visionIds + textOnlyIds).map { ["id": $0] }
        let studioData = try JSONSerialization.data(withJSONObject: ["object": "list", "data": entriesPayload])
        let studioModels = try OpenAICompatClient.parseModelsResponse(studioData)
        let studioVisionById = Dictionary(uniqueKeysWithValues: studioModels.map { ($0.id, $0.supportsVision) })

        for id in visionIds {
            XCTAssertTrue(LocalModels.looksLikeVisionModelId(id), "Expected LocalModels vision true for \(id)")
            XCTAssertEqual(studioVisionById[id], true, "Expected Studio vision true for \(id)")
            XCTAssertTrue(
                PiRPCModelEntry(provider: "maple", id: id, input: nil, capabilities: nil).resolvedSupportsVision,
                "Expected Pi vision true for \(id)"
            )
        }

        for id in textOnlyIds {
            XCTAssertFalse(LocalModels.looksLikeVisionModelId(id), "Expected LocalModels vision false for \(id)")
            XCTAssertEqual(studioVisionById[id], false, "Expected Studio vision false for \(id)")
            XCTAssertFalse(
                PiRPCModelEntry(provider: "maple", id: id, input: nil, capabilities: nil).resolvedSupportsVision,
                "Expected Pi vision false for \(id)"
            )
        }
    }

    func testTextOnlyFailoverRetargetsVisionSystemPromptAndStripsImages() {
        let inkMessages: [InferenceChatMessage] = [
            .system(SelectionContext.inkQuestionSystemPrompt),
            .user("prior turn"),
            .assistant("prior answer"),
            .user("what does this error mean?", images: [markedCropJPEG, cleanCropJPEG]),
        ]
        let retargetedInk = TurnPromptPlanner.retargetingForTextOnlyFailover(inkMessages)
        XCTAssertEqual(retargetedInk.count, 4)
        XCTAssertEqual(retargetedInk[0].content, SelectionContext.selectedTextQuestionSystemPrompt)
        XCTAssertTrue(retargetedInk.allSatisfy { $0.images.isEmpty })
        XCTAssertEqual(retargetedInk[3].content, "what does this error mean?")

        let screenDescribeMessages: [InferenceChatMessage] = [
            .system(LocalPrompts.screenDescribe(imageWidthInPixels: 1920, imageHeightInPixels: 1080) + "\n\n" + envContext),
            .user("what is this?", images: [fullScreenshotJPEG]),
        ]
        let retargetedScreen = TurnPromptPlanner.retargetingForTextOnlyFailover(screenDescribeMessages)
        XCTAssertEqual(retargetedScreen[0].content, SelectionContext.selectedTextQuestionSystemPrompt)
        XCTAssertTrue(retargetedScreen.allSatisfy { $0.images.isEmpty })

        let plainTextMessages: [InferenceChatMessage] = [
            .system(LocalPrompts.textVoiceResponse + "\n\n" + envContext),
            .user("hello"),
        ]
        let preservedText = TurnPromptPlanner.retargetingForTextOnlyFailover(plainTextMessages)
        XCTAssertEqual(preservedText, plainTextMessages)
    }

    // MARK: - 16. Incidental mouse movement vs intentional selection marks

    func testIncidentalMouseMovementDoesNotHijackSpokenQuestionsWhileCirclesOutlinesAndUnderlinesDo() async throws {
        let mapping = ScreenMapping(
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900),
            displayWidthInPoints: 1440,
            displayHeightInPoints: 900,
            screenshotWidthInPixels: 1440,
            screenshotHeightInPixels: 900
        )

        // Incidental movements that InkTurn.analyze returns non-nil for, but must NOT be treated as selection ink.
        var wanderingDrift = InkFixtures.line(from: CGPoint(x: 200, y: 300), to: CGPoint(x: 250, y: 380), steps: 10, wobble: 0, startTime: 0)
        wanderingDrift += InkFixtures.line(from: CGPoint(x: 250, y: 380), to: CGPoint(x: 310, y: 260), steps: 10, wobble: 0, startTime: 0.2)
        wanderingDrift += InkFixtures.line(from: CGPoint(x: 310, y: 260), to: CGPoint(x: 360, y: 340), steps: 10, wobble: 0, startTime: 0.4)
        let steepTrackpadSlide = InkFixtures.line(
            from: CGPoint(x: 200, y: 100),
            to: CGPoint(x: 260, y: 420),
            steps: 24,
            wobble: 0.5
        )
        let tinyTwitchLine = InkFixtures.line(
            from: CGPoint(x: 200, y: 300),
            to: CGPoint(x: 235, y: 300),
            steps: 10,
            wobble: 0
        )
        var dwellOnlyPause: [InkSample] = (0...8).map { step in
            InkSample(point: CGPoint(x: 300 + Double(step) * 2, y: 300), time: Double(step) * 0.016)
        }
        dwellOnlyPause += (1...30).map { step in
            InkSample(point: CGPoint(x: 316 + Double(step % 2), y: 300), time: 0.2 + Double(step) * 0.05)
        }
        dwellOnlyPause += (1...8).map { step in
            InkSample(point: CGPoint(x: 316 + Double(step) * 2, y: 300), time: 1.8 + Double(step) * 0.016)
        }

        let incidentalCases: [(name: String, samples: [InkSample], expectedMarkKind: InkMarkKind?)] = [
            ("wandering-drift", wanderingDrift, .scribble),
            ("steep-slide", steepTrackpadSlide, .line),
            ("tiny-twitch", tinyTwitchLine, .line),
            ("dwell-only", dwellOnlyPause, nil),
        ]

        // Even with text-only Maple, spoken questions with incidental mouse movement stay .text with zero vision warning.
        let textOnlyMapleCatalog = makeCatalog(mapleHasVision: false)
        for scenario in incidentalCases {
            let analyzed = try XCTUnwrap(InkTurn.analyze(globalSamples: scenario.samples, mapping: mapping), scenario.name)
            XCTAssertEqual(analyzed.singleMarkKind, scenario.expectedMarkKind, scenario.name)
            XCTAssertFalse(analyzed.hasIntentionalSelectionMark, "Expected no intentional mark for \(scenario.name)")

            let transcript = "how does tcp work"
            let route = DrawingRouting.route(
                transcript: transcript,
                context: screenContext,
                hasUsableInk: analyzed.hasIntentionalSelectionMark,
                drawingEnabled: true
            )
            XCTAssertEqual(route, .text, "Expected .text for \(scenario.name)")

            for backend in allBackends {
                let status = try XCTUnwrap(textOnlyMapleCatalog.status(for: backend))
                let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                    role: .chat,
                    backend: backend,
                    requiresVision: false,
                    status: status,
                    catalog: textOnlyMapleCatalog,
                    selectedModelId: nil,
                    selectedProfile: nil
                )
                XCTAssertEqual(
                    TurnTargetPlanner.decideMapleNoVisionFallback(
                        wantsGrounding: false,
                        wantsSketch: false,
                        hasUsableInk: analyzed.hasIntentionalSelectionMark,
                        hasSelectedText: false,
                        inkAccessibilityBlock: nil
                    ),
                    .answerAsText(showAppTextNotice: false)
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

                let dispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: planned.messages,
                    replyChunks: ["tcp uses ", "a three-way handshake."]
                )
                XCTAssertEqual(speakableFromStream(dispatched.finalText), "tcp uses a three-way handshake.")
            }
        }

        // Deliberate selection marks must still trigger .screen + .explain with markedCrop across all 3 backends.
        let deliberateCircle = InkFixtures.circle(center: CGPoint(x: 450, y: 400), radius: 60, degrees: 360)
        // Quick hand-drawn ~285° nearly-closed oval outline (classified as .scribble since turning < 300° and gap >= 25%, yet intentional).
        let outlineVertices: [CGPoint] = [
            CGPoint(x: 425, y: 360),
            CGPoint(x: 500, y: 360),
            CGPoint(x: 540, y: 380),
            CGPoint(x: 540, y: 420),
            CGPoint(x: 500, y: 440),
            CGPoint(x: 400, y: 440),
            CGPoint(x: 360, y: 420),
            CGPoint(x: 369, y: 380),
        ]
        var deliberateOutline: [InkSample] = []
        var outlineTime = 0.0
        for index in 1..<outlineVertices.count {
            let segment = InkFixtures.line(
                from: outlineVertices[index - 1],
                to: outlineVertices[index],
                steps: 6,
                wobble: 0,
                startTime: outlineTime
            )
            deliberateOutline.append(contentsOf: index == 1 ? segment : Array(segment.dropFirst()))
            outlineTime += 0.1
        }
        let deliberateUnderline = InkFixtures.line(
            from: CGPoint(x: 300, y: 420),
            to: CGPoint(x: 480, y: 420),
            steps: 24,
            wobble: 0.5
        )

        let deliberateCases: [(name: String, samples: [InkSample], expectedKind: InkMarkKind)] = [
            ("circle-360", deliberateCircle, .circle),
            ("oval-outline-285", deliberateOutline, .scribble),
            ("horizontal-underline-180", deliberateUnderline, .line),
        ]

        let visionCatalog = makeCatalog(mapleHasVision: true)
        for scenario in deliberateCases {
            let analyzed = try XCTUnwrap(InkTurn.analyze(globalSamples: scenario.samples, mapping: mapping), scenario.name)
            XCTAssertEqual(analyzed.singleMarkKind, scenario.expectedKind, scenario.name)
            XCTAssertTrue(analyzed.hasIntentionalSelectionMark, "Expected intentional mark for \(scenario.name)")

            let transcript = "what does this error mean?"
            let route = DrawingRouting.route(
                transcript: transcript,
                context: screenContext,
                hasUsableInk: analyzed.hasIntentionalSelectionMark,
                drawingEnabled: true
            )
            XCTAssertEqual(route, .screen, scenario.name)

            let inkPlan = try XCTUnwrap(
                InkTurnPolicy.plan(
                    transcript: transcript,
                    hasUsableInk: analyzed.hasIntentionalSelectionMark,
                    wantsGrounding: false
                ),
                scenario.name
            )
            XCTAssertEqual(inkPlan.kind, .explain, scenario.name)

            let inkInput = TurnInkInput(
                markKind: analyzed.singleMarkKind,
                markerColourName: "yellow",
                gestureSummary: analyzed.gestureSummary,
                accessibilityBlock: "- static text \"Connection refused\"",
                markedCropImageData: markedCropJPEG,
                cleanCropImageData: scenario.expectedKind == .scribble ? cleanCropJPEG : nil
            )

            for backend in allBackends {
                let status = try XCTUnwrap(visionCatalog.status(for: backend))
                let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                    role: .vision,
                    backend: backend,
                    requiresVision: true,
                    status: status,
                    catalog: visionCatalog,
                    selectedModelId: nil,
                    selectedProfile: nil
                )
                let planned = TurnPromptPlanner.build(
                    TurnPromptInput(
                        transcript: transcript,
                        inkPlan: inkPlan,
                        usableInk: inkInput,
                        screenshotImageData: fullScreenshotJPEG,
                        screenshotWidthInPixels: 1440,
                        screenshotHeightInPixels: 900,
                        modelId: target.modelId,
                        environmentContext: envContext,
                        baseTurnLabel: "Screen"
                    )
                )
                XCTAssertEqual(planned.userImages.first, markedCropJPEG, "\(scenario.name) on \(backend)")

                let dispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: planned.messages,
                    resetSession: true,
                    turnHeader: inkPlan.turnHeader,
                    replyChunks: ["the server ", "isn't listening on that port."]
                )
                if let urlRequest = dispatched.studioURLRequest {
                    XCTAssertEqual(urlRequest.value(forHTTPHeaderField: InferenceTurnHeader.headerName), "ink-explain")
                }
                if let promptCmd = dispatched.piPromptCommand {
                    let images = try XCTUnwrap(promptCmd["images"] as? [[String: Any]])
                    XCTAssertEqual(images.first?["data"] as? String, markedCropJPEG.base64EncodedString())
                }
                XCTAssertEqual(speakableFromStream(dispatched.finalText), "the server isn't listening on that port.")
            }
        }
    }

    // MARK: - 17. Conceptual hand-drawn sketches on .chat (0 images) across all backends

    private func makeAllTextOnlyCatalog() -> ProviderCatalog {
        let studioModels = [
            InferenceModelDescriptor(id: "llama-3.3-70b-instruct", name: "Llama 3.3 70B", backend: .studioBroker, provider: "omlx", supportsVision: false),
        ]
        let piT3Models = [
            InferenceModelDescriptor(id: "qwen-2.5-72b", name: "Qwen 2.5 72B", backend: .piT3, provider: "local", supportsVision: false),
        ]
        let piMapleModels = [
            InferenceModelDescriptor(id: "llama-3.3-70b", name: "Llama 3.3 70B", backend: .piMaple, provider: "maple", supportsVision: false),
            InferenceModelDescriptor(id: "deepseek-r1", name: "DeepSeek R1", backend: .piMaple, provider: "maple", supportsVision: false),
        ]
        return ProviderCatalog(statuses: [
            .studioBroker: ProviderStatus(backend: .studioBroker, ready: true, models: studioModels, defaultModel: "llama-3.3-70b-instruct"),
            .piT3: ProviderStatus(backend: .piT3, ready: true, models: piT3Models, defaultModel: "qwen-2.5-72b"),
            .piMaple: ProviderStatus(backend: .piMaple, ready: true, models: piMapleModels, defaultModel: "llama-3.3-70b"),
        ])
    }

    func testConceptualSketchesRunOnChatWithZeroImagesAcrossAllBackends() async throws {
        let textOnlyCatalog = makeAllTextOnlyCatalog()
        let transcript = "sketch how a DNS lookup works"
        XCTAssertEqual(
            DrawingRouting.route(transcript: transcript, context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .screenSketch
        )

        let sketchChunks = [
            "<thought>plan two steps with semantic colors and motion</thought>",
            "[STEP] your browser asks the recursive resolver for the domain\n",
            "[SHAPE:box:180,320;360,440:browser:blue]\n",
            "[SHAPE:arrow:360,380;540,380:query:amber]\n",
            "[MOTION:flow:360,380;540,380:amber]\n",
            "[STEP] the resolver returns the ip address in green\n",
            "[SHAPE:box:540,320;760,440:resolver:green]\n",
            "[MOTION:pulse:650,380:green]",
        ]

        var repliesByBackend: [InferenceBackend: SketchReply] = [:]
        for backend in allBackends {
            let status = try XCTUnwrap(textOnlyCatalog.status(for: backend))
            let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .chat,
                backend: backend,
                requiresVision: false,
                status: status,
                catalog: textOnlyCatalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
            XCTAssertFalse(target.supportsVision)

            // 1) Conceptual sketch strips any screenshot and uses SketchPrompts.stepSketch on .chat.
            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: transcript,
                    wantsDrawing: false,
                    wantsSketch: true,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    environmentContext: envContext,
                    baseTurnLabel: "Sketch"
                )
            )
            XCTAssertTrue(planned.userImages.isEmpty, "\(backend) conceptual sketch must send 0 images")
            XCTAssertEqual(planned.turnLabel, "Sketch")
            XCTAssertEqual(planned.messages.count, 2)
            XCTAssertEqual(planned.messages[0].content, SketchPrompts.stepSketch)

            final class LockedStepCollector: @unchecked Sendable {
                private let lock = NSLock()
                private var items: [SketchStep] = []
                func append(_ newSteps: [SketchStep]) {
                    guard !newSteps.isEmpty else { return }
                    lock.lock(); defer { lock.unlock() }
                    items.append(contentsOf: newSteps)
                }
                var all: [SketchStep] {
                    lock.lock(); defer { lock.unlock() }
                    return items
                }
            }

            let stepStream = SketchStepStream()
            let stepCollector = LockedStepCollector()
            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                resetSession: true,
                replyChunks: sketchChunks
            ) { accumulated in
                stepCollector.append(stepStream.feed(accumulated: accumulated))
            }
            stepCollector.append(stepStream.finish(accumulated: dispatched.finalText))
            let streamedSteps = stepCollector.all

            if let urlRequest = dispatched.studioURLRequest {
                let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
                let jsonMessages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                XCTAssertTrue(jsonMessages[1]["content"] is String, "Studio conceptual sketch must be text-only")
            }
            if let promptCmd = dispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"], "\(backend) conceptual sketch must attach no images")
            }

            let parsed = SketchStepParser.parse(dispatched.finalText)
            XCTAssertEqual(parsed.steps, streamedSteps)
            XCTAssertEqual(parsed.steps.count, 2)
            XCTAssertEqual(parsed.steps[0].shapes.map(\.color), [.blue, .amber])
            XCTAssertEqual(parsed.steps[0].motions.map(\.kind), [.flow])
            XCTAssertEqual(parsed.steps[0].motions.map(\.color), [.amber])
            XCTAssertEqual(parsed.steps[1].shapes.map(\.color), [.green])
            XCTAssertEqual(parsed.steps[1].motions.map(\.kind), [.pulse])
            XCTAssertEqual(parsed.steps[1].motions.map(\.color), [.green])
            repliesByBackend[backend] = parsed

            // 2) Conversational follow-up ("sketch that out") attaches last 2 history exchanges, 0 images.
            XCTAssertTrue(SketchIntent.isConversationalReference("sketch that out"))
            let threeTurns = [
                TurnHistoryExchange(userTranscript: "oldest turn", assistantResponse: "oldest reply"),
                TurnHistoryExchange(userTranscript: "how does tls work", assistantResponse: "client hello then server cert"),
                TurnHistoryExchange(userTranscript: "what happens next", assistantResponse: "they derive session keys"),
            ]
            let followUpPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: "sketch that out",
                    wantsDrawing: false,
                    wantsSketch: true,
                    screenshotImageData: fullScreenshotJPEG,
                    modelId: target.modelId,
                    conversationHistory: threeTurns,
                    baseTurnLabel: "Sketch"
                )
            )
            XCTAssertTrue(followUpPlanned.userImages.isEmpty)
            XCTAssertEqual(followUpPlanned.messages.count, 6, "Expected system + last 2 exchanges (4) + current user")
            XCTAssertEqual(followUpPlanned.messages[0].content, SketchPrompts.stepSketch)
            XCTAssertEqual(followUpPlanned.messages[1].content, "how does tls work")
            XCTAssertEqual(followUpPlanned.messages[4].content, "they derive session keys")
            XCTAssertEqual(followUpPlanned.messages[5].content, "sketch that out")

            // 3) Extend kept sketch uses SketchPrompts.extend with kept tags and 0 images.
            let keptGroup = [
                ShapeTag(kind: .box, points: [CGPoint(x: 180, y: 320), CGPoint(x: 360, y: 440)], label: "browser", color: .blue),
            ]
            let extendPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: "add the root nameserver",
                    wantsDrawing: false,
                    wantsSketch: true,
                    wantsExtend: true,
                    screenshotImageData: fullScreenshotJPEG,
                    modelId: target.modelId,
                    conversationHistory: threeTurns,
                    keptSketchGroups: [keptGroup],
                    baseTurnLabel: "Sketch"
                )
            )
            XCTAssertTrue(extendPlanned.userImages.isEmpty)
            XCTAssertEqual(extendPlanned.messages.count, 2, "Extend must omit conversation history")
            XCTAssertEqual(extendPlanned.messages[0].content, SketchPrompts.extend)
            XCTAssertTrue(extendPlanned.messages[1].content.contains(SketchPrompts.sketchOpen))
            XCTAssertTrue(extendPlanned.messages[1].content.contains(SketchPrompts.sketchClose))
            XCTAssertTrue(extendPlanned.messages[1].content.contains("browser"))
            XCTAssertTrue(extendPlanned.messages[1].content.contains("add the root nameserver"))
        }

        XCTAssertEqual(repliesByBackend[.studioBroker], repliesByBackend[.piT3])
        XCTAssertEqual(repliesByBackend[.piT3], repliesByBackend[.piMaple])
    }

    // MARK: - 18. 2D & 3D VisualStage parity across all backends

    func testVisualStage2DAnd3DParityAcrossAllBackends() async throws {
        let twoDPrompt = "simulate spring physics"
        let threeDPrompt = "visualize gradient descent on a 3d loss landscape"

        XCTAssertTrue(VisualStageIntent.wantsSimulation(twoDPrompt))
        XCTAssertFalse(VisualStageIntent.wants3D(twoDPrompt))
        XCTAssertTrue(VisualStageIntent.wantsSimulation(threeDPrompt))
        XCTAssertTrue(VisualStageIntent.wants3D(threeDPrompt))
        XCTAssertEqual(
            DrawingRouting.route(transcript: twoDPrompt, context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .visualStage
        )
        XCTAssertEqual(
            DrawingRouting.route(transcript: threeDPrompt, context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .visualStage
        )

        let prompt2D = VisualStagePrompts.systemPrompt(is3D: false)
        let prompt3D = VisualStagePrompts.systemPrompt(is3D: true)
        XCTAssertTrue(prompt2D.contains("window.LCInk"))
        XCTAssertTrue(prompt3D.contains("window.LC3D"))

        let catalogs = [makeAllTextOnlyCatalog(), makeCatalog(mapleHasVision: true)]
        let scenarios: [(is3D: Bool, transcript: String, chunks: [String], expectedNarration: String, expectedToken: String)] = [
            (
                is3D: false,
                transcript: twoDPrompt,
                chunks: [
                    "<th",
                    "ink>design a 2d spring</th",
                    "ink>[SAY] watch the damped spring oscillate smoothly.\n<t",
                    "hought>verify stroke helper</thought>\n[STAGE]\n",
                    "<svg viewBox=\"0 0 640 360\"><path id=\"p\" d=\"M10 10 L200 10\"/></svg>",
                    "<script src=\"https://cdn.example.com/evil.js\"></script><script>window.LCInk.line(10,10,200,10);</script>",
                ],
                expectedNarration: "watch the damped spring oscillate smoothly.",
                expectedToken: "window.LCInk.line"
            ),
            (
                is3D: true,
                transcript: threeDPrompt,
                chunks: [
                    "<th",
                    "ought>build 3d loss surface</th",
                    "ought>[SAY] watch gradient descent roll down the 3d surface.\n<th",
                    "ink>check camera params</think>\n[STAGE]\n",
                    "<canvas id=\"stage3d\" style=\"width:100%;height:100%\"></canvas>",
                    "<script src=\"https://cdn.example.com/three.min.js\"></script><script>window.LC3D.createScene('stage3d', { style: 'shaded' });</script>",
                ],
                expectedNarration: "watch gradient descent roll down the 3d surface.",
                expectedToken: "window.LC3D.createScene"
            ),
        ]

        for catalog in catalogs {
            for scenario in scenarios {
                var parsedByBackend: [InferenceBackend: ParsedVisualStage] = [:]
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

                    let messages: [InferenceChatMessage] = [
                        .system(VisualStagePrompts.systemPrompt(is3D: scenario.is3D)),
                        .user(scenario.transcript),
                    ]

                    final class StageNarrationTracker: @unchecked Sendable {
                        private let lock = NSLock()
                        var triggeredBeforeStage = false
                        var firstEarlyNarration: String?

                        func observe(_ accumulated: String) {
                            lock.lock(); defer { lock.unlock() }
                            if let narration = VisualStageParser.extractEarlyNarration(from: accumulated) {
                                if !accumulated.contains("[STAGE]") {
                                    triggeredBeforeStage = true
                                }
                                if firstEarlyNarration == nil {
                                    firstEarlyNarration = narration
                                }
                            }
                        }
                    }

                    let tracker = StageNarrationTracker()
                    let dispatched = try await dispatchThroughBackend(
                        backend: backend,
                        target: target,
                        messages: messages,
                        resetSession: true,
                        replyChunks: scenario.chunks
                    ) { accumulated in
                        tracker.observe(accumulated)
                    }

                    XCTAssertFalse(
                        tracker.triggeredBeforeStage,
                        "\(backend) must not trigger early narration on partial <t / <th thinking chunk"
                    )
                    XCTAssertEqual(tracker.firstEarlyNarration, scenario.expectedNarration)

                    if let promptCmd = dispatched.piPromptCommand {
                        XCTAssertNil(promptCmd["images"], "VisualStage must send 0 images on \(backend)")
                    }

                    let parsed = try XCTUnwrap(VisualStageParser.parse(dispatched.finalText))
                    XCTAssertEqual(parsed.narration, scenario.expectedNarration)
                    XCTAssertTrue(parsed.htmlBody.contains(scenario.expectedToken))
                    parsedByBackend[backend] = parsed

                    let wrapped = VisualStageSandbox.wrapOfflineDocument(body: parsed.htmlBody, reduceMotion: false)
                    XCTAssertTrue(wrapped.contains(VisualStageSandbox.cspHeader))
                    XCTAssertTrue(wrapped.contains("window.LCInk"))
                    XCTAssertTrue(wrapped.contains("window.LC3D"))
                    XCTAssertTrue(wrapped.contains("resetCamera"))
                    XCTAssertFalse(wrapped.contains("cdn.example.com"))
                }

                XCTAssertEqual(parsedByBackend[.studioBroker], parsedByBackend[.piT3])
                XCTAssertEqual(parsedByBackend[.piT3], parsedByBackend[.piMaple])
            }
        }
    }

    // MARK: - 19. Unified Computer Use (Vision+AX and AX-only) parity across all backends

    func testUnifiedComputerUseVisionAndAXOnlyParityAcrossAllBackends() async throws {
        // 1) Intent classification & non-hijack guarantees
        XCTAssertTrue(ComputerUseIntent.wantsComputerUse("drive open notes and create a shopping list"))
        XCTAssertTrue(ComputerUseIntent.wantsComputerUse("open safari and search for flights and click the first result"))
        XCTAssertEqual(
            ConversationRouter.route(transcript: "open safari and search for flights and click the first result", context: screenContext),
            .computerUse
        )
        XCTAssertFalse(ComputerUseIntent.wantsComputerUse("open spotify"))
        XCTAssertEqual(ConversationRouter.route(transcript: "open spotify", context: screenContext), .openApp)
        XCTAssertFalse(ComputerUseIntent.wantsComputerUse("open gmail"))
        XCTAssertEqual(ConversationRouter.route(transcript: "open gmail", context: screenContext), .browserCommand)
        XCTAssertFalse(ComputerUseIntent.wantsComputerUse("where is the settings button"))
        XCTAssertEqual(ConversationRouter.route(transcript: "where is the settings button", context: screenContext), .screenPoint)

        // 2) Indexed Accessibility refs strip secure fields and produce deterministic reading order + diff
        let step1Elements = ComputerUseRefFormatter.buildIndex(from: [
            (role: "AXTextField", label: "Search", value: nil, frame: CGRect(x: 220, y: 40, width: 300, height: 28), canPress: false, canSetValue: true, isSecure: false),
            (role: "AXButton", label: "Compose", value: nil, frame: CGRect(x: 20, y: 44, width: 90, height: 28), canPress: true, canSetValue: false, isSecure: false),
            (role: "AXSecureTextField", label: "Password", value: "s3cr3t", frame: CGRect(x: 20, y: 120, width: 200, height: 28), canPress: false, canSetValue: true, isSecure: true),
        ])
        XCTAssertEqual(step1Elements.map(\.ref), ["e1", "e2"])
        XCTAssertEqual(step1Elements.map(\.label), ["Compose", "Search"])
        let formattedStep1 = ComputerUseRefFormatter.formatSummary(step1Elements, maxCharacters: DriveSettings.maxTextOnlySummaryCharacters)
        XCTAssertTrue(formattedStep1.contains(#"[e1] button "Compose""#))
        XCTAssertTrue(formattedStep1.contains(#"[e2] text field "Search""#))
        XCTAssertFalse(formattedStep1.contains("Password"))
        XCTAssertFalse(formattedStep1.contains("s3cr3t"))

        let step2Elements = ComputerUseRefFormatter.buildIndex(from: [
            (role: "AXButton", label: "Compose", value: nil, frame: CGRect(x: 20, y: 44, width: 90, height: 28), canPress: true, canSetValue: false, isSecure: false),
            (role: "AXTextField", label: "To", value: nil, frame: CGRect(x: 20, y: 120, width: 240, height: 28), canPress: false, canSetValue: true, isSecure: false),
        ])
        let diff = ComputerUseRefFormatter.diffSummary(previous: step1Elements, current: step2Elements, maxCharacters: DriveSettings.maxTextOnlySummaryCharacters)
        XCTAssertTrue(diff.contains(#"+[e2] text field "To""#))
        XCTAssertTrue(diff.contains(#"-text field "Search""#))

        // 3) Mode prompts
        let visionPrompt = ComputerUsePrompts.systemPrompt(task: "search flights", mode: .visionAndAX)
        let axOnlyPrompt = ComputerUsePrompts.systemPrompt(task: "search flights", mode: .accessibilityOnly)
        XCTAssertTrue(visionPrompt.contains("click_ref"))
        XCTAssertTrue(visionPrompt.contains("screenshot"))
        XCTAssertTrue(axOnlyPrompt.contains("there is no screenshot this turn"))
        XCTAssertTrue(axOnlyPrompt.contains("do not guess pixel coordinates"))

        // 4) Vision+AX and AX-only parity across all 3 backends with <thought> / <THINK> / unclosed thinking stripping
        let visionCatalog = makeCatalog(mapleHasVision: true)
        let textOnlyCatalog = makeAllTextOnlyCatalog()
        let actionPayloads: [(chunks: [String], expected: Result<AgentAction, ParseError>)] = [
            (
                ["<thought>click compose via ref</thought>\n", #"{"action":"click_ref","ref":"[e1]","label":"Compose"}"#],
                .success(.clickRef(ref: "e1", label: "Compose"))
            ),
            (
                ["<THINK>type recipient into To</THINK>\n", #"{"action":"type_ref","ref":"e2","text":"alex@example.com","into":"To"}"#],
                .success(.typeRef(ref: "e2", text: "alex@example.com", into: "To"))
            ),
            (
                ["<thought>still deciding {\"action\":\"click_ref\",\"ref\":\"e1\"}"],
                .failure(.noAction)
            ),
        ]

        var visionResults: [InferenceBackend: [Result<AgentAction, ParseError>]] = [:]
        var axOnlyResults: [InferenceBackend: [Result<AgentAction, ParseError>]] = [:]

        for backend in allBackends {
            // Vision + AX mode
            let vStatus = try XCTUnwrap(visionCatalog.status(for: backend))
            let vTarget = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .vision,
                backend: backend,
                requiresVision: true,
                status: vStatus,
                catalog: visionCatalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
            XCTAssertEqual(
                DriveModelGuard.executionMode(
                    model: vTarget.modelId,
                    backend: backend,
                    profile: nil,
                    isVisionCapable: vTarget.supportsVision,
                    accessibilityAvailable: true
                ),
                .visionAndAX
            )
            XCTAssertTrue(
                DriveModelGuard.allowsComputerUse(
                    model: vTarget.modelId,
                    backend: backend,
                    profile: nil,
                    isVisionCapable: vTarget.supportsVision,
                    accessibilityAvailable: false
                )
            )

            // AX-only mode (0 images)
            let tStatus = try XCTUnwrap(textOnlyCatalog.status(for: backend))
            let tTarget = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .chat,
                backend: backend,
                requiresVision: false,
                status: tStatus,
                catalog: textOnlyCatalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
            XCTAssertEqual(
                DriveModelGuard.executionMode(
                    model: tTarget.modelId,
                    backend: backend,
                    profile: nil,
                    isVisionCapable: false,
                    accessibilityAvailable: true
                ),
                .accessibilityOnly
            )
            XCTAssertTrue(
                DriveModelGuard.allowsComputerUse(
                    model: tTarget.modelId,
                    backend: backend,
                    profile: nil,
                    isVisionCapable: false,
                    accessibilityAvailable: true
                )
            )
            XCTAssertNil(
                DriveModelGuard.executionMode(
                    model: tTarget.modelId,
                    backend: backend,
                    profile: nil,
                    isVisionCapable: false,
                    accessibilityAvailable: false
                )
            )

            var vParsed: [Result<AgentAction, ParseError>] = []
            var tParsed: [Result<AgentAction, ParseError>] = []
            for payload in actionPayloads {
                let vDispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: vTarget,
                    messages: [.system(visionPrompt), .user(formattedStep1, images: [fullScreenshotJPEG])],
                    resetSession: true,
                    turnHeader: InferenceTurnHeader.drive,
                    replyChunks: payload.chunks
                )
                let vAction = ActionAdapter.parse(vDispatched.finalText)
                XCTAssertEqual(vAction, payload.expected, "Vision+AX mismatch on \(backend)")
                vParsed.append(vAction)

                let tDispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: tTarget,
                    messages: [.system(axOnlyPrompt), .user(formattedStep1)],
                    resetSession: true,
                    turnHeader: InferenceTurnHeader.drive,
                    replyChunks: payload.chunks
                )
                if let promptCmd = tDispatched.piPromptCommand {
                    XCTAssertNil(promptCmd["images"], "AX-only Computer Use must send 0 images on \(backend)")
                }
                if let urlRequest = tDispatched.studioURLRequest {
                    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
                    let jsonMessages = try XCTUnwrap(json["messages"] as? [[String: Any]])
                    XCTAssertTrue(jsonMessages[1]["content"] is String, "AX-only Studio Computer Use must send 0 images")
                }
                let tAction = ActionAdapter.parse(tDispatched.finalText)
                XCTAssertEqual(tAction, payload.expected, "AX-only mismatch on \(backend)")
                tParsed.append(tAction)
            }
            visionResults[backend] = vParsed
            axOnlyResults[backend] = tParsed
        }

        XCTAssertEqual(visionResults[.studioBroker], visionResults[.piT3])
        XCTAssertEqual(visionResults[.piT3], visionResults[.piMaple])
        XCTAssertEqual(axOnlyResults[.studioBroker], axOnlyResults[.piT3])
        XCTAssertEqual(axOnlyResults[.piT3], axOnlyResults[.piMaple])
    }

    // MARK: - 20. Circled short-term OCR & full-screen OCR fallback across all 3 text-only backends

    func testCircledShortTermOCRAndFullScreenOCRFallbackAcrossAllBackends() async throws {
        let textOnlyCatalog = makeAllTextOnlyCatalog()
        let shortCircledTerm = "headless node" // 13 chars (< 24-char AX threshold)
        let surroundingOCR = "Cluster topology: deploy worker on headless node with loopback broker"
        let fullScreenOCR = "Xcode — LocalClicky\nBuild Succeeded\n0 warnings, 0 errors"

        for backend in allBackends {
            let status = try XCTUnwrap(textOnlyCatalog.status(for: backend))
            let chatTarget = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .chat,
                backend: backend,
                requiresVision: false,
                status: status,
                catalog: textOnlyCatalog,
                selectedModelId: nil,
                selectedProfile: nil
            )

            // 1) Short circled OCR ("headless node" and even 2-char "CI") passes decideNoVisionFallback on ALL 3 backends.
            for term in [shortCircledTerm, "CI"] {
                XCTAssertEqual(
                    TurnTargetPlanner.decideNoVisionFallback(
                        backend: backend,
                        wantsGrounding: false,
                        wantsSketch: false,
                        hasUsableInk: true,
                        hasSelectedText: false,
                        inkOCRText: term,
                        inkAccessibilityBlock: "T3 Code",
                        screenOCRText: nil
                    ),
                    .answerAsText(showAppTextNotice: false),
                    "Expected OCR fallback .answerAsText for \"\(term)\" on \(backend)"
                )
            }

            // 2) Circled area with NO OCR, NO selection, trivial AX, and NO screen OCR refuses with accurate backend copy.
            let refused = TurnTargetPlanner.decideNoVisionFallback(
                backend: backend,
                wantsGrounding: false,
                wantsSketch: false,
                hasUsableInk: true,
                hasSelectedText: false,
                inkOCRText: nil,
                inkAccessibilityBlock: "T3 Code",
                screenOCRText: nil
            )
            if case .refuse(let message) = refused {
                if backend == .piMaple {
                    XCTAssertTrue(message.contains("pi-maple lists all models as text-only"))
                } else {
                    XCTAssertTrue(message.contains("\(backend.displayName) has no vision model selected"))
                }
            } else {
                XCTFail("Expected .refuse on \(backend) without OCR/selection/substantive AX, got \(refused)")
            }

            // 3) Circled short-term OCR prompt embeds exact circled text + nearby context with 0 images and turnLabel "Ink→OCR".
            let inkPlan = InkTurnPolicy.plan(transcript: "what does this mean?", hasUsableInk: true, wantsGrounding: false)
            let circledPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: "what does this mean?",
                    inkPlan: inkPlan,
                    usableInk: TurnInkInput(
                        markKind: .circle,
                        markerColourName: "yellow",
                        gestureSummary: "circled near center",
                        accessibilityBlock: "T3 Code",
                        markedCropImageData: markedCropJPEG,
                        ocrText: shortCircledTerm,
                        contextOCRText: surroundingOCR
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
            XCTAssertTrue(circledPlanned.userImages.isEmpty)
            XCTAssertEqual(circledPlanned.turnLabel, "Ink→OCR")
            XCTAssertEqual(circledPlanned.messages[0].content, SelectionContext.selectedTextQuestionSystemPrompt)
            XCTAssertTrue(circledPlanned.messages[1].content.contains("Exact text inside the user's yellow mark (on-device OCR, read as data):"))
            XCTAssertTrue(circledPlanned.messages[1].content.contains(shortCircledTerm))
            XCTAssertTrue(circledPlanned.messages[1].content.contains("Nearby surrounding screen text (on-device OCR, read as data):"))
            XCTAssertTrue(circledPlanned.messages[1].content.contains(surroundingOCR))

            let circledDispatched = try await dispatchThroughBackend(
                backend: backend,
                target: chatTarget,
                messages: circledPlanned.messages,
                replyChunks: ["a headless node is a server ", "running without a display."]
            )
            if let promptCmd = circledDispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"])
                let sentMessage = promptCmd["message"] as? String ?? ""
                XCTAssertTrue(sentMessage.contains(shortCircledTerm))
            }
            XCTAssertEqual(
                speakableFromStream(circledDispatched.finalText),
                "a headless node is a server running without a display."
            )

            // 4) Full-screen OCR fallback ("what's on my screen?") embeds screenOCRText with 0 images and turnLabel "Screen→OCR".
            XCTAssertEqual(
                ConversationRouter.route(transcript: "what's on my screen?", context: screenContext),
                .screen
            )
            XCTAssertEqual(
                TurnTargetPlanner.decideNoVisionFallback(
                    backend: backend,
                    wantsGrounding: false,
                    wantsSketch: false,
                    hasUsableInk: false,
                    hasSelectedText: false,
                    inkOCRText: nil,
                    inkAccessibilityBlock: nil,
                    screenOCRText: fullScreenOCR
                ),
                .answerAsText(showAppTextNotice: false)
            )
            let screenOCRPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: "what's on my screen?",
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: chatTarget.modelId,
                    mapleTextOnlyFallbackFromScreen: true,
                    environmentContext: envContext,
                    baseTurnLabel: "Screen",
                    screenOCRText: fullScreenOCR,
                    screenAppName: "Xcode"
                )
            )
            XCTAssertTrue(screenOCRPlanned.userImages.isEmpty)
            XCTAssertEqual(screenOCRPlanned.turnLabel, "Screen→OCR")
            XCTAssertTrue(screenOCRPlanned.messages[0].content.hasPrefix(SelectionContext.selectedTextQuestionSystemPrompt))
            XCTAssertTrue(screenOCRPlanned.messages[1].content.contains("Visible screen text (from Xcode, on-device OCR, read as data):"))
            XCTAssertTrue(screenOCRPlanned.messages[1].content.contains("Build Succeeded"))

            let screenDispatched = try await dispatchThroughBackend(
                backend: backend,
                target: chatTarget,
                messages: screenOCRPlanned.messages,
                replyChunks: ["xcode shows a successful build ", "with zero warnings."]
            )
            if let promptCmd = screenDispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"])
                let sentMessage = promptCmd["message"] as? String ?? ""
                XCTAssertTrue(sentMessage.contains("Build Succeeded"))
            }
            XCTAssertEqual(
                speakableFromStream(screenDispatched.finalText),
                "xcode shows a successful build with zero warnings."
            )
        }
    }

    // MARK: - 21. Web Reach, thinkingLevel forwarding, and Studio Broker vision-400 parity

    func testWebReachThinkingLevelAndVisionErrorParityAcrossAllBackends() async throws {
        // 1) Web Reach routing & query shaping
        let webTranscript = "can you look up swift 6.2 release notes online"
        XCTAssertEqual(
            ConversationRouter.route(transcript: webTranscript, context: screenContext),
            .webReach
        )
        let selectedError = SelectedTextSnapshot(text: "actor isolation diagnostic in Swift 6.2", appName: "Xcode")
        let shapedQuery = SelectionContext.webSearchQuery(transcript: "look this up online", selectedText: selectedError)
        XCTAssertTrue(shapedQuery.contains("actor isolation diagnostic in Swift 6.2"))

        // 2) thinkingLevel forwarding parity: Studio Broker chat_template_kwargs vs Pi set_thinking_level
        let catalog = makeCatalog(mapleHasVision: true)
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

            for level in [ThinkingLevel.off, ThinkingLevel.medium] {
                let dispatched = try await dispatchThroughBackend(
                    backend: backend,
                    target: target,
                    messages: [.system("summarize web results"), .user(shapedQuery)],
                    thinkingLevel: level,
                    replyChunks: ["swift 6.2 tightens ", "concurrency checks."]
                )

                if let urlRequest = dispatched.studioURLRequest {
                    let json = try XCTUnwrap(JSONSerialization.jsonObject(with: XCTUnwrap(urlRequest.httpBody)) as? [String: Any])
                    let kwargs = try XCTUnwrap(json["chat_template_kwargs"] as? [String: Any])
                    XCTAssertEqual(kwargs["enable_thinking"] as? Bool, level != .off)
                } else {
                    let thinkingCmd = try XCTUnwrap(
                        dispatched.piSentCommands.first { ($0["type"] as? String) == "set_thinking_level" },
                        "Expected set_thinking_level RPC on \(backend)"
                    )
                    XCTAssertEqual(thinkingCmd["level"] as? String, level.rawValue)
                }

                XCTAssertEqual(
                    speakableFromStream(dispatched.finalText),
                    "swift 6.2 tightens concurrency checks."
                )
            }
        }

        // 3) OpenAICompatClient HTTP 400 vision error classification matches PiHarnessClient semantics
        let vision400Messages = [
            "Model does not support vision inputs",
            "Unsupported image_url content part",
            "Multimodal requests are not supported by this model",
            "This endpoint does not accept image content",
            "Invalid image payload for text-only model",
        ]
        for detail in vision400Messages {
            let classified = OpenAICompatClient.classifyHTTPError(statusCode: 400, detail: detail, modelId: "llama-3.3-70b")
            XCTAssertEqual(classified, .visionUnsupported(detail), "Expected visionUnsupported for: \(detail)")
        }
        XCTAssertEqual(
            OpenAICompatClient.classifyHTTPError(statusCode: 400, detail: "max_tokens must be > 0", modelId: "llama-3.3-70b"),
            .transportFailure("HTTP 400: max_tokens must be > 0")
        )
        XCTAssertEqual(
            OpenAICompatClient.classifyHTTPError(statusCode: 404, detail: "model not found", modelId: "missing-model"),
            .modelNotFound(.studioBroker, "missing-model")
        )

        // 4) preferredModel parity additions (gemma4 on Studio Broker, gemini/deepseek on Pi chat)
        let studioGemma4Models = [
            InferenceModelDescriptor(id: "moondream2", name: "Moondream", backend: .studioBroker, supportsVision: true),
            InferenceModelDescriptor(id: "gemma4-31b-it", name: "Gemma4 31B", backend: .studioBroker, supportsVision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .vision, in: studioGemma4Models, backend: .studioBroker)?.id,
            "gemma4-31b-it"
        )
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .grounding, in: studioGemma4Models, backend: .studioBroker)?.id,
            "gemma4-31b-it"
        )
        let piGeminiFallback = [
            InferenceModelDescriptor(id: "mistral-small", name: "Mistral", backend: .piT3, supportsVision: false),
            InferenceModelDescriptor(id: "gemini-2.5-flash", name: "Gemini", backend: .piT3, supportsVision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .chat, in: piGeminiFallback, backend: .piT3)?.id,
            "gemini-2.5-flash"
        )
        let piDeepseekFallback = [
            InferenceModelDescriptor(id: "mistral-small", name: "Mistral", backend: .piMaple, supportsVision: false),
            InferenceModelDescriptor(id: "deepseek-r1", name: "DeepSeek R1", backend: .piMaple, supportsVision: false),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .chat, in: piDeepseekFallback, backend: .piMaple)?.id,
            "deepseek-r1"
        )
    }

    // MARK: - 22. Full browser webpage Q&A parity across Studio Broker, T3 Pi, and T3 Maple

    func testFullBrowserPageGroundedQAParityAcrossAllBackends() async throws {
        // Build a long Safari documentation page (> 18,000 chars) whose answer lives off-screen at the bottom.
        let intro = """
        Acme Cloud SDK Documentation

        This documentation covers authentication, client setup, streaming responses, and reliability tuning for production services.
        """
        let filler = (1...85).map { idx in
            """
            Chapter \(idx): Endpoint Reference and Pagination

            Collection routes accept a cursor parameter and return next_cursor for deterministic paging. Keep page limits between twenty and one hundred items to stay within standard payload budgets.
            """
        }
        let offScreenSection = """
        Retry Backoff Configuration

        To configure retry backoff, set max_retries to 5, initial_backoff_ms to 250, and strategy to exponential_jitter. Retries trigger automatically on HTTP 429 and 503 with a 10 second cap.
        """
        let fullPageText = ([intro] + filler + [offScreenSection]).joined(separator: "\n\n")
        XCTAssertGreaterThan(fullPageText.count, 18_000)

        let safariPage = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Acme Cloud SDK Documentation",
            url: "https://docs.acme.dev/sdk",
            fullText: fullPageText
        )

        let pageQuestion = "based on this web page, how do I configure retry backoff?"
        XCTAssertEqual(ConversationRouter.route(transcript: pageQuestion, context: screenContext), .screen)
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "based on this webpage, what is the latest API version?",
                context: screenContext
            ),
            .screen
        )
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "based on this webpage, check online if retry backoff is still deprecated",
                context: screenContext
            ),
            .webReach
        )

        // 1) Vision-capable Studio Broker & T3 Pi: screenshot (1 img) + full Safari page excerpt -> "Page (1 img)".
        let visionCatalog = makeCatalog(mapleHasVision: true)
        var visionSpoken: [InferenceBackend: String] = [:]
        for backend in [InferenceBackend.studioBroker, .piT3] {
            let status = try XCTUnwrap(visionCatalog.status(for: backend))
            let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .vision,
                backend: backend,
                requiresVision: true,
                status: status,
                catalog: visionCatalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: pageQuestion,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    environmentContext: envContext,
                    baseTurnLabel: "Screen",
                    screenOCRText: "VIEWPORT_ONLY_OCR_SHOULD_BE_OMITTED",
                    screenAppName: "Safari",
                    browserPage: safariPage
                )
            )
            XCTAssertEqual(planned.turnLabel, "Page (1 img)")
            XCTAssertEqual(planned.userImages.count, 1)
            XCTAssertTrue(planned.messages[0].content.hasPrefix(BrowserPageContext.pageQuestionSystemPrompt))
            XCTAssertTrue(planned.messages[1].content.contains("Open webpage content (from Safari"))
            XCTAssertTrue(planned.messages[1].content.contains("initial_backoff_ms to 250"))
            XCTAssertTrue(planned.messages[1].content.contains("exponential_jitter"))
            XCTAssertFalse(planned.messages[1].content.contains("VIEWPORT_ONLY_OCR_SHOULD_BE_OMITTED"))

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                replyChunks: ["set max retries to five, initial backoff to 250 milliseconds, ", "and use exponential jitter."]
            )
            visionSpoken[backend] = speakableFromStream(dispatched.finalText)
        }
        XCTAssertEqual(
            visionSpoken[.studioBroker],
            "set max retries to five, initial backoff to 250 milliseconds, and use exponential jitter."
        )
        XCTAssertEqual(visionSpoken[.studioBroker], visionSpoken[.piT3])

        // 2) Text-only parity across T3 Maple (no vision models) AND text-only Studio Broker / T3 Pi:
        //    0 images + full Safari page excerpt -> decideNoVisionFallback(.answerAsText) + "Page".
        let noVisionMapleCatalog = makeCatalog(mapleHasVision: false)
        var textOnlySpoken: [InferenceBackend: String] = [:]
        for backend in allBackends {
            XCTAssertEqual(
                TurnTargetPlanner.decideNoVisionFallback(
                    backend: backend,
                    wantsGrounding: false,
                    wantsSketch: false,
                    hasUsableInk: false,
                    hasSelectedText: false,
                    inkOCRText: nil,
                    inkAccessibilityBlock: nil,
                    screenOCRText: nil,
                    hasBrowserPage: true
                ),
                .answerAsText(showAppTextNotice: false)
            )
            XCTAssertEqual(
                TurnTargetPlanner.decideNoVisionFallback(
                    backend: backend,
                    wantsGrounding: false,
                    wantsSketch: false,
                    hasUsableInk: true,
                    hasSelectedText: false,
                    inkOCRText: nil,
                    inkAccessibilityBlock: nil,
                    screenOCRText: nil,
                    hasBrowserPage: true
                ),
                .answerAsText(showAppTextNotice: false)
            )

            let status = try XCTUnwrap(noVisionMapleCatalog.status(for: backend))
            let chatTarget = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .chat,
                backend: backend,
                requiresVision: false,
                status: status,
                catalog: noVisionMapleCatalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: pageQuestion,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: chatTarget.modelId,
                    mapleTextOnlyFallbackFromScreen: true,
                    environmentContext: envContext,
                    baseTurnLabel: "Screen",
                    screenOCRText: "VIEWPORT_ONLY_OCR_SHOULD_BE_OMITTED",
                    screenAppName: "Safari",
                    browserPage: safariPage
                )
            )
            XCTAssertEqual(planned.turnLabel, "Page")
            XCTAssertTrue(planned.userImages.isEmpty)
            XCTAssertTrue(planned.messages[0].content.hasPrefix(BrowserPageContext.pageQuestionSystemPrompt))
            XCTAssertTrue(planned.messages[1].content.contains("Open webpage content (from Safari"))
            XCTAssertTrue(planned.messages[1].content.contains("initial_backoff_ms to 250"))
            XCTAssertTrue(planned.messages[1].content.contains("exponential_jitter"))
            XCTAssertFalse(planned.messages[1].content.contains("VIEWPORT_ONLY_OCR_SHOULD_BE_OMITTED"))

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: chatTarget,
                messages: planned.messages,
                replyChunks: ["set max retries to five, initial backoff to 250 milliseconds, ", "and use exponential jitter."]
            )
            if let promptCmd = dispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"])
                let sentMessage = promptCmd["message"] as? String ?? ""
                XCTAssertTrue(sentMessage.contains("initial_backoff_ms to 250"))
            }
            textOnlySpoken[backend] = speakableFromStream(dispatched.finalText)
        }

        XCTAssertEqual(textOnlySpoken[.studioBroker], textOnlySpoken[.piT3])
        XCTAssertEqual(textOnlySpoken[.piT3], textOnlySpoken[.piMaple])
        XCTAssertEqual(textOnlySpoken[.piMaple], visionSpoken[.studioBroker])
    }

    // MARK: - 23. Silent Conversational Advocate parity across all backends

    func testSilentConversationalAdvocateParityAcrossAllBackends() async throws {
        // 1) Noise gate drops Whisper artifacts and EN/BN backchannels, passes clinical utterances.
        XCTAssertFalse(AdvocateNoiseGate.shouldEvaluate("<|en|> [BLANK_AUDIO] (silence)"))
        XCTAssertFalse(AdvocateNoiseGate.shouldEvaluate("yeah okay sure"))
        XCTAssertFalse(AdvocateNoiseGate.shouldEvaluate("হ্যাঁ ঠিক আছে"))
        XCTAssertTrue(AdvocateNoiseGate.shouldEvaluate("We should start blood leech therapy right away today."))
        XCTAssertTrue(AdvocateNoiseGate.shouldEvaluate("আমরা এখনই রক্ত জোঁক থেরাপি শুরু করতে পারি।"))

        let catalog = makeCatalog(mapleHasVision: false)

        // 2) Ayurvedic caution -> rare-case checkmark flow across Studio Broker, T3 Pi, and T3 Maple.
        var englishEvaluations: [InferenceBackend: (AdvocateEvaluation, AdvocateEvaluation)] = [:]
        var bengaliEvaluations: [InferenceBackend: AdvocateEvaluation] = [:]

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

            let brief = AdvocateBrief(
                counterparty: "Ayurvedic practitioner",
                goal: AdvocatePreset.medical.exampleGoal,
                backgroundNotes: "Initial consultation, no labs yet.",
                calloutLanguage: .auto,
                preset: .medical
            )
            var session = AdvocateSessionState(brief: brief)
            let t0 = Date(timeIntervalSince1970: 1_700_000_000)

            // Turn 1: unusual recommendation before diagnosis -> high-severity caution warning_box
            let turn1Utterance = "Before any tests, I recommend blood leech therapy this afternoon."
            session.appendTurn(AdvocateTranscriptTurn(timestamp: t0, speakerLabel: "practitioner", text: turn1Utterance))
            let turn1Messages = AdvocatePromptBuilder.buildMessages(state: session, latestUtterance: turn1Utterance)
            XCTAssertEqual(turn1Messages.count, 2)
            XCTAssertTrue(turn1Messages.allSatisfy { $0.images.isEmpty })

            let turn1Reply = [
                "<think>No diagnosis yet; unusual treatment recommended.</think>\n```json\n",
                #"{"action":"caution","severity":"high","claim_summary":"Blood leech therapy suggested before diagnosis","verdict_badge":"Needs Diagnosis","ask_prompt":"Pause & ask: Why recommend this before diagnosing what we're treating?","visual_mark":"warning_box","claim_to_record":"Recommended blood leech therapy prior to diagnosis"}"#,
                "\n```",
            ]
            let turn1Dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: turn1Messages,
                replyChunks: turn1Reply
            )
            let eval1 = try XCTUnwrap(AdvocateResponseParser.parse(turn1Dispatched.finalText))
            XCTAssertEqual(eval1.action, .caution)
            XCTAssertEqual(eval1.severity, .high)
            XCTAssertEqual(eval1.visualMark, .warningBox)
            let callout1 = try XCTUnwrap(session.apply(eval1, now: t0))
            XCTAssertTrue(callout1.pinned)
            XCTAssertNil(callout1.expiresAt)
            XCTAssertEqual(session.claimsLedger, ["Recommended blood leech therapy prior to diagnosis"])

            // Turn 2: rare-case clinical rationale -> calm checkmark support update
            let t1 = t0.addingTimeInterval(6.0)
            let turn2Utterance = "Only in a rare one-percent localized venous congestion case after imaging would we consider it."
            session.appendTurn(AdvocateTranscriptTurn(timestamp: t1, speakerLabel: "practitioner", text: turn2Utterance))
            let turn2Messages = AdvocatePromptBuilder.buildMessages(state: session, latestUtterance: turn2Utterance)
            XCTAssertTrue(turn2Messages.allSatisfy { $0.images.isEmpty })
            XCTAssertTrue(turn2Messages[1].content.contains("Recommended blood leech therapy prior to diagnosis"))

            let turn2Reply = [
                #"{"action":"support","severity":"low","claim_summary":"Clarified as a ~1% rare edge case after imaging","verdict_badge":"Rare Edge Case","ask_prompt":"Pause & ask: Can we confirm imaging first?","visual_mark":"checkmark","claim_to_record":"Clarified leech therapy only applies in ~1% venous congestion cases after imaging"}"#,
            ]
            let turn2Dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: turn2Messages,
                replyChunks: turn2Reply
            )
            let eval2 = try XCTUnwrap(AdvocateResponseParser.parse(turn2Dispatched.finalText))
            XCTAssertEqual(eval2.action, .support)
            XCTAssertEqual(eval2.severity, .low)
            XCTAssertEqual(eval2.visualMark, .checkmark)
            let callout2 = try XCTUnwrap(session.apply(eval2, now: t1))
            XCTAssertFalse(callout2.pinned)
            XCTAssertNotNil(callout2.expiresAt)
            XCTAssertEqual(session.activeCallouts.count, 2)
            englishEvaluations[backend] = (eval1, eval2)

            // Turn 3: Bengali callout parity
            let bnBrief = AdvocateBrief(
                counterparty: "চিকিৎসক",
                goal: "নিরাপদ চিকিৎসা নিশ্চিত করা",
                calloutLanguage: .bengali,
                preset: .medical
            )
            let bnState = AdvocateSessionState(brief: bnBrief)
            let bnUtterance = "কোনো পরীক্ষা ছাড়াই আজ থেকেই জোঁক থেরাপি শুরু করুন।"
            let bnMessages = AdvocatePromptBuilder.buildMessages(state: bnState, latestUtterance: bnUtterance)
            XCTAssertTrue(bnMessages.allSatisfy { $0.images.isEmpty })
            XCTAssertTrue(bnMessages[0].content.contains("বাংলা"))

            let bnReply = [
                "<think>Bengali caution response</think>\n",
                #"{"action":"caution","severity":"high","claim_summary":"পরীক্ষা ছাড়াই জোঁক থেরাপির পরামর্শ","verdict_badge":"যাচাই করুন","ask_prompt":"থামুন ও জিজ্ঞেস করুন: রোগ নির্ণয়ের আগে কেন এই চিকিৎসা?","visual_mark":"warning_box","claim_to_record":"পরীক্ষা ছাড়াই জোঁক থেরাপির পরামর্শ"}"#,
            ]
            let bnDispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: bnMessages,
                replyChunks: bnReply
            )
            let bnEval = try XCTUnwrap(AdvocateResponseParser.parse(bnDispatched.finalText))
            XCTAssertEqual(bnEval.action, .caution)
            XCTAssertEqual(bnEval.visualMark, .warningBox)
            XCTAssertTrue(SpokenLanguageDetector.containsBengaliScript(bnEval.claimSummary))
            XCTAssertTrue(SpokenLanguageDetector.containsBengaliScript(bnEval.verdictBadge))
            XCTAssertTrue(SpokenLanguageDetector.containsBengaliScript(bnEval.askPrompt ?? ""))
            bengaliEvaluations[backend] = bnEval
        }

        XCTAssertEqual(englishEvaluations[.studioBroker]?.0, englishEvaluations[.piT3]?.0)
        XCTAssertEqual(englishEvaluations[.piT3]?.0, englishEvaluations[.piMaple]?.0)
        XCTAssertEqual(englishEvaluations[.studioBroker]?.1, englishEvaluations[.piT3]?.1)
        XCTAssertEqual(englishEvaluations[.piT3]?.1, englishEvaluations[.piMaple]?.1)
        XCTAssertEqual(bengaliEvaluations[.studioBroker], bengaliEvaluations[.piT3])
        XCTAssertEqual(bengaliEvaluations[.piT3], bengaliEvaluations[.piMaple])

        // 3) StudioFailoverPolicy parity across Studio Broker, T3 Pi, and T3 Maple.
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("timeout"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .providerNotReady(.piT3, "busy"),
                backend: .piT3,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("timeout"),
                backend: .piMaple,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("mid-stream disconnect"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: true
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .cancelled,
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
    }

    // MARK: - 24. Bengali end-to-end dispatch, streaming, and failover parity across all backends

    func testBengaliEndToEndDispatchStreamingAndFailoverParityAcrossAllBackends() async throws {
        let bnInstruction = try XCTUnwrap(SpokenLanguageDetector.responseLanguageInstruction(for: .bengali))
        XCTAssertEqual(
            SpokenLanguageDetector.appendingResponseLanguageInstruction(to: "base", for: .english),
            "base"
        )
        let once = SpokenLanguageDetector.appendingResponseLanguageInstruction(to: "base", for: .bengali)
        XCTAssertTrue(once.contains(bnInstruction))
        XCTAssertEqual(
            SpokenLanguageDetector.appendingResponseLanguageInstruction(to: once, for: .bengali),
            once
        )

        let safariPage = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Swift Concurrency Guide",
            url: "https://docs.swift.org/concurrency",
            fullText: "Actors protect mutable state in Swift concurrency with automatic isolation checks."
        )

        // Includes Bengali script, ZWJ (U+200D) / ZWNJ (U+200C) conjuncts, and dari (।).
        let bengaliChunks = [
            "সুইফট অ্যাক্টর র\u{200D}্য\u{09BE}প করা স্টেটকে নিরাপদ রাখে। ",
            "এতে ডেটা রেস\u{200C}এর ঝুঁকি কমে যায়।",
        ]

        let visionCatalog = makeCatalog(mapleHasVision: false)

        // 1) Studio Broker vision turn (1 img) + Bengali response
        let studioStatus = try XCTUnwrap(visionCatalog.status(for: .studioBroker))
        let studioVision = try TurnTargetPlanner.resolveVisionAwareTarget(
            role: .vision,
            backend: .studioBroker,
            requiresVision: true,
            status: studioStatus,
            catalog: visionCatalog,
            selectedModelId: nil,
            selectedProfile: nil
        )
        let studioPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "আমার স্ক্রিনে কী আছে বাংলায় বলো",
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: studioVision.modelId,
                environmentContext: envContext,
                baseTurnLabel: "Screen",
                responseLanguage: .bengali
            )
        )
        XCTAssertEqual(studioPlanned.turnLabel, "Screen (1 img)")
        XCTAssertEqual(studioPlanned.userImages.count, 1)
        XCTAssertTrue(studioPlanned.messages[0].content.contains(bnInstruction))

        // 2) T3 Pi chat/vision turn + Bengali response
        let piT3Status = try XCTUnwrap(visionCatalog.status(for: .piT3))
        let piT3Vision = try TurnTargetPlanner.resolveVisionAwareTarget(
            role: .vision,
            backend: .piT3,
            requiresVision: true,
            status: piT3Status,
            catalog: visionCatalog,
            selectedModelId: nil,
            selectedProfile: nil
        )
        let piT3Planned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "এই পেজটা বাংলায় সংক্ষেপে বলো",
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: piT3Vision.modelId,
                environmentContext: envContext,
                baseTurnLabel: "Screen",
                browserPage: safariPage,
                responseLanguage: .bengali
            )
        )
        XCTAssertEqual(piT3Planned.turnLabel, "Page (1 img)")
        XCTAssertEqual(piT3Planned.userImages.count, 1)
        XCTAssertTrue(piT3Planned.messages[0].content.hasPrefix(BrowserPageContext.pageQuestionSystemPrompt))
        XCTAssertTrue(piT3Planned.messages[0].content.contains(bnInstruction))

        // 3) T3 Maple Screen→OCR & Page turns (0 images) + Bengali response
        let mapleStatus = try XCTUnwrap(visionCatalog.status(for: .piMaple))
        let mapleChat = try TurnTargetPlanner.resolveVisionAwareTarget(
            role: .chat,
            backend: .piMaple,
            requiresVision: false,
            status: mapleStatus,
            catalog: visionCatalog,
            selectedModelId: nil,
            selectedProfile: nil
        )
        let mapleScreenOCR = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "স্ক্রিনে কী দেখাচ্ছে?",
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: mapleChat.modelId,
                mapleTextOnlyFallbackFromScreen: true,
                environmentContext: envContext,
                baseTurnLabel: "Screen",
                screenOCRText: "Build Succeeded — Swift Concurrency",
                screenAppName: "Xcode",
                responseLanguage: .bengali
            )
        )
        XCTAssertEqual(mapleScreenOCR.turnLabel, "Screen→OCR")
        XCTAssertTrue(mapleScreenOCR.userImages.isEmpty)
        XCTAssertTrue(mapleScreenOCR.messages[0].content.contains(bnInstruction))

        let maplePage = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "এই পেজটা বাংলায় সংক্ষেপে বলো",
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: mapleChat.modelId,
                mapleTextOnlyFallbackFromScreen: true,
                environmentContext: envContext,
                baseTurnLabel: "Screen",
                browserPage: safariPage,
                responseLanguage: .bengali
            )
        )
        XCTAssertEqual(maplePage.turnLabel, "Page")
        XCTAssertTrue(maplePage.userImages.isEmpty)
        XCTAssertTrue(maplePage.messages[0].content.hasPrefix(BrowserPageContext.pageQuestionSystemPrompt))
        XCTAssertTrue(maplePage.messages[0].content.contains(bnInstruction))

        // 4) Dispatch across all 3 backends & verify streaming on dari (।) + ZWJ/ZWNJ preservation
        let plans: [(InferenceBackend, PlannedRoleTarget, PlannedTurnPrompt)] = [
            (.studioBroker, studioVision, studioPlanned),
            (.piT3, piT3Vision, piT3Planned),
            (.piMaple, mapleChat, mapleScreenOCR),
            (.piMaple, mapleChat, maplePage),
        ]
        var streamedSanitized: [String] = []
        for (backend, target, planned) in plans {
            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                replyChunks: bengaliChunks
            )
            let prefix = SpokenTextSegmenter.speakablePrefix(dispatched.finalText)
            let first = try XCTUnwrap(
                SpokenTextSegmenter.nextCompleteSentences(speakable: prefix, alreadySpoken: 0),
                "Expected sentence split on Bengali dari (।) for \(backend)"
            )
            XCTAssertTrue(first.text.hasSuffix("।"))
            let rest = SpokenTextSegmenter.remainder(speakable: prefix, alreadySpoken: first.newSpokenLength)
            XCTAssertTrue(rest.hasSuffix("।"))

            let sanitized = SpokenTextSanitizer.sanitize(first.text + " " + rest)
            XCTAssertTrue(SpokenLanguageDetector.containsBengaliScript(sanitized))
            XCTAssertTrue(sanitized.unicodeScalars.contains("\u{200D}"), "Expected ZWJ preserved")
            XCTAssertTrue(sanitized.unicodeScalars.contains("\u{200C}"), "Expected ZWNJ preserved")
            XCTAssertTrue(sanitized.contains("।"))
            streamedSanitized.append(sanitized)
        }
        XCTAssertEqual(Set(streamedSanitized).count, 1)

        // 5) retargetingForTextOnlyFailover preserves webpage prompt + Bengali instruction & strips images
        let retargetedPage = TurnPromptPlanner.retargetingForTextOnlyFailover(piT3Planned.messages)
        XCTAssertTrue(retargetedPage.allSatisfy { $0.images.isEmpty })
        XCTAssertTrue(retargetedPage[0].content.hasPrefix(BrowserPageContext.pageQuestionSystemPrompt))
        XCTAssertTrue(retargetedPage[0].content.contains(bnInstruction))

        let retargetedScreen = TurnPromptPlanner.retargetingForTextOnlyFailover(studioPlanned.messages)
        XCTAssertTrue(retargetedScreen.allSatisfy { $0.images.isEmpty })
        XCTAssertTrue(retargetedScreen[0].content.hasPrefix(SelectionContext.selectedTextQuestionSystemPrompt))
        XCTAssertTrue(retargetedScreen[0].content.contains(bnInstruction))
        XCTAssertEqual(retargetedScreen[0].content.components(separatedBy: bnInstruction).count - 1, 1)
    }

    // MARK: - 25. Maple-mode voice stack isolation and loopback security parity

    func testMapleModeVoiceStackIsolationAndLoopbackSecurityParity() throws {
        // 1) Auto STT/TTS resolves to on-device CPU (no Studio Speech Server) ONLY on .piMaple.
        for backend in InferenceBackend.allCases {
            let expectedAutoSTT: VoiceSTTPreference = (backend == .piMaple) ? .onDeviceCPU : .auto
            let expectedAutoTTS: VoiceTTSPreference = (backend == .piMaple) ? .onDeviceCPU : .auto
            let expectedAllowsStudio = (backend != .piMaple)

            XCTAssertEqual(VoiceSTTPreference.auto.effectivePreference(activeBackend: backend), expectedAutoSTT)
            XCTAssertEqual(VoiceSTTPreference.auto.effectiveAllowsStudioSpeechServer(activeBackend: backend), expectedAllowsStudio)
            XCTAssertEqual(VoiceTTSPreference.auto.effectivePreference(activeBackend: backend), expectedAutoTTS)
            XCTAssertEqual(VoiceTTSPreference.auto.effectiveAllowsStudioSpeechServer(activeBackend: backend), expectedAllowsStudio)

            // Explicit overrides are respected on every backend, including Maple.
            XCTAssertEqual(VoiceSTTPreference.speechServer.effectivePreference(activeBackend: backend), .speechServer)
            XCTAssertTrue(VoiceSTTPreference.speechServer.effectiveAllowsStudioSpeechServer(activeBackend: backend))
            XCTAssertEqual(VoiceSTTPreference.appleBuiltIn.effectivePreference(activeBackend: backend), .appleBuiltIn)
            XCTAssertFalse(VoiceSTTPreference.appleBuiltIn.effectiveAllowsStudioSpeechServer(activeBackend: backend))
            XCTAssertEqual(VoiceSTTPreference.onDeviceCPU.effectivePreference(activeBackend: backend), .onDeviceCPU)
            XCTAssertFalse(VoiceSTTPreference.onDeviceCPU.effectiveAllowsStudioSpeechServer(activeBackend: backend))

            XCTAssertEqual(VoiceTTSPreference.speechServer.effectivePreference(activeBackend: backend), .speechServer)
            XCTAssertTrue(VoiceTTSPreference.speechServer.effectiveAllowsStudioSpeechServer(activeBackend: backend))
            XCTAssertEqual(VoiceTTSPreference.appleBuiltIn.effectivePreference(activeBackend: backend), .appleBuiltIn)
            XCTAssertFalse(VoiceTTSPreference.appleBuiltIn.effectiveAllowsStudioSpeechServer(activeBackend: backend))
            XCTAssertEqual(VoiceTTSPreference.onDeviceCPU.effectivePreference(activeBackend: backend), .onDeviceCPU)
            XCTAssertFalse(VoiceTTSPreference.onDeviceCPU.effectiveAllowsStudioSpeechServer(activeBackend: backend))
        }

        // 2) Loopback validation parity across PiSecurityPolicy, OpenAICompatClient, and LocalSpeechServerClient.
        let allowedURLs = [
            "http://127.0.0.1:8895/v1",
            "https://127.0.0.1:8301/health",
            "http://localhost:8301",
            "http://[::1]:8895/v1",
            "https://[::1]:8301/v1/audio/speech",
        ]
        for raw in allowedURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(PiSecurityPolicy.isLoopbackURL(url), "PiSecurityPolicy should allow \(raw)")
            XCTAssertTrue(OpenAICompatClient.isValidLoopbackURL(url), "OpenAICompatClient should allow \(raw)")
            XCTAssertTrue(LocalSpeechServerClient.isLoopbackURL(url), "LocalSpeechServerClient should allow \(raw)")
        }

        let rejectedURLs = [
            "https://api.openai.com/v1",
            "http://192.168.1.50:8895/v1",
            "http://10.0.0.4:8301/health",
            "ftp://127.0.0.1:8301/file",
            "file:///Users/tester/secret.txt",
            "http://127.0.0.1:3773/api",
            "http://localhost:3774/ws",
            "http://[::1]:3773/rpc",
        ]
        for raw in rejectedURLs {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(PiSecurityPolicy.isLoopbackURL(url), "PiSecurityPolicy should reject \(raw)")
            XCTAssertFalse(OpenAICompatClient.isValidLoopbackURL(url), "OpenAICompatClient should reject \(raw)")
            XCTAssertFalse(LocalSpeechServerClient.isLoopbackURL(url), "LocalSpeechServerClient should reject \(raw)")
        }

        // 3) Image MIME detection parity across InferenceChatMessage, OpenAICompatClient, and PiHarnessClient.
        let pngData = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        XCTAssertEqual(InferenceChatMessage.imageMimeType(for: pngData), "image/png")
        XCTAssertEqual(InferenceChatMessage.imageMimeType(for: fullScreenshotJPEG), "image/jpeg")

        let mimeMessages: [InferenceChatMessage] = [.user("inspect", images: [pngData, fullScreenshotJPEG])]
        let piPayload = PiHarnessClient.formatPromptPayload(from: mimeMessages)
        XCTAssertEqual(piPayload.images.map(\.mimeType), ["image/png", "image/jpeg"])

        let studioBody = try OpenAICompatClient.buildChatRequestBody(
            InferenceChatRequest(backend: .studioBroker, modelId: "gemma-4", messages: mimeMessages)
        )
        let studioJSON = try XCTUnwrap(JSONSerialization.jsonObject(with: studioBody) as? [String: Any])
        let encodedMsgs = try XCTUnwrap(studioJSON["messages"] as? [[String: Any]])
        let contentParts = try XCTUnwrap(encodedMsgs[0]["content"] as? [[String: Any]])
        let urls = contentParts.compactMap { ($0["image_url"] as? [String: Any])?["url"] as? String }
        XCTAssertEqual(urls.count, 2)
        XCTAssertTrue(urls[0].hasPrefix("data:image/png;base64,"))
        XCTAssertTrue(urls[1].hasPrefix("data:image/jpeg;base64,"))
    }

    // MARK: - 26. Real-time 3D streaming and Bengali [SAY] narration parity across all backends

    func testRealtime3DStreamingAndBengaliSayParityAcrossAllBackends() async throws {
        // 1) Prompt variants: English default vs Bengali [SAY] rule for both 2D and 3D.
        let prompt3DEN = VisualStagePrompts.systemPrompt(is3D: true)
        XCTAssertEqual(prompt3DEN, VisualStagePrompts.systemPrompt(is3D: true, responseLanguage: .english))
        XCTAssertFalse(prompt3DEN.contains("language rule:"))

        let prompt3DBN = VisualStagePrompts.systemPrompt(is3D: true, responseLanguage: .bengali)
        XCTAssertTrue(prompt3DBN.hasPrefix(VisualStagePrompts.systemPrompt3D))
        XCTAssertTrue(prompt3DBN.contains("language rule:"))
        XCTAssertTrue(prompt3DBN.contains("বাংলা"))
        XCTAssertTrue(prompt3DBN.contains("window.LC3D"))

        let prompt2DBN = VisualStagePrompts.systemPrompt(is3D: false, responseLanguage: .bengali)
        XCTAssertTrue(prompt2DBN.hasPrefix(VisualStagePrompts.systemPrompt))
        XCTAssertTrue(prompt2DBN.contains("language rule:"))

        // 2) Explicit 3D vs 2D routing parity.
        let explicit3DTranscript = "build a 3D model of a chair"
        XCTAssertEqual(
            DrawingRouting.route(transcript: explicit3DTranscript, context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .visualStage
        )
        XCTAssertTrue(VisualStageIntent.wants3D(explicit3DTranscript))

        let explicit2DOverride = "sketch a V8 engine in 2D"
        XCTAssertEqual(
            DrawingRouting.route(transcript: explicit2DOverride, context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .screenSketch
        )
        XCTAssertFalse(VisualStageIntent.wants3D(explicit2DOverride))

        // 3) Live 3D streaming sandbox HTML + progressiveBuild3D toggle.
        let liveHTML = VisualStageSandbox.live3DStreamingHTML(title: "V8 Engine")
        XCTAssertTrue(liveHTML.contains("window.__lcLiveStream"))
        XCTAssertTrue(liveHTML.contains(VisualStageSandbox.cspHeader))
        XCTAssertTrue(liveHTML.contains("window.__lc3DProgressiveBuild = true"))

        let wrappedProgressive = VisualStageSandbox.wrapOfflineDocument(
            body: "<canvas id=\"stage3d\"></canvas>",
            progressiveBuild3D: true
        )
        XCTAssertTrue(wrappedProgressive.contains("window.__lc3DProgressiveBuild = true"))

        let wrappedStatic = VisualStageSandbox.wrapOfflineDocument(
            body: "<canvas id=\"stage3d\"></canvas>",
            progressiveBuild3D: false
        )
        XCTAssertTrue(wrappedStatic.contains("window.__lc3DProgressiveBuild = false"))

        // 4) Incremental 3D primitive extraction + early Bengali [SAY] across all 3 backends (0 images).
        let streamed3DChunks = [
            "[SAY] দেখো কীভাবে ভি-এইট ইঞ্জিনের পিস্টন আর গিয়ার একসাথে ঘোরে।\n",
            "[STAGE]\n<canvas id=\"stage3d\" style=\"width:100%;height:100%\"></canvas>\n<script>\nconst scene = window.LC3D.createScene('stage3d', { style: 'shaded' });\n",
            "scene.addGrid({ size: 6, divisions: 12, y: -1.4 });\n",
            "scene.addCylinder({ radius: 0.4, height: 1.2, pos: [-0.8, 0, 0], color: '#58a6ff' });\n",
            "scene.addGear({ radius: 0.7, teeth: 12, thickness: 0.25, pos: [0, -0.8, 0], color: '#ffc757' });\n",
            "scene.addLabel3D({ text: 'পিস্টন', pos: [-0.8, 0.9, 0], color: '#5ce0a8' });\n</script>",
        ]

        let catalog = makeCatalog(mapleHasVision: false)
        var parsedStages: [InferenceBackend: ParsedVisualStage] = [:]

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
            let messages: [InferenceChatMessage] = [
                .system(prompt3DBN),
                .user("show me a 3D V8 engine in bengali"),
            ]

            final class Stream3DObserver: @unchecked Sendable {
                private let lock = NSLock()
                var earlySay: String?
                var maxPrimitives = 0
                var progression: [Int] = []

                func record(_ accumulated: String) {
                    lock.lock()
                    defer { lock.unlock() }
                    if earlySay == nil {
                        earlySay = VisualStageParser.extractEarlyNarration(from: accumulated)
                    }
                    let extracted = VisualStage3DStreamExtractor.extractPrimitives(from: accumulated)
                    if extracted.count != progression.last {
                        progression.append(extracted.count)
                    }
                    maxPrimitives = max(maxPrimitives, extracted.count)
                }
            }
            let observer = Stream3DObserver()

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: messages,
                replyChunks: streamed3DChunks,
                onAccumulated: { accumulated in
                    observer.record(accumulated)
                }
            )

            if let promptCmd = dispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"])
            }
            let earlySay = try XCTUnwrap(observer.earlySay, "Expected early Bengali [SAY] on \(backend)")
            XCTAssertTrue(SpokenLanguageDetector.containsBengaliScript(earlySay))
            XCTAssertTrue(earlySay.contains("।"))
            XCTAssertEqual(observer.maxPrimitives, 4)
            XCTAssertTrue(observer.progression.contains(1))
            XCTAssertTrue(observer.progression.contains(4))

            let finalExtracted = VisualStage3DStreamExtractor.extractPrimitives(from: dispatched.finalText)
            XCTAssertEqual(finalExtracted.map(\.method), ["addGrid", "addCylinder", "addGear", "addLabel3D"])

            let parsed = try XCTUnwrap(VisualStageParser.parse(dispatched.finalText))
            XCTAssertEqual(parsed.narration, earlySay)
            XCTAssertTrue(parsed.htmlBody.contains("window.LC3D.createScene"))
            parsedStages[backend] = parsed
        }

        XCTAssertEqual(parsedStages[.studioBroker], parsedStages[.piT3])
        XCTAssertEqual(parsedStages[.piT3], parsedStages[.piMaple])
    }

    // MARK: - 27. Page+Web failover eligibility, host normalization, and live activity status parity

    func testPagePlusWebFailoverAndLiveActivityStatusParityAcrossAllBackends() throws {
        // 1) TurnPromptPlanner.supportsTextOnlyBusyFailover eligibility across all 5 extracted-text markers vs bare image.
        let safariPage = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Swift Package Manager",
            url: "https://WWW.Swift.org/package-manager/getting-started",
            fullText: "Swift Package Manager handles dependency resolution, manifest parsing, and build targets."
        )
        let pageWithImage = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "based on this page, what does SPM handle?",
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "gemma-4-e4b-it-OptiQ-4bit",
                baseTurnLabel: "Screen",
                browserPage: safariPage
            )
        )
        XCTAssertEqual(pageWithImage.turnLabel, "Page (1 img)")
        XCTAssertTrue(TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: pageWithImage.messages))

        let inkOCRInput = TurnInkInput(
            markKind: .circle,
            markerColourName: "red",
            gestureSummary: "circled text",
            accessibilityBlock: "",
            markedCropImageData: markedCropJPEG,
            ocrText: "headless node"
        )
        let inkOCRPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "explain what I circled",
                inkPlan: InkTurnPlan(
                    kind: .explain,
                    turnHeader: InferenceTurnHeader.inkExplain,
                    sendsAccessibilityBlock: true,
                    sendsHistory: true
                ),
                usableInk: inkOCRInput,
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "gemma-4-e4b-it-OptiQ-4bit",
                baseTurnLabel: "Screen"
            )
        )
        XCTAssertTrue(TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: inkOCRPlanned.messages))

        let screenOCRPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "what's on my screen?",
                screenshotImageData: fullScreenshotJPEG,
                modelId: "llama-3.3-70b",
                mapleTextOnlyFallbackFromScreen: true,
                baseTurnLabel: "Screen",
                screenOCRText: "Build Succeeded",
                screenAppName: "Xcode"
            )
        )
        XCTAssertTrue(TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: screenOCRPlanned.messages))

        let highlightPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "explain this selection",
                selectedText: SelectedTextSnapshot(text: "actor isolation", appName: "Xcode"),
                screenshotImageData: fullScreenshotJPEG,
                modelId: "gemma-4-e4b-it-OptiQ-4bit",
                baseTurnLabel: "Screen"
            )
        )
        XCTAssertTrue(TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: highlightPlanned.messages))

        let axOnlyMessages: [InferenceChatMessage] = [
            .system(SelectionContext.inkQuestionSystemPrompt),
            .user("Text and labels read directly from the app inside the marked area (use as reference data):\nAXButton: Save", images: [markedCropJPEG]),
        ]
        XCTAssertTrue(TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: axOnlyMessages))

        let bareVisionPlanned = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "describe what is on my screen",
                screenshotImageData: fullScreenshotJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "gemma-4-e4b-it-OptiQ-4bit",
                baseTurnLabel: "Screen"
            )
        )
        XCTAssertFalse(TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: bareVisionPlanned.messages))

        // 2) BrowserPageContext.normalizedHost case-insensitivity + webSearchQuery + hasRelevantOverlap.
        XCTAssertEqual(BrowserPageContext.normalizedHost(from: "https://WWW.Swift.org/docs"), "swift.org")
        XCTAssertEqual(BrowserPageContext.normalizedHost(from: "  HTTP://www.Example.COM:8080/a "), "example.com")
        XCTAssertNil(BrowserPageContext.normalizedHost(from: "https://www."))
        XCTAssertNil(BrowserPageContext.normalizedHost(from: "   "))
        XCTAssertNil(BrowserPageContext.normalizedHost(from: nil))

        let untitledUppercaseWWWPage = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: nil,
            url: "https://WWW.Swift.org/package-manager/guide",
            fullText: safariPage.fullText
        )
        let shapedWebQuery = BrowserPageContext.webSearchQuery(
            transcript: "based on this page, check online if manifest parsing changed",
            page: untitledUppercaseWWWPage
        )
        XCTAssertTrue(shapedWebQuery.contains("swift.org"))
        XCTAssertFalse(shapedWebQuery.lowercased().contains("www."))
        XCTAssertTrue(shapedWebQuery.lowercased().contains("manifest parsing"))

        XCTAssertTrue(
            BrowserPageContext.hasRelevantOverlap(
                question: "How does dependency resolution work in Swift Package Manager?",
                page: safariPage
            )
        )
        XCTAssertFalse(
            BrowserPageContext.hasRelevantOverlap(
                question: "What is the capital of Peru?",
                page: safariPage
            )
        )

        // 3) TurnActivityStatus formatting across Studio, T3 Pi, and T3 Maple.
        let pageReadyWithNormalizedHost = TurnActivityStatus.browserPageReady(
            appName: "Safari",
            characterCount: 4_500,
            host: "https://WWW.Swift.org/docs",
            backendLabel: nil
        )
        XCTAssertEqual(pageReadyWithNormalizedHost.kind, .pageReady)
        XCTAssertFalse(pageReadyWithNormalizedHost.isNetworkCall)
        XCTAssertTrue(pageReadyWithNormalizedHost.text.contains("swift.org"), "Expected normalized host in: \(pageReadyWithNormalizedHost.text)")
        XCTAssertFalse(pageReadyWithNormalizedHost.text.contains("WWW."))
        XCTAssertLessThanOrEqual(pageReadyWithNormalizedHost.text.count, 48)

        for backend in InferenceBackend.allCases {
            let pageReady = TurnActivityStatus.browserPageReady(
                appName: "Safari",
                characterCount: 4_500,
                host: "WWW.Swift.org",
                backendLabel: backend.shortName
            )
            XCTAssertEqual(pageReady.kind, .pageReady)
            XCTAssertFalse(pageReady.isNetworkCall)
            XCTAssertTrue(pageReady.text.contains("Safari"))
            XCTAssertTrue(pageReady.text.contains("4.5k"))
            XCTAssertTrue(pageReady.text.contains(backend.shortName))
            XCTAssertLessThanOrEqual(pageReady.text.count, 48)

            let thinking = TurnActivityStatus.thinking(backendShortName: backend.shortName, contextNote: "Read screen")
            XCTAssertEqual(thinking.kind, .thinking)
            XCTAssertFalse(thinking.isNetworkCall)
            XCTAssertEqual(thinking.text, "Read screen · Thinking (\(backend.shortName))…")
        }

        let pageAndWebStatus = TurnActivityStatus.searchingWeb(alsoHasPage: true, appName: "Safari")
        XCTAssertEqual(pageAndWebStatus.kind, .webSearch)
        XCTAssertTrue(pageAndWebStatus.isNetworkCall)
        XCTAssertEqual(pageAndWebStatus.text, "Read Safari · Searching the web…")
    }

    // MARK: - 28. Live Companion screen-watching & tap-to-toggle parity across all backends

    func testLiveCompanionScreenWatchingAndTapToggleParityAcrossAllBackends() async throws {
        // 1) Tap-to-toggle vs hold trigger modes + echo gate + conversational policy checks.
        XCTAssertEqual(DictationTriggerMode.hold.shortLabel, "Hold")
        XCTAssertEqual(DictationTriggerMode.tapToToggle.shortLabel, "Tap toggle")

        var echoGate = LiveCompanionEchoGate()
        let speechEnd = Date(timeIntervalSince1970: 1_700_000_100)
        echoGate.recordSpeechEnded(at: speechEnd)
        XCTAssertFalse(echoGate.shouldAcceptAudioSegment(isAssistantSpeaking: true, segmentStartedAt: speechEnd.addingTimeInterval(2.0)))
        XCTAssertFalse(echoGate.shouldAcceptAudioSegment(isAssistantSpeaking: false, segmentStartedAt: speechEnd.addingTimeInterval(0.30)))
        XCTAssertTrue(echoGate.shouldAcceptAudioSegment(isAssistantSpeaking: false, segmentStartedAt: speechEnd.addingTimeInterval(0.60)))

        let plainQuestion = "why did the latency spike?"
        XCTAssertTrue(LiveCompanionPolicy.shouldProcessUtterance(plainQuestion))
        XCTAssertFalse(LiveCompanionPolicy.shouldProcessUtterance("mm-hm"))
        XCTAssertFalse(LiveCompanionPolicy.wantsStopLiveCompanion(plainQuestion))
        XCTAssertTrue(LiveCompanionPolicy.wantsStopLiveCompanion("stop live mode"))
        XCTAssertTrue(LiveCompanionPolicy.wantsStopLiveCompanion("লাইভ মোড বন্ধ করো"))

        // Plain conversational question routes to .text, yet watchScreenEnabled attaches screen/page context.
        let plainRoute = ConversationRouter.route(transcript: plainQuestion, context: screenContext)
        XCTAssertEqual(plainRoute, .text)
        XCTAssertTrue(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: plainRoute, watchScreenEnabled: true))
        XCTAssertFalse(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: plainRoute, watchScreenEnabled: false))

        let timerRoute = ConversationRouter.route(transcript: "set a timer for 2 minutes", context: screenContext)
        XCTAssertEqual(timerRoute, .setTimer)
        XCTAssertFalse(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: timerRoute, watchScreenEnabled: true))

        let liveScreenOCR = "Grafana — Production API\np99 latency: 842 ms at 14:22 UTC\nCause: connection pool exhausted"
        let liveSafariPage = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Production Incident Dashboard",
            url: "https://metrics.internal.example/api",
            fullText: "Production API Latency Report\n\nAt 14:22 UTC p99 latency spiked to 842 ms because the database connection pool hit 100% saturation."
        )

        // 2) Vision-capable backends (Studio Broker & T3 Pi): plain .text turn with live screen watching attaches 1 image + hint.
        let catalog = makeCatalog(mapleHasVision: false)
        var visionSpoken: [InferenceBackend: String] = [:]
        for backend in [InferenceBackend.studioBroker, .piT3] {
            let status = try XCTUnwrap(catalog.status(for: backend))
            let visionTarget = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .vision,
                backend: backend,
                requiresVision: true,
                status: status,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )

            let screenPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: plainQuestion,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: visionTarget.modelId,
                    environmentContext: envContext,
                    customSystemPrompt: LiveCompanionPolicy.liveScreenWatchingHint,
                    baseTurnLabel: "Screen"
                )
            )
            XCTAssertEqual(screenPlanned.userImages.count, 1)
            XCTAssertEqual(screenPlanned.turnLabel, "Screen (1 img)")
            XCTAssertTrue(screenPlanned.messages[0].content.contains(LiveCompanionPolicy.liveScreenWatchingHint))

            let pagePlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: plainQuestion,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: visionTarget.modelId,
                    environmentContext: envContext,
                    customSystemPrompt: LiveCompanionPolicy.liveScreenWatchingHint,
                    baseTurnLabel: "Screen",
                    browserPage: liveSafariPage
                )
            )
            XCTAssertEqual(pagePlanned.userImages.count, 1)
            XCTAssertEqual(pagePlanned.turnLabel, "Page (1 img)")
            XCTAssertTrue(pagePlanned.messages[0].content.contains(LiveCompanionPolicy.liveScreenWatchingHint))
            XCTAssertTrue(pagePlanned.messages[1].content.contains("connection pool hit 100% saturation"))

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: visionTarget,
                messages: pagePlanned.messages,
                replyChunks: ["p99 latency spiked to 842 milliseconds ", "because the database connection pool saturated."]
            )
            visionSpoken[backend] = speakableFromStream(dispatched.finalText)
        }
        XCTAssertEqual(
            visionSpoken[.studioBroker],
            "p99 latency spiked to 842 milliseconds because the database connection pool saturated."
        )
        XCTAssertEqual(visionSpoken[.studioBroker], visionSpoken[.piT3])

        // 3) Text-only / T3 Maple parity (0 images): Screen->OCR and Page both carry liveScreenWatchingHint across all 3 backends.
        var ocrSpoken: [InferenceBackend: String] = [:]
        var pageSpoken: [InferenceBackend: String] = [:]
        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            let chatTarget = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: .chat,
                backend: backend,
                requiresVision: false,
                status: status,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )

            XCTAssertEqual(
                TurnTargetPlanner.decideNoVisionFallback(
                    backend: backend,
                    wantsGrounding: false,
                    wantsSketch: false,
                    hasUsableInk: false,
                    hasSelectedText: false,
                    screenOCRText: liveScreenOCR,
                    hasBrowserPage: false
                ),
                .answerAsText(showAppTextNotice: false)
            )
            XCTAssertEqual(
                TurnTargetPlanner.decideNoVisionFallback(
                    backend: backend,
                    wantsGrounding: false,
                    wantsSketch: false,
                    hasUsableInk: false,
                    hasSelectedText: false,
                    screenOCRText: nil,
                    hasBrowserPage: true
                ),
                .answerAsText(showAppTextNotice: false)
            )

            let screenOCRPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: plainQuestion,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: chatTarget.modelId,
                    mapleTextOnlyFallbackFromScreen: true,
                    environmentContext: envContext,
                    customSystemPrompt: LiveCompanionPolicy.liveScreenWatchingHint,
                    baseTurnLabel: "Screen",
                    screenOCRText: liveScreenOCR,
                    screenAppName: "Grafana"
                )
            )
            XCTAssertTrue(screenOCRPlanned.userImages.isEmpty)
            XCTAssertEqual(screenOCRPlanned.turnLabel, "Screen→OCR")
            XCTAssertTrue(screenOCRPlanned.messages[0].content.contains(LiveCompanionPolicy.liveScreenWatchingHint))
            XCTAssertTrue(screenOCRPlanned.messages[1].content.contains("connection pool exhausted"))

            let ocrDispatched = try await dispatchThroughBackend(
                backend: backend,
                target: chatTarget,
                messages: screenOCRPlanned.messages,
                replyChunks: ["p99 latency jumped to 842 milliseconds ", "after the connection pool ran out."]
            )
            if let promptCmd = ocrDispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"], "Text-only Live Companion Screen→OCR must send 0 images on \(backend)")
            }
            ocrSpoken[backend] = speakableFromStream(ocrDispatched.finalText)

            let pageOnlyPlanned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: plainQuestion,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: chatTarget.modelId,
                    mapleTextOnlyFallbackFromScreen: true,
                    environmentContext: envContext,
                    customSystemPrompt: LiveCompanionPolicy.liveScreenWatchingHint,
                    baseTurnLabel: "Screen",
                    browserPage: liveSafariPage
                )
            )
            XCTAssertTrue(pageOnlyPlanned.userImages.isEmpty)
            XCTAssertEqual(pageOnlyPlanned.turnLabel, "Page")
            XCTAssertTrue(pageOnlyPlanned.messages[0].content.contains(LiveCompanionPolicy.liveScreenWatchingHint))
            XCTAssertTrue(pageOnlyPlanned.messages[1].content.contains("connection pool hit 100% saturation"))

            let pageDispatched = try await dispatchThroughBackend(
                backend: backend,
                target: chatTarget,
                messages: pageOnlyPlanned.messages,
                replyChunks: ["p99 latency spiked to 842 milliseconds ", "because the database connection pool saturated."]
            )
            if let promptCmd = pageDispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"], "Text-only Live Companion Page must send 0 images on \(backend)")
            }
            pageSpoken[backend] = speakableFromStream(pageDispatched.finalText)
        }
        XCTAssertEqual(ocrSpoken[.studioBroker], ocrSpoken[.piT3])
        XCTAssertEqual(ocrSpoken[.piT3], ocrSpoken[.piMaple])
        XCTAssertEqual(pageSpoken[.studioBroker], pageSpoken[.piT3])
        XCTAssertEqual(pageSpoken[.piT3], pageSpoken[.piMaple])
        XCTAssertEqual(pageSpoken[.piMaple], visionSpoken[.studioBroker])

        // 4) Bengali responseLanguage parity in live screen-watching mode across Studio Broker, T3 Pi, and T3 Maple.
        let bengaliQuestion = "এখানে ল্যাটেন্সি কেন বাড়ল?"
        XCTAssertTrue(LiveCompanionPolicy.shouldProcessUtterance(bengaliQuestion))
        XCTAssertEqual(
            SpokenLanguageDetector.effectiveResponseLanguage(mode: .auto, transcript: bengaliQuestion),
            .bengali
        )
        let bengaliRoute = ConversationRouter.route(transcript: bengaliQuestion, context: screenContext)
        XCTAssertEqual(bengaliRoute, .text)
        XCTAssertTrue(LiveCompanionPolicy.shouldAttachLiveScreenContext(route: bengaliRoute, watchScreenEnabled: true))

        var bengaliSpoken: [InferenceBackend: String] = [:]
        for backend in allBackends {
            let status = try XCTUnwrap(catalog.status(for: backend))
            let isTextOnly = (backend == .piMaple)
            let target = try TurnTargetPlanner.resolveVisionAwareTarget(
                role: isTextOnly ? .chat : .vision,
                backend: backend,
                requiresVision: !isTextOnly,
                status: status,
                catalog: catalog,
                selectedModelId: nil,
                selectedProfile: nil
            )
            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: bengaliQuestion,
                    screenshotImageData: fullScreenshotJPEG,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    mapleTextOnlyFallbackFromScreen: isTextOnly,
                    environmentContext: envContext,
                    customSystemPrompt: LiveCompanionPolicy.liveScreenWatchingHint,
                    baseTurnLabel: "Screen",
                    screenOCRText: liveScreenOCR,
                    screenAppName: "Grafana",
                    responseLanguage: .bengali
                )
            )
            XCTAssertEqual(planned.userImages.count, isTextOnly ? 0 : 1)
            XCTAssertEqual(planned.turnLabel, isTextOnly ? "Screen→OCR" : "Screen (1 img)")
            XCTAssertTrue(planned.messages[0].content.contains(LiveCompanionPolicy.liveScreenWatchingHint))
            XCTAssertTrue(planned.messages[0].content.contains("বাংলা"))

            let dispatched = try await dispatchThroughBackend(
                backend: backend,
                target: target,
                messages: planned.messages,
                replyChunks: ["কানেকশন পুল ভরে যাওয়ায় ", "ল্যাটেন্সি ৮৪২ মিলিসেকেন্ডে বেড়ে গেছে।"]
            )
            if isTextOnly, let promptCmd = dispatched.piPromptCommand {
                XCTAssertNil(promptCmd["images"])
            }
            bengaliSpoken[backend] = speakableFromStream(dispatched.finalText)
        }
        XCTAssertEqual(
            bengaliSpoken[.studioBroker],
            "কানেকশন পুল ভরে যাওয়ায় ল্যাটেন্সি ৮৪২ মিলিসেকেন্ডে বেড়ে গেছে।"
        )
        XCTAssertEqual(bengaliSpoken[.studioBroker], bengaliSpoken[.piT3])
        XCTAssertEqual(bengaliSpoken[.piT3], bengaliSpoken[.piMaple])
    }
}
