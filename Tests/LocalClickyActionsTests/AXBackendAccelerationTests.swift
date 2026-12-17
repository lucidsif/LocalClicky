//
//  AXBackendAccelerationTests.swift
//  LocalClickyActionsTests
//
//  Deterministic, 100% offline unit tests for TASK-68's pure-Swift AXBackend
//  acceleration layer (zero live Accessibility permission or wall-clock sleep).
//

import ApplicationServices
import CoreGraphics
import Foundation
import LocalBrainKit
import LocalClickyActions
import XCTest

final class AXBackendAccelerationTests: XCTestCase {

    // MARK: - 1. AXSecureFieldGate & Safe Batch Attribute Invariants

    func testSafeBatchAttributesExcludeAllForbiddenAndSensitiveAttributes() {
        let forbidden: Set<String> = [
            "AXValue",
            kAXValueAttribute,
            "AXSelectedText",
            kAXSelectedTextAttribute,
            kAXFocusedAttribute,
            "AXFocused",
            "AXRaise",
            kAXRaiseAction,
            "AXFrontmost",
            kAXFrontmostAttribute,
        ]

        let batchSet = Set(AXSnapshotReadCache.safeBatchAttributes)
        XCTAssertEqual(
            batchSet.count,
            AXSnapshotReadCache.safeBatchAttributes.count,
            "safeBatchAttributes should not contain duplicate attribute names"
        )
        XCTAssertTrue(
            batchSet.isDisjoint(with: forbidden),
            "safeBatchAttributes must never contain sensitive or focus-stealing attributes: \(batchSet.intersection(forbidden))"
        )
        XCTAssertTrue(
            batchSet.isDisjoint(with: AXSecureFieldGate.sensitiveValueAttributes),
            "safeBatchAttributes must never overlap AXSecureFieldGate.sensitiveValueAttributes"
        )
        XCTAssertTrue(batchSet.contains(kAXRoleAttribute))
        XCTAssertTrue(batchSet.contains(kAXSubroleAttribute))

        let liveVerifySet = Set(AXStaleLabelGuard.liveVerificationAttributes)
        XCTAssertTrue(
            liveVerifySet.isDisjoint(with: forbidden),
            "liveVerificationAttributes must never contain sensitive or focus-stealing attributes: \(liveVerifySet.intersection(forbidden))"
        )
    }

    func testSecureFieldGateDetectsRoleAndSubroleAndAllowsNormalFields() {
        XCTAssertTrue(AXSecureFieldGate.isSecureTextField(role: "AXSecureTextField", subrole: nil))
        XCTAssertTrue(AXSecureFieldGate.isSecureTextField(role: "AXTextField", subrole: kAXSecureTextFieldSubrole))
        XCTAssertTrue(AXSecureFieldGate.isSecureTextField(role: nil, subrole: kAXSecureTextFieldSubrole))
        XCTAssertTrue(isSecureTextField(role: "AXSecureTextField", subrole: nil))
        XCTAssertTrue(isSecureTextField(role: "AXTextField", subrole: kAXSecureTextFieldSubrole))

        XCTAssertFalse(AXSecureFieldGate.isSecureTextField(role: "AXTextField", subrole: nil))
        XCTAssertFalse(AXSecureFieldGate.isSecureTextField(role: "AXTextField", subrole: kAXSearchFieldSubrole))
        XCTAssertFalse(AXSecureFieldGate.isSecureTextField(role: "AXStaticText", subrole: nil))
        XCTAssertFalse(AXSecureFieldGate.isSecureTextField(role: nil, subrole: nil))
        XCTAssertFalse(isSecureTextField(role: "AXTextField", subrole: nil))
    }

    func testSecureFieldGateAllowsValueReadOnlyForConfirmedNonSecureRoles() {
        XCTAssertFalse(AXSecureFieldGate.allowsValueRead(role: nil, subrole: nil))
        XCTAssertFalse(AXSecureFieldGate.allowsValueRead(role: "", subrole: nil))
        XCTAssertFalse(AXSecureFieldGate.allowsValueRead(role: "AXSecureTextField", subrole: nil))
        XCTAssertFalse(AXSecureFieldGate.allowsValueRead(role: "AXTextField", subrole: kAXSecureTextFieldSubrole))
        XCTAssertFalse(AXSecureFieldGate.allowsValueRead(role: nil, subrole: kAXSecureTextFieldSubrole))

        XCTAssertTrue(AXSecureFieldGate.allowsValueRead(role: "AXTextField", subrole: nil))
        XCTAssertTrue(AXSecureFieldGate.allowsValueRead(role: "AXTextField", subrole: kAXSearchFieldSubrole))
        XCTAssertTrue(AXSecureFieldGate.allowsValueRead(role: "AXStaticText", subrole: nil))
        XCTAssertTrue(AXSecureFieldGate.allowsValueRead(role: "AXTextArea", subrole: nil))
    }

