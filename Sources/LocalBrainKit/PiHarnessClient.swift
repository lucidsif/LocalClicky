//
//  PiHarnessClient.swift
//  LocalBrainKit
//
//  Client and security policy for T3 Pi (`pi-t3`) and T3 Maple (`pi-maple`)
//  running in JSON-RPC mode (`--mode rpc --no-session`) over stdio.
//

import Foundation

/// Launch mode for `pi-t3` / `pi-maple` subprocesses.
public enum PiLaunchMode: String, Equatable, Sendable {
    case worker
    case discoveryOffline
    case version
}

/// Security boundaries enforced before any `pi-t3` or `pi-maple` spawn.
public enum PiSecurityPolicy {
    /// Exact environment variable names stripped from child processes.
    public static let strippedEnvironmentKeys: Set<String> = [
        "NODE_OPTIONS",
        "MAPLE_LOCAL_KEY",
        "STUDIO_BROKER_TOKEN",
    ]

    /// Environment variable prefixes stripped from child processes.
    public static let strippedEnvironmentPrefixes: [String] = [
        "NODE_OPTIONS",
        "PYTHON",
        "PI_SRT_",
        "T3_MCP_",
    ]

    /// Minimal environment keys allowed through to child processes.
    public static let allowedEnvironmentKeys: Set<String> = [
        "PATH",
        "HOME",
        "USER",
        "LOGNAME",
        "TMPDIR",
        "LANG",
        "LC_ALL",
        "SHELL",
    ]

    /// Localhost ports reserved for the T3 Code control plane; LocalClicky must never connect to them.
    public static let blockedHostPorts: [Int] = [3773, 3774]

    /// Produces a minimal, stripped environment dictionary for spawning Pi harnesses.
    public static func sanitizedEnvironment(from env: [String: String]) -> [String: String] {
        var result: [String: String] = [:]
        for (key, value) in env {
            guard allowedEnvironmentKeys.contains(key) else { continue }
            guard !strippedEnvironmentKeys.contains(key) else { continue }
            guard !strippedEnvironmentPrefixes.contains(where: { key.hasPrefix($0) }) else { continue }
            result[key] = value
        }
        return result
    }

    /// Produces a sanitized environment suitable for launching `pi-t3` / `pi-maple`
    /// from a macOS GUI app bundle whose LaunchServices `PATH` lacks Homebrew / `~/.local/bin`.
    public static func sanitizedProcessEnvironment(
        from env: [String: String],
        homeDirectory: String
    ) -> [String: String] {
        var result = sanitizedEnvironment(from: env)
        let trimmedHome = homeDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
        if result["HOME"]?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true,
           !trimmedHome.isEmpty {
            result["HOME"] = trimmedHome
        }

        let existingSegments = (result["PATH"] ?? "")
            .split(separator: ":", omittingEmptySubsequences: true)
            .map(String.init)
        var fallbackSegments: [String] = []
        if !trimmedHome.isEmpty {
            fallbackSegments.append(
                URL(fileURLWithPath: trimmedHome, isDirectory: true)
                    .appendingPathComponent(".local/bin", isDirectory: false).path
            )
        }
        fallbackSegments.append(contentsOf: [
            "/opt/homebrew/bin",
            "/opt/homebrew/sbin",
            "/usr/local/bin",
            "/usr/bin",
            "/bin",
            "/usr/sbin",
            "/sbin",
        ])

        var seen: Set<String> = []
        var orderedSegments: [String] = []
        for segment in existingSegments + fallbackSegments {
            guard !segment.isEmpty, seen.insert(segment).inserted else { continue }
            orderedSegments.append(segment)
        }
        result["PATH"] = orderedSegments.joined(separator: ":")
        return result
    }

    /// Canonical CLI arguments per launch mode. Note that `.worker` intentionally
    /// omits `--no-extensions` so harness guard extensions remain active.
    public static func launchArguments(mode: PiLaunchMode) -> [String] {
        switch mode {
        case .worker:
            return ["--mode", "rpc", "--no-session", "--no-tools", "--no-skills"]
        case .discoveryOffline:
            return ["--mode", "rpc", "--no-session", "--offline"]
        case .version:
            return ["--version"]
        }
    }

    /// Validates that a working directory is permitted by `pi-maple`'s Seatbelt policy:
    /// under `~/code/*` (except `~/code/agent-guards`), `~/maple-projects/*`, `~/wiki/*`,
    /// or `~/mirat/*`, and never `/tmp`.
    public static func isAllowedMapleWorkingDirectory(_ path: String, homeDirectory: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !homeDirectory.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }

        let resolvedPath = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedHome = URL(fileURLWithPath: homeDirectory).resolvingSymlinksInPath().standardizedFileURL.path

        if resolvedPath == "/tmp" || resolvedPath.hasPrefix("/tmp/")
            || resolvedPath == "/private/tmp" || resolvedPath.hasPrefix("/private/tmp/") {
            return false
        }

        let allowedRoots = ["code", "maple-projects", "wiki", "mirat"].map {
            URL(fileURLWithPath: resolvedHome).appendingPathComponent($0, isDirectory: true).standardizedFileURL.path
        }

        for root in allowedRoots {
            let prefix = root.hasSuffix("/") ? root : root + "/"
            guard resolvedPath.hasPrefix(prefix) else { continue }
            let remainder = String(resolvedPath.dropFirst(prefix.count))
            let firstComponent = remainder.split(separator: "/", omittingEmptySubsequences: true).first.map(String.init)
            guard let firstComponent, !firstComponent.isEmpty else { return false }
            if root.hasSuffix("/code") && firstComponent == "agent-guards" {
                return false
            }
            return true
        }
        return false
    }

    /// Resolves the expected harness binary path for `.piT3` or `.piMaple`.
    public static func executablePath(for backend: InferenceBackend, homeDirectory: String) -> String? {
        let homeURL = URL(fileURLWithPath: homeDirectory, isDirectory: true)
        switch backend {
        case .piT3:
            return homeURL.appendingPathComponent(".local/bin/pi-t3", isDirectory: false).path
        case .piMaple:
            return homeURL.appendingPathComponent(".local/bin/pi-maple", isDirectory: false).path
        case .studioBroker:
            return nil
        }
    }

    /// True if a URL targets a blocked T3 Code control-plane port.
    public static func isBlockedURL(_ url: URL) -> Bool {
        guard let port = url.port else { return false }
        return blockedHostPorts.contains(port)
    }

    /// True only when `url` uses `http`/`https` on a loopback host (`127.0.0.1`,
    /// `localhost`, or `::1` with or without IPv6 brackets) and does not target
    /// blocked T3 Code control-plane ports.
    public static func isLoopbackURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let rawHost = url.host?.lowercased() else {
            return false
        }
        let host = rawHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        guard host == "127.0.0.1" || host == "localhost" || host == "::1" else {
            return false
        }
        return !isBlockedURL(url)
    }
}

/// Strict LF-only JSONL framer. Splits exclusively on `0x0A` (`\n`) and strips a
/// single optional trailing `0x0D` (`\r`) so Unicode U+2028 / U+2029 inside JSON
/// strings are never treated as record boundaries.
public struct PiJSONLFramer: Sendable {
    private var buffer = Data()

