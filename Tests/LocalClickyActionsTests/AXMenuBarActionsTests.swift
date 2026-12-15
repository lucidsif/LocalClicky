//
//  AXMenuBarActionsTests.swift
//  LocalClickyActionsTests
//
//  Deterministic, 100% offline unit tests for TASK-75's pure-Swift AXMenuBar
//  path matching, synthetic menu traversal, SendGuard enforcement, and security
//  invariants (zero live Accessibility permission or wall-clock sleep).
//

import CoreGraphics
import Foundation
import LocalBrainKit
@testable import LocalClickyActions
import XCTest

final class AXMenuBarActionsTests: XCTestCase {

    // MARK: - 1. AXMenuPathMatcher

    func testSplitComponentsHandlesDelimitersAndWhitespace() {
        XCTAssertEqual(
            AXMenuPathMatcher.splitComponents("File > Export as PDF..."),
            ["File", "Export as PDF..."]
        )
        XCTAssertEqual(
            AXMenuPathMatcher.splitComponents("File → Export → PDF"),
            ["File", "Export", "PDF"]
        )
        XCTAssertEqual(
            AXMenuPathMatcher.splitComponents("  View / Zoom / Actual Size  "),
            ["View", "Zoom", "Actual Size"]
        )
        XCTAssertEqual(
            AXMenuPathMatcher.splitComponents(" > File → / Export >  "),
            ["File", "Export"]
        )
        XCTAssertEqual(AXMenuPathMatcher.splitComponents("   "), [])
        XCTAssertEqual(AXMenuPathMatcher.splitComponents(" > / → "), [])
    }

    func testNormalizeComponentStripsCaseWhitespaceAndEllipses() {
        XCTAssertEqual(AXMenuPathMatcher.normalizeComponent("Export as PDF..."), "export as pdf")
        XCTAssertEqual(AXMenuPathMatcher.normalizeComponent("Export as PDF…"), "export as pdf")
        XCTAssertEqual(AXMenuPathMatcher.normalizeComponent("  Export   as  PDF ... "), "export as pdf")
        XCTAssertEqual(AXMenuPathMatcher.normalizeComponent("Save As……"), "save as")
        XCTAssertEqual(AXMenuPathMatcher.normalizeComponent("Print"), "print")
        XCTAssertEqual(AXMenuPathMatcher.normalizeComponent("..."), "")
        XCTAssertEqual(AXMenuPathMatcher.normalizeComponent("…"), "")
    }

    func testLeafTitleExtractsFinalComponent() {
        XCTAssertEqual(AXMenuPathMatcher.leafTitle(of: "File > Export as PDF..."), "Export as PDF...")
        XCTAssertEqual(AXMenuPathMatcher.leafTitle(of: "Message → Send"), "Send")
        XCTAssertEqual(AXMenuPathMatcher.leafTitle(of: "File / Move to Trash"), "Move to Trash")
        XCTAssertEqual(AXMenuPathMatcher.leafTitle(of: "Print"), "Print")
        XCTAssertEqual(AXMenuPathMatcher.leafTitle(of: "  >  "), "")
    }

    func testMatchesExactSingleLeafSuffixAndRejectsMismatches() {
        // Exact normalized path match across separators, case, and ellipsis variants.
        XCTAssertTrue(
            AXMenuPathMatcher.matches(
                requestedPath: "File > Export as PDF",
                candidatePath: "File > Export as PDF…"
            )
        )
        XCTAssertTrue(
            AXMenuPathMatcher.matches(
                requestedPath: "file → export as pdf...",
                candidatePath: "File > Export as PDF…"
            )
        )
        XCTAssertTrue(
            AXMenuPathMatcher.matches(
                requestedPath: "File / Export / PDF",
                candidatePath: "File > Export > PDF..."
            )
        )

        // Single-component leaf match.
        XCTAssertTrue(
            AXMenuPathMatcher.matches(
                requestedPath: "Export as PDF",
                candidatePath: "File > Export as PDF…"
            )
        )

        // Suffix component match.
        XCTAssertTrue(
            AXMenuPathMatcher.matches(
                requestedPath: "Export > PDF",
                candidatePath: "File > Export > PDF"
            )
        )
        XCTAssertTrue(
            AXMenuPathMatcher.matches(
                requestedPath: "Export → PDF…",
                candidatePath: "File > Share > Export > PDF..."
            )
        )

        // Mismatches.
        XCTAssertFalse(
            AXMenuPathMatcher.matches(
                requestedPath: "Edit > Export as PDF",
                candidatePath: "File > Export as PDF…"
            )
        )
        XCTAssertFalse(
            AXMenuPathMatcher.matches(
                requestedPath: "File > Export",
                candidatePath: "File > Export > PDF"
            )
        )
        XCTAssertFalse(
            AXMenuPathMatcher.matches(
                requestedPath: "App > File > Export > PDF",
                candidatePath: "File > Export > PDF"
            )
        )
        XCTAssertFalse(
            AXMenuPathMatcher.matches(
                requestedPath: "",
                candidatePath: "File > Print..."
            )
        )
        XCTAssertFalse(
            AXMenuPathMatcher.matches(
                requestedPath: "Export",
                candidatePath: "File > Export as PDF..."
            )
        )
    }