    func testAXNodeAttributesIsSecureMatchesGate() {
        XCTAssertTrue(AXNodeAttributes(role: "AXSecureTextField").isSecure)
        XCTAssertTrue(AXNodeAttributes(role: "AXTextField", subrole: kAXSecureTextFieldSubrole).isSecure)
        XCTAssertFalse(AXNodeAttributes(role: "AXTextField").isSecure)
        XCTAssertFalse(AXNodeAttributes().isSecure)
    }

    // MARK: - 2. AXWrapperPolicy & Transparent Web Wrappers

    func testTransparentWebWrapperSkipsAnonymousNonActionableContainers() {
        XCTAssertEqual(AXWrapperPolicy.maxPhysicalDepth, 48)

        for role in ["AXGroup", "AXGenericElement", "AXDiv"] {
            XCTAssertTrue(
                isTransparentWebWrapper(role: role, title: nil, description: nil, help: nil),
                "Anonymous \(role) should consume 0 logical depth"
            )
            XCTAssertTrue(
                AXWrapperPolicy.isTransparentWebWrapper(
                    role: role,
                    title: "   ",
                    description: "\n\t",
                    help: "",
                    identifier: "layout-wrapper-id",
                    actions: ["AXShowMenu"]
                ),
                "Whitespace-only labels and DOM identifier on non-pressable \(role) should remain transparent"
            )
        }
    }

    func testTransparentWebWrapperRejectsLabeledOrActionableGroups() {
        XCTAssertFalse(isTransparentWebWrapper(role: "AXGroup", title: "Sidebar", description: nil, help: nil))
        XCTAssertFalse(isTransparentWebWrapper(role: "AXGroup", title: nil, description: "Main navigation", help: nil))
        XCTAssertFalse(isTransparentWebWrapper(role: "AXGroup", title: nil, description: nil, help: "Click to expand"))
        XCTAssertFalse(
            isTransparentWebWrapper(
                role: "AXGroup",
                title: nil,
                description: nil,
                help: nil,
                actions: [kAXPressAction]
            )
        )
        XCTAssertFalse(
            AXWrapperPolicy.isTransparentWebWrapper(
                role: "AXDiv",
                title: nil,
                description: nil,
                help: nil,
                actions: ["AXShowMenu", kAXPressAction]
            )
        )
    }

    func testTransparentWebWrapperRejectsInteractiveControlsAndSecureContainers() {
        XCTAssertFalse(isTransparentWebWrapper(role: "AXButton", title: nil, description: nil, help: nil))
        XCTAssertFalse(isTransparentWebWrapper(role: "AXTextField", title: nil, description: nil, help: nil))
        XCTAssertFalse(isTransparentWebWrapper(role: "AXLink", title: nil, description: nil, help: nil))
        XCTAssertFalse(isTransparentWebWrapper(role: "AXStaticText", title: nil, description: nil, help: nil))
        XCTAssertFalse(isTransparentWebWrapper(role: nil, title: nil, description: nil, help: nil))

        let secureGroup = AXNodeAttributes(role: "AXGroup", subrole: kAXSecureTextFieldSubrole)
        XCTAssertFalse(AXWrapperPolicy.isTransparentWebWrapper(attributes: secureGroup, actions: []))

        let plainGroup = AXNodeAttributes(role: "AXGroup")
        XCTAssertTrue(AXWrapperPolicy.isTransparentWebWrapper(attributes: plainGroup, actions: []))
        XCTAssertFalse(AXWrapperPolicy.isTransparentWebWrapper(attributes: plainGroup, actions: [kAXPressAction]))
    }

    // MARK: - 3. AXLabelSynthesizer

