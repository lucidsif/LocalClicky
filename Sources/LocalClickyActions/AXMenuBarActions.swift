//
//  AXMenuBarActions.swift
//  LocalClickyActions
//
//  Direct macOS menu bar enumeration and execution via Accessibility (`AXMenuBar` +
//  `AXPress`). Runs off the main thread within a hard wall-clock budget, uses
//  `AXSnapshotReadCache` batched safe metadata reads (never reading `AXValue` or
//  `AXSelectedText` and skipping secure text fields), skips the Apple menu and
//  disabled items, and enforces `SendGuard.mayPress` on both the requested path's
//  leaf title and the live menu item before pressing.
//

import ApplicationServices
import Foundation
import LocalBrainKit

/// One enabled leaf item discovered in an application's Accessibility menu bar.
public struct AXMenuItemDescriptor: Equatable, Sendable {
    /// Full menu path joined by `" > "` (e.g. `"File > Export as PDF..."`).
    public let path: String
    /// Leaf menu item title (e.g. `"Export as PDF..."`).
    public let title: String
    /// Whether the item reported enabled when scanned.
    public let isEnabled: Bool

    public init(path: String, title: String, isEnabled: Bool) {
        self.path = path
        self.title = title
        self.isEnabled = isEnabled
    }
}

/// Pure, offline representation of a menu bar node (`AXMenuBar`, `AXMenuBarItem`,
/// `AXMenu`, or `AXMenuItem`) for deterministic traversal and path-resolution tests.
public struct SyntheticMenuNode: Equatable, Sendable {
    public let role: String
    public let title: String
    public let isEnabled: Bool
    public let children: [SyntheticMenuNode]

    public init(
        role: String = kAXMenuItemRole,
        title: String,
        isEnabled: Bool = true,
        children: [SyntheticMenuNode] = []
    ) {
        self.role = role
        self.title = title
        self.isEnabled = isEnabled
        self.children = children
    }
}

/// Result of resolving a requested menu path against a synthetic menu bar tree.
public enum AXMenuResolution: Equatable, Sendable {
    case matched(AXMenuItemDescriptor)
    case blockedBySendGuard(leafTitle: String)
    case notFound

    public var descriptor: AXMenuItemDescriptor? {
        if case let .matched(item) = self { return item }
        return nil
    }
}

/// Pure path parsing, normalization, ranking, and offline menu-tree traversal for
/// direct `AXMenuBar` execution.
public enum AXMenuPathMatcher {
    public static let defaultMaxDepth = 4
    public static let defaultWalkBudget: TimeInterval = 0.25
    public static let defaultPressBudget: TimeInterval = 0.3
    public static let defaultMaxNodes = 1500
    public static let pathSeparator = " > "

    private static let splitDelimiters = CharacterSet(charactersIn: ">→/")

    /// Priority rank for a matching candidate path (higher is more specific).
    public enum MatchRank: Comparable, Sendable {
        case singleLeaf
        case suffix(componentCount: Int)
        case exactFullPath

        public static func < (lhs: MatchRank, rhs: MatchRank) -> Bool {
            switch (lhs, rhs) {
            case (.exactFullPath, .exactFullPath):
                return false
            case (.exactFullPath, _):
                return false
            case (_, .exactFullPath):
                return true
            case let (.suffix(l), .suffix(r)):
                return l < r
            case (.suffix, .singleLeaf):
                return false
            case (.singleLeaf, .suffix):
                return true
            case (.singleLeaf, .singleLeaf):
                return false
            }
        }
    }

