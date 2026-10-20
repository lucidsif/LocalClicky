import XCTest
@testable import LocalBrainKit

final class WebContentAccessTests: XCTestCase {
    private typealias Access = WebContentAccess<Int>
    private let unsupported = Access.attributeUnsupportedCode
    private let ok = Access.successCode

    func testUnsupportedCodeIsTheChromeAnswerSeenInTheRealRun() {
        XCTAssertEqual(unsupported, -25205)
    }

    func testManualSuccessIsTheWholeStory() {
        var access = Access()
        XCTAssertEqual(access.nextAction(for: 1, now: 0), .setManual)
        access.recordManual(code: ok, for: 1)
        XCTAssertEqual(access.mode(for: 1), .manual)
        XCTAssertNil(access.nextAction(for: 1, now: 100))
        XCTAssertNil(access.finish(1), "nothing was set on AXEnhancedUserInterface, so nothing is restored")
    }

    func testAManualErrorOtherThanUnsupportedRetriesAfterTheGapAndNeverTouchesEnhanced() {
        var access = Access(retryGapSeconds: 0.5)
        XCTAssertEqual(access.nextAction(for: 1, now: 0), .setManual)
        access.recordManual(code: -25204, for: 1)
        XCTAssertNil(access.nextAction(for: 1, now: 0.2))
        XCTAssertEqual(access.nextAction(for: 1, now: 0.5), .setManual)
        access.recordManual(code: -25204, for: 1)
        XCTAssertEqual(access.mode(for: 1), .none)
        XCTAssertNil(access.finish(1))
    }

    func testUnsupportedMovesToEnhancedAtOnceAndRemembersThePreviousValueFirst() {
        var access = Access()
        XCTAssertEqual(access.nextAction(for: 1, now: 0), .setManual)
        access.recordManual(code: unsupported, for: 1)
        // No waiting for the retry gap: the next call is the enhanced one.
        XCTAssertEqual(access.nextAction(for: 1, now: 0), .setEnhanced(readPreviousFirst: true))
        access.recordPrevious(false, for: 1)
        access.recordEnhanced(code: ok, for: 1)
        XCTAssertEqual(access.mode(for: 1), .enhanced)
        XCTAssertNil(access.nextAction(for: 1, now: 100), "done: no more calls while the run goes on")
        XCTAssertEqual(access.finish(1), false)
    }

    func testFinishIsIdempotentAndForgetsTheBrowser() {
        var access = Access()
        _ = access.nextAction(for: 1, now: 0)
        access.recordManual(code: unsupported, for: 1)
        _ = access.nextAction(for: 1, now: 0)
        access.recordPrevious(false, for: 1)
        access.recordEnhanced(code: ok, for: 1)
        XCTAssertEqual(access.finish(1), false)
        XCTAssertNil(access.finish(1))
        XCTAssertEqual(access.mode(for: 1), .none)
        // A later run starts from scratch: manual first again, and a new previous value is read.
        XCTAssertEqual(access.nextAction(for: 1, now: 0.1), .setManual)
        access.recordManual(code: unsupported, for: 1)
        XCTAssertEqual(access.nextAction(for: 1, now: 0.1), .setEnhanced(readPreviousFirst: true))
    }

    func testAnAlreadyTrueValueIsNeverChangedOrRestored() {
        var access = Access()
        _ = access.nextAction(for: 1, now: 0)
        access.recordManual(code: unsupported, for: 1)
        XCTAssertEqual(access.nextAction(for: 1, now: 0), .setEnhanced(readPreviousFirst: true))
        access.recordPrevious(true, for: 1)
        access.recordEnhanced(code: ok, for: 1)
        XCTAssertNil(access.finish(1), "VoiceOver had it on, so it stays on")
    }

    func testAnUnreadablePreviousValueCountsAsFalse() {
        var access = Access()
        _ = access.nextAction(for: 1, now: 0)
        access.recordManual(code: unsupported, for: 1)
        _ = access.nextAction(for: 1, now: 0)
        access.recordPrevious(nil, for: 1)
        access.recordEnhanced(code: ok, for: 1)
        XCTAssertEqual(access.finish(1), false)
    }

    func testAFailedSetRetriesWithoutReadingAgainAndStillRestoresTheFirstValue() {
        var access = Access(retryGapSeconds: 0.5)
        _ = access.nextAction(for: 1, now: 0)
        access.recordManual(code: unsupported, for: 1)
        XCTAssertEqual(access.nextAction(for: 1, now: 0), .setEnhanced(readPreviousFirst: true))
        access.recordPrevious(false, for: 1)
        access.recordEnhanced(code: -25204, for: 1)
        XCTAssertNil(access.nextAction(for: 1, now: 0.2))
        XCTAssertEqual(access.nextAction(for: 1, now: 0.5), .setEnhanced(readPreviousFirst: false))
        // A second report must not overwrite the first (a set that timed out may have landed).
        access.recordPrevious(true, for: 1)
        access.recordEnhanced(code: ok, for: 1)
        XCTAssertEqual(access.finish(1), false)
    }

    func testEnhancedUnsupportedGivesUpAndRestoresNothing() {
        var access = Access()
        _ = access.nextAction(for: 1, now: 0)
        access.recordManual(code: unsupported, for: 1)
        XCTAssertEqual(access.nextAction(for: 1, now: 0), .setEnhanced(readPreviousFirst: true))
        access.recordPrevious(false, for: 1)
        access.recordEnhanced(code: unsupported, for: 1)
        XCTAssertNil(access.nextAction(for: 1, now: 100))
        XCTAssertEqual(access.mode(for: 1), .none)
        XCTAssertNil(access.finish(1))
    }

    func testBrowsersAreIndependent() {
        var access = Access()
        _ = access.nextAction(for: 1, now: 0)
        access.recordManual(code: unsupported, for: 1)
        _ = access.nextAction(for: 1, now: 0)
        access.recordPrevious(false, for: 1)
        access.recordEnhanced(code: ok, for: 1)
        XCTAssertEqual(access.nextAction(for: 2, now: 0), .setManual)
        access.recordManual(code: ok, for: 2)
        XCTAssertEqual(access.mode(for: 1), .enhanced)
        XCTAssertEqual(access.mode(for: 2), .manual)
        XCTAssertNil(access.finish(2))
        XCTAssertEqual(access.mode(for: 1), .enhanced)
        XCTAssertEqual(access.finish(1), false)
    }

    func testFinishWithoutAnyCallIsNothing() {
        var access = Access()
        XCTAssertNil(access.finish(7))
        XCTAssertEqual(access.mode(for: 7), .none)
    }

    func testModeNamesAreTheLoggedWords() {
        XCTAssertEqual([WebContentAccessMode.manual, .enhanced, .none].map(\.rawValue), ["manual", "enhanced", "none"])
    }
}
