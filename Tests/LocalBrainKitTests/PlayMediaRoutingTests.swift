import XCTest
@testable import LocalBrainKit

final class PlayMediaRoutingTests: XCTestCase {
    private let context = ConversationRouter.Context(visionModeSelected: true, screenAvailable: true,
                                                     previousTurnUsedScreen: false, hasConversationHistory: false)

    private func route(_ words: String) -> ConversationRoute {
        ConversationRouter.route(transcript: words, context: context)
    }

    func testPlayAVideoOnYouTubeRoutesToPlayMedia() {
        for words in ["go to youtube and play lucid dreams by juice wrld", "play lucid dreams on youtube",
                      "open youtube and play a video"] {
            XCTAssertEqual(route(words), .playMedia, words)
        }
    }

    func testNeighbouringRoutesAreUnchanged() {
        XCTAssertEqual(route("play despacito on spotify"), .spotify)
        XCTAssertEqual(route("search youtube for cats"), .text)
        XCTAssertEqual(route("open youtube"), .browserCommand)
        XCTAssertNotEqual(route("play the video"), .playMedia)
    }

    func testAPointingQuestionStaysPointing() {
        XCTAssertEqual(route("where do i click to play the video on youtube"), .screenPoint)
    }

    func testDrawingRoutingPassesPlayMediaThrough() {
        for words in ["go to youtube and play lucid dreams", "open youtube and play a video"] {
            XCTAssertEqual(DrawingRouting.route(transcript: words, context: context, hasUsableInk: false,
                                                drawingEnabled: true), .playMedia, words)
        }
    }
}
