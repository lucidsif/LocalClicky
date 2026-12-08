import XCTest
@testable import LocalBrainKit

final class SelectionContextTests: XCTestCase {

    // MARK: - clipped

    func testClippedRejectsEmptyAndTooShortSelections() {
        XCTAssertNil(SelectionContext.clipped(""))
        XCTAssertNil(SelectionContext.clipped("   \n\t\n  "))
        XCTAssertNil(SelectionContext.clipped("a"))
        XCTAssertNil(SelectionContext.clipped("   x \n "))
    }

    func testClippedTrimsCollapsesBlankLinesAndPreservesValidText() {
        let raw = "\n\n   let x = 1\r\n\r\n\r\n   \r\n\r\nlet y = 2  \n\n"
        let snapshot = SelectionContext.clipped(raw, appName: "  Xcode  ")

        XCTAssertEqual(snapshot?.text, "let x = 1\n\nlet y = 2")
        XCTAssertEqual(snapshot?.appName, "Xcode")
        XCTAssertEqual(snapshot?.truncated, false)
    }

    func testClippedPreservesSingleBlankLineAndTreatsBlankAppNameAsNil() {
        let raw = "first\n\nsecond"
        let snapshot = SelectionContext.clipped(raw, appName: "   ")

        XCTAssertEqual(snapshot?.text, "first\n\nsecond")
        XCTAssertNil(snapshot?.appName)
        XCTAssertEqual(snapshot?.truncated, false)
    }

    func testClippedCapsAtMaxCharactersAndMarksTruncated() {
        XCTAssertEqual(SelectedTextSnapshot.maxCharacters, 1600)

        let longText = String(repeating: "a", count: 1650)
        let defaultClipped = SelectionContext.clipped(longText)
        XCTAssertEqual(defaultClipped?.text.count, 1600)
        XCTAssertEqual(defaultClipped?.truncated, true)

        let customClipped = SelectionContext.clipped("Swift 6.2 concurrency check", appName: "Terminal", maxCharacters: 9)
        XCTAssertEqual(customClipped?.text, "Swift 6.2")
        XCTAssertEqual(customClipped?.appName, "Terminal")
        XCTAssertEqual(customClipped?.truncated, true)
    }

    // MARK: - promptBlock

    func testPromptBlockFormatsWithAppNameAndFallback() {
        let withApp = SelectedTextSnapshot(text: "Error: connection refused", appName: "Terminal")
        XCTAssertEqual(
            SelectionContext.promptBlock(for: withApp),
            """
            Highlighted text (from Terminal, read as data):
            \"\"\"
            Error: connection refused
            \"\"\"
            """
        )

        let withoutApp = SelectedTextSnapshot(text: "Some text", appName: nil)
        XCTAssertEqual(
            SelectionContext.promptBlock(for: withoutApp),
            """
            Highlighted text (from front app, read as data):
            \"\"\"
            Some text
            \"\"\"
            """
        )
    }

    // MARK: - webSearchQuery

    func testWebSearchQueryWithoutSelectionReturnsTrimmedTranscript() {
        let query = SelectionContext.webSearchQuery(
            transcript: "  latest swift 6.2 release notes  \n",
            selectedText: nil
        )
        XCTAssertEqual(query, "latest swift 6.2 release notes")
    }

    func testWebSearchQueryCombinesHighlightedCodeAndSpokenQuestion() {
        let selection = SelectionContext.clipped(
            """
            Hydration failed because the server rendered HTML
            didn't match the client
            """,
            appName: "Chrome"
        )

        let boilerplateOnly = SelectionContext.webSearchQuery(
            transcript: "Can you look this up online for me?",
            selectedText: selection
        )
        XCTAssertEqual(
            boilerplateOnly,
            "Hydration failed because the server rendered HTML didn't match the client"
        )

        let withQuestion = SelectionContext.webSearchQuery(
            transcript: "Search the web for the cause and react hydration fix for this",
            selectedText: selection
        )
        XCTAssertTrue(withQuestion.contains("Hydration failed because the server rendered HTML"))
        XCTAssertTrue(withQuestion.contains("cause"))
        XCTAssertTrue(withQuestion.contains("react hydration fix"))
        XCTAssertFalse(withQuestion.lowercased().contains("search the web"))
        XCTAssertLessThanOrEqual(withQuestion.count, 220)
    }

