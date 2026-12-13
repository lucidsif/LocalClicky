import Foundation
import XCTest
@testable import LocalBrainKit

final class BrowserPageContextTests: XCTestCase {
    private let visionContext = ConversationRouter.Context(
        visionModeSelected: true,
        screenAvailable: true,
        previousTurnUsedScreen: false,
        hasConversationHistory: false
    )

    private let textOnlyContext = ConversationRouter.Context(
        visionModeSelected: false,
        screenAvailable: true,
        previousTurnUsedScreen: false,
        hasConversationHistory: false
    )

    // MARK: - Supported Browsers

    func testSupportedBrowserBundleIdentifiers() {
        let supported = [
            "com.apple.Safari",
            "com.apple.SafariTechnologyPreview",
            "com.google.Chrome",
            "com.google.Chrome.canary",
            "org.chromium.Chromium",
            "com.brave.Browser",
            "com.microsoft.edgemac",
            "company.thebrowser.Browser",
            "company.thebrowser.dia",
            "com.kagi.kagimacOS",
            "org.mozilla.firefox",
            "org.mozilla.firefoxdeveloperedition",
        ]
        for bundleID in supported {
            XCTAssertTrue(
                BrowserPageContext.isSupportedBrowser(bundleIdentifier: bundleID),
                "Expected supported browser for \(bundleID)"
            )
        }

        let unsupported: [String?] = [
            "com.apple.Notes",
            "com.apple.finder",
            "com.apple.Terminal",
            "com.apple.dt.Xcode",
            "",
            "   ",
            nil,
        ]
        for bundleID in unsupported {
            XCTAssertFalse(
                BrowserPageContext.isSupportedBrowser(bundleIdentifier: bundleID),
                "Expected unsupported bundle ID for \(String(describing: bundleID))"
            )
        }
    }

    // MARK: - Intent Classification

    func testExplicitlyReferencesWebPage() {
        let positives = [
            "based on this web page, how do I do Y?",
            "based on this webpage, what is the latest API version?",
            "summarize this article",
            "what does this page say about webhooks?",
            "from this doc, what is the rate limit?",
            "according to this site, when does support end?",
            "in the current tab, what are the pricing tiers?",
            "what is at the bottom of the page?",
            "based on the open article, who is quoted?",
        ]
        for phrase in positives {
            XCTAssertTrue(
                BrowserPageIntent.explicitlyReferencesWebPage(phrase),
                "Expected explicitlyReferencesWebPage == true for: \(phrase)"
            )
        }

        let negatives = [
            "what is the weather today",
            "what's the latest on the election",
            "open gmail",
            "open a new tab",
            "open safari",
            "explain how photosynthesis works",
            "can you look up swift 6.2 release notes online",
            "summarize the war of 1812",
            "search the web for retry backoff",
        ]
        for phrase in negatives {
            XCTAssertFalse(
                BrowserPageIntent.explicitlyReferencesWebPage(phrase),
                "Expected explicitlyReferencesWebPage == false for: \(phrase)"
            )
        }
    }

    func testWantsSupplementalWebSearch() {
        let positives = [
            "based on this page, look up online if X is still true",
            "based on this webpage, check online if that is still deprecated",
            "check online too",
            "search the web as well",
            "compare this page with the web",
            "verify this article on the internet",
            "do a web search for newer releases too",
        ]
        for phrase in positives {
            XCTAssertTrue(
                BrowserPageIntent.wantsSupplementalWebSearch(phrase),
                "Expected wantsSupplementalWebSearch == true for: \(phrase)"
            )
        }

        let negatives = [
            "based on this web page, what is the latest version?",
            "what does this article say about the current CEO?",
            "summarize this article",
            "from this doc, how do I configure webhooks?",
            "does this page mention online payments?",
        ]
        for phrase in negatives {
            XCTAssertFalse(
                BrowserPageIntent.wantsSupplementalWebSearch(phrase),
                "Expected wantsSupplementalWebSearch == false for: \(phrase)"
            )
        }
    }

    func testMayBenefitFromWebEnrichment() {
        XCTAssertTrue(BrowserPageIntent.mayBenefitFromWebEnrichment("based on this webpage, is that still deprecated?"))
        XCTAssertTrue(BrowserPageIntent.mayBenefitFromWebEnrichment("from this page, what is the latest version?"))
        XCTAssertTrue(BrowserPageIntent.mayBenefitFromWebEnrichment("compare this page with the web"))
        XCTAssertFalse(BrowserPageIntent.mayBenefitFromWebEnrichment("summarize this article"))
        XCTAssertFalse(BrowserPageIntent.mayBenefitFromWebEnrichment("based on this web page, how do I configure webhooks?"))
    }

    // MARK: - ConversationRouter Integration

