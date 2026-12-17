import CoreGraphics
import Foundation
import XCTest
@testable import LocalBrainKit

final class SpeculativeIntentRouterTests: XCTestCase {
    private let visionContext = ConversationRouter.Context(
        visionModeSelected: true,
        screenAvailable: true,
        previousTurnUsedScreen: false,
        hasConversationHistory: false
    )

    private func makeAXElements(count: Int, includeExportPDFAtRef ref147: Bool = true) -> [AXIndexedElement] {
        var elements: [AXIndexedElement] = []
        elements.reserveCapacity(count)
        for index in 1...count {
            let ref: String
            let role: String
            let label: String
            let canPress: Bool
            if ref147 && index == count {
                ref = "e147"
                role = "AXButton"
                label = "Export PDF"
                canPress = true
            } else {
                ref = "e\(index)"
                role = index % 2 == 0 ? "AXStaticText" : "AXButton"
                label = "Toolbar Item \(index)"
                canPress = (role == "AXButton")
            }
            elements.append(
                AXIndexedElement(
                    ref: ref,
                    role: role,
                    label: label,
                    frame: CGRect(x: CGFloat((index % 10) * 80), y: CGFloat((index / 10) * 30), width: 72, height: 24),
                    canPress: canPress
                )
            )
        }
        return elements
    }

    // MARK: - shouldEvaluate

