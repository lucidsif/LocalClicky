import XCTest
@testable import LocalBrainKit

final class MizanRoutingTests: XCTestCase {
    private let context = ConversationRouter.Context(visionModeSelected: true, screenAvailable: true,
                                                     previousTurnUsedScreen: false, hasConversationHistory: false)
    private let dashboard = "http://127.0.0.1:8473/dashboard"

    func testMizanAndItsSpeechToTextSpellingsOpenTheDashboard() {
        for words in ["open mizan", "open the mizan dashboard", "open mezan", "go to meezan", "open me zan",
                      "pull up mizan dashboard", "open my dashboard", "Open Mizan"] {
            XCTAssertEqual(ConversationRouter.route(transcript: words, context: context), .browserCommand, words)
            let plan = BrowserCommandPlanner.plan(for: words)
            XCTAssertEqual(plan.actions.map(\.url), [dashboard], words)
            XCTAssertEqual(plan.actions.first?.label, "mizan", words)
        }
    }

    func testTheDashboardAddressIsLoopbackOnly() {
        XCTAssertTrue(BrowserCommandPlanner.mizanURL.hasPrefix("http://127.0.0.1:8473/"))
    }

    func testOtherSitesAreUnchanged() {
        XCTAssertEqual(BrowserCommandPlanner.plan(for: "open gmail").actions.map(\.url), ["https://mail.google.com/mail/u/0/"])
        XCTAssertEqual(BrowserCommandPlanner.plan(for: "open youtube").actions.map(\.url), ["https://www.youtube.com/"])
        // the owner's own phrase: a plain open of Gmail, not a Gmail search for "up".
        for words in ["Open up, my Gmail in the browser", "open up my gmail", "open my gmail in the browser"] {
            XCTAssertEqual(BrowserCommandPlanner.plan(for: words).actions.map(\.url), ["https://mail.google.com/mail/u/0/"], words)
        }
        XCTAssertEqual(BrowserCommandPlanner.plan(for: "go to gmail and search for invoices").actions.map(\.url),
                       ["https://mail.google.com/mail/u/0/#search/invoices"])
    }
}