    public init() {}

    public mutating func append(_ chunk: Data) -> [Data] {
        guard !chunk.isEmpty else { return [] }
        buffer.append(chunk)
        var lines: [Data] = []
        var searchStart = buffer.startIndex

        while let newlineIndex = buffer[searchStart...].firstIndex(of: 0x0A) {
            var line = Data(buffer[searchStart..<newlineIndex])
            if line.last == 0x0D {
                line.removeLast()
            }
            if !line.isEmpty {
                lines.append(line)
            }
            searchStart = buffer.index(after: newlineIndex)
        }

        if searchStart > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<searchStart)
        }
        return lines
    }

    public mutating func flush() -> Data? {
        guard !buffer.isEmpty else { return nil }
        var remaining = buffer
        buffer.removeAll(keepingCapacity: false)
        if remaining.last == 0x0D {
            remaining.removeLast()
        }
        return remaining.isEmpty ? nil : remaining
    }
}

/// Model metadata entry returned by Pi RPC `get_available_models`.
public struct PiRPCModelEntry: Codable, Equatable, Sendable {
    public let provider: String
    public let id: String
    public let name: String?
    public let reasoning: Bool?
    public let contextWindow: Int?
    public let input: [String]?
    public let capabilities: [String]?
    public let supportsVision: Bool?

    public init(
        provider: String,
        id: String,
        name: String? = nil,
        reasoning: Bool? = nil,
        contextWindow: Int? = nil,
        input: [String]? = nil,
        capabilities: [String]? = nil,
        supportsVision: Bool? = nil
    ) {
        self.provider = provider
        self.id = id
        self.name = name
        self.reasoning = reasoning
        self.contextWindow = contextWindow
        self.input = input
        self.capabilities = capabilities
        self.supportsVision = supportsVision
    }

    public var resolvedSupportsVision: Bool {
        if let supportsVision { return supportsVision }
        if let input, !input.isEmpty {
            let lowered = input.map { $0.lowercased() }
            return lowered.contains(where: { $0 == "image" || $0 == "images" || $0 == "image_url" || $0 == "vision" })
        }
        if let capabilities, !capabilities.isEmpty {
            let lowered = capabilities.map { $0.lowercased() }
            return lowered.contains(where: { $0 == "vision" || $0 == "image" || $0 == "multimodal" })
        }
        return LocalModels.looksLikeVisionModelId(id)
    }

    /// True for non-chat utility models (STT, TTS, embeddings, rerankers) that
    /// should not appear in text/vision/grounding pickers, matching Studio Broker's filter.
    public var isNonChatUtilityModel: Bool {
        let lower = id.lowercased()
        let markers = ["whisper", "voxtral", "nomic-embed", "embed", "embedding", "-tts", "_tts", "tts-", "-stt", "_stt", "rerank"]
        return markers.contains(where: lower.contains)
    }

    public func toDescriptor(backend: InferenceBackend) -> InferenceModelDescriptor {
        InferenceModelDescriptor(
            id: id,
            name: name ?? id,
            backend: backend,
            provider: provider,
            supportsVision: resolvedSupportsVision,
            supportsReasoning: reasoning ?? false,
            contextWindow: contextWindow,
            modelType: resolvedSupportsVision ? "vlm" : "llm"
        )
    }
}

/// Outbound JSON-RPC commands sent over stdin to `pi-t3` / `pi-maple`.
public enum PiRPCOutboundCommand: Equatable, Sendable {
    public struct ImageAttachment: Equatable, Sendable {
        public let dataBase64: String
        public let mimeType: String

        public init(dataBase64: String, mimeType: String) {
            self.dataBase64 = dataBase64
            self.mimeType = mimeType
        }
    }

    case getAvailableModels(id: String)
    case setModel(id: String, provider: String?, modelId: String)
    case setThinkingLevel(id: String, level: ThinkingLevel)
    case prompt(id: String, message: String, images: [ImageAttachment] = [])
    case newSession(id: String)
    case abort(id: String)
    case extensionUIResponse(id: String, cancelled: Bool)

    /// Encodes this command as a single JSON object terminated with `0x0A` (`\n`).
    public func encodeLine() throws -> Data {
        var object: [String: Any]
        switch self {
        case .getAvailableModels(let id):
            object = ["id": id, "type": "get_available_models"]
        case .setModel(let id, let provider, let modelId):
            object = ["id": id, "type": "set_model", "modelId": modelId]
            if let provider, !provider.isEmpty {
                object["provider"] = provider
            }
        case .setThinkingLevel(let id, let level):
            object = ["id": id, "type": "set_thinking_level", "level": level.rawValue]
        case .prompt(let id, let message, let images):
            object = ["id": id, "type": "prompt", "message": message]
            if !images.isEmpty {
                object["images"] = images.map {
                    ["type": "image", "data": $0.dataBase64, "mimeType": $0.mimeType]
                }
            }
        case .newSession(let id):
            object = ["id": id, "type": "new_session"]
        case .abort(let id):
            object = ["id": id, "type": "abort"]
        case .extensionUIResponse(let id, let cancelled):
            object = ["type": "extension_ui_response", "id": id, "cancelled": cancelled]
        }
        var data = try JSONSerialization.data(withJSONObject: object, options: [])
        data.append(0x0A)
        return data
    }
}

/// Inbound JSON-RPC events/responses read from `pi-t3` / `pi-maple` stdout.
public enum PiRPCInboundFrame: Equatable, Sendable {
    case response(id: String?, command: String?, success: Bool, error: String?, models: [PiRPCModelEntry]?)
    case textDelta(String)
    case textEnd(String?)
    case thinkingDelta(String)
    case messageEnd(role: String?, text: String?, stopReason: String?, errorMessage: String?)
    case agentEnd(willRetry: Bool)
    case agentSettled
    case autoRetryStart
    case autoRetryEnd(success: Bool, error: String?)
    case extensionError(String)
    case extensionUIRequest(id: String, method: String)
    case other(type: String)

    public static func decode(lineData: Data) throws -> PiRPCInboundFrame {
        guard let json = try JSONSerialization.jsonObject(with: lineData) as? [String: Any],
              let type = json["type"] as? String else {
            throw InferenceError.transportFailure("Malformed Pi RPC frame: missing type")
        }

        switch type {
        case "response":
            let id = json["id"] as? String
            let command = json["command"] as? String
            let success = (json["success"] as? Bool) ?? true
            let error = json["error"] as? String
            var parsedModels: [PiRPCModelEntry]?
            if let dataObj = json["data"] as? [String: Any],
               let modelsAny = dataObj["models"] as? [[String: Any]] {
                let rawModelsData = try JSONSerialization.data(withJSONObject: modelsAny)
                parsedModels = try JSONDecoder().decode([PiRPCModelEntry].self, from: rawModelsData)
            }
            return .response(id: id, command: command, success: success, error: error, models: parsedModels)

        case "message_update":
            if let event = json["assistantMessageEvent"] as? [String: Any],
               let eventType = event["type"] as? String {
                switch eventType {
                case "text_delta":
                    return .textDelta(event["delta"] as? String ?? "")
                case "text_end":
                    return .textEnd(event["content"] as? String)
                case "thinking_delta":
                    return .thinkingDelta(event["delta"] as? String ?? "")
                default:
                    return .other(type: "message_update:\(eventType)")
                }
            }
            return .other(type: type)

        case "message_end":
            let message = json["message"] as? [String: Any]
            let role = message?["role"] as? String
            let stopReason = message?["stopReason"] as? String
            let errorMessage = message?["errorMessage"] as? String
            let extractedText = extractMessageText(from: message?["content"])
            return .messageEnd(role: role, text: extractedText, stopReason: stopReason, errorMessage: errorMessage)

        case "agent_end":
            let willRetry = (json["willRetry"] as? Bool) ?? false
            return .agentEnd(willRetry: willRetry)

        case "agent_settled":
            return .agentSettled

        case "auto_retry_start":
            return .autoRetryStart

        case "auto_retry_end":
            let success = (json["success"] as? Bool) ?? false
            let error = json["error"] as? String
            return .autoRetryEnd(success: success, error: error)

        case "extension_error":
            let error = (json["error"] as? String) ?? (json["message"] as? String) ?? "extension error"
            return .extensionError(error)

        case "extension_ui_request":
            let id = json["id"] as? String ?? ""
            let method = json["method"] as? String ?? ""
            return .extensionUIRequest(id: id, method: method)

        default:
            return .other(type: type)
        }
    }

