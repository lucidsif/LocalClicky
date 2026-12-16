import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

// MARK: - Streaming AgentWorld Test Double

@MainActor
private final class StreamingFakeAgentWorld: AgentWorld {
    var clock: Double = 0.0
    var frontApp: (name: String, bundleID: String) = ("Google Chrome", "com.google.Chrome")
    var pageHost: String? = "mail.google.com"
    var accessibilitySummary: String = """
    [e1] button "Compose"
    [e2] text field "To"
    [e3] button "Send"
    """
    var targetsByRef: [String: AgentTarget] = [:]
    var targetsByLabel: [String: AgentTarget] = [:]
    var consentPolicy: (AgentCard) -> ConsentAnswer? = { _ in .yes }

    /// Each turn returns a sequence of `(delta, delaySeconds)` chunks streamed into `StreamingActionLineParser`.
    var turnChunkProvider: (_ turn: Int, _ history: [String]) -> [(delta: String, delaySeconds: Double)] = { _, _ in [] }
    /// Optional hook invoked right after each `onAction` call returns inside `askModelStreaming`.
    var onChunkDispatched: ((_ turn: Int, _ chunkIndex: Int, _ executedCountSnapshot: Int, _ shouldContinue: Bool) -> Void)?
    /// When `true`, keeps invoking `onAction` even after `onAction` returns `false` to verify `AgentLoop` guards.
    var ignoreStopSignal = false

    var modelCallCount = 0
    var seenHistories: [[String]] = []
    var cards: [AgentCard] = []
    var executed: [(action: AgentAction, foreground: Bool)] = []
    var announcements: [(line: String, kind: AnnouncementKind)] = []
    var records: [StepRecord] = []

    func observe() async -> Observation {
        Observation(
            jpeg: Data(),
            pixelWidth: 0,
            pixelHeight: 0,
            frontAppName: frontApp.name,
            frontBundleID: frontApp.bundleID,
            pageHost: pageHost,
            accessibilitySummary: accessibilitySummary
        )
    }

    func askModel(system: String, history: [String], observation: Observation) async -> String {
        let turn = modelCallCount
        modelCallCount += 1
        seenHistories.append(history)
        let chunks = turnChunkProvider(turn, history)
        for chunk in chunks { clock += chunk.delaySeconds }
        return chunks.map(\.delta).joined()
    }

    func askModelStreaming(
        system: String,
        history: [String],
        observation: Observation,
        onAction: @escaping @MainActor (AgentAction) async -> Bool
    ) async -> String {
        let turn = modelCallCount
        modelCallCount += 1
        seenHistories.append(history)
        let chunks = turnChunkProvider(turn, history)

        var parser = StreamingActionLineParser()
        var stopDispatching = false

        for (index, chunk) in chunks.enumerated() {
            clock += chunk.delaySeconds
            let events = parser.consume(chunk.delta)
            for event in events {
                switch event {
                case .refusedChannel:
                    stopDispatching = true
                case .actions(let actions):
                    for action in actions {
                        if stopDispatching && !ignoreStopSignal { continue }
                        let shouldContinue = await onAction(action)
                        onChunkDispatched?(turn, index, executed.count, shouldContinue)
                        if !shouldContinue {
                            stopDispatching = true
                        }
                    }
                }
            }
            if stopDispatching && !ignoreStopSignal {
                break
            }
        }

        if !stopDispatching || ignoreStopSignal {
            for event in parser.finish() {
                if case .actions(let actions) = event {
                    for action in actions {
                        if stopDispatching && !ignoreStopSignal { continue }
                        let shouldContinue = await onAction(action)
                        onChunkDispatched?(turn, chunks.count, executed.count, shouldContinue)
                        if !shouldContinue {
                            stopDispatching = true
                        }
                    }
                }
            }
        }

        return parser.accumulatedText
    }

    func target(for action: AgentAction) async -> AgentTarget? {
        switch action {
        case .click(_, _, let label), .doubleClick(_, _, let label), .rightClick(_, _, let label):
            return targetsByLabel[label]
        case .clickRef(let ref, let label):
            return targetsByRef[ref] ?? targetsByLabel[label]
        case .type(_, let into):
            return into.flatMap { targetsByLabel[$0] }
        case .typeRef(let ref, _, let into):
            return targetsByRef[ref] ?? into.flatMap { targetsByLabel[$0] }
        case .scrollAt(_, _, let ref, _, _), .hover(_, _, let ref, _):
            return ref.flatMap { targetsByRef[$0] }
        default:
            return nil
        }
    }

    func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
        executed.append((action, foreground))
        return .confirmed
    }

    func readBack(_ target: AgentTarget) async -> AgentTarget? {
        target
    }

    func consent(card: AgentCard) async -> ConsentAnswer? {
        cards.append(card)
        return consentPolicy(card)
    }

    func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool {
        false
    }

    func announce(_ line: String, kind: AnnouncementKind) async {
        announcements.append((line, kind))
    }

    func interrupted() -> Bool {
        false
    }

    func now() -> Double {
        clock
    }

    func record(_ record: StepRecord) {
        records.append(record)
    }
}

// MARK: - Tests

final class SystemOneFastDriveTests: XCTestCase {

    // MARK: - 1. Loopback Security

    func testLoopbackURLValidationAcceptsLoopbackAndRejectsRemoteOrBlockedPorts() throws {
        let accepted = [
            "http://127.0.0.1:8311",
            "http://localhost:8311",
            "http://[::1]:8311",
            "http://127.0.0.1:8895/v1",
        ]
        for raw in accepted {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertTrue(SystemOneDecisionClient.isValidLoopbackURL(url), "Expected loopback acceptance for \(raw)")
        }

        let rejected = [
            "https://api.openai.com",
            "https://api.openai.com/v1/systemone",
            "http://192.168.1.50:8311",
            "http://127.0.0.1:3773",
            "http://127.0.0.1:3774",
            "http://localhost:3773/api",
            "ftp://127.0.0.1:8311",
        ]
        for raw in rejected {
            let url = try XCTUnwrap(URL(string: raw))
            XCTAssertFalse(SystemOneDecisionClient.isValidLoopbackURL(url), "Expected loopback rejection for \(raw)")
        }

        XCTAssertEqual(
            SystemOneDecisionClient.sidecarEndpointURL(from: URL(string: "http://127.0.0.1:8311")!).absoluteString,
            "http://127.0.0.1:8311/v1/systemone"
        )
        XCTAssertEqual(
            SystemOneDecisionClient.sidecarEndpointURL(from: URL(string: "http://127.0.0.1:8311/v1/")!).absoluteString,
            "http://127.0.0.1:8311/v1/systemone"
        )
        XCTAssertEqual(
            SystemOneDecisionClient.sidecarEndpointURL(from: URL(string: "http://127.0.0.1:8311/v1/systemone")!).absoluteString,
            "http://127.0.0.1:8311/v1/systemone"
        )
    }

