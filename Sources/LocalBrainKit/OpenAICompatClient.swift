//
//  OpenAICompatClient.swift
//  LocalBrainKit
//
//  Local OpenAI-compatible HTTP client for the Studio Broker on 127.0.0.1:8895/v1.
//  Strictly enforces loopback-only endpoints (no cloud calls).
//

import Foundation

/// Rejects every HTTP redirect so loopback-only requests can never be bounced off-host.
final class NoRedirectDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

/// OpenAI-compatible streaming client for the local Studio Broker (`http://127.0.0.1:8895/v1`).
public final class OpenAICompatClient: InferenceProvider, @unchecked Sendable {
    public static let defaultBaseURL = URL(string: "http://127.0.0.1:8895/v1")!
    public static let maxResponseBytes = 32 * 1024 * 1024

    private static let excludedModelTypes: Set<String> = [
        "audio_tts",
        "audio_stt",
        "embedding",
    ]

    public let backend: InferenceBackend = .studioBroker
    public let baseURL: URL
    private let apiKey: String
    private let session: URLSession
    private let lock = NSLock()
    private var activeRequestToken: UUID?
    private var activeAbortHandler: (@Sendable () -> Void)?

    public init(
        baseURL: URL = OpenAICompatClient.defaultBaseURL,
        apiKey: String = "local",
        session: URLSession? = nil
    ) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 120
            config.timeoutIntervalForResource = 300
            config.waitsForConnectivity = false
            config.urlCache = nil
            self.session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        }
    }

    // MARK: - Loopback validation & URL helpers

    /// True only when `url` uses `http`/`https` on a loopback host and does not target
    /// blocked T3 Code control-plane ports.
    public static func isValidLoopbackURL(_ url: URL) -> Bool {
        PiSecurityPolicy.isLoopbackURL(url)
    }

    static func healthURL(from baseURL: URL) -> URL {
        var components = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
        components?.path = "/health"
        components?.query = nil
        components?.fragment = nil
        return components?.url ?? baseURL.appendingPathComponent("health")
    }

    static func modelsURL(from baseURL: URL) -> URL {
        let normalized = normalizedV1BaseURL(baseURL)
        return normalized.appendingPathComponent("models")
    }

    static func chatCompletionsURL(from baseURL: URL) -> URL {
        let normalized = normalizedV1BaseURL(baseURL)
        return normalized.appendingPathComponent("chat/completions")
    }

    private static func normalizedV1BaseURL(_ url: URL) -> URL {
        let trimmedPath = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if trimmedPath.isEmpty {
            return url.appendingPathComponent("v1")
        }
        return url
    }

    // MARK: - InferenceProvider

    public func probe() async -> ProviderStatus {
        guard Self.isValidLoopbackURL(baseURL) else {
            return ProviderStatus(
                backend: .studioBroker,
                ready: false,
                reason: "Blocked non-loopback or disallowed URL: \(baseURL.absoluteString)"
            )
        }

        // Check GET /health with a short 2.5s timeout first.
        var healthRequest = URLRequest(url: Self.healthURL(from: baseURL))
        healthRequest.timeoutInterval = 2.5
        healthRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        var healthVersion: String?
        do {
            let (healthData, healthResponse) = try await session.data(for: healthRequest)
            guard let http = healthResponse as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (healthResponse as? HTTPURLResponse)?.statusCode ?? 0
                return ProviderStatus(
                    backend: .studioBroker,
                    ready: false,
                    reason: "Studio Broker /health returned HTTP \(code)"
                )
            }
            if let obj = try? JSONSerialization.jsonObject(with: healthData) as? [String: Any] {
                healthVersion = obj["version"] as? String
            }
        } catch {
            return ProviderStatus(
                backend: .studioBroker,
                ready: false,
                reason: "Studio Broker is not reachable on \(baseURL.host ?? "127.0.0.1"):\(baseURL.port ?? 8895)"
            )
        }

        // Fetch GET /v1/models.
        var modelsRequest = URLRequest(url: Self.modelsURL(from: baseURL))
        modelsRequest.timeoutInterval = 5.0
        modelsRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")

        do {
            let (data, response) = try await session.data(for: modelsRequest)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                return ProviderStatus(
                    backend: .studioBroker,
                    ready: false,
                    reason: "Studio Broker /v1/models returned HTTP \(code)",
                    version: healthVersion
                )
            }
            let models = try Self.parseModelsResponse(data)
            return ProviderStatus(
                backend: .studioBroker,
                ready: true,
                models: models,
                defaultModel: models.first?.id,
                version: healthVersion
            )
        } catch {
            return ProviderStatus(
                backend: .studioBroker,
                ready: false,
                reason: error.localizedDescription,
                version: healthVersion
            )
        }
    }

    public func streamChat(
        _ request: InferenceChatRequest,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, metrics: InferenceTurnMetrics) {
        let (text, metrics, _) = try await performStreamChat(
            request,
            shouldAbort: nil,
            onToken: onToken
        )
        return (text, metrics)
    }

    /// Streams chat completions from the local Studio Broker and aborts the HTTP stream
    /// early as soon as `shouldAbort(accumulatedText)` returns `true`, returning the
    /// accumulated text, turn metrics, and `abortedEarly: true` without throwing
    /// `InferenceError.cancelled`. External task cancellation and `abortActiveRequest()`
    /// still throw `InferenceError.cancelled`.
    public func streamChatEarlyAbort(
        _ request: InferenceChatRequest,
        shouldAbort: @escaping @Sendable (String) -> Bool,
        onToken: @escaping @Sendable (String) -> Void = { _ in }
    ) async throws -> (text: String, metrics: InferenceTurnMetrics, abortedEarly: Bool) {
        try await performStreamChat(
            request,
            shouldAbort: shouldAbort,
            onToken: onToken
        )
    }

    private func performStreamChat(
        _ request: InferenceChatRequest,
        shouldAbort: (@Sendable (String) -> Bool)?,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, metrics: InferenceTurnMetrics, abortedEarly: Bool) {
        guard Self.isValidLoopbackURL(baseURL) else {
            throw InferenceError.securityViolation("Studio Broker URL must be loopback: \(baseURL.absoluteString)")
        }
        guard request.backend == .studioBroker else {
            throw InferenceError.securityViolation("Backend mismatch: expected studio-broker, got \(request.backend.rawValue)")
        }

        let urlRequest = try Self.buildChatURLRequest(request, baseURL: baseURL, apiKey: apiKey)

        let task = Task<(text: String, metrics: InferenceTurnMetrics, abortedEarly: Bool), Error> {
            let startDate = Date()
            var firstTokenDate: Date?

            let byteStream: URLSession.AsyncBytes
            let response: URLResponse
            do {
                (byteStream, response) = try await session.bytes(for: urlRequest)
            } catch let urlError as URLError where urlError.code == .cancelled {
                throw InferenceError.cancelled
            } catch is CancellationError {
                throw InferenceError.cancelled
            } catch {
                throw InferenceError.providerNotReady(.studioBroker, error.localizedDescription)
            }

            guard let http = response as? HTTPURLResponse else {
                throw InferenceError.transportFailure("Studio Broker returned non-HTTP response")
            }

            guard (200..<300).contains(http.statusCode) else {
                var errorLines: [String] = []
                for try await line in byteStream.lines {
                    errorLines.append(line)
                    if errorLines.joined(separator: "\n").utf8.count > 16_384 { break }
                }
                let detail = errorLines.joined(separator: "\n")
                throw Self.classifyHTTPError(statusCode: http.statusCode, detail: detail, modelId: request.modelId)
            }

            var accumulator = SSEStreamAccumulator()
            var totalBytesRead = 0
            var reportedTPS: Double?
            var abortedEarly = false

            do {
                for try await rawLine in byteStream.lines {
                    if Task.isCancelled {
                        throw InferenceError.cancelled
                    }
                    totalBytesRead += rawLine.utf8.count + 1
                    if totalBytesRead > Self.maxResponseBytes {
                        throw InferenceError.transportFailure("Studio Broker response exceeded 32 MiB limit")
                    }

                    let event = accumulator.consume(line: rawLine)
                    if let tps = event.tokensPerSecond {
                        reportedTPS = tps
                    }
                    if let delta = event.delta, !delta.isEmpty {
                        if firstTokenDate == nil {
                            firstTokenDate = Date()
                        }
                        onToken(delta)
                        if let shouldAbort, shouldAbort(accumulator.finalText) {
                            abortedEarly = true
                            byteStream.task.cancel()
                            break
                        }
                    }
                    if event.isDone {
                        break
                    }
                }
            } catch let urlError as URLError where urlError.code == .cancelled {
                if !abortedEarly {
                    throw InferenceError.cancelled
                }
            } catch is CancellationError {
                if !abortedEarly {
                    throw InferenceError.cancelled
                }
            }

            if Task.isCancelled {
                throw InferenceError.cancelled
            }

            if !abortedEarly,
               let synthesized = accumulator.finalizeSynthesizedToolCallsIfNeeded(),
               !synthesized.isEmpty {
                if firstTokenDate == nil {
                    firstTokenDate = Date()
                }
                onToken(synthesized)
            }

            let trimmed = accumulator.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
            let totalMs = Date().timeIntervalSince(startDate) * 1000
            let ttftMs = firstTokenDate.map { $0.timeIntervalSince(startDate) * 1000 }
            let computedTPS: Double? = reportedTPS ?? {
                guard let firstTokenDate else { return nil }
                let decodeSeconds = Date().timeIntervalSince(firstTokenDate)
                guard decodeSeconds > 0.05, !trimmed.isEmpty else { return nil }
                return Double(trimmed.count) / 4.0 / decodeSeconds
            }()

            let metrics = InferenceTurnMetrics(
                backend: .studioBroker,
                modelId: request.modelId,
                ttftMs: ttftMs,
                totalMs: totalMs,
                tokensPerSecond: computedTPS,
                outputCharacters: trimmed.count
            )
            return (trimmed, metrics, abortedEarly)
        }

        let requestToken = UUID()
        setActiveAbort(token: requestToken) {
            task.cancel()
        }
        defer { clearActiveAbort(token: requestToken) }

        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    public func abortActiveRequest() async {
        takeActiveAbortHandler()?()
    }

    private func takeActiveAbortHandler() -> (@Sendable () -> Void)? {
        lock.lock()
        defer { lock.unlock() }
        let abort = activeAbortHandler
        activeAbortHandler = nil
        activeRequestToken = nil
        return abort
    }

    private func setActiveAbort(token: UUID, handler: @escaping @Sendable () -> Void) {
        lock.lock()
        let previous = activeAbortHandler
        activeRequestToken = token
        activeAbortHandler = handler
        lock.unlock()
        previous?()
    }

    private func clearActiveAbort(token: UUID) {
        lock.lock()
        if activeRequestToken == token {
            activeRequestToken = nil
            activeAbortHandler = nil
        }
        lock.unlock()
    }

    // MARK: - Pure Parsing & Encoding Helpers

    /// Maps a non-2xx HTTP response from the local Studio Broker into a structured `InferenceError`,
    /// matching `PiHarnessClient`'s `visionUnsupported` classification when a text-only model rejects images.
    public static func classifyHTTPError(statusCode: Int, detail: String, modelId: String) -> InferenceError {
        let lower = detail.lowercased()
        if statusCode == 404 || lower.contains("not found") {
            return .modelNotFound(.studioBroker, modelId)
        }
        if statusCode == 400 {
            let mentionsVision = lower.contains("vision") || lower.contains("image") || lower.contains("multimodal")
            let mentionsUnsupported = lower.contains("not support")
                || lower.contains("unsupported")
                || lower.contains("does not accept")
                || lower.contains("invalid")
            if mentionsVision && mentionsUnsupported {
                let trimmed = detail.trimmingCharacters(in: .whitespacesAndNewlines)
                return .visionUnsupported(trimmed.isEmpty ? "\(modelId) does not support vision" : trimmed)
            }
        }
        return .transportFailure("HTTP \(statusCode): \(detail)")
    }

    /// Parses `/v1/models` JSON, keeping `llm` and `vlm` models and filtering out
    /// `audio_tts`, `audio_stt`, and `embedding`.
    public static func parseModelsResponse(_ data: Data) throws -> [InferenceModelDescriptor] {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let entries = root["data"] as? [[String: Any]] else {
            throw InferenceError.transportFailure("Malformed /v1/models JSON: missing data array")
        }

        var descriptors: [InferenceModelDescriptor] = []
        for entry in entries {
            guard let id = entry["id"] as? String, !id.isEmpty else { continue }
            let rawType = (entry["model_type"] as? String)?.lowercased()
            if let rawType, excludedModelTypes.contains(rawType) {
                continue
            }

            let name = (entry["name"] as? String) ?? id
            let provider = (entry["owned_by"] as? String) ?? (entry["provider"] as? String) ?? "omlx"
            let contextWindow = (entry["context_length"] as? Int) ?? (entry["context_window"] as? Int)
            let capabilities = (entry["capabilities"] as? [String])?.map { $0.lowercased() } ?? []

            let supportsVision: Bool = {
                if rawType == "vlm" { return true }
                if capabilities.contains("vision") { return true }
                if rawType == "llm" { return false }
                return LocalModels.looksLikeVisionModelId(id)
            }()

            let supportsReasoning = capabilities.contains("thinking")
                || capabilities.contains("reasoning")
                || id.lowercased().contains("thinking")
                || id.lowercased().contains("reasoner")

            descriptors.append(
                InferenceModelDescriptor(
                    id: id,
                    name: name,
                    backend: .studioBroker,
                    provider: provider,
                    supportsVision: supportsVision,
                    supportsReasoning: supportsReasoning,
                    contextWindow: contextWindow,
                    modelType: rawType ?? (supportsVision ? "vlm" : "llm")
                )
            )
        }
        return descriptors.sorted { $0.id.localizedCaseInsensitiveCompare($1.id) == .orderedAscending }
    }

    /// Stateful SSE line accumulator that collects both `delta.content` and streamed
    /// `delta.tool_calls` (function name + chunked arguments), synthesizing clean JSON
    /// tool calls when `delta.content` is empty so Holo/Qwen3.5 native tool calls feed
    /// cleanly into `ActionAdapter`.
    public struct SSEStreamAccumulator: Sendable {
        public struct Event: Sendable {
            public let delta: String?
            public let tokensPerSecond: Double?
            public let isDone: Bool
        }

        private struct PartialToolCall: Sendable {
            var name: String = ""
            var arguments: String = ""
        }

        private var content = ""
        private var toolCalls: [Int: PartialToolCall] = [:]
        private var synthesizedToolCalls: String?

        public init() {}

        public var finalText: String {
            if !content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return content
            }
            return synthesizedToolCalls ?? content
        }

        public mutating func consume(line: String) -> Event {
            let parsed = OpenAICompatClient.parseSSEEvent(line: line)
            if let delta = parsed.delta, !delta.isEmpty {
                content += delta
            }
            for call in parsed.toolCalls {
                var entry = toolCalls[call.index] ?? PartialToolCall()
                if let name = call.name, !name.isEmpty {
                    entry.name += name
                }
                if let args = call.arguments, !args.isEmpty {
                    entry.arguments += args
                }
                toolCalls[call.index] = entry
            }
            return Event(delta: parsed.delta, tokensPerSecond: parsed.tokensPerSecond, isDone: parsed.isDone)
        }

        /// When no `delta.content` arrived during the stream, synthesizes JSON tool call text
        /// from accumulated `delta.tool_calls` chunks and returns it once.
        public mutating func finalizeSynthesizedToolCallsIfNeeded() -> String? {
            guard content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  !toolCalls.isEmpty else {
                return nil
            }
            if let synthesizedToolCalls {
                return synthesizedToolCalls
            }

            var rendered: [String] = []
            for index in toolCalls.keys.sorted() {
                guard let call = toolCalls[index] else { continue }
                let trimmedName = call.name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedName.isEmpty else { continue }
                let trimmedArgs = call.arguments.trimmingCharacters(in: .whitespacesAndNewlines)

                var payload: [String: Any] = ["name": trimmedName]
                if !trimmedArgs.isEmpty,
                   let argsData = trimmedArgs.data(using: .utf8),
                   let argsObj = try? JSONSerialization.jsonObject(with: argsData) {
                    payload["arguments"] = argsObj
                } else if !trimmedArgs.isEmpty {
                    payload["arguments"] = trimmedArgs
                } else {
                    payload["arguments"] = [String: Any]()
                }

                if let data = try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys]),
                   let jsonText = String(data: data, encoding: .utf8) {
                    rendered.append(jsonText)
                }
            }

            guard !rendered.isEmpty else { return nil }
            let joined = rendered.joined(separator: "\n")
            synthesizedToolCalls = joined
            return joined
        }
    }

    private struct ToolCallDelta: Sendable {
        let index: Int
        let name: String?
        let arguments: String?
    }

    /// Parses a single SSE line (e.g. `data: {"choices":[{"delta":{"content":"hi"}}]}`),
    /// returning the content delta or `nil` for comments, empty lines, and `[DONE]`.
    public static func parseSSEDelta(line: String) -> String? {
        parseSSEEvent(line: line).delta
    }

    /// Runs a sequence of SSE lines through `SSEStreamAccumulator` and returns the final assembled text.
    public static func assembleSSEStream(lines: [String]) -> String {
        var accumulator = SSEStreamAccumulator()
        for line in lines {
            let event = accumulator.consume(line: line)
            if event.isDone { break }
        }
        _ = accumulator.finalizeSynthesizedToolCallsIfNeeded()
        return accumulator.finalText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseSSEEvent(
        line: String
    ) -> (delta: String?, toolCalls: [ToolCallDelta], tokensPerSecond: Double?, isDone: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else {
            return (nil, [], nil, false)
        }
        guard trimmed.hasPrefix("data:") else {
            return (nil, [], nil, false)
        }
        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            return (nil, [], nil, true)
        }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, [], nil, false)
        }

        var tps: Double?
        if let timings = json["timings"] as? [String: Any],
           let predictedPerSecond = timings["predicted_per_second"] as? Double {
            tps = predictedPerSecond
        }

        var extractedContent: String?
        var extractedToolCalls: [ToolCallDelta] = []

        if let choices = json["choices"] as? [[String: Any]], let first = choices.first {
            if let deltaObj = first["delta"] as? [String: Any] {
                if let content = deltaObj["content"] as? String, !content.isEmpty {
                    extractedContent = content
                }
                if let rawCalls = deltaObj["tool_calls"] as? [[String: Any]] {
                    extractedToolCalls.append(contentsOf: extractToolCallDeltas(rawCalls))
                }
            }
            if let messageObj = first["message"] as? [String: Any] {
                if extractedContent == nil,
                   let content = messageObj["content"] as? String,
                   !content.isEmpty {
                    extractedContent = content
                }
                if extractedToolCalls.isEmpty,
                   let rawCalls = messageObj["tool_calls"] as? [[String: Any]] {
                    extractedToolCalls.append(contentsOf: extractToolCallDeltas(rawCalls))
                }
            }
        }
        return (extractedContent, extractedToolCalls, tps, false)
    }

    private static func extractToolCallDeltas(_ rawCalls: [[String: Any]]) -> [ToolCallDelta] {
        var result: [ToolCallDelta] = []
        for (fallbackIndex, call) in rawCalls.enumerated() {
            let index = (call["index"] as? Int) ?? fallbackIndex
            let functionObj = call["function"] as? [String: Any]
            let name = (functionObj?["name"] as? String) ?? (call["name"] as? String)
            let arguments: String?
            if let argStr = (functionObj?["arguments"] as? String) ?? (call["arguments"] as? String) {
                arguments = argStr
            } else if let argObj = (functionObj?["arguments"] as? [String: Any]) ?? (call["arguments"] as? [String: Any]),
                      let data = try? JSONSerialization.data(withJSONObject: argObj, options: [.sortedKeys]),
                      let text = String(data: data, encoding: .utf8) {
                arguments = text
            } else {
                arguments = nil
            }
            if (name?.isEmpty == false) || (arguments?.isEmpty == false) {
                result.append(ToolCallDelta(index: index, name: name, arguments: arguments))
            }
        }
        return result
    }

    /// Builds the `POST /v1/chat/completions` `URLRequest`, attaching `X-Clicky-Turn`
    /// when `request.turn` is non-empty.
    public static func buildChatURLRequest(
        _ request: InferenceChatRequest,
        baseURL: URL = OpenAICompatClient.defaultBaseURL,
        apiKey: String = "local"
    ) throws -> URLRequest {
        let bodyData = try buildChatRequestBody(request)
        var urlRequest = URLRequest(url: chatCompletionsURL(from: baseURL))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let turn = request.turn, !turn.isEmpty {
            urlRequest.setValue(turn, forHTTPHeaderField: InferenceTurnHeader.headerName)
        }
        urlRequest.httpBody = bodyData
        return urlRequest
    }

    /// Encodes an `InferenceChatRequest` into an OpenAI `/v1/chat/completions` JSON body.
    public static func buildChatRequestBody(_ request: InferenceChatRequest) throws -> Data {
        let encodedMessages: [[String: Any]] = request.messages.map { message in
            if message.images.isEmpty {
                return [
                    "role": message.role,
                    "content": message.content,
                ]
            }
            var parts: [[String: Any]] = []
            if !message.content.isEmpty {
                parts.append(["type": "text", "text": message.content])
            }
            for imageData in message.images {
                let mime = InferenceChatMessage.imageMimeType(for: imageData)
                let base64 = imageData.base64EncodedString()
                parts.append([
                    "type": "image_url",
                    "image_url": ["url": "data:\(mime);base64,\(base64)"],
                ])
            }
            return [
                "role": message.role,
                "content": parts,
            ]
        }

        var body: [String: Any] = [
            "model": request.modelId,
            "messages": encodedMessages,
            "stream": true,
        ]
        if let temperature = request.temperature {
            body["temperature"] = temperature
        }
        if let maxTokens = request.maxTokens, maxTokens > 0 {
            body["max_tokens"] = maxTokens
        }
        // Honor thinkingLevel on OpenAI-compatible local servers (oMLX / llama.cpp / vLLM)
        // so thinking models (e.g. Qwen3/4) don't burn the entire max_tokens budget inside
        // reasoning_content when structured or fast turns request thinkingLevel == .off.
        body["chat_template_kwargs"] = [
            "enable_thinking": request.thinkingLevel != .off,
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [])
    }

    /// Builds a non-streaming 1-token `POST /v1/chat/completions` `URLRequest` requesting
    /// `top_logprobs` with `enable_thinking: false`, `temperature: 0.0`, and optional `X-Clicky-Turn`.
    public static func buildLogprobsChoiceURLRequest(
        modelId: String,
        systemPrompt: String,
        userPrompt: String,
        baseURL: URL = OpenAICompatClient.defaultBaseURL,
        apiKey: String = "local",
        topLogprobs: Int = 20,
        turn: String? = InferenceTurnHeader.drive
    ) throws -> URLRequest {
        var encodedMessages: [[String: Any]] = []
        if !systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            encodedMessages.append([
                "role": "system",
                "content": systemPrompt,
            ])
        }
        encodedMessages.append([
            "role": "user",
            "content": userPrompt,
        ])

        let clampedTopLogprobs = min(max(topLogprobs, 1), 20)
        let body: [String: Any] = [
            "model": modelId,
            "messages": encodedMessages,
            "stream": false,
            "max_tokens": 1,
            "temperature": 0.0,
            "logprobs": true,
            "top_logprobs": clampedTopLogprobs,
            "chat_template_kwargs": [
                "enable_thinking": false,
            ],
        ]
        let bodyData = try JSONSerialization.data(withJSONObject: body, options: [])

        var urlRequest = URLRequest(url: chatCompletionsURL(from: baseURL))
        urlRequest.httpMethod = "POST"
        urlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        urlRequest.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
        if let turn, !turn.isEmpty {
            urlRequest.setValue(turn, forHTTPHeaderField: InferenceTurnHeader.headerName)
        }
        urlRequest.httpBody = bodyData
        return urlRequest
    }

    /// Parses OpenAI `choices[0].logprobs.content[0].top_logprobs` (array of `{"token": String, "logprob": Double}`),
    /// and also gracefully handles legacy dictionary form `choices[0].logprobs.top_logprobs[0]`.
    /// Returns `nil` if empty or malformed.
    public static func parseTopLogprobs(_ data: Data) -> [String: Double]? {
        guard !data.isEmpty,
              let root = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let choices = root["choices"] as? [[String: Any]],
              let firstChoice = choices.first,
              let logprobsObj = firstChoice["logprobs"] as? [String: Any] else {
            return nil
        }

        var result: [String: Double] = [:]

        // Modern OpenAI Chat Completions format:
        // choices[0].logprobs.content[0].top_logprobs = [{"token": "A", "logprob": -0.1}, ...]
        if let contentArray = logprobsObj["content"] as? [[String: Any]],
           let firstContent = contentArray.first,
           let topArray = firstContent["top_logprobs"] as? [[String: Any]] {
            for entry in topArray {
                guard let token = entry["token"] as? String,
                      let logprob = finiteLogprob(entry["logprob"]) else {
                    continue
                }
                if let existing = result[token] {
                    result[token] = max(existing, logprob)
                } else {
                    result[token] = logprob
                }
            }
            return result.isEmpty ? nil : result
        }

        // Legacy OpenAI Completions format:
        // choices[0].logprobs.top_logprobs[0] = {"A": -0.1, ...}
        if let legacyArray = logprobsObj["top_logprobs"] as? [[String: Any]],
           let firstDict = legacyArray.first {
            for (token, rawValue) in firstDict {
                guard let logprob = finiteLogprob(rawValue) else { continue }
                result[token] = logprob
            }
            return result.isEmpty ? nil : result
        }

        return nil
    }

    private static func finiteLogprob(_ rawValue: Any?) -> Double? {
        guard let rawValue, !(rawValue is Bool), let number = rawValue as? NSNumber else {
            return nil
        }
        let value = number.doubleValue
        return value.isFinite ? value : nil
    }
}