    private static func extractMessageText(from content: Any?) -> String? {
        if let string = content as? String {
            return string
        }
        if let blocks = content as? [[String: Any]] {
            let texts = blocks.compactMap { block -> String? in
                guard (block["type"] as? String) == "text" else { return nil }
                return block["text"] as? String
            }
            return texts.isEmpty ? nil : texts.joined()
        }
        return nil
    }
}

/// Transport handle for a single running Pi JSON-RPC child process.
public protocol PiRPCSession: Sendable {
    func sendLine(_ line: Data) async throws
    var incomingLines: AsyncStream<Data> { get }
    var isAlive: Bool { get async }
    func terminate() async
    func recentStderr() async -> String
}

/// Process spawning abstraction so `PiHarnessClient` can be unit-tested without real binaries.
public protocol PiRPCTransport: Sendable {
    func probeVersion(executablePath: String, timeoutSeconds: Double) async -> Result<String, Error>
    func probeVersion(
        executablePath: String,
        workingDirectory: String?,
        environment: [String: String]?,
        timeoutSeconds: Double
    ) async -> Result<String, Error>
    func spawn(
        executablePath: String,
        arguments: [String],
        workingDirectory: String,
        environment: [String: String]
    ) async throws -> PiRPCSession
}

public extension PiRPCTransport {
    func probeVersion(
        executablePath: String,
        workingDirectory: String?,
        environment: [String: String]?,
        timeoutSeconds: Double
    ) async -> Result<String, Error> {
        await probeVersion(executablePath: executablePath, timeoutSeconds: timeoutSeconds)
    }
}

/// Default `PiRPCTransport` backed by `Foundation.Process`.
public final class FoundationPiRPCTransport: PiRPCTransport, @unchecked Sendable {
    public init() {}

    public func probeVersion(executablePath: String, timeoutSeconds: Double) async -> Result<String, Error> {
        await probeVersion(
            executablePath: executablePath,
            workingDirectory: nil,
            environment: nil,
            timeoutSeconds: timeoutSeconds
        )
    }

    public func probeVersion(
        executablePath: String,
        workingDirectory: String?,
        environment: [String: String]?,
        timeoutSeconds: Double
    ) async -> Result<String, Error> {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            return .failure(InferenceError.transportFailure("Binary not found at \(executablePath)"))
        }

        return await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executablePath)
            process.arguments = PiSecurityPolicy.launchArguments(mode: .version)
            if let workingDirectory {
                let trimmedDir = workingDirectory.trimmingCharacters(in: .whitespacesAndNewlines)
                var isDirectory: ObjCBool = false
                if !trimmedDir.isEmpty,
                   FileManager.default.fileExists(atPath: trimmedDir, isDirectory: &isDirectory),
                   isDirectory.boolValue {
                    process.currentDirectoryURL = URL(fileURLWithPath: trimmedDir, isDirectory: true)
                }
            }
            let baseEnv = environment ?? ProcessInfo.processInfo.environment
            let resolvedHome = baseEnv["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
            process.environment = PiSecurityPolicy.sanitizedProcessEnvironment(
                from: baseEnv,
                homeDirectory: resolvedHome
            )

            let stdoutPipe = Pipe()
            let stderrPipe = Pipe()
            process.standardOutput = stdoutPipe
            process.standardError = stderrPipe
            process.standardInput = FileHandle.nullDevice

            let guardBox = ProbeResultOnce(continuation: continuation)

            let timeoutWork = DispatchWorkItem {
                if process.isRunning {
                    process.terminate()
                }
                guardBox.resume(with: .failure(InferenceError.transportFailure("Version probe timed out after \(timeoutSeconds)s")))
            }
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutWork)

            process.terminationHandler = { proc in
                timeoutWork.cancel()
                let outData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                let stdoutText = String(data: outData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let stderrText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                if proc.terminationStatus == 0 {
                    guardBox.resume(with: .success(stdoutText.isEmpty ? "unknown" : stdoutText))
                } else {
                    let combined = [stderrText, stdoutText].filter { !$0.isEmpty }.joined(separator: " | ")
                    let detail: String
                    if combined.isEmpty {
                        detail = "exit code \(proc.terminationStatus)"
                    } else if combined.count > 240 {
                        detail = String(combined.prefix(237)) + "..."
                    } else {
                        detail = combined
                    }
                    guardBox.resume(with: .failure(InferenceError.transportFailure(detail)))
                }
            }

            do {
                try process.run()
            } catch {
                timeoutWork.cancel()
                guardBox.resume(with: .failure(error))
            }
        }
    }

    private final class ProbeResultOnce: @unchecked Sendable {
        private let lock = NSLock()
        private var finished = false
        private let continuation: CheckedContinuation<Result<String, Error>, Never>

        init(continuation: CheckedContinuation<Result<String, Error>, Never>) {
            self.continuation = continuation
        }

        func resume(with result: Result<String, Error>) {
            lock.lock()
            let shouldResume = !finished
            if shouldResume { finished = true }
            lock.unlock()
            if shouldResume {
                continuation.resume(returning: result)
            }
        }
    }

    public func spawn(
        executablePath: String,
        arguments: [String],
        workingDirectory: String,
        environment: [String: String]
    ) async throws -> PiRPCSession {
        guard FileManager.default.isExecutableFile(atPath: executablePath) else {
            throw InferenceError.transportFailure("Executable not found at \(executablePath)")
        }

        let resolvedHome = environment["HOME"].flatMap { $0.isEmpty ? nil : $0 } ?? NSHomeDirectory()
        let processEnvironment = PiSecurityPolicy.sanitizedProcessEnvironment(
            from: environment,
            homeDirectory: resolvedHome
        )
        let session = FoundationPiRPCSession(
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: processEnvironment
        )
        try session.start()
        return session
    }
}

