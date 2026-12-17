import Foundation
import XCTest
@testable import LocalBrainKit

final class FastPathAndDeploymentModeTests: XCTestCase {

    // MARK: - AdaptiveCapturePolicy (TASK-108)

    func testRoutineAXDriveTurnUses1024pxEdge() {
        XCTAssertEqual(
            AdaptiveCapturePolicy.effectiveLongEdge(
                userCap: 1440,
                stepNumber: 1,
                knownElementCount: 12,
                previousStepHadRetryOrNoChange: false,
                isDetailOrPointingTurn: false
            ),
            1024
        )
    }

    func testSparseAXRetryAndPointingTurnsEscalateTo1280px() {
        // Sparse AX tree (< 3 elements)
        XCTAssertEqual(
            AdaptiveCapturePolicy.effectiveLongEdge(
                userCap: 1440,
                stepNumber: 1,
                knownElementCount: 1
            ),
            1280
        )
        // Previous step had no change / retry
        XCTAssertEqual(
            AdaptiveCapturePolicy.effectiveLongEdge(
                userCap: 1440,
                stepNumber: 2,
                knownElementCount: 25,
                previousStepHadRetryOrNoChange: true
            ),
            1280
        )
        // Explicit pointing / detail turn
        XCTAssertEqual(
            AdaptiveCapturePolicy.effectiveLongEdge(
                userCap: 1600,
                stepNumber: 1,
                knownElementCount: 25,
                isDetailOrPointingTurn: true
            ),
            1280
        )
        // Respects smaller explicit user cap
        XCTAssertEqual(
            AdaptiveCapturePolicy.effectiveLongEdge(
                userCap: 800,
                stepNumber: 2,
                knownElementCount: 0,
                previousStepHadRetryOrNoChange: true
            ),
            800
        )
        // Original (0 / nil): fast 1024px on routine, unscaled nil on detail
        XCTAssertEqual(
            AdaptiveCapturePolicy.effectiveLongEdge(userCap: 0, stepNumber: 1, knownElementCount: 10),
            1024
        )
        XCTAssertNil(
            AdaptiveCapturePolicy.effectiveLongEdge(
                userCap: 0,
                stepNumber: 1,
                knownElementCount: 10,
                isDetailOrPointingTurn: true
            )
        )
    }

    func testStaticScreenReuseKeyMatchesOnlyNonEmptyValidObservations() {
        let a = StaticScreenReuseKey(pid: 42, bundleID: "com.apple.Safari", frameHash: 0x1234abcd, axSignature: "e1|AXButton|Submit")
        let b = StaticScreenReuseKey(pid: 42, bundleID: "com.apple.Safari", frameHash: 0x1234abcd, axSignature: "e1|AXButton|Submit")
        let changedHash = StaticScreenReuseKey(pid: 42, bundleID: "com.apple.Safari", frameHash: 0x9999ffff, axSignature: "e1|AXButton|Submit")
        let zeroHash = StaticScreenReuseKey(pid: 42, bundleID: "com.apple.Safari", frameHash: 0, axSignature: "e1|AXButton|Submit")
        let emptyAX = StaticScreenReuseKey(pid: 42, bundleID: "com.apple.Safari", frameHash: 0x1234abcd, axSignature: "")

        XCTAssertTrue(a.matches(b))
        XCTAssertFalse(a.matches(changedHash))
        XCTAssertFalse(zeroHash.matches(zeroHash))
        XCTAssertFalse(emptyAX.matches(emptyAX))
        XCTAssertFalse(a.matches(nil))
    }

    // MARK: - RuntimeDeploymentMode (TASK-109)

