import CoreGraphics
import XCTest
@testable import LocalBrainKit

/// A world with a fake clock (sleeping advances it) that counts what the driver asks of it.
@MainActor
private final class FakeWorld: MediaRunWorld {
    static let label = "Juice WRLD Lucid Dreams Forget Me Official Video"
    static let link = LinkCandidate(label: label, url: "https://www.youtube.com/watch?v=abc123",
                                    frame: CGRect(x: 100, y: 200, width: 300, height: 20))
    static let resultsURL = "https://www.youtube.com/results?search_query=lucid+dreams"
    static let watchURL = "https://www.youtube.com/watch?v=abc123"

    var clock = 0.0
    var chromeInstalled = true
    var consentAnswer = MediaRunEvent.consentYes
    var pageURLs: (FakeWorld) -> String? = { $0.linkPressed ? watchURL : resultsURL }
    var linkList: (FakeWorld) -> [LinkCandidate] = { _ in [link] }
    var buttons: (FakeWorld) -> [String] = { _ in ["Pause (k)"] }
    var interruptWhen: (FakeWorld) -> MediaRunEvent? = { _ in nil }
    var duringAsk: (FakeWorld) -> Void = { _ in }
    var queuedInterrupt: MediaRunEvent?
    /// While set, show() for the opening state does not return until releaseOpeningLine().
    var holdOpeningLine = false
    private var openingLineRelease: CheckedContinuation<Void, Never>?
    var openCount = 0
    var browserRunning = true
    var openFailedWaits: [Double] = []

    var askCount = 0
    var linkPressCount = 0
    var playPressCount = 0
    var linksCalls = 0
    var pageURLCalls = 0
    var shown: [(state: MediaRunState, line: String)] = []
    var records: [StepRecord] = []

    var linkPressed: Bool { linkPressCount > 0 }

    func browserIsRunning() -> Bool { browserRunning }
    func openFailed(waitedSeconds: Double) { openFailedWaits.append(waitedSeconds) }
    func openSearchPage(_ url: String) async -> Bool { openCount += 1; return chromeInstalled }
    func pageURL() async -> String? { pageURLCalls += 1; return pageURLs(self) }
    func links() async -> [LinkCandidate] { linksCalls += 1; return linkList(self) }
    func buttonLabels() async -> [String] { buttons(self) }
    func press(_ link: LinkCandidate) async -> ActionEffect? { linkPressCount += 1; return .unverifiable }
    func pressButton(at index: Int) async -> ActionEffect { playPressCount += 1; return .unverifiable }

    func askConsent(_ link: LinkCandidate, timeout: Double) async -> MediaRunEvent {
        askCount += 1
        duringAsk(self)
        clock += 1
        return consentAnswer
    }

    func show(_ state: MediaRunState, line: String) async {
        shown.append((state, line))
        if state == .opening, holdOpeningLine {
            await withCheckedContinuation { openingLineRelease = $0 }
        }
    }

    func releaseOpeningLine() {
        openingLineRelease?.resume()
        openingLineRelease = nil
    }

    func pendingInterrupt() -> MediaRunEvent? {
        defer { queuedInterrupt = nil }
        return queuedInterrupt ?? interruptWhen(self)
    }

    func sleep(seconds: Double) async { clock += seconds }
    func now() -> Double { clock }
    func record(_ record: StepRecord) { records.append(record) }
}

@MainActor
final class MediaRunDriverTests: XCTestCase {
    private let request = MediaRequest(query: "lucid dreams",
                                       searchURL: "https://www.youtube.com/results?search_query=lucid+dreams",
                                       domainLock: "youtube.com")

    private func run(_ world: FakeWorld, caps: AgentCaps = AgentCaps()) async -> MediaRunState {
        await MediaRunDriver(request: request, caps: caps, world: world).run()
    }

    // MARK: - the happy path

    func testHappyPathEndsPlayingWithOneAskAndOnePress() async {
        let world = FakeWorld()
        let final = await run(world)
        XCTAssertEqual(final, .playing)
        XCTAssertEqual(world.askCount, 1)
        XCTAssertEqual(world.linkPressCount, 1)
        XCTAssertEqual(world.playPressCount, 0)
        XCTAssertEqual(world.shown.map(\.state), [.opening, .locating, .asking(FakeWorld.link),
                                                  .pressing(FakeWorld.link), .verifying(attempt: 0), .playing])
        XCTAssertEqual(world.shown.map(\.line).first, "opening youtube for lucid dreams in the background.")
        XCTAssertEqual(world.shown.map(\.line).last, "playing lucid dreams on youtube.")
    }

