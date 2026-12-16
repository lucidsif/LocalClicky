import Foundation
import XCTest
@testable import LocalBrainKit

// MARK: - In-Memory Mock Pi RPC Transport & Session

private final class MockPiRPCSession: PiRPCSession, @unchecked Sendable {
    private let lock = NSLock()
    private let continuation: AsyncStream<Data>.Continuation
    let incomingLines: AsyncStream<Data>

    private var _alive = true
    private var _sentLines: [Data] = []
    private var _terminateCount = 0
    private var _stderr = ""
    private let onCommand: (@Sendable ([String: Any], MockPiRPCSession) -> Void)?

    init(
        stderr: String = "",
        onCommand: (@Sendable ([String: Any], MockPiRPCSession) -> Void)? = nil
    ) {
        var captured: AsyncStream<Data>.Continuation!
        self.incomingLines = AsyncStream<Data> { cont in
            captured = cont
        }
        self.continuation = captured
        self._stderr = stderr
        self.onCommand = onCommand
    }

    var isAlive: Bool {
        get async {
            lock.lock()
            defer { lock.unlock() }
            return _alive
        }
    }

    var sentLines: [Data] {
        lock.lock()
        defer { lock.unlock() }
        return _sentLines
    }

    var sentObjects: [[String: Any]] {
        sentLines.compactMap { data in
            var trimmed = data
            if trimmed.last == 0x0A { trimmed.removeLast() }
            return (try? JSONSerialization.jsonObject(with: trimmed)) as? [String: Any]
        }
    }

    var terminateCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return _terminateCount
    }

    func sendLine(_ line: Data) async throws {
        let aliveNow: Bool = {
            lock.lock()
            defer { lock.unlock() }
            if !_alive { return false }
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

    func finishStream() {
        lock.lock()
        _alive = false
        lock.unlock()
        continuation.finish()
    }

    func setAlive(_ alive: Bool) {
        lock.lock()
        _alive = alive
        lock.unlock()
    }

    func terminate() async {
        lock.lock()
        _alive = false
        _terminateCount += 1
        lock.unlock()
        continuation.finish()
    }

    func recentStderr() async -> String {
        lock.lock()
        defer { lock.unlock() }
        return _stderr
    }
}

private final class MockPiRPCTransport: PiRPCTransport, @unchecked Sendable {
    struct ProbeVersionCall: Equatable, Sendable {
        let executablePath: String
        let workingDirectory: String?
        let environment: [String: String]?
        let timeoutSeconds: Double
    }

    struct SpawnCall: Equatable, Sendable {
        let executablePath: String
        let arguments: [String]
        let workingDirectory: String
        let environment: [String: String]
    }

    private let lock = NSLock()
    var versionResult: Result<String, Error> = .success("pi-t3 1.0.0")
    private(set) var probeVersionCalls: [(executablePath: String, timeoutSeconds: Double)] = []
    private(set) var probeVersionDetailedCalls: [ProbeVersionCall] = []
    private(set) var spawnCalls: [SpawnCall] = []
    private var sessionFactory: @Sendable (SpawnCall) throws -> PiRPCSession

    init(
        versionResult: Result<String, Error> = .success("pi-t3 1.0.0"),
        sessionFactory: @escaping @Sendable (SpawnCall) throws -> PiRPCSession
    ) {
        self.versionResult = versionResult
        self.sessionFactory = sessionFactory
    }

    func probeVersion(executablePath: String, timeoutSeconds: Double) async -> Result<String, Error> {
        await probeVersion(
            executablePath: executablePath,
            workingDirectory: nil,
            environment: nil,
            timeoutSeconds: timeoutSeconds
        )
    }

    func probeVersion(
        executablePath: String,
        workingDirectory: String?,
        environment: [String: String]?,
        timeoutSeconds: Double
    ) async -> Result<String, Error> {
        let detailed = ProbeVersionCall(
            executablePath: executablePath,
            workingDirectory: workingDirectory,
            environment: environment,
            timeoutSeconds: timeoutSeconds
        )
        lock.lock()
        probeVersionCalls.append((executablePath, timeoutSeconds))
        probeVersionDetailedCalls.append(detailed)
        let result = versionResult
        lock.unlock()
        return result
    }

    func spawn(
        executablePath: String,
        arguments: [String],
        workingDirectory: String,
        environment: [String: String]
    ) async throws -> PiRPCSession {
        let call = SpawnCall(
            executablePath: executablePath,
            arguments: arguments,
            workingDirectory: workingDirectory,
            environment: environment
        )
        lock.lock()
        spawnCalls.append(call)
        lock.unlock()
        return try sessionFactory(call)
    }
}

private final class TokenCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String] = []

    func append(_ token: String) {
        lock.lock()
        tokens.append(token)
        lock.unlock()
    }

    var snapshot: [String] {
        lock.lock()
        defer { lock.unlock() }
        return tokens
    }
}

// MARK: - Tests

final class PiHarnessClientTests: XCTestCase {

    // MARK: - PiJSONLFramer

    func testFramerSplitsOnLFAndStripsSingleTrailingCR() {
        var framer = PiJSONLFramer()
        let input = Data("{\"a\":1}\r\n{\"b\":2}\n\n\r\n{\"c\":3}\r\r\n".utf8)
        let lines = framer.append(input)
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(String(data: lines[0], encoding: .utf8), "{\"a\":1}")
        XCTAssertEqual(String(data: lines[1], encoding: .utf8), "{\"b\":2}")
        XCTAssertEqual(String(data: lines[2], encoding: .utf8), "{\"c\":3}\r")
        XCTAssertNil(framer.flush())
    }

    func testFramerHandlesPartialChunksAcrossReadsAndFlush() {
        var framer = PiJSONLFramer()
        XCTAssertEqual(framer.append(Data()), [])

        let chunk1 = Data("{\"type\":\"text".utf8)
        let chunk2 = Data("_delta\"}\n{\"type\":".utf8)
        let chunk3 = Data("\"done\"}\r\n{\"trailing\":true}\r".utf8)

        XCTAssertEqual(framer.append(chunk1), [])

        let lines2 = framer.append(chunk2)
        XCTAssertEqual(lines2.map { String(data: $0, encoding: .utf8) }, ["{\"type\":\"text_delta\"}"])

        let lines3 = framer.append(chunk3)
        XCTAssertEqual(lines3.map { String(data: $0, encoding: .utf8) }, ["{\"type\":\"done\"}"])

        let flushed = framer.flush()
        XCTAssertEqual(flushed.flatMap { String(data: $0, encoding: .utf8) }, "{\"trailing\":true}")
        XCTAssertNil(framer.flush())
    }