    func testRuntimeDeploymentModePresetsAndInference() {
        let localCfg = RuntimeDeploymentMode.localOnly.configuration
        XCTAssertEqual(localCfg.primaryBackend, .studioBroker)
        XCTAssertEqual(localCfg.driveBackend, .studioBroker)
        XCTAssertFalse(localCfg.autoFailoverToMaple)
        XCTAssertEqual(localCfg.systemOneBackendMode, .auto)
        XCTAssertTrue(localCfg.clearPerRoleBackendOverrides)

        let mapleCfg = RuntimeDeploymentMode.mapleOnly.configuration
        XCTAssertEqual(mapleCfg.primaryBackend, .piMaple)
        XCTAssertEqual(mapleCfg.driveBackend, .piMaple)
        XCTAssertFalse(mapleCfg.autoFailoverToMaple)
        XCTAssertEqual(mapleCfg.systemOneBackendMode, .off)
        XCTAssertTrue(mapleCfg.clearPerRoleBackendOverrides)

        let hybridCfg = RuntimeDeploymentMode.hybrid.configuration
        XCTAssertEqual(hybridCfg.primaryBackend, .studioBroker)
        XCTAssertTrue(hybridCfg.autoFailoverToMaple)
        XCTAssertEqual(hybridCfg.systemOneBackendMode, .auto)

        // Round-trip inference
        XCTAssertEqual(
            RuntimeDeploymentMode.infer(
                activeBackend: .studioBroker,
                roleBackends: [.chat: .studioBroker, .vision: .studioBroker, .grounding: .studioBroker],
                driveBackend: .studioBroker,
                autoFailoverToMaple: false
            ),
            .localOnly
        )
        XCTAssertEqual(
            RuntimeDeploymentMode.infer(
                activeBackend: .piMaple,
                roleBackends: [.chat: .piMaple, .vision: .piMaple, .grounding: .piMaple],
                driveBackend: .piMaple,
                autoFailoverToMaple: false
            ),
            .mapleOnly
        )
        XCTAssertEqual(
            RuntimeDeploymentMode.infer(
                activeBackend: .studioBroker,
                roleBackends: [.chat: .studioBroker, .vision: .studioBroker, .grounding: .studioBroker],
                driveBackend: .studioBroker,
                autoFailoverToMaple: true
            ),
            .hybrid
        )
        // Mixed per-role overrides infer as hybrid even if autoFailover is off
        XCTAssertEqual(
            RuntimeDeploymentMode.infer(
                activeBackend: .studioBroker,
                roleBackends: [.chat: .piMaple, .vision: .studioBroker],
                driveBackend: .studioBroker,
                autoFailoverToMaple: false
            ),
            .hybrid
        )
    }

    // MARK: - VoiceRoutineRegistry & BrowserTabReuseMatcher (TASK-110)

    func testVoiceRoutineRegistryParsesMatchesAndBlocksUnsafeTargets() {
        let markdown = """
        # Custom voice shortcuts
        - "check mail" -> open_url https://mail.example.com/inbox
        - morning notes => open_app Notes
        - "new tab" -> key cmd+t
        - "daily standup" -> drive open Notes and write standup bullets
        - "danger term" -> open_app Terminal
        - "danger quit" -> key cmd+q
        - "danger file" -> open_url file:///etc/passwd
        """

        let routines = VoiceRoutineRegistry.parse(markdown)
        XCTAssertEqual(routines.count, 4)

        let mail = VoiceRoutineRegistry.match("Hey Clicky, please check mail!", in: routines)
        XCTAssertEqual(mail?.action, .openURL(URL(string: "https://mail.example.com/inbox")!))

        let notes = VoiceRoutineRegistry.match("Morning Notes.", in: routines)
        XCTAssertEqual(notes?.action, .openApp("Notes"))

        let tab = VoiceRoutineRegistry.match("new tab", in: routines)
        XCTAssertEqual(tab?.action, .keyCombo("cmd+t"))

        let drive = VoiceRoutineRegistry.match("daily standup", in: routines)
        XCTAssertEqual(drive?.action, .driveTask("open Notes and write standup bullets"))

        // Blocked targets must never be parsed or matched
        XCTAssertNil(VoiceRoutineRegistry.match("danger term", in: routines))
        XCTAssertNil(VoiceRoutineRegistry.match("danger quit", in: routines))
        XCTAssertNil(VoiceRoutineRegistry.match("danger file", in: routines))
    }

    func testVoiceRoutineRegistryMissingFileReturnsEmpty() {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("nonexistent-\(UUID().uuidString)/shortcuts.md")
        XCTAssertTrue(VoiceRoutineRegistry.loadIfPresent(at: missing).isEmpty)
    }

    func testBrowserTabReuseMatcherNormalizesExactHost() {
        XCTAssertTrue(
            BrowserTabReuseMatcher.shouldReuseTab(
                existingURL: "https://www.github.com/org/repo?tab=issues#top",
                targetURL: "https://github.com/notifications"
            )
        )
        XCTAssertFalse(
            BrowserTabReuseMatcher.shouldReuseTab(
                existingURL: "https://mail.google.com/mail/u/0",
                targetURL: "https://calendar.google.com"
            )
        )
        XCTAssertFalse(
            BrowserTabReuseMatcher.shouldReuseTab(
                existingURL: "file:///tmp/index.html",
                targetURL: "file:///tmp/index.html"
            )
        )
    }
}