    func testLabelSynthesizerJoinsDeduplicatedFragmentsInDocumentOrder() {
        let children: [AXLabelSynthesizer.SyntheticNode] = [
            .init(role: "AXImage", description: "Compose icon"),
            .init(role: "AXGroup", children: [
                .init(role: "AXStaticText", value: "  New   Message  "),
                .init(role: "AXStaticText", value: "new message"), // case-insensitive duplicate
                .init(role: "AXStaticText", title: "Drafts"),
            ]),
            .init(role: "AXImage", title: "Shortcut", help: "Fallback help"),
        ]

        let fragments = AXLabelSynthesizer.synthesizeFragments(from: children)
        XCTAssertEqual(fragments, ["Compose icon", "New Message", "Drafts", "Shortcut"])

        let label = AXLabelSynthesizer.synthesizeLabel(from: children)
        XCTAssertEqual(label, "Compose icon New Message Drafts Shortcut")

        XCTAssertTrue(AXLabelSynthesizer.synthesizableControlRoles.contains("AXButton"))
        XCTAssertTrue(AXLabelSynthesizer.synthesizableControlRoles.contains("AXLink"))
    }

    func testLabelSynthesizerRespectsMaxDepthLimit() {
        XCTAssertEqual(AXLabelSynthesizer.defaultMaxDepth, 3)

        let tree: [AXLabelSynthesizer.SyntheticNode] = [
            .init(role: "AXGroup", children: [ // depth 1
                .init(role: "AXGroup", children: [ // depth 2
                    .init(role: "AXStaticText", value: "Depth Three", children: [ // depth 3
                        .init(role: "AXStaticText", value: "Depth Four Too Deep"), // depth 4
                    ]),
                ]),
            ]),
        ]

        let fragments = AXLabelSynthesizer.synthesizeFragments(from: tree)
        XCTAssertEqual(fragments, ["Depth Three"])
        XCTAssertFalse(fragments.contains("Depth Four Too Deep"))
    }

    func testLabelSynthesizerRespectsMaxVisitedLimit() {
        XCTAssertEqual(AXLabelSynthesizer.defaultMaxVisited, 24)

        // 24 anonymous nodes followed by a 25th labeled node -> 25th must not be visited.
        var overflowChildren = (0..<24).map { _ in AXLabelSynthesizer.SyntheticNode(role: "AXGroup") }
        overflowChildren.append(.init(role: "AXStaticText", value: "Unreachable 25th"))
        XCTAssertEqual(AXLabelSynthesizer.synthesizeFragments(from: overflowChildren), [])

        // 23 anonymous nodes followed by a 24th labeled node -> 24th IS visited.
        var boundaryChildren = (0..<23).map { _ in AXLabelSynthesizer.SyntheticNode(role: "AXGroup") }
        boundaryChildren.append(.init(role: "AXStaticText", value: "Reachable 24th"))
        XCTAssertEqual(AXLabelSynthesizer.synthesizeFragments(from: boundaryChildren), ["Reachable 24th"])
    }

    func testLabelSynthesizerRespectsMaxFragmentsAndMaxCharacters() {
        XCTAssertEqual(AXLabelSynthesizer.defaultMaxFragments, 4)

        let children: [AXLabelSynthesizer.SyntheticNode] = [
            .init(role: "AXStaticText", value: "Alpha"),
            .init(role: "AXStaticText", value: "Beta"),
            .init(role: "AXStaticText", value: "Gamma"),
            .init(role: "AXStaticText", value: "Delta"),
            .init(role: "AXStaticText", value: "Epsilon"),
            .init(role: "AXStaticText", value: "Zeta"),
        ]

        let fragments = AXLabelSynthesizer.synthesizeFragments(from: children)
        XCTAssertEqual(fragments, ["Alpha", "Beta", "Gamma", "Delta"])

        let truncated = AXLabelSynthesizer.synthesizeLabel(from: children, maxCharacters: 10)
        XCTAssertEqual(truncated, "Alpha Beta")

        XCTAssertEqual(AXLabelSynthesizer.synthesizeFragments(from: children, maxDepth: 0), [])
        XCTAssertEqual(AXLabelSynthesizer.synthesizeFragments(from: children, maxVisited: 0), [])
        XCTAssertEqual(AXLabelSynthesizer.synthesizeFragments(from: children, maxFragments: 0), [])
    }

