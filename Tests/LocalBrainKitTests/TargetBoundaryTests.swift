import Foundation
import XCTest

/// Static target-boundary enforcement for the shared libraries (`LocalBrainKit`,
/// `ClickyChromeKit`, and `LocalVoiceKit`) so future app shells can link reusable
/// brain, UI chrome, and local voice stacks without pulling Screen Recording,
/// Accessibility, or synthetic input into the main bundle.
///
/// Note: `LocalVoiceKit` legitimately uses Microphone (`AVCaptureDevice`) and
/// Speech Recognition (`Speech`), so any shell linking `LocalVoiceKit` owns those
/// audio permissions while remaining free of Screen Recording, Accessibility, and
/// synthetic input.
final class TargetBoundaryTests: XCTestCase {

    private static var repoRoot: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent() // LocalBrainKitTests
            .deletingLastPathComponent() // Tests
            .deletingLastPathComponent() // repo root
    }

    private func swiftFiles(under relativeDir: String) throws -> [URL] {
        let dir = Self.repoRoot.appendingPathComponent(relativeDir, isDirectory: true)
        XCTAssertTrue(
            FileManager.default.fileExists(atPath: dir.path),
            "Expected target directory at \(relativeDir)"
        )
        let enumerator = FileManager.default.enumerator(
            at: dir,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        )
        var urls: [URL] = []
        while let url = enumerator?.nextObject() as? URL {
            if url.pathExtension == "swift" {
                urls.append(url)
            }
        }
        return urls.sorted { $0.path < $1.path }
    }

    /// Strips `//` line comments and nested `/* ... */` block comments while
    /// preserving string literals, so explanatory doc/code comments do not cause
    /// false positives while every real `import` or API reference is checked.
    private func stripSwiftComments(_ source: String) -> String {
        let chars = Array(source)
        var out: [Character] = []
        out.reserveCapacity(chars.count)

        var i = 0
        var blockDepth = 0
        var inLineComment = false
        var inString = false
        var escaped = false

        while i < chars.count {
            let c = chars[i]
            let next: Character? = (i + 1 < chars.count) ? chars[i + 1] : nil

            if inLineComment {
                if c == "\n" {
                    inLineComment = false
                    out.append(c)
                }
                i += 1
                continue
            }

            if blockDepth > 0 {
                if c == "/" && next == "*" {
                    blockDepth += 1
                    i += 2
                    continue
                }
                if c == "*" && next == "/" {
                    blockDepth -= 1
                    i += 2
                    continue
                }
                if c == "\n" {
                    out.append(c)
                }
                i += 1
                continue
            }

            if inString {
                out.append(c)
                if escaped {
                    escaped = false
                } else if c == "\\" {
                    escaped = true
                } else if c == "\"" {
                    inString = false
                }
                i += 1
                continue
            }

            if c == "\"" {
                inString = true
                out.append(c)
                i += 1
                continue
            }
            if c == "/" && next == "/" {
                inLineComment = true
                i += 2
                continue
            }
            if c == "/" && next == "*" {
                blockDepth = 1
                i += 2
                continue
            }

            out.append(c)
            i += 1
        }
        return String(out)
    }

    private func assertNoForbiddenCodeTokens(
        under relativeDir: String,
        minimumFileCount: Int,
        forbiddenTokens: [String],
        targetName: String
    ) throws {
        let files = try swiftFiles(under: relativeDir)
        XCTAssertGreaterThanOrEqual(files.count, minimumFileCount, "Expected source files in \(targetName)")

        for file in files {
            let rawSource = try String(contentsOf: file, encoding: .utf8)
            let codeOnly = stripSwiftComments(rawSource)
            for token in forbiddenTokens {
                XCTAssertFalse(
                    codeOnly.contains(token),
                    "\(file.lastPathComponent) in \(targetName) must not reference \(token) in code"
                )
            }
        }
    }

    private static let forbiddenScreenAndAXTokens = [
        "ScreenCaptureKit",
        "LocalClickyActions",
        "ApplicationServices",
        "AXUIElement",
        "CGEvent(",
        "CGEvent.",
        "CGEventCreate",
        "CGEventPost",
        "CGEventSource",
        "CGEventTap",
        "postToPid",
        "SCShareableContent",
        "CGRequestScreenCaptureAccess",
        "AXIsProcessTrusted",
    ]

    func testClickyChromeKitHasNoScreenRecordingAXOrVoiceRuntimeCode() throws {
        try assertNoForbiddenCodeTokens(
            under: "Sources/ClickyChromeKit",
            minimumFileCount: 5,
            forbiddenTokens: Self.forbiddenScreenAndAXTokens + ["CSherpaOnnx", "AVCaptureDevice"],
            targetName: "ClickyChromeKit"
        )
    }

    func testLocalVoiceKitHasNoScreenRecordingAXOrSyntheticInputCode() throws {
        try assertNoForbiddenCodeTokens(
            under: "Sources/LocalVoiceKit",
            minimumFileCount: 10,
            forbiddenTokens: Self.forbiddenScreenAndAXTokens,
            targetName: "LocalVoiceKit"
        )
    }

    func testLocalBrainKitTransitiveDependencyHasNoScreenRecordingAXOrSyntheticInputCode() throws {
        try assertNoForbiddenCodeTokens(
            under: "Sources/LocalBrainKit",
            minimumFileCount: 30,
            forbiddenTokens: Self.forbiddenScreenAndAXTokens,
            targetName: "LocalBrainKit"
        )
    }

    func testDeadLegacyOverlayAndConfigFilesRemainRemoved() {
        let removedPaths = [
            "Sources/LocalClicky/Overlay/CompanionResponseOverlay.swift",
            "Sources/LocalClicky/System/AppBundleConfiguration.swift",
        ]
        for relativePath in removedPaths {
            let fullPath = Self.repoRoot.appendingPathComponent(relativePath).path
            XCTAssertFalse(
                FileManager.default.fileExists(atPath: fullPath),
                "Dead file \(relativePath) should remain removed"
            )
        }
    }
}
