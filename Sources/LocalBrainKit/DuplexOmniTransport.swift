//
//  DuplexOmniTransport.swift
//  LocalBrainKit
//
//  Future-proof streaming duplex Omni-LLM plugin boundary (`DuplexOmniTransport`)
//  and deterministic `RiskGate` tool-call safety bridge (`DuplexToolCallSafetyBridge`).
//
//  Today LocalClicky runs a pipelined local duplex stack (ANE Apple Speech / Whisper +
//  SpeculativeIntentRouter + System-1 + VLM/AX Drive + AEC barge-in). When an open-weight
//  streaming duplex Omni model lands on MLX / oMLX (loopback `ws://127.0.0.1:<port>/v1/realtime`),
//  it plugs directly behind this protocol and inherits the exact same `ActionAdapter` +
//  `RiskGate` (`SendGuard`, blocked apps) + `LocalClickyActions` / `MizanScreenHelper` safety boundary.
//

import Foundation

/// Capabilities advertised by a streaming duplex transport backend.
public struct DuplexOmniCapabilities: Equatable, Sendable, Codable {
    public let supportsAudioInput: Bool
    public let supportsAudioOutput: Bool
    public let supportsVideoFrames: Bool
    public let supportsAXDeltas: Bool
    public let supportsBargeIn: Bool
    public let supportsNativeToolCalls: Bool
    public let requiresLoopbackOnly: Bool

    public init(
        supportsAudioInput: Bool,
        supportsAudioOutput: Bool,
        supportsVideoFrames: Bool,
        supportsAXDeltas: Bool = true,
        supportsBargeIn: Bool = true,
        supportsNativeToolCalls: Bool = true,
        requiresLoopbackOnly: Bool = true
    ) {
        self.supportsAudioInput = supportsAudioInput
        self.supportsAudioOutput = supportsAudioOutput
        self.supportsVideoFrames = supportsVideoFrames
        self.supportsAXDeltas = supportsAXDeltas
        self.supportsBargeIn = supportsBargeIn
        self.supportsNativeToolCalls = supportsNativeToolCalls
        self.requiresLoopbackOnly = requiresLoopbackOnly
    }

    /// Current local pipelined duplex stack (ANE STT + System-1 + VLM/AX + AEC barge-in).
    public static let pipelinedLocal = DuplexOmniCapabilities(
        supportsAudioInput: true,
        supportsAudioOutput: true,
        supportsVideoFrames: true,
        supportsAXDeltas: true,
        supportsBargeIn: true,
        supportsNativeToolCalls: true,
        requiresLoopbackOnly: true
    )

    /// Native end-to-end streaming duplex Omni model over loopback WebSocket (e.g. MLX / oMLX Realtime).
    public static let nativeLoopbackOmni = DuplexOmniCapabilities(
        supportsAudioInput: true,
        supportsAudioOutput: true,
        supportsVideoFrames: true,
        supportsAXDeltas: true,
        supportsBargeIn: true,
        supportsNativeToolCalls: true,
        requiresLoopbackOnly: true
    )
}

/// Lifecycle state of a duplex Omni session.
public enum DuplexSessionState: String, Equatable, Sendable, Codable {
    case disconnected
    case connecting
    case listening
    case thinking
    case speaking
    case acting
}

/// Health / readiness result returned by `DuplexOmniTransport.probe()`.
public struct DuplexTransportStatus: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let isAvailable: Bool
    public let isEndToEndOmni: Bool
    public let reason: String?

    public init(
        id: String,
        displayName: String,
        isAvailable: Bool,
        isEndToEndOmni: Bool,
        reason: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.isAvailable = isAvailable
        self.isEndToEndOmni = isEndToEndOmni
        self.reason = reason
    }
}

/// Session configuration for connecting a `DuplexOmniTransport`.
public struct DuplexOmniSessionConfig: Equatable, Sendable {
    public let modelID: String
    public let systemInstructions: String
    public let voiceName: String?
    public let audioSampleRateHz: Int
    public let includeAXDeltas: Bool

    public init(
        modelID: String,
        systemInstructions: String,
        voiceName: String? = nil,
        audioSampleRateHz: Int = 16_000,
        includeAXDeltas: Bool = true
    ) {
        self.modelID = modelID
        self.systemInstructions = systemInstructions
        self.voiceName = voiceName
        self.audioSampleRateHz = max(8_000, audioSampleRateHz)
        self.includeAXDeltas = includeAXDeltas
    }
}