    /// Splits a menu path on `>`, `→`, and `/`, trimming whitespace and dropping empty parts.
    public static func splitComponents(_ path: String) -> [String] {
        path
            .components(separatedBy: splitDelimiters)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Normalizes a single menu component: lowercased, whitespace trimmed/collapsed,
    /// and trailing `...` / `…` ellipses stripped.
    public static func normalizeComponent(_ text: String) -> String {
        var normalized = text
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .joined(separator: " ")

        while true {
            if normalized.hasSuffix("...") {
                normalized = String(normalized.dropLast(3))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else if normalized.hasSuffix("…") {
                normalized = String(normalized.dropLast(1))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                break
            }
        }
        return normalized
    }

    /// Returns the trimmed leaf (final) component title of `path`, or `""` when empty.
    public static func leafTitle(of path: String) -> String {
        splitComponents(path).last ?? ""
    }

    /// True for the macOS Apple menu bar entry (`""`, `"Apple"`, or `""`).
    public static func isAppleMenuTitle(_ title: String?) -> Bool {
        guard let title else { return true }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return true }
        return trimmed.lowercased() == "apple" || trimmed == ""
    }

    /// Computes the match rank between `requestedPath` and `candidatePath`, or `nil`
    /// when they do not match.
    public static func matchRank(requestedPath: String, candidatePath: String) -> MatchRank? {
        let requested = splitComponents(requestedPath)
            .map(normalizeComponent)
            .filter { !$0.isEmpty }
        let candidate = splitComponents(candidatePath)
            .map(normalizeComponent)
            .filter { !$0.isEmpty }

        guard !requested.isEmpty, !candidate.isEmpty, requested.count <= candidate.count else {
            return nil
        }
        if requested == candidate {
            return .exactFullPath
        }
        if requested.count == 1 {
            return candidate.last == requested[0] ? .singleLeaf : nil
        }
        if Array(candidate.suffix(requested.count)) == requested {
            return .suffix(componentCount: requested.count)
        }
        return nil
    }

    /// True when `requestedPath` matches `candidatePath` via exact normalized path,
    /// single-component leaf title, or component suffix match.
    public static func matches(requestedPath: String, candidatePath: String) -> Bool {
        matchRank(requestedPath: requestedPath, candidatePath: candidatePath) != nil
    }

    /// Selects the highest-priority matching candidate from `candidates`.
    /// Priority: higher `MatchRank` (`exactFullPath` > longer `suffix` > `singleLeaf`),
    /// then shallower menu depth (fewer path components), then earlier menu order.
    public static func selectBestMatch<Item>(
        requestedPath: String,
        in candidates: [Item],
        path: (Item) -> String
    ) -> Item? {
        var best: (item: Item, rank: MatchRank, depth: Int)?
        for candidate in candidates {
            let candidatePath = path(candidate)
            guard let rank = matchRank(requestedPath: requestedPath, candidatePath: candidatePath) else {
                continue
            }
            let depth = splitComponents(candidatePath).count
            if let current = best {
                if rank > current.rank || (rank == current.rank && depth < current.depth) {
                    best = (candidate, rank, depth)
                }
            } else {
                best = (candidate, rank, depth)
            }
        }
        return best?.item
    }

    /// Walks a synthetic menu bar tree, skipping the Apple menu, disabled items/submenus,
    /// empty separators, and secure text fields, returning enabled leaf items up to `maxDepth`.
    public static func collectMenuItems(
        from menuBar: [SyntheticMenuNode],
        maxDepth: Int = defaultMaxDepth
    ) -> [AXMenuItemDescriptor] {
        guard maxDepth >= 1 else { return [] }
        var collected: [AXMenuItemDescriptor] = []

        func walkTopLevel(_ nodes: [SyntheticMenuNode]) {
            for node in nodes {
                if AXSecureFieldGate.isSecureTextField(role: node.role, subrole: nil) {
                    continue
                }
                if node.role == kAXMenuBarRole {
                    walkTopLevel(node.children)
                    continue
                }
                guard node.isEnabled else { continue }
                guard !isAppleMenuTitle(node.title) else { continue }
                let topTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !topTitle.isEmpty else { continue }
                walkChildren(node.children, prefix: [topTitle], depth: 1)
            }
        }

        func walkChildren(_ nodes: [SyntheticMenuNode], prefix: [String], depth: Int) {
            guard depth <= maxDepth else { return }
            for node in nodes {
                if AXSecureFieldGate.isSecureTextField(role: node.role, subrole: nil) {
                    continue
                }
                if node.role == kAXMenuRole {
                    walkChildren(node.children, prefix: prefix, depth: depth)
                    continue
                }
                guard node.role == kAXMenuItemRole || node.role == kAXMenuBarItemRole else {
                    continue
                }
                guard node.isEnabled else { continue }
                let trimmedTitle = node.title.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedTitle.isEmpty else { continue }

                if !node.children.isEmpty {
                    if depth < maxDepth {
                        walkChildren(
                            node.children,
                            prefix: prefix + [trimmedTitle],
                            depth: depth + 1
                        )
                    }
                } else {
                    let fullPath = (prefix + [trimmedTitle]).joined(separator: pathSeparator)
                    collected.append(
                        AXMenuItemDescriptor(path: fullPath, title: trimmedTitle, isEnabled: true)
                    )
                }
            }
        }

        walkTopLevel(menuBar)
        return collected
    }
}

/// Pure offline menu path resolution against a `[SyntheticMenuNode]` tree.
/// Enforces `SendGuard.mayPress(label:)` on the requested leaf title and matched leaf title,
/// skips the Apple menu and disabled items, respects `maxDepth`, and breaks ambiguity by
/// `AXMenuPathMatcher.MatchRank` then shallower depth then menu order.
public func resolveMenuPath(
    _ requestedPath: String,
    in menuBar: [SyntheticMenuNode],
    maxDepth: Int = AXMenuPathMatcher.defaultMaxDepth
) -> AXMenuResolution {
    let requestedLeaf = AXMenuPathMatcher.leafTitle(of: requestedPath)
    guard !requestedLeaf.isEmpty else { return .notFound }
    guard SendGuard.mayPress(label: requestedLeaf) else {
        return .blockedBySendGuard(leafTitle: requestedLeaf)
    }

    let items = AXMenuPathMatcher.collectMenuItems(from: menuBar, maxDepth: maxDepth)
    guard let best = AXMenuPathMatcher.selectBestMatch(
        requestedPath: requestedPath,
        in: items,
        path: \.path
    ) else {
        return .notFound
    }

    guard SendGuard.mayPress(label: best.title) else {
        return .blockedBySendGuard(leafTitle: best.title)
    }
    return .matched(best)
}

// MARK: - Live AXBackend Menu Bar Execution

extension AXBackend {
    private struct LiveMenuCandidate: @unchecked Sendable {
        let descriptor: AXMenuItemDescriptor
        let element: AXUIElement
    }