    func testPageOpensWhileTheOpeningLineIsStillBeingSpoken() async {
        let world = FakeWorld()
        world.holdOpeningLine = true
        let driver = MediaRunDriver(request: request, world: world)
        let running = Task { await driver.run() }
        for _ in 0..<50 { await Task.yield() }
        XCTAssertEqual(world.openCount, 1)
        // The opening line is still being spoken, so nothing after it has been shown.
        XCTAssertEqual(world.shown.map(\.state), [.opening])
        world.releaseOpeningLine()
        let final = await running.value
        XCTAssertEqual(final, .playing)
        XCTAssertEqual(world.shown.map(\.state), [.opening, .locating, .asking(FakeWorld.link),
                                                  .pressing(FakeWorld.link), .verifying(attempt: 0), .playing])
    }

    func testAForegroundRequestSaysSoInTheOpeningLine() async {
        let world = FakeWorld()
        let foreground = MediaRequest(query: "lucid dreams", searchURL: request.searchURL,
                                      domainLock: "youtube.com", foreground: true)
        let final = await MediaRunDriver(request: foreground, world: world).run()
        XCTAssertEqual(final, .playing)
        XCTAssertEqual(world.shown.map(\.line).first, "opening youtube for lucid dreams.")
    }

    func testRecordsAreNumberedInOrderAndTimed() async {
        let world = FakeWorld()
        _ = await run(world)
        XCTAssertEqual(world.records.map(\.index), Array(1...world.records.count))
        XCTAssertEqual(world.records.map(\.millisSinceStart), world.records.map(\.millisSinceStart).sorted())
        XCTAssertEqual(world.records.last?.step, "playing")
        let consent = world.records.compactMap(\.consent)
        XCTAssertEqual(consent.map(\.answer), ["yes"])
        XCTAssertEqual(world.records.first { $0.step == "verifying0" }?.effect, .unverifiable)
    }

    func testPageTextNeverReachesALineOrARecord() async {
        for tweak: (FakeWorld) -> Void in [
            { _ in },
            { $0.consentAnswer = .consentNo },
            { $0.linkList = { _ in [FakeWorld.link] }; $0.buttons = { _ in ["Play"] } },
        ] {
            let world = FakeWorld()
            tweak(world)
            _ = await run(world)
            for line in world.shown.map(\.line) {
                XCTAssertFalse(line.contains("Juice"), line)
            }
            for record in world.records {
                XCTAssertFalse("\(record)".contains("Juice"), "\(record)")
            }
        }
    }

    // MARK: - consent

    func testDeclineStopsWithoutPressing() async {
        let world = FakeWorld()
        world.consentAnswer = .consentNo
        let final = await run(world)
        XCTAssertEqual(final, .stopped(.declined))
        XCTAssertEqual(world.linkPressCount, 0)
        XCTAssertEqual(world.shown.last?.line, "okay, i won't play it.")
    }

    func testConsentTimeoutStopsWithoutPressing() async {
        let world = FakeWorld()
        world.consentAnswer = .consentTimeout
        let final = await run(world)
        XCTAssertEqual(final, .stopped(.consentTimeout))
        XCTAssertEqual(world.linkPressCount, 0)
    }

    func testInterruptDuringAskingIsIgnored() async {
        let world = FakeWorld()
        world.duringAsk = { $0.queuedInterrupt = .userInput }
        let final = await run(world)
        XCTAssertEqual(final, .playing)
        XCTAssertEqual(world.linkPressCount, 1)
    }

    // MARK: - the target

