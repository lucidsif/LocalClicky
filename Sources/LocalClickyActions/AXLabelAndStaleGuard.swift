//
//  AXLabelAndStaleGuard.swift
//  LocalClickyActions
//
//  Pure policies and Accessibility helpers for:
//   1. Transparent web wrapper 0-depth skipping (with hard physical depth cap).
//   2. Bounded unnamed-control descendant label synthesis (strictly skipping AXSecureTextField).
//   3. 1-IPC live stale-label verification before AXPress.
//

import ApplicationServices
import Foundation
import LocalBrainKit

/// Pure helper returning `true` for anonymous, non-actionable web container wrappers
/// (`AXGroup`, `AXGenericElement`, `AXDiv`) that carry no semantic label (`title`,
/// `description`, `help` all empty) and no `AXPress` action, so Chrome/Electron/Safari
/// DOM wrapper divs consume 0 logical depth during tree walks.
public func isTransparentWebWrapper(
    role: String?,
    title: String?,
    description: String?,
    help: String?,
    identifier: String? = nil,
    actions: [String] = []
) -> Bool {
    AXWrapperPolicy.isTransparentWebWrapper(
        role: role,
        title: title,
        description: description,
        help: help,
        identifier: identifier,
        actions: actions
    )
}

/// Policy constants and predicates for transparent web wrapper depth skipping.
public enum AXWrapperPolicy {
    /// Hard physical depth guard preventing infinite descent on pathological or cyclic AX trees
    /// even when anonymous wrappers consume 0 logical depth.
    public static let maxPhysicalDepth = 48

    /// Container roles eligible for 0-depth skipping when anonymous and non-actionable.
    public static let transparentWrapperRoles: Set<String> = [
        "AXGroup",
        "AXGenericElement",
        "AXDiv",
    ]

    /// True when a container node is an anonymous non-actionable DOM wrapper div
    /// (empty `title`, empty `description`, empty `help`, no `AXPress` action).
    /// Note: `identifier` is accepted for caller ergonomics, but DOM element IDs on layout
    /// wrappers do not grant a semantic user-visible label and therefore do not block skipping.
    public static func isTransparentWebWrapper(
        role: String?,
        title: String?,
        description: String?,
        help: String?,
        identifier: String? = nil,
        actions: [String] = []
    ) -> Bool {
        _ = identifier
        guard let role, transparentWrapperRoles.contains(role) else { return false }
        guard trimmedNonEmpty(title) == nil,
              trimmedNonEmpty(description) == nil,
              trimmedNonEmpty(help) == nil else {
            return false
        }
        if actions.contains(kAXPressAction) {
            return false
        }
        return true
    }

    public static func isTransparentWebWrapper(
        attributes: AXNodeAttributes,
        actions: [String]
    ) -> Bool {
        guard !attributes.isSecure else { return false }
        return isTransparentWebWrapper(
            role: attributes.role,
            title: attributes.title,
            description: attributes.description,
            help: attributes.help,
            identifier: attributes.identifier,
            actions: actions
        )
    }

