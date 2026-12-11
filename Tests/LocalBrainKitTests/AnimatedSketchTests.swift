import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class AnimatedSketchTests: XCTestCase {
    // MARK: - SketchMotionParser

    func testMotionParserParsesAllKindsColorsAndClampsDurations() {
        let text = """
            [MOTION:flow:180,370;560,370:amber:2.5]
            [motion:PULSE:400,400:Coral:0.1]
            [MOTION:move:200,200;400,300;600,200:12.0]
            [MOTION:orbit:500,500;620,500:violet]
            """
        let tags = SketchMotionParser.parse(from: text)
        XCTAssertEqual(tags.count, 4)

        XCTAssertEqual(tags[0].kind, .flow)
        XCTAssertEqual(tags[0].points, [CGPoint(x: 180, y: 370), CGPoint(x: 560, y: 370)])
        XCTAssertEqual(tags[0].color, .amber)
        XCTAssertEqual(tags[0].durationSeconds, 2.5, accuracy: 1e-9)

        XCTAssertEqual(tags[1].kind, .pulse)
        XCTAssertEqual(tags[1].points, [CGPoint(x: 400, y: 400)])
        XCTAssertEqual(tags[1].color, .coral)
        XCTAssertEqual(tags[1].durationSeconds, SketchMotionTag.minDurationSeconds, accuracy: 1e-9)

        XCTAssertEqual(tags[2].kind, .move)
        XCTAssertEqual(tags[2].points.count, 3)
        XCTAssertEqual(tags[2].color, .blue)
        XCTAssertEqual(tags[2].durationSeconds, SketchMotionTag.maxDurationSeconds, accuracy: 1e-9)

        XCTAssertEqual(tags[3].kind, .orbit)
        XCTAssertEqual(tags[3].color, .violet)
        XCTAssertEqual(tags[3].durationSeconds, SketchMotionTag.defaultDurationSeconds, accuracy: 1e-9)
    }

    func testMotionParserValidatesPointCountsAndIgnoresThinkBlocks() {
        let noisy = """
            <think>[MOTION:flow:10,20;30,40:green:1.5]</think>
            [MOTION:pulse:10,20;30,40;50,60;70,80;90,100]
            [MOTION:flow:10,20]
            [MOTION:move:10,20;30,40:bad [MOTION:pulse:50,50:green]
            """
        let tags = SketchMotionParser.parse(from: noisy)
        XCTAssertEqual(tags.count, 1)
        XCTAssertEqual(tags[0].kind, .pulse)
        XCTAssertEqual(tags[0].color, .green)
        XCTAssertEqual(tags[0].points, [CGPoint(x: 50, y: 50)])

        XCTAssertNil(SketchMotionParser.parseTag("[MOTION:flow:10,20;30,40:unknowncolor]"))
        XCTAssertNil(SketchMotionParser.parseTag("[MOTION:flow:10,20;30,40:nan]"))
        XCTAssertNil(SketchMotionParser.parseTag("[MOTION:flow:10,20;30,40:blue:amber]"))
    }

    func testMotionTagsStripCleanlyFromSpeechAndScaleToPixels() {
        let raw = "Packets flow first. [MOTION:flow:200,500;800,500:blue:1.5] Then the server responds. [SHAPE:box:100,100;300,300:client:green]"
        XCTAssertEqual(SketchMotionParser.stripMotionTags(from: raw),
                       "Packets flow first. Then the server responds. [SHAPE:box:100,100;300,300:client:green]")
        XCTAssertEqual(ShapeTagParser.stripAllTags(from: raw),
                       "Packets flow first. Then the server responds.")
        XCTAssertEqual(
            SpokenTextSegmenter.remainder(speakable: SpokenTextSegmenter.speakablePrefix(raw), alreadySpoken: 0),
            "Packets flow first. Then the server responds."
        )

        let grid = [SketchMotionTag(kind: .flow, points: [CGPoint(x: 250, y: 500), CGPoint(x: 750, y: 1000)], color: .amber, durationSeconds: 2.2)]
        let scaled = SketchMotionParser.pixelTags(from: grid, imageWidth: 1600, imageHeight: 900)
        XCTAssertEqual(scaled.count, 1)
        XCTAssertEqual(scaled[0].points, [CGPoint(x: 400, y: 450), CGPoint(x: 1200, y: 900)])
        XCTAssertEqual(scaled[0].color, .amber)
        XCTAssertEqual(scaled[0].durationSeconds, 2.2, accuracy: 1e-9)
    }

    // MARK: - ShapeTag .box + semantic colors

    func testBoxShapeAndSemanticColorsParseAndPreserveBackwardCompatibility() {
        guard case .shape(let clientBox)? = ShapeTagParser.parseTag("[SHAPE:box:180,300;380,440:Client:blue]") else {
            return XCTFail("Expected client box")
        }
        XCTAssertEqual(clientBox.kind, .box)
        XCTAssertEqual(clientBox.points, [CGPoint(x: 180, y: 300), CGPoint(x: 380, y: 440)])
        XCTAssertEqual(clientBox.label, "Client")
        XCTAssertEqual(clientBox.color, .blue)
        XCTAssertNil(clientBox.screenNumber)

        guard case .shape(let amberArrow)? = ShapeTagParser.parseTag("[SHAPE:arrow:380,370;560,370:amber]") else {
            return XCTFail("Expected amber arrow")
        }
        XCTAssertEqual(amberArrow.kind, .arrow)
        XCTAssertNil(amberArrow.label)
        XCTAssertEqual(amberArrow.color, .amber)

        guard case .shape(let fourPointBox)? = ShapeTagParser.parseTag("[SHAPE:box:100,100;300,100;300,200;100,200:Cache:Green:screen2]") else {
            return XCTFail("Expected 4-point box")
        }
        XCTAssertEqual(fourPointBox.points.count, 4)
        XCTAssertEqual(fourPointBox.label, "Cache")
        XCTAssertEqual(fourPointBox.color, .green)
        XCTAssertEqual(fourPointBox.screenNumber, 2)

        guard case .shape(let legacy)? = ShapeTagParser.parseTag("[SHAPE:line:10,20;30,40:curb]") else {
            return XCTFail("Expected legacy line")
        }
        XCTAssertEqual(legacy.label, "curb")
        XCTAssertEqual(legacy.color, .blue)

        XCTAssertNil(ShapeTagParser.parseTag("[SHAPE:box:10,20:too few]"))
        XCTAssertNil(ShapeTagParser.parseTag("[SHAPE:box:10,20;30,40;50,60:three points]"))
        XCTAssertNil(ShapeTagParser.parseTag("[SHAPE:line:10,20;30,40:blue:amber]"))
    }

    func testBoxGeometryAndLabelPlacement() {
        let twoPointBox = OverlayDrawing.shape(kind: .box, points: [CGPoint(x: 300, y: 250), CGPoint(x: 100, y: 150)], color: .violet)
        XCTAssertEqual(twoPointBox.color, .violet)
        let subpaths = MarkGeometryBuilder.baseSubpaths(for: twoPointBox)
        XCTAssertEqual(subpaths.count, 1)
        XCTAssertTrue(subpaths[0].isClosed)
        let xs = subpaths[0].points.map(\.x)
        let ys = subpaths[0].points.map(\.y)
        XCTAssertEqual(Double(xs.min() ?? 0), 100, accuracy: 1e-6)
        XCTAssertEqual(Double(xs.max() ?? 0), 300, accuracy: 1e-6)
        XCTAssertEqual(Double(ys.min() ?? 0), 150, accuracy: 1e-6)
        XCTAssertEqual(Double(ys.max() ?? 0), 250, accuracy: 1e-6)

        let fourPointBox = OverlayDrawing.shape(kind: .box, points: [
            CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 100),
            CGPoint(x: 300, y: 200), CGPoint(x: 100, y: 200),
        ])
        XCTAssertEqual(MarkGeometryBuilder.baseSubpaths(for: fourPointBox).first?.isClosed, true)

        let label = SketchLabelPlacement.label(for: twoPointBox, text: "Client", bounds: CGSize(width: 1000, height: 800))
        XCTAssertEqual(label?.position, CGPoint(x: 200, y: 150 - SketchLabelPlacement.gapAboveTopEdge))
    }

    // MARK: - SketchIntent & DrawingRouting

    func testExplicitVisualVerbsParseAsFreeformAndPlainQuestionsStayNil() {
        XCTAssertEqual(SketchIntent.figure("visualize how a TLS handshake works"), .freeform("tls handshake works"))
        XCTAssertEqual(SketchIntent.figure("visualise how DNS works"), .freeform("dns works"))
        XCTAssertEqual(SketchIntent.figure("explain visually how DNS works"), .freeform("dns works"))
        XCTAssertEqual(SketchIntent.figure("show visually how TCP works"), .freeform("tcp works"))
        XCTAssertEqual(SketchIntent.figure("animate a linked list"), .freeform("linked list"))
        XCTAssertEqual(SketchIntent.figure("map out client cache database"), .freeform("client cache database"))
        XCTAssertEqual(SketchIntent.figure("draw out an event loop"), .freeform("event loop"))

        for plain in ["what is a TLS handshake?", "how does DNS work?", "explain TCP", "show me the weather", "make a note"] {
            XCTAssertNil(SketchIntent.figure(plain), plain)
        }
    }

    func testConceptualSketchesRouteWithoutVisionOrScreenWhileScreenDrawStillRequiresBoth() {
        let noVision = ConversationRouter.Context(visionModeSelected: false, screenAvailable: true,
                                                  previousTurnUsedScreen: false, hasConversationHistory: false)
        let noScreen = ConversationRouter.Context(visionModeSelected: true, screenAvailable: false,
                                                  previousTurnUsedScreen: false, hasConversationHistory: false)

        for phrase in ["visualize how a TLS handshake works", "map out client cache database", "draw tic tac toe"] {
            XCTAssertEqual(DrawingRouting.route(transcript: phrase, context: noVision, hasUsableInk: false, drawingEnabled: true), .screenSketch, phrase)
            XCTAssertEqual(DrawingRouting.route(transcript: phrase, context: noScreen, hasUsableInk: false, drawingEnabled: true), .screenSketch, phrase)
            XCTAssertEqual(DrawingRouting.route(transcript: phrase, context: noVision, hasUsableInk: false, drawingEnabled: false), .text, phrase)
        }
        // Explicit "animate ..." routes to Phase 2 .visualStage when drawing is enabled (even without vision/screen).
        XCTAssertEqual(DrawingRouting.route(transcript: "animate a linked list", context: noVision, hasUsableInk: false, drawingEnabled: true), .visualStage)
        XCTAssertEqual(DrawingRouting.route(transcript: "animate a linked list", context: noScreen, hasUsableInk: false, drawingEnabled: true), .visualStage)
        XCTAssertEqual(DrawingRouting.route(transcript: "animate a linked list", context: noVision, hasUsableInk: false, drawingEnabled: false), .text)

        XCTAssertEqual(DrawingRouting.route(transcript: "circle the save button", context: noVision, hasUsableInk: false, drawingEnabled: true), .text)
        XCTAssertEqual(DrawingRouting.route(transcript: "circle the save button", context: noScreen, hasUsableInk: false, drawingEnabled: true), .text)
    }

    // MARK: - Cross-Backend Parity & Scaling

    func testConceptualSketchParityAcrossStudioPiAndTextOnlyMaple() throws {
        let transcript = "visualize how a TLS handshake works"
        let textOnlyContext = ConversationRouter.Context(
            visionModeSelected: false,
            screenAvailable: false,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )
        XCTAssertEqual(
            DrawingRouting.route(transcript: transcript, context: textOnlyContext, hasUsableInk: false, drawingEnabled: true),
            .screenSketch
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

        let fakeScreenshot = Data([0xFF, 0xD8, 0xFF, 0xE0])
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

            let planned = TurnPromptPlanner.build(
                TurnPromptInput(
                    transcript: transcript,
                    wantsSketch: true,
                    screenshotImageData: fakeScreenshot,
                    screenshotWidthInPixels: 1920,
                    screenshotHeightInPixels: 1080,
                    modelId: target.modelId,
                    baseTurnLabel: "Sketch"
                )
            )
            XCTAssertTrue(planned.userImages.isEmpty, "Conceptual sketch on \(backend) must attach 0 screenshots")
            XCTAssertEqual(planned.messages.first?.content, SketchPrompts.stepSketch)
            XCTAssertFalse(SketchPrompts.stepSketch.lowercased().contains("screenshot"))
            XCTAssertFalse(SketchPrompts.extend.lowercased().contains("screenshot"))
        }
    }

    func testStepStreamAndCanvasKeepExactGridCoordinatesAcrossKeepAndExtendWithoutDoubleShrink() {
        let modelReply = """
            [STEP] client opens the connection to the server.
            [SHAPE:box:200,300;400,500:Client:blue]
            [SHAPE:box:600,300;800,500:Server:coral]
            [SHAPE:arrow:400,400;600,400:amber]
            [MOTION:flow:400,400;600,400:amber:1.6]
            """
        let reply = SketchStepParser.parse(modelReply)
        XCTAssertEqual(reply.steps.count, 1)
        XCTAssertEqual(reply.steps[0].sentence, "client opens the connection to the server.")
        XCTAssertEqual(reply.steps[0].shapes.count, 3)
        XCTAssertEqual(reply.steps[0].shapes[0].color, .blue)
        XCTAssertEqual(reply.steps[0].shapes[1].color, .coral)
        XCTAssertEqual(reply.steps[0].shapes[2].color, .amber)
        XCTAssertEqual(reply.steps[0].motions.count, 1)
        XCTAssertEqual(reply.steps[0].motions[0].kind, .flow)

        // Emit scaling from 0..1000 grid to 1920x1080 display
        let pixelShapes = SketchCanvas.pixelTags(from: reply.steps[0].shapes, imageWidth: 1920, imageHeight: 1080)
        XCTAssertEqual(pixelShapes[0].points, [CGPoint(x: 384, y: 324), CGPoint(x: 768, y: 540)])
        XCTAssertEqual(pixelShapes[1].color, .coral)

        // Canvas stores grid coordinates directly (no double shrink), keeps, and extends cleanly
        var canvas = SketchCanvas()
        let group1 = SketchCanvas.groupFromGrid(
            steps: reply.steps.map(\.sentence),
            gridTags: reply.steps.flatMap(\.shapes),
            gridMotions: reply.steps.flatMap(\.motions)
        )
        canvas.begin(group1, kept: false, imageWidth: 1920, imageHeight: 1080)
        XCTAssertEqual(canvas.allTags[0].points, [CGPoint(x: 200, y: 300), CGPoint(x: 400, y: 500)])
        XCTAssertEqual(canvas.allMotions.count, 1)

        XCTAssertTrue(canvas.keep())
        guard case .shape(let redrawn)? = canvas.drawings(inGroup: 0).first else {
            return XCTFail("Expected redrawn shape")
        }
        XCTAssertEqual(redrawn.points, [CGPoint(x: 384, y: 324), CGPoint(x: 768, y: 540)])
        XCTAssertEqual(redrawn.color, .blue)

        // Extend request preserves non-default colors and omits default .blue
        let extendMsg = SketchPrompts.extendRequest(keptGroups: canvas.groups.map(\.tags), request: "add cache")
        XCTAssertTrue(extendMsg.contains("[SHAPE:box:200,300;400,500:Client]"))
        XCTAssertTrue(extendMsg.contains("[SHAPE:box:600,300;800,500:Server:coral]"))
        XCTAssertTrue(extendMsg.contains("[SHAPE:arrow:400,400;600,400:amber]"))

        XCTAssertTrue(canvas.beginExtend())
        let extendReply = SketchStepParser.parse("[STEP] add the cache node.\n[SHAPE:box:400,650;600,800:Cache:green]\n[MOTION:pulse:500,725:green]")
        canvas.finishExtend(with: SketchCanvas.groupFromGrid(
            steps: extendReply.steps.map(\.sentence),
            gridTags: extendReply.steps.flatMap(\.shapes),
            gridMotions: extendReply.steps.flatMap(\.motions)
        ))
        XCTAssertEqual(canvas.groups.count, 2)
        XCTAssertEqual(canvas.allMotions.count, 2)
        guard case .shape(let extendedShape)? = canvas.drawings(inGroup: 1).first else {
            return XCTFail("Expected extended shape")
        }
        XCTAssertEqual(extendedShape.points, [CGPoint(x: 768, y: 702), CGPoint(x: 1152, y: 864)])
        XCTAssertEqual(extendedShape.color, .green)
    }

    // MARK: - SketchBackdropBounds & SketchPathSampler

    func testBackdropBoundsPlateRectPaddingClampingAndEmpty() {
        XCTAssertNil(SketchBackdropBounds.plateRect(for: [], in: CGSize(width: 1440, height: 900)))
        XCTAssertNil(SketchBackdropBounds.plateRect(for: [MarkGeometry(passes: [[]])], in: CGSize(width: 1440, height: 900)))

        let geometry = MarkGeometry(passes: [[
            MarkSubpath(points: [CGPoint(x: 200, y: 150), CGPoint(x: 500, y: 350)], isClosed: false),
        ]])
        let plate = SketchBackdropBounds.plateRect(for: [geometry], in: CGSize(width: 1440, height: 900), padding: 28)
        XCTAssertEqual(plate, CGRect(x: 172, y: 122, width: 356, height: 256))

        // Clamped to 16 pt screen inset when geometry sits near screen edges
        let edgeGeometry = MarkGeometry(passes: [[
            MarkSubpath(points: [CGPoint(x: 10, y: 12), CGPoint(x: 1435, y: 895)], isClosed: false),
        ]])
        let clamped = SketchBackdropBounds.plateRect(for: [edgeGeometry], in: CGSize(width: 1440, height: 900), padding: 28)
        XCTAssertEqual(clamped, CGRect(x: 16, y: 16, width: 1408, height: 868))

        // Tiny screen smaller than 32x32 inset has empty safe bounds
        XCTAssertNil(SketchBackdropBounds.plateRect(for: [geometry], in: CGSize(width: 24, height: 24)))
    }

    func testPathSamplerArcLengthOpenClosedOrbitEaseAndActiveTip() throws {
        XCTAssertNil(SketchPathSampler.point(along: [], fraction: 0.5))
        XCTAssertEqual(SketchPathSampler.point(along: [CGPoint(x: 42, y: 84)], fraction: 0.5), CGPoint(x: 42, y: 84))

        // L-shaped polyline: 100 horizontal + 300 vertical = 400 total
        let polyline = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 300)]
        let start = try XCTUnwrap(SketchPathSampler.point(along: polyline, closed: false, fraction: 0.0))
        let mid = try XCTUnwrap(SketchPathSampler.point(along: polyline, closed: false, fraction: 0.5))
        let end = try XCTUnwrap(SketchPathSampler.point(along: polyline, closed: false, fraction: 1.0))
        XCTAssertEqual(start.x, 0, accuracy: 1e-6)
        XCTAssertEqual(start.y, 0, accuracy: 1e-6)
        // Half of 400 is 200 -> 100 along horizontal + 100 down vertical = (100, 100)
        XCTAssertEqual(mid.x, 100, accuracy: 1e-6)
        XCTAssertEqual(mid.y, 100, accuracy: 1e-6)
        XCTAssertEqual(end.x, 100, accuracy: 1e-6)
        XCTAssertEqual(end.y, 300, accuracy: 1e-6)

        // Closed square perimeter = 400 -> 0.5 lands at opposite corner (100, 100), 1.0 returns to (0, 0)
        let square = [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100), CGPoint(x: 0, y: 100)]
        let closedMid = try XCTUnwrap(SketchPathSampler.point(along: square, closed: true, fraction: 0.5))
        let closedEnd = try XCTUnwrap(SketchPathSampler.point(along: square, closed: true, fraction: 1.0))
        XCTAssertEqual(closedMid.x, 100, accuracy: 1e-6)
        XCTAssertEqual(closedMid.y, 100, accuracy: 1e-6)
        XCTAssertEqual(closedEnd.x, 0, accuracy: 1e-6)
        XCTAssertEqual(closedEnd.y, 0, accuracy: 1e-6)

        // Orbit around (100, 100) starting at (150, 100) -> radius 50
        let orbitQuarter = SketchPathSampler.orbitPoint(center: CGPoint(x: 100, y: 100), edgePoint: CGPoint(x: 150, y: 100), fraction: 0.25)
        XCTAssertEqual(orbitQuarter.x, 100, accuracy: 1e-6)
        XCTAssertEqual(orbitQuarter.y, 150, accuracy: 1e-6)
        let orbitHalf = SketchPathSampler.orbitPoint(center: CGPoint(x: 100, y: 100), edgePoint: CGPoint(x: 150, y: 100), fraction: 0.5)
        XCTAssertEqual(orbitHalf.x, 50, accuracy: 1e-6)
        XCTAssertEqual(orbitHalf.y, 100, accuracy: 1e-6)

        // Cubic easeInOut boundaries, midpoint, and monotonicity
        XCTAssertEqual(SketchPathSampler.easeInOut(0.0), 0.0, accuracy: 1e-9)
        XCTAssertEqual(SketchPathSampler.easeInOut(0.5), 0.5, accuracy: 1e-9)
        XCTAssertEqual(SketchPathSampler.easeInOut(1.0), 1.0, accuracy: 1e-9)
        XCTAssertLessThan(SketchPathSampler.easeInOut(0.25), 0.25)
        XCTAssertGreaterThan(SketchPathSampler.easeInOut(0.75), 0.75)

        // Active stroke tip across multi-subpath primary pass
        let multiSubpathGeometry = MarkGeometry(passes: [
            [
                MarkSubpath(points: [CGPoint(x: 0, y: 0), CGPoint(x: 100, y: 0)], isClosed: false),
                MarkSubpath(points: [CGPoint(x: 100, y: 0), CGPoint(x: 100, y: 100)], isClosed: false),
            ],
            [
                MarkSubpath(points: [CGPoint(x: 999, y: 999), CGPoint(x: 999, y: 999)], isClosed: false),
            ],
        ])
        let tipStart = try XCTUnwrap(SketchPathSampler.activeStrokeTip(in: multiSubpathGeometry, progress: 0.0))
        let tipMid = try XCTUnwrap(SketchPathSampler.activeStrokeTip(in: multiSubpathGeometry, progress: 0.5))
        let tipThreeQuarter = try XCTUnwrap(SketchPathSampler.activeStrokeTip(in: multiSubpathGeometry, progress: 0.75))
        let tipEnd = try XCTUnwrap(SketchPathSampler.activeStrokeTip(in: multiSubpathGeometry, progress: 1.0))
        XCTAssertEqual(tipStart.x, 0, accuracy: 1e-6)
        XCTAssertEqual(tipStart.y, 0, accuracy: 1e-6)
        XCTAssertEqual(tipMid.x, 100, accuracy: 1e-6)
        XCTAssertEqual(tipMid.y, 0, accuracy: 1e-6)
        XCTAssertEqual(tipThreeQuarter.x, 100, accuracy: 1e-6)
        XCTAssertEqual(tipThreeQuarter.y, 50, accuracy: 1e-6)
        XCTAssertEqual(tipEnd.x, 100, accuracy: 1e-6)
        XCTAssertEqual(tipEnd.y, 100, accuracy: 1e-6)
    }

    // MARK: - LLM Alias Resilience

    func testSketchColorAliasesParseInBothShapeAndMotionTags() throws {
        let colorCases: [(alias: String, expected: SketchColor)] = [
            ("red", .coral),
            ("pink", .coral),
            ("rose", .coral),
            ("crimson", .coral),
            ("purple", .violet),
            ("magenta", .violet),
            ("indigo", .violet),
            ("lavender", .violet),
            ("orange", .amber),
            ("yellow", .amber),
            ("gold", .amber),
            ("cyan", .blue),
            ("sky", .blue),
            ("azure", .blue),
            ("indigo-blue", .blue),
            ("teal", .green),
            ("emerald", .green),
            ("mint", .green),
            ("lime", .green),
        ]

        for (alias, expected) in colorCases {
            XCTAssertEqual(SketchColor.parse(alias), expected, "Direct parse failed for \(alias)")
            XCTAssertEqual(SketchColor.parse("  \(alias.uppercased())  "), expected, "Case/whitespace parse failed for \(alias)")

            guard case .shape(let shapeTag)? = ShapeTagParser.parseTag("[SHAPE:box:100,100;300,200:Node:\(alias)]") else {
                XCTFail("Expected SHAPE tag to parse with color alias \(alias)")
                continue
            }
            XCTAssertEqual(shapeTag.color, expected, "SHAPE color mismatch for \(alias)")
            XCTAssertEqual(shapeTag.label, "Node")

            let motionTag = try XCTUnwrap(
                SketchMotionParser.parseTag("[MOTION:flow:100,100;300,200:\(alias):1.5]"),
                "Expected MOTION tag to parse with color alias \(alias)"
            )
            XCTAssertEqual(motionTag.color, expected, "MOTION color mismatch for \(alias)")
        }

        XCTAssertNil(SketchColor.parse("unknowncolor"))
    }

    func testShapeKindAliasesParseIntoCanonicalKinds() {
        let boxAliases = ["box", "rect", "rectangle", "square", "node", "card", " RECTANGLE "]
        for alias in boxAliases {
            XCTAssertEqual(ShapeKind.parse(alias), .box, "Expected .box for \(alias)")
            guard case .shape(let parsed)? = ShapeTagParser.parseTag("[SHAPE:\(alias):100,100;300,220:Node]") else {
                XCTFail("Expected SHAPE tag to parse for kind alias \(alias)")
                continue
            }
            XCTAssertEqual(parsed.kind, .box)
            XCTAssertEqual(parsed.label, "Node")
        }

        let circleAliases = ["circle", "oval", "ring", " OVAL "]
        for alias in circleAliases {
            XCTAssertEqual(ShapeKind.parse(alias), .circle, "Expected .circle for \(alias)")
            guard case .shape(let parsed)? = ShapeTagParser.parseTag("[SHAPE:\(alias):400,400;460,400:Ring]") else {
                XCTFail("Expected SHAPE tag to parse for kind alias \(alias)")
                continue
            }
            XCTAssertEqual(parsed.kind, .circle)
        }

        XCTAssertNil(ShapeKind.parse("blob"))
    }

    func testConceptualSketchPhrasingsWithPronounsPrepositionsAndTechWordsNeverFallBackToScreenDraw() throws {
        let visionOn = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: true
        )
        let visionOff = ConversationRouter.Context(
            visionModeSelected: false,
            screenAvailable: false,
            previousTurnUsedScreen: false,
            hasConversationHistory: true
        )

        let conceptualSketches = [
            "sketch something out",
            "sketch this out",
            "sketch that out",
            "sketch it out",
            "draw this out",
            "draw that out",
            "draw it out",
            "draw out how this works",
            "sketch out how this works",
            "sketch out how DNS works under the hood",
            "sketch a flowchart with arrows to the database",
            "draw a diagram with boxes and arrows pointing to the server",
            "draw a diagram of the earth going around the sun",
            "sketch how an HTTP request goes through the load balancer to the server",
            "sketch out how error handling works",
            "diagram a name server",
            "sketch a word embedding",
        ]
        for phrase in conceptualSketches {
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: visionOn, hasUsableInk: false, drawingEnabled: true),
                .screenSketch,
                "Expected .screenSketch (not .screenDraw) with vision on for: \(phrase)"
            )
            XCTAssertEqual(
                DrawingRouting.route(transcript: phrase, context: visionOff, hasUsableInk: false, drawingEnabled: true),
                .screenSketch,
                "Expected .screenSketch with vision off for: \(phrase)"
            )
        }

        // Explicit screen-marking commands still stay .screenDraw (never hijacked as conceptual sketches).
        let screenMarks = [
            "draw a box around the error",
            "draw an arrow to the menu",
            "draw a circle around it",
            "draw a circle around this button",
            "draw it",
            "draw that",
            "draw on this",
            "draw it on my screen",
            "sketch a box around the error",
            "sketch an arrow to the menu",
        ]
        for phrase in screenMarks {
            XCTAssertNil(SketchIntent.figure(phrase), "Expected nil SketchIntent for screen mark: \(phrase)")
        }

        // Conversational back-reference sketches attach recent chat history (capped to 2 exchanges);
        // standalone sketches still send zero history.
        let history = [
            TurnHistoryExchange(userTranscript: "turn 1", assistantResponse: "reply 1"),
            TurnHistoryExchange(userTranscript: "explain tls handshakes", assistantResponse: "client hello then server hello"),
            TurnHistoryExchange(userTranscript: "what about certificates", assistantResponse: "the server sends its certificate"),
        ]
        let followUpPrompt = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "sketch that out",
                wantsSketch: true,
                modelId: "llama-3.3-70b",
                conversationHistory: history,
                baseTurnLabel: "Sketch"
            )
        )
        XCTAssertTrue(followUpPrompt.userImages.isEmpty)
        XCTAssertEqual(followUpPrompt.messages.count, 1 + 4 + 1, "System + last 2 exchanges (4 msgs) + user")
        XCTAssertEqual(followUpPrompt.messages[1].content, "explain tls handshakes")

        let standalonePrompt = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "visualize how DNS works",
                wantsSketch: true,
                modelId: "llama-3.3-70b",
                conversationHistory: history,
                baseTurnLabel: "Sketch"
            )
        )
        XCTAssertEqual(standalonePrompt.messages.count, 2, "Standalone sketch sends only system + user")
    }
}
