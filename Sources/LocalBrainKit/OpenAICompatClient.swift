//
//  OpenAICompatClient.swift
//  LocalBrainKit
//
//  Local OpenAI-compatible HTTP client for the Studio Broker on 127.0.0.1:8895/v1.
//  Strictly enforces loopback-only endpoints (no cloud calls).
//

import Foundation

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
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Loopback validation & URL helpers

    /// True only when `url` uses `http`/`https` on a loopback host and does not target
    /// blocked T3 Code control-plane ports.
    public static func isValidLoopbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = url.host?.lowercased(),
              host == "127.0.0.1" || host == "localhost" || host == "::1" else {
            return false
        }
        return !PiSecurityPolicy.isBlockedURL(url)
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
        guard Self.isValidLoopbackURL(baseURL) else {
            throw InferenceError.securityViolation("Studio Broker URL must be loopback: \(baseURL.absoluteString)")
        }
        guard request.backend == .studioBroker else {
            throw InferenceError.securityViolation("Backend mismatch: expected studio-broker, got \(request.backend.rawValue)")
        }

        let urlRequest = try Self.buildChatURLRequest(request, baseURL: baseURL, apiKey: apiKey)

        let task = Task<(String, InferenceTurnMetrics), Error> {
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

            var accumulated = ""
            var totalBytesRead = 0
            var reportedTPS: Double?

            for try await rawLine in byteStream.lines {
                if Task.isCancelled {
                    throw InferenceError.cancelled
                }
                totalBytesRead += rawLine.utf8.count + 1
                if totalBytesRead > Self.maxResponseBytes {
                    throw InferenceError.transportFailure("Studio Broker response exceeded 32 MiB limit")
                }

                let parsed = Self.parseSSEEvent(line: rawLine)
                if let tps = parsed.tokensPerSecond {
                    reportedTPS = tps
                }
                if let delta = parsed.delta, !delta.isEmpty {
                    if firstTokenDate == nil {
                        firstTokenDate = Date()
                    }
                    accumulated += delta
                    onToken(delta)
                }
                if parsed.isDone {
                    break
                }
            }

            if Task.isCancelled {
                throw InferenceError.cancelled
            }

            let trimmed = accumulated.trimmingCharacters(in: .whitespacesAndNewlines)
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
            return (trimmed, metrics)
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

    /// Parses a single SSE line (e.g. `data: {"choices":[{"delta":{"content":"hi"}}]}`),
    /// returning the content delta or `nil` for comments, empty lines, and `[DONE]`.
    public static func parseSSEDelta(line: String) -> String? {
        parseSSEEvent(line: line).delta
    }

    private static func parseSSEEvent(line: String) -> (delta: String?, tokensPerSecond: Double?, isDone: Bool) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(":") else {
            return (nil, nil, false)
        }
        guard trimmed.hasPrefix("data:") else {
            return (nil, nil, false)
        }
        let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
        if payload == "[DONE]" {
            return (nil, nil, true)
        }
        guard let data = payload.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return (nil, nil, false)
        }

        var tps: Double?
        if let timings = json["timings"] as? [String: Any],
           let predictedPerSecond = timings["predicted_per_second"] as? Double {
            tps = predictedPerSecond
        }

        if let choices = json["choices"] as? [[String: Any]], let first = choices.first {
            if let deltaObj = first["delta"] as? [String: Any],
               let content = deltaObj["content"] as? String,
               !content.isEmpty {
                return (content, tps, false)
            }
            if let messageObj = first["message"] as? [String: Any],
               let content = messageObj["content"] as? String,
               !content.isEmpty {
                return (content, tps, false)
            }
        }
        return (nil, tps, false)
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
                let mime = imageMimeType(for: imageData)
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

    private static func imageMimeType(for data: Data) -> String {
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
