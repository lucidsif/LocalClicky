import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class ReviewFindingsRegressionTests: XCTestCase {

    // MARK: - RiskGate

    func testRiskGateBlocksDotAppPathsAndBundleIDsPassedAsName() {
        let baseCtx = StepContext(taskText: "open app", taskApp: "Notes", frontAppName: "Notes",
                                  frontBundleID: "com.apple.Notes", targetRole: "AXButton", targetLabel: "OK")
        for blockedName in [
            "Terminal.app",
            "/Applications/Utilities/Terminal.app",
            "/Applications/Utilities/Terminal.app/",
            "com.apple.Terminal",
            "System Settings.app",
            "/System/Applications/System Settings.app",
            "com.apple.keychainaccess",
        ] {
            if case .refuse = RiskGate.judge(.openApp(name: blockedName), baseCtx) {
                // expected
            } else {
                XCTFail("Expected openApp(\(blockedName)) to be refused")
            }
            let frontCtx = StepContext(taskText: "click", taskApp: "Notes", frontAppName: blockedName,
                                       frontBundleID: "", targetRole: "AXButton", targetLabel: "OK")
            if case .refuse = RiskGate.judge(.click(x: 1, y: 1, label: "OK"), frontCtx) {
                // expected
            } else {
                XCTFail("Expected click on frontApp(\(blockedName)) to be refused")
            }
        }
    }

    func testRiskGateAllowsBrowserClickWhenTaskHostIsNil() {
        let ctx = StepContext(
            taskText: "click the button on this page",
            taskApp: "Google Chrome",
            frontAppName: "Google Chrome",
            frontBundleID: "com.google.Chrome",
            targetRole: "AXButton",
            targetLabel: "Next",
            pageHost: "example.com",
            taskHost: nil,
            isFirstActionInApp: false
        )
        XCTAssertEqual(RiskGate.judge(.click(x: 10, y: 10, label: "Next"), ctx), .allow)
    }

    // MARK: - SendGuard

    func testSendGuardCatchesQualifiedSendPhrasesWithoutFalsePositives() {
        for phrase in [
            "click the red send button",
            "click the little blue send button",
            "click the compose send button",
            "press the big green send button",
            "tap my gmail send button",
        ] {
            XCTAssertTrue(SendGuard.clickTargetsSend(phrase), phrase)
        }
        for safePhrase in [
            "click the compose button and send me the link",
            "click the link to send email",
            "click the sender profile",
            "press the send-off party button",
        ] {
            XCTAssertFalse(SendGuard.clickTargetsSend(safePhrase), safePhrase)
        }
    }

    // MARK: - LocalModels

    func testResolveOllamaBaseURLRejectsBlockedControlPlanePorts() {
        let fallback = URL(string: "http://127.0.0.1:11434")!
        XCTAssertEqual(LocalModels.resolveOllamaBaseURL(env: "http://127.0.0.1:3773", standard: nil, suite: nil), fallback)
        XCTAssertEqual(LocalModels.resolveOllamaBaseURL(env: nil, standard: "http://localhost:3774", suite: nil), fallback)
        XCTAssertEqual(LocalModels.resolveOllamaBaseURL(env: nil, standard: nil, suite: "http://[::1]:3773"), fallback)
    }

    // MARK: - ActionAdapter

    func testScrollRejectsNonFiniteAndClampsHugeValuesWithoutTrapping() {
        for bad in [
            #"{"name":"computer_use","arguments":{"action":"scroll","pixels":"Infinity"}}"#,
            #"{"name":"computer_use","arguments":{"action":"scroll","pixels":"NaN"}}"#,
            #"{"action":"scroll","direction":"down","amount":"Infinity"}"#,
            #"{"action":"scroll","direction":"down","amount":0}"#,
        ] {
            guard case .failure(.malformed) = ActionAdapter.parse(bad) else {
                return XCTFail("Expected malformed for \(bad)")
            }
        }

        XCTAssertEqual(
            ActionAdapter.parse(#"{"name":"computer_use","arguments":{"action":"scroll","pixels":"1e30"}}"#),
            .success(.scroll(direction: .up, amount: ActionAdapter.maxScrollAmount))
        )
        XCTAssertEqual(
            ActionAdapter.parse(#"{"name":"computer_use","arguments":{"action":"scroll","pixels":-1e30}}"#),
            .success(.scroll(direction: .down, amount: ActionAdapter.maxScrollAmount))
        )
        XCTAssertEqual(
            ActionAdapter.parse(#"{"action":"scroll","direction":"down","amount":1e30}"#),
            .success(.scroll(direction: .down, amount: ActionAdapter.maxScrollAmount))
        )
    }

    func testWithoutThinkingStripsThinkBlocksPrecededByText() {
        let reply = #"Here is my reasoning: <think>try {"action":"click","x":1,"y":1}</think>{"action":"done","summary":"finished"}"#
        XCTAssertEqual(ActionAdapter.parse(reply), .success(.done(summary: "finished")))

        let unclosedTrailing = #"{"action":"wait","seconds":2} <think>trailing {"action":"click","x":1,"y":1}"#
        XCTAssertEqual(ActionAdapter.parse(unclosedTrailing), .success(.wait(seconds: 2)))
    }

    // MARK: - AgentLoop

    @MainActor
    func testBackgroundOpenDoesNotBindPreviousFrontAppWhenFrontAppUnchanged() async {
        final class BackgroundWorld: AgentWorld {
            var frontApp = ("Finder", "com.apple.finder")
            var replies = [
                #"{"action":"open_app","name":"Notes"}"#,
                #"{"action":"click","x":10,"y":10,"label":"Open"}"#,
                #"{"action":"done","summary":"ok"}"#,
            ]
            var calls = 0
            var cards: [AgentCard] = []

            func observe() async -> Observation {
                Observation(jpeg: Data([1]), pixelWidth: 100, pixelHeight: 100,
                            frontAppName: frontApp.0, frontBundleID: frontApp.1)
            }
            func askModel(system: String, history: [String], observation: Observation) async -> String {
                let r = replies[min(calls, replies.count - 1)]
                calls += 1
                return r
            }
            func target(for action: AgentAction) async -> AgentTarget? {
                AgentTarget(role: "AXButton", label: "Open", frame: CGRect(x: 0, y: 0, width: 20, height: 20))
            }
            func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect { .confirmed }
            func readBack(_ target: AgentTarget) async -> AgentTarget? { target }
            func consent(card: AgentCard) async -> ConsentAnswer? {
                cards.append(card)
                return .yes
            }
            func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool { false }
            func announce(_ line: String, kind: AnnouncementKind) async {}
            func interrupted() -> Bool { false }
            func now() -> Double { 0 }
            func record(_ record: StepRecord) {}
        }

        let world = BackgroundWorld()
        let end = await AgentLoop(world: world, caps: .drive, model: "test").run(task: "open notes", foreground: false)
        XCTAssertEqual(end, .done("ok"))
        // Card 1: open_app ("that opens another app."); Card 2: click in Finder MUST still ask ("first action in this app"),
        // because background open_app did not switch away from Finder!
        XCTAssertEqual(world.cards.count, 2)
        XCTAssertTrue(world.cards[1].text.contains("first action in this app"), world.cards[1].text)
    }

    // MARK: - OllamaClient

    func testOllamaVisionUnsupportedErrorBodyDetection() {
        XCTAssertTrue(OllamaClient.isVisionUnsupportedErrorBody("this model does not support vision"))
        XCTAssertTrue(OllamaClient.isVisionUnsupportedErrorBody("Model does not support image input"))
        XCTAssertTrue(OllamaClient.isVisionUnsupportedErrorBody("missing vision projector"))
        XCTAssertFalse(OllamaClient.isVisionUnsupportedErrorBody("vision model failed to load: out of memory"))
        XCTAssertFalse(OllamaClient.isVisionUnsupportedErrorBody("this model does not support tools"))
    }

    // MARK: - DraftWriter & DraftRun

    func testDraftWriterClassifyMapsInferenceErrors() {
        XCTAssertEqual(DraftWriter.classify(InferenceError.cancelled), .cancelled)
        XCTAssertEqual(DraftWriter.classify(InferenceError.providerNotReady(.studioBroker, "offline")), .studioOff)
        XCTAssertEqual(DraftWriter.classify(InferenceError.transportFailure("studio connection is off")), .studioOff)
        XCTAssertEqual(DraftWriter.classify(InferenceError.providerNotReady(.ollama, "down")), .failed)
    }

    func testDraftWriterCleanHandlesSingleLineFencedOutput() {
        XCTAssertEqual(DraftWriter.clean(modelOutput: "```Hi Bob.```"), "Hi Bob.")
        XCTAssertEqual(DraftWriter.clean(modelOutput: "```markdown\nHi Bob.\n```"), "Hi Bob.")
    }

    @MainActor
    func testDraftRunReplyWithEmptyGistOpensReplyWithoutCallingFillBody() async {
        @MainActor
        final class EmptyReplyWorld: DraftRunWorld {
            var filledCalled = false
            var opened: [ComposeTarget.Opening] = []
            func show(_ state: DraftRunState, line: String) async {}
            func say(_ line: String) async {}
            func makeGenerator() -> DraftWriter.Generate { { _, _ in "" } }
            func open(_ opening: ComposeTarget.Opening) async -> Bool { opened.append(opening); return true }
            func isStopRequested() -> Bool { false }
            func now() -> Double { 0 }
            func finished(_ summary: DraftRunSummary) {}
            func beginPageAccess(service: EmailService) async {}
            func awaitPage(service: EmailService, seconds: Double) async -> PageGate.Result {
                PageGate.Result(readable: true, milliseconds: 100)
            }
            func composeBodies(service: EmailService, seconds: Double) async -> [ComposeBodyRef] {
                [ComposeBodyRef(index: 0, isEmpty: true)]
            }
            func fillBody(_ body: ComposeBodyRef, text: String, appending: Bool, service: EmailService) async -> Bool {
                filledCalled = true
                return false
            }
            func openMessage(from person: Recipient, service: EmailService, seconds: Double) async -> Bool { true }
            func readThread(service: EmailService) async -> ThreadReading {
                ThreadReading(items: [.text("Bob"), .button("Reply")], hasReplyButton: true)
            }
            func pressReply(service: EmailService) async -> Bool { true }
        }

        let world = EmptyReplyWorld()
        let request = EmailDraftPlanner.request(from: "draft a reply to bob in my gmail")!
        let state = await DraftRunDriver(request: request, world: world).run()
        guard case .ready(let ready) = state else { return XCTFail("Expected ready, got \(state)") }
        XCTAssertEqual(ready.fill, .filledReply)
        XCTAssertNil(ready.degradation)
        XCTAssertFalse(world.filledCalled)
        XCTAssertEqual(world.opened.count, 1)
    }

    // MARK: - MediaRunDriver

    @MainActor
    func testMediaRunDriverDirectPathOffDomainDuringVerifyHandsOff() async {
        @MainActor
        final class DirectOffDomainWorld: MediaRunWorld {
            var clock = 0.0
            var calls = 0
            func directResults(query: String) async -> [DirectResult] {
                [DirectResult(videoID: "abc123abcde", title: "Lucid Dreams")]
            }
            func directSearchFinished(chosen: DirectResult?, stoppedDuringLookup: Bool) {}
            func openWatchPage(_ url: String) async -> Bool { true }
            func browserIsRunning() -> Bool { true }
            func openSearchPage(_ url: String) async -> Bool { false }
            func pageURL() async -> String? {
                calls += 1
                return calls == 1 ? "https://www.youtube.com/watch?v=abc123abcde" : "https://example.com/redirect"
            }
            func openFailed(waitedSeconds: Double) {}
            func links() async -> [LinkCandidate] { [] }
            func buttonLabels() async -> [String] { ["Play (k)"] }
            func press(_ link: LinkCandidate) async -> ActionEffect? { nil }
            func pressButton(at index: Int) async -> ActionEffect { .unverifiable }
            func askConsent(_ link: LinkCandidate, timeout: Double) async -> MediaRunEvent { .consentYes }
            func show(_ state: MediaRunState, line: String) async {}
            func pendingInterrupt() -> MediaRunEvent? { nil }
            func sleep(seconds: Double) async { clock += seconds }
            func now() -> Double { clock }
            func record(_ record: StepRecord) {}
        }

        let request = MediaRequest(query: "lucid dreams",
                                   searchURL: "https://www.youtube.com/results?search_query=lucid+dreams",
                                   domainLock: "youtube.com")
        let final = await MediaRunDriver(request: request, world: DirectOffDomainWorld()).run()
        XCTAssertEqual(final, .handoff(.offDomain))
    }

    // MARK: - SpeechMarkSchedulerBox

    func testSpeechMarkSchedulerBoxIsHoldingUnderLock() {
        let box = SpeechMarkSchedulerBox<String>(holdsBoundMarks: true)
        XCTAssertTrue(box.isHolding)
        let group = DispatchGroup()
        for _ in 0..<50 {
            DispatchQueue.global().async(group: group) {
                box.markClosed("m")
                _ = box.isHolding
                _ = box.release()
            }
        }
        group.wait()
    }

    // MARK: - InferenceProvider (ModelProfile & ModelProfileStore)

    func testModelProfileBackendScopedSlugAndStoreCollisionAndCorruptProtection() throws {
        XCTAssertEqual(ModelProfile.makeSlugId(from: "Fast Chat"), "profile:fast-chat")
        XCTAssertEqual(ModelProfile.makeSlugId(from: "Fast Chat", backend: .piT3), "profile:pi-t3:fast-chat")
        XCTAssertEqual(ModelProfile.makeSlugId(from: "Fast Chat", backend: .studioBroker), "profile:studio-broker:fast-chat")

        let baseTemp = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        let dir = URL(fileURLWithPath: baseTemp, isDirectory: true)
            .appendingPathComponent("ReviewRegression-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let fileURL = dir.appendingPathComponent("profiles.json")

        let store = ModelProfileStore(storageURL: fileURL)
        let p1 = ModelProfile(name: "Shared", backend: .piT3, baseModelId: "m1", roles: [.chat], supportsVision: false)
        let p2 = ModelProfile(name: "Shared", backend: .studioBroker, baseModelId: "m2", roles: [.chat], supportsVision: false)
        try store.upsert(p1)
        try store.upsert(p2)

        let loaded = store.load()
        XCTAssertEqual(loaded.count, 2, "Cross-backend profiles with same display name must not overwrite each other")
        XCTAssertTrue(loaded.contains { $0.backend == .piT3 && $0.baseModelId == "m1" })
        XCTAssertTrue(loaded.contains { $0.backend == .studioBroker && $0.baseModelId == "m2" })

        // Corrupt JSON must throw from loadStrict/upsert/delete without wiping the file on disk.
        let corrupt = Data("{not valid json".utf8)
        try corrupt.write(to: fileURL)
        XCTAssertThrowsError(try store.loadStrict())
        XCTAssertThrowsError(try store.upsert(p1))
        XCTAssertThrowsError(try store.delete(id: p1.id))
        XCTAssertEqual(try Data(contentsOf: fileURL), corrupt)
    }

    // MARK: - WebReachTool & BrowserCommandPlanner

    func testWebReachToolPercentEncodingAndWeatherLocationPunctuation() {
        let search = WebReachTool.searchURL(for: "C++ & Rust = #1 2026")?.absoluteString ?? ""
        XCTAssertTrue(search.contains("q=C%2B%2B%20%26%20Rust%20%3D%20%231%202026&df=y"), search)

        let fallback = WebReachTool.fallbackSearchURL(for: "a&b=c+d#e 2026")?.absoluteString ?? ""
        XCTAssertTrue(fallback.contains("q=a%26b%3Dc%2Bd%23e%202026"), fallback)

        XCTAssertEqual(WebReachTool.weatherLocation(in: "what's the weather in Chicago today?"), "chicago")
        XCTAssertEqual(WebReachTool.weatherLocation(in: "what is the weather in Austin right now!"), "austin")
    }

    func testBrowserCommandPlannerPercentEncodingAndExplicitURLPunctuation() {
        let searchPlan = BrowserCommandPlanner.plan(for: "search for C++ & Swift = #1")
        XCTAssertEqual(searchPlan.actions.first?.url, "https://www.google.com/search?q=c%2B%2B%20%26%20swift%20%3D%20%231")

        XCTAssertEqual(BrowserCommandPlanner.explicitURL(in: "go to github.com."), "https://github.com")
        XCTAssertEqual(BrowserCommandPlanner.explicitURL(in: "open https://example.com/docs!"), "https://example.com/docs")
    }

    // MARK: - AutotuneBridge

    func testAutotuneBridgeUsesExactModelMatchingAndHandlesLargeOutputWithoutDeadlock() {
        let picked = AutotuneBridge.parseRecommendedModel(
            from: "Top recommendation: qwen2.5:7b",
            installed: ["qwen2.5:0.5b", "qwen2.5-coder:32b"]
        )
        // Must not treat "qwen2.5:0.5b" as a match for "qwen2.5:7b" via prefix!
        XCTAssertEqual(picked, "qwen2.5:7b")

        let matched = AutotuneBridge.parseRecommendedModel(
            from: "Top recommendation: llama3.2:3b",
            installed: ["qwen2.5:0.5b", "llama3.2:3b"]
        )
        XCTAssertEqual(matched, "llama3.2:3b")

        // Generate > 100 KB on stdout AND stderr to verify no 64 KB pipe deadlock.
        let out = AutotuneBridge.runCapturing(
            "/bin/sh",
            ["-c", "head -c 100000 /dev/zero | tr '\\0' 'A'; head -c 100000 /dev/zero | tr '\\0' 'B' >&2"],
            timeout: 5
        )
        XCTAssertEqual(out?.count, 100_000)
    }

    // MARK: - ConversationRouter, DrawingRouting, EmailDraftPlanner, PointingTag

    func testConversationRouterWordBoundariesForTabAndDrive() {
        let ctx = ConversationRouter.Context(visionModeSelected: false, screenAvailable: false,
                                             previousTurnUsedScreen: false, hasConversationHistory: false)
        XCTAssertNotEqual(ConversationRouter.route(transcript: "open the table", context: ctx), .browserCommand)
        XCTAssertNotEqual(ConversationRouter.route(transcript: "open the driver settings", context: ctx), .browserCommand)
        XCTAssertEqual(ConversationRouter.route(transcript: "open a new tab", context: ctx), .browserCommand)
        XCTAssertEqual(ConversationRouter.route(transcript: "open google drive", context: ctx), .browserCommand)
    }

    func testDrawingRoutingDoesNotStealActionRoutesWithClearMarks() {
        let ctx = ConversationRouter.Context(visionModeSelected: true, screenAvailable: true,
                                             previousTurnUsedScreen: false, hasConversationHistory: false)
        XCTAssertEqual(
            DrawingRouting.route(transcript: "draft an email to bob saying clear that", context: ctx,
                                 hasUsableInk: false, drawingEnabled: true),
            .draftEmail
        )
        XCTAssertEqual(
            DrawingRouting.route(transcript: "clear that", context: ctx,
                                 hasUsableInk: false, drawingEnabled: true),
            .clearMarks
        )
    }

    func testEmailDraftPlannerDoesNotParseSpelledAddressInsideSayingGist() {
        let req = EmailDraftPlanner.request(from: "draft an email to bob saying email alice at example dot com tomorrow")
        XCTAssertEqual(req?.recipient, .nameOnly("bob"))
        XCTAssertEqual(req?.gist, "email alice at example dot com tomorrow")
    }

    func testPointingTagAllowsShortNumericLabels() {
        let t1 = PointingTagParser.parse(from: "click 7 [POINT:100,200:7]")
        XCTAssertEqual(t1.centerInImagePixels, CGPoint(x: 100, y: 200))
        XCTAssertEqual(t1.label, "7")

        let t2 = PointingTagParser.parse(from: "error page [POINT:300,400:404:screen2]")
        XCTAssertEqual(t2.centerInImagePixels, CGPoint(x: 300, y: 400))
        XCTAssertEqual(t2.label, "404")
        XCTAssertEqual(t2.screenNumber, 2)
    }
}
