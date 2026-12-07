import XCTest
@testable import LocalBrainKit

final class ChatTurnHeaderTests: XCTestCase {
    private func request(turn: String?) throws -> URLRequest {
        let chatRequest = InferenceChatRequest(
            backend: .studioBroker,
            modelId: "qwen2.5-vl-7b",
            messages: [
                .system("s"),
                .user("what is this", images: [Data([0xFF, 0xD8, 0xFF, 0xD9])]),
            ],
            numCtx: 8192,
            temperature: 0.3,
            turn: turn
        )
        return try OpenAICompatClient.buildChatURLRequest(chatRequest)
    }

    func testInkDescribeTurnCarriesTheHeader() throws {
        let request = try request(turn: InferenceTurnHeader.inkDescribe)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Clicky-Turn"), "ink-describe")
    }

    func testInkExplainTurnCarriesTheHeader() throws {
        let request = try request(turn: InferenceTurnHeader.inkExplain)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Clicky-Turn"), "ink-explain")
    }

    func testDriveTurnCarriesTheHeader() throws {
        let request = try request(turn: InferenceTurnHeader.drive)
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-Clicky-Turn"), "drive")
    }

    func testOtherTurnsSendNoHeader() throws {
        let request = try request(turn: nil)
        XCTAssertNil(request.value(forHTTPHeaderField: "X-Clicky-Turn"))
        XCTAssertNil(request.allHTTPHeaderFields?.keys.first { $0.lowercased() == "x-clicky-turn" })
    }

    func testTheHeaderDoesNotChangeTheBodyOrTheOtherHeaders() throws {
        let with = try request(turn: InferenceTurnHeader.inkDescribe)
        let without = try request(turn: nil)
        // Dictionary key order in the serialized JSON is not stable, so compare the decoded bodies.
        let withBody = try JSONSerialization.jsonObject(with: XCTUnwrap(with.httpBody)) as? NSDictionary
        let withoutBody = try JSONSerialization.jsonObject(with: XCTUnwrap(without.httpBody)) as? NSDictionary
        XCTAssertNotNil(withBody)
        XCTAssertEqual(withBody, withoutBody)
        XCTAssertEqual(with.url, without.url)
        XCTAssertEqual(with.httpMethod, "POST")
        XCTAssertEqual(with.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertEqual(with.value(forHTTPHeaderField: "Authorization"), "Bearer local")
    }
}