    func testLabelSynthesizerStrictlySkipsSecureTextFieldSubtrees() {
        let children: [AXLabelSynthesizer.SyntheticNode] = [
            .init(role: "AXStaticText", value: "Sign In"),
            .init(
                role: "AXSecureTextField",
                title: "SecretTitle",
                description: "SecretDesc",
                value: "s3cr3t-pass",
                children: [
                    .init(role: "AXStaticText", value: "NestedPasswordText"),
                ]
            ),
            .init(
                role: "AXTextField",
                subrole: kAXSecureTextFieldSubrole,
                title: "SubroleSecretTitle",
                value: "another-secret",
                children: [
                    .init(role: "AXStaticText", value: "NestedSubroleSecret"),
                ]
            ),
            .init(role: "AXStaticText", value: "Continue"),
        ]

        let label = AXLabelSynthesizer.synthesizeLabel(from: children)
        XCTAssertEqual(label, "Sign In Continue")
        XCTAssertFalse(label.contains("Secret"))
        XCTAssertFalse(label.contains("s3cr3t"))
        XCTAssertFalse(label.contains("Password"))
        XCTAssertFalse(label.contains("another-secret"))
    }

    // MARK: - 4. AXStaleLabelGuard

    func testStaleLabelGuardMatchesExactCaseInsensitiveTrimmedAndCombinedLabels() {
        XCTAssertTrue(AXStaleLabelGuard.matches(expectedLabel: "", liveTitle: nil, liveDescription: nil))
        XCTAssertTrue(AXStaleLabelGuard.matches(expectedLabel: "   ", liveTitle: nil, liveDescription: nil))

        XCTAssertTrue(AXStaleLabelGuard.matches(expectedLabel: "Compose", liveTitle: "  compose \n", liveDescription: nil))
        XCTAssertTrue(AXStaleLabelGuard.matches(expectedLabel: "Send   Email", liveTitle: nil, liveDescription: "send email"))
        XCTAssertTrue(
            AXStaleLabelGuard.matches(
                expectedLabel: "Reply All",
                liveTitle: "Reply",
                liveDescription: "All"
            )
        )
    }

    func testStaleLabelGuardMatchesMultiFragmentContainmentAndWholeWordShortLabels() {
        // Multi-fragment containment in either direction (>= 3 chars)
        XCTAssertTrue(
            AXStaleLabelGuard.matches(
                expectedLabel: "Compose New Message",
                liveTitle: "Compose",
                liveDescription: nil
            )
        )
        XCTAssertTrue(
            AXStaleLabelGuard.matches(
                expectedLabel: "Compose",
                liveTitle: "Compose New Message",
                liveDescription: nil
            )
        )

        // Short 2-char label matches by whole word, NOT as a substring inside an unrelated word
        XCTAssertTrue(AXStaleLabelGuard.matches(expectedLabel: "OK", liveTitle: "OK Confirm", liveDescription: nil))
        XCTAssertFalse(AXStaleLabelGuard.matches(expectedLabel: "OK", liveTitle: "Book", liveDescription: nil))
        XCTAssertFalse(AXStaleLabelGuard.matches(expectedLabel: "OK", liveTitle: "Token", liveDescription: nil))
    }

    func testStaleLabelGuardRejectsDriftedOrMissingLiveLabels() {
        XCTAssertFalse(AXStaleLabelGuard.matches(expectedLabel: "Compose", liveTitle: "Delete", liveDescription: nil))
        XCTAssertFalse(AXStaleLabelGuard.matches(expectedLabel: "Compose", liveTitle: "Send", liveDescription: "Send now"))
        XCTAssertFalse(AXStaleLabelGuard.matches(expectedLabel: "Compose", liveTitle: nil, liveDescription: nil))
        XCTAssertFalse(AXStaleLabelGuard.matches(expectedLabel: "Compose", liveTitle: "   ", liveDescription: ""))

        XCTAssertTrue(AXStaleCheckResult.matched.isSafeToPress)
        XCTAssertFalse(AXStaleCheckResult.disabled.isSafeToPress)
        XCTAssertFalse(AXStaleCheckResult.secureField.isSafeToPress)
        XCTAssertFalse(AXStaleCheckResult.unreadable.isSafeToPress)
        XCTAssertFalse(
            AXStaleCheckResult.labelDrifted(
                expected: "Compose",
                liveTitle: "Delete",
                liveDescription: nil
            ).isSafeToPress
        )
    }

    // MARK: - 5. AXElectronEnabler