    /// Enumerates enabled non-empty leaf menu bar items for `pid` (skipping the Apple menu),
    /// using batched safe metadata reads within `budget` seconds and `maxDepth = 4`.
    public func menuBarItems(
        pid: pid_t,
        budget: TimeInterval = AXMenuPathMatcher.defaultWalkBudget
    ) async -> [AXMenuItemDescriptor] {
        guard pid > 0, AXIsProcessTrusted() else { return [] }
        let effectiveBudget = max(0.05, budget)
        let deadline = Date().addingTimeInterval(effectiveBudget)
        let collected = Self.LockedList<AXMenuItemDescriptor>()
        return await Self.withinBudget(effectiveBudget, onTimeout: { collected.snapshot() }) {
            let candidates = Self.collectLiveMenuBarCandidates(
                pid: pid,
                deadline: deadline,
                maxDepth: AXMenuPathMatcher.defaultMaxDepth,
                onItem: { collected.append($0) }
            )
            return candidates.map(\.descriptor)
        }
    }

    /// Conforms to `ActionBackend.pressMenuItem(path:pid:)` with the default press budget.
    public func pressMenuItem(path: String, pid: pid_t) async -> ActionEffect {
        await pressMenuItem(path: path, pid: pid, budget: AXMenuPathMatcher.defaultPressBudget)
    }