/// Outbound events streamed from the Mac client into a duplex Omni model.
public enum DuplexOmniInputEvent: Equatable, Sendable {
    case audioPCM16Chunk(Data, sampleRateHz: Int)
    case screenFrameJPEG(Data, width: Int, height: Int, frameHash: UInt32)
    case axElementsDelta(String)
    case textTurn(String)
    case toolResult(callID: String, output: String, isError: Bool)
    case bargeInInterrupt
}

/// Inbound events streamed from a duplex Omni model back to the Mac client.
public enum DuplexOmniOutputEvent: Equatable, Sendable {
    case stateChanged(DuplexSessionState)
    case transcriptDelta(String)
    case transcriptFinal(String)
    case assistantTextDelta(String)
    case assistantTextDone(String)
    case assistantAudioPCM16Chunk(Data, sampleRateHz: Int)
    case toolCall(id: String, name: String, argumentsJSON: String)
    case interrupted
    case metrics(ttfaMs: Double?, audioLagMs: Double?)
}

/// Errors thrown by `DuplexOmniTransport` implementations.
public enum DuplexOmniTransportError: Error, Equatable, Sendable {
    case nonLoopbackEndpointRejected(String)
    case forbiddenControlPlanePort(Int)
    case notConnected
    case invalidPayload(String)
    case transportUnavailable(String)
}

/// Plugin protocol for streaming duplex Omni-LLM backends (local MLX/oMLX Realtime, etc.).
public protocol DuplexOmniTransport: Sendable {
    var id: String { get }
    var displayName: String { get }
    var capabilities: DuplexOmniCapabilities { get }

    func probe() async -> DuplexTransportStatus
    func connect(config: DuplexOmniSessionConfig) async throws -> AsyncThrowingStream<DuplexOmniOutputEvent, Error>
    func send(_ event: DuplexOmniInputEvent) async throws
    func disconnect() async
}

/// Strictly loopback-only Realtime WebSocket transport (`ws://127.0.0.1:<port>/v1/realtime`
/// or `wss://localhost:<port>/v1/realtime`) compatible with OpenAI Realtime / oMLX Realtime JSON wire frames.
public final class LoopbackRealtimeOmniTransport: DuplexOmniTransport, @unchecked Sendable {
    public let id: String
    public let displayName: String
    public let capabilities: DuplexOmniCapabilities = .nativeLoopbackOmni
    public let endpointURL: URL

    private let lock = NSLock()
    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?

    public init(
        id: String = "loopback-realtime-omni",
        displayName: String = "Local Realtime Omni (Loopback WS)",
        endpointURL: URL
    ) throws {
        guard Self.validateLoopbackRealtimeURL(endpointURL) == nil else {
            throw Self.validateLoopbackRealtimeURL(endpointURL)!
        }
        self.id = id
        self.displayName = displayName
        self.endpointURL = endpointURL
    }

    /// Enforces `ws`/`wss` scheme, strict loopback host (`127.0.0.1`, `localhost`, `::1`),
    /// and blocks T3 control-plane ports (`3773`, `3774`).
    public static func validateLoopbackRealtimeURL(_ url: URL) -> DuplexOmniTransportError? {
        guard let scheme = url.scheme?.lowercased(),
              (scheme == "ws" || scheme == "wss"),
              let host = url.host?.lowercased() else {
            return .nonLoopbackEndpointRejected(url.absoluteString)
        }
        let allowedHosts: Set<String> = ["127.0.0.1", "localhost", "::1", "[::1]"]
        guard allowedHosts.contains(host) else {
            return .nonLoopbackEndpointRejected(url.absoluteString)
        }
        if let port = url.port, (port == 3773 || port == 3774) || PiSecurityPolicy.isBlockedURL(url) {
            return .forbiddenControlPlanePort(url.port ?? 0)
        }
        return nil
    }

    public func probe() async -> DuplexTransportStatus {
        guard Self.validateLoopbackRealtimeURL(endpointURL) == nil else {
            return DuplexTransportStatus(
                id: id,
                displayName: displayName,
                isAvailable: false,
                isEndToEndOmni: true,
                reason: "Endpoint must be a loopback ws:// or wss:// URL."
            )
        }
        return DuplexTransportStatus(
            id: id,
            displayName: displayName,
            isAvailable: true,
            isEndToEndOmni: true,
            reason: "Ready for loopback Realtime Omni at \(endpointURL.absoluteString)"
        )
    }

