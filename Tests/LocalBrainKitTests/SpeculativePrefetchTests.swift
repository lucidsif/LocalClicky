import XCTest
@testable import LocalBrainKit

final class SpeculativePrefetchTests: XCTestCase {
    func testShouldPrefetchAXBlocksSensitiveSystemApps() {
        let blockedApps: [(bundleID: String, name: String)] = [
            ("com.apple.Terminal", "Terminal"),
            ("com.apple.keychainaccess", "Keychain Access"),
            ("com.apple.systempreferences", "System Settings"),
            ("com.apple.ActivityMonitor", "Activity Monitor"),
            ("com.apple.DiskUtility", "Disk Utility"),
            ("com.googlecode.iterm2", "iTerm2")
        ]

        for app in blockedApps {
            XCTAssertFalse(
                SpeculativePrefetchPolicy.shouldPrefetchAX(
                    accessibilityGranted: true,
                    frontBundleID: app.bundleID,
                    frontAppName: app.name
                ),
                "Expected AX prefetch to be blocked for \(app.name) (\(app.bundleID))"
            )
        }
    }

    func testShouldPrefetchAXRequiresPermissionAndBundleID() {
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldPrefetchAX(
                accessibilityGranted: false,
                frontBundleID: "com.apple.Safari",
                frontAppName: "Safari"
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldPrefetchAX(
                accessibilityGranted: true,
                frontBundleID: "",
                frontAppName: "Finder"
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldPrefetchAX(
                accessibilityGranted: true,
                frontBundleID: "   ",
                frontAppName: "Finder"
            )
        )
    }

    func testShouldPrefetchAXAllowsStandardUserApps() {
        let allowedApps: [(bundleID: String, name: String)] = [
            ("com.google.Chrome", "Google Chrome"),
            ("com.apple.Safari", "Safari"),
            ("com.apple.Notes", "Notes"),
            ("com.tinyspeck.slackmacgap", "Slack"),
            ("com.apple.finder", "Finder")
        ]

        for app in allowedApps {
            XCTAssertTrue(
                SpeculativePrefetchPolicy.shouldPrefetchAX(
                    accessibilityGranted: true,
                    frontBundleID: app.bundleID,
                    frontAppName: app.name
                ),
                "Expected AX prefetch to be allowed for \(app.name) (\(app.bundleID))"
            )
        }
    }

    func testShouldReuseAcceptsFreshMatchingPrefetch() {
        XCTAssertTrue(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: 0.4,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.google.Chrome",
                currentBundleID: "com.google.chrome",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertTrue(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: SpeculativePrefetchPolicy.maxReuseAgeSeconds,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: true
            )
        )
    }

    func testShouldReuseRejectsStaleInvalidPIDBundleOrMissingCapture() {
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: SpeculativePrefetchPolicy.maxReuseAgeSeconds + 0.01,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: -0.1,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: .nan,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: .infinity,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: 0.5,
                capturedPid: 4242,
                currentPid: 9999,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: 0.5,
                capturedPid: 0,
                currentPid: 0,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: 0.5,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.google.Chrome",
                requiresCapture: true,
                hasCapture: true
            )
        )
        XCTAssertFalse(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: 0.5,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Safari",
                currentBundleID: "com.apple.Safari",
                requiresCapture: true,
                hasCapture: false
            )
        )
    }

    func testShouldReuseAllowsMissingCaptureInAccessibilityOnlyMode() {
        XCTAssertTrue(
            SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: 1.2,
                capturedPid: 4242,
                currentPid: 4242,
                capturedBundleID: "com.apple.Notes",
                currentBundleID: "com.apple.Notes",
                requiresCapture: false,
                hasCapture: false
            )
        )
    }
}
