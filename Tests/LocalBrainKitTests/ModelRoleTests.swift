import XCTest
@testable import LocalBrainKit

final class ModelRoleTests: XCTestCase {
    func testTheGroundingRoleNeedsVision() {
        XCTAssertEqual(ModelRole.grounding.requiredCapability, "vision")
        XCTAssertEqual(ModelRole.grounding.displayName, "Pointing model")
        XCTAssertTrue(LocalModels.isLikelyGroundingCapable("qwen2.5-vl-7b"))
        XCTAssertFalse(LocalModels.isLikelyGroundingCapable("moondream"))
    }

    func testRolesAndContextDefaults() {
        XCTAssertEqual(ModelRole.chat.requiredCapability, "completion")
        XCTAssertEqual(ModelRole.chat.displayName, "Text model")
        XCTAssertEqual(ModelRole.vision.requiredCapability, "vision")
        XCTAssertEqual(ModelRole.vision.displayName, "Vision model")
        XCTAssertEqual(Set(ModelRole.allCases), [.chat, .vision, .grounding])
        XCTAssertEqual(LocalModels.defaultBackend, .studioBroker)
        XCTAssertEqual(LocalModels.defaultContextWindow, 8192)
        XCTAssertEqual(LocalModels.textContextWindow, 4096)
        XCTAssertEqual(LocalModels.visionContextWindow, 8192)
    }
}