    func testElectronEnablerIdentifiesChromiumAndElectronAndRejectsNativeApps() throws {
        // Known Chromium & Electron bundle IDs
        let positiveBundleIDs = [
            "com.google.Chrome",
            "com.google.Chrome.canary",
            "org.chromium.Chromium",
            "com.brave.Browser",
            "com.microsoft.edgemac",
            "company.thebrowser.Browser",
            "company.thebrowser.dia",
            "com.microsoft.VSCode",
            "com.tinyspeck.slackmacgap",
            "com.hnc.Discord",
            "notion.id",
            "com.todesktop.230313mzl4w4u92",
            "com.anthropic.claudefordesktop",
        ]
        for bundleID in positiveBundleIDs {
            XCTAssertTrue(
                AXElectronEnabler.isElectronOrChromiumApp(bundleIdentifier: bundleID, bundleURL: nil),
                "Expected \(bundleID) to be recognized as Chromium/Electron"
            )
        }

        // Native non-Chromium/non-Electron apps
        let negativeBundleIDs = [
            "com.apple.Safari",
            "com.apple.finder",
            "com.apple.Notes",
            "com.apple.TextEdit",
            "",
        ]
        for bundleID in negativeBundleIDs {
            XCTAssertFalse(
                AXElectronEnabler.isElectronOrChromiumApp(bundleIdentifier: bundleID, bundleURL: nil),
                "Expected \(bundleID) to be rejected as non-Chromium/non-Electron"
            )
        }
        XCTAssertFalse(AXElectronEnabler.isElectronOrChromiumApp(bundleIdentifier: nil, bundleURL: nil))

        // Unknown bundle ID with Electron Framework.framework inside bundleURL -> detected.
        // Prefer TMPDIR when present so sandboxed test runners always write inside their temp root.
        let tempRoot = ProcessInfo.processInfo.environment["TMPDIR"]
            .flatMap { $0.isEmpty ? nil : URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory
        let tempAppURL = tempRoot
            .appendingPathComponent("LocalClickyTestElectron-\(UUID().uuidString).app", isDirectory: true)
        let frameworkURL = tempAppURL
            .appendingPathComponent("Contents/Frameworks/Electron Framework.framework", isDirectory: true)
        try FileManager.default.createDirectory(at: frameworkURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempAppURL) }

        XCTAssertTrue(
            AXElectronEnabler.isElectronOrChromiumApp(
                bundleIdentifier: "com.example.CustomApp",
                bundleURL: tempAppURL
            )
        )

        // Bundle URL without Electron Framework.framework -> rejected.
        let nonElectronAppURL = tempRoot
            .appendingPathComponent("LocalClickyTestNative-\(UUID().uuidString).app", isDirectory: true)
        try FileManager.default.createDirectory(at: nonElectronAppURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: nonElectronAppURL) }

