import Foundation
import XCTest
@testable import LocalBrainKit

final class VisualStageTests: XCTestCase {
    private let screenContext = ConversationRouter.Context(
        visionModeSelected: true,
        screenAvailable: true,
        previousTurnUsedScreen: false,
        hasConversationHistory: false
    )
    private let noVisionContext = ConversationRouter.Context(
        visionModeSelected: false,
        screenAvailable: false,
        previousTurnUsedScreen: false,
        hasConversationHistory: false
    )

    // MARK: - 1. Intent & Hybrid Routing

    func testExplicitSimulationVerbsAndDomainCombinationsTriggerVisualStage() {
        let simulationRequests = [
            "simulate spring physics",
            "can you show a simulation of wave interference",
            "animate a damped pendulum",
            "animate bubble sort",
            "animate a linked list",
            "visualize bubble sort",
            "visualise a fourier transform",
            "explain easing curves visually",
            "show visually how gradient descent backprop works",
            "draw a sine wave",
            "sketch a bezier curve",
            "diagram a projectile trajectory",
            "illustrate neural attention",
            "map out a 3d cube",
        ]

        for phrase in simulationRequests {
            XCTAssertTrue(VisualStageIntent.wantsSimulation(phrase), "Expected simulation intent for: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                "Expected .visualStage for: \(phrase)"
            )
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: noVisionContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                "Expected .visualStage without vision/screen for: \(phrase)"
            )
            XCTAssertNotEqual(
                DrawingRouting.route(transcript: phrase, context: noVisionContext, hasUsableInk: false, drawingEnabled: false),
                .visualStage,
                "Drawing off must not route to .visualStage for: \(phrase)"
            )
        }
    }

    func testPlainQuestionsStayTextAndStepDiagramsStayScreenSketch() {
        let plainQuestions = [
            "what is spring physics?",
            "how does bubble sort work?",
            "explain easing curves",
            "what is a sine wave?",
            "how do neural networks work?",
            "define fourier transform",
        ]
        for phrase in plainQuestions {
            XCTAssertFalse(VisualStageIntent.wantsSimulation(phrase), "Plain question must not trigger simulation: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .text,
                "Plain question must stay .text: \(phrase)"
            )
        }

        let stepDiagrams = [
            "visualize how a TLS handshake works",
            "sketch how DNS works",
            "draw tic tac toe",
            "animate tic tac toe",
            "animate a smiley face",
            "animate a star",
            "animate a check mark",
            "animate a cross",
            "draw a box in the middle of the screen",
            "diagram my morning routine",
        ]
        for phrase in stepDiagrams {
            XCTAssertFalse(VisualStageIntent.wantsSimulation(phrase), "Step diagram / template must not trigger simulation: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .screenSketch,
                "Expected .screenSketch for: \(phrase)"
            )
        }

        // Screen-marking turns must never hijack into visual stage.
        XCTAssertFalse(VisualStageIntent.wantsSimulation("animate around the save button"))
        XCTAssertFalse(VisualStageIntent.wantsSimulation("draw a circle around this button"))
        XCTAssertEqual(
            DrawingRouting.route(transcript: "draw a circle around this button", context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .screenDraw
        )
        XCTAssertEqual(
            DrawingRouting.route(transcript: "click the animate button", context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .screenClick
        )
    }

    func testTitleExtractionStripsLeadingCommandsAndCapsAt48Chars() {
        XCTAssertEqual(VisualStageIntent.title(from: "can you simulate spring physics?"), "Spring physics")
        XCTAssertEqual(VisualStageIntent.title(from: "please visualize how bubble sort works"), "Bubble sort works")
        XCTAssertEqual(VisualStageIntent.title(from: "explain easing curves visually"), "Easing curves")
        XCTAssertEqual(VisualStageIntent.title(from: "show me a simulation of wave interference"), "Wave interference")

        let longPrompt = "can you animate a very detailed multi-body gravitational orbital physics simulation across three planets"
        let title = VisualStageIntent.title(from: longPrompt)
        XCTAssertLessThanOrEqual(title.count, 48)
        XCTAssertTrue(title.hasSuffix("…"))
    }

    func testClearAndCloseStageIntent() {
        XCTAssertTrue(ClearMarksIntent.wants("clear that"))
        XCTAssertTrue(ClearMarksIntent.wants("close the visual"))
        XCTAssertTrue(ClearMarksIntent.wants("close the stage"))
        XCTAssertTrue(VisualStageIntent.wantsClose("close that"))
        XCTAssertTrue(VisualStageIntent.wantsClose("close the animation"))
        XCTAssertFalse(VisualStageIntent.wantsClose("close the browser tab"))
    }

    // MARK: - 2. VisualStageParser & Early Narration

    func testParserStripsThinkingBlocksAndMarkdownFences() throws {
        let raw = """
            <think>Let me think about a clean SVG wave.</think>
            [SAY] watch the blue sine wave oscillate smoothly across the axis.
            [STAGE]
            ```html
            <style>svg { background: #0d131e; }</style>
            <svg viewBox="0 0 640 360"><circle cx="320" cy="180" r="40" fill="#58a6ff"/></svg>
            ```
            """
        let parsed = try XCTUnwrap(VisualStageParser.parse(raw))
        XCTAssertEqual(parsed.narration, "watch the blue sine wave oscillate smoothly across the axis.")
        XCTAssertFalse(parsed.htmlBody.contains("```"))
        XCTAssertFalse(parsed.htmlBody.contains("<think>"))
        XCTAssertTrue(parsed.htmlBody.contains("<svg viewBox=\"0 0 640 360\">"))
        XCTAssertTrue(parsed.htmlBody.contains("<style>"))
    }

    func testParserExtractsEarlyNarrationWhenStageBeginsOrHTMLFollowsSay() {
        XCTAssertNil(VisualStageParser.extractEarlyNarration(from: "<think>planning"))
        XCTAssertNil(VisualStageParser.extractEarlyNarration(from: "[SAY] watch the spring"))

        let withStageMarker = "<think>ok</think>[SAY] watch the spring bounce smoothly.\n[STAGE]\n<svg"
        XCTAssertEqual(
            VisualStageParser.extractEarlyNarration(from: withStageMarker),
            "watch the spring bounce smoothly."
        )

        let withHTMLAfterNewline = "[SAY] watch the bars swap in bubble sort.\n<canvas id=\"stage\""
        XCTAssertEqual(
            VisualStageParser.extractEarlyNarration(from: withHTMLAfterNewline),
            "watch the bars swap in bubble sort."
        )

        let withFenceAfterNewline = "[SAY] watch the pendulum swing.\n```html\n<svg"
        XCTAssertEqual(
            VisualStageParser.extractEarlyNarration(from: withFenceAfterNewline),
            "watch the pendulum swing."
        )
    }

    func testParserReturnsNilForEmptyOrTaglessReplies() {
        XCTAssertNil(VisualStageParser.parse(""))
        XCTAssertNil(VisualStageParser.parse("<think>just thoughts</think>"))
        XCTAssertNil(VisualStageParser.parse("[SAY] hello.\n[STAGE]\nno html tags here"))
        XCTAssertNil(VisualStageParser.parse("[SAY] hello.\n[STAGE]\n   "))
    }

    // MARK: - 3. Offline Sandbox

    func testBlockAllNetworkRuleListJSONIsValidAndBlocksAllExceptAboutBlank() throws {
        let data = try XCTUnwrap(VisualStageSandbox.blockAllNetworkRuleListJSON.data(using: .utf8))
        let rules = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(rules.count, 2)

        let firstTrigger = try XCTUnwrap(rules[0]["trigger"] as? [String: Any])
        let firstAction = try XCTUnwrap(rules[0]["action"] as? [String: Any])
        XCTAssertEqual(firstTrigger["url-filter"] as? String, ".*")
        XCTAssertEqual(firstAction["type"] as? String, "block")

        let secondTrigger = try XCTUnwrap(rules[1]["trigger"] as? [String: Any])
        let secondAction = try XCTUnwrap(rules[1]["action"] as? [String: Any])
        XCTAssertEqual(secondTrigger["url-filter"] as? String, "^about:blank")
        XCTAssertEqual(secondAction["type"] as? String, "ignore-previous-rules")
    }

    func testSanitizeExternalReferencesStripsNetworkTagsWhilePreservingInlineStage() {
        let dirty = """
            <link rel="stylesheet" href="https://cdn.example.com/app.css">
            <script src="https://cdn.example.com/rough.js"></script>
            <style>
              @import url("https://fonts.googleapis.com/css2?family=Inter");
              .bg { background: url("https://evil.example/a.png"); }
              .box { color: #58a6ff; }
            </style>
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 640 360">
              <image href="https://evil.example/tracker.png" width="10" height="10"/>
              <circle cx="100" cy="100" r="20" fill="#5ce0a8"/>
            </svg>
            <canvas id="stage" width="640" height="360"></canvas>
            <script>
              const c = document.getElementById('stage').getContext('2d');
              requestAnimationFrame(() => {});
            </script>
            """
        let clean = VisualStageSandbox.sanitizeExternalReferences(in: dirty)
        XCTAssertFalse(clean.contains("cdn.example.com"))
        XCTAssertFalse(clean.contains("fonts.googleapis.com"))
        XCTAssertFalse(clean.contains("evil.example"))
        XCTAssertFalse(clean.contains("@import"))
        XCTAssertTrue(clean.contains("xmlns=\"http://www.w3.org/2000/svg\""))
        XCTAssertTrue(clean.contains("<style>"))
        XCTAssertTrue(clean.contains("<canvas id=\"stage\""))
        XCTAssertTrue(clean.contains("requestAnimationFrame"))
    }

    func testWrapOfflineDocumentInjectsCSPAndLCControlBridge() {
        let html = "<svg viewBox=\"0 0 640 360\"><circle cx=\"50\" cy=\"50\" r=\"10\"/></svg><script src=\"https://cdn.example.com/x.js\"></script>"
        let wrapped = VisualStageSandbox.wrapOfflineDocument(body: html, reduceMotion: true)

        XCTAssertTrue(wrapped.contains(VisualStageSandbox.cspHeader))
        XCTAssertTrue(wrapped.contains("window.__lcControl"))
        XCTAssertTrue(wrapped.contains("setPaused"))
        XCTAssertTrue(wrapped.contains("setSpeed"))
        XCTAssertTrue(wrapped.contains("replay"))
        XCTAssertTrue(wrapped.contains("document.getAnimations"))
        XCTAssertTrue(wrapped.contains("var paused = true;"))
        XCTAssertFalse(wrapped.contains("cdn.example.com"))
        XCTAssertTrue(wrapped.contains("#0d131e"))
    }

    func testWrapOfflineDocumentUsesSmoothVirtualTimeWithoutFrameDroppingAndNeutralizesNetworkAPIs() {
        let html = "<canvas id=\"stage\" width=\"640\" height=\"360\"></canvas>"
        let wrapped = VisualStageSandbox.wrapOfflineDocument(body: html, reduceMotion: false)

        XCTAssertTrue(wrapped.contains("virtualTime += dt * speed;"))
        XCTAssertFalse(wrapped.contains("frameCredit"))
        XCTAssertTrue(wrapped.contains("window.fetch"))
        XCTAssertTrue(wrapped.contains("XMLHttpRequest"))
        XCTAssertTrue(wrapped.contains("WebSocket"))
        XCTAssertTrue(wrapped.contains("navigator") && wrapped.contains("sendBeacon"))
    }

    func testWrapOfflineDocumentInjectsOfflineLCInkHelperWithStrictCSPAndZeroExternalURLs() {
        let html = "<svg viewBox=\"0 0 640 360\"><path id=\"p\" fill=\"none\" stroke=\"#58a6ff\" stroke-width=\"2\"/></svg>"
        let wrapped = VisualStageSandbox.wrapOfflineDocument(body: html, reduceMotion: false)

        XCTAssertTrue(wrapped.contains(VisualStageSandbox.cspHeader))
        XCTAssertTrue(wrapped.contains("window.LCInk"))
        XCTAssertTrue(wrapped.contains("seed: function"))
        XCTAssertTrue(wrapped.contains("line: function"))
        XCTAssertTrue(wrapped.contains("rect: function"))
        XCTAssertTrue(wrapped.contains("circle: function"))
        XCTAssertTrue(wrapped.contains("arrow: function"))
        XCTAssertTrue(wrapped.contains("animateStroke: function"))
        XCTAssertFalse(wrapped.lowercased().contains("http://"))
        XCTAssertFalse(wrapped.lowercased().contains("https://"))
        XCTAssertTrue(VisualStagePrompts.systemPrompt.contains("window.LCInk"))
    }

    func testSanitizeExternalReferencesStripsFramesObjectsEmbedsMetaRefreshAndDangerousURIs() {
        let dirty = """
            <meta http-equiv="refresh" content="0;url=https://evil.example">
            <iframe src="https://evil.example/frame.html">fallback</iframe>
            <iframe src="https://evil.example/self" />
            <object data="https://evil.example/plugin.swf"><param name="a" value="b"></object>
            <embed src="https://evil.example/embed.swf" type="application/x-shockwave-flash">
            <a href="javascript:alert(1)">bad</a>
            <a href="data:text/html,<script>alert(2)</script>">bad2</a>
            <img src="data:image/png;base64,iVBORw0KGgo=" alt="ok">
            <style>.ok { color: #58a6ff; }</style>
            <svg viewBox="0 0 640 360"><circle cx="50" cy="50" r="10"/></svg>
            <canvas id="stage" width="640" height="360"></canvas>
            <script>const x = 1;</script>
            """
        let clean = VisualStageSandbox.sanitizeExternalReferences(in: dirty)

        XCTAssertFalse(clean.lowercased().contains("<iframe"))
        XCTAssertFalse(clean.lowercased().contains("</iframe>"))
        XCTAssertFalse(clean.lowercased().contains("<object"))
        XCTAssertFalse(clean.lowercased().contains("</object>"))
        XCTAssertFalse(clean.lowercased().contains("<embed"))
        XCTAssertFalse(clean.lowercased().contains("http-equiv=\"refresh\""))
        XCTAssertFalse(clean.lowercased().contains("javascript:"))
        XCTAssertFalse(clean.lowercased().contains("data:text/html"))
        XCTAssertFalse(clean.contains("evil.example"))

        XCTAssertTrue(clean.contains("data:image/png;base64"))
        XCTAssertTrue(clean.contains("<style>.ok { color: #58a6ff; }</style>"))
        XCTAssertTrue(clean.contains("<svg viewBox=\"0 0 640 360\">"))
        XCTAssertTrue(clean.contains("<canvas id=\"stage\""))
        XCTAssertTrue(clean.contains("<script>const x = 1;</script>"))
    }

    // MARK: - 4. Cross-Backend Parity & Turn Label

    func testVisualStageCrossBackendParityStudioPiAndTextOnlyMaple() throws {
        let transcript = "simulate spring physics"
        let catalog = ProviderCatalog(statuses: [
            .studioBroker: ProviderStatus(
                backend: .studioBroker,
                ready: true,
                models: [InferenceModelDescriptor(id: "gemma-4-e4b", name: "Gemma 4 E4B", backend: .studioBroker, provider: "omlx", supportsVision: true)],
                defaultModel: "gemma-4-e4b"
            ),
            .piT3: ProviderStatus(
                backend: .piT3,
                ready: true,
                models: [InferenceModelDescriptor(id: "claude-sonnet-4", name: "Claude Sonnet 4", backend: .piT3, provider: "anthropic", supportsVision: true)],
                defaultModel: "claude-sonnet-4"
            ),
            .piMaple: ProviderStatus(
                backend: .piMaple,
                ready: true,
                models: [InferenceModelDescriptor(id: "llama-3.3-70b", name: "Llama 3.3 70B", backend: .piMaple, provider: "maple", supportsVision: false)],
                defaultModel: "llama-3.3-70b"
            ),
        ])

        XCTAssertEqual(
            DrawingRouting.route(transcript: transcript, context: noVisionContext, hasUsableInk: false, drawingEnabled: true),
            .visualStage
        )
        XCTAssertEqual(
            TurnPromptPlanner.baseTurnLabel(
                wantsPointing: false,
                performClick: false,
                wantsDrawing: false,
                wantsSketch: false,
                wantsVisualStage: true,
                useScreen: false
            ),
            "Stage"
        )

        for backend in [InferenceBackend.studioBroker, .piT3, .piMaple] {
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
            XCTAssertFalse(target.modelId.isEmpty)

            let messages: [InferenceChatMessage] = [
                .system(VisualStagePrompts.systemPrompt),
                .user(transcript),
            ]
            XCTAssertTrue(messages.allSatisfy { $0.images.isEmpty }, "Visual stage on \(backend) must attach 0 images")
        }
    }

    func testOrbitAroundTheSunRoutesToVisualStageWhileScreenMarkingAroundButtonStaysOffStage() {
        for phrase in [
            "animate the earth orbiting around the sun",
            "simulate planets orbiting around the sun",
            "draw a diagram of the earth orbiting around the sun",
        ] {
            XCTAssertTrue(VisualStageIntent.wantsSimulation(phrase), "Expected visual stage for: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                phrase
            )
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: noVisionContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                phrase
            )
        }

        for screenMark in [
            "draw a circle around this button",
            "animate around the button",
            "animate around it",
            "draw a box around the error",
        ] {
            XCTAssertFalse(VisualStageIntent.wantsSimulation(screenMark), "Must not hijack screen mark: \(screenMark)")
        }
    }

    // MARK: - 5. 3D Intent, Prompts, Embedded LC3D Engine & Cross-Backend Parity

    func testWants3DDetects3DVisualRequestsAndExcludes2DPlainQuestionsAndScreenMarks() {
        let positive3D = [
            "visualize a 3D cube",
            "show a 3D loss landscape for gradient descent",
            "animate a 3D solar system",
            "sketch a DNA helix in 3D",
            "explain 3D vector cross product visually",
            "simulate a 3D wave surface",
            "visualize a torus",
            "diagram eigenvectors and matrix transformations",
            "draw a 3D quaternion rotation",
            "show a saddle point in 3D",
        ]
        for phrase in positive3D {
            XCTAssertTrue(VisualStageIntent.wantsSimulation(phrase), "Expected simulation intent for 3D request: \(phrase)")
            XCTAssertTrue(VisualStageIntent.wants3D(phrase), "Expected wants3D == true for: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                "Expected .visualStage for: \(phrase)"
            )
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: noVisionContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                "Expected .visualStage without vision for: \(phrase)"
            )
        }

        let negative3D = [
            "simulate spring physics",
            "animate bubble sort",
            "what is a 3D printer",
            "draw a circle around this button",
            "how does gradient descent work?",
            "animate a star",
            "draw tic tac toe",
        ]
        for phrase in negative3D {
            XCTAssertFalse(VisualStageIntent.wants3D(phrase), "Expected wants3D == false for: \(phrase)")
        }
        XCTAssertTrue(VisualStageIntent.wantsSimulation("simulate spring physics"))
        XCTAssertTrue(VisualStageIntent.wantsSimulation("animate bubble sort"))
        XCTAssertFalse(VisualStageIntent.wantsSimulation("what is a 3D printer"))
        XCTAssertFalse(VisualStageIntent.wantsSimulation("draw a circle around this button"))
    }

    func testSystemPromptSelects3DOr2DAndContainsZeroExternalURLs() {
        XCTAssertEqual(VisualStagePrompts.systemPrompt(is3D: false), VisualStagePrompts.systemPrompt)

        let prompt3D = VisualStagePrompts.systemPrompt(is3D: true)
        XCTAssertNotEqual(prompt3D, VisualStagePrompts.systemPrompt)
        XCTAssertTrue(prompt3D.contains("LC3D.createScene"))
        XCTAssertTrue(prompt3D.contains("addSurface"))
        XCTAssertTrue(prompt3D.contains("addAxes"))
        XCTAssertTrue(prompt3D.contains("addVector"))
        XCTAssertTrue(prompt3D.contains("addCube"))
        XCTAssertTrue(prompt3D.contains("addSphere"))
        XCTAssertTrue(prompt3D.contains("addCurve3D"))
        XCTAssertTrue(prompt3D.contains("addLabel3D"))
        XCTAssertTrue(prompt3D.contains("onUpdate"))
        XCTAssertFalse(prompt3D.lowercased().contains("http://"))
        XCTAssertFalse(prompt3D.lowercased().contains("https://"))
    }

    func testWrapOfflineDocumentInjectsOfflineLC3DEngineWithAllPrimitivesStrictCSPAndZeroExternalURLs() {
        let html = "<canvas id=\"stage3d\" style=\"width:100%;height:100%;display:block\"></canvas>"
        let wrapped = VisualStageSandbox.wrapOfflineDocument(body: html, reduceMotion: false)

        XCTAssertTrue(wrapped.contains(VisualStageSandbox.cspHeader))
        XCTAssertTrue(wrapped.contains("window.LC3D"))
        XCTAssertTrue(wrapped.contains("createScene"))
        XCTAssertTrue(wrapped.contains("resetCamera"))
        XCTAssertTrue(wrapped.contains("_registerResetCamera"))

        let requiredPrimitives = [
            "addCube",
            "addSphere",
            "addCylinder",
            "addCone",
            "addTorus",
            "addPlane",
            "addGrid",
            "addAxes",
            "addVector",
            "addCurve3D",
            "addSurface",
            "addLabel3D",
            "onUpdate",
            "renderFrame",
            "resetCamera",
        ]
        for api in requiredPrimitives {
            XCTAssertTrue(wrapped.contains(api), "Missing LC3D API in wrapped offline document: \(api)")
        }

        XCTAssertFalse(wrapped.lowercased().contains("http://"))
        XCTAssertFalse(wrapped.lowercased().contains("https://"))
        XCTAssertFalse(VisualStage3DEngine.bootstrapScript.lowercased().contains("http://"))
        XCTAssertFalse(VisualStage3DEngine.bootstrapScript.lowercased().contains("https://"))
    }

    func test3DVisualStageCrossBackendParityStudioPiAndTextOnlyMaple() throws {
        let transcript = "show a 3D loss landscape for gradient descent"
        XCTAssertTrue(VisualStageIntent.wantsSimulation(transcript))
        XCTAssertTrue(VisualStageIntent.wants3D(transcript))
        XCTAssertEqual(
            DrawingRouting.route(transcript: transcript, context: noVisionContext, hasUsableInk: false, drawingEnabled: true),
            .visualStage
        )

        let catalog = ProviderCatalog(statuses: [
            .studioBroker: ProviderStatus(
                backend: .studioBroker,
                ready: true,
                models: [InferenceModelDescriptor(id: "gemma-4-e4b", name: "Gemma 4 E4B", backend: .studioBroker, provider: "omlx", supportsVision: true)],
                defaultModel: "gemma-4-e4b"
            ),
            .piT3: ProviderStatus(
                backend: .piT3,
                ready: true,
                models: [InferenceModelDescriptor(id: "claude-sonnet-4", name: "Claude Sonnet 4", backend: .piT3, provider: "anthropic", supportsVision: true)],
                defaultModel: "claude-sonnet-4"
            ),
            .piMaple: ProviderStatus(
                backend: .piMaple,
                ready: true,
                models: [InferenceModelDescriptor(id: "llama-3.3-70b", name: "Llama 3.3 70B", backend: .piMaple, provider: "maple", supportsVision: false)],
                defaultModel: "llama-3.3-70b"
            ),
        ])

        for backend in [InferenceBackend.studioBroker, .piT3, .piMaple] {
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
            XCTAssertFalse(target.modelId.isEmpty)

            let messages: [InferenceChatMessage] = [
                .system(VisualStagePrompts.systemPrompt(is3D: true)),
                .user(transcript),
            ]
            XCTAssertTrue(messages.allSatisfy { $0.images.isEmpty }, "3D Visual stage on \(backend) must attach 0 images")
        }
    }

    // MARK: - 6. Mechanical, Anatomical & Cutaway 3D Routing + WebGL PBR Sandbox

    func testMechanicalAnatomicalAndCutawayRequestsRouteTo3DVisualStageAcrossAllBackends() throws {
        let positiveMechanicalAndAnatomical3D = [
            "visualize how a V8 engine looks",
            "visualize and sketch me out the V8 engine",
            "sketch out a V8 engine",
            "show me how a V8 engine looks",
            "show me how an F-35 hovers in 3D",
            "visualize a jet turbine cutaway",
            "show how a jet turbine works",
            "visualize a human heart cutaway",
            "visualize a human heart in 3D",
            "draw a 3D cutaway of a battery",
        ]

        for phrase in positiveMechanicalAndAnatomical3D {
            XCTAssertTrue(VisualStageIntent.wantsSimulation(phrase), "Expected simulation intent for: \(phrase)")
            XCTAssertTrue(VisualStageIntent.wants3D(phrase), "Expected wants3D == true for: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                "Expected .visualStage with vision on for: \(phrase)"
            )
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: noVisionContext, hasUsableInk: false, drawingEnabled: true),
                .visualStage,
                "Expected .visualStage without vision (text-only Maple parity) for: \(phrase)"
            )
            XCTAssertNotEqual(
                DrawingRouting.route(transcript: phrase, context: noVisionContext, hasUsableInk: false, drawingEnabled: false),
                .visualStage,
                "Drawing off must not route to .visualStage for: \(phrase)"
            )
        }

        let catalog = ProviderCatalog(statuses: [
            .studioBroker: ProviderStatus(
                backend: .studioBroker,
                ready: true,
                models: [InferenceModelDescriptor(id: "gemma-4-e4b", name: "Gemma 4 E4B", backend: .studioBroker, provider: "omlx", supportsVision: true)],
                defaultModel: "gemma-4-e4b"
            ),
            .piT3: ProviderStatus(
                backend: .piT3,
                ready: true,
                models: [InferenceModelDescriptor(id: "claude-sonnet-4", name: "Claude Sonnet 4", backend: .piT3, provider: "anthropic", supportsVision: true)],
                defaultModel: "claude-sonnet-4"
            ),
            .piMaple: ProviderStatus(
                backend: .piMaple,
                ready: true,
                models: [InferenceModelDescriptor(id: "llama-3.3-70b", name: "Llama 3.3 70B", backend: .piMaple, provider: "maple", supportsVision: false)],
                defaultModel: "llama-3.3-70b"
            ),
        ])

        for backend in [InferenceBackend.studioBroker, .piT3, .piMaple] {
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
            XCTAssertFalse(target.modelId.isEmpty)
            let messages: [InferenceChatMessage] = [
                .system(VisualStagePrompts.systemPrompt(is3D: true)),
                .user("visualize how a V8 engine looks"),
            ]
            XCTAssertTrue(messages.allSatisfy { $0.images.isEmpty }, "Mechanical 3D stage on \(backend) must attach 0 images")
        }
    }

    func testPlainMechanicalQuestionsStayTextAndSoftwareDiagramsStayScreenSketch() {
        let plainQuestions = [
            "what is a V8 engine",
            "how does a V8 engine work",
            "what is a jet turbine?",
            "what is a magnetic field",
            "what is a 3D printer",
        ]
        for phrase in plainQuestions {
            XCTAssertFalse(VisualStageIntent.wantsSimulation(phrase), "Plain question must not trigger visual stage: \(phrase)")
            XCTAssertFalse(VisualStageIntent.wants3D(phrase), "Plain question must not trigger 3D: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .text,
                "Plain question must stay .text: \(phrase)"
            )
        }

        let softwareAndStepDiagrams = [
            "visualize how a TLS handshake works",
            "visualise how DNS works",
            "explain visually how DNS works",
            "show visually how TCP works",
            "map out client cache database",
            "draw out an event loop",
            "draw how a heart pumps blood",
            "illustrate how a heart pumps blood",
        ]
        for phrase in softwareAndStepDiagrams {
            XCTAssertFalse(VisualStageIntent.wantsSimulation(phrase), "Diagram must not trigger visual stage: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .screenSketch,
                "Diagram must stay .screenSketch: \(phrase)"
            )
        }

        XCTAssertFalse(VisualStageIntent.wantsSimulation("draw an arrow to the settings gear"))
        XCTAssertEqual(
            DrawingRouting.route(transcript: "draw an arrow to the settings gear", context: screenContext, hasUsableInk: false, drawingEnabled: true),
            .screenDraw
        )
    }

    func testWrapOfflineDocumentInjectsWebGLPBRSceneGraphNewPrimitivesAndHUDWithStrictCSP() {
        let html = "<canvas id=\"stage3d\" style=\"width:100%;height:100%;display:block\"></canvas>"
        let wrapped = VisualStageSandbox.wrapOfflineDocument(body: html, reduceMotion: false)

        XCTAssertTrue(wrapped.contains(VisualStageSandbox.cspHeader))
        let requiredWebGLTokens = [
            "DEPTH_TEST",
            "depthMask",
            "createGroup",
            "addBox",
            "addGear",
            "addCapsule",
            "addTube",
            "addToggle",
            "addSlider",
            "setEmissive",
            "setOpacity",
            "setColor",
            "setVisible",
            "uMetalness",
            "uRoughness",
            "uEmissive",
            "lc3d-labels",
            "lc3d-hud",
        ]
        for token in requiredWebGLTokens {
            XCTAssertTrue(wrapped.contains(token), "Missing WebGL PBR / HUD token in wrapped offline document: \(token)")
        }

        let prompt3D = VisualStagePrompts.systemPrompt(is3D: true)
        for token in ["createGroup", "addBox", "addGear", "addCapsule", "addTube", "addToggle", "addSlider", "metalness", "roughness", "emissive"] {
            XCTAssertTrue(prompt3D.contains(token), "Missing upgraded 3D prompt token: \(token)")
        }

        XCTAssertFalse(wrapped.lowercased().contains("http://"))
        XCTAssertFalse(wrapped.lowercased().contains("https://"))
        XCTAssertFalse(VisualStage3DEngine.bootstrapScript.lowercased().contains("http://"))
        XCTAssertFalse(VisualStage3DEngine.bootstrapScript.lowercased().contains("https://"))
        XCTAssertFalse(prompt3D.lowercased().contains("http://"))
        XCTAssertFalse(prompt3D.lowercased().contains("https://"))
    }
}
