//
//  BackgroundWindowActionsTests.swift
//  LocalClickyActionsTests
//
//  Deterministic, 100% offline unit tests for TASK-100's BackgroundDrivePolicy,
//  BackgroundPointerGeometry, and WindowCacheTTLTable (no live windows,
//  Accessibility permissions, or wall-clock sleeps).
//

import CoreGraphics
import Foundation
import LocalBrainKit
@testable import LocalClickyActions
import XCTest

final class BackgroundWindowActionsTests: XCTestCase {

    // MARK: - 1. BackgroundDrivePolicy Classification

    func testClassifyWeChatAsReadOnlyGuardedByBundleIDAndNames() {
        let byBundle = BackgroundDrivePolicy.classify(
            bundleID: "com.tencent.xinwechat",
            appName: "SomethingElse"
        )
        guard case .readOnlyGuarded = byBundle else {
            return XCTFail("Expected .readOnlyGuarded for com.tencent.xinwechat, got \(byBundle)")
        }

        for name in ["WeChat", "wechat", "Weixin", "微信", "WeChat.app"] {
            let byName = BackgroundDrivePolicy.classify(bundleID: nil, appName: name)
            guard case .readOnlyGuarded = byName else {
                return XCTFail("Expected .readOnlyGuarded for app name \(name), got \(byName)")
            }
        }

        // Read-only guard must win even if Electron or canvas/drag flags are true.
        let precedence = BackgroundDrivePolicy.classify(
            bundleID: "com.tencent.xinwechat",
            appName: "WeChat",
            isElectronBundle: true,
            isCanvasOrDragAction: true
        )
        guard case .readOnlyGuarded = precedence else {
            return XCTFail("Expected .readOnlyGuarded precedence over Electron/canvas, got \(precedence)")
        }
    }

    func testClassifyBrowsersAsForegroundRequired() {
        let browserBundles = [
            "com.google.Chrome",
            "com.google.Chrome.canary",
            "com.apple.Safari",
            "com.apple.SafariTechnologyPreview",
            "company.thebrowser.Browser",
            "org.mozilla.firefox",
            "com.brave.Browser",
            "com.microsoft.edgemac",
            "app.zen-browser.zen",
            "com.vivaldi.Vivaldi",
            "com.operasoftware.Opera",
            "org.chromium.Chromium",
            "com.kagi.kagimacOS",
        ]

        for bundleID in browserBundles {
            XCTAssertTrue(
                BackgroundDrivePolicy.isBrowser(bundleID: bundleID),
                "Expected \(bundleID) to be recognized as a browser"
            )
            let capability = BackgroundDrivePolicy.classify(bundleID: bundleID, appName: nil)
            guard case .foregroundRequired = capability else {
                return XCTFail("Expected .foregroundRequired for browser \(bundleID), got \(capability)")
            }
        }
    }

    func testClassifyElectronAndCanvasActionsAsForegroundRequired() {
        let electronCapability = BackgroundDrivePolicy.classify(
            bundleID: "com.tinyspeck.slackmacgap",
            appName: "Slack",
            isElectronBundle: true
        )
        guard case .foregroundRequired = electronCapability else {
            return XCTFail("Expected .foregroundRequired for Electron app, got \(electronCapability)")
        }

        let canvasCapability = BackgroundDrivePolicy.classify(
            bundleID: "com.apple.Notes",
            appName: "Notes",
            isCanvasOrDragAction: true
        )
        guard case .foregroundRequired = canvasCapability else {
            return XCTFail("Expected .foregroundRequired for canvas/drag action, got \(canvasCapability)")
        }
    }

    func testClassifyNativeMacAppsAsBackgroundNative() {
        let nativeApps: [(bundleID: String, appName: String)] = [
            ("com.apple.finder", "Finder"),
            ("com.apple.Notes", "Notes"),
            ("com.apple.calculator", "Calculator"),
            ("com.apple.TextEdit", "TextEdit"),
            ("com.apple.Preview", "Preview"),
            ("com.apple.mail", "Mail"),
        ]

        for app in nativeApps {
            XCTAssertFalse(BackgroundDrivePolicy.isBrowser(bundleID: app.bundleID))
            XCTAssertFalse(BackgroundDrivePolicy.isReadOnlyGuarded(bundleID: app.bundleID, appName: app.appName))
            XCTAssertEqual(
                BackgroundDrivePolicy.classify(bundleID: app.bundleID, appName: app.appName),
                .backgroundNative,
                "Expected .backgroundNative for \(app.appName)"
            )
        }
    }