    public func connect(config: DuplexOmniSessionConfig) async throws -> AsyncThrowingStream<DuplexOmniOutputEvent, Error> {
        if let err = Self.validateLoopbackRealtimeURL(endpointURL) {
            throw err
        }
        let session = URLSession(configuration: .ephemeral)
        let task = session.webSocketTask(with: endpointURL)

        lock.withLock {
            webSocketTask?.cancel(with: .goingAway, reason: nil)
            receiveTask?.cancel()
            webSocketTask = task
        }

        task.resume()

        // Send initial session.update frame with system instructions & audio rate.
        let initPayload = Self.encodeSessionUpdate(config)
        try await task.send(.string(initPayload))

        return AsyncThrowingStream { continuation in
            continuation.yield(.stateChanged(.connecting))
            let reader = Task { [weak self] in
                continuation.yield(.stateChanged(.listening))
                while !Task.isCancelled {
                    do {
                        let message = try await task.receive()
                        switch message {
                        case .string(let text):
                            if let parsed = Self.decodeInboundFrame(text) {
                                continuation.yield(parsed)
                            }
                        case .data(let data):
                            if let text = String(data: data, encoding: .utf8),
                               let parsed = Self.decodeInboundFrame(text) {
                                continuation.yield(parsed)
                            }
                        @unknown default:
                            break
                        }
                    } catch {
                        continuation.yield(.stateChanged(.disconnected))
                        continuation.finish(throwing: error)
                        return
                    }
                }
                self?.clearSocket()
                continuation.yield(.stateChanged(.disconnected))
                continuation.finish()
            }
            self.lock.withLock {
                self.receiveTask = reader
            }

            continuation.onTermination = { [weak self] _ in
                reader.cancel()
                self?.clearSocket()
            }
        }
    }

    public func send(_ event: DuplexOmniInputEvent) async throws {
        let task: URLSessionWebSocketTask? = lock.withLock { webSocketTask }
        guard let task else {
            throw DuplexOmniTransportError.notConnected
        }
        let frame = Self.encodeOutboundEvent(event)
        try await task.send(.string(frame))
    }

    public func disconnect() async {
        clearSocket()
    }

    private func clearSocket() {
        lock.lock()
        let task = webSocketTask
        let reader = receiveTask
        webSocketTask = nil
        receiveTask = nil
        lock.unlock()
        reader?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
    }

    // MARK: - Deterministic Realtime JSON Wire Codec (unit-testable offline)

    public static func encodeSessionUpdate(_ config: DuplexOmniSessionConfig) -> String {
        let obj: [String: Any] = [
            "type": "session.update",
            "session": [
                "model": config.modelID,
                "instructions": config.systemInstructions,
                "input_audio_sample_rate": config.audioSampleRateHz,
                "include_ax_deltas": config.includeAXDeltas,
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"type\":\"session.update\"}"
        }
        return str
    }

    public static func encodeOutboundEvent(_ event: DuplexOmniInputEvent) -> String {
        let obj: [String: Any]
        switch event {
        case .audioPCM16Chunk(let pcm, let rate):
            obj = [
                "type": "input_audio_buffer.append",
                "audio": pcm.base64EncodedString(),
                "sample_rate_hz": rate,
            ]
        case .screenFrameJPEG(let jpeg, let w, let h, let hash):
            obj = [
                "type": "input_screen.frame",
                "image_jpeg_base64": jpeg.base64EncodedString(),
                "width": w,
                "height": h,
                "frame_hash": FrameDiffHash.hex(hash),
            ]
        case .axElementsDelta(let ax):
            obj = [
                "type": "input_ax.delta",
                "summary": ax,
            ]
        case .textTurn(let text):
            obj = [
                "type": "conversation.item.create",
                "text": text,
            ]
        case .toolResult(let callID, let output, let isError):
            obj = [
                "type": "conversation.item.tool_result",
                "call_id": callID,
                "output": output,
                "is_error": isError,
            ]
        case .bargeInInterrupt:
            obj = ["type": "response.cancel"]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]),
              let str = String(data: data, encoding: .utf8) else {
            return "{\"type\":\"noop\"}"
        }
        return str
    }