        XCTAssertFalse(
            AXElectronEnabler.isElectronOrChromiumApp(
                bundleIdentifier: "com.example.NativeApp",
                bundleURL: nonElectronAppURL
            )
        )
    }

    func testElectronEnablerProcessIdentityDistinguishesPIDReuse() {
        let enabler = AXElectronEnabler()
        let firstProcess = AXElectronEnabler.ProcessIdentity(pid: 4242, startSec: 1_700_000_000, startUsec: 123_456)
        let reusedPIDDifferentSec = AXElectronEnabler.ProcessIdentity(pid: 4242, startSec: 1_700_000_099, startUsec: 123_456)
        let reusedPIDDifferentUsec = AXElectronEnabler.ProcessIdentity(pid: 4242, startSec: 1_700_000_000, startUsec: 654_321)

        XCTAssertTrue(enabler.shouldAttempt(identity: firstProcess, now: 10.0))
        XCTAssertFalse(enabler.isEnabled(identity: firstProcess))

        enabler.recordSuccess(identity: firstProcess)
        XCTAssertTrue(enabler.isEnabled(identity: firstProcess))
        XCTAssertFalse(enabler.shouldAttempt(identity: firstProcess, now: 11.0))

        // Same PID with a different startSec or startUsec must NOT be treated as already enabled.
        XCTAssertFalse(enabler.isEnabled(identity: reusedPIDDifferentSec))
        XCTAssertTrue(enabler.shouldAttempt(identity: reusedPIDDifferentSec, now: 12.0))
        XCTAssertFalse(enabler.isEnabled(identity: reusedPIDDifferentUsec))
        XCTAssertTrue(enabler.shouldAttempt(identity: reusedPIDDifferentUsec, now: 12.0))

        // Enabling the reused PID prunes the older instance for that PID.
        enabler.recordSuccess(identity: reusedPIDDifferentSec)
        XCTAssertTrue(enabler.isEnabled(identity: reusedPIDDifferentSec))
        XCTAssertFalse(enabler.isEnabled(identity: firstProcess))
    }

    func testElectronEnablerBackoffOnApiDisabledAndCannotComplete() {
        XCTAssertEqual(AXElectronEnabler.defaultBackoffSeconds, 3.0)
        XCTAssertTrue(AXElectronEnabler.isBackoffErrorCode(AXError.apiDisabled.rawValue))
        XCTAssertTrue(AXElectronEnabler.isBackoffErrorCode(AXError.cannotComplete.rawValue))
        XCTAssertFalse(AXElectronEnabler.isBackoffErrorCode(AXError.attributeUnsupported.rawValue))
        XCTAssertFalse(AXElectronEnabler.isBackoffErrorCode(AXError.success.rawValue))

        let enabler = AXElectronEnabler()
        let procA = AXElectronEnabler.ProcessIdentity(pid: 1001, startSec: 500, startUsec: 10)
        let procB = AXElectronEnabler.ProcessIdentity(pid: 1002, startSec: 500, startUsec: 20)

        // .apiDisabled triggers 3.0 s backoff
        enabler.recordError(identity: procA, axError: AXError.apiDisabled.rawValue, now: 100.0)
        XCTAssertTrue(enabler.isInBackoff(identity: procA, now: 100.0))
        XCTAssertFalse(enabler.shouldAttempt(identity: procA, now: 100.0))
        XCTAssertFalse(enabler.shouldAttempt(identity: procA, now: 101.5))
        XCTAssertFalse(enabler.shouldAttempt(identity: procA, now: 102.999))
        XCTAssertFalse(enabler.isInBackoff(identity: procA, now: 103.0))
        XCTAssertTrue(enabler.shouldAttempt(identity: procA, now: 103.0))

        // .cannotComplete triggers 3.0 s backoff independently on procB
        enabler.recordError(identity: procB, axError: AXError.cannotComplete.rawValue, now: 200.0)
        XCTAssertFalse(enabler.shouldAttempt(identity: procB, now: 202.9))
        XCTAssertTrue(enabler.shouldAttempt(identity: procB, now: 203.0))

        // Non-backoff error does NOT install backoff
        let procC = AXElectronEnabler.ProcessIdentity(pid: 1003, startSec: 500, startUsec: 30)
        enabler.recordError(identity: procC, axError: AXError.attributeUnsupported.rawValue, now: 300.0)
        XCTAssertFalse(enabler.isInBackoff(identity: procC, now: 300.0))
        XCTAssertTrue(enabler.shouldAttempt(identity: procC, now: 300.0))

        // recordSuccess clears backoff; forget(identity:) and forget(pid:) clear state
        enabler.recordError(identity: procA, axError: AXError.apiDisabled.rawValue, now: 400.0)
        XCTAssertTrue(enabler.isInBackoff(identity: procA, now: 401.0))
        enabler.recordSuccess(identity: procA)
        XCTAssertFalse(enabler.isInBackoff(identity: procA, now: 401.0))
        XCTAssertTrue(enabler.isEnabled(identity: procA))

        enabler.forget(identity: procA)
        XCTAssertFalse(enabler.isEnabled(identity: procA))
        XCTAssertTrue(enabler.shouldAttempt(identity: procA, now: 401.0))

        enabler.recordSuccess(identity: procB)
        enabler.forget(pid: procB.pid)
        XCTAssertFalse(enabler.isEnabled(identity: procB))
    }

    // MARK: - 6. AXSettlePoller (Deterministic Fake Clock, 0 Wall-Clock Sleep)

    private final class FakeClock: @unchecked Sendable {
        private let lock = NSLock()
        private var currentMs: Int
        private var tickCount: Int = 0

        init(startMs: Int = 1_000) {
            self.currentMs = startMs
        }

        var nowMs: Int {
            lock.lock(); defer { lock.unlock() }
            return currentMs
        }

        func advance(by ms: UInt64) {
            lock.lock(); defer { lock.unlock() }
            currentMs += Int(ms)
        }

        func nextTick() -> Int {
            lock.lock(); defer { lock.unlock() }
            tickCount += 1
            return tickCount
        }
    }

    func testSettlePollerDetectsNewLayer0WindowAndSettlesAfterStabilityMs() async {
        let clock = FakeClock(startMs: 1_000)
        let baselineWinIDs: Set<CGWindowID> = [100]
        let newWinIDs: Set<CGWindowID> = [100, 200]
        let baselineSig = "wc=1;wt=Main;wf=0,0,800,600;wch=3;f=none"

        let outcome = await AXSettlePoller.poll(
            baselineSignature: baselineSig,
            baselineWindowIDs: baselineWinIDs,
            pollIntervalMs: 30,
            stabilityMs: 150,
            noChangeFastExitMs: 500,
            maxWaitMs: 2500,
            nowMs: { clock.nowMs },
            sleepMs: { ms in clock.advance(by: ms) },
            sample: {
                let elapsed = clock.nowMs - 1_000
                if elapsed < 30 {
                    return AXSettleSample(signature: baselineSig, windowIDs: baselineWinIDs)
                }
                return AXSettleSample(signature: baselineSig, windowIDs: newWinIDs)
            }
        )

        XCTAssertEqual(outcome, AXSettleOutcome(changed: true, newWindowOpened: true, elapsedMs: 180))
    }

    func testSettlePollerSettlesAfterAXSignatureMutationAndStabilityWindow() async {
        let clock = FakeClock(startMs: 5_000)
        let baselineWinIDs: Set<CGWindowID> = [42]
        let baselineSig = "wc=1;wt=Inbox"

        let outcome = await AXSettlePoller.poll(
            baselineSignature: baselineSig,
            baselineWindowIDs: baselineWinIDs,
            pollIntervalMs: 30,
            stabilityMs: 150,
            noChangeFastExitMs: 500,
            maxWaitMs: 2500,
            nowMs: { clock.nowMs },
            sleepMs: { ms in clock.advance(by: ms) },
            sample: {
                let elapsed = clock.nowMs - 5_000
                if elapsed < 30 {
                    return AXSettleSample(signature: baselineSig, windowIDs: baselineWinIDs)
                } else if elapsed < 60 {
                    // Intermediate transient state must reset the 150 ms stability clock.
                    return AXSettleSample(signature: "wc=1;wt=Loading", windowIDs: baselineWinIDs)
                } else {
                    return AXSettleSample(signature: "wc=1;wt=Compose", windowIDs: baselineWinIDs)
                }
            }
        )

        // Final mutation appears at t=60 ms -> settles after 150 ms stability at t=210 ms.
        XCTAssertEqual(outcome, AXSettleOutcome(changed: true, newWindowOpened: false, elapsedMs: 210))
    }

    func testSettlePollerFastExitsWhenNoChangeOccurs() async {
        let clock = FakeClock(startMs: 2_000)
        let baselineWinIDs: Set<CGWindowID> = [7]
        let baselineSig = "wc=1;wt=Static"

        let outcome = await AXSettlePoller.poll(
            baselineSignature: baselineSig,
            baselineWindowIDs: baselineWinIDs,
            pollIntervalMs: 30,
            stabilityMs: 150,
            noChangeFastExitMs: 500,
            maxWaitMs: 2500,
            nowMs: { clock.nowMs },
            sleepMs: { ms in clock.advance(by: ms) },
            sample: {
                AXSettleSample(signature: baselineSig, windowIDs: baselineWinIDs)
            }
        )

        XCTAssertEqual(outcome, AXSettleOutcome(changed: false, newWindowOpened: false, elapsedMs: 500))
    }

    func testSettlePollerHitsMaxWaitHardCapOnContinuousMutation() async {
        let clock = FakeClock(startMs: 3_000)
        let baselineWinIDs: Set<CGWindowID> = [99]

        let outcome = await AXSettlePoller.poll(
            baselineSignature: "tick=0",
            baselineWindowIDs: baselineWinIDs,
            pollIntervalMs: 30,
            stabilityMs: 150,
            noChangeFastExitMs: 500,
            maxWaitMs: 2500,
            nowMs: { clock.nowMs },
            sleepMs: { ms in clock.advance(by: ms) },
            sample: {
                let tick = clock.nextTick()
                return AXSettleSample(signature: "tick=\(tick)", windowIDs: baselineWinIDs)
            }
        )

        XCTAssertEqual(outcome, AXSettleOutcome(changed: true, newWindowOpened: false, elapsedMs: 2500))
    }

    func testSettlePollerTracksClosedWindowWithoutFlaggingNewWindowOpened() async {
        let clock = FakeClock(startMs: 4_000)
        let baselineWinIDs: Set<CGWindowID> = [10, 20]
        let afterCloseWinIDs: Set<CGWindowID> = [10]
        let sig = "wc=1;wt=Main"

        let outcome = await AXSettlePoller.poll(
            baselineSignature: sig,
            baselineWindowIDs: baselineWinIDs,
            pollIntervalMs: 30,
            stabilityMs: 150,
            noChangeFastExitMs: 500,
            maxWaitMs: 2500,
            nowMs: { clock.nowMs },
            sleepMs: { ms in clock.advance(by: ms) },
            sample: {
                let elapsed = clock.nowMs - 4_000
                return AXSettleSample(
                    signature: sig,
                    windowIDs: elapsed < 30 ? baselineWinIDs : afterCloseWinIDs
                )
            }
        )

        XCTAssertEqual(outcome, AXSettleOutcome(changed: true, newWindowOpened: false, elapsedMs: 180))
    }

    func testSettlePollerAdoptsNilBaselineSignatureWithoutFalsePositiveChange() async {
        let clock = FakeClock(startMs: 6_000)
        let baselineWinIDs: Set<CGWindowID> = [55]

        let outcome = await AXSettlePoller.poll(
            baselineSignature: nil,
            baselineWindowIDs: baselineWinIDs,
            pollIntervalMs: 30,
            stabilityMs: 150,
            noChangeFastExitMs: 500,
            maxWaitMs: 2500,
            nowMs: { clock.nowMs },
            sleepMs: { ms in clock.advance(by: ms) },
            sample: {
                AXSettleSample(signature: "wc=1;wt=Adopted", windowIDs: baselineWinIDs)
            }
        )

        XCTAssertEqual(outcome, AXSettleOutcome(changed: false, newWindowOpened: false, elapsedMs: 500))
    }

    // MARK: - Viewport-First Interactive Element Prioritization (Safari & Chrome)

    func testPrioritizedInteractiveIndicesReturnsOnlyVisibleFormInputsOverOffScreenLinks() {
        let windowFrame = CGRect(x: 0, y: 80, width: 1440, height: 820)
        var items: [(frame: CGRect, role: String, label: String, isEditable: Bool)] = []
        // 80 off-screen header/body links scrolled above the viewport (y < 0).
        for i in 0..<80 {
            items.append((
                frame: CGRect(x: 40, y: CGFloat(-2200 + i * 24), width: 160, height: 20),
                role: "AXLink",
                label: "Header Link \(i)",
                isEditable: false
            ))
        }
        // 4 visible bottom-of-page contact form elements inside the viewport.
        let visibleStart = items.count
        items.append((frame: CGRect(x: 120, y: 260, width: 320, height: 36), role: "AXTextField", label: "Full Name", isEditable: true))
        items.append((frame: CGRect(x: 120, y: 320, width: 320, height: 36), role: "AXTextField", label: "Email Address", isEditable: true))
        items.append((frame: CGRect(x: 120, y: 380, width: 320, height: 110), role: "AXTextArea", label: "Message", isEditable: true))
        items.append((frame: CGRect(x: 120, y: 510, width: 140, height: 40), role: "AXButton", label: "Send Message", isEditable: false))

        let selected = AXBackend.prioritizedInteractiveIndices(
            items: items,
            windowFrame: windowFrame,
            maxElements: 60
        )

        XCTAssertEqual(selected, [visibleStart, visibleStart + 1, visibleStart + 2, visibleStart + 3])
    }

    func testPrioritizedInteractiveIndicesPreservesVisibleEditableInputsWhenViewportHasOverSixtyControls() {
        let windowFrame = CGRect(x: 0, y: 80, width: 1440, height: 820)
        var items: [(frame: CGRect, role: String, label: String, isEditable: Bool)] = []
        // 70 visible links at the top of the viewport.
        for i in 0..<70 {
            items.append((
                frame: CGRect(x: CGFloat((i % 7) * 180 + 20), y: CGFloat(100 + (i / 7) * 28), width: 120, height: 20),
                role: "AXLink",
                label: "Link \(i)",
                isEditable: false
            ))
        }
        // 3 visible editable fields near the bottom of the same viewport.
        let nameIdx = items.count
        items.append((frame: CGRect(x: 120, y: 620, width: 300, height: 32), role: "AXTextField", label: "Full Name", isEditable: true))
        let emailIdx = items.count
        items.append((frame: CGRect(x: 120, y: 670, width: 300, height: 32), role: "AXTextField", label: "Email Address", isEditable: true))
        let msgIdx = items.count
        items.append((frame: CGRect(x: 120, y: 720, width: 300, height: 80), role: "AXTextArea", label: "Message", isEditable: true))

        let selected = AXBackend.prioritizedInteractiveIndices(
            items: items,
            windowFrame: windowFrame,
            maxElements: 60
        )

        XCTAssertEqual(selected.count, 60)
        XCTAssertTrue(selected.contains(nameIdx))
        XCTAssertTrue(selected.contains(emailIdx))
        XCTAssertTrue(selected.contains(msgIdx))
    }
}