    func testFramerNeverSplitsOnUnicodeLineOrParagraphSeparators() throws {
        var framer = PiJSONLFramer()
        let payload = "{\"type\":\"message_update\",\"assistantMessageEvent\":{\"type\":\"text_delta\",\"delta\":\"line1\u{2028}line2\u{2029}line3\"}}\n"
        let lines = framer.append(Data(payload.utf8))
        XCTAssertEqual(lines.count, 1)

        let frame = try PiRPCInboundFrame.decode(lineData: lines[0])
        XCTAssertEqual(frame, .textDelta("line1\u{2028}line2\u{2029}line3"))
    }

    // MARK: - PiSecurityPolicy

    func testSanitizedEnvironmentStripsSensitiveKeysAndPreservesSafeKeys() {
        let dirtyEnv: [String: String] = [
            "PATH": "/usr/local/bin:/usr/bin",
            "HOME": "/Users/tester",
            "TMPDIR": "/var/folders/tmp",
            "USER": "tester",
            "LANG": "en_US.UTF-8",
            "NODE_OPTIONS": "--require=/tmp/evil.js",
            "MAPLE_LOCAL_KEY": "secret-maple",
            "STUDIO_BROKER_TOKEN": "secret-broker",
            "PYTHONPATH": "/tmp/py",
            "PYTHONHOME": "/tmp/pyhome",
            "PI_SRT_CONFIG": "/tmp/srt.json",
            "T3_MCP_TOKEN": "secret-mcp",
            "UNLISTED_SECRET": "should-not-leak",
        ]

        let clean = PiSecurityPolicy.sanitizedEnvironment(from: dirtyEnv)
        XCTAssertEqual(clean["PATH"], "/usr/local/bin:/usr/bin")
        XCTAssertEqual(clean["HOME"], "/Users/tester")
        XCTAssertEqual(clean["TMPDIR"], "/var/folders/tmp")
        XCTAssertEqual(clean["USER"], "tester")
        XCTAssertEqual(clean["LANG"], "en_US.UTF-8")

        XCTAssertNil(clean["NODE_OPTIONS"])
        XCTAssertNil(clean["MAPLE_LOCAL_KEY"])
        XCTAssertNil(clean["STUDIO_BROKER_TOKEN"])
        XCTAssertNil(clean["PYTHONPATH"])
        XCTAssertNil(clean["PYTHONHOME"])
        XCTAssertNil(clean["PI_SRT_CONFIG"])
        XCTAssertNil(clean["T3_MCP_TOKEN"])
        XCTAssertNil(clean["UNLISTED_SECRET"])
    }

    func testSanitizedProcessEnvironmentAugmentsGUIPathWithoutWeakeningStripping() {
        let clean = PiSecurityPolicy.sanitizedProcessEnvironment(
            from: [
                "PATH": "/usr/bin:/bin",
                "NODE_OPTIONS": "--evil",
                "MAPLE_LOCAL_KEY": "secret",
                "STUDIO_BROKER_TOKEN": "secret-broker",
                "PYTHONPATH": "/tmp/py",
                "PI_SRT_CONFIG": "/tmp/srt.json",
                "T3_MCP_TOKEN": "secret-mcp",
            ],
            homeDirectory: "/Users/tester"
        )

        XCTAssertEqual(clean["HOME"], "/Users/tester")
        XCTAssertEqual(
            clean["PATH"],
            "/usr/bin:/bin:/Users/tester/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/sbin:/sbin"
        )
        XCTAssertNil(clean["NODE_OPTIONS"])
        XCTAssertNil(clean["MAPLE_LOCAL_KEY"])
        XCTAssertNil(clean["STUDIO_BROKER_TOKEN"])
        XCTAssertNil(clean["PYTHONPATH"])
        XCTAssertNil(clean["PI_SRT_CONFIG"])
        XCTAssertNil(clean["T3_MCP_TOKEN"])
    }

    func testLaunchArgumentsMatchCanonicalSecurityPolicy() {
        let workerArgs = PiSecurityPolicy.launchArguments(mode: .worker)
        XCTAssertEqual(workerArgs, ["--mode", "rpc", "--no-session", "--no-tools", "--no-skills"])
        XCTAssertFalse(workerArgs.contains("--no-extensions"))

        XCTAssertEqual(
            PiSecurityPolicy.launchArguments(mode: .discoveryOffline),
            ["--mode", "rpc", "--no-session", "--offline"]
        )
        XCTAssertEqual(PiSecurityPolicy.launchArguments(mode: .version), ["--version"])
    }