    public static func decodeInboundFrame(_ jsonString: String) -> DuplexOmniOutputEvent? {
        guard let data = jsonString.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = dict["type"] as? String else {
            return nil
        }
        switch type {
        case "input_audio_transcription.delta":
            return (dict["delta"] as? String).map { .transcriptDelta($0) }
        case "input_audio_transcription.completed":
            return (dict["transcript"] as? String).map { .transcriptFinal($0) }
        case "response.text.delta", "response.audio_transcript.delta":
            return (dict["delta"] as? String).map { .assistantTextDelta($0) }
        case "response.text.done", "response.audio_transcript.done":
            return (dict["text"] as? String ?? dict["transcript"] as? String).map { .assistantTextDone($0) }
        case "response.audio.delta":
            if let b64 = dict["delta"] as? String, let pcm = Data(base64Encoded: b64) {
                let rate = dict["sample_rate_hz"] as? Int ?? 24_000
                return .assistantAudioPCM16Chunk(pcm, sampleRateHz: rate)
            }
            return nil
        case "response.function_call_arguments.done", "response.tool_call":
            guard let id = dict["call_id"] as? String,
                  let name = dict["name"] as? String,
                  let args = dict["arguments"] as? String else {
                return nil
            }
            return .toolCall(id: id, name: name, argumentsJSON: args)
        case "response.cancelled", "response.interrupted":
            return .interrupted
        default:
            return nil
        }
    }
}

/// Deterministic safety bridge guaranteeing that ANY tool call emitted by a future
/// streaming duplex Omni model passes through `ActionAdapter` + `RiskGate` (`SendGuard`,
/// blocked apps, newline/submit guards) before ever reaching `LocalClickyActions`.
public enum DuplexToolCallSafetyBridge: Sendable {
    public struct Evaluation: Equatable, Sendable {
        public let callID: String
        public let action: AgentAction?
        public let risk: RiskVerdict
        public let parseError: String?

        public init(callID: String, action: AgentAction?, risk: RiskVerdict, parseError: String? = nil) {
            self.callID = callID
            self.action = action
            self.risk = risk
            self.parseError = parseError
        }
    }

    public static func evaluate(
        callID: String,
        toolName: String,
        argumentsJSON: String,
        frontBundleID: String,
        frontAppName: String,
        pageHost: String? = nil
    ) -> Evaluation {
        // Normalize OpenAI/Realtime `{name, arguments}` into LocalClicky's canonical action JSON.
        guard let argsData = argumentsJSON.data(using: .utf8),
              var argsDict = try? JSONSerialization.jsonObject(with: argsData) as? [String: Any] else {
            return Evaluation(
                callID: callID,
                action: nil,
                risk: .refuse("Malformed Omni tool call arguments JSON."),
                parseError: "invalid JSON"
            )
        }
        if argsDict["action"] == nil {
            argsDict["action"] = toolName
        }
        guard let mergedData = try? JSONSerialization.data(withJSONObject: argsDict),
              let mergedString = String(data: mergedData, encoding: .utf8) else {
            return Evaluation(
                callID: callID,
                action: nil,
                risk: .refuse("Failed to serialize Omni tool call '\(toolName)'."),
                parseError: "serialization error"
            )
        }
        let parsed = ActionAdapter.parse(mergedString)
        guard case .success(let action) = parsed else {
            let reason: String
            if case .failure(let err) = parsed {
                reason = err.modelFeedback
            } else {
                reason = "Unsupported or invalid Omni tool action '\(toolName)'."
            }
            return Evaluation(
                callID: callID,
                action: nil,
                risk: .refuse(reason),
                parseError: reason
            )
        }

        let context = StepContext(
            frontAppName: frontAppName,
            frontBundleID: frontBundleID,
            pageHost: pageHost
        )
        let verdict = RiskGate.judge(action, context)
        return Evaluation(callID: callID, action: action, risk: verdict)
    }
}

/// Thread-safe registry for discovering and selecting available duplex transports.
public final class DuplexOmniTransportRegistry: @unchecked Sendable {
    public static let shared = DuplexOmniTransportRegistry()

    private let lock = NSLock()
    private var transports: [String: any DuplexOmniTransport] = [:]

    public init() {}

    public func register(_ transport: any DuplexOmniTransport) {
        lock.lock()
        transports[transport.id] = transport
        lock.unlock()
    }

    public func unregister(id: String) {
        lock.lock()
        transports.removeValue(forKey: id)
        lock.unlock()
    }

    public func transport(id: String) -> (any DuplexOmniTransport)? {
        lock.lock(); defer { lock.unlock() }
        return transports[id]
    }

    public var allTransports: [any DuplexOmniTransport] {
        lock.lock(); defer { lock.unlock() }
        return transports.values.sorted { $0.id < $1.id }
    }
}