    // MARK: - 2. BackgroundPointerGeometry

    func testGlobalToWindowLocalInsideEdgesAndOutsideRejection() {
        let frame = CGRect(x: 100, y: 200, width: 400, height: 300)

        // Inside
        XCTAssertEqual(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 250, y: 325),
                windowFrameCG: frame
            ),
            CGPoint(x: 150, y: 125)
        )

        // Top-left and bottom-right inclusive edges
        XCTAssertEqual(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 100, y: 200),
                windowFrameCG: frame
            ),
            CGPoint(x: 0, y: 0)
        )
        XCTAssertEqual(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 500, y: 500),
                windowFrameCG: frame
            ),
            CGPoint(x: 400, y: 300)
        )

        // Outside rejection
        XCTAssertNil(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 99.5, y: 250),
                windowFrameCG: frame
            )
        )
        XCTAssertNil(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 500.5, y: 250),
                windowFrameCG: frame
            )
        )
        XCTAssertNil(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 250, y: 199.5),
                windowFrameCG: frame
            )
        )
        XCTAssertNil(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 250, y: 500.5),
                windowFrameCG: frame
            )
        )

        // Empty/invalid frame rejection
        XCTAssertNil(
            BackgroundPointerGeometry.globalToWindowLocal(
                globalCGPoint: CGPoint(x: 100, y: 200),
                windowFrameCG: CGRect(x: 100, y: 200, width: 0, height: 300)
            )
        )
    }

    func testCompensatedNSEventLocationFlipsYByPrimaryScreenHeight() {
        let compensated = BackgroundPointerGeometry.compensatedNSEventLocation(
            localTopLeft: CGPoint(x: 142, y: 88),
            primaryScreenHeight: 1117
        )
        XCTAssertEqual(compensated.x, 142, accuracy: 0.0001)
        XCTAssertEqual(compensated.y, 1029, accuracy: 0.0001)

        let topEdge = BackgroundPointerGeometry.compensatedNSEventLocation(
            localTopLeft: CGPoint(x: 0, y: 0),
            primaryScreenHeight: 900
        )
        XCTAssertEqual(topEdge, CGPoint(x: 0, y: 900))
    }

    func testNextScrollBarValueDirectionalSignsAndClamping() {
        // Default 1.0 page -> step = 0.25
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.30, direction: .down, pages: 1.0),
            0.55,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.30, direction: .right, pages: 1.0),
            0.55,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.30, direction: .up, pages: 1.0),
            0.05,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.30, direction: .left, pages: 1.0),
            0.05,
            accuracy: 0.0001
        )

        // Clamping at 0.0 and 1.0
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.90, direction: .down, pages: 1.0),
            1.0,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.10, direction: .up, pages: 1.0),
            0.0,
            accuracy: 0.0001
        )

        // Step clamping: tiny pages >= 0.05, huge pages <= 0.95
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.50, direction: .down, pages: 0.01),
            0.55,
            accuracy: 0.0001
        )
        XCTAssertEqual(
            BackgroundPointerGeometry.nextScrollBarValue(current: 0.0, direction: .down, pages: 10.0),
            0.95,
            accuracy: 0.0001
        )
    }

    // MARK: - 3. WindowCacheTTLTable

    func testWindowCacheTTLHitMissAndInvalidation() {
        var table = WindowCacheTTLTable<String>(ttlSeconds: 30.0)
        table.set("win-101", for: 101, now: 100.0)
        table.set("win-202", for: 202, now: 100.0)

        // Hit within 30 s
        XCTAssertEqual(table.get(windowID: 101, now: 129.9), "win-101")
        XCTAssertEqual(table.get(windowID: 202, now: 115.0), "win-202")

        // Miss at/after 30 s
        XCTAssertNil(table.get(windowID: 101, now: 130.0))
        XCTAssertNil(table.get(windowID: 202, now: 135.0))
        XCTAssertEqual(table.count, 0)

        // Explicit invalidate(windowID:)
        table.set("win-101", for: 101, now: 200.0)
        table.set("win-202", for: 202, now: 200.0)
        table.invalidate(windowID: 101)
        XCTAssertNil(table.get(windowID: 101, now: 201.0))
        XCTAssertEqual(table.get(windowID: 202, now: 201.0), "win-202")

        // Explicit invalidateAll()
        table.invalidateAll()
        XCTAssertNil(table.get(windowID: 202, now: 201.0))
        XCTAssertEqual(table.count, 0)
    }
}
