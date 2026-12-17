import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

private final class GroundingStubURLProtocol: URLProtocol, @unchecked Sendable {
    enum StubResponse: @unchecked Sendable {
        case sse(chunks: [String], delayedTrailingChunk: String? = nil, delaySeconds: TimeInterval = 0)
        case httpError(statusCode: Int, body: String)
    }

    private static let stateLock = NSLock()
    private static var requestCountValue: Int = 0
    private static var recordedRequestsValue: [URLRequest] = []
    private static var handlerValue: (@Sendable (URLRequest, Int) -> StubResponse)?
    private static var stopCountValue: Int = 0

    private let instanceLock = NSLock()
    private var isStopped = false
    private var pendingWorkItem: DispatchWorkItem?

    static func reset() {
        stateLock.lock()
        requestCountValue = 0
        recordedRequestsValue = []
        handlerValue = nil
        stopCountValue = 0
        stateLock.unlock()
    }

    static func setHandler(_ handler: @escaping @Sendable (URLRequest, Int) -> StubResponse) {
        stateLock.lock()
        handlerValue = handler
        stateLock.unlock()
    }

    static var requestCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return requestCountValue
    }

    static var stopCount: Int {
        stateLock.lock()
        defer { stateLock.unlock() }
        return stopCountValue
    }

    static var recordedRequests: [URLRequest] {
        stateLock.lock()
        defer { stateLock.unlock() }
        return recordedRequestsValue
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.stateLock.lock()
        Self.requestCountValue += 1
        let index = Self.requestCountValue
        Self.recordedRequestsValue.append(request)
        let handler = Self.handlerValue
        Self.stateLock.unlock()

        guard let url = request.url else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }

        let stub = handler?(request, index) ?? .httpError(statusCode: 500, body: "No stub handler configured")

        switch stub {
        case .httpError(let statusCode, let body):
            let response = HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/plain"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)

        case .sse(let chunks, let delayedTrailingChunk, let delaySeconds):
            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "text/event-stream"]
            )!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)

            for chunk in chunks {
                instanceLock.lock()
                let stoppedNow = isStopped
                instanceLock.unlock()
                if stoppedNow { return }
                client?.urlProtocol(self, didLoad: Data(chunk.utf8))
            }

            if let delayedTrailingChunk {
                let workItem = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.instanceLock.lock()
                    let stoppedNow = self.isStopped
                    self.instanceLock.unlock()
                    guard !stoppedNow else { return }
                    self.client?.urlProtocol(self, didLoad: Data(delayedTrailingChunk.utf8))
                    self.client?.urlProtocolDidFinishLoading(self)
                }
                instanceLock.lock()
                let stoppedNow = isStopped
                if !stoppedNow {
                    pendingWorkItem = workItem
                }
                instanceLock.unlock()
                if !stoppedNow {
                    DispatchQueue.global(qos: .userInitiated).asyncAfter(
                        deadline: .now() + delaySeconds,
                        execute: workItem
                    )
                }
            } else {
                client?.urlProtocolDidFinishLoading(self)
            }
        }
    }

    override func stopLoading() {
        instanceLock.lock()
        isStopped = true
        let item = pendingWorkItem
        pendingWorkItem = nil
        instanceLock.unlock()
        item?.cancel()

        Self.stateLock.lock()
        Self.stopCountValue += 1
        Self.stateLock.unlock()
    }
}

