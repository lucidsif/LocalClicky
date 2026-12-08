import XCTest
@testable import LocalBrainKit

final class StudioFailoverPolicyTests: XCTestCase {
    func testFailsOverOnStudioUnreachableOrTransportFailureBeforeFirstToken() {
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToPiT3(
                error: .providerNotReady(.studioBroker, "connection refused"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertTrue(
            StudioFailoverPolicy.shouldFailoverToPiT3(
                error: .transportFailure("HTTP 503: Studio overloaded"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
    }

    func testDoesNotFailOverWhenDisabledOrAfterTokensStarted() {
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToPiT3(
                error: .transportFailure("HTTP 503"),
                backend: .studioBroker,
                enabled: false,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToPiT3(
                error: .transportFailure("stream reset"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: true
            )
        )
    }

    func testDoesNotFailOverOnCancelSecurityOrOtherBackends() {
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToPiT3(
                error: .cancelled,
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToPiT3(
                error: .securityViolation("blocked"),
                backend: .studioBroker,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToPiT3(
                error: .transportFailure("timeout"),
                backend: .piT3,
                enabled: true,
                receivedAnyToken: false
            )
        )
        XCTAssertFalse(
            StudioFailoverPolicy.shouldFailoverToPiT3(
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
}