    /// Finds and directly invokes an enabled leaf menu item matching `path` in `pid` via
    /// `AXPress`. Refuses immediately with `.noop` if `SendGuard.mayPress` blocks the leaf
    /// title, re-verifies live `isEnabled == true` and `SendGuard` before pressing, and
    /// returns `.confirmed` on `.success` (else `.noop`).
    public func pressMenuItem(
        path: String,
        pid: pid_t,
        budget: TimeInterval
    ) async -> ActionEffect {
        let requestedLeaf = AXMenuPathMatcher.leafTitle(of: path)
        guard !requestedLeaf.isEmpty else { return .noop }
        guard SendGuard.mayPress(label: requestedLeaf) else { return .noop }
        guard pid > 0, AXIsProcessTrusted() else { return .noop }

        let effectiveBudget = max(0.05, budget)
        let deadline = Date().addingTimeInterval(effectiveBudget)
        return await Self.withinBudget(effectiveBudget, onTimeout: { .noop }) {
            let candidates = Self.collectLiveMenuBarCandidates(
                pid: pid,
                deadline: deadline,
                maxDepth: AXMenuPathMatcher.defaultMaxDepth,
                onItem: nil
            )
            guard let target = AXMenuPathMatcher.selectBestMatch(
                requestedPath: path,
                in: candidates,
                path: { $0.descriptor.path }
            ) else {
                return .noop
            }
            guard SendGuard.mayPress(label: target.descriptor.title) else {
                return .noop
            }
            guard Date() < deadline else { return .noop }

            // Fresh 1-IPC live verification (safe batch excludes AXValue / AXSelectedText).
            let liveCache = AXSnapshotReadCache(
                perElementTimeoutSeconds: Self.perElementTimeoutSeconds
            )
            let liveAttrs = liveCache.attributes(for: target.element)
            guard !liveAttrs.isSecure else { return .noop }
            guard liveAttrs.isEnabled == true else { return .noop }

            let liveTitle = (liveAttrs.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !liveTitle.isEmpty else { return .noop }
            guard AXMenuPathMatcher.normalizeComponent(liveTitle)
                    == AXMenuPathMatcher.normalizeComponent(target.descriptor.title) else {
                return .noop
            }
            guard SendGuard.mayPress(label: liveTitle) else { return .noop }
            if let description = liveAttrs.description, !SendGuard.mayPress(label: description) {
                return .noop
            }
            if let help = liveAttrs.help, !SendGuard.mayPress(label: help) {
                return .noop
            }

            let status = AXUIElementPerformAction(target.element, kAXPressAction as CFString)
            return status == .success ? .confirmed : .noop
        }
    }

    // MARK: - Live Menu Bar Traversal

    private static func collectLiveMenuBarCandidates(
        pid: pid_t,
        deadline: Date,
        maxDepth: Int,
        onItem: ((AXMenuItemDescriptor) -> Void)?
    ) -> [LiveMenuCandidate] {
        guard maxDepth >= 1, Date() < deadline else { return [] }

        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.perElementTimeoutSeconds)
        guard let menuBar = Self.element(application, kAXMenuBarAttribute) else {
            return []
        }

        let cache = AXSnapshotReadCache(perElementTimeoutSeconds: Self.perElementTimeoutSeconds)
        let menuBarAttrs = cache.attributes(for: menuBar)
        guard !menuBarAttrs.isSecure else { return [] }

        var visitedKeys: Set<AXElementKey> = [AXElementKey(element: menuBar)]
        var visitedNodes = 0
        let maxNodes = AXMenuPathMatcher.defaultMaxNodes
        var results: [LiveMenuCandidate] = []

        func walkMenuChildren(_ elements: [AXUIElement], prefix: [String], depth: Int) {
            guard depth <= maxDepth else { return }
            for child in elements {
                if visitedNodes >= maxNodes || Date() >= deadline { return }
                let key = AXElementKey(element: child)
                guard visitedKeys.insert(key).inserted else { continue }
                visitedNodes += 1

                let attrs = cache.attributes(for: child)
                if attrs.isSecure { continue }
                let role = attrs.role ?? ""

                if role == kAXMenuRole {
                    walkMenuChildren(attrs.children, prefix: prefix, depth: depth)
                    continue
                }

                guard role == kAXMenuItemRole || role == kAXMenuBarItemRole else { continue }
                guard attrs.isEnabled == true else { continue }

                let trimmedTitle = (attrs.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmedTitle.isEmpty else { continue }

                if !attrs.children.isEmpty {
                    if depth < maxDepth {
                        walkMenuChildren(
                            attrs.children,
                            prefix: prefix + [trimmedTitle],
                            depth: depth + 1
                        )
                    }
                } else {
                    let fullPath = (prefix + [trimmedTitle])
                        .joined(separator: AXMenuPathMatcher.pathSeparator)
                    let descriptor = AXMenuItemDescriptor(
                        path: fullPath,
                        title: trimmedTitle,
                        isEnabled: true
                    )
                    results.append(LiveMenuCandidate(descriptor: descriptor, element: child))
                    onItem?(descriptor)
                }
            }
        }

        for barItem in menuBarAttrs.children {
            if visitedNodes >= maxNodes || Date() >= deadline { break }
            let key = AXElementKey(element: barItem)
            guard visitedKeys.insert(key).inserted else { continue }
            visitedNodes += 1

            let barAttrs = cache.attributes(for: barItem)
            if barAttrs.isSecure { continue }
            if barAttrs.isEnabled == false { continue }
            guard !AXMenuPathMatcher.isAppleMenuTitle(barAttrs.title) else { continue }
            let topTitle = (barAttrs.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !topTitle.isEmpty else { continue }

            walkMenuChildren(barAttrs.children, prefix: [topTitle], depth: 1)
        }

        return results
    }
}