    fileprivate static func trimmedNonEmpty(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

/// Bounded descendant label synthesis for unnamed actionable controls
/// (`AXButton`, `AXLink`, `AXMenuItem`, `AXTab`, `AXCheckBox`, `AXRadioButton`,
/// `AXPopUpButton`, `AXCell`), strictly skipping any `AXSecureTextField` subtree.
public enum AXLabelSynthesizer {
    public static let synthesizableControlRoles: Set<String> = [
        "AXButton",
        "AXLink",
        "AXMenuItem",
        "AXTab",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXCell",
    ]

    public static let defaultMaxDepth = 3
    public static let defaultMaxVisited = 24
    public static let defaultMaxFragments = 4

    /// Pure value-type tree node for deterministic unit testing of bounded label synthesis
    /// without live macOS `AXUIElement` handles.
    public struct SyntheticNode: Sendable, Equatable {
        public let role: String?
        public let subrole: String?
        public let title: String?
        public let description: String?
        public let help: String?
        public let value: String?
        public let children: [SyntheticNode]

        public init(
            role: String? = nil,
            subrole: String? = nil,
            title: String? = nil,
            description: String? = nil,
            help: String? = nil,
            value: String? = nil,
            children: [SyntheticNode] = []
        ) {
            self.role = role
            self.subrole = subrole
            self.title = title
            self.description = description
            self.help = help
            self.value = value
            self.children = children
        }
    }

    /// Synthesizes a deduplicated, space-joined label from pure `SyntheticNode` descendants.
    /// Strictly skips any `AXSecureTextField` node and its entire subtree.
    public static func synthesizeLabel(
        from children: [SyntheticNode],
        maxDepth: Int = defaultMaxDepth,
        maxVisited: Int = defaultMaxVisited,
        maxFragments: Int = defaultMaxFragments,
        maxCharacters: Int = WebPageReading.maxLabelCharacters
    ) -> String {
        let fragments = synthesizeFragments(
            from: children,
            maxDepth: maxDepth,
            maxVisited: maxVisited,
            maxFragments: maxFragments
        )
        let joined = fragments.joined(separator: " ")
        return String(joined.prefix(max(0, maxCharacters)))
    }

    /// Collects deduplicated text fragments in document order from pure `SyntheticNode` descendants.
    public static func synthesizeFragments(
        from children: [SyntheticNode],
        maxDepth: Int = defaultMaxDepth,
        maxVisited: Int = defaultMaxVisited,
        maxFragments: Int = defaultMaxFragments
    ) -> [String] {
        guard maxDepth >= 1, maxVisited >= 1, maxFragments >= 1 else { return [] }
        var fragments: [String] = []
        var seenNormalized = Set<String>()
        var visited = 0
        // Document-order DFS using an explicit stack (push children reversed).
        var stack: [(node: SyntheticNode, depth: Int)] = children.reversed().map { ($0, 1) }

        while let (node, depth) = stack.popLast() {
            if visited >= maxVisited || fragments.count >= maxFragments { break }
            visited += 1

            // Strictly skip secure text fields and never descend into them.
            if AXSecureFieldGate.isSecureTextField(role: node.role, subrole: node.subrole) {
                continue
            }

            if let fragment = extractTextFragment(
                role: node.role,
                title: node.title,
                description: node.description,
                help: node.help,
                staticTextValue: node.role == "AXStaticText" ? node.value : nil
            ) {
                appendUnique(fragment, to: &fragments, seen: &seenNormalized)
                if fragments.count >= maxFragments { break }
            }

            if depth < maxDepth && !node.children.isEmpty {
                for child in node.children.reversed() {
                    stack.append((child, depth + 1))
                }
            }
        }
        return fragments
    }

    /// Collects deduplicated text fragments in document order from live `AXUIElement` descendants
    /// using `cache`, bounded by `maxDepth`, `maxVisited`, and `maxFragments`, and strictly
    /// skipping any `AXSecureTextField` subtree.
    public static func synthesizeFragments(
        for element: AXUIElement,
        attributes: AXNodeAttributes,
        cache: AXSnapshotReadCache,
        maxDepth: Int = defaultMaxDepth,
        maxVisited: Int = defaultMaxVisited,
        maxFragments: Int = defaultMaxFragments
    ) -> [String] {
        guard !attributes.isSecure, maxDepth >= 1, maxVisited >= 1, maxFragments >= 1 else {
            return []
        }

        var fragments: [String] = []
        var seenNormalized = Set<String>()
        var visitedKeys: Set<AXElementKey> = [AXElementKey(element: element)]
        var visited = 0

        let rootChildren = attributes.children
        var stack: [(node: AXUIElement, depth: Int)] = rootChildren.reversed().map { ($0, 1) }

        while let (node, depth) = stack.popLast() {
            if visited >= maxVisited || fragments.count >= maxFragments { break }
            let key = AXElementKey(element: node)
            if !visitedKeys.insert(key).inserted { continue }
            visited += 1

            let childAttrs = cache.attributes(for: node)
            // Strictly skip secure text fields and never descend into them.
            if childAttrs.isSecure { continue }

            let staticTextValue: String?
            if childAttrs.role == "AXStaticText" {
                staticTextValue = cache.safeStringValue(for: node, treatEmptyAsNil: true)
            } else {
                staticTextValue = nil
            }

            if let fragment = extractTextFragment(
                role: childAttrs.role,
                title: childAttrs.title,
                description: childAttrs.description,
                help: childAttrs.help,
                staticTextValue: staticTextValue
            ) {
                appendUnique(fragment, to: &fragments, seen: &seenNormalized)
                if fragments.count >= maxFragments { break }
            }

            if depth < maxDepth && !childAttrs.children.isEmpty {
                for grandChild in childAttrs.children.reversed() {
                    stack.append((grandChild, depth + 1))
                }
            }
        }

        return fragments
    }

    /// Synthesizes a deduplicated, space-joined label for a live `AXUIElement` control.
    public static func synthesizeLabel(
        for element: AXUIElement,
        attributes: AXNodeAttributes,
        cache: AXSnapshotReadCache,
        maxDepth: Int = defaultMaxDepth,
        maxVisited: Int = defaultMaxVisited,
        maxFragments: Int = defaultMaxFragments,
        maxCharacters: Int = WebPageReading.maxLabelCharacters
    ) -> String {
        let fragments = synthesizeFragments(
            for: element,
            attributes: attributes,
            cache: cache,
            maxDepth: maxDepth,
            maxVisited: maxVisited,
            maxFragments: maxFragments
        )
        let joined = fragments.joined(separator: " ")
        return String(joined.prefix(max(0, maxCharacters)))
    }

    /// Resolves an interactive element's label from cached safe attributes first (0 extra IPC),
    /// falling back to `AXHelp`, `AXPlaceholderValue`, `AXTitleUIElement`, and finally bounded
    /// descendant synthesis for unnamed controls.
    public static func resolveInteractiveLabel(
        for element: AXUIElement,
        attributes: AXNodeAttributes,
        cache: AXSnapshotReadCache,
        canPress: Bool
    ) -> String {
        guard !attributes.isSecure else { return "" }

        let primary = WebPageReading.label(
            title: attributes.title,
            description: attributes.description,
            childTexts: []
        )
        if !primary.isEmpty { return primary }

        if let help = AXWrapperPolicy.trimmedNonEmpty(attributes.help) {
            return String(help.prefix(WebPageReading.maxLabelCharacters))
        }

        if let titleElement = attributes.titleUIElement {
            let titleAttrs = cache.attributes(for: titleElement)
            if !titleAttrs.isSecure {
                let titleText: String?
                if titleAttrs.role == "AXStaticText" {
                    titleText = AXWrapperPolicy.trimmedNonEmpty(cache.safeStringValue(for: titleElement, treatEmptyAsNil: true))
                        ?? AXWrapperPolicy.trimmedNonEmpty(titleAttrs.title)
                        ?? AXWrapperPolicy.trimmedNonEmpty(titleAttrs.description)
                } else {
                    // Safari/WebKit exposes `<label for="...">` as an `AXGroup` wrapping an
                    // `AXStaticText` child, with nil title/description on the group itself.
                    titleText = AXWrapperPolicy.trimmedNonEmpty(titleAttrs.title)
                        ?? AXWrapperPolicy.trimmedNonEmpty(titleAttrs.description)
                        ?? AXWrapperPolicy.trimmedNonEmpty(
                            synthesizeLabel(
                                for: titleElement,
                                attributes: titleAttrs,
                                cache: cache,
                                maxDepth: 2,
                                maxVisited: 8,
                                maxFragments: 2
                            )
                        )
                }
                if let titleText {
                    return String(titleText.prefix(WebPageReading.maxLabelCharacters))
                }
            }
        }

        if let placeholder = AXWrapperPolicy.trimmedNonEmpty(attributes.placeholderValue) {
            return String(placeholder.prefix(WebPageReading.maxLabelCharacters))
        }

        let role = attributes.role ?? ""
        if synthesizableControlRoles.contains(role) || canPress || role == "AXRow" || role == "AXDisclosureTriangle" {
            return synthesizeLabel(for: element, attributes: attributes, cache: cache)
        }

        return ""
    }

    private static func extractTextFragment(
        role: String?,
        title: String?,
        description: String?,
        help: String?,
        staticTextValue: String?
    ) -> String? {
        switch role {
        case "AXStaticText":
            return AXWrapperPolicy.trimmedNonEmpty(staticTextValue)
                ?? AXWrapperPolicy.trimmedNonEmpty(title)
                ?? AXWrapperPolicy.trimmedNonEmpty(description)
        case "AXImage":
            return AXWrapperPolicy.trimmedNonEmpty(description)
                ?? AXWrapperPolicy.trimmedNonEmpty(title)
                ?? AXWrapperPolicy.trimmedNonEmpty(help)
        default:
            return AXWrapperPolicy.trimmedNonEmpty(title)
                ?? AXWrapperPolicy.trimmedNonEmpty(description)
        }
    }

    private static func appendUnique(
        _ raw: String,
        to fragments: inout [String],
        seen: inout Set<String>
    ) {
        let collapsed = collapseWhitespace(raw)
        guard !collapsed.isEmpty else { return }
        let normalized = collapsed.lowercased()
        guard seen.insert(normalized).inserted else { return }
        fragments.append(collapsed)
    }

    fileprivate static func collapseWhitespace(_ text: String) -> String {
        text.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
    }
}

/// Outcome of the 1-IPC live stale-label verification guard before `AXPress`.
public enum AXStaleCheckResult: Equatable, Sendable {
    case matched
    case disabled
    case labelDrifted(expected: String, liveTitle: String?, liveDescription: String?)
    case secureField
    case unreadable

    public var isSafeToPress: Bool {
        self == .matched
    }
}

/// 1-IPC live verification guard that prevents pressing a stale/re-rendered `AXUIElement`
/// whose label drifted or that became disabled or secure since indexing.
public enum AXStaleLabelGuard {
    /// Safe attributes fetched in a single batched IPC right before `AXPress`.
    /// Never requests `AXValue` or `AXSelectedText`.
    public static let liveVerificationAttributes: [String] = [
        kAXRoleAttribute,         // 0
        kAXSubroleAttribute,      // 1
        kAXTitleAttribute,        // 2
        kAXDescriptionAttribute,  // 3
        kAXHelpAttribute,         // 4
        "AXPlaceholderValue",     // 5
        kAXEnabledAttribute,      // 6
    ]

    private static let liveVerificationCFAttributes: CFArray = liveVerificationAttributes as CFArray

    struct LiveSnapshot: Sendable {
        let role: String?
        let subrole: String?
        let title: String?
        let description: String?
        let help: String?
        let placeholderValue: String?
        let isEnabled: Bool?
        let synthesizedFragments: [String]
    }

    /// Pure matching predicate comparing an expected cached/indexed label against live
    /// `AXTitle` / `AXDescription` values.
    ///
    /// Matching rules:
    ///  - Empty `expectedLabel` matches unconditionally (no label expectation).
    ///  - Case-insensitive trimmed/collapsed-whitespace exact equality with `liveTitle`,
    ///    `liveDescription`, or their space-joined combination.
    ///  - Containment in either direction for synthesized multi-fragment labels (requiring
    ///    `>= 3` characters for raw substring containment, or whole-word boundary matching
    ///    for short 1–2 character labels such as `"OK"`).
    ///  - Returns `false` when `expectedLabel` is non-empty and both `liveTitle` and
    ///    `liveDescription` are empty or completely unrelated.
    public static func matches(
        expectedLabel: String,
        liveTitle: String?,
        liveDescription: String?
    ) -> Bool {
        let expected = normalize(expectedLabel)
        if expected.isEmpty { return true }

        let title = liveTitle.map(normalize).flatMap { $0.isEmpty ? nil : $0 }
        let description = liveDescription.map(normalize).flatMap { $0.isEmpty ? nil : $0 }

        var candidates: [String] = []
        if let title { candidates.append(title) }
        if let description { candidates.append(description) }
        if let title, let description, title != description {
            candidates.append("\(title) \(description)")
        }

        guard !candidates.isEmpty else { return false }

        let expectedWords = wordTokens(expected)
        for candidate in candidates {
            if candidate == expected { return true }
            let shorter = min(candidate.count, expected.count)
            if shorter >= 3 && (candidate.contains(expected) || expected.contains(candidate)) {
                return true
            }
            let candidateWords = wordTokens(candidate)
            if !expectedWords.isEmpty && !candidateWords.isEmpty {
                if expectedWords.isSubset(of: candidateWords) || candidateWords.isSubset(of: expectedWords) {
                    return true
                }
            }
        }

        return false
    }

    /// Runs a 1-IPC batched live verification on `handle` before executing `AXPress`.
    public static func verifyLiveElement(
        _ handle: AXUIElement,
        expectedLabel: String,
        perElementTimeoutSeconds: Float = 0.1
    ) -> AXStaleCheckResult {
        verifyLiveElementWithSnapshot(
            handle,
            expectedLabel: expectedLabel,
            perElementTimeoutSeconds: perElementTimeoutSeconds
        ).result
    }

    static func verifyLiveElementWithSnapshot(
        _ handle: AXUIElement,
        expectedLabel: String,
        perElementTimeoutSeconds: Float = 0.1
    ) -> (result: AXStaleCheckResult, snapshot: LiveSnapshot?) {
        AXUIElementSetMessagingTimeout(handle, perElementTimeoutSeconds)
        guard let live = fetchLiveBatch(handle) else {
            return (.unreadable, nil)
        }

        if AXSecureFieldGate.isSecureTextField(role: live.role, subrole: live.subrole) {
            return (.secureField, live)
        }

        if live.isEnabled == false {
            return (.disabled, live)
        }

        let trimmedExpected = AXLabelSynthesizer.collapseWhitespace(expectedLabel)
        if trimmedExpected.isEmpty {
            return (.matched, live)
        }

        let hasDirectPrimary = AXWrapperPolicy.trimmedNonEmpty(live.title) != nil
            || AXWrapperPolicy.trimmedNonEmpty(live.description) != nil

        if hasDirectPrimary {
            if matches(expectedLabel: trimmedExpected, liveTitle: live.title, liveDescription: live.description) {
                return (.matched, live)
            }
            return (.labelDrifted(expected: trimmedExpected, liveTitle: live.title, liveDescription: live.description), live)
        }

        if let help = AXWrapperPolicy.trimmedNonEmpty(live.help) {
            if matches(expectedLabel: trimmedExpected, liveTitle: help, liveDescription: nil) {
                return (.matched, live)
            }
            return (.labelDrifted(expected: trimmedExpected, liveTitle: help, liveDescription: nil), live)
        }

        if let placeholder = AXWrapperPolicy.trimmedNonEmpty(live.placeholderValue) {
            if matches(expectedLabel: trimmedExpected, liveTitle: placeholder, liveDescription: nil) {
                return (.matched, live)
            }
            return (.labelDrifted(expected: trimmedExpected, liveTitle: placeholder, liveDescription: nil), live)
        }

        // Control had no direct AXTitle/AXDescription/AXHelp/AXPlaceholderValue — it was
        // named via bounded descendant synthesis. Re-synthesize live descendants to verify.
        let cache = AXSnapshotReadCache(perElementTimeoutSeconds: perElementTimeoutSeconds)
        let attrs = cache.attributes(for: handle)
        if attrs.isSecure {
            return (.secureField, live)
        }
        let fragments = AXLabelSynthesizer.synthesizeFragments(for: handle, attributes: attrs, cache: cache)
        let synthesized = fragments.joined(separator: " ")
        let enriched = LiveSnapshot(
            role: live.role,
            subrole: live.subrole,
            title: live.title,
            description: live.description,
            help: live.help,
            placeholderValue: live.placeholderValue,
            isEnabled: live.isEnabled,
            synthesizedFragments: fragments
        )
        if !synthesized.isEmpty,
           matches(expectedLabel: trimmedExpected, liveTitle: synthesized, liveDescription: nil) {
            return (.matched, enriched)
        }
        return (
            .labelDrifted(
                expected: trimmedExpected,
                liveTitle: synthesized.isEmpty ? nil : synthesized,
                liveDescription: nil
            ),
            enriched
        )
    }

    private static func fetchLiveBatch(_ handle: AXUIElement) -> LiveSnapshot? {
        var rawValues: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(
            handle,
            liveVerificationCFAttributes,
            [],
            &rawValues
        )

        if status == .success, let array = rawValues {
            let count = CFArrayGetCount(array)
            func slot(_ index: Int) -> AnyObject? {
                guard index < count, let ptr = CFArrayGetValueAtIndex(array, index) else { return nil }
                let obj = Unmanaged<AnyObject>.fromOpaque(ptr).takeUnretainedValue()
                if AXSnapshotReadCache.isUnavailableSlot(obj) { return nil }
                return obj
            }

            let role = AXSnapshotReadCache.decodeString(slot(0))
            let subrole = AXSnapshotReadCache.decodeString(slot(1))
            if role == nil && subrole == nil {
                // Element likely went stale/invalid if even role is missing.
                return nil
            }
            return LiveSnapshot(
                role: role,
                subrole: subrole,
                title: AXSnapshotReadCache.decodeString(slot(2)),
                description: AXSnapshotReadCache.decodeString(slot(3)),
                help: AXSnapshotReadCache.decodeString(slot(4)),
                placeholderValue: AXSnapshotReadCache.decodeString(slot(5)),
                isEnabled: AXSnapshotReadCache.decodeBool(slot(6)),
                synthesizedFragments: []
            )
        }

        if status == .notImplemented || status == .attributeUnsupported {
            func copy(_ attr: String) -> AnyObject? {
                var raw: CFTypeRef?
                guard AXUIElementCopyAttributeValue(handle, attr as CFString, &raw) == .success,
                      let raw else { return nil }
                return raw
            }
            let role = AXSnapshotReadCache.decodeString(copy(kAXRoleAttribute))
            let subrole = AXSnapshotReadCache.decodeString(copy(kAXSubroleAttribute))
            if role == nil && subrole == nil { return nil }
            return LiveSnapshot(
                role: role,
                subrole: subrole,
                title: AXSnapshotReadCache.decodeString(copy(kAXTitleAttribute)),
                description: AXSnapshotReadCache.decodeString(copy(kAXDescriptionAttribute)),
                help: AXSnapshotReadCache.decodeString(copy(kAXHelpAttribute)),
                placeholderValue: AXSnapshotReadCache.decodeString(copy("AXPlaceholderValue")),
                isEnabled: AXSnapshotReadCache.decodeBool(copy(kAXEnabledAttribute)),
                synthesizedFragments: []
            )
        }

        return nil
    }

    private static func normalize(_ text: String) -> String {
        AXLabelSynthesizer.collapseWhitespace(text).lowercased()
    }

    private static func wordTokens(_ normalized: String) -> Set<String> {
        let parts = normalized.split { ch in
            !(ch.isLetter || ch.isNumber)
        }
        return Set(parts.map(String.init))
    }
}