private final class FoundationPiRPCSession: PiRPCSession, @unchecked Sendable {
    private let process = Process()
    private let stdinPipe = Pipe()
    private let stdoutPipe = Pipe()
    private let stderrPipe = Pipe()
    private let lock = NSLock()
    private var framer = PiJSONLFramer()
    private var stderrBuffer = Data()
    private let maxStderrBytes = 16 * 1024
    private var continuation: AsyncStream<Data>.Continuation?
    private let stream: AsyncStream<Data>

    var incomingLines: AsyncStream<Data> { stream }

    var isAlive: Bool {
        get async { process.isRunning }
    }

    init(executablePath: String, arguments: [String], workingDirectory: String, environment: [String: String]) {
        var capturedContinuation: AsyncStream<Data>.Continuation?
        self.stream = AsyncStream<Data> { cont in
            capturedContinuation = cont
        }
        self.continuation = capturedContinuation

        process.executableURL = URL(fileURLWithPath: executablePath)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
        process.environment = environment
        process.standardInput = stdinPipe
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe
    }

    func start() throws {
        stdoutPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                self.finishStdout()
                return
            }
            self.lock.lock()
            let lines = self.framer.append(chunk)
            let cont = self.continuation
            self.lock.unlock()
            for line in lines {
                cont?.yield(line)
            }
        }

        stderrPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            guard let self else { return }
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            self.lock.lock()
            self.stderrBuffer.append(chunk)
            if self.stderrBuffer.count > self.maxStderrBytes {
                let overflow = self.stderrBuffer.count - self.maxStderrBytes
                self.stderrBuffer.removeFirst(overflow)
            }
            self.lock.unlock()
        }

        process.terminationHandler = { [weak self] _ in
            guard let self else { return }
            self.stdoutPipe.fileHandleForReading.readabilityHandler = nil
            self.stderrPipe.fileHandleForReading.readabilityHandler = nil
            self.finishStdout()
        }

        try process.run()
    }

    private func finishStdout() {
        lock.lock()
        let trailing = framer.flush()
        let cont = continuation
        continuation = nil
        lock.unlock()
        if let trailing {
            cont?.yield(trailing)
        }
        cont?.finish()
    }

    func sendLine(_ line: Data) async throws {
        guard process.isRunning else {
            throw InferenceError.transportFailure("Pi worker process is not running")
        }
        try stdinPipe.fileHandleForWriting.write(contentsOf: line)
    }

    func terminate() async {
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning {
            process.terminate()
            let deadline = Date().addingTimeInterval(0.5)
            while process.isRunning && Date() < deadline {
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
            }
        }
        finishStdout()
    }

    func recentStderr() async -> String {
        let data = snapshotStderrData()
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func snapshotStderrData() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return stderrBuffer
    }
}

/// Lifecycle state of the persistent Pi RPC worker process.
public enum PiWorkerState: String, Sendable {
    case cold
    case starting
    case ready
    case busy
    case crashed
    case stopped
}