    func testTargetMovedAfterConsentHandsOffWithoutPressing() async {
        let world = FakeWorld()
        world.linkList = { world in
            let moved = LinkCandidate(label: FakeWorld.label, url: FakeWorld.link.url,
                                      frame: FakeWorld.link.frame.offsetBy(dx: 0, dy: 50))
            return world.askCount == 0 ? [FakeWorld.link] : [moved]
        }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.targetChanged))
        XCTAssertEqual(world.linkPressCount, 0)
    }

    func testTargetGoneAfterConsentHandsOffWithoutPressing() async {
        let world = FakeWorld()
        world.linkList = { $0.askCount == 0 ? [FakeWorld.link] : [] }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.targetChanged))
        XCTAssertEqual(world.linkPressCount, 0)
    }

    func testSmallMoveAfterConsentStillPresses() async {
        let world = FakeWorld()
        world.linkList = { world in
            let nudged = LinkCandidate(label: FakeWorld.label, url: FakeWorld.link.url,
                                       frame: FakeWorld.link.frame.offsetBy(dx: 0, dy: 6))
            return world.askCount == 0 ? [FakeWorld.link] : [nudged]
        }
        let final = await run(world)
        XCTAssertEqual(final, .playing)
        XCTAssertEqual(world.linkPressCount, 1)
    }

    func testSameTargetToleratesEightPointsPerEdgeAndNoMore() {
        let link = FakeWorld.link
        func moved(_ dx: CGFloat, width: CGFloat = 0) -> LinkCandidate {
            LinkCandidate(label: link.label, url: link.url,
                          frame: CGRect(x: link.frame.minX + dx, y: link.frame.minY,
                                        width: link.frame.width + width, height: link.frame.height))
        }
        XCTAssertTrue(MediaRunDriver.isSameTarget(moved(8), link))
        XCTAssertFalse(MediaRunDriver.isSameTarget(moved(9), link))
        XCTAssertFalse(MediaRunDriver.isSameTarget(moved(0, width: 9), link))
        let otherLabel = LinkCandidate(label: "x", url: link.url, frame: link.frame)
        XCTAssertFalse(MediaRunDriver.isSameTarget(otherLabel, link))
    }

    // MARK: - verifying

    func testNoPauseThenPlayPressWorks() async {
        let world = FakeWorld()
        world.buttons = { $0.playPressCount > 0 ? ["Pause (k)"] : ["Play (k)"] }
        let final = await run(world)
        XCTAssertEqual(final, .playing)
        XCTAssertEqual(world.playPressCount, 1)
        XCTAssertEqual(world.linkPressCount, 1)
        XCTAssertTrue(world.records.contains { $0.step == "playPress" })
    }

    func testNoPauseTwiceHandsOffDidNotStart() async {
        let world = FakeWorld()
        world.buttons = { _ in ["Play (k)"] }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.didNotStart))
        XCTAssertEqual(world.playPressCount, 1)
    }

    func testPlayButtonNotFoundStillPollsAgainThenHandsOff() async {
        let world = FakeWorld()
        world.buttons = { _ in ["Settings"] }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.didNotStart))
        XCTAssertEqual(world.playPressCount, 0)
    }

    func testPageThatNeverBecomesAWatchPageHandsOffDidNotOpen() async {
        let world = FakeWorld()
        world.pageURLs = { _ in FakeWorld.resultsURL }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.didNotOpen))
        XCTAssertEqual(world.linkPressCount, 1)
    }

    func testInterruptDuringVerifyingStops() async {
        let world = FakeWorld()
        world.interruptWhen = { $0.linkPressed ? .userInput : nil }
        let final = await run(world)
        XCTAssertEqual(final, .stopped(.userInput))
    }

    func testPushToTalkDuringVerifyingStops() async {
        let world = FakeWorld()
        world.interruptWhen = { $0.linkPressed ? .pushToTalk : nil }
        let final = await run(world)
        XCTAssertEqual(final, .stopped(.pushToTalk))
    }

    func testStopButtonDuringVerifyingStopsWithTheStopLine() async {
        let world = FakeWorld()
        world.interruptWhen = { $0.linkPressed ? .stopButton : nil }
        let final = await run(world)
        XCTAssertEqual(final, .stopped(.stopButton))
        XCTAssertEqual(world.shown.last?.line, "stopped.")
    }

    // MARK: - opening and locating

    func testNeverReachingTheResultsPageHandsOffDidNotOpen() async {
        let world = FakeWorld()
        world.pageURLs = { _ in "https://www.google.com/" }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.didNotOpen))
        XCTAssertEqual(world.askCount, 0)
        XCTAssertGreaterThanOrEqual(world.clock, AgentCaps().pageLoadSeconds)
    }

    /// The results page appears at `seconds` of fake clock after the open.
    private func worldWithResultsAt(seconds: Double) -> FakeWorld {
        let world = FakeWorld()
        world.pageURLs = { $0.linkPressed ? FakeWorld.watchURL : ($0.clock >= seconds ? FakeWorld.resultsURL : nil) }
        return world
    }

    func testColdStartWaitsForTheColdCapAndReachesThePlayingFlow() async {
        let world = worldWithResultsAt(seconds: 10)
        world.browserRunning = false
        let final = await run(world)
        XCTAssertEqual(final, .playing)
        XCTAssertEqual(world.askCount, 1)
        XCTAssertTrue(world.openFailedWaits.isEmpty)
    }

    func testWarmBrowserStillTimesOutAtTheShortCap() async {
        let world = worldWithResultsAt(seconds: 10)
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.didNotOpen))
        XCTAssertEqual(world.askCount, 0)
        XCTAssertLessThan(world.clock, AgentCaps().pageLoadColdSeconds)
        XCTAssertEqual(world.openFailedWaits.count, 1)
        XCTAssertGreaterThanOrEqual(world.openFailedWaits[0], AgentCaps().pageLoadSeconds)
    }

    func testColdStartThatNeverLoadsTimesOutAtTheColdCapAndReportsOnce() async {
        let world = FakeWorld()
        world.browserRunning = false
        world.pageURLs = { _ in nil }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.didNotOpen))
        XCTAssertGreaterThanOrEqual(world.clock, AgentCaps().pageLoadColdSeconds)
        XCTAssertEqual(world.openFailedWaits.count, 1)
        XCTAssertGreaterThanOrEqual(world.openFailedWaits[0], AgentCaps().pageLoadColdSeconds)
    }

    func testTheWallClockStillBoundsAColdStart() async {
        let world = FakeWorld()
        world.browserRunning = false
        world.pageURLs = { _ in nil }
        let caps = AgentCaps(wallClockSeconds: 8)
        let final = await run(world, caps: caps)
        XCTAssertEqual(final, .capped(.time))
        XCTAssertLessThan(world.clock, caps.pageLoadColdSeconds)
        XCTAssertTrue(world.openFailedWaits.isEmpty)
    }

    func testNoVideoLinksHandsOffNoResultAfterTheRetries() async {
        let world = FakeWorld()
        world.linkList = { _ in [] }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.noResult))
        XCTAssertEqual(world.linksCalls, 1 + MediaRunDriver.locateRetries)
        XCTAssertEqual(world.askCount, 0)
    }

    func testLinksThatAppearOnARetryAreUsed() async {
        let world = FakeWorld()
        world.linkList = { $0.linksCalls < 3 ? [] : [FakeWorld.link] }
        let final = await run(world)
        XCTAssertEqual(final, .playing)
    }

    func testOffDomainPageAfterTheResultsLoadedHandsOff() async {
        let world = FakeWorld()
        world.pageURLs = { $0.pageURLCalls == 1 ? FakeWorld.resultsURL : "https://example.com/ad" }
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.offDomain))
        XCTAssertEqual(world.askCount, 0)
    }

    func testChromeMissingHandsOff() async {
        let world = FakeWorld()
        world.chromeInstalled = false
        let final = await run(world)
        XCTAssertEqual(final, .handoff(.chromeMissing))
        XCTAssertEqual(world.shown.last?.line, "i need google chrome for this, and i can't find it.")
    }

    // MARK: - caps

    func testWallClockCapsTheRun() async {
        let world = FakeWorld()
        world.pageURLs = { _ in nil }
        let final = await run(world, caps: AgentCaps(wallClockSeconds: 3))
        XCTAssertEqual(final, .capped(.time))
    }

    func testWallClockExpiringDuringAskingPressesNothing() async {
        let world = FakeWorld()
        world.duringAsk = { $0.clock += 100 }
        let final = await run(world)
        XCTAssertEqual(final, .capped(.time))
        XCTAssertEqual(world.linkPressCount, 0)
    }

    func testStepCapStopsTheRun() async {
        let world = FakeWorld()
        let final = await run(world, caps: AgentCaps(maxSteps: 1))
        XCTAssertEqual(final, .capped(.steps))
        XCTAssertEqual(world.linkPressCount, 0)
    }
}
