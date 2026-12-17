import Foundation
import XCTest
@testable import LocalBrainKit

final class OnlineWorkflowAndCaptchaTests: XCTestCase {

    // MARK: - Off-Screen Online Workflow Routing (TASK-116)

    func testOnlinePortalRegistrationAndApplicationWorkflowsRouteToComputerUse() {
        let context = ConversationRouter.Context(
            visionModeSelected: true,
            screenAvailable: true,
            previousTurnUsedScreen: false,
            hasConversationHistory: false
        )

        let positives = [
            "hey, go help me register online for a property in New York City with the HPD. There's an annual registration that needs to be done.",
            "go help me register online for NYC HPD annual registration",
            "apply online for a passport renewal",
            "please renew my driver's license online",
            "help me file my annual registration online",
            "sign up online for the neighborhood newsletter",
            "book an appointment online on the website",
        ]

        for phrase in positives {
            XCTAssertTrue(
                ComputerUseIntent.wantsComputerUse(phrase),
                "Expected ComputerUseIntent=true for: \(phrase)"
            )
            XCTAssertEqual(
                ConversationRouter.route(transcript: phrase, context: context),
                .computerUse,
                "Expected .computerUse route for: \(phrase)"
            )
        }
    }

    func testInformationalRegistrationQuestionsDoNotRouteToComputerUse() {
        let negatives = [
            "how do I register a property in New York City with the HPD?",
            "what is NYC HPD annual property registration?",
            "when is the annual HPD registration deadline?",
            "where do I click to register?",
        ]

        for phrase in negatives {
            XCTAssertFalse(
                ComputerUseIntent.wantsComputerUse(phrase),
                "Expected ComputerUseIntent=false for question: \(phrase)"
            )
        }
    }

    func testDrivePromptGuidesOffScreenOpenURLAndCaptchaHandoff() {
        for mode in [DriveExecutionMode.visionAndAX, DriveExecutionMode.accessibilityOnly] {
            let prompt = ComputerUsePrompts.systemPrompt(
                task: "register online for a property in New York City with HPD",
                mode: mode
            )
            XCTAssertTrue(prompt.contains("open_url"), "Prompt must guide open_url for off-screen tasks")
            XCTAssertTrue(prompt.contains("CAPTCHA"), "Prompt must guide CAPTCHA ask_user handoff")
            XCTAssertTrue(prompt.contains("ask_user"), "Prompt must instruct ask_user on CAPTCHA")
        }
    }

    // MARK: - CaptchaGateDetector & WebReachTool RSS Fallback (TASK-116)

    func testCaptchaGateDetectorIdentifiesBotWallsWithoutFalsePositives() {
        XCTAssertTrue(
            CaptchaGateDetector.isBotGateWebContent(
                "Unfortunately, bots use DuckDuckGo too. Please complete the following challenge to confirm this search was made by a human."
            )
        )
        XCTAssertTrue(
            CaptchaGateDetector.isBotGateWebContent(
                "Just a moment... Checking your browser before accessing example.gov. Cloudflare Turnstile verify you are human."
            )
        )
        XCTAssertTrue(
            CaptchaGateDetector.isBotGateWebContent(
                "Our systems have detected unusual traffic from your computer network. I'm not a robot reCAPTCHA."
            )
        )

        // Normal government registration page must NOT trigger bot-gate rejection
        let normalPage = """
        # Register Your Property - NYC HPD
        Property owners of residential buildings in New York City are required to register annually with HPD
        using the Property Registration Online System (PROS). Follow the steps below to complete your registration.
        """
        XCTAssertFalse(CaptchaGateDetector.isBotGateWebContent(normalPage))
    }

    func testCaptchaGateDetectorCatchesLiveBrowserObservationAndIgnoresNormalForms() {
        let captchaAX = """
        [e1] AXStaticText "Verify you are human"
        [e2] AXCheckBox "I'm not a robot"
        [e3] AXGroup "reCAPTCHA"
        """
        XCTAssertEqual(
            CaptchaGateDetector.detectInObservation(accessibilitySummary: captchaAX, pageHost: "google.com"),
            CaptchaGateDetector.userHandoffPrompt
        )

        let normalFormAX = """
        [e1] AXTextField "Property Address"
        [e2] AXTextField "Borough"
        [e3] AXButton "Continue"
        """
        XCTAssertNil(
            CaptchaGateDetector.detectInObservation(accessibilitySummary: normalFormAX, pageHost: "nyc.gov")
        )
    }

    func testWebReachToolParsesOfficialBingRSSSearchResults() {
        let url = WebReachTool.bingRSSSearchURL(for: "NYC HPD annual property registration")
        XCTAssertTrue(url?.absoluteString.hasPrefix("https://www.bing.com/search?format=rss&q=") == true)

        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <rss version="2.0">
          <channel>
            <item>
              <title>Register Your Property - HPD - NYC.gov</title>
              <link>https://www.nyc.gov/site/hpd/services-and-information/register-your-property.page</link>
              <description>Property owners must register annually with NYC HPD &amp; complete PROS filing.</description>
            </item>
            <item>
              <title><![CDATA[Property Registration Online System (PROS)]]></title>
              <link>https://webapps.hpdnyc.org/hpdonline/select_application.aspx</link>
              <description><![CDATA[File your annual NYC HPD registration online.]]></description>
            </item>
          </channel>
        </rss>
        """
        let items = WebReachTool.parseRSSSearchResults(xml: xml)
        XCTAssertEqual(items.count, 2)
        XCTAssertEqual(items[0].title, "Register Your Property - HPD - NYC.gov")
        XCTAssertEqual(items[0].link, "https://www.nyc.gov/site/hpd/services-and-information/register-your-property.page")
        XCTAssertTrue(items[0].summary.contains("& complete PROS filing"))
        XCTAssertEqual(items[1].title, "Property Registration Online System (PROS)")
    }
}
