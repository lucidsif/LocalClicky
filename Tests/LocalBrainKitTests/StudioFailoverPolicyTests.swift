import XCTest
@testable import LocalBrainKit

final class StudioFailoverPolicyTests: XCTestCase {
    func testFailsOverFromStudioOrPiT3OnUnreachableOrTransportFailureBeforeFirstToken() {
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .providerNotReady(.studioBroker, "connection refused"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .providerNotReady(.piT3, "worker busy"),
                backend: .piT3,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("HTTP 503: Studio overloaded"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("timed out"),
                backend: .piT3,
                enabled: true,
                receivedAnyToken: false
            )
        )
    }

    func testDoesNotFailOverWhenDisabledOrAfterTokensStarted() {
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("HTTP 503"),
                backend: .studioBroker,
                enabled: false,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("stream reset"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: true
            )
        )
    }

    func testDoesNotFailOverOnCancelSecurityOrAlreadyOnMaple() {
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .cancelled,
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .securityViolation("blocked"),
                backend: .piT3,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToMaple(
                error: .transportFailure("timeout"),
                backend: .piMaple,
                enabled: true,
                receivedAnyToken: false
            )
        )
    }

    func testBusyTimeoutsDifferBetweenTextAndVisionRoles() {
        XCTAssertEqual(StudioFailoverPolicy.busyTimeoutSeconds(for: .chat), 6.0)
        XCTAssertEqual(StudioFailoverPolicy.busyTimeoutSeconds(for: .vision), 9.0)
        XCTAssertEqual(StudioFailoverPolicy.busyTimeoutSeconds(for: .grounding), 9.0)
    }

    func testMapleStrictModeNeverFallsBackToStudioOrPiT3ForVision() {
        XCTAssertFalse(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .piMaple))
        XCTAssertTrue(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .studioBroker))
        XCTAssertTrue(StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: .piT3))
    }
}