    func testShouldEvaluateRejectsShortTranscriptsDuplicatesAndDebounceWindow() {
        XCTAssertFalse(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "cli",
                previousTranscript: nil,
                elapsedSinceLastEvalSeconds: 0.5
            )
        )
        XCTAssertFalse(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "   ab ",
                previousTranscript: nil,
                elapsedSinceLastEvalSeconds: 0.5
            )
        )

        XCTAssertTrue(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "click",
                previousTranscript: nil,
                elapsedSinceLastEvalSeconds: 0.0
            )
        )

        XCTAssertFalse(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "  CLICK EXPORT  ",
                previousTranscript: "click export",
                elapsedSinceLastEvalSeconds: 0.50
            )
        )

        XCTAssertFalse(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "click export pdf",
                previousTranscript: "click export",
                elapsedSinceLastEvalSeconds: 0.119
            )
        )
        XCTAssertFalse(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "click export pdf",
                previousTranscript: "click export",
                elapsedSinceLastEvalSeconds: -0.2
            )
        )
        XCTAssertFalse(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "click export pdf",
                previousTranscript: "click export",
                elapsedSinceLastEvalSeconds: .nan
            )
        )
        XCTAssertFalse(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "click export pdf",
                previousTranscript: "click export",
                elapsedSinceLastEvalSeconds: .infinity
            )
        )

        XCTAssertTrue(
            SpeculativeIntentRouter.shouldEvaluate(
                partialTranscript: "click export pdf",
                previousTranscript: "click export",
                elapsedSinceLastEvalSeconds: 0.12
            )
        )
    }

    // MARK: - evaluate

    func testEvaluatePreShortlistsExportPDFIntoTopThreeWithoutAllowingExecution() throws {
        let elements = makeAXElements(count: 120)

        let clickSnapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "click the Export PDF button",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: 10_000_000_000
            )
        )
        XCTAssertEqual(clickSnapshot.predictedRoute, .screenClick)
        XCTAssertTrue(clickSnapshot.likelyNeedsDrive)
        XCTAssertTrue(clickSnapshot.likelyNeedsScreen)
        XCTAssertFalse(clickSnapshot.mayExecuteActions)
        XCTAssertEqual(clickSnapshot.shortlistedElements.count, DriveFastChoiceSelector.shortlistLimit)
        XCTAssertTrue(clickSnapshot.shortlistedElements.prefix(3).contains(where: { $0.ref == "e147" && $0.label == "Export PDF" }))
        XCTAssertEqual(clickSnapshot.normalizedTokens, ["export", "pdf"])
        XCTAssertGreaterThanOrEqual(clickSnapshot.evaluationLatencyMs, 0)

        let driveSnapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "drive click the Export PDF button",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: 10_000_000_000
            )
        )
        XCTAssertEqual(driveSnapshot.predictedRoute, .computerUse)
        XCTAssertTrue(driveSnapshot.likelyNeedsDrive)
        XCTAssertTrue(driveSnapshot.likelyNeedsScreen)
        XCTAssertFalse(driveSnapshot.mayExecuteActions)
        XCTAssertTrue(driveSnapshot.shortlistedElements.prefix(3).contains(where: { $0.ref == "e147" }))
    }

    func testEvaluateSkipsShortlistWorkForPlainTextQuestions() throws {
        let elements = makeAXElements(count: 120)
        let snapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "what is the capital of France",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: 10_000_000_000
            )
        )

        XCTAssertEqual(snapshot.predictedRoute, .text)
        XCTAssertFalse(snapshot.likelyNeedsScreen)
        XCTAssertFalse(snapshot.likelyNeedsDrive)
        XCTAssertTrue(snapshot.shortlistedElements.isEmpty)
        XCTAssertFalse(snapshot.mayExecuteActions)
    }

    func testEvaluateNeverIncludesSecureElementsInShortlist() throws {
        var elements = makeAXElements(count: 60, includeExportPDFAtRef: false)
        elements.append(
            AXIndexedElement(
                ref: "e999",
                role: "AXTextField",
                label: "Export PDF Password",
                frame: CGRect(x: 10, y: 10, width: 200, height: 24),
                canPress: true,
                canSetValue: true,
                isSecure: true
            )
        )

        let snapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "click the Export PDF Password field",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: 10_000_000_000
            )
        )

        XCTAssertFalse(snapshot.shortlistedElements.contains(where: { $0.isSecure || $0.ref == "e999" }))
        XCTAssertFalse(snapshot.mayExecuteActions)
    }

    // MARK: - canReuseShortlist & Safety Invariants

    func testCanReuseShortlistSafetyInvariants() throws {
        let elements = makeAXElements(count: 120)
        let capturedAt: UInt64 = 10_000_000_000

        let exportPDFSnapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "click export pdf",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: capturedAt
            )
        )

        let maxReuseNs = UInt64(SpeculativeIntentRouter.maxReuseAgeSeconds * 1_000_000_000)

        // Fresh match within <= maxReuseAgeSeconds is reusable.
        XCTAssertTrue(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: exportPDFSnapshot,
                finalTranscript: "click export pdf",
                nowNanoseconds: capturedAt + 2_500_000_000
            )
        )
        XCTAssertTrue(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: exportPDFSnapshot,
                finalTranscript: "click export pdf",
                nowNanoseconds: capturedAt + maxReuseNs
            )
        )

        // Expired (> maxReuseAgeSeconds) or clock skew (now < captured) is rejected.
        XCTAssertFalse(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: exportPDFSnapshot,
                finalTranscript: "click export pdf",
                nowNanoseconds: capturedAt + maxReuseNs + 1
            )
        )
        XCTAssertFalse(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: exportPDFSnapshot,
                finalTranscript: "click export pdf",
                nowNanoseconds: capturedAt - 1
            )
        )

        // New target token added after partial transcript is rejected.
        let exportOnlySnapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "click export",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: capturedAt
            )
        )
        XCTAssertFalse(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: exportOnlySnapshot,
                finalTranscript: "click export pdf",
                nowNanoseconds: capturedAt + 500_000_000
            )
        )

        // Mid-sentence correction/reversal is rejected.
        let saveSnapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "click save",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: capturedAt
            )
        )
        for reversal in [
            "click save wait no click cancel",
            "click save actually click cancel",
            "click save never mind",
            "click save cancel that",
            "click save scratch that",
            "click cancel instead",
        ] {
            XCTAssertFalse(
                SpeculativeIntentRouter.canReuseShortlist(
                    snapshot: saveSnapshot,
                    finalTranscript: reversal,
                    nowNanoseconds: capturedAt + 500_000_000
                ),
                "Expected reversal rejection for '\(reversal)'"
            )
        }
    }

    func testMayExecuteActionsIsAlwaysFalseAcrossAllRoutes() throws {
        let elements = makeAXElements(count: 10)
        let prompts = [
            "click the Export PDF button",
            "drive click the Export PDF button",
            "where is the Export PDF button",
            "what is on my screen",
            "what is the capital of France",
            "open safari",
            "next tab",
            "draft an email to bob",
            "write a note in bear: hello",
            "look up swift concurrency online",
        ]

        for prompt in prompts {
            let snapshot = try XCTUnwrap(
                SpeculativeIntentRouter.evaluate(
                    partialTranscript: prompt,
                    context: visionContext,
                    elements: elements,
                    capturedAtNanoseconds: 1_000_000_000
                )
            )
            XCTAssertFalse(snapshot.mayExecuteActions, "Speculative snapshot must never allow execution for '\(prompt)'")
        }
    }

    func testCanReuseShortlistRejectsShortenedRevisedTranscriptsAndNevermind() throws {
        let elements = makeAXElements(count: 60)
        let capturedAt: UInt64 = 10_000_000_000
        let snapshot = try XCTUnwrap(
            SpeculativeIntentRouter.evaluate(
                partialTranscript: "click export pdf settings",
                context: visionContext,
                elements: elements,
                capturedAtNanoseconds: capturedAt
            )
        )
        XCTAssertEqual(snapshot.sourceElementCount, 60)

        // Shortened / revised final transcript must NOT reuse stale shortlist scored for extra words.
        XCTAssertFalse(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: snapshot,
                finalTranscript: "click export",
                nowNanoseconds: capturedAt + 400_000_000
            )
        )
        XCTAssertFalse(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: snapshot,
                finalTranscript: "click export pdf settings nevermind",
                nowNanoseconds: capturedAt + 400_000_000
            )
        )
        // Exact token-set match passes.
        XCTAssertTrue(
            SpeculativeIntentRouter.canReuseShortlist(
                snapshot: snapshot,
                finalTranscript: "please click the export pdf settings button",
                nowNanoseconds: capturedAt + 400_000_000
            )
        )
    }

    func testDriveFastChoiceSelectorPreShortlistedElementsFiltersSecureFields() {
        let safe = AXIndexedElement(
            ref: "e1",
            role: "AXButton",
            label: "Export PDF",
            frame: CGRect(x: 10, y: 10, width: 100, height: 32),
            canPress: true
        )
        let secure = AXIndexedElement(
            ref: "e2",
            role: "AXSecureTextField",
            label: "Password",
            frame: CGRect(x: 10, y: 60, width: 200, height: 28),
            canSetValue: true,
            isSecure: true
        )
        let request = DriveFastChoiceSelector.buildRequest(
            task: "click Export PDF",
            frontAppName: "Preview",
            elements: [safe, secure],
            preShortlistedElements: [safe, secure]
        )
        XCTAssertEqual(request.candidates.map(\.ref), ["e1"])
        XCTAssertFalse(request.candidates.contains(where: { $0.ref == "e2" }))
    }
}