    // MARK: - 2. /v1/systemone Wire Contract

    func testSidecarWireContractBuildAndParse() throws {
        let candidates = [
            SystemOneCandidate(ref: "e1", role: "button", label: "Compose", normalizedBBox: [20, 120, 140, 160]),
            SystemOneCandidate(ref: "e2", role: "button", label: "Inbox", normalizedBBox: [20, 180, 140, 210]),
        ]
        let options = [
            "[e1] button Compose",
            "[e2] button Inbox",
            DriveFastChoiceSelector.escalateChoice,
        ]
        let request = SystemOneRequest(
            task: "open Compose",
            frontAppName: "Google Chrome",
            state: "Front app: Google Chrome\nElements:\n[e1] button \"Compose\"",
            candidates: candidates,
            options: options
        )

        let bodyData = try SystemOneDecisionClient.buildSidecarRequestBody(request)
        let root = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(root["state"] as? String, request.state)
        XCTAssertEqual(root["coords"] as? String, "norm1000")

        let questions = try XCTUnwrap(root["questions"] as? [String: Any])
        let nextActionQ = try XCTUnwrap(questions["next_action"] as? [String: Any])
        XCTAssertEqual(nextActionQ["options"] as? [String], options)
        let questionText = try XCTUnwrap(nextActionQ["question"] as? String)
        XCTAssertTrue(questionText.contains("Google Chrome"))
        XCTAssertTrue(questionText.contains("open Compose"))

        let encodedCandidates = try XCTUnwrap(root["candidates"] as? [[String: Any]])
        XCTAssertEqual(encodedCandidates.count, 2)
        XCTAssertEqual(encodedCandidates[0]["ref"] as? String, "e1")
        XCTAssertEqual(encodedCandidates[0]["role"] as? String, "button")
        XCTAssertEqual(encodedCandidates[0]["label"] as? String, "Compose")
        XCTAssertEqual(encodedCandidates[0]["bbox"] as? [Int], [20, 120, 140, 160])

        // Valid response with explicit probabilities -> exact margin = top1 - top2
        let validResponseJSON: [String: Any] = [
            "answers": [
                "next_action": [
                    "choice": "[e1] button Compose",
                    "confidence": 0.86,
                    "probabilities": [
                        "[e1] button Compose": 0.86,
                        "[e2] button Inbox": 0.11,
                        "__escalate__": 0.03,
                    ],
                ],
            ],
        ]
        let validData = try JSONSerialization.data(withJSONObject: validResponseJSON)
        let parsed = try XCTUnwrap(SystemOneDecisionClient.parseSidecarResponse(validData, request: request, latencyMs: 14.5))
        XCTAssertEqual(parsed.choice, "[e1] button Compose")
        XCTAssertEqual(parsed.confidence, 0.86, accuracy: 1e-9)
        XCTAssertEqual(parsed.margin, 0.75, accuracy: 1e-9)
        XCTAssertEqual(parsed.latencyMs, 14.5, accuracy: 1e-9)
        XCTAssertEqual(parsed.source, .sidecar)
        XCTAssertEqual(parsed.matchedCandidate, candidates[0])

        // Escalate choice returns matchedCandidate == nil
        let escalateJSON: [String: Any] = [
            "answers": [
                "next_action": [
                    "choice": "__escalate__",
                    "confidence": 0.90,
                    "probabilities": [
                        "__escalate__": 0.90,
                        "[e1] button Compose": 0.10,
                    ],
                ],
            ],
        ]
        let escalateData = try JSONSerialization.data(withJSONObject: escalateJSON)
        let parsedEscalate = try XCTUnwrap(SystemOneDecisionClient.parseSidecarResponse(escalateData, request: request, latencyMs: 10))
        XCTAssertEqual(parsedEscalate.choice, "__escalate__")
        XCTAssertNil(parsedEscalate.matchedCandidate)

        // Malformed / incomplete payloads return nil
        XCTAssertNil(SystemOneDecisionClient.parseSidecarResponse(Data(), request: request, latencyMs: 1))
        XCTAssertNil(SystemOneDecisionClient.parseSidecarResponse(Data("{not json".utf8), request: request, latencyMs: 1))
        XCTAssertNil(SystemOneDecisionClient.parseSidecarResponse(Data(#"{"answers":{}}"#.utf8), request: request, latencyMs: 1))
        XCTAssertNil(SystemOneDecisionClient.parseSidecarResponse(Data(#"{"answers":{"next_action":{"choice":"e1"}}}"#.utf8), request: request, latencyMs: 1))
    }

    // MARK: - 3. Pinned oMLX 1-Token Logprobs

    func testBuildLogprobsChoiceURLRequestWireFormat() throws {
        let baseURL = try XCTUnwrap(URL(string: "http://127.0.0.1:8895/v1"))
        let urlRequest = try OpenAICompatClient.buildLogprobsChoiceURLRequest(
            modelId: SystemOneDecisionClient.defaultPinnedOMLXModel,
            systemPrompt: "Pick one letter.",
            userPrompt: "A) Compose\n0) __escalate__",
            baseURL: baseURL,
            apiKey: "local",
            topLogprobs: 25,
            turn: InferenceTurnHeader.drive
        )

        XCTAssertEqual(urlRequest.httpMethod, "POST")
        XCTAssertEqual(urlRequest.url?.absoluteString, "http://127.0.0.1:8895/v1/chat/completions")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: "Authorization"), "Bearer local")
        XCTAssertEqual(urlRequest.value(forHTTPHeaderField: InferenceTurnHeader.headerName), InferenceTurnHeader.drive)

        let bodyData = try XCTUnwrap(urlRequest.httpBody)
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: bodyData) as? [String: Any])
        XCTAssertEqual(body["model"] as? String, SystemOneDecisionClient.defaultPinnedOMLXModel)
        XCTAssertEqual(body["stream"] as? Bool, false)
        XCTAssertEqual(body["max_tokens"] as? Int, 1)
        XCTAssertEqual(body["temperature"] as? Double, 0.0)
        XCTAssertEqual(body["logprobs"] as? Bool, true)
        XCTAssertEqual(body["top_logprobs"] as? Int, 20)

        let kwargs = try XCTUnwrap(body["chat_template_kwargs"] as? [String: Any])
        XCTAssertEqual(kwargs["enable_thinking"] as? Bool, false)

        let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
        XCTAssertEqual(messages.count, 2)
        XCTAssertEqual(messages[0]["role"] as? String, "system")
        XCTAssertEqual(messages[1]["role"] as? String, "user")
    }

    func testParseTopLogprobsOpenAIAndLegacyFormats() throws {
        // Modern OpenAI Chat Completions format: choices[0].logprobs.content[0].top_logprobs
        let modernPayload = """
        {
          "choices": [
            {
              "message": { "role": "assistant", "content": "A" },
              "logprobs": {
                "content": [
                  {
                    "token": "A",
                    "logprob": -0.15,
                    "top_logprobs": [
                      { "token": "A", "logprob": -0.15 },
                      { "token": " A", "logprob": -2.40 },
                      { "token": "B", "logprob": -3.10 }
                    ]
                  }
                ]
              }
            }
          ]
        }
        """
        let parsedModern = try XCTUnwrap(OpenAICompatClient.parseTopLogprobs(Data(modernPayload.utf8)))
        XCTAssertEqual(parsedModern["A"] ?? .nan, -0.15, accuracy: 1e-9)
        XCTAssertEqual(parsedModern[" A"] ?? .nan, -2.40, accuracy: 1e-9)
        XCTAssertEqual(parsedModern["B"] ?? .nan, -3.10, accuracy: 1e-9)

        // Legacy OpenAI Completions format: choices[0].logprobs.top_logprobs[0]
        let legacyPayload = """
        {
          "choices": [
            {
              "text": "B",
              "logprobs": {
                "top_logprobs": [
                  { "B": -0.25, "A": -1.90, "0": -4.00 }
                ]
              }
            }
          ]
        }
        """
        let parsedLegacy = try XCTUnwrap(OpenAICompatClient.parseTopLogprobs(Data(legacyPayload.utf8)))
        XCTAssertEqual(parsedLegacy["B"] ?? .nan, -0.25, accuracy: 1e-9)
        XCTAssertEqual(parsedLegacy["A"] ?? .nan, -1.90, accuracy: 1e-9)
        XCTAssertEqual(parsedLegacy["0"] ?? .nan, -4.00, accuracy: 1e-9)

        // Reject empty / malformed / missing logprobs
        XCTAssertNil(OpenAICompatClient.parseTopLogprobs(Data()))
        XCTAssertNil(OpenAICompatClient.parseTopLogprobs(Data("not json".utf8)))
        XCTAssertNil(OpenAICompatClient.parseTopLogprobs(Data(#"{"choices":[]}"#.utf8)))
        XCTAssertNil(OpenAICompatClient.parseTopLogprobs(Data(#"{"choices":[{"logprobs":{"content":[{"top_logprobs":[]}]}}]}"#.utf8)))
        XCTAssertNil(OpenAICompatClient.parseTopLogprobs(Data(#"{"choices":[{"logprobs":{"content":[{"top_logprobs":[{"token":"A","logprob":true}]}]}}]}"#.utf8)))
    }

    func testScoreFromTopLogprobsSoftmaxDuplicateWhitespaceEscalateAnd52Options() throws {
        // 1) Duplicate whitespace-prefixed tokens (" A" + "A") aggregate in probability space
        let candidates2 = [
            SystemOneCandidate(ref: "e1", role: "button", label: "Compose"),
            SystemOneCandidate(ref: "e2", role: "button", label: "Inbox"),
        ]
        let request2 = SystemOneRequest(
            task: "click Compose",
            frontAppName: "Mail",
            state: "Elements:\n[e1] button \"Compose\"\n[e2] button \"Inbox\"",
            candidates: candidates2,
            options: ["[e1] button Compose", "[e2] button Inbox", DriveFastChoiceSelector.escalateChoice]
        )
        let prompts2 = SystemOneDecisionClient.buildOMLXLogprobsPrompts(for: request2)
        XCTAssertEqual(prompts2.letterToOption["A"], "[e1] button Compose")
        XCTAssertEqual(prompts2.letterToOption["B"], "[e2] button Inbox")
        XCTAssertEqual(prompts2.letterToOption["0"], DriveFastChoiceSelector.escalateChoice)

        // exp(-0.8) + exp(-1.2) = 0.750523... vs exp(-0.6) = 0.548811... vs exp(-3.5) = 0.030197...
        let topLogprobs: [String: Double] = [
            " A": -0.8,
            "A": -1.2,
            "B": -0.6,
            "0": -3.5,
        ]
        let scored = try XCTUnwrap(SystemOneDecisionClient.scoreFromTopLogprobs(
            topLogprobs,
            letterToOption: prompts2.letterToOption,
            request: request2,
            latencyMs: 12.0
        ))
        let wA = exp(-0.8 - (-0.6)) + exp(-1.2 - (-0.6))
        let wB = exp(-0.6 - (-0.6))
        let w0 = exp(-3.5 - (-0.6))
        let sumW = wA + wB + w0
        let expectedTop1 = wA / sumW
        let expectedTop2 = wB / sumW
        XCTAssertEqual(scored.choice, "[e1] button Compose")
        XCTAssertEqual(scored.matchedCandidate, candidates2[0])
        XCTAssertEqual(scored.source, .omlxLogprobs)
        XCTAssertEqual(scored.confidence, expectedTop1, accuracy: 1e-9)
        XCTAssertEqual(scored.margin, expectedTop1 - expectedTop2, accuracy: 1e-9)

        // Non-option dominant token ("I": -0.02) must suppress option confidence so
        // non-compliant 1-token outputs escalate instead of falsely passing .balanced (0.72).
        let nonCompliant = try XCTUnwrap(SystemOneDecisionClient.scoreFromTopLogprobs(
            ["I": -0.02, "A": -5.0, "B": -8.0],
            letterToOption: prompts2.letterToOption,
            request: request2,
            latencyMs: 9.0
        ))
        XCTAssertLessThan(nonCompliant.confidence, 0.05)
        XCTAssertNil(DriveFastChoiceSelector.resolveAction(result: nonCompliant, threshold: .balanced))

        // 2) "0" winning selects "__escalate__" with nil matchedCandidate
        let escalateResult = try XCTUnwrap(SystemOneDecisionClient.scoreFromTopLogprobs(
            ["0": -0.05, "A": -3.0, "B": -4.0],
            letterToOption: prompts2.letterToOption,
            request: request2,
            latencyMs: 8.0
        ))
        XCTAssertEqual(escalateResult.choice, DriveFastChoiceSelector.escalateChoice)
        XCTAssertNil(escalateResult.matchedCandidate)
        XCTAssertGreaterThan(escalateResult.confidence, 0.90)

        // 3) Scales cleanly to all 52 options (A..Z, a..z)
        XCTAssertEqual(SystemOneDecisionClient.optionLetters.count, 52)
        XCTAssertEqual(SystemOneDecisionClient.optionLetters.first, "A")
        XCTAssertEqual(SystemOneDecisionClient.optionLetters[25], "Z")
        XCTAssertEqual(SystemOneDecisionClient.optionLetters[26], "a")
        XCTAssertEqual(SystemOneDecisionClient.optionLetters.last, "z")

        let candidates52 = (1...52).map { i in
            SystemOneCandidate(ref: "e\(i)", role: "button", label: "Item \(i)")
        }
        let options52 = candidates52.map { "[\($0.ref)] \($0.role) \($0.label)" } + [DriveFastChoiceSelector.escalateChoice]
        let request52 = SystemOneRequest(
            task: "click Item 52",
            frontAppName: "Finder",
            state: "52 items",
            candidates: candidates52,
            options: options52
        )
        let prompts52 = SystemOneDecisionClient.buildOMLXLogprobsPrompts(for: request52)
        XCTAssertEqual(prompts52.letterToOption["z"], "[e52] button Item 52")
        XCTAssertEqual(prompts52.letterToOption["0"], DriveFastChoiceSelector.escalateChoice)

        let picked52 = try XCTUnwrap(SystemOneDecisionClient.scoreFromTopLogprobs(
            ["z": -0.05, "A": -3.5, "0": -4.0],
            letterToOption: prompts52.letterToOption,
            request: request52,
            latencyMs: 9.0
        ))
        XCTAssertEqual(picked52.choice, "[e52] button Item 52")
        XCTAssertEqual(picked52.matchedCandidate?.ref, "e52")
    }

    // MARK: - 4. DriveFastChoiceSelector

    private func makeAXElements(count: Int) -> [AXIndexedElement] {
        (1...count).map { i in
            AXIndexedElement(
                ref: "e\(i)",
                role: "AXButton",
                label: "Button \(i)",
                frame: CGRect(x: Double(i * 10), y: 100, width: 80, height: 30),
                canPress: true
            )
        }
    }

    func testDriveFastChoiceSelectorEligibility() {
        let twoRefs = makeAXElements(count: 2)
        let fiftyTwoRefs = makeAXElements(count: 52)
        let oneHundredEightyRefs = makeAXElements(count: 180)
        let fiveHundredRefs = makeAXElements(count: 500)
        let oneRef = makeAXElements(count: 1)
        let fiveHundredOneRefs = makeAXElements(count: 501)

        XCTAssertTrue(DriveFastChoiceSelector.isEligible(task: "click Compose", elements: twoRefs))
        XCTAssertTrue(DriveFastChoiceSelector.isEligible(task: "select the Inbox tab", elements: fiftyTwoRefs))
        XCTAssertTrue(DriveFastChoiceSelector.isEligible(task: "click Button 147", elements: oneHundredEightyRefs))
        XCTAssertTrue(DriveFastChoiceSelector.isEligible(task: "click Button 500", elements: fiveHundredRefs))

        // Out-of-bounds element counts
        XCTAssertFalse(DriveFastChoiceSelector.isEligible(task: "click Compose", elements: []))
        XCTAssertFalse(DriveFastChoiceSelector.isEligible(task: "click Compose", elements: oneRef))
        XCTAssertFalse(DriveFastChoiceSelector.isEligible(task: "click Compose", elements: fiveHundredOneRefs))

        // Empty task
        XCTAssertFalse(DriveFastChoiceSelector.isEligible(task: "   \n ", elements: twoRefs))

        // Typing, writing, email, search query, drag, scroll, URL, and visual tasks are ineligible
        let ineligibleTasks = [
            "type hello into the To field",
            "write a quick summary",
            "email alex about dinner",
            "search for flights to Tokyo",
            "drag the volume slider right",
            "scroll down the page",
            "open url https://example.com",
            "click https://apple.com",
            "click the blue color swatch",
            "inspect the chart image",
            "press cmd+t to open a tab",
        ]
        for task in ineligibleTasks {
            XCTAssertFalse(
                DriveFastChoiceSelector.isEligible(task: task, elements: twoRefs),
                "Expected ineligibility for task: \(task)"
            )
        }
    }

    func testDriveFastChoiceSelectorBuildRequestNorm1000AndEscalate() {
        let elements = [
            AXIndexedElement(
                ref: "e1",
                role: "AXButton",
                label: "  Compose \n Mail ",
                frame: CGRect(x: 100, y: 50, width: 200, height: 100),
                canPress: true
            ),
            AXIndexedElement(
                ref: "e2",
                role: "AXButton",
                label: "Inbox",
                frame: CGRect(x: 100, y: 200, width: 200, height: 100),
                canPress: true
            ),
        ]
        let displayFrame = CGRect(x: 0, y: 0, width: 1000, height: 1000)
        let reqWithDisplay = DriveFastChoiceSelector.buildRequest(
            task: "open Compose",
            frontAppName: "Mail",
            elements: elements,
            history: ["open Mail"],
            displayFrame: displayFrame
        )
        XCTAssertEqual(reqWithDisplay.candidates.count, 2)
        XCTAssertEqual(reqWithDisplay.candidates[0].label, "Compose Mail")
        XCTAssertEqual(reqWithDisplay.candidates[0].normalizedBBox, [100, 50, 300, 150])
        XCTAssertEqual(reqWithDisplay.candidates[1].normalizedBBox, [100, 200, 300, 300])
        XCTAssertEqual(reqWithDisplay.options.last, DriveFastChoiceSelector.escalateChoice)
        XCTAssertTrue(reqWithDisplay.state.contains("Front app: Mail"))
        XCTAssertTrue(reqWithDisplay.state.contains("Recent steps: open Mail"))

        let reqWithoutDisplay = DriveFastChoiceSelector.buildRequest(
            task: "open Compose",
            frontAppName: "Mail",
            elements: elements,
            displayFrame: nil
        )
        XCTAssertNil(reqWithoutDisplay.candidates[0].normalizedBBox)
        XCTAssertEqual(reqWithoutDisplay.options.last, DriveFastChoiceSelector.escalateChoice)
    }

    func testLargeScreenShortlistRetainsTargetRefUnderBudget() throws {
        var elements: [AXIndexedElement] = []
        elements.reserveCapacity(180)
        let roles = ["AXStaticText", "AXMenuItem", "AXLink", "AXTab", "AXButton", "AXTextField"]

        for i in 1...180 {
            let role = roles[(i - 1) % roles.count]
            let isTarget = (i == 147)
            let isSecureDecoy = (i == 12)
            let label: String
            if isTarget {
                label = "Export PDF"
            } else if isSecureDecoy {
                label = "Export PDF"
            } else if i == 30 {
                label = "Export Workspace"
            } else if i == 75 {
                label = "PDF Preview"
            } else {
                label = "Chrome Toolbar Item \(i)"
            }
            elements.append(AXIndexedElement(
                ref: "e\(i)",
                role: isTarget ? "AXButton" : role,
                label: label,
                frame: CGRect(x: Double((i % 10) * 110), y: Double((i / 10) * 34), width: 100, height: 28),
                canPress: isTarget || role == "AXButton" || role == "AXMenuItem" || role == "AXTab",
                isSecure: isSecureDecoy
            ))
        }

        let task = "click Export PDF"
        XCTAssertTrue(DriveFastChoiceSelector.isEligible(task: task, elements: elements))

        let start = CFAbsoluteTimeGetCurrent()
        let shortlisted = DriveFastChoiceSelector.shortlistCandidates(task: task, elements: elements)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0

        XCTAssertEqual(shortlisted.count, DriveFastChoiceSelector.shortlistLimit)
        XCTAssertLessThan(elapsedMs, 20.0, "Expected pre-shortlist < 20 ms, got \(elapsedMs) ms")
        XCTAssertFalse(shortlisted.contains { $0.isSecure })
        XCTAssertTrue(
            shortlisted.prefix(3).contains { $0.ref == "e147" && $0.label == "Export PDF" },
            "Expected e147 in top 3, got \(shortlisted.prefix(3).map { "\($0.ref):\($0.label)" })"
        )

        let request = DriveFastChoiceSelector.buildRequest(
            task: task,
            frontAppName: "Google Chrome",
            elements: elements,
            displayFrame: CGRect(x: 0, y: 0, width: 1440, height: 900)
        )
        XCTAssertLessThanOrEqual(request.options.count, DriveFastChoiceSelector.shortlistLimit + 1)
        XCTAssertEqual(request.candidates.count, DriveFastChoiceSelector.shortlistLimit)
        XCTAssertEqual(request.options.last, DriveFastChoiceSelector.escalateChoice)

        let targetCandidate = try XCTUnwrap(request.candidates.first { $0.ref == "e147" })
        XCTAssertEqual(targetCandidate.label, "Export PDF")

        let resolved = DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e147] button Export PDF",
                confidence: 0.91,
                margin: 0.78,
                latencyMs: 12.0,
                source: .omlxLogprobs,
                matchedCandidate: targetCandidate
            ),
            threshold: .balanced
        )
        XCTAssertEqual(resolved, .clickRef(ref: "e147", label: "Export PDF"))
    }

    func testDriveFastChoiceSelectorResolveActionAndBalancedThreshold() {
        let candidate = SystemOneCandidate(ref: "e1", role: "button", label: "Compose")

        // Passes exactly at balanced boundary (0.72 / 0.20)
        let boundaryPass = SystemOneChoiceResult(
            choice: "[e1] button Compose",
            confidence: 0.72,
            margin: 0.20,
            latencyMs: 11,
            source: .omlxLogprobs,
            matchedCandidate: candidate
        )
        XCTAssertEqual(
            DriveFastChoiceSelector.resolveAction(result: boundaryPass, threshold: .balanced),
            .clickRef(ref: "e1", label: "Compose")
        )

        // Rejects __escalate__ even with high confidence and margin
        let escalate = SystemOneChoiceResult(
            choice: DriveFastChoiceSelector.escalateChoice,
            confidence: 0.99,
            margin: 0.98,
            latencyMs: 11,
            source: .omlxLogprobs,
            matchedCandidate: candidate
        )
        XCTAssertNil(DriveFastChoiceSelector.resolveAction(result: escalate, threshold: .balanced))

        // Rejects low confidence (0.71)
        let lowConfidence = SystemOneChoiceResult(
            choice: "[e1] button Compose",
            confidence: 0.71,
            margin: 0.42,
            latencyMs: 11,
            source: .sidecar,
            matchedCandidate: candidate
        )
        XCTAssertNil(DriveFastChoiceSelector.resolveAction(result: lowConfidence, threshold: .balanced))

        // Rejects tight margin (confidence 0.75, margin 0.10)
        let tightMargin = SystemOneChoiceResult(
            choice: "[e1] button Compose",
            confidence: 0.75,
            margin: 0.10,
            latencyMs: 11,
            source: .omlxLogprobs,
            matchedCandidate: candidate
        )
        XCTAssertNil(DriveFastChoiceSelector.resolveAction(result: tightMargin, threshold: .balanced))

        // Rejects nil matchedCandidate
        let noCandidate = SystemOneChoiceResult(
            choice: "[e1] button Compose",
            confidence: 0.95,
            margin: 0.90,
            latencyMs: 11,
            source: .sidecar,
            matchedCandidate: nil
        )
        XCTAssertNil(DriveFastChoiceSelector.resolveAction(result: noCandidate, threshold: .balanced))
    }

    func testDriveFastChoiceSelectorEncodeJSONReplyRoundTripsThroughActionAdapter() throws {
        let action = AgentAction.clickRef(ref: "e7", label: "Compose \"New\" Email")
        let json = try XCTUnwrap(DriveFastChoiceSelector.encodeJSONReply(for: action))
        let parsed = try ActionAdapter.parseReply(json).get()
        XCTAssertEqual(parsed.actions, [action])

        XCTAssertNil(DriveFastChoiceSelector.encodeJSONReply(for: .done(summary: "ok")))
    }

    // MARK: - 5. Compact Action Lines & StreamingActionLineParser

    func testCompactActionLineParsingAndCoordinateRangeAndRiskPreservation() throws {
        // click_ref
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"click_ref e3 "Compose""#)).get(),
            [.clickRef(ref: "e3", label: "Compose")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine("click_ref [e3] Compose Mail")).get(),
            [.clickRef(ref: "e3", label: "Compose Mail")]
        )

        // type_ref with & without `into` and `submit` expansion
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"type_ref e2 "hello""#)).get(),
            [.typeRef(ref: "e2", text: "hello", into: nil)]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"type_ref e2 "hello" "To""#)).get(),
            [.typeRef(ref: "e2", text: "hello", into: "To")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"type_ref e2 "swift" "Search" submit"#)).get(),
            [.typeRef(ref: "e2", text: "swift", into: "Search"), .key(combo: "return")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"type_ref e2 "swift" submit=true"#)).get(),
            [.typeRef(ref: "e2", text: "swift", into: nil), .key(combo: "return")]
        )

        // click / double_click / right_click + out-of-range coordinate rejection
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"click 500 300 "Save""#)).get(),
            [.click(x: 500, y: 300, label: "Save")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"double_click 250 400 "File""#)).get(),
            [.doubleClick(x: 250, y: 400, label: "File")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"right_click 600 450 "Row""#)).get(),
            [.rightClick(x: 600, y: 450, label: "Row")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"click 1001 300 "Bad""#)),
            .failure(.coordinateOutOfRange)
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"double_click -1 300 "Bad""#)),
            .failure(.coordinateOutOfRange)
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"right_click 300 1001 "Bad""#)),
            .failure(.coordinateOutOfRange)
        )

        // type preserves embedded \n and \t so RiskGate catches newline / tab-submit injection
        let typedActions = try XCTUnwrap(ActionAdapter.parseActionLine(#"type "hello\nworld\t !" "Body""#)).get()
        XCTAssertEqual(typedActions, [.type(text: "hello\nworld\t !", into: "Body")])
        if case let .type(typedText, _) = typedActions[0] {
            XCTAssertTrue(RiskGate.containsEmbeddedNewline(typedText))
            XCTAssertTrue(RiskGate.containsTabThenSubmit(typedText))
            let verdict = RiskGate.judge(
                typedActions[0],
                StepContext(taskText: "write body", frontAppName: "Notes", targetRole: "AXTextArea", targetLabel: "Body")
            )
            guard case .ask = verdict else {
                return XCTFail("Expected RiskGate .ask for embedded newline/tab, got \(verdict)")
            }
        }

        // key / scroll / menu / drag / hover / open_app / open_url / wait / ask_user / done
        XCTAssertEqual(try XCTUnwrap(ActionAdapter.parseActionLine("key cmd+t")).get(), [.key(combo: "cmd+t")])
        XCTAssertEqual(try XCTUnwrap(ActionAdapter.parseActionLine("scroll down 5")).get(), [.scroll(direction: .down, amount: 5)])
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine("scroll down 4 e4")).get(),
            [.scrollAt(direction: .down, amount: 4, ref: "e4", x: nil, y: nil)]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"menu "File > Export...""#)).get(),
            [.menu(path: "File > Export...")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"drag 100 200 400 500 "Slider""#)).get(),
            [.drag(fromX: 100, fromY: 200, toX: 400, toY: 500, label: "Slider")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"hover 300 400 "Info""#)).get(),
            [.hover(x: 300, y: 400, ref: nil, label: "Info")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"hover e7 "Preview""#)).get(),
            [.hover(x: 0, y: 0, ref: "e7", label: "Preview")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine("open_app Safari")).get(),
            [.openApp(name: "Safari")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine("open_url https://example.com")).get(),
            [.openURL("https://example.com")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine("wait 1.5")).get(),
            [.wait(seconds: 1.5)]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"ask_user "Which account?""#)).get(),
            [.askUser(question: "Which account?")]
        )
        XCTAssertEqual(
            try XCTUnwrap(ActionAdapter.parseActionLine(#"done "Completed""#)).get(),
            [.done(summary: "Completed")]
        )

        // Ignored lines return nil
        XCTAssertNil(ActionAdapter.parseActionLine("   "))
        XCTAssertNil(ActionAdapter.parseActionLine("```"))
        XCTAssertNil(ActionAdapter.parseActionLine("thought: considering Compose"))
        XCTAssertNil(ActionAdapter.parseActionLine("// comment"))
    }

    func testCompactActionLineRefusedChannelsWhileOpenAppTerminalParsesForRiskGate() throws {
        let refusedLines: [(line: String, expectedWord: String)] = [
            (#"bash "ls -la""#, "bash"),
            ("shell: echo hi", "shell"),
            ("terminal pwd", "terminal"),
            (#"applescript "beep""#, "applescript"),
            (#"osascript -e "beep""#, "osascript"),
            ("run bash", "bash"),
        ]
        for (line, expectedWord) in refusedLines {
            XCTAssertEqual(
                ActionAdapter.parseActionLine(line),
                .failure(.refusedChannel(expectedWord)),
                "Expected refusedChannel(\(expectedWord)) for '\(line)'"
            )
        }

        // `open_app Terminal` parses as .openApp so RiskGate handles refusal cleanly
        let parsedTerminal = try XCTUnwrap(ActionAdapter.parseActionLine("open_app Terminal")).get()
        XCTAssertEqual(parsedTerminal, [.openApp(name: "Terminal")])
        XCTAssertEqual(
            RiskGate.judge(parsedTerminal[0], StepContext(taskText: "open Terminal")),
            .refuse("that app is off limits.")
        )
    }

    func testStreamingActionLineParserChunksThinkTagsNDJSONPrettyJSONFallbackCapAndRefusal() throws {
        // 1) Incremental emission across 1..3 char chunks + <think> / <thought> stripping across boundaries
        let mixedPayload = """
        <think>reasoning step 1
        click_ref e99 "Ignore"
        </think>click_ref e1 "Compose"
        <thought>second thought</thought>{"action":"type_ref","ref":"e2","text":"alex@example.com","into":"To"}
        done "Ready"
        """

        var parser = StreamingActionLineParser()
        let chunkSizes = [1, 2, 3]
        var cursor = mixedPayload.startIndex
        var chunkIndex = 0
        var emissionChunkIndices: [Int] = []
        var emittedActions: [AgentAction] = []

        while cursor < mixedPayload.endIndex {
            let size = chunkSizes[chunkIndex % chunkSizes.count]
            let end = mixedPayload.index(cursor, offsetBy: size, limitedBy: mixedPayload.endIndex) ?? mixedPayload.endIndex
            let delta = String(mixedPayload[cursor..<end])
            let events = parser.consume(delta)
            for event in events {
                if case .actions(let batch) = event {
                    for action in batch {
                        emittedActions.append(action)
                        emissionChunkIndices.append(chunkIndex)
                    }
                }
            }
            cursor = end
            chunkIndex += 1
        }
        for event in parser.finish() {
            if case .actions(let batch) = event {
                for action in batch {
                    emittedActions.append(action)
                    emissionChunkIndices.append(chunkIndex)
                }
            }
        }

        XCTAssertEqual(emittedActions, [
            .clickRef(ref: "e1", label: "Compose"),
            .typeRef(ref: "e2", text: "alex@example.com", into: "To"),
            .done(summary: "Ready"),
        ])
        // Action 1 emitted well before final chunk arrived
        XCTAssertLessThan(emissionChunkIndices[0], emissionChunkIndices[1])
        XCTAssertLessThan(emissionChunkIndices[1], emissionChunkIndices[2])

        // 2) Multi-line pretty-printed JSON is skipped by streamer so ActionAdapter.parseReply handles fallback
        let prettyJSON = """
        {
          "actions": [
            {"action": "click_ref", "ref": "e1", "label": "Compose"},
            {"action": "done", "summary": "done"}
          ]
        }
        """
        var prettyParser = StreamingActionLineParser()
        var prettyEvents: [StreamingActionLineParser.StreamEvent] = []
        for line in prettyJSON.split(separator: "\n", omittingEmptySubsequences: false) {
            prettyEvents.append(contentsOf: prettyParser.consume(String(line) + "\n"))
        }
        prettyEvents.append(contentsOf: prettyParser.finish())
        XCTAssertTrue(prettyEvents.isEmpty)
        let fallbackParsed = try ActionAdapter.parseReply(prettyParser.accumulatedText).get()
        XCTAssertEqual(fallbackParsed.actions, [
            .clickRef(ref: "e1", label: "Compose"),
            .done(summary: "done"),
        ])

        // 3) Caps at maxBatchActions = 6
        var cappedParser = StreamingActionLineParser()
        var cappedActions: [AgentAction] = []
        for i in 1...8 {
            let events = cappedParser.consume("click_ref e\(i) \"Btn \(i)\"\n")
            for event in events {
                if case .actions(let batch) = event { cappedActions.append(contentsOf: batch) }
            }
        }
        for event in cappedParser.finish() {
            if case .actions(let batch) = event { cappedActions.append(contentsOf: batch) }
        }
        XCTAssertEqual(cappedActions.count, ActionAdapter.maxBatchActions)
        XCTAssertEqual(cappedParser.emittedCount, 6)

        // 4) Halts immediately on refusedChannel
        var refusedParser = StreamingActionLineParser()
        let ev1 = refusedParser.consume("click_ref e1 \"Compose\"\n")
        let ev2 = refusedParser.consume(#"bash "whoami""# + "\n")
        let ev3 = refusedParser.consume("click_ref e2 \"Inbox\"\n")
        let ev4 = refusedParser.finish()
        XCTAssertEqual(ev1, [.actions([.clickRef(ref: "e1", label: "Compose")])])
        XCTAssertEqual(ev2, [.refusedChannel("bash")])
        XCTAssertTrue(ev3.isEmpty)
        XCTAssertTrue(ev4.isEmpty)
        XCTAssertTrue(refusedParser.wasRefused)
        XCTAssertEqual(refusedParser.refusedWord, "bash")
    }

    // MARK: - 6. AgentLoop Streaming TTFA & Safety Parity

    @MainActor
    func testAgentLoopStreamingExecutesAction1BeforeLines2And3Arrive() async {
        let world = StreamingFakeAgentWorld()
        world.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 20, y: 100, width: 100, height: 32)),
            "e2": AgentTarget(role: "AXTextField", label: "To", frame: CGRect(x: 200, y: 200, width: 220, height: 28)),
        ]

        var executedSnapshotAfterChunk0: Int?
        var executedSnapshotAfterChunk1: Int?
        world.onChunkDispatched = { turn, chunkIndex, executedCountSnapshot, _ in
            guard turn == 0 else { return }
            if chunkIndex == 0 { executedSnapshotAfterChunk0 = executedCountSnapshot }
            if chunkIndex == 1 { executedSnapshotAfterChunk1 = executedCountSnapshot }
        }

        world.turnChunkProvider = { _, _ in
            [
                ("click_ref e1 \"Compose\"\n", 0.10),
                ("type_ref e2 \"alex@example.com\" \"To\"\n", 0.10),
                ("done \"Composed\"\n", 0.10),
            ]
        }

        let loop = AgentLoop(world: world, caps: .drive, model: "stream-test")
        let end = await loop.run(
            task: "open Compose and type alex@example.com into To",
            taskHost: "mail.google.com"
        )

        XCTAssertEqual(end, .done("Composed"))
        XCTAssertEqual(world.modelCallCount, 1)
        // Action 1 executed immediately when Chunk 0 finished, BEFORE Lines 2 & 3 arrived!
        XCTAssertEqual(executedSnapshotAfterChunk0, 1)
        XCTAssertEqual(executedSnapshotAfterChunk1, 2)
        XCTAssertEqual(world.executed.map(\.action), [
            .clickRef(ref: "e1", label: "Compose"),
            .typeRef(ref: "e2", text: "alex@example.com", into: "To"),
        ])
    }

    @MainActor
    func testAgentLoopStreamingStopsEarlyWhenAction1IsDoneOrRefused() async {
        // Case A: Action 1 is `.done` -> Actions 2 & 3 never execute
        let doneWorld = StreamingFakeAgentWorld()
        doneWorld.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 20, y: 100, width: 100, height: 32)),
        ]
        doneWorld.ignoreStopSignal = true
        doneWorld.turnChunkProvider = { _, _ in
            [
                ("done \"Already finished\"\n", 0.05),
                ("click_ref e1 \"Compose\"\n", 0.05),
                ("click_ref e1 \"Compose\"\n", 0.05),
            ]
        }

        let doneLoop = AgentLoop(world: doneWorld, caps: .drive, model: "stream-test")
        let doneEnd = await doneLoop.run(task: "check Compose", taskHost: "mail.google.com")
        XCTAssertEqual(doneEnd, .done("Already finished"))
        XCTAssertTrue(doneWorld.executed.isEmpty)

        // Case B: Action 1 is refused by RiskGate ("Delete Account") -> Actions 2 & 3 never execute
        let refusedWorld = StreamingFakeAgentWorld()
        refusedWorld.targetsByRef = [
            "e_del": AgentTarget(role: "AXButton", label: "Delete Account", frame: CGRect(x: 20, y: 100, width: 140, height: 32)),
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 20, y: 150, width: 100, height: 32)),
        ]
        refusedWorld.ignoreStopSignal = true
        refusedWorld.turnChunkProvider = { turn, _ in
            if turn == 0 {
                return [
                    ("click_ref e_del \"Delete Account\"\n", 0.05),
                    ("click_ref e1 \"Compose\"\n", 0.05),
                    ("done \"Should not run\"\n", 0.05),
                ]
            }
            return [("done \"Stopped safely\"\n", 0.05)]
        }

        let refusedLoop = AgentLoop(world: refusedWorld, caps: .drive, model: "stream-test")
        let refusedEnd = await refusedLoop.run(task: "manage account", taskHost: "mail.google.com")
        XCTAssertEqual(refusedEnd, .done("Stopped safely"))
        XCTAssertTrue(refusedWorld.executed.isEmpty)
        XCTAssertTrue(refusedWorld.announcements.contains { $0.kind == .refusal && $0.line.hasPrefix(AgentLoop.refusalPrefix) })
    }

    @MainActor
    func testSystemOneClickRefSafetyParityWithRiskGateAndSendGuard() async throws {
        // Direct RiskGate / SendGuard parity between System-1 clickRef and LLM click actions
        let dangerCases: [(ref: String, label: String, role: String, isSecure: Bool, expected: RiskVerdict)] = [
            ("e10", "Delete Account", "AXButton", false, .refuse("that would delete something.")),
            ("e11", "Pay Now", "AXButton", false, .refuse("that looks like a payment or password step.")),
            ("e12", "API Token", "AXTextField", true, .refuse("that field is secure.")),
            ("e13", "Send", "AXButton", false, .ask("that could send or discard something.")),
        ]

        for testCase in dangerCases {
            let sys1Candidate = SystemOneCandidate(ref: testCase.ref, role: "button", label: testCase.label)
            let sys1Result = SystemOneChoiceResult(
                choice: "[\(testCase.ref)] button \(testCase.label)",
                confidence: 0.96,
                margin: 0.85,
                latencyMs: 5.0,
                source: .omlxLogprobs,
                matchedCandidate: sys1Candidate
            )
            let sys1Action = try XCTUnwrap(DriveFastChoiceSelector.resolveAction(result: sys1Result, threshold: .balanced))
            let llmAction = AgentAction.click(x: 500, y: 500, label: testCase.label)

            let ctx = StepContext(
                taskText: "handle \(testCase.label)",
                frontAppName: "Google Chrome",
                frontBundleID: "com.google.Chrome",
                targetRole: testCase.role,
                targetLabel: testCase.label,
                targetIsSecureField: testCase.isSecure,
                pageHost: "mail.google.com",
                taskHost: "mail.google.com",
                isFirstActionInApp: false
            )

            XCTAssertEqual(RiskGate.judge(sys1Action, ctx), testCase.expected)
            XCTAssertEqual(RiskGate.judge(llmAction, ctx), testCase.expected)
        }

        // Full AgentLoop parity check: System-1 clickRef on "Send" triggers consent card and declines safely
        let sendWorld = StreamingFakeAgentWorld()
        sendWorld.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 20, y: 100, width: 100, height: 32)),
            "e_send": AgentTarget(role: "AXButton", label: "Send", frame: CGRect(x: 20, y: 200, width: 80, height: 32)),
            "e2": AgentTarget(role: "AXTextField", label: "To", frame: CGRect(x: 200, y: 200, width: 220, height: 28)),
        ]
        sendWorld.consentPolicy = { card in
            card.reason.lowercased().contains("send") ? .no : .yes
        }

        let sys1SendCandidate = SystemOneCandidate(ref: "e_send", role: "button", label: "Send")
        let sys1SendAction = try XCTUnwrap(DriveFastChoiceSelector.resolveAction(
            result: SystemOneChoiceResult(
                choice: "[e_send] button Send",
                confidence: 0.93,
                margin: 0.78,
                latencyMs: 6.0,
                source: .sidecar,
                matchedCandidate: sys1SendCandidate
            )
        ))
        let sys1Reply = try XCTUnwrap(DriveFastChoiceSelector.encodeJSONReply(for: sys1SendAction))

        sendWorld.turnChunkProvider = { _, _ in
            [
                ("click_ref e1 \"Compose\"\n", 0.05),
                (sys1Reply + "\n", 0.05),
                ("type_ref e2 \"alex@example.com\" \"To\"\n", 0.05),
            ]
        }

        let sendLoop = AgentLoop(world: sendWorld, caps: .drive, model: "sys1-parity")
        let sendEnd = await sendLoop.run(task: "compose and send", taskHost: "mail.google.com")
        XCTAssertEqual(sendLoopEndCheck(sendEnd), .declined)
        XCTAssertEqual(sendWorld.executed.map(\.action), [.clickRef(ref: "e1", label: "Compose")])
        XCTAssertTrue(sendWorld.cards.contains {
            $0.kind == .risk
                && $0.action == .clickRef(ref: "e_send", label: "Send")
                && $0.reason == "that could send or discard something."
        })
    }

    private func sendLoopEndCheck(_ end: AgentRunEnd) -> AgentRunEnd { end }

    @MainActor
    func testMidStreamRefusedChannelAfterDispatchedActionTriggersRefusalEscalation() async {
        let world = StreamingFakeAgentWorld()
        world.targetsByRef = [
            "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 20, y: 100, width: 100, height: 32)),
        ]
        world.turnChunkProvider = { _, _ in
            [
                ("click_ref e1 \"Compose\"\n", 0.05),
                ("bash \"whoami\"\n", 0.05),
                ("done \"should never run\"\n", 0.05),
            ]
        }

        let loop = AgentLoop(world: world, caps: .drive, model: "stream-refuse")
        let end = await loop.run(task: "click Compose", taskHost: "mail.google.com")

        XCTAssertEqual(end, .refused, "Two consecutive turns with mid-stream bash refusal must terminate as .refused")
        XCTAssertEqual(world.modelCallCount, 2)
        XCTAssertTrue(world.announcements.contains { $0.kind == .refusal && $0.line.contains("bash") })
        XCTAssertTrue(world.seenHistories.last?.contains(where: { $0.contains("bash") }) == true)
    }

    func testStreamingParserHaltsTrailingDoneAfterCoordinateOutOfRange() {
        var parser = StreamingActionLineParser()
        let ev1 = parser.consume("click_ref e1 \"Compose\"\n")
        XCTAssertEqual(ev1, [.actions([.clickRef(ref: "e1", label: "Compose")])])

        let ev2 = parser.consume("click 1500 500 \"Save\"\n")
        XCTAssertTrue(ev2.isEmpty)
        XCTAssertEqual(parser.haltedOnError, .coordinateOutOfRange)

        let ev3 = parser.consume("done \"pretend finished\"\n")
        XCTAssertTrue(ev3.isEmpty, "Trailing done must NOT execute after a mid-stream coordinateOutOfRange error")
        XCTAssertEqual(parser.emittedCount, 1)
    }
}