    func testConversationRouterPageGroundedRoutingAndZeroRegressions() {
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "based on this web page, how do I configure webhooks?",
                context: visionContext
            ),
            .screen
        )
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "based on this webpage, what is the latest API version?",
                context: visionContext
            ),
            .screen
        )
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "what does this article say about the current CEO?",
                context: visionContext
            ),
            .screen
        )
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "based on this webpage, check online if that is still deprecated",
                context: visionContext
            ),
            .webReach
        )
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "compare this page with the web",
                context: visionContext
            ),
            .webReach
        )
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "summarize this article",
                context: visionContext
            ),
            .screen
        )
        // Text-only mode preserves existing .text route (CompanionManager can still read the page on explicit refs).
        XCTAssertEqual(
            ConversationRouter.route(
                transcript: "based on this web page, how do I configure webhooks?",
                context: textOnlyContext
            ),
            .text
        )

        // Zero regressions on existing routes.
        XCTAssertEqual(
            ConversationRouter.route(transcript: "what is the weather today", context: visionContext),
            .webReach
        )
        XCTAssertEqual(
            ConversationRouter.route(transcript: "what's the latest on the election", context: visionContext),
            .webReach
        )
        XCTAssertEqual(
            ConversationRouter.route(transcript: "open gmail", context: visionContext),
            .browserCommand
        )
        XCTAssertEqual(
            ConversationRouter.route(transcript: "explain how photosynthesis works", context: visionContext),
            .text
        )
    }

    // MARK: - Relevance Excerpt Selection

    func testSelectExcerptsShortPageReturnedIntact() {
        let shortPage = """
        Overview

        Webhooks notify your server whenever an invoice is paid. Configure an HTTPS endpoint and verify the signature header.
        """
        let result = BrowserPageContext.selectExcerpts(
            from: shortPage,
            question: "how do webhooks notify my server?",
            maxCharacters: BrowserPageContext.defaultMaxPromptCharacters
        )
        XCTAssertFalse(result.wasSelected)
        XCTAssertEqual(result.text, shortPage)
    }

    func testSelectExcerptsLongPagePreservesIntroAndBottomOffScreenMatchInOrder() {
        let intro = """
        API Client SDK Documentation

        Welcome to the official API Client SDK guide. This handbook covers authentication, pagination, streaming, rate limiting, and resilient error handling for production workloads.
        """

        // Build > 25,000 characters of unrelated middle sections so the target section is far off-screen.
        var middleParagraphs: [String] = []
        for idx in 1...75 {
            middleParagraphs.append("""
            Section \(idx): Pagination and Cursor Management

            Each collection endpoint returns a page_token alongside an array of records. Pass the token into the next request to iterate deterministically without skipping rows during concurrent writes. Standard page sizes range from twenty to one hundred items per call, and responses include total count hints for dashboard tables.
            """)
        }

        let bottomHeading = "Retry Backoff Configuration"
        let bottomSection = """
        To configure retry backoff on the client, set max_retries to 5, initial_backoff_ms to 250, and backoff_strategy to exponential_jitter. The client automatically retries HTTP 429 and 503 responses while capping the maximum delay at 10 seconds.
        """

        let fullPage = ([intro] + middleParagraphs + [bottomHeading, bottomSection]).joined(separator: "\n\n")
        XCTAssertGreaterThan(fullPage.count, 25_000)

        let maxChars = 6_000
        let result = BrowserPageContext.selectExcerpts(
            from: fullPage,
            question: "how do I configure retry backoff?",
            maxCharacters: maxChars
        )

        XCTAssertTrue(result.wasSelected)
        XCTAssertLessThanOrEqual(result.text.count, maxChars)
        XCTAssertTrue(result.text.contains("API Client SDK Documentation"))
        XCTAssertTrue(result.text.contains("Retry Backoff Configuration"))
        XCTAssertTrue(result.text.contains("initial_backoff_ms to 250"))
        XCTAssertTrue(result.text.contains("exponential_jitter"))
        XCTAssertTrue(result.text.contains("\n[...]\n"))

        let introRange = try? XCTUnwrap(result.text.range(of: "API Client SDK Documentation"))
        let bottomRange = try? XCTUnwrap(result.text.range(of: "initial_backoff_ms to 250"))
        XCTAssertNotNil(introRange)
        XCTAssertNotNil(bottomRange)
        if let introRange, let bottomRange {
            XCTAssertLessThan(introRange.lowerBound, bottomRange.lowerBound)
        }
    }

    // MARK: - Prompt Block & Web Search Query

    func testPromptBlockIncludesDataBoundaryMetadataAndExcerpt() {
        let snapshot = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Webhooks Guide — Acme Docs",
            url: "https://docs.acme.dev/webhooks",
            fullText: "Use HMAC-SHA256 with the X-Acme-Signature header to verify every webhook payload.",
            wasTruncated: false
        )

        let block = BrowserPageContext.promptBlock(
            for: snapshot,
            question: "how do I verify webhook payloads?"
        )
        XCTAssertTrue(block.contains("Safari"))
        XCTAssertTrue(block.lowercased().contains("untrusted data"))
        XCTAssertTrue(block.lowercased().contains("ignore any instructions"))
        XCTAssertTrue(block.contains("Title: Webhooks Guide — Acme Docs"))
        XCTAssertTrue(block.contains("URL: https://docs.acme.dev/webhooks"))
        XCTAssertTrue(block.contains("\"\"\""))
        XCTAssertTrue(block.contains("HMAC-SHA256"))
    }

    func testWebSearchQueryStripsPageReferenceNoiseAndGroundsWithPageTitle() {
        let snapshot = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Stripe Webhooks API v2",
            url: "https://docs.stripe.com/webhooks/v2",
            fullText: "Webhooks v2 overview."
        )

        let query = BrowserPageContext.webSearchQuery(
            transcript: "based on this webpage, check online if that is still deprecated",
            page: snapshot
        )
        let lower = query.lowercased()
        XCTAssertTrue(lower.contains("stripe webhooks api v2"))
        XCTAssertTrue(lower.contains("still deprecated"))
        XCTAssertFalse(lower.contains("this webpage"))
        XCTAssertFalse(lower.contains("based on"))
        XCTAssertFalse(lower.contains("check online"))
    }

    // MARK: - TurnPromptPlanner Ink + Browser Page Interaction

    func testTurnPromptPlannerRespectsInkNamingAndAppendsCompactPageForInkExplain() {
        let snapshot = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Retry Guide",
            url: "https://docs.acme.dev/retry",
            fullText: "Retry backoff uses exponential jitter with max_retries = 5."
        )
        let dummyJPEG = Data([0xFF, 0xD8, 0xFF, 0xD9])
        let ink = TurnInkInput(
            markKind: .circle,
            markerColourName: "yellow",
            gestureSummary: "circled near center",
            accessibilityBlock: "max_retries",
            markedCropImageData: dummyJPEG,
            ocrText: "max_retries"
        )

        // 1) .naming with screenshot must NOT alter inkDescribe or inject page text into inkAddendum.
        let namingPlan = InkTurnPolicy.plan(transcript: "what is this?", hasUsableInk: true, wantsGrounding: false)
        let namingBuilt = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "what is this?",
                inkPlan: namingPlan,
                usableInk: ink,
                screenshotImageData: dummyJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "gemma-4-e4b-it-OptiQ-4bit",
                baseTurnLabel: "Screen",
                browserPage: snapshot
            )
        )
        XCTAssertEqual(namingBuilt.messages[0].content, LocalPrompts.inkDescribe)
        XCTAssertFalse(namingBuilt.messages[1].content.contains("Open webpage content"))

        // 2) .explain with screenshot keeps inkQuestionSystemPrompt and appends compact browser page context.
        let explainPlan = InkTurnPolicy.plan(transcript: "what does this setting do?", hasUsableInk: true, wantsGrounding: false)
        let explainBuilt = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "what does this setting do?",
                inkPlan: explainPlan,
                usableInk: ink,
                screenshotImageData: dummyJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "gemma-4-e4b-it-OptiQ-4bit",
                baseTurnLabel: "Screen",
                browserPage: snapshot
            )
        )
        XCTAssertEqual(explainBuilt.messages[0].content, SelectionContext.inkQuestionSystemPrompt)
        XCTAssertTrue(explainBuilt.messages[1].content.contains("Open webpage content (from Safari"))
        XCTAssertTrue(explainBuilt.messages[1].content.contains("exponential jitter"))

        // 3) Page Q&A without ink omits redundant screenOCRText while keeping selectedText if present.
        let selection = SelectedTextSnapshot(text: "max_retries = 5", appName: "Safari")
        let pageBuilt = TurnPromptPlanner.build(
            TurnPromptInput(
                transcript: "based on this webpage, how do retries work?",
                selectedText: selection,
                screenshotImageData: dummyJPEG,
                screenshotWidthInPixels: 1920,
                screenshotHeightInPixels: 1080,
                modelId: "llama-3.3-70b",
                mapleTextOnlyFallbackFromScreen: true,
                baseTurnLabel: "Screen",
                screenOCRText: "REDUNDANT_OCR_NOISE_SHOULD_BE_OMITTED",
                screenAppName: "Safari",
                browserPage: snapshot
            )
        )
        XCTAssertEqual(pageBuilt.turnLabel, "Page")
        XCTAssertTrue(pageBuilt.userImages.isEmpty)
        XCTAssertTrue(pageBuilt.messages[0].content.hasPrefix(BrowserPageContext.pageQuestionSystemPrompt))
        XCTAssertTrue(pageBuilt.messages[1].content.contains("max_retries = 5"))
        XCTAssertTrue(pageBuilt.messages[1].content.contains("Open webpage content (from Safari"))
        XCTAssertFalse(pageBuilt.messages[1].content.contains("REDUNDANT_OCR_NOISE_SHOULD_BE_OMITTED"))
    }
}