final class VisualGroundingTests: XCTestCase {
    private let dummyJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10])

    override func setUp() {
        super.setUp()
        GroundingStubURLProtocol.reset()
    }

    override func tearDown() {
        GroundingStubURLProtocol.reset()
        super.tearDown()
    }

    private func makeStubbedClient(
        baseURL: URL = URL(string: "http://127.0.0.1:8895/v1")!
    ) -> OpenAICompatClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [GroundingStubURLProtocol.self]
        config.waitsForConnectivity = false
        config.urlCache = nil
        let session = URLSession(configuration: config, delegate: NoRedirectDelegate(), delegateQueue: nil)
        return OpenAICompatClient(baseURL: baseURL, session: session)
    }

    private static func sseLine(content: String) -> String {
        let payload: [String: Any] = [
            "choices": [
                ["delta": ["content": content]],
            ],
        ]
        let data = try! JSONSerialization.data(withJSONObject: payload, options: [])
        let json = String(data: data, encoding: .utf8)!
        return "data: \(json)\n\n"
    }

    // MARK: - 1. GroundingCoordinateConvention

    func testRecommendedConventionForModels() {
        XCTAssertEqual(GroundingCoordinateConvention.recommended(for: "holo1.5-7b"), .norm1000)
        XCTAssertEqual(GroundingCoordinateConvention.recommended(for: "gemma-4-27b-it"), .norm1000)
        XCTAssertEqual(GroundingCoordinateConvention.recommended(for: "google/gemini-2.5-pro"), .norm1000yx)
        XCTAssertEqual(GroundingCoordinateConvention.recommended(for: "qwen2.5-vl-7b"), .pixels)
    }

    func testCoordinateConventionsConversionAndStrictBounds() {
        let w = 1920
        let h = 1080

        // norm1000: [x, y] in 0...1000
        XCTAssertEqual(
            GroundingCoordinateConvention.norm1000.toPixels(rawFirst: 500, rawSecond: 250, imageWidth: w, imageHeight: h),
            CGPoint(x: 960, y: 270)
        )
        XCTAssertEqual(
            GroundingCoordinateConvention.norm1000.toPixels(rawFirst: 0, rawSecond: 0, imageWidth: w, imageHeight: h),
            CGPoint(x: 0, y: 0)
        )

        // norm1000yx: Gemini [y, x] swapped -> (x, y)
        XCTAssertEqual(
            GroundingCoordinateConvention.norm1000yx.toPixels(rawFirst: 250, rawSecond: 500, imageWidth: w, imageHeight: h),
            CGPoint(x: 960, y: 270)
        )

        // norm1: fractions 0...1
        XCTAssertEqual(
            GroundingCoordinateConvention.norm1.toPixels(rawFirst: 0.5, rawSecond: 0.25, imageWidth: w, imageHeight: h),
            CGPoint(x: 960, y: 270)
        )

        // pixels: direct pixel coordinates
        XCTAssertEqual(
            GroundingCoordinateConvention.pixels.toPixels(rawFirst: 123.4, rawSecond: 456.6, imageWidth: w, imageHeight: h),
            CGPoint(x: 123, y: 457)
        )

        // Strict out-of-bounds & invalid input rejections (-1, width, height, NaN, <=0 dims)
        for convention in GroundingCoordinateConvention.allCases {
            XCTAssertNil(convention.toPixels(rawFirst: -1, rawSecond: 10, imageWidth: w, imageHeight: h))
            XCTAssertNil(convention.toPixels(rawFirst: 10, rawSecond: -1, imageWidth: w, imageHeight: h))
            XCTAssertNil(convention.toPixels(rawFirst: .nan, rawSecond: 10, imageWidth: w, imageHeight: h))
            XCTAssertNil(convention.toPixels(rawFirst: 10, rawSecond: .infinity, imageWidth: w, imageHeight: h))
            XCTAssertNil(convention.toPixels(rawFirst: 10, rawSecond: 10, imageWidth: 0, imageHeight: h))
            XCTAssertNil(convention.toPixels(rawFirst: 10, rawSecond: 10, imageWidth: w, imageHeight: 0))
        }

        XCTAssertNil(GroundingCoordinateConvention.pixels.toPixels(rawFirst: Double(w), rawSecond: 10, imageWidth: w, imageHeight: h))
        XCTAssertNil(GroundingCoordinateConvention.pixels.toPixels(rawFirst: 10, rawSecond: Double(h), imageWidth: w, imageHeight: h))
        XCTAssertNil(GroundingCoordinateConvention.norm1000.toPixels(rawFirst: 1000, rawSecond: 500, imageWidth: w, imageHeight: h))
        XCTAssertNil(GroundingCoordinateConvention.norm1000yx.toPixels(rawFirst: 500, rawSecond: 1000, imageWidth: w, imageHeight: h))
        XCTAssertNil(GroundingCoordinateConvention.norm1.toPixels(rawFirst: 1.0, rawSecond: 0.5, imageWidth: w, imageHeight: h))
    }

    // MARK: - 2. GroundingEarlyStopParser

    func testEarlyStopParserIgnoresBareProseAndThinkingBlocks() {
        // Bare brackets and parentheses in reasoning prose must NOT trigger strict early stop.
        let prose = "Looking around [123, 456] and near (789, 101) before deciding."
        XCTAssertNil(GroundingEarlyStopParser.parseStrictLabelledPair(in: prose))
        XCTAssertFalse(GroundingEarlyStopParser.shouldAbortSingleTargetStream(prose))

        // Valid JSON inside closed or unclosed thinking blocks must NOT trigger early stop.
        let closedThinking = #"<think>{"point_2d":[10,20]}</think>"#
        XCTAssertNil(GroundingEarlyStopParser.parseStrictLabelledPair(in: closedThinking))
        XCTAssertFalse(GroundingEarlyStopParser.shouldAbortSingleTargetStream(closedThinking))

        let unclosedThinking = #"<thought>{"point_2d":[10,20]}"#
        XCTAssertNil(GroundingEarlyStopParser.parseStrictLabelledPair(in: unclosedThinking))
        XCTAssertFalse(GroundingEarlyStopParser.shouldAbortSingleTargetStream(unclosedThinking))

        // Unclosed labelled JSON/tag must NOT trigger early stop mid-token.
        XCTAssertNil(GroundingEarlyStopParser.parseStrictLabelledPair(in: #"{"point_2d": [500, 250"#))
        XCTAssertNil(GroundingEarlyStopParser.parseStrictLabelledPair(in: #"{"x": 500, "y": 250"#))
        XCTAssertNil(GroundingEarlyStopParser.parseStrictLabelledPair(in: "[POINT:500,250"))

        // Fallback parser still recovers bare [123, 456] at stream end.
        XCTAssertEqual(
            GroundingEarlyStopParser.parseFallbackPair(in: prose),
            GroundingRawPair(first: 123, second: 456)
        )
    }

    func testEarlyStopParserFiresOnClosedLabelledPairsAndExplicitNone() {
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPair(in: #"{"point_2d": [500, 250]}"#),
            GroundingRawPair(first: 500, second: 250)
        )
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPair(in: #"{"point": [120.5, 340.25]}"#),
            GroundingRawPair(first: 120.5, second: 340.25)
        )
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPair(in: #"{"coordinate": [64, 128]}"#),
            GroundingRawPair(first: 64, second: 128)
        )
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPair(in: #"{"x": 310, "y": 420}"#),
            GroundingRawPair(first: 310, second: 420)
        )
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPair(in: #"{"y": 420, "x": 310}"#),
            GroundingRawPair(first: 310, second: 420)
        )
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPair(in: #"Click here [POINT:700,150:save]"#),
            GroundingRawPair(first: 700, second: 150)
        )
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPair(in: #"[POINT x="736" y="45"]"#),
            GroundingRawPair(first: 736, second: 45)
        )

        // Thinking prefix followed by real closed output fires.
        XCTAssertTrue(
            GroundingEarlyStopParser.shouldAbortSingleTargetStream(
                #"<think>maybe [10,20]</think>{"point_2d": [500, 250]}"#
            )
        )

        // Explicit none markers fire single-target abort without producing coordinates.
        XCTAssertTrue(GroundingEarlyStopParser.isExplicitNone(in: "[POINT:none]"))
        XCTAssertTrue(GroundingEarlyStopParser.isExplicitNone(in: "[point: NONE]"))
        XCTAssertTrue(GroundingEarlyStopParser.isExplicitNone(in: #"{"point_2d": null}"#))
        XCTAssertTrue(GroundingEarlyStopParser.isExplicitNone(in: #"{"point": null}"#))
        XCTAssertFalse(GroundingEarlyStopParser.isExplicitNone(in: #"<think>{"point_2d": null}</think>"#))
        XCTAssertTrue(GroundingEarlyStopParser.shouldAbortSingleTargetStream("[POINT:none]"))
        XCTAssertNil(GroundingEarlyStopParser.parseFallbackPair(in: "[POINT:none]"))

        // Batch ordering and count threshold.
        let batchTwo = #"[{"point_2d": [100, 200]}, {"point_2d": [300, 400]}"#
        XCTAssertFalse(GroundingEarlyStopParser.shouldAbortBatchStream(batchTwo, expectedCount: 3))
        let batchThree = batchTwo + #", {"point_2d": [500, 600]}"#
        XCTAssertTrue(GroundingEarlyStopParser.shouldAbortBatchStream(batchThree, expectedCount: 3))
        XCTAssertEqual(
            GroundingEarlyStopParser.parseStrictLabelledPairs(in: batchThree),
            [
                GroundingRawPair(first: 100, second: 200),
                GroundingRawPair(first: 300, second: 400),
                GroundingRawPair(first: 500, second: 600),
            ]
        )
    }

    // MARK: - 3. OpenAICompatClient.streamChatEarlyAbort

    func testStreamChatEarlyAbortStopsImmediatelyBeforeTrailingJunk() async throws {
        GroundingStubURLProtocol.setHandler { _, _ in
            .sse(
                chunks: [
                    Self.sseLine(content: #"{"point_2d": "#),
                    Self.sseLine(content: "[500, 250]"),
                ],
                delayedTrailingChunk: Self.sseLine(content: #", "trailing": "junk"}"#) + "data: [DONE]\n\n",
                delaySeconds: 2.0
            )
        }

        let client = makeStubbedClient()
        let request = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "holo1.5-7b",
            messages: [.user("Locate Save", images: [dummyJPEG])],
            thinkingLevel: .off,
            temperature: 0.0,
            maxTokens: 96
        )

        var receivedTokens: [String] = []
        let start = Date()
        let result = try await client.streamChatEarlyAbort(
            request,
            shouldAbort: { accumulated in
                GroundingEarlyStopParser.shouldAbortSingleTargetStream(accumulated)
            },
            onToken: { token in
                receivedTokens.append(token)
            }
        )
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertTrue(result.abortedEarly)
        XCTAssertEqual(result.text, #"{"point_2d": [500, 250]"#)
        XCTAssertEqual(receivedTokens, [#"{"point_2d": "#, "[500, 250]"])
        XCTAssertLessThan(elapsed, 1.5, "Expected early abort without waiting for delayed trailing SSE chunk")
    }

    func testStreamChatEarlyAbortCompletesNormallyWhenPredicateNeverFires() async throws {
        GroundingStubURLProtocol.setHandler { _, _ in
            .sse(chunks: [
                Self.sseLine(content: "No button "),
                Self.sseLine(content: "visible"),
                "data: [DONE]\n\n",
            ])
        }

        let client = makeStubbedClient()
        let request = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "holo1.5-7b",
            messages: [.user("Locate Missing")]
        )

        let result = try await client.streamChatEarlyAbort(
            request,
            shouldAbort: { GroundingEarlyStopParser.shouldAbortSingleTargetStream($0) }
        )

        XCTAssertFalse(result.abortedEarly)
        XCTAssertEqual(result.text, "No button visible")
    }

    func testStreamChatEarlyAbortRespectsExternalCancellationAndSecurityChecks() async throws {
        let blockedClient = makeStubbedClient(baseURL: URL(string: "http://127.0.0.1:3773/v1")!)
        do {
            _ = try await blockedClient.streamChatEarlyAbort(
                InferenceChatRequest(backend: .studioBroker, modelId: "x", messages: [.user("hi")]),
                shouldAbort: { _ in false }
            )
            XCTFail("Expected securityViolation for blocked port 3773")
        } catch let error as InferenceError {
            guard case .securityViolation = error else {
                return XCTFail("Expected securityViolation, got \(error)")
            }
        }

        GroundingStubURLProtocol.setHandler { _, _ in
            .sse(
                chunks: [Self.sseLine(content: "thinking...")],
                delayedTrailingChunk: Self.sseLine(content: "done") + "data: [DONE]\n\n",
                delaySeconds: 2.0
            )
        }

        let client = makeStubbedClient()
        let task = Task {
            try await client.streamChatEarlyAbort(
                InferenceChatRequest(backend: .studioBroker, modelId: "holo1.5-7b", messages: [.user("hi")]),
                shouldAbort: { _ in false }
            )
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()

        do {
            _ = try await task.value
            XCTFail("Expected InferenceError.cancelled")
        } catch let error as InferenceError {
            XCTAssertEqual(error, .cancelled)
        }
    }

    // MARK: - 4. VisualGroundingRunner.locateMany

    func testLocateManyResolvesThreeTargetsInSingleHTTPRequest() async throws {
        GroundingStubURLProtocol.setHandler { _, _ in
            .sse(
                chunks: [
                    Self.sseLine(content: #"[{"point_2d": [100, 200]}, "#),
                    Self.sseLine(content: #"{"point_2d": [500, 500]}, "#),
                    Self.sseLine(content: #"{"point_2d": [900, 800]}]"#),
                ],
                delayedTrailingChunk: Self.sseLine(content: " trailing junk") + "data: [DONE]\n\n",
                delaySeconds: 2.0
            )
        }

        let runner = VisualGroundingRunner(client: makeStubbedClient())
        let results = try await runner.locateMany(
            modelId: "holo1.5-7b",
            imageJPEG: dummyJPEG,
            imageWidth: 1000,
            imageHeight: 1000,
            descriptions: ["File", "Save", "Close"]
        )

        XCTAssertEqual(GroundingStubURLProtocol.requestCount, 1)
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results.map(\.pixelPoint), [
            CGPoint(x: 100, y: 200),
            CGPoint(x: 500, y: 500),
            CGPoint(x: 900, y: 800),
        ])
        XCTAssertTrue(results.allSatisfy { !$0.usedBatchFallback })
        XCTAssertTrue(results.allSatisfy { $0.abortedEarly })
    }

    func testLocateManyFallsBackSequentiallyWhenBatchReturnsTooFewPairs() async throws {
        GroundingStubURLProtocol.setHandler { _, callIndex in
            switch callIndex {
            case 1:
                // Batch response returns only 2 pairs for 3 requested targets.
                return .sse(chunks: [
                    Self.sseLine(content: #"[{"point_2d": [100, 200]}, {"point_2d": [300, 400]}]"#),
                    "data: [DONE]\n\n",
                ])
            case 2:
                return .sse(chunks: [Self.sseLine(content: #"{"point_2d": [110, 210]}"#)])
            case 3:
                return .sse(chunks: [Self.sseLine(content: #"{"point_2d": [310, 410]}"#)])
            default:
                return .sse(chunks: [Self.sseLine(content: #"{"point_2d": [510, 610]}"#)])
            }
        }

        let runner = VisualGroundingRunner(client: makeStubbedClient())
        let results = try await runner.locateMany(
            modelId: "holo1.5-7b",
            imageJPEG: dummyJPEG,
            imageWidth: 1000,
            imageHeight: 1000,
            descriptions: ["File", "Save", "Close"]
        )

        XCTAssertEqual(GroundingStubURLProtocol.requestCount, 4, "Expected 1 batch + 3 sequential requests")
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results.map(\.pixelPoint), [
            CGPoint(x: 110, y: 210),
            CGPoint(x: 310, y: 410),
            CGPoint(x: 510, y: 610),
        ])
        XCTAssertTrue(results.allSatisfy { $0.usedBatchFallback })
    }

    func testLocateManyFallsBackSequentiallyWhenBatchHasOutOfBoundsCoordinate() async throws {
        GroundingStubURLProtocol.setHandler { _, callIndex in
            switch callIndex {
            case 1:
                // 3rd coordinate (1000) is out of bounds for 0..<imageWidth in norm1000.
                return .sse(chunks: [
                    Self.sseLine(content: #"[{"point_2d": [100, 200]}, {"point_2d": [300, 400]}, {"point_2d": [1000, 500]}]"#),
                    "data: [DONE]\n\n",
                ])
            case 2:
                return .sse(chunks: [Self.sseLine(content: #"{"point_2d": [150, 250]}"#)])
            case 3:
                return .sse(chunks: [Self.sseLine(content: #"{"point_2d": [350, 450]}"#)])
            default:
                return .sse(chunks: [Self.sseLine(content: #"{"point_2d": [750, 850]}"#)])
            }
        }

        let runner = VisualGroundingRunner(client: makeStubbedClient())
        let results = try await runner.locateMany(
            modelId: "holo1.5-7b",
            imageJPEG: dummyJPEG,
            imageWidth: 1000,
            imageHeight: 1000,
            descriptions: ["File", "Save", "Close"]
        )

        XCTAssertEqual(GroundingStubURLProtocol.requestCount, 4, "Expected 1 batch + 3 sequential requests")
        XCTAssertEqual(results.count, 3)
        XCTAssertEqual(results.map(\.pixelPoint), [
            CGPoint(x: 150, y: 250),
            CGPoint(x: 350, y: 450),
            CGPoint(x: 750, y: 850),
        ])
        XCTAssertTrue(results.allSatisfy { $0.usedBatchFallback })
    }
}
