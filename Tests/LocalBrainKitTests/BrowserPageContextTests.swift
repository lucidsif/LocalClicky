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

    // MARK: - Expanded Explicit Web Page References

    func testExpandedExplicitlyReferencesWebPagePositivesAndNegatives() {
        let positives = [
            // Safari & browser windows/tabs
            "what's in my safari window?",
            "what's open on safari right now?",
            "can you read my safari?",
            "summarize what's in my safari",
            "what is this safari tab about?",
            "read the safari page",
            "what's open in the browser?",
            "what am I reading in my browser?",
            "what's on the browser?",
            "check my browser for pricing",
            "summarize the browser tab",
            "what's in the browser window?",
            "read my chrome window",
            "what does my arc tab say?",
            "summarize the brave tab",
            "what's in the firefox tab?",
            // Prepositional site/webpage/article references
            "what's the price on the site?",
            "is there a free tier on the website?",
            "what's listed on the web site?",
            "what's on the webpage?",
            "is that mentioned on the web page?",
            "who is quoted in the article?",
            "what's the date on the article?",
            // Demonstrative document/section references
            "how is this repo structured?",
            "what language is this repository written in?",
            "summarize this paper",
            "what's the consensus in this thread?",
            "what does this spec require?",
            "explain this section",
            "what's the highest value in this table?",
            "who wrote this post?",
            "how many bedrooms in this listing?",
            "what does this manual say about calibration?",
            // Paired definite-article document references
            "what does the post say about latency?",
            "is caching covered in the post?",
            "from the post, what changed?",
            "based on the post, should I upgrade?",
            "according to the post, it ships Friday",
            "summarize the post",
            "explain the post",
            "what does the guide say about retries?",
            "what does the readme say about setup?",
            "what does the repo say about licensing?",
            "summarize the tutorial",
            "according to the wiki, who founded it?",
            // Deictic page-content questions
            "what does it say about refunds?",
            "what's it say about shipping?",
            "whats it say here?",
            "what is it saying about rate limits?",
            "does it say when it expires?",
            "does it mention webhooks?",
            "is it mentioned anywhere?",
            "what is mentioned about pricing?",
            "what's mentioned about security?",
            "whats mentioned for enterprise?",
            "does this mention macOS 15?",
            "does this say anything about timeouts?",
            // Below the fold / scroll / open reading
            "what's below the fold?",
            "is there a pricing table further down?",
            "if you scroll down, is there an FAQ?",
            "what's scrolled down out of view?",
            "read what's open",
            "read whats open",
        ]
        for phrase in positives {
            XCTAssertTrue(
                BrowserPageIntent.explicitlyReferencesWebPage(phrase),
                "Expected explicitlyReferencesWebPage == true for: \(phrase)"
            )
        }

        let negatives = [
            "what's 2 plus 2",
            "open github in chrome",
            "open up, my gmail in the browser",
            "open my gmail in the browser",
            "open my browser",
            "open safari",
            "what's the weather in tokyo",
            "search the web for swift concurrency",
            "what's on my screen",
            "where is the post office",
            "explain how photosynthesis works",
        ]
        for phrase in negatives {
            XCTAssertFalse(
                BrowserPageIntent.explicitlyReferencesWebPage(phrase),
                "Expected explicitlyReferencesWebPage == false for: \(phrase)"
            )
        }
    }

    // MARK: - Named Browser Bundle Prefix

    func testNamedBrowserBundlePrefix() {
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("what's open in my Safari window?"),
            "com.apple.safari"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("check my Chrome tab"),
            "com.google.chrome"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("summarize the page in Google Chrome"),
            "com.google.chrome"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("what does my Brave tab say?"),
            "com.brave.browser"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("read the page in Microsoft Edge"),
            "com.microsoft.edgemac"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("check my edge browser"),
            "com.microsoft.edgemac"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("what's open in Arc?"),
            "company.thebrowser.browser"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("summarize my arc tab"),
            "company.thebrowser.browser"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("what's in the arc browser?"),
            "company.thebrowser.browser"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("check my Orion window"),
            "com.kagi.kagimacos"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("what's open in Firefox?"),
            "org.mozilla.firefox"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("read the page in Dia"),
            "company.thebrowser.dia"
        )
        XCTAssertEqual(
            BrowserPageIntent.namedBrowserBundlePrefix("check my dia tab"),
            "company.thebrowser.dia"
        )

        // Ambiguous non-browser words must NOT falsely match.
        let nonMatches = [
            "what is cutting edge about this?",
            "handle every edge case carefully",
            "explain the story arc of the novel",
            "the arc of history bends toward justice",
            "draw a diagram of TCP",
            "that took real bravery",
            "what's the refund policy?",
            "",
        ]
        for phrase in nonMatches {
            XCTAssertNil(
                BrowserPageIntent.namedBrowserBundlePrefix(phrase),
                "Expected namedBrowserBundlePrefix == nil for: \(phrase)"
            )
        }
    }

    // MARK: - Ambient Browser Page Check Gate

    func testShouldCheckAmbientBrowserPage() {
        let shouldSkip = [
            "",
            "   ",
            "hi",
            "ok",
            "yes",
            "thanks",
            "thank you!",
            "okay.",
            "got it",
            "cool",
            "great",
            "hello",
            "hey",
            "bye",
            "goodbye",
            "never mind",
            "nevermind",
            "stop",
            "cancel",
            "what's 2 + 2",
            "what is 15 times 4",
            "add 2 to that",
            "multiply that by 3",
            "divide that by 2",
            "tell me a joke",
            "tell me a joke about cats",
            "how are you?",
            "what time is it?",
            "what's the time",
            "what day is it?",
            "what's today's date?",
        ]
        for phrase in shouldSkip {
            XCTAssertFalse(
                BrowserPageIntent.shouldCheckAmbientBrowserPage(phrase),
                "Expected shouldCheckAmbientBrowserPage == false for: \(phrase)"
            )
        }

        let shouldCheck = [
            "how do I configure the timeout?",
            "what's the refund policy?",
            "what are the requirements for async actors?",
            "what's the capital of France?",
            "how do I add a webhook?",
            "what is the rate limit for 100 requests?",
            "what is HTTP-2 multiplexing?",
            "summarize",
            "who wrote it?",
        ]
        for phrase in shouldCheck {
            XCTAssertTrue(
                BrowserPageIntent.shouldCheckAmbientBrowserPage(phrase),
                "Expected shouldCheckAmbientBrowserPage == true for: \(phrase)"
            )
        }
    }

    // MARK: - Ambient Page Relevance Overlap

    func testHasRelevantOverlapPositiveAndNegativeCases() {
        let swiftConcurrencyPage = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Concurrency — The Swift Programming Language",
            url: "https://docs.swift.org/swift-book/documentation/the-swift-programming-language/concurrency/",
            fullText: """
            Swift has built-in support for writing asynchronous and parallel code in a structured way.
            An async function or async method is a special kind of function that can be suspended while it is partway through execution.
            Actors are reference types that protect mutable state by allowing only one task to access their mutable state at a time.
            To configure the request timeout, set the timeout interval on your task group before awaiting child tasks.
            Structured concurrency requirements ensure child tasks finish before their parent scope exits.
            """
        )

        let stripePricingPage = BrowserPageSnapshot(
            appName: "Safari",
            bundleIdentifier: "com.apple.Safari",
            title: "Stripe Pricing & Fees",
            url: "https://stripe.com/pricing",
            fullText: """
            Integrated per-transaction pricing with no setup fees or monthly fees.
            Standard domestic card payments cost 2.9% plus 30 cents per successful charge.
            Our refund policy lets you issue full or partial refunds from the dashboard or API with no extra refund fee.
            Enterprise volume discounts are available for businesses with large payments volume.
            """
        )

        // Negatives: unrelated general questions on an open technical/pricing page.
        XCTAssertFalse(
            BrowserPageContext.hasRelevantOverlap(
                question: "what's the capital of France?",
                page: swiftConcurrencyPage
            )
        )
        XCTAssertFalse(
            BrowserPageContext.hasRelevantOverlap(
                question: "tell me a joke about cats",
                page: stripePricingPage
            )
        )
        XCTAssertFalse(
            BrowserPageContext.hasRelevantOverlap(
                question: "what's the weather in Tokyo?",
                page: swiftConcurrencyPage
            )
        )
        XCTAssertFalse(
            BrowserPageContext.hasRelevantOverlap(
                question: "who wrote Hamlet?",
                page: swiftConcurrencyPage
            )
        )
        XCTAssertFalse(
            BrowserPageContext.hasRelevantOverlap(
                question: "summarize the war of 1812",
                page: swiftConcurrencyPage
            )
        )

        // Positives: genuine topical questions matching page content / title / URL.
        XCTAssertTrue(
            BrowserPageContext.hasRelevantOverlap(
                question: "how do I configure the timeout?",
                page: swiftConcurrencyPage
            )
        )
        XCTAssertTrue(
            BrowserPageContext.hasRelevantOverlap(
                question: "what's the refund policy?",
                page: stripePricingPage
            )
        )
        XCTAssertTrue(
            BrowserPageContext.hasRelevantOverlap(
                question: "what are the requirements for async actors?",
                page: swiftConcurrencyPage
            )
        )
        // Title/URL token >= 5 chars match.
        XCTAssertTrue(
            BrowserPageContext.hasRelevantOverlap(
                question: "is concurrency hard to adopt?",
                page: swiftConcurrencyPage
            )
        )
        // Single-token question: matches when occurring >= 2 times in body or in title/URL.
        XCTAssertTrue(
            BrowserPageContext.hasRelevantOverlap(
                question: "what is a timeout?",
                page: swiftConcurrencyPage
            )
        )
        XCTAssertFalse(
            BrowserPageContext.hasRelevantOverlap(
                question: "what is an interval?",
                page: swiftConcurrencyPage
            )
        )
        // General summary/meta phrasing without unrelated nouns -> true.
        for summaryQuestion in [
            "summarize",
            "tldr",
            "tl;dr",
            "give me the gist",
            "what are the key takeaways?",
            "what are the main points?",
            "who wrote it?",
            "who is the author?",
            "when was this published?",
            "what's the point?",
        ] {
            XCTAssertTrue(
                BrowserPageContext.hasRelevantOverlap(question: summaryQuestion, page: swiftConcurrencyPage),
                "Expected hasRelevantOverlap == true for summary question: \(summaryQuestion)"
            )
        }
        // Explicit webpage references always pass overlap.
        XCTAssertTrue(
            BrowserPageContext.hasRelevantOverlap(
                question: "does this page mention anything about France?",
                page: swiftConcurrencyPage
            )
        )
    }

    // MARK: - TurnActivityStatus

    func testTurnActivityStatusFormatCharacterCount() {
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(-10), "0")
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(0), "0")
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(650), "650")
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(999), "999")
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(1_000), "1k")
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(6_420), "6.4k")
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(8_240), "8.2k")
        XCTAssertEqual(TurnActivityStatus.formatCharacterCount(12_000), "12k")
    }

    func testTurnActivityStatusFactories() {
        let reading = TurnActivityStatus.readingBrowserPage(appName: "Safari")
        XCTAssertEqual(reading.kind, .readingPage)
        XCTAssertEqual(reading.iconName, "doc.text.magnifyingglass")
        XCTAssertEqual(reading.text, "Reading Safari page…")
        XCTAssertEqual(reading.shortText, "Reading Safari…")
        XCTAssertFalse(reading.isNetworkCall)

        let readyPlain = TurnActivityStatus.browserPageReady(
            appName: "Safari",
            characterCount: 8_240,
            host: nil,
            backendLabel: nil
        )
        XCTAssertEqual(readyPlain.kind, .pageReady)
        XCTAssertEqual(readyPlain.iconName, "doc.text.fill")
        XCTAssertEqual(readyPlain.text, "Read Safari (8.2k chars) · Thinking…")
        XCTAssertEqual(readyPlain.shortText, "Read Safari")
        XCTAssertFalse(readyPlain.isNetworkCall)

        let readyWithShortHost = TurnActivityStatus.browserPageReady(
            appName: "Safari",
            characterCount: 6_420,
            host: "www.swift.org",
            backendLabel: nil
        )
        XCTAssertTrue(readyWithShortHost.text.contains("swift.org"))
        XCTAssertTrue(readyWithShortHost.text.contains("6.4k"))
        XCTAssertLessThanOrEqual(readyWithShortHost.text.count, 48)

        let readyWithLongHost = TurnActivityStatus.browserPageReady(
            appName: "Safari",
            characterCount: 650,
            host: "very-long-documentation-subdomain.enterprise.example.com",
            backendLabel: "Maple"
        )
        XCTAssertLessThanOrEqual(readyWithLongHost.text.count, 48)
        XCTAssertTrue(readyWithLongHost.text.contains("Safari"))
        XCTAssertTrue(readyWithLongHost.text.contains("650"))
        XCTAssertTrue(readyWithLongHost.text.contains("Maple"))

        let unavailable = TurnActivityStatus.browserPageUnavailable(appName: "Safari")
        XCTAssertEqual(unavailable.kind, .pageFallback)
        XCTAssertEqual(unavailable.iconName, "exclamationmark.triangle")
        XCTAssertEqual(unavailable.text, "Couldn't read Safari page · Using screen…")
        XCTAssertEqual(unavailable.shortText, "Page unavailable")
        XCTAssertFalse(unavailable.isNetworkCall)

        let webOnly = TurnActivityStatus.searchingWeb()
        XCTAssertEqual(webOnly.kind, .webSearch)
        XCTAssertEqual(webOnly.iconName, "globe")
        XCTAssertEqual(webOnly.text, "Searching the web…")
        XCTAssertEqual(webOnly.shortText, "Searching web…")
        XCTAssertTrue(webOnly.isNetworkCall)

        let pageAndWeb = TurnActivityStatus.searchingWeb(alsoHasPage: true, appName: "Safari")
        XCTAssertEqual(pageAndWeb.text, "Read Safari · Searching the web…")
        XCTAssertEqual(pageAndWeb.shortText, "Searching web…")
        XCTAssertTrue(pageAndWeb.isNetworkCall)

        let pageAndWebNoApp = TurnActivityStatus.searchingWeb(alsoHasPage: true, appName: nil)
        XCTAssertEqual(pageAndWebNoApp.text, "Read page · Searching the web…")

        let weather = TurnActivityStatus.checkingWeather()
        XCTAssertEqual(weather.kind, .webSearch)
        XCTAssertEqual(weather.iconName, "cloud.sun")
        XCTAssertEqual(weather.text, "Checking the weather…")
        XCTAssertEqual(weather.shortText, "Checking weather…")
        XCTAssertTrue(weather.isNetworkCall)

        let screen = TurnActivityStatus.readingScreen(isCircledInk: false)
        XCTAssertEqual(screen.kind, .readingScreen)
        XCTAssertEqual(screen.iconName, "eye")
        XCTAssertEqual(screen.text, "Reading screen…")
        XCTAssertEqual(screen.shortText, "Reading screen…")

        let ink = TurnActivityStatus.readingScreen(isCircledInk: true)
        XCTAssertEqual(ink.kind, .readingScreen)
        XCTAssertEqual(ink.iconName, "highlighter")
        XCTAssertEqual(ink.text, "Reading circled area…")
        XCTAssertEqual(ink.shortText, "Reading mark…")

        let thinkingPlain = TurnActivityStatus.thinking(backendShortName: "Maple")
        XCTAssertEqual(thinkingPlain.kind, .thinking)
        XCTAssertEqual(thinkingPlain.iconName, "sparkles")
        XCTAssertEqual(thinkingPlain.text, "Thinking (Maple)…")
        XCTAssertEqual(thinkingPlain.shortText, "Thinking (Maple)…")

        let thinkingWithNote = TurnActivityStatus.thinking(backendShortName: "Studio", contextNote: "Read Safari")
        XCTAssertEqual(thinkingWithNote.text, "Read Safari · Thinking (Studio)…")
        XCTAssertEqual(thinkingWithNote.shortText, "Thinking (Studio)…")

        let sketch = TurnActivityStatus.sketching()
        XCTAssertEqual(sketch.kind, .sketching)
        XCTAssertEqual(sketch.iconName, "scribble.variable")
        XCTAssertEqual(sketch.text, "Drawing sketch…")
        XCTAssertEqual(sketch.shortText, "Sketching…")

        let stage2D = TurnActivityStatus.buildingVisualStage(is3D: false)
        XCTAssertEqual(stage2D.kind, .visualStage)
        XCTAssertEqual(stage2D.iconName, "play.rectangle")
        XCTAssertEqual(stage2D.text, "Building visual stage…")
        XCTAssertEqual(stage2D.shortText, "Building stage…")

        let stage3D = TurnActivityStatus.buildingVisualStage(is3D: true)
        XCTAssertEqual(stage3D.kind, .visualStage)
        XCTAssertEqual(stage3D.iconName, "cube.transparent")
        XCTAssertEqual(stage3D.text, "Building 3D stage…")
        XCTAssertEqual(stage3D.shortText, "Building 3D…")
    }
}