    // MARK: - 2. SyntheticMenuNode Traversal & Resolution

    private func sampleMenuBar() -> [SyntheticMenuNode] {
        [
            SyntheticMenuNode(role: "AXMenuBarItem", title: "Apple", children: [
                SyntheticMenuNode(role: "AXMenu", title: "", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "About This Mac"),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Restart..."),
                ]),
            ]),
            SyntheticMenuNode(role: "AXMenuBarItem", title: "", children: [
                SyntheticMenuNode(role: "AXMenu", title: "", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "Hidden Apple Item"),
                ]),
            ]),
            SyntheticMenuNode(role: "AXMenuBarItem", title: "", children: [
                SyntheticMenuNode(role: "AXMenu", title: "", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "Sleep"),
                ]),
            ]),
            SyntheticMenuNode(role: "AXMenuBarItem", title: "File", children: [
                SyntheticMenuNode(role: "AXMenu", title: "", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "New Window"),
                    SyntheticMenuNode(role: "AXMenuItem", title: "", isEnabled: false), // separator
                    SyntheticMenuNode(role: "AXMenuItem", title: "Export as PDF..."),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Save", isEnabled: false),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Export", children: [
                        SyntheticMenuNode(role: "AXMenu", title: "", children: [
                            SyntheticMenuNode(role: "AXMenuItem", title: "PDF..."),
                            SyntheticMenuNode(role: "AXMenuItem", title: "Markdown"),
                            SyntheticMenuNode(role: "AXMenuItem", title: "Disabled Subitem", isEnabled: false),
                        ]),
                    ]),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Disabled Submenu", isEnabled: false, children: [
                        SyntheticMenuNode(role: "AXMenu", title: "", children: [
                            SyntheticMenuNode(role: "AXMenuItem", title: "Unreachable Child", isEnabled: true),
                        ]),
                    ]),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Move to Trash"),
                ]),
            ]),
            SyntheticMenuNode(role: "AXMenuBarItem", title: "Edit", children: [
                SyntheticMenuNode(role: "AXMenu", title: "", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "Copy"),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Delete"),
                    SyntheticMenuNode(role: "AXSecureTextField", title: "SecretMenuField"),
                ]),
            ]),
            SyntheticMenuNode(role: "AXMenuBarItem", title: "Message", children: [
                SyntheticMenuNode(role: "AXMenu", title: "", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "Send"),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Send (⌘Enter)"),
                    SyntheticMenuNode(role: "AXMenuItem", title: "Reply"),
                ]),
            ]),
        ]
    }

    func testCollectMenuItemsSkipsAppleDisabledSeparatorsAndSecureFields() {
        let items = AXMenuPathMatcher.collectMenuItems(from: sampleMenuBar())
        let paths = items.map(\.path)

        XCTAssertTrue(paths.contains("File > New Window"))
        XCTAssertTrue(paths.contains("File > Export as PDF..."))
        XCTAssertTrue(paths.contains("File > Export > PDF..."))
        XCTAssertTrue(paths.contains("File > Export > Markdown"))
        XCTAssertTrue(paths.contains("Edit > Copy"))
        XCTAssertTrue(paths.contains("Message > Reply"))

        // Apple menu items must never appear.
        XCTAssertFalse(paths.contains { $0.contains("About This Mac") || $0.contains("Restart") })
        XCTAssertFalse(paths.contains { $0.contains("Hidden Apple Item") || $0.contains("Sleep") })

        // Disabled items, disabled submenus, submenu headers, separators, and secure fields skipped.
        XCTAssertFalse(paths.contains("File > Save"))
        XCTAssertFalse(paths.contains("File > Export"))
        XCTAssertFalse(paths.contains("File > Export > Disabled Subitem"))
        XCTAssertFalse(paths.contains("File > Disabled Submenu > Unreachable Child"))
        XCTAssertFalse(paths.contains { $0.contains("SecretMenuField") })
        XCTAssertTrue(items.allSatisfy { $0.isEnabled && !$0.title.isEmpty })
    }

    func testResolveMenuPathAllowsSafeItemsAndHandlesNestedSubmenus() {
        let tree = sampleMenuBar()

        let exact = resolveMenuPath("File > Export as PDF", in: tree)
        XCTAssertEqual(
            exact,
            .matched(AXMenuItemDescriptor(
                path: "File > Export as PDF...",
                title: "Export as PDF...",
                isEnabled: true
            ))
        )

        let leafOnly = resolveMenuPath("Export as PDF", in: tree)
        XCTAssertEqual(leafOnly.descriptor?.path, "File > Export as PDF...")

        let suffix = resolveMenuPath("Export → PDF", in: tree)
        XCTAssertEqual(suffix.descriptor?.path, "File > Export > PDF...")

        let slash = resolveMenuPath("File / Export / Markdown", in: tree)
        XCTAssertEqual(slash.descriptor?.path, "File > Export > Markdown")

        // Disabled item and Apple menu item are skipped.
        XCTAssertEqual(resolveMenuPath("File > Save", in: tree), .notFound)
        XCTAssertEqual(resolveMenuPath("Restart", in: tree), .notFound)
        XCTAssertEqual(resolveMenuPath("Apple > About This Mac", in: tree), .notFound)
        XCTAssertEqual(resolveMenuPath("File > Disabled Submenu > Unreachable Child", in: tree), .notFound)
    }

    func testResolveMenuPathEnforcesSendGuardOnLeafTitles() {
        let tree = sampleMenuBar()

        XCTAssertEqual(
            resolveMenuPath("Message > Send", in: tree),
            .blockedBySendGuard(leafTitle: "Send")
        )
        XCTAssertEqual(
            resolveMenuPath("Message > Send (⌘Enter)", in: tree),
            .blockedBySendGuard(leafTitle: "Send (⌘Enter)")
        )
        XCTAssertEqual(
            resolveMenuPath("Edit > Delete", in: tree),
            .blockedBySendGuard(leafTitle: "Delete")
        )
        XCTAssertEqual(
            resolveMenuPath("File > Move to Trash", in: tree),
            .blockedBySendGuard(leafTitle: "Move to Trash")
        )
        XCTAssertEqual(
            resolveMenuPath("Archive", in: tree),
            .blockedBySendGuard(leafTitle: "Archive")
        )
        XCTAssertEqual(
            resolveMenuPath("Mail → Discard Draft", in: tree),
            .blockedBySendGuard(leafTitle: "Discard Draft")
        )
    }

    func testResolveMenuPathAmbiguityAndPriorityRules() {
        let tree: [SyntheticMenuNode] = [
            SyntheticMenuNode(role: "AXMenuBarItem", title: "File", children: [
                SyntheticMenuNode(role: "AXMenuItem", title: "Export", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "Share", children: [
                        SyntheticMenuNode(role: "AXMenuItem", title: "Copy"),
                    ]),
                ]),
                SyntheticMenuNode(role: "AXMenuItem", title: "Duplicate"),
            ]),
            SyntheticMenuNode(role: "AXMenuBarItem", title: "Edit", children: [
                SyntheticMenuNode(role: "AXMenuItem", title: "Copy"),
                SyntheticMenuNode(role: "AXMenuItem", title: "Duplicate"),
            ]),
            SyntheticMenuNode(role: "AXMenuBarItem", title: "Share", children: [
                SyntheticMenuNode(role: "AXMenuItem", title: "Copy"),
            ]),
        ]

        // Exact full path ("Share > Copy") beats deeper suffix ("File > Export > Share > Copy").
        XCTAssertEqual(
            resolveMenuPath("Share > Copy", in: tree).descriptor?.path,
            "Share > Copy"
        )

        // Suffix ("Export > Share > Copy") uniquely resolves deep submenu.
        XCTAssertEqual(
            resolveMenuPath("Export > Share > Copy", in: tree).descriptor?.path,
            "File > Export > Share > Copy"
        )

        // Single-leaf ("Copy") prefers shallower depth (Edit > Copy, 2 components)
        // over deeper File > Export > Share > Copy (4 components), then earlier menu order (Edit before Share).
        XCTAssertEqual(
            resolveMenuPath("Copy", in: tree).descriptor?.path,
            "Edit > Copy"
        )

        // Equal rank + equal depth ("Duplicate" in File and Edit) picks earliest in menu order.
        XCTAssertEqual(
            resolveMenuPath("Duplicate", in: tree).descriptor?.path,
            "File > Duplicate"
        )
    }

    func testCollectMenuItemsRespectsMaxDepthLimit() {
        let deepTree: [SyntheticMenuNode] = [
            SyntheticMenuNode(role: "AXMenuBarItem", title: "File", children: [
                SyntheticMenuNode(role: "AXMenuItem", title: "Level1", children: [
                    SyntheticMenuNode(role: "AXMenuItem", title: "Level2", children: [
                        SyntheticMenuNode(role: "AXMenuItem", title: "Level3", children: [
                            SyntheticMenuNode(role: "AXMenuItem", title: "Level4Leaf"),
                            SyntheticMenuNode(role: "AXMenuItem", title: "Level4Submenu", children: [
                                SyntheticMenuNode(role: "AXMenuItem", title: "Level5TooDeep"),
                            ]),
                        ]),
                    ]),
                ]),
            ]),
        ]

        let items = AXMenuPathMatcher.collectMenuItems(from: deepTree)
        let paths = items.map(\.path)
        XCTAssertEqual(AXMenuPathMatcher.defaultMaxDepth, 4)
        XCTAssertEqual(paths, ["File > Level1 > Level2 > Level3 > Level4Leaf"])
        XCTAssertFalse(paths.contains { $0.contains("Level5TooDeep") })
    }

    // MARK: - 3. Live AXBackend Pre-Guards & Protocol Default Conformance

    func testAXBackendPressMenuItemRefusesSendGuardImmediately() async {
        let backend = AXBackend()
        let sendResult = await backend.pressMenuItem(path: "Message > Send", pid: 0)
        XCTAssertEqual(sendResult, .noop)

        let deleteResult = await backend.pressMenuItem(path: "Edit > Delete", pid: 0)
        XCTAssertEqual(deleteResult, .noop)

        let emptyResult = await backend.pressMenuItem(path: "   ", pid: 0)
        XCTAssertEqual(emptyResult, .noop)

        let items = await backend.menuBarItems(pid: 0, budget: 0.05)
        XCTAssertEqual(items, [])
    }

    func testActionBackendDefaultMenuBarImplementationsAreNoOp() async {
        struct MinimalStubBackend: ActionBackend {
            func beginWebContentAccess(pid: pid_t) async -> [WebContentSetAttempt] { [] }
            func walkTelemetry(pid: pid_t, budget: TimeInterval) async -> WalkTelemetry? { nil }
            func pageState(pid: pid_t) async -> WebPageState? { nil }
            func walk(pid: pid_t, roles: Set<String>, budget: TimeInterval) async -> [WebElement] { [] }
            func press(_ element: WebElement) async -> ActionEffect { .noop }
            func webAreaStatus(pid: pid_t, preferredDomain: String) async -> WebAreaStatus? { nil }
            func pageURL(pid: pid_t, preferredDomain: String) async -> String? { nil }
            func composeFields(pid: pid_t, service: EmailService, budget: TimeInterval) async -> [ComposeField] { [] }
            func setValue(_ text: String, in field: ComposeField, appending: Bool) async -> Bool { false }
            func messageRows(pid: pid_t, preferredDomain: String, budget: TimeInterval) async -> [WebElement] { [] }
            func readThread(pid: pid_t, preferredDomain: String, budget: TimeInterval) async -> ThreadPage {
                ThreadPage(items: [], replyButton: nil)
            }
            func pressControl(_ element: WebElement) async -> ActionEffect { .noop }
            func readBack(_ element: WebElement) async -> WebElement? { nil }
            func element(at point: CGPoint, pid: pid_t) async -> ScreenElement? { nil }
            func focusedElement(pid: pid_t) async -> ScreenElement? { nil }
            func focusedWindowFrame(pid: pid_t) async -> CGRect? { nil }
            func press(_ element: ScreenElement) async -> ActionEffect { .noop }
            func type(_ text: String, into element: ScreenElement) async -> ActionEffect { .noop }
            func readBack(_ element: ScreenElement) async -> ScreenElement? { nil }
            func lastManualAccessibilityResult(pid: pid_t) -> Int32? { nil }
            func webContentMode(pid: pid_t) -> WebContentAccessMode { .none }
            func endWebContentAccess(pid: pid_t) -> WebContentRestoreReport {
                WebContentRestoreReport(restored: false, axError: nil, readBackAfterRestore: nil)
            }
        }

        let stub: any ActionBackend = MinimalStubBackend()
        let items = await stub.menuBarItems(pid: 1234, budget: 0.25)
        XCTAssertEqual(items, [])
        let effect = await stub.pressMenuItem(path: "File > Export as PDF...", pid: 1234)
        XCTAssertEqual(effect, .noop)
    }

    // MARK: - 4. Security Invariant Scan

    func testAXMenuBarActionsSourceContainsNoForbiddenFocusOrEventTokens() throws {
        let root = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let sourceURL = root.appendingPathComponent("Sources/LocalClickyActions/AXMenuBarActions.swift")
        let source = try String(contentsOf: sourceURL, encoding: .utf8)

        let forbidden = [
            "CGEvent",
            "CGEventPost",
            "postToPid",
            "NSEvent",
            "CGPostKeyboardEvent",
            "CGPostMouseEvent",
            "AXRaise",
            "kAXFocusedAttribute",
            "\"AXFocused\"",
            "kAXFrontmostAttribute",
            "AXFrontmost",
            ".activate(",
        ]
        for token in forbidden {
            XCTAssertFalse(
                source.contains(token),
                "AXMenuBarActions.swift must never mention forbidden token \(token)"
            )
        }
    }
}