    func testIsAllowedMapleWorkingDirectory() {
        let home = "/Users/tester"
        XCTAssertTrue(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/code/LocalClicky", homeDirectory: home))
        XCTAssertTrue(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/code/LocalClicky/Sources", homeDirectory: home))
        XCTAssertTrue(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/maple-projects/foo", homeDirectory: home))
        XCTAssertTrue(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/wiki/notes", homeDirectory: home))
        XCTAssertTrue(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/mirat/repo", homeDirectory: home))

        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/tmp", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/tmp/foo", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/private/tmp/foo", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/code/agent-guards", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/code/agent-guards/rules", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/code", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester/Desktop", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("/Users/tester", homeDirectory: home))
        XCTAssertFalse(PiSecurityPolicy.isAllowedMapleWorkingDirectory("", homeDirectory: home))
    }

    func testExecutablePathResolution() {
        let home = "/Users/tester"
        XCTAssertEqual(
            PiSecurityPolicy.executablePath(for: .piT3, homeDirectory: home),
            "/Users/tester/.local/bin/pi-t3"
        )
        XCTAssertEqual(
            PiSecurityPolicy.executablePath(for: .piMaple, homeDirectory: home),
            "/Users/tester/.local/bin/pi-maple"
        )
        XCTAssertNil(PiSecurityPolicy.executablePath(for: .studioBroker, homeDirectory: home))
    }

    // MARK: - PiHarnessClient with Mock Transport

    func testProbeRunsVersionAndOfflineDiscoveryAndParsesCapabilities() async {
        let transport = MockPiRPCTransport(versionResult: .success("pi-t3 2.1.0")) { _ in
            MockPiRPCSession { cmd, session in
                guard (cmd["type"] as? String) == "get_available_models",
                      let id = cmd["id"] as? String else { return }
                session.emitJSON([
                    "type": "response",
                    "id": id,
                    "command": "get_available_models",
                    "success": true,
                    "data": [
                        "models": [
                            [
                                "provider": "anthropic",
                                "id": "claude-sonnet-4",
                                "name": "Claude Sonnet 4",
                                "reasoning": true,
                                "contextWindow": 200_000,
                                "input": ["text", "image"],
                            ],
                            [
                                "provider": "local",
                                "id": "llama-text-only",
                                "name": "Llama Text",
                                "reasoning": false,
                                "contextWindow": 8192,
                                "input": ["text"],
                            ],
                            [
                                "provider": "local",
                                "id": "deepseek-reasoner-text",
                                "name": "DeepSeek Reasoner",
                                "reasoning": true,
                                "contextWindow": 65536,
                                "input": ["text"],
                            ],
                        ],
                    ],
                ])
            }
        }

        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester",
            environmentProvider: { ["PATH": "/usr/bin", "NODE_OPTIONS": "--bad"] }
        )

        let status = await client.probe()
        XCTAssertTrue(status.ready)
        XCTAssertEqual(status.backend, .piT3)
        XCTAssertEqual(status.version, "pi-t3 2.1.0")
        XCTAssertEqual(status.models.count, 3)

        XCTAssertEqual(transport.probeVersionCalls.count, 1)
        XCTAssertEqual(transport.probeVersionCalls[0].executablePath, "/Users/tester/.local/bin/pi-t3")

        XCTAssertEqual(transport.spawnCalls.count, 1)
        XCTAssertEqual(transport.spawnCalls[0].arguments, ["--mode", "rpc", "--no-session", "--offline"])
        XCTAssertNil(transport.spawnCalls[0].environment["NODE_OPTIONS"])
        XCTAssertEqual(transport.spawnCalls[0].environment["PATH"], "/usr/bin")

        let visionModel = status.models.first { $0.id == "claude-sonnet-4" }
        XCTAssertEqual(visionModel?.supportsVision, true)
        XCTAssertEqual(visionModel?.supportsReasoning, true)
        XCTAssertEqual(visionModel?.provider, "anthropic")

        let textModel = status.models.first { $0.id == "llama-text-only" }
        XCTAssertEqual(textModel?.supportsVision, false)
        XCTAssertEqual(textModel?.supportsReasoning, false)

        let reasonerModel = status.models.first { $0.id == "deepseek-reasoner-text" }
        XCTAssertEqual(reasonerModel?.supportsVision, false)
        XCTAssertEqual(reasonerModel?.supportsReasoning, true)
    }

    func testWarmWorkerReusedAcrossTwoTurns() async throws {
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level", "new_session":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                let message = cmd["message"] as? String ?? ""
                let reply = message.contains("first") ? "reply-1" : "reply-2"
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": reply],
                ])
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "assistant", "content": reply, "stopReason": "stop"],
                ])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester",
            environmentProvider: { ["PATH": "/usr/bin", "T3_MCP_TOKEN": "nope"] }
        )

        let req1 = InferenceChatRequest(
            backend: .piT3,
            provider: "anthropic",
            modelId: "claude-sonnet-4",
            messages: [.user("first question")]
        )
        let req2 = InferenceChatRequest(
            backend: .piT3,
            provider: "anthropic",
            modelId: "claude-sonnet-4",
            messages: [.user("second question")]
        )

        let res1 = try await client.streamChat(req1) { _ in }
        let res2 = try await client.streamChat(req2) { _ in }

        XCTAssertEqual(res1.text, "reply-1")
        XCTAssertEqual(res2.text, "reply-2")
        XCTAssertEqual(transport.spawnCalls.count, 1, "Warm worker must be spawned once and reused")
        XCTAssertEqual(transport.spawnCalls[0].arguments, ["--mode", "rpc", "--no-session", "--no-tools", "--no-skills"])
        XCTAssertFalse(transport.spawnCalls[0].arguments.contains("--no-extensions"))
        XCTAssertNil(transport.spawnCalls[0].environment["T3_MCP_TOKEN"])

        await client.shutdown()
    }

    func testStreamChatSendsNewSessionModelThinkingOffImagesAndStreamsOrderedTokens() async throws {
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "new_session", "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": "Hello "],
                ])
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": "world!"],
                ])
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "assistant", "content": "Hello world!", "stopReason": "stop"],
                ])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let jpegBytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let request = InferenceChatRequest(
            backend: .piT3,
            provider: "anthropic",
            modelId: "claude-sonnet-4",
            messages: [
                .system("Be concise."),
                .user("Describe this screen", images: [jpegBytes]),
            ],
            thinkingLevel: .off,
            resetSession: true
        )

        let collector = TokenCollector()
        let result = try await client.streamChat(request) { token in
            collector.append(token)
        }

        XCTAssertEqual(collector.snapshot, ["Hello ", "world!"])
        XCTAssertEqual(result.text, "Hello world!")
        XCTAssertEqual(result.metrics.backend, .piT3)
        XCTAssertEqual(result.metrics.modelId, "claude-sonnet-4")
        XCTAssertEqual(result.metrics.outputCharacters, 12)

        let commands = session.sentObjects
        XCTAssertEqual(commands.map { $0["type"] as? String }, [
            "new_session",
            "set_model",
            "set_thinking_level",
            "prompt",
        ])

        XCTAssertEqual(commands[1]["provider"] as? String, "anthropic")
        XCTAssertEqual(commands[1]["modelId"] as? String, "claude-sonnet-4")
        XCTAssertEqual(commands[2]["level"] as? String, "off")

        let promptMessage = commands[3]["message"] as? String ?? ""
        XCTAssertTrue(promptMessage.contains("Be concise."))
        XCTAssertTrue(promptMessage.contains("Describe this screen"))

        let images = commands[3]["images"] as? [[String: Any]]
        XCTAssertEqual(images?.count, 1)
        XCTAssertEqual(images?.first?["type"] as? String, "image")
        XCTAssertEqual(images?.first?["mimeType"] as? String, "image/jpeg")
        XCTAssertEqual(images?.first?["data"] as? String, jpegBytes.base64EncodedString())

        await client.shutdown()
    }

    func testExtensionUIRequestsAutoCancelledAndNonBlockingNotificationsIgnored() async throws {
        // Direct helper checks for blocking vs non-blocking UI methods.
        for method in ["select", "confirm", "input", "editor"] {
            let replyData = try XCTUnwrap(PiHarnessClient.uiCancelReplyLine(id: "ui-\(method)", method: method))
            var trimmed = replyData
            if trimmed.last == 0x0A { trimmed.removeLast() }
            let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: trimmed) as? [String: Any])
            XCTAssertEqual(obj["type"] as? String, "extension_ui_response")
            XCTAssertEqual(obj["id"] as? String, "ui-\(method)")
            XCTAssertEqual(obj["cancelled"] as? Bool, true)
        }
        XCTAssertNil(PiHarnessClient.uiCancelReplyLine(id: "ui-notify", method: "notify"))
        XCTAssertNil(PiHarnessClient.uiCancelReplyLine(id: "ui-status", method: "setStatus"))

        // Live stream check: blocking dialogs are auto-cancelled on stdin and turn completes cleanly.
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON(["type": "extension_ui_request", "id": "dlg-1", "method": "select"])
                session.emitJSON(["type": "extension_ui_request", "id": "dlg-2", "method": "confirm"])
                session.emitJSON(["type": "extension_ui_request", "id": "dlg-3", "method": "input"])
                session.emitJSON(["type": "extension_ui_request", "id": "dlg-4", "method": "editor"])
                session.emitJSON(["type": "extension_ui_request", "id": "msg-1", "method": "notify"])
                session.emitJSON(["type": "extension_ui_request", "id": "msg-2", "method": "setStatus"])
                session.emitJSON(["type": "extension_ui_request", "id": "msg-3", "method": "setWidget"])
                session.emitJSON(["type": "extension_ui_request", "id": "msg-4", "method": "setTitle"])
                session.emitJSON(["type": "extension_ui_request", "id": "msg-5", "method": "set_editor_text"])
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": "ok"],
                ])
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "assistant", "content": "ok", "stopReason": "stop"],
                ])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let result = try await client.streamChat(
            InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("hi")])
        ) { _ in }
        XCTAssertEqual(result.text, "ok")

        let uiResponses = session.sentObjects.filter { ($0["type"] as? String) == "extension_ui_response" }
        XCTAssertEqual(uiResponses.count, 4, "Fire-and-forget UI methods must not receive any extension_ui_response")
        let cancelledIds = Set(uiResponses.filter { ($0["cancelled"] as? Bool) == true }.compactMap { $0["id"] as? String })
        XCTAssertEqual(cancelledIds, ["dlg-1", "dlg-2", "dlg-3", "dlg-4"])

        await client.shutdown()
    }

    func testAbortActiveRequestSendsAbortCommandAndCancelsTurn() async throws {
        let promptArrivedExpectation = expectation(description: "prompt command sent")
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": "partial"],
                ])
                promptArrivedExpectation.fulfill()
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let task = Task<String, Error> {
            let result = try await client.streamChat(
                InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("stream forever")])
            ) { _ in }
            return result.text
        }

        await fulfillment(of: [promptArrivedExpectation], timeout: 2.0)
        await client.abortActiveRequest()

        do {
            _ = try await task.value
            XCTFail("Expected aborted streamChat to throw InferenceError.cancelled")
        } catch let error as InferenceError {
            XCTAssertEqual(error, .cancelled)
        }

        let sentTypes = session.sentObjects.compactMap { $0["type"] as? String }
        XCTAssertTrue(sentTypes.contains("abort"))

        await client.shutdown()
    }

    func testNonVisionModelWithImagesSurfacesRPCErrorWithoutSilentFallback() async throws {
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON([
                    "type": "response",
                    "id": id as Any,
                    "command": "prompt",
                    "success": false,
                    "error": "Model does not support image input",
                ])
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let request = InferenceChatRequest(
            backend: .piT3,
            provider: "local",
            modelId: "llama-text-only",
            messages: [.user("What is on screen?", images: [Data([0xFF, 0xD8, 0xFF])])]
        )

        do {
            _ = try await client.streamChat(request) { _ in }
            XCTFail("Expected error when non-vision model rejects image prompt")
        } catch let error as InferenceError {
            XCTAssertEqual(error, .transportFailure("Model does not support image input"))
        }

        // Must only attempt once; no silent fallback to another model or text-only retry.
        let promptCommands = session.sentObjects.filter { ($0["type"] as? String) == "prompt" }
        XCTAssertEqual(promptCommands.count, 1)

        await client.shutdown()
    }

    // MARK: - Code Review Regression Tests

    func testResolvedSupportsVisionUsesAuthoritativeInputAndCapabilitiesBeforeHeuristics() {
        XCTAssertFalse(
            PiRPCModelEntry(provider: "anthropic", id: "claude-text-only", input: ["text"]).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "anthropic", id: "claude-text-only", input: ["text", "image"]).resolvedSupportsVision
        )
        XCTAssertFalse(
            PiRPCModelEntry(provider: "anthropic", id: "claude-text-only", capabilities: ["tools"]).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "custom", id: "opaque-model", capabilities: ["vision"]).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "anthropic", id: "claude-sonnet-4", input: nil, capabilities: nil).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "anthropic", id: "claude-sonnet-4", input: nil, capabilities: []).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "maple", id: "kimi-k2.5", input: nil, capabilities: nil).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "maple", id: "gemma-4-e4b-it", input: nil, capabilities: nil).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "maple", id: "llama-4-maverick", input: nil, capabilities: nil).resolvedSupportsVision
        )
        XCTAssertTrue(
            PiRPCModelEntry(provider: "maple", id: "custom-model", input: ["TEXT", "IMAGE"]).resolvedSupportsVision
        )
    }

    func testOfflineDiscoveryIgnoresNonBlockingExtensionUIRequestsAndCancelsConfirm() async {
        let session = MockPiRPCSession { cmd, session in
            guard (cmd["type"] as? String) == "get_available_models",
                  let id = cmd["id"] as? String else { return }
            session.emitJSON(["type": "extension_ui_request", "id": "n-1", "method": "notify"])
            session.emitJSON(["type": "extension_ui_request", "id": "s-1", "method": "setStatus"])
            session.emitJSON(["type": "extension_ui_request", "id": "c-1", "method": "confirm"])
            session.emitJSON([
                "type": "response",
                "id": id,
                "command": "get_available_models",
                "success": true,
                "data": [
                    "models": [
                        ["provider": "anthropic", "id": "claude-sonnet-4", "input": ["text", "image"]],
                    ],
                ],
            ])
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let status = await client.probe()
        XCTAssertTrue(status.ready)
        let uiResponses = session.sentObjects.filter { ($0["type"] as? String) == "extension_ui_response" }
        XCTAssertEqual(uiResponses.count, 1)
        XCTAssertEqual(uiResponses.first?["id"] as? String, "c-1")
        XCTAssertEqual(uiResponses.first?["cancelled"] as? Bool, true)
    }

    func testSendCommandAndAwaitResponseTimesOutCleanlyWithoutDeadlocking() async {
        let session = MockPiRPCSession { _, _ in
            // Intentionally never respond to set_model.
        }
        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester",
            commandTimeoutSeconds: 0.15
        )

        do {
            _ = try await client.streamChat(
                InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("hello")])
            ) { _ in }
            XCTFail("Expected streamChat to time out")
        } catch let error as InferenceError {
            guard case .transportFailure(let detail) = error else {
                return XCTFail("Expected transportFailure, got \(error)")
            }
            XCTAssertTrue(detail.contains("Timed out waiting for Pi RPC response"), "Unexpected error: \(detail)")
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        await client.shutdown()
    }

    func testOfflineDiscoveryTimesOutCleanlyAndTerminatesSession() async {
        let session = MockPiRPCSession { _, _ in
            // Intentionally never respond to get_available_models.
        }
        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester",
            commandTimeoutSeconds: 0.15
        )

        let status = await client.probe()
        XCTAssertFalse(status.ready)
        XCTAssertTrue(status.reason?.contains("Timed out discovering models") == true, "Unexpected reason: \(status.reason ?? "nil")")
        XCTAssertGreaterThanOrEqual(session.terminateCount, 1)
    }

    func testExternalTaskCancellationAbortsStreamChatImmediately() async throws {
        let promptArrivedExpectation = expectation(description: "prompt sent")
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                promptArrivedExpectation.fulfill()
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let task = Task<String, Error> {
            let res = try await client.streamChat(
                InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("wait")])
            ) { _ in }
            return res.text
        }

        await fulfillment(of: [promptArrivedExpectation], timeout: 2.0)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected InferenceError.cancelled")
        } catch let error as InferenceError {
            XCTAssertEqual(error, .cancelled)
        }

        let sentTypes = session.sentObjects.compactMap { $0["type"] as? String }
        XCTAssertTrue(sentTypes.contains("abort"))

        await client.shutdown()
    }

    func testAutoRetryEndFailureSurfacesErrorOnEmptyAgentSettled() async throws {
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON(["type": "auto_retry_start"])
                session.emitJSON(["type": "auto_retry_end", "success": false, "error": "rate limited"])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        do {
            _ = try await client.streamChat(
                InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("hi")])
            ) { _ in }
            XCTFail("Expected rate limited transportFailure")
        } catch let error as InferenceError {
            XCTAssertEqual(error, .transportFailure("rate limited"))
        }

        await client.shutdown()
    }

    func testVisionPrecheckFailsFastAndSkipsThinkingOffForNonReasoningModel() async throws {
        let transport = MockPiRPCTransport { call in
            MockPiRPCSession { cmd, session in
                let type = cmd["type"] as? String
                let id = cmd["id"] as? String
                switch type {
                case "get_available_models":
                    session.emitJSON([
                        "type": "response",
                        "id": id as Any,
                        "command": "get_available_models",
                        "success": true,
                        "data": [
                            "models": [
                                [
                                    "provider": "local",
                                    "id": "llama-text-only",
                                    "reasoning": false,
                                    "input": ["text"],
                                ],
                            ],
                        ],
                    ])
                case "set_model":
                    session.emitJSON(["type": "response", "id": id as Any, "command": "set_model", "success": true])
                case "set_thinking_level":
                    XCTFail("set_thinking_level should be skipped when supportsReasoning == false && thinkingLevel == .off")
                case "prompt":
                    session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "assistant", "content": "text ok", "stopReason": "stop"],
                    ])
                    session.emitJSON(["type": "agent_settled"])
                default:
                    break
                }
            }
        }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let status = await client.probe()
        XCTAssertTrue(status.ready)

        // Vision pre-check fails fast without spawning a warm worker or sending prompt.
        do {
            _ = try await client.streamChat(
                InferenceChatRequest(
                    backend: .piT3,
                    modelId: "llama-text-only",
                    messages: [.user("look", images: [Data([0xFF, 0xD8, 0xFF])])]
                )
            ) { _ in }
            XCTFail("Expected visionUnsupported")
        } catch let error as InferenceError {
            XCTAssertEqual(error, .visionUnsupported("llama-text-only"))
        }
        XCTAssertEqual(transport.spawnCalls.count, 1)

        // Text-only turn skips set_thinking_level when thinkingLevel == .off.
        let result = try await client.streamChat(
            InferenceChatRequest(
                backend: .piT3,
                modelId: "llama-text-only",
                messages: [.user("hello")],
                thinkingLevel: .off
            )
        ) { _ in }
        XCTAssertEqual(result.text, "text ok")
        XCTAssertEqual(transport.spawnCalls.count, 2)

        await client.shutdown()
    }

    func testStreamChatComputesTokensPerSecondAfterDecodeThreshold() async throws {
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": "First chunk "],
                ])
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.08) {
                    session.emitJSON([
                        "type": "message_update",
                        "assistantMessageEvent": ["type": "text_delta", "delta": "second chunk!"],
                    ])
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "assistant", "content": "First chunk second chunk!", "stopReason": "stop"],
                    ])
                    session.emitJSON(["type": "agent_settled"])
                }
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let result = try await client.streamChat(
            InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("hi")])
        ) { _ in }

        XCTAssertEqual(result.text, "First chunk second chunk!")
        let tps = try XCTUnwrap(result.metrics.tokensPerSecond)
        XCTAssertGreaterThan(tps, 0)

        await client.shutdown()
    }

    func testPrewarmTransitionsToReadyAndReusesWorkerOnNextStreamChat() async throws {
        let session1 = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "assistant", "content": "warm reply", "stopReason": "stop"],
                ])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }
        let session2 = MockPiRPCSession()

        let lock = NSLock()
        var sessions = [session1, session2]

        let transport = MockPiRPCTransport { _ in
            lock.lock()
            defer { lock.unlock() }
            return sessions.removeFirst()
        }

        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let initialState = await client.state
        XCTAssertEqual(initialState, .cold)

        await client.prewarm()
        let readyState = await client.state
        XCTAssertEqual(readyState, .ready)
        XCTAssertEqual(transport.spawnCalls.count, 1)

        let result = try await client.streamChat(
            InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("hi")])
        ) { _ in }
        XCTAssertEqual(result.text, "warm reply")
        XCTAssertEqual(transport.spawnCalls.count, 1, "streamChat must reuse prewarmed session")

        try await client.restart()
        let restartedState = await client.state
        XCTAssertEqual(restartedState, .ready)
        XCTAssertEqual(session1.terminateCount, 1)
        XCTAssertEqual(transport.spawnCalls.count, 2)

        await client.shutdown()
    }

    func testUnsupportedThinkingOffErrorContinuesGracefully() async throws {
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model":
                session.emitJSON(["type": "response", "id": id as Any, "command": "set_model", "success": true])
            case "set_thinking_level":
                session.emitJSON([
                    "type": "response",
                    "id": id as Any,
                    "command": "set_thinking_level",
                    "success": false,
                    "error": "Model does not support thinking level",
                ])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "assistant", "content": "continued ok", "stopReason": "stop"],
                ])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let result = try await client.streamChat(
            InferenceChatRequest(backend: .piT3, modelId: "unknown-model", messages: [.user("hi")], thinkingLevel: .off)
        ) { _ in }
        XCTAssertEqual(result.text, "continued ok")

        await client.shutdown()
    }

    func testAbortDrainPreventsTrailingFramesFromBleedingIntoNextTurn() async throws {
        let prompt1Sent = expectation(description: "prompt 1 sent")
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                let message = cmd["message"] as? String ?? ""
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                if message.contains("turn-1") {
                    session.emitJSON([
                        "type": "message_update",
                        "assistantMessageEvent": ["type": "text_delta", "delta": "partial-1"],
                    ])
                    prompt1Sent.fulfill()
                } else {
                    session.emitJSON([
                        "type": "message_update",
                        "assistantMessageEvent": ["type": "text_delta", "delta": "clean-2"],
                    ])
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "assistant", "content": "clean-2", "stopReason": "stop"],
                    ])
                    session.emitJSON(["type": "agent_settled"])
                }
            case "abort":
                // Simulate trailing frames arriving from the aborted turn before agent_settled.
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) {
                    session.emitJSON([
                        "type": "message_update",
                        "assistantMessageEvent": ["type": "text_delta", "delta": "STRAY-TRAILING"],
                    ])
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "assistant", "content": "STRAY-TRAILING", "stopReason": "aborted"],
                    ])
                    session.emitJSON(["type": "agent_settled"])
                }
            default:
                break
            }
        }

        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let turn1 = Task<String, Error> {
            try await client.streamChat(
                InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("turn-1")])
            ) { _ in }.text
        }

        await fulfillment(of: [prompt1Sent], timeout: 2.0)

        let turn2Collector = TokenCollector()
        let turn2 = Task<String, Error> {
            try await client.streamChat(
                InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("turn-2")])
            ) { token in
                turn2Collector.append(token)
            }.text
        }

        // Let turn2 queue on the turn slot, then abort turn1.
        try await Task.sleep(nanoseconds: 20_000_000)
        await client.abortActiveRequest()

        do {
            _ = try await turn1.value
            XCTFail("Expected turn1 to be cancelled")
        } catch let error as InferenceError {
            XCTAssertEqual(error, .cancelled)
        }

        let res2 = try await turn2.value
        XCTAssertEqual(res2, "clean-2")
        XCTAssertFalse(turn2Collector.snapshot.joined().contains("STRAY"), "Trailing frames bled into turn2: \(turn2Collector.snapshot)")

        await client.shutdown()
    }

    func testStaleSessionEOFDoesNotKillNewerWarmSession() async throws {
        let session1 = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "assistant", "content": "from-session-1", "stopReason": "stop"],
                ])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }
        let session2 = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "assistant", "content": "from-session-2", "stopReason": "stop"],
                    ])
                    session.emitJSON(["type": "agent_settled"])
                }
            default:
                break
            }
        }

        let lock = NSLock()
        var sessions = [session1, session2]
        let transport = MockPiRPCTransport { _ in
            lock.lock(); defer { lock.unlock() }
            return sessions.removeFirst()
        }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let r1 = try await client.streamChat(
            InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("one")])
        ) { _ in }
        XCTAssertEqual(r1.text, "from-session-1")

        // Simulate session1 dying before its reader EOF arrives, so turn 2 spawns session2.
        session1.setAlive(false)
        let turn2Task = Task {
            try await client.streamChat(
                InferenceChatRequest(backend: .piT3, modelId: "claude-sonnet-4", messages: [.user("two")])
            ) { _ in }
        }
        try await Task.sleep(nanoseconds: 20_000_000)
        // Now session1's stale EOF arrives while session2 is active.
        session1.finishStream()

        let r2 = try await turn2Task.value
        XCTAssertEqual(r2.text, "from-session-2")
        let finalState = await client.state
        XCTAssertEqual(finalState, .ready)

        await client.shutdown()
    }

    func testShutdownTerminatesActiveDiscoverySessions() async {
        let spawned = expectation(description: "discovery session spawned")
        let discoverySession = MockPiRPCSession { cmd, _ in
            if (cmd["type"] as? String) == "get_available_models" {
                spawned.fulfill()
            }
        }
        let transport = MockPiRPCTransport { _ in discoverySession }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester",
            commandTimeoutSeconds: 5.0
        )

        let probeTask = Task { await client.probe() }
        await fulfillment(of: [spawned], timeout: 2.0)

        await client.shutdown()
        let status = await probeTask.value
        XCTAssertFalse(status.ready)
        XCTAssertGreaterThanOrEqual(discoverySession.terminateCount, 1)
    }

    func testUserMessageEndEchoIsIgnoredBeforeAssistantReply() async throws {
        // Real `pi-maple` / `pi-t3` emits `message_end` with `role: "user"` containing
        // the full prompt (starting with "you are localclicky...") before the assistant
        // streams its reply. That user echo must never reach `onToken` or `finalText`.
        let session = MockPiRPCSession { cmd, session in
            let type = cmd["type"] as? String
            let id = cmd["id"] as? String
            switch type {
            case "set_model", "set_thinking_level", "new_session":
                session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
            case "prompt":
                let promptBody = cmd["message"] as? String ?? ""
                session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                // 1. User message echo (must be ignored!)
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "user", "content": promptBody],
                ])
                // 2. Real assistant reply
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": "that error means "],
                ])
                session.emitJSON([
                    "type": "message_update",
                    "assistantMessageEvent": ["type": "text_delta", "delta": "the port is busy."],
                ])
                session.emitJSON([
                    "type": "message_end",
                    "message": ["role": "assistant", "content": "that error means the port is busy.", "stopReason": "stop"],
                ])
                session.emitJSON(["type": "agent_settled"])
            default:
                break
            }
        }
        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piMaple,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let lock = NSLock()
        var streamedTokens: [String] = []
        let result = try await client.streamChat(
            InferenceChatRequest(
                backend: .piMaple,
                modelId: "maple-model",
                messages: [
                    .system("you are localclicky, a warm, calm voice companion."),
                    .user("what does EADDRINUSE mean?"),
                ]
            )
        ) { token in
            lock.lock(); streamedTokens.append(token); lock.unlock()
        }

        XCTAssertEqual(result.text, "that error means the port is busy.")
        XCTAssertEqual(streamedTokens.joined(), "that error means the port is busy.")
        XCTAssertFalse(streamedTokens.joined().lowercased().contains("localclicky"))
        await client.shutdown()
    }

    func testFormatPromptPayloadSeparatesInstructionsHistoryAndCurrentVisualRequest() {
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])
        let payload = PiHarnessClient.formatPromptPayload(from: [
            .system(SelectionContext.inkQuestionSystemPrompt),
            .user("what time is it"),
            .assistant("it is two pm"),
            .user("Question to answer about the circled item: why is this build failing?", images: [jpeg]),
        ])

        XCTAssertEqual(payload.images.count, 1)
        XCTAssertEqual(payload.images[0].mimeType, "image/jpeg")
        XCTAssertTrue(payload.message.contains("[LocalClicky instructions"))
        XCTAssertTrue(payload.message.contains("[Prior conversation]"))
        XCTAssertTrue(payload.message.contains("user: what time is it"))
        XCTAssertTrue(payload.message.contains("[Current user request"))
        XCTAssertTrue(payload.message.hasSuffix("Question to answer about the circled item: why is this build failing?"))
    }

    func testMapleDiscoveryFiltersAudioAndEmbeddingModelsAndRanksGemma4AndKimiK3() async {
        let session = MockPiRPCSession { cmd, session in
            guard (cmd["type"] as? String) == "get_available_models",
                  let id = cmd["id"] as? String else { return }
            session.emitJSON([
                "type": "response",
                "id": id,
                "command": "get_available_models",
                "success": true,
                "data": [
                    "models": [
                        ["provider": "maple", "id": "kimi-k3-1-pro", "input": ["text"]],
                        ["provider": "maple", "id": "gemma4-31b", "input": ["text", "image"]],
                        ["provider": "maple", "id": "glm-5-3", "input": ["text"]],
                        ["provider": "maple", "id": "whisper-large-v3", "input": ["text"]],
                        ["provider": "maple", "id": "voxtral-small-24b", "input": ["text"]],
                        ["provider": "maple", "id": "nomic-embed-text", "input": ["text"]],
                        ["provider": "maple", "id": "voxtral-tts", "input": ["text"]],
                    ]
                ],
            ])
        }
        let transport = MockPiRPCTransport { _ in session }
        let client = PiHarnessClient(
            backend: .piMaple,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )
        let status = await client.probe()
        XCTAssertTrue(status.ready)
        XCTAssertEqual(status.models.map(\.id), ["kimi-k3-1-pro", "gemma4-31b", "glm-5-3"])
        XCTAssertEqual(SelectionContext.preferredModel(for: .vision, in: status.models, backend: .piMaple)?.id, "gemma4-31b")
        XCTAssertEqual(SelectionContext.preferredModel(for: .grounding, in: status.models, backend: .piMaple)?.id, "gemma4-31b")
        XCTAssertEqual(SelectionContext.preferredModel(for: .chat, in: status.models, backend: .piMaple)?.id, "kimi-k3-1-pro")
        await client.shutdown()
    }

    // MARK: - TASK-62 Performance & Prewarm Tests

    func testPrewarmBootsWarmSessionAndIsIdempotent() async {
        let warmSession = MockPiRPCSession()
        let transport = MockPiRPCTransport { _ in warmSession }
        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        let coldState = await client.state
        XCTAssertEqual(coldState, .cold)

        await client.prewarm()
        let readyAfterFirst = await client.state
        XCTAssertEqual(readyAfterFirst, .ready)
        XCTAssertEqual(transport.spawnCalls.count, 1)

        // Second prewarm while already ready must be a no-op.
        await client.prewarm()
        let readyAfterSecond = await client.state
        XCTAssertEqual(readyAfterSecond, .ready)
        XCTAssertEqual(transport.spawnCalls.count, 1)

        await client.shutdown()

        // Maple client with disallowed cwd must safely no-op without spawning.
        let mapleTransport = MockPiRPCTransport { _ in MockPiRPCSession() }
        let disallowedMaple = PiHarnessClient(
            backend: .piMaple,
            transport: mapleTransport,
            workingDirectory: "/tmp/not-allowed",
            homeDirectory: "/Users/tester"
        )
        await disallowedMaple.prewarm()
        let mapleState = await disallowedMaple.state
        XCTAssertEqual(mapleState, .cold)
        XCTAssertEqual(mapleTransport.spawnCalls.count, 0)

        // Unsupported backend (.studioBroker) must safely no-op without spawning.
        let studioTransport = MockPiRPCTransport { _ in MockPiRPCSession() }
        let studioPi = PiHarnessClient(
            backend: .studioBroker,
            transport: studioTransport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )
        await studioPi.prewarm()
        let studioState = await studioPi.state
        XCTAssertEqual(studioState, .cold)
        XCTAssertEqual(studioTransport.spawnCalls.count, 0)
    }

    func testWarmSessionSkipsRedundantSetModelAndThinkingLevelAcrossSameModelTurnsAndReappliesOnModelChange() async throws {
        func makeSession() -> MockPiRPCSession {
            MockPiRPCSession { cmd, session in
                let type = cmd["type"] as? String
                let id = cmd["id"] as? String
                switch type {
                case "new_session", "set_model", "set_thinking_level":
                    session.emitJSON(["type": "response", "id": id as Any, "command": type as Any, "success": true])
                case "prompt":
                    let message = cmd["message"] as? String ?? ""
                    session.emitJSON(["type": "response", "id": id as Any, "command": "prompt", "success": true])
                    session.emitJSON([
                        "type": "message_end",
                        "message": ["role": "assistant", "content": "ok:\(message)", "stopReason": "stop"],
                    ])
                    session.emitJSON(["type": "agent_settled"])
                default:
                    break
                }
            }
        }

        let session1 = makeSession()
        let session2 = makeSession()
        let lock = NSLock()
        var sessions = [session1, session2]
        let transport = MockPiRPCTransport { _ in
            lock.lock(); defer { lock.unlock() }
            return sessions.removeFirst()
        }

        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        // Turn 1: initial model + thinking -> sends set_model and set_thinking_level.
        _ = try await client.streamChat(
            InferenceChatRequest(
                backend: .piT3,
                provider: "anthropic",
                modelId: "claude-sonnet-4",
                messages: [.user("t1")],
                thinkingLevel: .off,
                resetSession: true
            )
        ) { _ in }
        XCTAssertEqual(
            session1.sentObjects.compactMap { $0["type"] as? String },
            ["new_session", "set_model", "set_thinking_level", "prompt"]
        )

        // Turn 2: identical provider, model, thinking -> skips BOTH set_model and set_thinking_level.
        let countBeforeTurn2 = session1.sentObjects.count
        _ = try await client.streamChat(
            InferenceChatRequest(
                backend: .piT3,
                provider: "anthropic",
                modelId: "claude-sonnet-4",
                messages: [.user("t2")],
                thinkingLevel: .off,
                resetSession: true
            )
        ) { _ in }
        XCTAssertEqual(
            Array(session1.sentObjects.dropFirst(countBeforeTurn2)).compactMap { $0["type"] as? String },
            ["new_session", "prompt"]
        )

        // Turn 3: same model, different thinking -> skips set_model, sends set_thinking_level.
        let countBeforeTurn3 = session1.sentObjects.count
        _ = try await client.streamChat(
            InferenceChatRequest(
                backend: .piT3,
                provider: "anthropic",
                modelId: "claude-sonnet-4",
                messages: [.user("t3")],
                thinkingLevel: .medium,
                resetSession: true
            )
        ) { _ in }
        XCTAssertEqual(
            Array(session1.sentObjects.dropFirst(countBeforeTurn3)).compactMap { $0["type"] as? String },
            ["new_session", "set_thinking_level", "prompt"]
        )

        // Turn 4: model changes, same thinking (.medium) -> sends BOTH set_model and set_thinking_level.
        let countBeforeTurn4 = session1.sentObjects.count
        _ = try await client.streamChat(
            InferenceChatRequest(
                backend: .piT3,
                provider: "anthropic",
                modelId: "claude-opus-4",
                messages: [.user("t4")],
                thinkingLevel: .medium,
                resetSession: true
            )
        ) { _ in }
        XCTAssertEqual(
            Array(session1.sentObjects.dropFirst(countBeforeTurn4)).compactMap { $0["type"] as? String },
            ["new_session", "set_model", "set_thinking_level", "prompt"]
        )

        // Turn 5: same new model + same thinking -> skips BOTH again.
        let countBeforeTurn5 = session1.sentObjects.count
        _ = try await client.streamChat(
            InferenceChatRequest(
                backend: .piT3,
                provider: "anthropic",
                modelId: "claude-opus-4",
                messages: [.user("t5")],
                thinkingLevel: .medium,
                resetSession: true
            )
        ) { _ in }
        XCTAssertEqual(
            Array(session1.sentObjects.dropFirst(countBeforeTurn5)).compactMap { $0["type"] as? String },
            ["new_session", "prompt"]
        )

        // Restart resets cached warm-session model/thinking state so fresh worker receives both.
        try await client.restart()
        _ = try await client.streamChat(
            InferenceChatRequest(
                backend: .piT3,
                provider: "anthropic",
                modelId: "claude-opus-4",
                messages: [.user("t6")],
                thinkingLevel: .medium,
                resetSession: true
            )
        ) { _ in }
        XCTAssertEqual(
            session2.sentObjects.compactMap { $0["type"] as? String },
            ["new_session", "set_model", "set_thinking_level", "prompt"]
        )

        await client.shutdown()
    }

    func testProbeSkipsVersionSubprocessWhenWarmSessionAndCachedVersionExist() async {
        let offlineDiscoverySession = MockPiRPCSession { cmd, session in
            guard (cmd["type"] as? String) == "get_available_models",
                  let id = cmd["id"] as? String else { return }
            session.emitJSON([
                "type": "response",
                "id": id,
                "command": "get_available_models",
                "success": true,
                "data": [
                    "models": [
                        ["provider": "anthropic", "id": "claude-sonnet-4", "input": ["text", "image"]],
                    ],
                ],
            ])
        }

        let warmSession = MockPiRPCSession { cmd, session in
            guard (cmd["type"] as? String) == "get_available_models",
                  let id = cmd["id"] as? String else { return }
            session.emitJSON([
                "type": "response",
                "id": id,
                "command": "get_available_models",
                "success": true,
                "data": [
                    "models": [
                        ["provider": "anthropic", "id": "claude-sonnet-4", "input": ["text", "image"]],
                        ["provider": "anthropic", "id": "claude-opus-4", "input": ["text", "image"]],
                    ],
                ],
            ])
        }

        let transport = MockPiRPCTransport(versionResult: .success("pi-t3 2.5.0")) { call in
            if call.arguments.contains("--offline") {
                return offlineDiscoverySession
            }
            return warmSession
        }

        let client = PiHarnessClient(
            backend: .piT3,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester"
        )

        // Initial probe caches CLI version and models via offline discovery.
        let firstStatus = await client.probe()
        XCTAssertTrue(firstStatus.ready)
        XCTAssertEqual(firstStatus.version, "pi-t3 2.5.0")
        XCTAssertEqual(firstStatus.models.map(\.id), ["claude-sonnet-4"])
        XCTAssertEqual(transport.probeVersionCalls.count, 1)

        // Prewarm starts the persistent warm worker.
        await client.prewarm()
        XCTAssertEqual(transport.spawnCalls.count, 2)

        // Subsequent probe with alive warm session + cachedVersion must skip `--version` subprocess.
        let secondStatus = await client.probe()
        XCTAssertTrue(secondStatus.ready)
        XCTAssertEqual(secondStatus.version, "pi-t3 2.5.0")
        XCTAssertEqual(secondStatus.models.map(\.id), ["claude-sonnet-4", "claude-opus-4"])
        XCTAssertEqual(
            transport.probeVersionCalls.count,
            1,
            "probe() must not spawn a redundant --version subprocess when warm session and cachedVersion exist"
        )
        XCTAssertEqual(
            warmSession.sentObjects.filter { ($0["type"] as? String) == "get_available_models" }.count,
            1
        )

        await client.shutdown()
    }

    func testMapleProbeForwardsWorkingDirectoryAndSanitizedEnvironmentToProbeVersion() async {
        let discoverySession = MockPiRPCSession { cmd, session in
            guard (cmd["type"] as? String) == "get_available_models",
                  let id = cmd["id"] as? String else { return }
            session.emitJSON([
                "type": "response",
                "id": id,
                "command": "get_available_models",
                "success": true,
                "data": [
                    "models": [
                        ["provider": "maple", "id": "kimi-k3-1-pro", "input": ["text"]],
                    ],
                ],
            ])
        }

        let transport = MockPiRPCTransport(versionResult: .success("pi-maple 1.2.3")) { _ in discoverySession }
        let client = PiHarnessClient(
            backend: .piMaple,
            transport: transport,
            workingDirectory: "/Users/tester/code/LocalClicky",
            homeDirectory: "/Users/tester",
            environmentProvider: {
                [
                    "PATH": "/usr/bin:/bin",
                    "HOME": "/Users/tester",
                    "NODE_OPTIONS": "--evil",
                    "MAPLE_LOCAL_KEY": "secret",
                    "T3_MCP_TOKEN": "secret-mcp",
                ]
            }
        )

        let status = await client.probe()
        XCTAssertTrue(status.ready)
        XCTAssertEqual(transport.probeVersionDetailedCalls.count, 1)

        let call = transport.probeVersionDetailedCalls[0]
        XCTAssertEqual(call.executablePath, "/Users/tester/.local/bin/pi-maple")
        XCTAssertEqual(call.workingDirectory, "/Users/tester/code/LocalClicky")
        XCTAssertEqual(call.timeoutSeconds, 10.0)
        XCTAssertEqual(call.environment?["PATH"], "/usr/bin:/bin")
        XCTAssertEqual(call.environment?["HOME"], "/Users/tester")
        XCTAssertNil(call.environment?["NODE_OPTIONS"])
        XCTAssertNil(call.environment?["MAPLE_LOCAL_KEY"])
        XCTAssertNil(call.environment?["T3_MCP_TOKEN"])

        await client.shutdown()
    }
}