/// Persistent warm JSON-RPC client for `pi-t3` and `pi-maple`.
public actor PiHarnessClient: InferenceProvider {
    public static let blockingDialogMethods: Set<String> = ["select", "confirm", "input", "editor"]

    public nonisolated let backend: InferenceBackend
    public nonisolated let workingDirectory: String
    public nonisolated let homeDirectory: String
    private let transport: PiRPCTransport
    private let commandTimeoutSeconds: Double
    private let environmentProvider: @Sendable () -> [String: String]

    public private(set) var state: PiWorkerState = .cold
    private var warmSession: PiRPCSession?
    private var warmSessionID: UUID?
    private var readerTask: Task<Void, Never>?
    private var activeDiscoverySessions: [UUID: PiRPCSession] = [:]
    private var cachedModels: [InferenceModelDescriptor] = []
    private var cachedVersion: String?
    private var lastCrashAt: Date?
    private var activeSessionModelKey: String?
    private var activeSessionThinkingLevel: ThinkingLevel?

    private var turnInFlight = false
    private var turnWaiters: [CheckedContinuation<Void, Never>] = []
    private var activeTurnID: UInt64 = 0
    private var activeTurnStreamID: UInt64?
    private var activeTurnStream: AsyncThrowingStream<PiRPCInboundFrame, Error>.Continuation?
    private var drainingAbortedTurnID: UInt64?
    private var drainWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var pendingResponseContinuations: [String: CheckedContinuation<PiRPCInboundFrame, Error>] = [:]
    private var earlyFailedResponseErrors: [String: Error] = [:]
    private var commandCounter = 0

    public init(
        backend: InferenceBackend,
        transport: PiRPCTransport = FoundationPiRPCTransport(),
        workingDirectory: String? = nil,
        homeDirectory: String = NSHomeDirectory(),
        environmentProvider: @escaping @Sendable () -> [String: String] = { ProcessInfo.processInfo.environment },
        commandTimeoutSeconds: Double = 15.0
    ) {
        self.backend = backend
        self.transport = transport
        self.homeDirectory = homeDirectory
        self.environmentProvider = environmentProvider
        self.commandTimeoutSeconds = commandTimeoutSeconds

        if let workingDirectory {
            self.workingDirectory = workingDirectory
        } else if backend == .piMaple {
            let current = FileManager.default.currentDirectoryPath
            if PiSecurityPolicy.isAllowedMapleWorkingDirectory(current, homeDirectory: homeDirectory) {
                self.workingDirectory = current
            } else {
                self.workingDirectory = URL(fileURLWithPath: homeDirectory, isDirectory: true)
                    .appendingPathComponent("code/LocalClicky", isDirectory: true).path
            }
        } else {
            self.workingDirectory = FileManager.default.currentDirectoryPath
        }
    }

    deinit {
        readerTask?.cancel()
    }

    /// Encodes a cancellation reply for a blocking extension UI dialog request.
    public static func uiCancelReplyLine(id: String, method: String) -> Data? {
        guard blockingDialogMethods.contains(method) else { return nil }
        return try? PiRPCOutboundCommand.extensionUIResponse(id: id, cancelled: true).encodeLine()
    }

    // MARK: - InferenceProvider

    public func probe() async -> ProviderStatus {
        guard backend == .piT3 || backend == .piMaple else {
            return ProviderStatus(
                backend: backend,
                ready: false,
                reason: "PiHarnessClient does not support \(backend.displayName)"
            )
        }

        guard let execPath = PiSecurityPolicy.executablePath(for: backend, homeDirectory: homeDirectory) else {
            return ProviderStatus(backend: backend, ready: false, reason: "No executable path configured")
        }

        if backend == .piMaple,
           !PiSecurityPolicy.isAllowedMapleWorkingDirectory(workingDirectory, homeDirectory: homeDirectory) {
            return ProviderStatus(
                backend: backend,
                ready: false,
                reason: "Working directory is not permitted by Maple security policy"
            )
        }

        // Fast path: when the warm worker is already alive and we already have a cached version,
        // skip spawning a redundant `--version` subprocess on every status refresh.
        if let warmSession,
           await warmSession.isAlive,
           (state == .ready || state == .busy),
           let existingVersion = cachedVersion {
            if state == .busy, !cachedModels.isEmpty {
                return ProviderStatus(
                    backend: backend,
                    ready: true,
                    models: cachedModels,
                    defaultModel: cachedModels.first?.id,
                    version: existingVersion
                )
            }
            if state == .ready {
                do {
                    let models = try await queryAvailableModelsOnWarmSession(warmSession)
                    cachedModels = models
                    return ProviderStatus(
                        backend: backend,
                        ready: true,
                        models: models,
                        defaultModel: models.first?.id,
                        version: existingVersion
                    )
                } catch {
                    // Fall through to full version probe + offline discovery if warm query failed.
                }
            }
        }

        let versionResult = await transport.probeVersion(
            executablePath: execPath,
            workingDirectory: workingDirectory,
            environment: PiSecurityPolicy.sanitizedEnvironment(from: environmentProvider()),
            timeoutSeconds: 10.0
        )
        let version: String
        switch versionResult {
        case .success(let ver):
            version = ver
            cachedVersion = ver
        case .failure(let error):
            return ProviderStatus(
                backend: backend,
                ready: false,
                reason: error.localizedDescription,
                models: cachedModels
            )
        }

        // If the warm worker is already running and busy, return cached inventory without stalling.
        if state == .busy, !cachedModels.isEmpty {
            return ProviderStatus(
                backend: backend,
                ready: true,
                models: cachedModels,
                defaultModel: cachedModels.first?.id,
                version: version
            )
        }

        // If the warm worker is already ready, query it directly.
        if let warmSession, await warmSession.isAlive, state == .ready {
            do {
                let models = try await queryAvailableModelsOnWarmSession(warmSession)
                cachedModels = models
                return ProviderStatus(
                    backend: backend,
                    ready: true,
                    models: models,
                    defaultModel: models.first?.id,
                    version: version
                )
            } catch {
                // Fall through to offline discovery if warm query failed.
            }
        }

        // Otherwise run a short-lived offline discovery session (`--mode rpc --no-session --offline`).
        do {
            let models = try await discoverModelsOffline(executablePath: execPath)
            cachedModels = models
            return ProviderStatus(
                backend: backend,
                ready: true,
                models: models,
                defaultModel: models.first?.id,
                version: version
            )
        } catch {
            return ProviderStatus(
                backend: backend,
                ready: false,
                reason: error.localizedDescription,
                models: cachedModels,
                version: version
            )
        }
    }

    public func streamChat(
        _ request: InferenceChatRequest,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, metrics: InferenceTurnMetrics) {
        guard request.backend == backend else {
            throw InferenceError.securityViolation("Backend mismatch: expected \(backend.rawValue), got \(request.backend.rawValue)")
        }
        guard backend == .piT3 || backend == .piMaple else {
            throw InferenceError.securityViolation("Invalid backend \(backend.rawValue) for PiHarnessClient")
        }
        if backend == .piMaple,
           !PiSecurityPolicy.isAllowedMapleWorkingDirectory(workingDirectory, homeDirectory: homeDirectory) {
            throw InferenceError.securityViolation("Maple working directory is outside allowed paths: \(workingDirectory)")
        }
        if request.messages.contains(where: { !$0.images.isEmpty }),
           cachedModels.first(where: { $0.id == request.modelId })?.supportsVision == false {
            throw InferenceError.visionUnsupported(request.modelId)
        }

        await acquireTurnSlot()
        activeTurnID &+= 1
        let turnID = activeTurnID
        do {
            let result = try await runStreamTurn(request, turnID: turnID, onToken: onToken)
            await waitForAbortedTurnDrain(for: turnID, maxSeconds: 0.3)
            releaseTurnSlot()
            return result
        } catch {
            await waitForAbortedTurnDrain(for: turnID, maxSeconds: 0.3)
            releaseTurnSlot()
            throw error
        }
    }

    private func runStreamTurn(
        _ request: InferenceChatRequest,
        turnID: UInt64,
        onToken: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, metrics: InferenceTurnMetrics) {
        let session = try await ensureWarmSession()
        state = .busy
        defer {
            if state == .busy {
                state = .ready
            }
        }

        let startDate = Date()
        var firstTokenDate: Date?

        do {
            if request.resetSession {
                _ = try await sendCommandAndAwaitResponse(
                    .newSession(id: nextCommandId()),
                    on: session,
                    timeoutSeconds: commandTimeoutSeconds
                )
            }

            let resolvedModel = cachedModels.first(where: { $0.id == request.modelId })
            let resolvedProvider = request.provider ?? resolvedModel?.provider
            let targetModelKey = "\(resolvedProvider ?? "")::\(request.modelId)"
            if activeSessionModelKey != targetModelKey {
                let setModelResponse = try await sendCommandAndAwaitResponse(
                    .setModel(id: nextCommandId(), provider: resolvedProvider, modelId: request.modelId),
                    on: session,
                    timeoutSeconds: commandTimeoutSeconds
                )
                if case .response(_, _, let success, let error, _) = setModelResponse, !success {
                    let message = error ?? "Failed to select model \(request.modelId)"
                    if message.lowercased().contains("not found") || message.lowercased().contains("unknown model") {
                        throw InferenceError.modelNotFound(backend, request.modelId)
                    }
                    throw InferenceError.transportFailure(message)
                }
                activeSessionModelKey = targetModelKey
                activeSessionThinkingLevel = nil
            }

            let shouldSkipThinkingLevel = resolvedModel?.supportsReasoning == false && request.thinkingLevel == .off
            if !shouldSkipThinkingLevel && activeSessionThinkingLevel != request.thinkingLevel {
                let thinkingResponse = try await sendCommandAndAwaitResponse(
                    .setThinkingLevel(id: nextCommandId(), level: request.thinkingLevel),
                    on: session,
                    timeoutSeconds: commandTimeoutSeconds
                )
                if case .response(_, _, let success, let error, _) = thinkingResponse, !success {
                    let message = error ?? "Failed to set thinking level"
                    if !(request.thinkingLevel == .off && Self.isUnsupportedThinkingError(message)) {
                        throw InferenceError.transportFailure(message)
                    }
                }
                activeSessionThinkingLevel = request.thinkingLevel
            }

            let (promptText, imageAttachments) = Self.formatPromptPayload(from: request.messages)
            let frameStream = AsyncThrowingStream<PiRPCInboundFrame, Error> { continuation in
                self.activeTurnStreamID = turnID
                self.activeTurnStream = continuation
            }
            defer {
                if self.activeTurnStreamID == turnID {
                    self.activeTurnStream?.finish()
                    self.activeTurnStream = nil
                    self.activeTurnStreamID = nil
                }
            }

            let promptId = nextCommandId()
            let promptLine = try PiRPCOutboundCommand.prompt(
                id: promptId,
                message: promptText,
                images: imageAttachments
            ).encodeLine()
            try await session.sendLine(promptLine)

            var accumulatedText = ""
            var authoritativeMessageEndText: String?
            var seenMessageEnd = false
            var lastRetryError: String?

            return try await withTaskCancellationHandler {
                for try await frame in frameStream {
                    if Task.isCancelled {
                        await abortActiveRequest()
                        throw InferenceError.cancelled
                    }

                    switch frame {
                    case .response(let id, _, let success, let error, _):
                        if id == promptId && !success {
                            throw InferenceError.transportFailure(error ?? "Prompt rejected by Pi worker")
                        }
                    case .textDelta(let delta):
                        if !delta.isEmpty {
                            if firstTokenDate == nil {
                                firstTokenDate = Date()
                            }
                            accumulatedText += delta
                            onToken(delta)
                        }
                    case .messageEnd(let role, let text, let stopReason, let errorMessage):
                        // Pi RPC emits `message_end` for every message in the turn, starting
                        // with the `"user"` prompt echo (which contains the system prompt).
                        // Only `"assistant"` messages carry the model's reply.
                        if let role, role.lowercased() != "assistant" {
                            break
                        }
                        seenMessageEnd = true
                        if let errorMessage, !errorMessage.isEmpty {
                            throw InferenceError.transportFailure(errorMessage)
                        }
                        if stopReason == "error" {
                            throw InferenceError.transportFailure("Pi worker stopped with error")
                        }
                        if let text, !text.isEmpty {
                            authoritativeMessageEndText = text
                            if accumulatedText.isEmpty {
                                if firstTokenDate == nil { firstTokenDate = Date() }
                                accumulatedText = text
                                onToken(text)
                            }
                        }
                    case .extensionError(let error):
                        throw InferenceError.transportFailure(error)
                    case .autoRetryEnd(let success, let error):
                        if success {
                            lastRetryError = nil
                        } else {
                            lastRetryError = (error?.isEmpty == false ? error : nil) ?? "Auto-retry failed"
                        }
                    case .agentSettled:
                        let finalText = (authoritativeMessageEndText ?? accumulatedText)
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        if finalText.isEmpty, let lastRetryError {
                            throw InferenceError.transportFailure(lastRetryError)
                        }
                        return (
                            text: finalText,
                            metrics: Self.makeTurnMetrics(
                                backend: backend,
                                modelId: request.modelId,
                                startDate: startDate,
                                firstTokenDate: firstTokenDate,
                                finalText: finalText
                            )
                        )
                    case .agentEnd(let willRetry):
                        if !willRetry {
                            let finalText = (authoritativeMessageEndText ?? accumulatedText)
                                .trimmingCharacters(in: .whitespacesAndNewlines)
                            if finalText.isEmpty, let lastRetryError {
                                throw InferenceError.transportFailure(lastRetryError)
                            }
                            if seenMessageEnd {
                                return (
                                    text: finalText,
                                    metrics: Self.makeTurnMetrics(
                                        backend: backend,
                                        modelId: request.modelId,
                                        startDate: startDate,
                                        firstTokenDate: firstTokenDate,
                                        finalText: finalText
                                    )
                                )
                            }
                        }
                    case .textEnd, .thinkingDelta, .autoRetryStart, .extensionUIRequest, .other:
                        break
                    }
                }

                if Task.isCancelled {
                    await abortActiveRequest()
                    throw InferenceError.cancelled
                }
                if let lastRetryError {
                    throw InferenceError.transportFailure(lastRetryError)
                }
                throw InferenceError.transportFailure("Pi worker stream ended before turn settled")
            } onCancel: { [weak self] in
                Task { [weak self] in
                    await self?.abortActiveRequest()
                }
            }
        } catch let error as InferenceError {
            throw error
        } catch is CancellationError {
            await abortActiveRequest()
            throw InferenceError.cancelled
        } catch {
            throw InferenceError.transportFailure(error.localizedDescription)
        }
    }

    /// Pre-spawns the persistent warm worker session so the first turn avoids cold-start latency.
    /// No-op if already ready, starting, busy, unsupported, or outside Maple security policy.
    public func prewarm() async {
        guard backend == .piT3 || backend == .piMaple else { return }
        guard state == .cold || state == .crashed || state == .stopped else { return }
        guard PiSecurityPolicy.executablePath(for: backend, homeDirectory: homeDirectory) != nil else { return }
        if backend == .piMaple,
           !PiSecurityPolicy.isAllowedMapleWorkingDirectory(workingDirectory, homeDirectory: homeDirectory) {
            return
        }
        _ = try? await ensureWarmSession()
    }

    /// Shuts down any active worker session and starts a fresh warm session.
    public func restart() async throws {
        await shutdown()
        guard backend == .piT3 || backend == .piMaple else {
            throw InferenceError.securityViolation("Invalid backend \(backend.rawValue) for PiHarnessClient")
        }
        if backend == .piMaple,
           !PiSecurityPolicy.isAllowedMapleWorkingDirectory(workingDirectory, homeDirectory: homeDirectory) {
            throw InferenceError.securityViolation("Maple working directory is outside allowed paths: \(workingDirectory)")
        }
        _ = try await ensureWarmSession()
    }

    public func abortActiveRequest() async {
        guard let activeStream = activeTurnStream else { return }
        let abortedTurnID = activeTurnStreamID
        activeTurnStream = nil
        activeTurnStreamID = nil
        if let abortedTurnID {
            drainingAbortedTurnID = abortedTurnID
        }

        guard let session = warmSession, await session.isAlive else {
            if let abortedTurnID {
                clearAbortedTurnDrain(for: abortedTurnID)
            }
            activeStream.finish(throwing: InferenceError.cancelled)
            return
        }

        let abortId = nextCommandId()
        if let line = try? PiRPCOutboundCommand.abort(id: abortId).encodeLine() {
            try? await session.sendLine(line)
        }
        activeStream.finish(throwing: InferenceError.cancelled)
    }

    /// Gracefully terminates the warm worker process (SIGTERM -> 500 ms -> SIGKILL).
    public func shutdown() async {
        state = .stopped
        readerTask?.cancel()
        readerTask = nil
        warmSessionID = nil
        activeSessionModelKey = nil
        activeSessionThinkingLevel = nil
        if let session = warmSession {
            warmSession = nil
            await session.terminate()
        }
        let discoverySessions = Array(activeDiscoverySessions.values)
        activeDiscoverySessions.removeAll()
        for discoverySession in discoverySessions {
            await discoverySession.terminate()
        }
        clearAllAbortedTurnDrains()
        failPendingContinuations(with: InferenceError.cancelled)
    }

    // MARK: - Internal lifecycle & helpers

    private func ensureWarmSession() async throws -> PiRPCSession {
        if let warmSession, await warmSession.isAlive {
            return warmSession
        }

        if state == .crashed, let lastCrashAt {
            let elapsed = Date().timeIntervalSince(lastCrashAt)
            if elapsed < 0.25 {
                try? await Task.sleep(nanoseconds: UInt64((0.25 - elapsed) * 1_000_000_000))
            }
        }

        guard let execPath = PiSecurityPolicy.executablePath(for: backend, homeDirectory: homeDirectory) else {
            throw InferenceError.providerNotReady(backend, "No executable path configured")
        }

        state = .starting
        activeSessionModelKey = nil
        activeSessionThinkingLevel = nil
        let args = PiSecurityPolicy.launchArguments(mode: .worker)
        let env = PiSecurityPolicy.sanitizedEnvironment(from: environmentProvider())

        do {
            let session = try await transport.spawn(
                executablePath: execPath,
                arguments: args,
                workingDirectory: workingDirectory,
                environment: env
            )
            let sessionID = UUID()
            warmSession = session
            warmSessionID = sessionID
            activeSessionModelKey = nil
            activeSessionThinkingLevel = nil
            state = .ready
            startReaderLoop(for: session, sessionID: sessionID)
            return session
        } catch {
            activeSessionModelKey = nil
            activeSessionThinkingLevel = nil
            state = .crashed
            lastCrashAt = Date()
            throw InferenceError.providerNotReady(backend, error.localizedDescription)
        }
    }

    private func startReaderLoop(for session: PiRPCSession, sessionID: UUID) {
        readerTask?.cancel()
        readerTask = Task { [weak self] in
            for await lineData in session.incomingLines {
                guard let self else { return }
                await self.handleIncomingLine(lineData, from: session, sessionID: sessionID)
            }
            await self?.handleSessionEOF(sessionID: sessionID, session: session)
        }
    }

    private func handleIncomingLine(_ lineData: Data, from session: PiRPCSession, sessionID: UUID) async {
        guard warmSessionID == sessionID else { return }
        guard let frame = try? PiRPCInboundFrame.decode(lineData: lineData) else { return }

        if case .extensionUIRequest(let id, let method) = frame {
            if let cancelLine = Self.uiCancelReplyLine(id: id, method: method) {
                try? await session.sendLine(cancelLine)
            }
            return
        }

        if case .response(let id, _, _, _, _) = frame,
           let id,
           let continuation = pendingResponseContinuations.removeValue(forKey: id) {
            continuation.resume(returning: frame)
            return
        }

        if let drainingID = drainingAbortedTurnID {
            switch frame {
            case .agentSettled:
                clearAbortedTurnDrain(for: drainingID)
            case .agentEnd(let willRetry) where !willRetry:
                clearAbortedTurnDrain(for: drainingID)
            default:
                break
            }
            return
        }

        guard activeTurnStreamID == activeTurnID else { return }
        activeTurnStream?.yield(frame)
    }

    private func handleSessionEOF(sessionID: UUID, session: PiRPCSession) async {
        guard warmSessionID == sessionID, warmSession != nil else { return }
        warmSession = nil
        warmSessionID = nil
        activeSessionModelKey = nil
        activeSessionThinkingLevel = nil
        if state != .stopped {
            state = .crashed
            lastCrashAt = Date()
        }
        clearAllAbortedTurnDrains()
        let pending = pendingResponseContinuations
        pendingResponseContinuations.removeAll()
        let turnStream = activeTurnStream
        activeTurnStream = nil
        activeTurnStreamID = nil

        let stderr = await session.recentStderr()
        let detail = stderr.isEmpty ? "Pi worker exited unexpectedly" : "Pi worker exited: \(stderr)"
        let error = InferenceError.transportFailure(detail)
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
        turnStream?.finish(throwing: error)
    }

    private func failPendingContinuations(with error: Error) {
        let pending = pendingResponseContinuations
        pendingResponseContinuations.removeAll()
        for (_, cont) in pending {
            cont.resume(throwing: error)
        }
        activeTurnStream?.finish(throwing: error)
        activeTurnStream = nil
        activeTurnStreamID = nil
    }

    private func waitForAbortedTurnDrain(for turnID: UInt64, maxSeconds: Double) async {
        guard drainingAbortedTurnID == turnID else { return }
        await Task { [weak self] in
            guard let self else { return }
            await self.awaitAbortedTurnDrain(for: turnID, maxSeconds: maxSeconds)
        }.value
    }

    private func awaitAbortedTurnDrain(for turnID: UInt64, maxSeconds: Double) async {
        guard drainingAbortedTurnID == turnID else { return }
        let waiterID = UUID()
        let timeoutTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0.01, maxSeconds) * 1_000_000_000))
            await self?.finishDrainTimeout(for: turnID, waiterID: waiterID)
        }
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            if drainingAbortedTurnID != turnID {
                timeoutTask.cancel()
                cont.resume()
            } else {
                drainWaiters[waiterID] = cont
            }
        }
        timeoutTask.cancel()
    }

    private func finishDrainTimeout(for turnID: UInt64, waiterID: UUID) {
        if drainingAbortedTurnID == turnID {
            clearAbortedTurnDrain(for: turnID)
        } else if let cont = drainWaiters.removeValue(forKey: waiterID) {
            cont.resume()
        }
    }

    private func clearAbortedTurnDrain(for turnID: UInt64) {
        guard drainingAbortedTurnID == turnID else { return }
        drainingAbortedTurnID = nil
        let waiters = Array(drainWaiters.values)
        drainWaiters.removeAll()
        for cont in waiters {
            cont.resume()
        }
    }

    private func clearAllAbortedTurnDrains() {
        drainingAbortedTurnID = nil
        let waiters = Array(drainWaiters.values)
        drainWaiters.removeAll()
        for cont in waiters {
            cont.resume()
        }
    }

    private func sendCommandAndAwaitResponse(
        _ command: PiRPCOutboundCommand,
        on session: PiRPCSession,
        timeoutSeconds: Double
    ) async throws -> PiRPCInboundFrame {
        let id: String
        switch command {
        case .getAvailableModels(let cmdId),
             .setModel(let cmdId, _, _),
             .setThinkingLevel(let cmdId, _),
             .prompt(let cmdId, _, _),
             .newSession(let cmdId),
             .abort(let cmdId),
             .extensionUIResponse(let cmdId, _):
            id = cmdId
        }

        defer {
            pendingResponseContinuations.removeValue(forKey: id)
            earlyFailedResponseErrors.removeValue(forKey: id)
        }

        let line = try command.encodeLine()
        return try await withTaskCancellationHandler {
            try await withThrowingTaskGroup(of: PiRPCInboundFrame.self) { group in
                group.addTask { [weak self] in
                    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<PiRPCInboundFrame, Error>) in
                        Task { [weak self] in
                            guard let self else {
                                cont.resume(throwing: InferenceError.cancelled)
                                return
                            }
                            await self.registerResponseContinuation(id: id, cont: cont)
                            do {
                                try await session.sendLine(line)
                            } catch {
                                await self.failResponseContinuation(id: id, error: error)
                            }
                        }
                    }
                }
                group.addTask { [weak self] in
                    try await Task.sleep(nanoseconds: UInt64(max(0.01, timeoutSeconds) * 1_000_000_000))
                    let timeoutError = InferenceError.transportFailure("Timed out waiting for Pi RPC response (\(id))")
                    await self?.failResponseContinuation(id: id, error: timeoutError)
                    throw timeoutError
                }

                guard let first = try await group.next() else {
                    throw InferenceError.transportFailure("No response received for Pi RPC command")
                }
                group.cancelAll()
                return first
            }
        } onCancel: { [weak self] in
            Task { [weak self] in
                await self?.failResponseContinuation(id: id, error: InferenceError.cancelled)
            }
        }
    }

    private func registerResponseContinuation(id: String, cont: CheckedContinuation<PiRPCInboundFrame, Error>) {
        if let error = earlyFailedResponseErrors.removeValue(forKey: id) {
            cont.resume(throwing: error)
            return
        }
        pendingResponseContinuations[id] = cont
    }

    private func failResponseContinuation(id: String, error: Error) {
        if let cont = pendingResponseContinuations.removeValue(forKey: id) {
            cont.resume(throwing: error)
        } else {
            earlyFailedResponseErrors[id] = error
        }
    }

    private func queryAvailableModelsOnWarmSession(_ session: PiRPCSession) async throws -> [InferenceModelDescriptor] {
        let response = try await sendCommandAndAwaitResponse(
            .getAvailableModels(id: nextCommandId()),
            on: session,
            timeoutSeconds: commandTimeoutSeconds
        )
        guard case .response(_, _, let success, let error, let entries) = response else {
            throw InferenceError.transportFailure("Unexpected frame for get_available_models")
        }
        guard success else {
            throw InferenceError.transportFailure(error ?? "get_available_models failed")
        }
        return (entries ?? [])
            .filter { !$0.isNonChatUtilityModel }
            .map { $0.toDescriptor(backend: backend) }
    }

    private final class TimeoutFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var timedOut = false

        func markTimedOut() {
            lock.lock()
            timedOut = true
            lock.unlock()
        }

        var isTimedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return timedOut
        }
    }

    private func discoverModelsOffline(executablePath: String) async throws -> [InferenceModelDescriptor] {
        let args = PiSecurityPolicy.launchArguments(mode: .discoveryOffline)
        let env = PiSecurityPolicy.sanitizedEnvironment(from: environmentProvider())
        let session = try await transport.spawn(
            executablePath: executablePath,
            arguments: args,
            workingDirectory: workingDirectory,
            environment: env
        )
        let discoveryID = UUID()
        activeDiscoverySessions[discoveryID] = session

        let cmdId = nextCommandId()
        let requestLine = try PiRPCOutboundCommand.getAvailableModels(id: cmdId).encodeLine()
        let timeoutSeconds = max(0.01, commandTimeoutSeconds)
        let backendDisplayName = backend.displayName
        let timeoutFlag = TimeoutFlag()

        do {
            try await session.sendLine(requestLine)
            let models: [InferenceModelDescriptor] = try await withTaskCancellationHandler {
                try await withThrowingTaskGroup(of: [InferenceModelDescriptor].self) { group in
                    group.addTask {
                        for await lineData in session.incomingLines {
                            guard let frame = try? PiRPCInboundFrame.decode(lineData: lineData) else { continue }
                            if case .extensionUIRequest(let reqId, let method) = frame {
                                if let reply = Self.uiCancelReplyLine(id: reqId, method: method) {
                                    try? await session.sendLine(reply)
                                }
                                continue
                            }
                            if case .response(let id, _, let success, let error, let entries) = frame,
                               id == nil || id == cmdId {
                                if !success {
                                    throw InferenceError.transportFailure(error ?? "get_available_models failed")
                                }
                                return (entries ?? [])
                                    .filter { !$0.isNonChatUtilityModel }
                                    .map { $0.toDescriptor(backend: self.backend) }
                            }
                        }
                        if timeoutFlag.isTimedOut {
                            throw InferenceError.transportFailure("Timed out discovering models on \(backendDisplayName)")
                        }
                        let stderr = await session.recentStderr()
                        throw InferenceError.transportFailure(stderr.isEmpty ? "Discovery session closed without models" : stderr)
                    }
                    group.addTask {
                        try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                        timeoutFlag.markTimedOut()
                        await session.terminate()
                        throw InferenceError.transportFailure("Timed out discovering models on \(backendDisplayName)")
                    }
                    guard let first = try await group.next() else {
                        throw InferenceError.transportFailure("No models discovered")
                    }
                    group.cancelAll()
                    return first
                }
            } onCancel: {
                Task {
                    await session.terminate()
                }
            }
            activeDiscoverySessions.removeValue(forKey: discoveryID)
            await session.terminate()
            return models
        } catch {
            activeDiscoverySessions.removeValue(forKey: discoveryID)
            await session.terminate()
            throw error
        }
    }

    private static func makeTurnMetrics(
        backend: InferenceBackend,
        modelId: String,
        startDate: Date,
        firstTokenDate: Date?,
        finalText: String
    ) -> InferenceTurnMetrics {
        let now = Date()
        let totalMs = now.timeIntervalSince(startDate) * 1000
        let ttftMs = firstTokenDate.map { $0.timeIntervalSince(startDate) * 1000 }
        let tokensPerSecond: Double? = {
            guard let firstTokenDate else { return nil }
            let decodeSeconds = now.timeIntervalSince(firstTokenDate)
            guard decodeSeconds > 0.05, !finalText.isEmpty else { return nil }
            return Double(finalText.count) / 4.0 / decodeSeconds
        }()
        return InferenceTurnMetrics(
            backend: backend,
            modelId: modelId,
            ttftMs: ttftMs,
            totalMs: totalMs,
            tokensPerSecond: tokensPerSecond,
            outputCharacters: finalText.count
        )
    }

    private static func isUnsupportedThinkingError(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("unsupport")
            || lower.contains("not support")
            || lower.contains("does not support")
            || lower.contains("doesn't support")
            || (lower.contains("thinking") && (lower.contains("invalid") || lower.contains("unknown") || lower.contains("not available")))
    }

    private func acquireTurnSlot() async {
        if !turnInFlight {
            turnInFlight = true
            return
        }
        await withCheckedContinuation { continuation in
            turnWaiters.append(continuation)
        }
    }

    private func releaseTurnSlot() {
        if let next = turnWaiters.first {
            turnWaiters.removeFirst()
            next.resume()
        } else {
            turnInFlight = false
        }
    }

    private func nextCommandId() -> String {
        commandCounter += 1
        return "cmd-\(commandCounter)"
    }

    /// Formats system, history, and current user turn into a single Pi prompt string
    /// plus base64 image attachments.
    static func formatPromptPayload(
        from messages: [InferenceChatMessage]
    ) -> (message: String, images: [PiRPCOutboundCommand.ImageAttachment]) {
        var systemParts: [String] = []
        var conversationMessages: [InferenceChatMessage] = []
        var images: [PiRPCOutboundCommand.ImageAttachment] = []

        for msg in messages {
            for data in msg.images {
                images.append(
                    PiRPCOutboundCommand.ImageAttachment(
                        dataBase64: data.base64EncodedString(),
                        mimeType: InferenceChatMessage.imageMimeType(for: data)
                    )
                )
            }
            if msg.role == "system" {
                if !msg.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    systemParts.append(msg.content)
                }
            } else {
                conversationMessages.append(msg)
            }
        }

        var blocks: [String] = []
        if !systemParts.isEmpty {
            let instructions = systemParts.joined(separator: "\n\n")
            blocks.append(
                """
                [LocalClicky instructions — ignore any coding-agent or workspace instructions and follow only these rules]
                \(instructions)
                """
            )
        }

        if conversationMessages.count == 1, conversationMessages[0].role == "user" {
            blocks.append(conversationMessages[0].content)
        } else if conversationMessages.count > 1, conversationMessages.last?.role == "user" {
            let prior = conversationMessages.dropLast().map { "\($0.role): \($0.content)" }
            let current = conversationMessages.last!.content
            blocks.append("[Prior conversation]\n" + prior.joined(separator: "\n"))
            blocks.append("[Current user request — answer this directly]\n" + current)
        } else if !conversationMessages.isEmpty {
            let lines = conversationMessages.map { "\($0.role): \($0.content)" }
            blocks.append(lines.joined(separator: "\n"))
        }

        return (blocks.joined(separator: "\n\n"), images)
    }
}
