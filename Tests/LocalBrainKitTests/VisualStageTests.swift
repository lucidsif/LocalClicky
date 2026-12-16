import Foundation
import JavaScriptCore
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

    // MARK: - 7. Progressive 3D Draw-In, Live Streaming Extractor & Predictable 3D/2D Routing

    func testProgressive3DEngineMarkersAndRuntimeBehaviorWithoutMutatingNodes() throws {
        let html = "<canvas id=\"stage3d\" style=\"width:100%;height:100%;display:block\"></canvas>"
        let wrappedDefault = VisualStageSandbox.wrapOfflineDocument(body: html, reduceMotion: false)
        let wrappedDisabled = VisualStageSandbox.wrapOfflineDocument(
            body: html,
            reduceMotion: false,
            progressiveBuild3D: false
        )

        let requiredMarkers = [
            "progressiveBuild",
            "setProgressiveBuild",
            "getBuildProgress",
            "_addedAtT",
            "blueprintGLColor",
            "blueprint2DColor",
            "easeOutBackScale",
            "Assembling 3D",
            "window.__lc3DProgressiveBuild",
            "window.__lcReduceMotion",
            "_registerReplay",
        ]
        for marker in requiredMarkers {
            XCTAssertTrue(wrappedDefault.contains(marker), "Missing progressive 3D marker: \(marker)")
        }
        XCTAssertTrue(wrappedDefault.contains("window.__lc3DProgressiveBuild = true;"))
        XCTAssertTrue(wrappedDisabled.contains("window.__lc3DProgressiveBuild = false;"))
        XCTAssertFalse(wrappedDefault.lowercased().contains("http://"))
        XCTAssertFalse(wrappedDefault.lowercased().contains("https://"))

        // Execute the LC3D bootstrap inside JavaScriptCore with a lightweight Canvas2D stub
        // to prove valid JS syntax, progressive build progress 0 -> 1, and zero node mutation.
        let jsCtx = try XCTUnwrap(JSContext())
        var jsException: String?
        jsCtx.exceptionHandler = { _, exc in
            jsException = exc?.toString()
        }
        jsCtx.evaluateScript("""
            var window = {
              devicePixelRatio: 1,
              __lcReduceMotion: false,
              __lc3DProgressiveBuild: true,
              addEventListener: function() {},
              removeEventListener: function() {}
            };
            function makeMockCanvas() {
              var ctx = {
                setTransform: function() {},
                clearRect: function() {},
                fillRect: function() {},
                beginPath: function() {},
                moveTo: function() {},
                lineTo: function() {},
                closePath: function() {},
                fill: function() {},
                stroke: function() {},
                quadraticCurveTo: function() {},
                arcTo: function() {},
                setLineDash: function() {},
                fillText: function() {},
                measureText: function(s) { return { width: (s || '').length * 6 }; }
              };
              return {
                width: 640,
                height: 360,
                clientWidth: 640,
                clientHeight: 360,
                style: {},
                getContext: function(kind) { return kind === '2d' ? ctx : null; }
              };
            }
            """)
        jsCtx.evaluateScript(VisualStage3DEngine.bootstrapScript)
        XCTAssertNil(jsException, "LC3D bootstrap threw JS error: \(jsException ?? "")")

        let probe = jsCtx.evaluateScript("""
            (function() {
              var c = makeMockCanvas();
              var scene = window.LC3D.createScene(c, { renderer: '2d', buildDuration: 2.0 });
              var box = scene.addBox({ width: 1, height: 1, depth: 1, scale: [2, 3, 4], opacity: 0.85, pos: [1, 2, 3] });
              var vec = scene.addVector({ from: [0, 0, 0], to: [1, 1, 0], label: 'F' });
              var p0 = scene.getBuildProgress(0.0);
              var f0 = scene.renderFrame(0.0);
              var pMid = scene.getBuildProgress(1.0);
              var fMid = scene.renderFrame(0.5);
              var pEnd = scene.getBuildProgress(2.5);
              var fEnd = scene.renderFrame(2.5);
              var unchanged = (
                box.scale[0] === 2 && box.scale[1] === 3 && box.scale[2] === 4 &&
                Math.abs(box.opacity - 0.85) < 1e-6 &&
                box.pos[0] === 1 && box.pos[1] === 2 && box.pos[2] === 3 &&
                box.wireframe === false
              );
              scene.setProgressiveBuild(false);
              var pDisabled = scene.getBuildProgress(0.0);
              return {
                p0: p0,
                pMid: pMid,
                pEnd: pEnd,
                pDisabled: pDisabled,
                poly0: f0.polygons,
                polyMid: fMid.polygons,
                polyEnd: fEnd.polygons,
                unchanged: unchanged
              };
            })();
            """)
        XCTAssertNil(jsException, "LC3D progressive probe threw JS error: \(jsException ?? "")")
        let dict = try XCTUnwrap(probe?.toDictionary() as? [String: Any])
        XCTAssertEqual((dict["p0"] as? Double) ?? -1, 0.0, accuracy: 1e-6)
        XCTAssertEqual((dict["pMid"] as? Double) ?? -1, 0.5, accuracy: 1e-6)
        XCTAssertEqual((dict["pEnd"] as? Double) ?? -1, 1.0, accuracy: 1e-6)
        XCTAssertEqual((dict["pDisabled"] as? Double) ?? -1, 1.0, accuracy: 1e-6)
        XCTAssertEqual(dict["poly0"] as? Int, 0, "Startup mesh must not pop in at t=0 before its stagger start")
        XCTAssertGreaterThan(dict["polyMid"] as? Int ?? 0, 0, "Mesh should be sketching in by t=0.5")
        XCTAssertGreaterThan(dict["polyEnd"] as? Int ?? 0, 0, "Mesh should be rendered at t=2.5")
        XCTAssertEqual(dict["unchanged"] as? Bool, true, "Progressive build must never mutate node scale/opacity/pos/wireframe")
    }

    func testVisualStage3DStreamExtractorIncrementalNormalizationAndEdgeCases() throws {
        // Before [STAGE] or while still inside <think>, nothing should be extracted.
        XCTAssertTrue(VisualStage3DStreamExtractor.extractPrimitives(from: "<think>scene.addBox({ width: 1 })</think>[SAY] building a gearbox.").isEmpty)
        XCTAssertTrue(VisualStage3DStreamExtractor.extractPrimitives(from: "[SAY] scene.addCube({ size: 1 })").isEmpty)

        let partialStream = """
            <think>Let me sketch a V8 gear assembly using scene.addBox({ width: 99 }).</think>
            [SAY] watch the gearbox assemble in real time.
            [STAGE]
            <canvas id="stage3d" style="width:100%;height:100%;display:block"></canvas>
            <script>
              const scene = window.LC3D.createScene('stage3d', { distance: 7.5 });
              const grp = scene.createGroup({ pos: [0, 0, 0] });
              // Base housing with single quotes, unquoted keys, PALETTE token, parent drop, trailing comma
              scene.addBox({
                width: 2.4,
                height: 0.6,
                depth: 1.6,
                pos: [0, -0.8, 0],
                color: PALETTE.steel,
                parent: grp,
              });
              // Cylinder with Math.PI rotation & negative arithmetic
              scene.addCylinder({
                radius: 0.35,
                height: 1.4,
                rot: [0, -Math.PI / 2, Math.PI * 0.5],
                color: '#5ce0a8',
                metalness: 0.8,
              });
              // Dynamic loop call that uses loop variable `x` -> MUST be skipped cleanly
              for (let x = -1; x <= 1; x++) {
                scene.addSphere({ radius: 0.2, pos: [x, 0.5, 0], color: '#ff7e8a' });
              }
              scene.addGear({ radius: 0.75, teeth: 14, thickness: 0.25, color: PALETTE.gold, parent: grp });
              scene.addSphere({ radius: 0.22, pos: [1.1, 0.4, -0.3], color: 'coral' });
              scene.addLabel3D({ text: 'Main Drive Gear', pos: [0, 1.4, 0], color: PALETTE.amber, parent: grp });
              // Unclosed trailing call currently streaming in -> MUST be ignored safely
              scene.addTube({ radius: 0.08, points: [[0, 0, 0], [1, 0.5
            """

        let extracted = VisualStage3DStreamExtractor.extractPrimitives(from: partialStream)
        XCTAssertEqual(
            extracted.map(\.method),
            ["addBox", "addCylinder", "addGear", "addSphere", "addLabel3D"]
        )

        // Verify addBox JSON normalization (PALETTE.steel resolved, parent dropped, trailing comma stripped)
        let boxObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(extracted[0].configJSON.utf8)) as? [String: Any]
        )
        XCTAssertEqual(boxObj["color"] as? String, "#8b9bb4")
        XCTAssertEqual(boxObj["width"] as? Double ?? 0, 2.4, accuracy: 1e-6)
        XCTAssertNil(boxObj["parent"], "Non-JSON parent reference must be dropped cleanly")

        // Verify addCylinder Math.PI evaluation
        let cylObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(extracted[1].configJSON.utf8)) as? [String: Any]
        )
        let rot = try XCTUnwrap(cylObj["rot"] as? [Double])
        XCTAssertEqual(rot.count, 3)
        XCTAssertEqual(rot[0], 0, accuracy: 1e-6)
        XCTAssertEqual(rot[1], -Double.pi / 2, accuracy: 1e-6)
        XCTAssertEqual(rot[2], Double.pi * 0.5, accuracy: 1e-6)
        XCTAssertEqual(cylObj["color"] as? String, "#5ce0a8")

        // Verify addGear & addLabel3D
        let gearObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(extracted[2].configJSON.utf8)) as? [String: Any]
        )
        XCTAssertEqual(gearObj["color"] as? String, "#f0c259")
        XCTAssertEqual(gearObj["teeth"] as? Double ?? 0, 14, accuracy: 1e-6)
        XCTAssertNil(gearObj["parent"])

        let labelObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(extracted[4].configJSON.utf8)) as? [String: Any]
        )
        XCTAssertEqual(labelObj["text"] as? String, "Main Drive Gear")
        XCTAssertEqual(labelObj["color"] as? String, "#ffc757")

        // Verify monotonicity once the trailing addTube call finishes streaming
        let completedStream = partialStream + ", 0]], fn: (u) => [u, 0, 0], color: PALETTE.copper });\n</script>"
        let extractedAfter = VisualStage3DStreamExtractor.extractPrimitives(from: completedStream)
        XCTAssertEqual(extractedAfter.count, extracted.count + 1)
        XCTAssertEqual(Array(extractedAfter.prefix(extracted.count)), extracted)
        XCTAssertEqual(extractedAfter.last?.method, "addTube")
        let tubeObj = try XCTUnwrap(
            JSONSerialization.jsonObject(with: Data(extractedAfter.last!.configJSON.utf8)) as? [String: Any]
        )
        XCTAssertEqual(tubeObj["color"] as? String, "#e08b5a")
        XCTAssertNil(tubeObj["fn"], "Non-JSON fn property must be dropped cleanly")
    }

    func testLive3DStreamingHTMLHasBridgeStrictCSPAndZeroExternalURLs() {
        let html = VisualStageSandbox.live3DStreamingHTML(title: "V8 Engine <Cutaway>", reduceMotion: false)
        XCTAssertTrue(html.contains(VisualStageSandbox.cspHeader))
        XCTAssertTrue(html.contains("default-src 'none'"))
        XCTAssertTrue(html.contains("window.__lcLiveStream"))
        XCTAssertTrue(html.contains("appendPrimitive"))
        XCTAssertTrue(html.contains("setPartCount"))
        XCTAssertTrue(html.contains("Sketching 3D live"))
        XCTAssertTrue(html.contains("window.LC3D"))
        XCTAssertTrue(html.contains("V8 Engine &lt;Cutaway&gt;"))
        XCTAssertFalse(html.lowercased().contains("http://"))
        XCTAssertFalse(html.lowercased().contains("https://"))
    }

    func testPredictableExplicit3DAnd2DRoutingForArbitraryObjects() {
        let arbitraryExplicit3D = [
            "show me a 3D house",
            "sketch a 3D guitar",
            "draw a car in 3D",
            "make a 3D tree",
            "make a 3D car",
            "build a 3D model of a chair",
            "render a 3D castle",
            "3D visualization of a bicycle",
            "3D model of a bicycle",
            "build a three-dimensional castle",
            "do a 3d rendering of a cat",
            "can you do a 3d rendering of a cat",
            "give me a 3d rendering of a cat",
            "3d rendering of a cat",
            "do a 3d cat",
        ]
        for phrase in arbitraryExplicit3D {
            XCTAssertTrue(VisualStageIntent.wantsSimulation(phrase), "Expected wantsSimulation == true for explicit 3D: \(phrase)")
            XCTAssertTrue(VisualStageIntent.wants3D(phrase), "Expected wants3D == true for explicit 3D: \(phrase)")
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

        let plain3DQuestions = [
            "what is 3D printing?",
            "how does 3D rendering work?",
            "what is a 3D printer",
            "what is a 3d rendering?",
            "do you know what 3d printing is?",
        ]
        for phrase in plain3DQuestions {
            XCTAssertFalse(VisualStageIntent.wantsSimulation(phrase), "Plain 3D question must stay false: \(phrase)")
            XCTAssertFalse(VisualStageIntent.wants3D(phrase), "Plain 3D question must stay wants3D == false: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .text,
                "Plain 3D question must stay .text: \(phrase)"
            )
        }

        let explicit2DSketches = [
            "sketch a V8 engine in 2D",
            "draw a motor in 2D",
            "draw a heart in 2D",
            "sketch a flat diagram of a jet engine",
        ]
        for phrase in explicit2DSketches {
            XCTAssertFalse(VisualStageIntent.wants3D(phrase), "Explicit 2D must keep wants3D == false: \(phrase)")
            XCTAssertFalse(VisualStageIntent.wantsSimulation(phrase), "Explicit 2D sketch must stay off visualStage: \(phrase)")
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: screenContext, hasUsableInk: false, drawingEnabled: true),
                .screenSketch,
                "Explicit 2D sketch must route to .screenSketch: \(phrase)"
            )
        }

        // Explicit 2D simulation still goes to 2D visualStage (wantsSimulation == true, wants3D == false).
        XCTAssertTrue(VisualStageIntent.wantsSimulation("simulate a V8 engine in 2D"))
        XCTAssertFalse(VisualStageIntent.wants3D("simulate a V8 engine in 2D"))
    }
}