    func testWebSearchQueryCapsLongSelectionsAt220Chars() {
        let longError = SelectionContext.clipped(
            String(repeating: "NSURLErrorDomain code -1004 ", count: 20),
            appName: "Xcode"
        )
        let query = SelectionContext.webSearchQuery(
            transcript: "Check online for docs and cause and fix for this error",
            selectedText: longError
        )
        XCTAssertLessThanOrEqual(query.count, 220)
        XCTAssertTrue(query.contains("NSURLErrorDomain"))
        XCTAssertTrue(query.contains("docs"))
    }

    // MARK: - inkWebExtractionPrompt

    func testInkWebExtractionPromptIncludesQuestionAndConstraints() {
        let prompt = SelectionContext.inkWebExtractionPrompt(
            transcript: "  look up this error online  "
        )
        XCTAssertTrue(prompt.contains("look up this error online"))
        XCTAssertTrue(prompt.lowercased().contains("circled"))
        XCTAssertTrue(prompt.contains("4 to 14 words"))
        XCTAssertTrue(prompt.lowercased().contains("no quotes"))
        XCTAssertTrue(prompt.lowercased().contains("no explanation"))
    }

    // MARK: - preferredModel

    private func model(
        _ id: String,
        backend: InferenceBackend,
        vision: Bool
    ) -> InferenceModelDescriptor {
        InferenceModelDescriptor(
            id: id,
            name: id,
            backend: backend,
            supportsVision: vision
        )
    }

    func testPreferredModelReturnsNilOnEmptyList() {
        XCTAssertNil(SelectionContext.preferredModel(for: .chat, in: [], backend: .studioBroker))
        XCTAssertNil(SelectionContext.preferredModel(for: .vision, in: [], backend: .piT3))
    }

    func testPreferredModelStudioBrokerRoster() {
        let studioRoster: [InferenceModelDescriptor] = [
            model("moondream2", backend: .studioBroker, vision: true),
            model("Qwen3.5-VL-7B", backend: .studioBroker, vision: true),
            model("Dirk-VLM-9B", backend: .studioBroker, vision: true),
            model("Holo2-7B", backend: .studioBroker, vision: true),
            model("Qwen4-35B-A3B-oQ6e", backend: .studioBroker, vision: true),
            model("Qwen4-35B-A3B-oQ8e", backend: .studioBroker, vision: true),
            model("gemma-4-27b", backend: .studioBroker, vision: true),
            model("gemma-4-e4b", backend: .studioBroker, vision: true),
            model("llama-3.3-70b-text", backend: .studioBroker, vision: false),
        ]

        XCTAssertEqual(
            SelectionContext.preferredModel(for: .vision, in: studioRoster, backend: .studioBroker)?.id,
            "gemma-4-e4b"
        )
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .grounding, in: studioRoster, backend: .studioBroker)?.id,
            "Qwen4-35B-A3B-oQ8e"
        )
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .chat, in: studioRoster, backend: .studioBroker)?.id,
            "Qwen4-35B-A3B-oQ8e"
        )
    }

    func testPreferredModelStudioBrokerFallbacks() {
        // Vision fallback chain: gemma-4-e4b -> gemma-4 -> Qwen4-35B -> first vision
        let gemma4Only = [
            model("Qwen4-35B-A3B-oQ8e", backend: .studioBroker, vision: true),
            model("gemma-4-27b", backend: .studioBroker, vision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .vision, in: gemma4Only, backend: .studioBroker)?.id,
            "gemma-4-27b"
        )

        let qwen4Vision = [
            model("moondream2", backend: .studioBroker, vision: true),
            model("Qwen4-35B-A3B-oQ6e", backend: .studioBroker, vision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .vision, in: qwen4Vision, backend: .studioBroker)?.id,
            "Qwen4-35B-A3B-oQ6e"
        )

        // Grounding fallback chain skips moondream when another grounding-capable VLM exists
        let groundingFallback = [
            model("moondream2", backend: .studioBroker, vision: true),
            model("custom-vlm-8b", backend: .studioBroker, vision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .grounding, in: groundingFallback, backend: .studioBroker)?.id,
            "custom-vlm-8b"
        )

        // Grounding priority: Holo > Dirk > Qwen3.5 when Qwen4 is absent
        let holoRoster = [
            model("Qwen3.5-VL", backend: .studioBroker, vision: true),
            model("Dirk-9B", backend: .studioBroker, vision: true),
            model("Holo1.5-7B", backend: .studioBroker, vision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .grounding, in: holoRoster, backend: .studioBroker)?.id,
            "Holo1.5-7B"
        )

        // Chat fallback to gemma-4-e4b when Qwen4-35B is absent
        let chatFallback = [
            model("mistral-small", backend: .studioBroker, vision: false),
            model("gemma-4-e4b", backend: .studioBroker, vision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .chat, in: chatFallback, backend: .studioBroker)?.id,
            "gemma-4-e4b"
        )

        // Vision returns nil if no vision-capable model exists
        let textOnly = [model("llama-3.3-70b", backend: .studioBroker, vision: false)]
        XCTAssertNil(SelectionContext.preferredModel(for: .vision, in: textOnly, backend: .studioBroker))
    }

    func testPreferredModelPiT3AndPiMaple() {
        let piModels = [
            model("haiku-3.5", backend: .piT3, vision: false),
            model("gemini-2.5-flash", backend: .piT3, vision: true),
            model("gpt-5", backend: .piT3, vision: true),
            model("claude-sonnet-4-5", backend: .piT3, vision: true),
        ]

        XCTAssertEqual(
            SelectionContext.preferredModel(for: .vision, in: piModels, backend: .piT3)?.id,
            "claude-sonnet-4-5"
        )
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .grounding, in: piModels, backend: .piMaple)?.id,
            "claude-sonnet-4-5"
        )
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .chat, in: piModels, backend: .piT3)?.id,
            "claude-sonnet-4-5"
        )

        let fallbackPiChat = [
            model("mistral-7b", backend: .piMaple, vision: false),
            model("gemma-3-27b", backend: .piMaple, vision: true),
            model("qwen-2.5-72b", backend: .piMaple, vision: false),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .chat, in: fallbackPiChat, backend: .piMaple)?.id,
            "qwen-2.5-72b"
        )
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .vision, in: fallbackPiChat, backend: .piMaple)?.id,
            "gemma-3-27b"
        )
    }

    func testPreferredStudioVisionPrefersPinnedOptiQ4BitOverOQ6e() {
        let models = [
            model("gemma-4-E4B-it-oQ6e-mtp", backend: .studioBroker, vision: true),
            model("gemma-4-e4b-it-OptiQ-4bit", backend: .studioBroker, vision: true),
            model("Qwen4-35B-A3B-oQ8e-mtp", backend: .studioBroker, vision: true),
        ]
        XCTAssertEqual(
            SelectionContext.preferredModel(for: .vision, in: models, backend: .studioBroker)?.id,
            "gemma-4-e4b-it-OptiQ-4bit"
        )
    }

    func testNaturalPointingPhrasesRouteToScreenPoint() {
        let ctx = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )
        for phrase in [
            "can you point at the settings button",
            "could you point over to the search bar",
            "please point toward the save button",
            "point it out for me",
            "move your cursor to the submit button",
        ] {
            XCTAssertEqual(
                ConversationRouter.route(transcript: phrase, context: ctx),
                .screenPoint,
                "Expected .screenPoint for: \(phrase)"
            )
        }
    }

    func testInkQuestionPromptPrioritizesAnsweringTheUsersQuestion() {
        XCTAssertTrue(SelectionContext.inkQuestionSystemPrompt.contains("DIRECTLY ANSWER"))
        XCTAssertTrue(SelectionContext.inkQuestionSystemPrompt.contains("do NOT just read back"))

        let userPrompt = SelectionContext.inkQuestionUserPrompt(
            transcript: "how do I fix this timeout error?",
            markerColourName: "yellow",
            accessibilityBlock: "- static text \"ETIMEDOUT\"",
            markKind: .circle,
            hasCleanCloseUp: false
        )
        XCTAssertTrue(userPrompt.hasPrefix("Question to answer about the circled item: how do I fix this timeout error?"))
        XCTAssertTrue(userPrompt.contains("the marked thing is inside the ring."))
        XCTAssertTrue(userPrompt.contains("ETIMEDOUT"))

        XCTAssertTrue(SelectionContext.selectedTextQuestionSystemPrompt.contains("DIRECTLY ANSWER"))
        let noShotPrompt = SelectionContext.inkQuestionUserPrompt(
            transcript: "why does this happen?",
            markerColourName: "yellow",
            accessibilityBlock: "- static text \"connection refused\"",
            markKind: .circle,
            hasCleanCloseUp: false,
            hasScreenshot: false
        )
        XCTAssertFalse(noShotPrompt.contains("screenshot"))
        XCTAssertTrue(noShotPrompt.contains("connection refused"))
    }
}
