//
//  AccessibilityActions.swift
//  LocalClickyActions
//
//  The Accessibility implementation of ActionBackend: finds a browser
//  window's web area, reads its links and buttons, and presses one with
//  AXPress. AXPress is delivered to the element, so it works with the browser
//  in the background and the real cursor never moves.
//
//  Nothing here posts a key or mouse event, and press refuses any control SendGuard names (send,
//  discard, delete and the like).
//
//  Follows AccessibilityHarvester's idiom: every read runs off the main thread,
//  each element gets a short messaging timeout, a hard budget returns whatever
//  was read so far (the caller is resumed once), and nothing is ever read from
//  a secure text field. It never prompts for permission; without it every call
//  returns at once with nothing.
//
//  Chromium browsers (and Fastmail's Electron app) may not expose their web content until an
//  assistive client says it is there. beginWebContentAccess, called once per run before the page is
//  opened, gives the app element AXManualAccessibility first. Chrome 155 answers that with "attribute
//  unsupported", and then AXEnhancedUserInterface (what VoiceOver sets) is used instead, for the length
//  of one run only: its previous value is read first, and endWebContentAccess puts it back.
//  WebContentAccess (LocalBrainKit) holds those decisions. The read calls (pageState, walk) never
//  set anything, and keep the short per-element timeout.
//
//  What to keep, how to name it and which browsers need the nudge are decided
//  in LocalBrainKit (WebPageReading, AccessibilityTreeWalk).
//

import AppKit
import ApplicationServices
import LocalBrainKit

public struct AXBackend: ActionBackend {
    /// Per-element limit for a slow or hung page.
    static let perElementTimeoutSeconds: Float = 0.1
    /// Messaging timeout of the app element that gets the attribute sets: a busy browser can take longer
    /// than the per-element limit to answer an app-level set, and a timeout there looks like a failure.
    private static let accessSetTimeoutSeconds: Float = 2.0
    /// Upper bound of beginWebContentAccess: two manual tries, two enhanced tries and the gaps between.
    private static let beginBudgetSeconds = 12.0
    private static let beginMaxSteps = 8
    /// Budget for the single-element calls (page state, press, read back).
    private static let singleCallBudgetSeconds: Double = 1.0
    private static let accessSetBudgetSeconds: Double = 3.0
    static let windowSearchMaxNodes = 600
    static let windowSearchMaxDepth = 14
    private static let windowFallbackMaxWindows = 8
    private static let tabAudioWalkBudgetSeconds: TimeInterval = 0.35
    private static let tabAudioWalkMaxNodes = 220
    private static let tabAudioWalkMaxDepth = 7
    private static let tabAudioRoles: Set<String> = ["AXButton", "AXTab", "AXRadioButton"]
    private static let pageWalkMaxNodes = 5000
    private static let pageWalkMaxDepth = 40
    private static let interactiveWalkMaxNodes = 1000
    private static let interactiveWalkMaxDepth = 14
    public static let interactiveMaxElements = 60
    private static let interactiveMinDimension: CGFloat = 4
    private static let interactiveRowBandHeight: CGFloat = 18
    private static let neverPruneContainerRoles: Set<String> = [
        "AXApplication", "AXWindow", "AXWebArea", "AXScrollArea",
        "AXSplitGroup", "AXTabGroup", "AXSheet", "AXDrawer",
        "AXToolbar", "AXPopUpButton", "AXMenu",
    ]
    private static let maxValueCharacters = 80
    private static let secureRole = "AXSecureTextField"
    private static let potentiallySecureRoles: Set<String> = [
        "", "AXSecureTextField", "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
    ]
    private static let placeholderValueAttribute = "AXPlaceholderValue"
    private static let interactiveRoles: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXSearchField",
        "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuItem", "AXMenuButton",
        "AXTab", "AXComboBox", "AXRow", "AXCell", "AXDisclosureTriangle",
    ]
    private static let textInputRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXSearchField", "AXComboBox",
    ]
    private static let nonPressableStructuralRoles: Set<String> = [
        "AXWindow", "AXWebArea", "AXScrollArea", "AXScrollBar", "AXSplitter",
        "AXGrowArea", "AXMenuBar", "AXToolbar", "AXStaticText", "AXList",
        "AXTable", "AXOutline", "AXColumn", "AXRuler", "AXRulerMarker",
        "AXBusyIndicator", "AXProgressIndicator",
    ]
    private static let webPageAreaSearchMaxNodes = 800
    private static let webPageAreaSearchMaxDepth = 16
    private static let webPageWalkMaxNodes = 3200
    private static let webPageWalkMaxDepth = 32
    private static let webPageWalkMaxCharacters = 48_000
    private static let webPageTextFieldMaxCharacters = 1000
    private static let webPageAreaSkippedRoles: Set<String> = [
        "AXToolbar", "AXMenuBar", "AXMenu", "AXMenuItem", "AXScrollBar",
        "AXSplitter", "AXGrowArea", "AXBusyIndicator", "AXProgressIndicator",
        "AXRuler", "AXRulerMarker", "AXButton", "AXRadioButton", "AXPopUpButton",
        "AXMenuButton", "AXStaticText", "AXTextField", "AXSearchField",
        "AXImage", "AXCheckBox", "AXSlider", "AXDrawer",
    ]
    private static let webPageSkippedRoles: Set<String> = [
        "AXScrollBar", "AXSplitter", "AXGrowArea", "AXBusyIndicator",
        "AXProgressIndicator", "AXRuler", "AXRulerMarker", "AXMenuBar", "AXToolbar",
        "AXImage", "AXMenu", "AXMenuItem", "AXDisclosureTriangle",
    ]
    private static let webPageBlockRoles: Set<String> = [
        "AXGroup", "AXList", "AXRow", "AXCell", "AXTable", "AXArticle",
        "AXLandmarkMain", "AXLandmarkRegion", "AXParagraph", "AXBlockquote", "AXCode",
    ]

    static let manualAccessibilityAttribute = "AXManualAccessibility"
    static let enhancedUserInterfaceAttribute = "AXEnhancedUserInterface"
    private static let webContent = WebContentState()

    public init() {}

    // MARK: - ActionBackend

    public func pageState(pid: pid_t) async -> WebPageState? {
        await pageState(pid: pid, preferredVideoID: nil)
    }

    public func pageState(pid: pid_t, preferredVideoID: String?) async -> WebPageState? {
        guard AXIsProcessTrusted() else { return nil }
        let deadline = Date().addingTimeInterval(Self.singleCallBudgetSeconds)
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            guard let page = Self.webArea(pid: pid, deadline: deadline, preferredVideoID: preferredVideoID) else {
                return nil
            }
            return WebPageState(windowTitle: Self.string(page.window, kAXTitleAttribute),
                                pageURL: Self.string(page.area, kAXURLAttribute))
        }
    }

    public func tabAudioLabels(pid: pid_t, preferredVideoID: String?) async -> [String] {
        guard AXIsProcessTrusted() else { return [] }
        let deadline = Date().addingTimeInterval(Self.tabAudioWalkBudgetSeconds)
        let collected = LockedList<String>()
        return await Self.withinBudget(Self.tabAudioWalkBudgetSeconds, onTimeout: { collected.snapshot() }) {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.perElementTimeoutSeconds)
            let targetWindow = Self.webArea(pid: pid, deadline: deadline, preferredVideoID: preferredVideoID)?.window
                ?? Self.element(application, kAXFocusedWindowAttribute)
                ?? Self.element(application, kAXMainWindowAttribute)
                ?? Self.elements(application, kAXWindowsAttribute).first
            guard let targetWindow else { return [] }
            Self.collectTabAudioLabels(in: targetWindow, deadline: deadline, into: collected)
            return collected.snapshot()
        }
    }

    public func readWebPage(pid: pid_t, bundleIdentifier: String?, budget: TimeInterval) async -> WebPageDocument? {
        guard AXIsProcessTrusted() else { return nil }
        let effectiveBudget = max(0.1, budget)
        let running = NSRunningApplication(processIdentifier: pid)
        let resolvedBundleIdentifier = bundleIdentifier ?? running?.bundleIdentifier
        let needsNudge = AXElectronEnabler.isElectronOrChromiumApp(
            bundleIdentifier: resolvedBundleIdentifier,
            bundleURL: running?.bundleURL
        )
        var nudgeAttempts: [WebContentSetAttempt] = []
        if needsNudge {
            nudgeAttempts = await beginWebContentAccess(
                pid: pid,
                bundleIdentifier: resolvedBundleIdentifier,
                budget: min(Self.beginBudgetSeconds, max(1.0, effectiveBudget))
            )
        }
        defer {
            if needsNudge {
                _ = endWebContentAccess(pid: pid)
            }
        }
        let deadline = Date().addingTimeInterval(effectiveBudget)
        let collector = WebPageCollector(maxCharacters: Self.webPageWalkMaxCharacters)
        let retryAreaOnce = needsNudge && !nudgeAttempts.isEmpty
        return await Self.withinBudget(effectiveBudget, onTimeout: {
            collector.snapshot(timedOut: true)
        }) {
            Self.collectWebPage(
                pid: pid,
                deadline: deadline,
                retryAreaOnce: retryAreaOnce,
                collector: collector
            )
        }
    }

    public func walk(pid: pid_t, roles: Set<String>, budget: TimeInterval) async -> [WebElement] {
        guard AXIsProcessTrusted() else { return [] }
        let deadline = Date().addingTimeInterval(budget)
        let collected = LockedList<WebElement>()
        return await Self.withinBudget(budget, onTimeout: { collected.snapshot() }) {
            guard let page = Self.webArea(pid: pid, deadline: deadline) else { return [] }
            let cache = AXSnapshotReadCache(perElementTimeoutSeconds: Self.perElementTimeoutSeconds)
            var queue: [(node: AXUIElement, logicalDepth: Int, physicalDepth: Int)] = [(page.area, 0, 0)]
            var head = 0
            var visitedKeys: Set<AXElementKey> = [AXElementKey(element: page.area)]
            var visited = 0

            while head < queue.count, visited < Self.pageWalkMaxNodes, Date() < deadline {
                let (node, logicalDepth, physicalDepth) = queue[head]
                head += 1
                if physicalDepth > AXWrapperPolicy.maxPhysicalDepth { continue }
                visited += 1

                let attrs = cache.attributes(for: node)
                // Strictly skip secure text fields and never descend into them.
                if attrs.isSecure { continue }
                guard let role = attrs.role, !role.isEmpty else { continue }

                if roles.contains(role) {
                    collected.append(Self.webElement(node, role: role, attributes: attrs, cache: cache))
                }

                let isTransparent: Bool
                if AXWrapperPolicy.transparentWrapperRoles.contains(role),
                   Self.nonEmptyTrimmed(attrs.title) == nil,
                   Self.nonEmptyTrimmed(attrs.description) == nil,
                   Self.nonEmptyTrimmed(attrs.help) == nil {
                    let actions = cache.actions(for: node)
                    isTransparent = AXWrapperPolicy.isTransparentWebWrapper(attributes: attrs, actions: actions)
                } else {
                    isTransparent = false
                }

                let nextLogicalDepth = isTransparent ? logicalDepth : (logicalDepth + 1)
                let nextPhysicalDepth = physicalDepth + 1
                guard nextLogicalDepth <= Self.pageWalkMaxDepth,
                      nextPhysicalDepth <= AXWrapperPolicy.maxPhysicalDepth else { continue }

                let room = Self.pageWalkMaxNodes - visited - (queue.count - head)
                guard room > 0 else { continue }
                var added = 0
                for child in attrs.children {
                    if added >= room { break }
                    let key = AXElementKey(element: child)
                    guard visitedKeys.insert(key).inserted else { continue }
                    queue.append((child, nextLogicalDepth, nextPhysicalDepth))
                    added += 1
                }
            }
            return collected.snapshot()
        }
    }

    public func press(_ element: WebElement) async -> ActionEffect {
        await pressHandle(element.handle, cachedLabel: element.label)
    }

    public func readBack(_ element: WebElement) async -> WebElement? {
        guard AXIsProcessTrusted() else { return nil }
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            let cache = AXSnapshotReadCache(perElementTimeoutSeconds: Self.perElementTimeoutSeconds)
            let attrs = cache.attributes(for: element.handle)
            // A failed role read means the element is gone.
            guard let role = attrs.role, !role.isEmpty, !attrs.isSecure else { return nil }
            return Self.webElement(element.handle, role: role, attributes: attrs, cache: cache)
        }
    }

    // MARK: - Drive mode

    private static let pressParentLevels = 3

    public func element(at point: CGPoint, pid: pid_t) async -> ScreenElement? {
        guard AXIsProcessTrusted() else { return nil }
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.perElementTimeoutSeconds)
            var found: AXUIElement?
            guard AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &found) == .success,
                  var node = found else { return nil }
            // A label inside a button is hit; the button is what gets pressed.
            for _ in 0...Self.pressParentLevels {
                if let hit = Self.screenElement(node), FrameGuard.contains(point, in: hit.frame),
                   hit.isSecure || Self.canPress(node) { return hit }
                guard let parent = Self.element(node, kAXParentAttribute) else { return nil }
                node = parent
            }
            return nil
        }
    }

    public func focusedElement(pid: pid_t) async -> ScreenElement? {
        guard AXIsProcessTrusted() else { return nil }
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.perElementTimeoutSeconds)
            return Self.element(application, kAXFocusedUIElementAttribute).flatMap { Self.screenElement($0) }
        }
    }

    public func interactiveElements(pid: pid_t, budget: TimeInterval) async -> [ScreenElement] {
        guard AXIsProcessTrusted() else { return [] }
        let effectiveBudget = max(0.05, budget)
        let deadline = Date().addingTimeInterval(effectiveBudget)
        let collected = LockedList<ScreenElement>()
        let resolvedWindowFrame = LockedBox<CGRect?>(nil)
        return await Self.withinBudget(effectiveBudget,
                                       onTimeout: {
                                           Self.sortedInteractiveElements(
                                               collected.snapshot(),
                                               windowFrame: resolvedWindowFrame.get()
                                           )
                                       }) {
            // Ensure Chromium / Electron accessibility tree is exposed once per (pid, startTime)
            // with 3.0 s refusal backoff on .apiDisabled / .cannotComplete.
            _ = AXElectronEnabler.shared.ensureEnabledIfNeeded(pid: pid)
            guard Date() < deadline else { return [] }

            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.perElementTimeoutSeconds)
            guard let window = Self.element(application, kAXFocusedWindowAttribute)
                    ?? Self.element(application, kAXMainWindowAttribute)
                    ?? Self.elements(application, kAXWindowsAttribute).first else { return [] }

            let rawWindowFrame = Self.frame(of: window)
            let windowFrame: CGRect? = (rawWindowFrame.width > 0 && rawWindowFrame.height > 0) ? rawWindowFrame : nil
            let subtreeCullBounds: CGRect? = windowFrame?.insetBy(dx: -80, dy: -80)
            resolvedWindowFrame.set(windowFrame)

            let cache = AXSnapshotReadCache(perElementTimeoutSeconds: Self.perElementTimeoutSeconds)
            var queue: [(node: AXUIElement, logicalDepth: Int, physicalDepth: Int)] = [(window, 0, 0)]
            var head = 0
            var visitedKeys: Set<AXElementKey> = [AXElementKey(element: window)]
            var visited = 0

            while head < queue.count, visited < Self.interactiveWalkMaxNodes, Date() < deadline {
                let (node, logicalDepth, physicalDepth) = queue[head]
                head += 1
                if physicalDepth > AXWrapperPolicy.maxPhysicalDepth { continue }
                visited += 1

                let attrs = cache.attributes(for: node)
                // Strictly skip secure text fields and never descend into them.
                if attrs.isSecure { continue }
                let role = attrs.role ?? ""

                let mayBeEditable = Self.textInputRoles.contains(role) || attrs.numberOfCharacters != nil
                let canSet = mayBeEditable ? cache.canSetValue(for: node) : false

                var isTransparent = false
                var canPress = false
                if !canSet,
                   AXWrapperPolicy.transparentWrapperRoles.contains(role),
                   Self.nonEmptyTrimmed(attrs.title) == nil,
                   Self.nonEmptyTrimmed(attrs.description) == nil,
                   Self.nonEmptyTrimmed(attrs.help) == nil {
                    let actions = cache.actions(for: node)
                    if AXWrapperPolicy.isTransparentWebWrapper(attributes: attrs, actions: actions) {
                        isTransparent = true
                    } else {
                        canPress = actions.contains(kAXPressAction)
                    }
                } else if !canSet,
                          !role.isEmpty,
                          !Self.interactiveRoles.contains(role),
                          !Self.nonPressableStructuralRoles.contains(role) {
                    canPress = cache.canPress(for: node)
                }

                if !isTransparent,
                   !role.isEmpty,
                   role != "AXWindow",
                   (canSet || Self.interactiveRoles.contains(role) || canPress),
                   attrs.isEnabled != false,
                   Self.isVisibleFrame(attrs.frame) {
                    let label = AXLabelSynthesizer.resolveInteractiveLabel(
                        for: node,
                        attributes: attrs,
                        cache: cache,
                        canPress: canPress
                    )
                    if !label.isEmpty || canSet {
                        let value = Self.clippedTextValue(
                            of: node,
                            role: role,
                            isSecure: false,
                            allowAnyEditableString: canSet,
                            cache: cache
                        )
                        collected.append(ScreenElement(
                            role: role, label: label, frame: attrs.frame, isSecure: false,
                            canSetValue: canSet, value: value, handle: node))
                    }
                }

                // Skip descending into laid-out section subtrees that lie entirely outside the
                // visible window viewport (e.g. off-screen header/hero sections above a bottom form
                // in Safari or Chrome) so the node budget reaches visible controls immediately.
                if let cullBounds = subtreeCullBounds,
                   !role.isEmpty,
                   !Self.neverPruneContainerRoles.contains(role),
                   Self.isVisibleFrame(attrs.frame),
                   !attrs.frame.intersects(cullBounds) {
                    continue
                }

                // Transparent web wrappers consume 0 logical depth, still bounded by maxPhysicalDepth.
                let nextLogicalDepth = isTransparent ? logicalDepth : (logicalDepth + 1)
                let nextPhysicalDepth = physicalDepth + 1
                guard nextLogicalDepth <= Self.interactiveWalkMaxDepth,
                      nextPhysicalDepth <= AXWrapperPolicy.maxPhysicalDepth else { continue }

                let room = Self.interactiveWalkMaxNodes - visited - (queue.count - head)
                guard room > 0 else { continue }
                var added = 0
                for child in attrs.preferredVisibleOrAllChildren {
                    if added >= room { break }
                    let key = AXElementKey(element: child)
                    guard visitedKeys.insert(key).inserted else { continue }
                    queue.append((child, nextLogicalDepth, nextPhysicalDepth))
                    added += 1
                }
            }

            return Self.sortedInteractiveElements(collected.snapshot(), windowFrame: windowFrame)
        }
    }

    public func focusedWindowFrame(pid: pid_t) async -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, Self.perElementTimeoutSeconds)
            guard let window = Self.element(application, kAXFocusedWindowAttribute)
                    ?? Self.element(application, kAXMainWindowAttribute) else { return nil }
            AXUIElementSetMessagingTimeout(window, Self.perElementTimeoutSeconds)
            let frame = Self.frame(of: window)
            return frame == .zero ? nil : frame
        }
    }

    public func press(_ element: ScreenElement) async -> ActionEffect {
        guard !element.isSecure else { return .noop }
        return await pressHandle(element.handle, cachedLabel: element.label)
    }

    private func pressHandle(_ handle: AXUIElement, cachedLabel: String) async -> ActionEffect {
        guard AXIsProcessTrusted() else { return .noop }
        // The backstop: a control that sends or discards is never pressed, whoever asked (SendGuard).
        guard SendGuard.mayPress(label: cachedLabel) else { return .noop }
        let pressAttempted = AtomicFlag()
        // A press that timed out may still have landed, so it is not a refusal once performed.
        return await Self.withinBudget(Self.singleCallBudgetSeconds,
                                       onTimeout: { pressAttempted.isSet ? .unverifiable : .noop }) {
            // 1-IPC live stale-label, enabled, and secure-field verification before AXPress.
            let (staleCheck, liveSnapshot) = AXStaleLabelGuard.verifyLiveElementWithSnapshot(
                handle,
                expectedLabel: cachedLabel,
                perElementTimeoutSeconds: Self.perElementTimeoutSeconds
            )
            guard staleCheck.isSafeToPress, let live = liveSnapshot else { return .noop }
            guard Self.mayPressLive(handle, cachedLabel: cachedLabel, liveSnapshot: live) else { return .noop }
            pressAttempted.set()
            return AXUIElementPerformAction(handle, kAXPressAction as CFString) == .success ? .unverifiable : .noop
        }
    }

    public func type(_ text: String, into element: ScreenElement) async -> ActionEffect {
        guard AXIsProcessTrusted(), element.canSetValue, !element.isSecure, !text.isEmpty else { return .noop }
        return await Self.withinBudget(Self.accessSetBudgetSeconds, onTimeout: { .unverifiable }) {
            AXUIElementSetMessagingTimeout(element.handle, Self.accessSetTimeoutSeconds)
            let role = Self.string(element.handle, kAXRoleAttribute) ?? ""
            guard !Self.isSecure(element.handle, role: role) else { return .noop }
            let old = Self.rawText(element.handle, kAXValueAttribute) ?? ""
            let combined = old + text
            guard AXUIElementSetAttributeValue(element.handle, kAXValueAttribute as CFString, combined as CFString) == .success
            else { return .noop }
            return Self.rawText(element.handle, kAXValueAttribute) == combined ? .confirmed : .partial
        }
    }

    public func readBack(_ element: ScreenElement) async -> ScreenElement? {
        guard AXIsProcessTrusted() else { return nil }
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            guard let now = Self.screenElement(element.handle), !now.isSecure else { return nil }
            return now
        }
    }

    // MARK: - Settle-Aware Polling & Layer-0 Window Diff

    /// On-screen layer-0 (`kCGWindowLayer == 0`) window IDs owned by `pid`.
    public static func currentLayer0WindowIDs(for pid: pid_t) -> Set<CGWindowID> {
        AXSettlePoller.currentLayer0WindowIDs(for: pid)
    }

    /// Fast, secure-gated lightweight AX signature of `pid`'s front window and focused element.
    public func currentAXSignature(pid: pid_t) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            AXSettlePoller.lightweightAXSignature(pid: pid)
        }
    }

    /// Polls layer-0 window IDs and lightweight AX state until a UI mutation stabilizes
    /// (`stabilityMs` across consecutive readings), fast-exits if nothing changes for
    /// `noChangeFastExitMs`, and caps total wait at `maxWaitMs`.
    public func waitUntilSettled(
        pid: pid_t,
        baselineSignature: String?,
        baselineWindowIDs: Set<CGWindowID>,
        pollIntervalMs: UInt64 = 30,
        stabilityMs: UInt64 = 150,
        noChangeFastExitMs: UInt64 = 500,
        maxWaitMs: UInt64 = 2500
    ) async -> AXSettleOutcome {
        await AXSettlePoller.waitUntilSettled(
            pid: pid,
            baselineSignature: baselineSignature,
            baselineWindowIDs: baselineWindowIDs,
            pollIntervalMs: pollIntervalMs,
            stabilityMs: stabilityMs,
            noChangeFastExitMs: noChangeFastExitMs,
            maxWaitMs: maxWaitMs
        )
    }

    // MARK: - Background-Window Drive

    public func primaryWindowInfo(pid: pid_t) async -> (windowID: CGWindowID, frameCG: CGRect)? {
        guard AXIsProcessTrusted(), pid > 0 else { return nil }
        return BackgroundWindowResolver.primaryWindowInfo(pid: pid)
    }

    public func backgroundScroll(
        at globalCGPoint: CGPoint,
        pid: pid_t,
        windowID: CGWindowID,
        direction: ScrollDirection,
        pages: Double
    ) async -> BackgroundActionResult {
        if BackgroundWindowResolver.isReadOnlyGuarded(pid: pid) {
            return .refused("This app blocks synthesized input to protect your session; read-only observation only.")
        }
        guard AXIsProcessTrusted(), pid > 0 else {
            return .needsFocus("Accessibility permission is required for background scroll.")
        }
        return await Self.withinBudget(
            Self.singleCallBudgetSeconds,
            onTimeout: { .needsFocus("Background AX scroll timed out.") }
        ) {
            BackgroundWindowScroll.scrollAX(
                at: globalCGPoint,
                pid: pid,
                windowID: windowID,
                direction: direction,
                pages: pages
            )
        }
    }

    public func backgroundTypeSelectedText(
        _ text: String,
        pid: pid_t
    ) async -> BackgroundActionResult {
        if BackgroundWindowResolver.isReadOnlyGuarded(pid: pid) {
            return .refused("This app blocks synthesized input to protect your session; read-only observation only.")
        }
        guard AXIsProcessTrusted(), pid > 0 else {
            return .needsFocus("Accessibility permission is required for background typing.")
        }
        return await Self.withinBudget(
            Self.singleCallBudgetSeconds,
            onTimeout: { .refused("Background AX text insertion timed out before verifying field security.") }
        ) {
            BackgroundWindowAXText.typeSelectedText(text, pid: pid)
        }
    }

    public func visibleWindowTextSnapshot(pid: pid_t, budget: TimeInterval) async -> String {
        guard AXIsProcessTrusted(), pid > 0 else { return "" }
        let clampedBudget = max(0.05, min(budget, 1.0))
        return await Self.withinBudget(clampedBudget + 0.1, onTimeout: { "" }) {
            BackgroundWindowAXText.visibleWindowTextSnapshot(pid: pid, budget: clampedBudget)
        }
    }

    /// Role, name, frame, secure flag and clipped value of any element. A secure field is never read for its name or value.
    private static func screenElement(_ node: AXUIElement) -> ScreenElement? {
        let cache = AXSnapshotReadCache(perElementTimeoutSeconds: perElementTimeoutSeconds)
        let attrs = cache.attributes(for: node)
        guard let role = attrs.role, !role.isEmpty else { return nil }
        let secure = attrs.isSecure
        let label = secure ? "" : AXLabelSynthesizer.resolveInteractiveLabel(
            for: node,
            attributes: attrs,
            cache: cache,
            canPress: false
        )
        let canSet = !secure && cache.canSetValue(for: node)
        let value = clippedTextValue(
            of: node,
            role: role,
            isSecure: secure,
            allowAnyEditableString: canSet,
            cache: cache
        )
        return ScreenElement(role: role, label: label, frame: attrs.frame, isSecure: secure, canSetValue: canSet,
                             value: value, handle: node)
    }

    private static func canSetValue(_ node: AXUIElement) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable) == .success
            && settable.boolValue
    }

    private static func isVisibleFrame(_ frame: CGRect) -> Bool {
        guard !frame.isNull, !frame.isInfinite,
              frame.origin.x.isFinite, frame.origin.y.isFinite,
              frame.size.width.isFinite, frame.size.height.isFinite else { return false }
        return frame.size.width >= interactiveMinDimension && frame.size.height >= interactiveMinDimension
    }

    private static func clippedTextValue(of node: AXUIElement, role: String, isSecure: Bool,
                                         allowAnyEditableString: Bool = false,
                                         cache: AXSnapshotReadCache? = nil) -> String? {
        guard !isSecure else { return nil }
        guard textInputRoles.contains(role) || allowAnyEditableString else { return nil }
        let raw: String?
        if let cache {
            raw = cache.safeRawTextValue(for: node)
        } else {
            raw = rawText(node, kAXValueAttribute)
        }
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxValueCharacters))
    }

    /// Pure viewport-first ordering for harvested interactive elements. Elements whose frames
    /// intersect `windowFrame` (within 8 pt slack) always precede off-screen DOM elements, and
    /// when more than `maxElements` items are visible in the viewport, editable inputs are
    /// guaranteed to survive truncation ahead of excess links/buttons.
    public static func prioritizedInteractiveIndices(
        items: [(frame: CGRect, role: String, label: String, isEditable: Bool)],
        windowFrame: CGRect?,
        maxElements: Int = interactiveMaxElements
    ) -> [Int] {
        guard maxElements > 0, !items.isEmpty else { return [] }
        let visibleBounds: CGRect? = windowFrame.flatMap { rect in
            (rect.width > 0 && rect.height > 0) ? rect.insetBy(dx: -8, dy: -8) : nil
        }

        func readingOrder(_ lhsIdx: Int, _ rhsIdx: Int) -> Bool {
            let lhs = items[lhsIdx]
            let rhs = items[rhsIdx]
            let bandA = floor(lhs.frame.minY / interactiveRowBandHeight)
            let bandB = floor(rhs.frame.minY / interactiveRowBandHeight)
            if bandA != bandB { return bandA < bandB }
            if lhs.frame.minX != rhs.frame.minX { return lhs.frame.minX < rhs.frame.minX }
            if lhs.frame.minY != rhs.frame.minY { return lhs.frame.minY < rhs.frame.minY }
            if lhs.role != rhs.role { return lhs.role < rhs.role }
            return lhs.label < rhs.label
        }

        var inViewport: [Int] = []
        var offScreen: [Int] = []
        inViewport.reserveCapacity(items.count)
        for index in items.indices {
            if let visibleBounds {
                if items[index].frame.intersects(visibleBounds) {
                    inViewport.append(index)
                } else {
                    offScreen.append(index)
                }
            } else {
                inViewport.append(index)
            }
        }

        inViewport.sort(by: readingOrder)
        if inViewport.count > maxElements {
            let editableVisible = inViewport.filter { items[$0].isEditable }
            if editableVisible.count < maxElements {
                let editableSet = Set(editableVisible)
                let remainingSlots = maxElements - editableVisible.count
                let nonEditableKept = inViewport.filter { !editableSet.contains($0) }.prefix(remainingSlots)
                var kept = Array(editableVisible)
                kept.append(contentsOf: nonEditableKept)
                kept.sort(by: readingOrder)
                return kept
            }
            return Array(editableVisible.prefix(maxElements))
        }

        if inViewport.isEmpty && !offScreen.isEmpty {
            offScreen.sort(by: readingOrder)
            return Array(offScreen.prefix(maxElements))
        }
        return inViewport
    }

    private static func sortedInteractiveElements(
        _ elements: [ScreenElement],
        windowFrame: CGRect? = nil
    ) -> [ScreenElement] {
        let descriptors = elements.map { element in
            (
                frame: element.frame,
                role: element.role,
                label: element.label,
                isEditable: element.canSetValue || Self.textInputRoles.contains(element.role)
            )
        }
        let indices = prioritizedInteractiveIndices(
            items: descriptors,
            windowFrame: windowFrame,
            maxElements: Self.interactiveMaxElements
        )
        return indices.map { elements[$0] }
    }

    private static func canPress(_ node: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(node, &names) == .success, let list = names as? [String] else { return false }
        return list.contains(kAXPressAction)
    }

    public func lastManualAccessibilityResult(pid: pid_t) -> Int32? {
        Self.webContent.lastManualResult(for: pid)
    }

    public func webContentMode(pid: pid_t) -> WebContentAccessMode {
        Self.webContent.mode(for: pid)
    }

    @discardableResult
    public func endWebContentAccess(pid: pid_t) -> WebContentRestoreReport {
        guard let previous = Self.webContent.finish(pid, voiceOverOn: NSWorkspace.shared.isVoiceOverEnabled) else {
            return WebContentRestoreReport(restored: false, axError: nil, readBackAfterRestore: nil)
        }
        if !previous {
            AXElectronEnabler.shared.forget(pid: pid)
        }
        // Its own app element with the same generous timeout as the set: a busy browser can take longer than
        // the per-element limit to answer an app-level write, and a spurious failure here would leave the
        // switch on.
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, Self.accessSetTimeoutSeconds)
        let result = AXUIElementSetAttributeValue(application, Self.enhancedUserInterfaceAttribute as CFString,
                                                  previous ? kCFBooleanTrue : kCFBooleanFalse)
        let readBack = Self.readBackText(application, Self.enhancedUserInterfaceAttribute)
        print("🧭 AXEnhancedUserInterface restored to \(previous) on pid \(pid): AXError \(result.rawValue), read back \(readBack)")
        return WebContentRestoreReport(restored: result == .success, axError: result.rawValue, readBackAfterRestore: readBack)
    }

    public func beginWebContentAccess(pid: pid_t) async -> [WebContentSetAttempt] {
        await beginWebContentAccess(pid: pid, bundleIdentifier: nil, budget: Self.beginBudgetSeconds)
    }

    public func beginWebContentAccess(pid: pid_t, budget: TimeInterval) async -> [WebContentSetAttempt] {
        let bounded = min(Self.beginBudgetSeconds, max(0.2, budget))
        return await beginWebContentAccess(pid: pid, bundleIdentifier: nil, budget: bounded)
    }

    private func beginWebContentAccess(pid: pid_t, bundleIdentifier: String?, budget: TimeInterval) async -> [WebContentSetAttempt] {
        guard AXIsProcessTrusted() else { return [] }
        let running = NSRunningApplication(processIdentifier: pid)
        let resolvedBundleIdentifier = bundleIdentifier ?? running?.bundleIdentifier
        guard AXElectronEnabler.isElectronOrChromiumApp(
            bundleIdentifier: resolvedBundleIdentifier,
            bundleURL: running?.bundleURL
        ) else { return [] }
        let attempts = LockedList<WebContentSetAttempt>()
        let cancelled = Self.webContent.acquire(pid: pid)
        return await Self.withinBudget(budget, onTimeout: {
            cancelled.set()
            return attempts.snapshot()
        }) {
            defer { Self.webContent.releaseFlag(cancelled, for: pid) }
            Self.setWebContentAccess(pid: pid, attempts: attempts, cancelled: cancelled)
            return attempts.snapshot()
        }
    }

    // MARK: - Mail pages (drafts)

    public func webAreaStatus(pid: pid_t, preferredDomain: String) async -> WebAreaStatus? {
        guard AXIsProcessTrusted() else { return nil }
        let deadline = Date().addingTimeInterval(Self.singleCallBudgetSeconds)
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            guard let page = Self.webArea(pid: pid, deadline: deadline, preferredDomain: preferredDomain) else { return nil }
            AXUIElementSetMessagingTimeout(page.area, Self.perElementTimeoutSeconds)
            return WebAreaStatus(url: Self.string(page.area, kAXURLAttribute),
                                 childCount: Self.elements(page.area, kAXChildrenAttribute).count)
        }
    }

    public func pageURL(pid: pid_t, preferredDomain: String) async -> String? {
        guard AXIsProcessTrusted() else { return nil }
        let deadline = Date().addingTimeInterval(Self.singleCallBudgetSeconds)
        return await Self.withinBudget(Self.singleCallBudgetSeconds, onTimeout: { nil }) {
            Self.webArea(pid: pid, deadline: deadline, preferredDomain: preferredDomain)
                .flatMap { Self.string($0.area, kAXURLAttribute) }
        }
    }

    public func composeFields(pid: pid_t, service: EmailService, budget: TimeInterval) async -> [ComposeField] {
        guard AXIsProcessTrusted() else { return [] }
        let deadline = Date().addingTimeInterval(budget)
        let found = LockedList<ComposeField>()
        return await Self.withinBudget(budget, onTimeout: { found.snapshot() }) {
            guard let page = Self.webArea(pid: pid, deadline: deadline, preferredDomain: LabelMap.preferredDomain(for: service)) else { return [] }
            _ = AccessibilityTreeWalk.breadthFirst(
                roots: [page.area], maxNodes: Self.pageWalkMaxNodes, maxDepth: Self.pageWalkMaxDepth,
                children: { Self.elements($0, kAXChildrenAttribute) },
                shouldStop: { Date() >= deadline },
                visit: { node, _ in
                    AXUIElementSetMessagingTimeout(node, Self.perElementTimeoutSeconds)
                    let role = Self.string(node, kAXRoleAttribute)
                    guard LabelMap.isComposeBody(role: role, description: Self.string(node, kAXDescriptionAttribute), service: service),
                          !Self.isSecure(node, role: role ?? "") else { return false }
                    var settable: DarwinBoolean = false
                    guard AXUIElementIsAttributeSettable(node, kAXValueAttribute as CFString, &settable) == .success,
                          settable.boolValue else { return false }
                    found.append(ComposeField(isEmpty: (Self.rawText(node, kAXValueAttribute) ?? "").isEmpty, handle: node))
                    return false
                })
            return found.snapshot()
        }
    }

    public func setValue(_ text: String, in field: ComposeField, appending: Bool) async -> Bool {
        guard AXIsProcessTrusted(), !text.isEmpty else { return false }
        return await Self.withinBudget(Self.accessSetBudgetSeconds, onTimeout: { false }) {
            AXUIElementSetMessagingTimeout(field.handle, Self.accessSetTimeoutSeconds)
            let role = Self.string(field.handle, kAXRoleAttribute) ?? ""
            guard !Self.isSecure(field.handle, role: role) else { return false }
            var combined = text
            if appending {
                guard let old = Self.rawText(field.handle, kAXValueAttribute) else { return false }
                combined = old.isEmpty ? text : old + "\n\n" + text
            }
            // The only write a draft makes to a page: the body's value. No focus, no raise, no event.
            guard AXUIElementSetAttributeValue(field.handle, kAXValueAttribute as CFString, combined as CFString) == .success,
                  let after = Self.rawText(field.handle, kAXValueAttribute) else { return false }
            return after.trimmingCharacters(in: .whitespacesAndNewlines) == combined.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public func messageRows(pid: pid_t, preferredDomain: String, budget: TimeInterval) async -> [WebElement] {
        guard AXIsProcessTrusted() else { return [] }
        let deadline = Date().addingTimeInterval(budget)
        let collected = LockedList<WebElement>()
        return await Self.withinBudget(budget, onTimeout: { collected.snapshot() }) {
            guard let page = Self.webArea(pid: pid, deadline: deadline, preferredDomain: preferredDomain) else { return [] }
            _ = AccessibilityTreeWalk.breadthFirst(
                roots: [page.area], maxNodes: Self.pageWalkMaxNodes, maxDepth: Self.pageWalkMaxDepth,
                children: { Self.elements($0, kAXChildrenAttribute) },
                shouldStop: { Date() >= deadline },
                visit: { node, _ in
                    AXUIElementSetMessagingTimeout(node, Self.perElementTimeoutSeconds)
                    guard let role = Self.string(node, kAXRoleAttribute), LabelMap.isThreadRow(role: role) else { return false }
                    collected.append(Self.draftElement(node, role: role))
                    return false
                })
            return collected.snapshot()
        }
    }

    public func readThread(pid: pid_t, preferredDomain: String, budget: TimeInterval) async -> ThreadPage {
        guard AXIsProcessTrusted() else { return ThreadPage(items: [], replyButton: nil) }
        let deadline = Date().addingTimeInterval(budget)
        let items = LockedList<PageItem>()
        let reply = LockedList<WebElement>()
        return await Self.withinBudget(budget, onTimeout: { ThreadPage(items: items.snapshot(), replyButton: reply.snapshot().last) }) {
            guard let page = Self.webArea(pid: pid, deadline: deadline, preferredDomain: preferredDomain) else {
                return ThreadPage(items: [], replyButton: nil)
            }
            // Document order: a stack, with each node's children pushed in reverse.
            var stack: [(node: AXUIElement, depth: Int)] = [(page.area, 0)]
            var visited = 0
            while let (node, depth) = stack.popLast(), visited < Self.pageWalkMaxNodes, depth <= Self.pageWalkMaxDepth, Date() < deadline {
                visited += 1
                AXUIElementSetMessagingTimeout(node, Self.perElementTimeoutSeconds)
                let role = Self.string(node, kAXRoleAttribute) ?? ""
                if Self.isSecure(node, role: role) { continue }
                if role == LabelMap.staticTextRole {
                    if let text = Self.string(node, kAXValueAttribute), !text.isEmpty { items.append(.text(String(text.prefix(400)))) }
                    continue
                }
                if role == LabelMap.buttonRole {
                    let element = Self.draftElement(node, role: role)
                    items.append(.button(element.label))
                    if LabelMap.isReplyButton(role: role, label: element.label) { reply.append(element) }
                    continue
                }
                for child in Self.elements(node, kAXChildrenAttribute).reversed() { stack.append((child, depth + 1)) }
            }
            return ThreadPage(items: items.snapshot(), replyButton: reply.snapshot().last)
        }
    }

    public func pressControl(_ element: WebElement) async -> ActionEffect {
        guard LabelMap.mayPressInDraft(role: element.role) else { return .noop }
        return await press(element)
    }

    /// A row or button of a mail page: named by its title or description, else by its static texts (a row's
    /// are gathered a few levels down, since a mail row keeps the sender in a nested cell).
    private static func draftElement(_ node: AXUIElement, role: String) -> WebElement {
        let label = WebPageReading.label(
            title: string(node, kAXTitleAttribute), description: string(node, kAXDescriptionAttribute),
            childTexts: nestedTexts(of: node, maxDepth: role == LabelMap.threadRowRole ? 4 : 1))
        return WebElement(role: role, label: label, url: nil, frame: frame(of: node), handle: node)
    }

    private static func nestedTexts(of root: AXUIElement, maxDepth: Int) -> [String] {
        var texts: [String] = []
        var frontier = [root]
        for _ in 0..<maxDepth {
            var next: [AXUIElement] = []
            for node in frontier {
                for child in elements(node, kAXChildrenAttribute) {
                    AXUIElementSetMessagingTimeout(child, perElementTimeoutSeconds)
                    let childRole = string(child, kAXRoleAttribute) ?? ""
                    if isSecure(child, role: childRole) { continue }
                    if childRole == LabelMap.staticTextRole {
                        if let text = string(child, kAXValueAttribute) { texts.append(text) }
                    } else {
                        next.append(child)
                    }
                    if texts.count >= 10 { return texts }
                }
            }
            frontier = next
        }
        return texts
    }

    /// A string attribute exactly as stored (an empty string stays empty; a missing or unreadable value is nil
    /// except for AXNoValue, which reads as empty).
    private static func rawText(_ element: AXUIElement, _ attribute: String) -> String? {
        var raw: CFTypeRef?
        let read = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
        if read == .noValue { return "" }
        guard read == .success else { return nil }
        return raw as? String
    }

    // MARK: - Finding the page

    /// Tells the app an assistive client is reading, so it exposes its web content. What to call, and
    /// when to retry, is WebContentAccess's decision: AXManualAccessibility first, and when the app says
    /// it is unsupported (or fails twice), AXEnhancedUserInterface for the rest of the run (restored by
    /// endWebContentAccess). Runs on the app element with `accessSetTimeoutSeconds`, waiting out the retry
    /// gap itself, so the caller makes one call per run. Every attempt is printed and recorded, so a real
    /// run shows what the app answered.
    private static func setWebContentAccess(pid: pid_t, attempts: LockedList<WebContentSetAttempt>, cancelled: AtomicFlag) {
        let running = NSRunningApplication(processIdentifier: pid)
        let bundleIdentifier = running?.bundleIdentifier
        let version = running?.bundleURL.flatMap { Bundle(url: $0)?.infoDictionary?["CFBundleShortVersionString"] as? String }
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, accessSetTimeoutSeconds)
        let name = bundleIdentifier ?? "?"

        func record(_ attribute: String, code: Int32, at uptime: Double) {
            var listed = false
            var names: CFArray?
            if AXUIElementCopyAttributeNames(application, &names) == .success, let names = names as? [String] {
                listed = names.contains(attribute)
            }
            var settableFlag: DarwinBoolean = false
            let settable = AXUIElementIsAttributeSettable(application, attribute as CFString, &settableFlag) == .success
                ? settableFlag.boolValue : nil
            attempts.append(WebContentSetAttempt(
                attribute: attribute, axError: code, uptimeMs: Int(uptime * 1000),
                timeoutSeconds: Double(accessSetTimeoutSeconds), readBack: readBackText(application, attribute),
                voiceOverOn: NSWorkspace.shared.isVoiceOverEnabled, appBundleId: bundleIdentifier, appVersion: version,
                attributeListed: listed, settable: settable))
        }

        let identity = AXElectronEnabler.processIdentity(for: pid)
            ?? AXElectronEnabler.ProcessIdentity(pid: pid, startSec: 0, startUsec: 0)

        for _ in 0..<beginMaxSteps {
            guard !cancelled.isSet else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if AXElectronEnabler.shared.isInBackoff(identity: identity, now: now) {
                return
            }
            guard let action = webContent.nextAction(for: pid, now: now) else {
                if webContent.isSettled(for: pid) { return }
                // Too soon after the last try: wait out the gap in short slices so cancellation stops promptly.
                for _ in 0..<5 {
                    guard !cancelled.isSet else { return }
                    Thread.sleep(forTimeInterval: 0.11)
                }
                continue
            }
            switch action {
            case .setManual:
                guard !cancelled.isSet else { return }
                let result = AXUIElementSetAttributeValue(application, manualAccessibilityAttribute as CFString, kCFBooleanTrue)
                webContent.recordManual(code: result.rawValue, for: pid)
                record(manualAccessibilityAttribute, code: result.rawValue, at: now)
                print("🧭 AXManualAccessibility set on \(name) pid \(pid): AXError \(result.rawValue)")
                if result == .success {
                    AXElectronEnabler.shared.recordSuccess(identity: identity)
                } else if AXElectronEnabler.isBackoffErrorCode(result.rawValue) {
                    AXElectronEnabler.shared.recordError(identity: identity, axError: result.rawValue, now: now)
                    return
                }
            case .setEnhanced(let readPreviousFirst):
                if readPreviousFirst {
                    guard !cancelled.isSet else { return }
                    var raw: CFTypeRef?
                    let read = AXUIElementCopyAttributeValue(application, enhancedUserInterfaceAttribute as CFString, &raw)
                    let previous = read == .success ? (raw as? NSNumber)?.boolValue : nil
                    webContent.recordPrevious(previous, voiceOverOn: NSWorkspace.shared.isVoiceOverEnabled, for: pid)
                    print("🧭 AXEnhancedUserInterface read on \(name) pid \(pid): AXError \(read.rawValue), value \(previous.map(String.init) ?? "unreadable")")
                }
                guard !cancelled.isSet else { return }
                let result = AXUIElementSetAttributeValue(application, enhancedUserInterfaceAttribute as CFString, kCFBooleanTrue)
                webContent.recordEnhanced(code: result.rawValue, for: pid)
                record(enhancedUserInterfaceAttribute, code: result.rawValue, at: now)
                print("🧭 AXEnhancedUserInterface set on \(name) pid \(pid): AXError \(result.rawValue)")
                if result == .success {
                    AXElectronEnabler.shared.recordSuccess(identity: identity)
                } else if AXElectronEnabler.isBackoffErrorCode(result.rawValue) {
                    AXElectronEnabler.shared.recordError(identity: identity, axError: result.rawValue, now: now)
                    return
                }
            }
        }
    }

    /// An attribute's value as text for the log: "1" or "0" for a boolean, "error <code>" when it could not be read.
    static func readBackText(_ element: AXUIElement, _ attribute: String) -> String {
        var raw: CFTypeRef?
        let read = AXUIElementCopyAttributeValue(element, attribute as CFString, &raw)
        guard read == .success, let raw else { return "error \(read.rawValue)" }
        if let number = raw as? NSNumber { return number.stringValue }
        return String(describing: raw)
    }

    private static func matchesPreferredDomain(_ urlString: String?, domain: String) -> Bool {
        let target = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !target.isEmpty,
              WebPageReading.isWebURL(urlString),
              let host = urlString.flatMap({ URLComponents(string: $0)?.host?.lowercased() }) else {
            return false
        }
        return host == target || host.hasSuffix("." + target)
    }

    private static func matchesPreferredVideoID(_ urlString: String?, videoID: String) -> Bool {
        guard !videoID.isEmpty else { return false }
        return MediaPlaybackCheck.videoID(inWatchURL: urlString) == videoID
    }

    /// The web area to read: when `preferredVideoID` is given, checks all windows (up to
    /// `windowFallbackMaxWindows`) and strongly prefers the window showing `v=<preferredVideoID>`.
    /// Otherwise, when `preferredDomain` is given, prefers a window matching `preferredDomain`,
    /// falling back to the front window (if it has a web URL) or the best candidate web area.
    private static func webArea(
        pid: pid_t,
        deadline: Date,
        preferredDomain: String? = "youtube.com",
        preferredVideoID: String? = nil
    ) -> (window: AXUIElement, area: AXUIElement)? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, perElementTimeoutSeconds)
        let trimmedDomain = preferredDomain?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let trimmedVideoID = preferredVideoID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let frontWindow = element(application, kAXFocusedWindowAttribute) ?? element(application, kAXMainWindowAttribute)
        let front = frontWindow.flatMap { window in
            webArea(in: window, deadline: deadline).map { (window: window, found: $0) }
        }
        if !trimmedVideoID.isEmpty {
            if let front, matchesPreferredVideoID(front.found.url, videoID: trimmedVideoID) {
                return (front.window, front.found.area)
            }
        } else if trimmedDomain.isEmpty {
            if let front, WebPageReading.isWebURL(front.found.url) { return (front.window, front.found.area) }
        } else {
            if let front, matchesPreferredDomain(front.found.url, domain: trimmedDomain) {
                return (front.window, front.found.area)
            }
        }

        var candidates: [(window: AXUIElement, found: (area: AXUIElement, url: String?))] = []
        for window in elements(application, kAXWindowsAttribute).prefix(windowFallbackMaxWindows) {
            if let frontWindow, CFEqual(frontWindow, window) { continue }
            if Date() >= deadline { break }
            if let found = webArea(in: window, deadline: deadline) {
                if !trimmedVideoID.isEmpty, matchesPreferredVideoID(found.url, videoID: trimmedVideoID) {
                    return (window, found.area)
                }
                candidates.append((window, found))
            }
        }
        if !trimmedDomain.isEmpty {
            if let front, matchesPreferredDomain(front.found.url, domain: trimmedDomain) {
                return (front.window, front.found.area)
            }
            if let matched = candidates.first(where: { matchesPreferredDomain($0.found.url, domain: trimmedDomain) }) {
                return (matched.window, matched.found.area)
            }
        }
        if let front, WebPageReading.isWebURL(front.found.url) {
            return (front.window, front.found.area)
        }
        if let index = WebPageReading.preferredWindowIndex(candidates.enumerated().map { ($0.offset, $0.element.found.url) },
                                                           preferredDomain: trimmedDomain.isEmpty ? "youtube.com" : trimmedDomain) {
            return (candidates[index].window, candidates[index].found.area)
        }
        return front.map { ($0.window, $0.found.area) }
    }

    /// Shallow BFS on a browser window's non-web chrome (skipping `AXWebArea` interiors completely)
    /// to collect tab-strip audio indicator labels such as "Mute tab" or "Audio playing".
    private static func collectTabAudioLabels(
        in window: AXUIElement,
        deadline: Date,
        into collected: LockedList<String>
    ) {
        var queue: [(node: AXUIElement, depth: Int)] = [(window, 0)]
        var head = 0
        var visitedKeys: Set<AXElementKey> = [AXElementKey(element: window)]
        var visited = 0

        while head < queue.count, visited < tabAudioWalkMaxNodes, Date() < deadline {
            let (node, depth) = queue[head]
            head += 1
            visited += 1

            AXUIElementSetMessagingTimeout(node, perElementTimeoutSeconds)
            guard let role = string(node, kAXRoleAttribute), !role.isEmpty else { continue }
            if role == "AXWebArea" || isSecure(node, role: role) { continue }

            if tabAudioRoles.contains(role) {
                var seenForNode: Set<String> = []
                for attr in [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute] {
                    if let label = nonEmptyTrimmed(string(node, attr)), seenForNode.insert(label).inserted {
                        collected.append(label)
                    }
                }
            }

            guard depth < tabAudioWalkMaxDepth else { continue }
            let room = tabAudioWalkMaxNodes - visited - (queue.count - head)
            guard room > 0 else { continue }
            var added = 0
            for child in elements(node, kAXChildrenAttribute) {
                if added >= room { break }
                let key = AXElementKey(element: child)
                guard visitedKeys.insert(key).inserted else { continue }
                queue.append((child, depth + 1))
                added += 1
            }
        }
    }

    /// The first web area with an http(s) address in `window`, else the first one found.
    private static func webArea(in window: AXUIElement, deadline: Date) -> (area: AXUIElement, url: String?)? {
        AXUIElementSetMessagingTimeout(window, perElementTimeoutSeconds)
        var firstArea: AXUIElement?
        var webAddressedArea: AXUIElement?
        _ = AccessibilityTreeWalk.breadthFirst(
            roots: [window],
            maxNodes: windowSearchMaxNodes,
            maxDepth: windowSearchMaxDepth,
            children: { elements($0, kAXChildrenAttribute) },
            shouldStop: { Date() >= deadline },
            visit: { node, _ in
                AXUIElementSetMessagingTimeout(node, perElementTimeoutSeconds)
                guard string(node, kAXRoleAttribute) == "AXWebArea" else { return false }
                if firstArea == nil { firstArea = node }
                if WebPageReading.isWebURL(string(node, kAXURLAttribute)) { webAddressedArea = node }
                return webAddressedArea != nil
            })
        guard let area = webAddressedArea ?? firstArea else { return nil }
        return (area, string(area, kAXURLAttribute))
    }

    // MARK: - Full web page reading

    private enum WebPageWalkStep {
        case visit(AXUIElement, depth: Int)
        case closeBlock(startLength: Int)
    }

    private static func collectWebPage(pid: pid_t,
                                       deadline: Date,
                                       retryAreaOnce: Bool,
                                       collector: WebPageCollector) -> WebPageDocument? {
        let application = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(application, perElementTimeoutSeconds)
        var match = findWebAreaAcrossWindows(in: application, deadline: deadline)
        if match == nil, retryAreaOnce, Date().addingTimeInterval(0.08) < deadline {
            Thread.sleep(forTimeInterval: 0.06)
            match = findWebAreaAcrossWindows(in: application, deadline: deadline)
        }
        guard let (window, area) = match else { return nil }
        AXUIElementSetMessagingTimeout(area, perElementTimeoutSeconds)
        if retryAreaOnce, elements(area, kAXChildrenAttribute).isEmpty, Date().addingTimeInterval(0.08) < deadline {
            Thread.sleep(forTimeInterval: 0.06)
        }

        let rawURL = nonEmptyTrimmed(string(area, kAXURLAttribute))
        let url = rawURL.flatMap { WebPageReading.isWebURL($0) ? $0 : nil }
        let title = nonEmptyTrimmed(string(area, kAXTitleAttribute))
            ?? nonEmptyTrimmed(string(area, kAXDescriptionAttribute))
            ?? nonEmptyTrimmed(string(window, kAXTitleAttribute))
        collector.setMetadata(title: title, url: url)

        var stack: [WebPageWalkStep] = [.visit(area, depth: 0)]
        var visited = 0

        while let step = stack.popLast() {
            switch step {
            case .closeBlock(let startLength):
                collector.appendBlockBreak(ifGrewFrom: startLength)

            case .visit(let node, let depth):
                if visited >= webPageWalkMaxNodes || Date() >= deadline || collector.isFull {
                    collector.markTruncated()
                    stack.removeAll()
                    break
                }
                visited += 1
                AXUIElementSetMessagingTimeout(node, perElementTimeoutSeconds)
                let role = string(node, kAXRoleAttribute) ?? ""
                // Never inspect or descend into secure fields.
                if isSecure(node, role: role) { continue }
                if webPageSkippedRoles.contains(role) { continue }

                switch role {
                case "AXHeading":
                    if let heading = headingText(of: node, deadline: deadline) {
                        _ = collector.appendFragment(heading, isHeading: true)
                    }

                case "AXStaticText":
                    if let text = nonEmptyTrimmed(string(node, kAXValueAttribute))
                        ?? nonEmptyTrimmed(string(node, kAXTitleAttribute)) {
                        _ = collector.appendFragment(text)
                    }

                case "AXTextArea", "AXTextField":
                    if let raw = rawText(node, kAXValueAttribute),
                       let trimmed = nonEmptyTrimmed(raw) {
                        let clipped = String(trimmed.prefix(webPageTextFieldMaxCharacters))
                        _ = collector.appendFragment(clipped)
                    }

                case "AXLink", "AXButton":
                    let children = depth < webPageWalkMaxDepth ? elements(node, kAXChildrenAttribute) : []
                    if children.isEmpty {
                        if let label = nonEmptyTrimmed(string(node, kAXTitleAttribute))
                            ?? nonEmptyTrimmed(string(node, kAXDescriptionAttribute)) {
                            _ = collector.appendFragment(label)
                        }
                    } else {
                        for child in children.reversed() {
                            stack.append(.visit(child, depth: depth + 1))
                        }
                    }

                default:
                    guard depth < webPageWalkMaxDepth else { continue }
                    let children = elements(node, kAXChildrenAttribute)
                    guard !children.isEmpty else { continue }
                    if webPageBlockRoles.contains(role) {
                        stack.append(.closeBlock(startLength: collector.characterCount))
                    }
                    for child in children.reversed() {
                        stack.append(.visit(child, depth: depth + 1))
                    }
                }
            }
        }

        return collector.snapshot(timedOut: false)
    }

    private static func findWebAreaAcrossWindows(
        in application: AXUIElement,
        deadline: Date
    ) -> (window: AXUIElement, area: AXUIElement)? {
        let frontWindow = element(application, kAXFocusedWindowAttribute)
            ?? element(application, kAXMainWindowAttribute)
        if let frontWindow {
            AXUIElementSetMessagingTimeout(frontWindow, perElementTimeoutSeconds)
            if let area = findWebArea(
                in: frontWindow,
                maxNodes: webPageAreaSearchMaxNodes,
                maxDepth: webPageAreaSearchMaxDepth,
                deadline: deadline
            ) {
                return (frontWindow, area)
            }
        }

        var checkedOther = 0
        for window in elements(application, kAXWindowsAttribute) {
            if let frontWindow, CFEqual(frontWindow, window) { continue }
            if checkedOther >= windowFallbackMaxWindows || Date() >= deadline { break }
            checkedOther += 1
            AXUIElementSetMessagingTimeout(window, perElementTimeoutSeconds)
            if let area = findWebArea(
                in: window,
                maxNodes: webPageAreaSearchMaxNodes,
                maxDepth: webPageAreaSearchMaxDepth,
                deadline: deadline
            ) {
                return (window, area)
            }
        }
        return nil
    }

    private static func findWebArea(in window: AXUIElement,
                                    maxNodes: Int,
                                    maxDepth: Int,
                                    deadline: Date) -> AXUIElement? {
        var firstArea: AXUIElement?
        var webAddressedArea: AXUIElement?
        var skipChildrenNode: AXUIElement?
        _ = AccessibilityTreeWalk.breadthFirst(
            roots: [window],
            maxNodes: maxNodes,
            maxDepth: maxDepth,
            children: { node in
                if let skipChildrenNode, CFEqual(skipChildrenNode, node) { return [] }
                return elements(node, kAXChildrenAttribute)
            },
            shouldStop: { Date() >= deadline },
            visit: { node, _ in
                skipChildrenNode = nil
                AXUIElementSetMessagingTimeout(node, perElementTimeoutSeconds)
                let role = string(node, kAXRoleAttribute) ?? ""
                if isSecure(node, role: role) || webPageAreaSkippedRoles.contains(role) {
                    skipChildrenNode = node
                    return false
                }
                guard role == "AXWebArea" else { return false }
                if firstArea == nil { firstArea = node }
                if WebPageReading.isWebURL(string(node, kAXURLAttribute)) {
                    webAddressedArea = node
                    return true
                }
                return false
            }
        )
        return webAddressedArea ?? firstArea
    }

    /// Extracts heading text from `AXTitle`, string `AXValue` (ignoring numeric heading levels),
    /// or child `AXStaticText`s in document order, strictly skipping secure fields.
    private static func headingText(of heading: AXUIElement, deadline: Date) -> String? {
        if let title = nonEmptyTrimmed(rawText(heading, kAXTitleAttribute)) {
            return title
        }
        if let value = nonEmptyTrimmed(rawText(heading, kAXValueAttribute)) {
            return value
        }
        var parts: [String] = []
        var stack: [(node: AXUIElement, depth: Int)] = elements(heading, kAXChildrenAttribute)
            .reversed()
            .map { ($0, 1) }
        var visited = 0
        while let (node, depth) = stack.popLast(), visited < 32, Date() < deadline {
            visited += 1
            AXUIElementSetMessagingTimeout(node, perElementTimeoutSeconds)
            let role = string(node, kAXRoleAttribute) ?? ""
            if isSecure(node, role: role) || webPageSkippedRoles.contains(role) { continue }
            if role == "AXStaticText" {
                if let text = nonEmptyTrimmed(string(node, kAXValueAttribute))
                    ?? nonEmptyTrimmed(string(node, kAXTitleAttribute)),
                   parts.last != text {
                    parts.append(text)
                }
                continue
            }
            if role == "AXLink" || role == "AXButton" {
                let children = depth < 4 ? elements(node, kAXChildrenAttribute) : []
                if children.isEmpty {
                    if let label = nonEmptyTrimmed(string(node, kAXTitleAttribute))
                        ?? nonEmptyTrimmed(string(node, kAXDescriptionAttribute)),
                       parts.last != label {
                        parts.append(label)
                    }
                } else {
                    for child in children.reversed() {
                        stack.append((child, depth + 1))
                    }
                }
                continue
            }
            guard depth < 4 else { continue }
            for child in elements(node, kAXChildrenAttribute).reversed() {
                stack.append((child, depth + 1))
            }
        }
        return nonEmptyTrimmed(parts.joined(separator: " "))
    }

    private static func nonEmptyTrimmed(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func collapseInlineSpaces(_ text: String, allowNewlines: Bool) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        var pendingSpace = false
        var consecutiveNewlines = 2
        for ch in text {
            if ch.isNewline {
                if allowNewlines {
                    if consecutiveNewlines < 2 {
                        out.append("\n")
                        consecutiveNewlines += 1
                    }
                    pendingSpace = false
                } else if !out.isEmpty {
                    pendingSpace = true
                }
            } else if ch.isWhitespace {
                if !out.isEmpty && consecutiveNewlines == 0 {
                    pendingSpace = true
                }
            } else {
                if pendingSpace {
                    out.append(" ")
                    pendingSpace = false
                }
                out.append(ch)
                consecutiveNewlines = 0
            }
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func needsLeadingSpace(before fragment: String) -> Bool {
        guard let first = fragment.first else { return false }
        if first == "," || first == ";" || first == ":" || first == "!" || first == "?" || first == ")" || first == "]" {
            return false
        }
        if fragment == "." { return false }
        return true
    }

    private final class WebPageCollector: @unchecked Sendable {
        private let lock = NSLock()
        private let maxCharacters: Int
        private var title: String?
        private var url: String?
        private var buffer = ""
        private var characterCountValue = 0
        private var lastFragmentNormalized: String?
        private var truncated = false

        init(maxCharacters: Int) {
            self.maxCharacters = maxCharacters
        }

        var characterCount: Int {
            lock.lock(); defer { lock.unlock() }
            return characterCountValue
        }

        var isFull: Bool {
            lock.lock(); defer { lock.unlock() }
            return characterCountValue >= maxCharacters
        }

        func setMetadata(title: String?, url: String?) {
            lock.lock(); defer { lock.unlock() }
            self.title = title
            self.url = url
        }

        func markTruncated() {
            lock.lock(); defer { lock.unlock() }
            truncated = true
        }

        @discardableResult
        func appendFragment(_ text: String, isHeading: Bool = false) -> Bool {
            let cleaned = AXBackend.collapseInlineSpaces(text, allowNewlines: !isHeading)
            guard !cleaned.isEmpty else { return isFull }

            lock.lock(); defer { lock.unlock() }
            if characterCountValue >= maxCharacters {
                truncated = true
                return true
            }
            if lastFragmentNormalized == cleaned {
                return false
            }
            lastFragmentNormalized = cleaned

            let piece: String
            if isHeading {
                piece = "\n## \(cleaned)\n"
            } else if buffer.isEmpty
                || buffer.hasSuffix("\n")
                || buffer.hasSuffix(" ")
                || buffer.hasSuffix("(")
                || buffer.hasSuffix("[")
                || !AXBackend.needsLeadingSpace(before: cleaned) {
                piece = cleaned
            } else {
                piece = " " + cleaned
            }

            let pieceCount = piece.count
            let remaining = maxCharacters - characterCountValue
            if pieceCount <= remaining {
                buffer.append(piece)
                characterCountValue += pieceCount
                return characterCountValue >= maxCharacters
            } else {
                let clipped = String(piece.prefix(remaining))
                buffer.append(clipped)
                characterCountValue += clipped.count
                truncated = true
                return true
            }
        }

        func appendBlockBreak(ifGrewFrom previousLength: Int) {
            lock.lock(); defer { lock.unlock() }
            guard characterCountValue > previousLength,
                  characterCountValue < maxCharacters,
                  !buffer.hasSuffix("\n") else { return }
            buffer.append("\n")
            characterCountValue += 1
        }

        func snapshot(timedOut: Bool) -> WebPageDocument? {
            lock.lock()
            let currentTitle = title
            let currentURL = url
            let rawText = buffer
            let wasTruncated = truncated || timedOut
            lock.unlock()

            let normalized = AXBackend.collapseInlineSpaces(rawText, allowNewlines: true)
            if normalized.isEmpty, currentTitle == nil, currentURL == nil {
                return nil
            }
            return WebPageDocument(
                title: currentTitle,
                url: currentURL,
                text: normalized,
                wasTruncated: wasTruncated
            )
        }
    }

    // MARK: - Reading one element

    private static func webElement(
        _ node: AXUIElement,
        role: String,
        attributes: AXNodeAttributes? = nil,
        cache: AXSnapshotReadCache? = nil
    ) -> WebElement {
        let resolvedCache = cache ?? AXSnapshotReadCache(perElementTimeoutSeconds: perElementTimeoutSeconds)
        let attrs = attributes ?? resolvedCache.attributes(for: node)
        let label = AXLabelSynthesizer.resolveInteractiveLabel(
            for: node,
            attributes: attrs,
            cache: resolvedCache,
            canPress: role == "AXLink" || role == "AXButton"
        )
        var url = attrs.url
        if role == "AXLink", url == nil {
            url = AccessibilityLinkResolver.resolve(
                from: node,
                parent: { current in
                    AXUIElementSetMessagingTimeout(current, perElementTimeoutSeconds)
                    return element(current, kAXParentAttribute)
                },
                url: { string($0, kAXURLAttribute) },
                label: { _ in nil }).url
        }
        return WebElement(role: role, label: label, url: url, frame: attrs.frame, handle: node)
    }

    private static func isSecure(_ node: AXUIElement, role: String) -> Bool {
        if role == secureRole { return true }
        guard potentiallySecureRoles.contains(role) else { return false }
        return string(node, kAXSubroleAttribute) == secureRole
    }

    /// Evaluates `SendGuard.mayPress` against the cached label as well as the 1-IPC live
    /// `AXTitle`, `AXDescription`, `AXHelp`, and nested descendant texts so hidden or nested
    /// send/delete labels cannot slip past.
    private static func mayPressLive(
        _ handle: AXUIElement,
        cachedLabel: String,
        liveSnapshot: AXStaleLabelGuard.LiveSnapshot
    ) -> Bool {
        guard SendGuard.mayPress(label: cachedLabel) else { return false }
        if let title = liveSnapshot.title, !SendGuard.mayPress(label: title) {
            return false
        }
        if let description = liveSnapshot.description, !SendGuard.mayPress(label: description) {
            return false
        }
        if let help = liveSnapshot.help, !SendGuard.mayPress(label: help) {
            return false
        }
        let childTexts: [String]
        if !liveSnapshot.synthesizedFragments.isEmpty {
            childTexts = liveSnapshot.synthesizedFragments
        } else {
            childTexts = nestedTexts(of: handle, maxDepth: 3)
        }
        for text in childTexts where !SendGuard.mayPress(label: text) {
            return false
        }
        if !childTexts.isEmpty, !SendGuard.mayPress(label: childTexts.joined(separator: " ")) {
            return false
        }
        return true
    }

    // MARK: - Plumbing

    /// Runs `work` off the main thread and returns its result, or `onTimeout`'s
    /// when `budget` seconds pass first, whichever comes first. `work` keeps
    /// running after a timeout but its result is dropped.
    static func withinBudget<Value: Sendable>(_ budget: TimeInterval,
                                                      onTimeout: @escaping @Sendable () -> Value,
                                                      _ work: @escaping @Sendable () -> Value) async -> Value {
        await withCheckedContinuation { continuation in
            let gate = ResumeOnce(continuation: continuation)
            DispatchQueue.global(qos: .userInitiated).async { gate.finish(work()) }
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + budget) { gate.finish(onTimeout()) }
        }
    }

    private final class ResumeOnce<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Value, Never>?
        init(continuation: CheckedContinuation<Value, Never>) { self.continuation = continuation }
        func finish(_ value: Value) {
            lock.lock()
            let pending = continuation
            continuation = nil
            lock.unlock()
            pending?.resume(returning: value)
        }
    }

    /// Elements gathered so far, readable from the waiting side at any moment.
    final class LockedList<Item: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [Item] = []
        func append(_ item: Item) { lock.lock(); defer { lock.unlock() }; items.append(item) }
        func snapshot() -> [Item] { lock.lock(); defer { lock.unlock() }; return items }
    }

    private final class LockedBox<Value: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Value
        init(_ initial: Value) { self.value = initial }
        func set(_ newValue: Value) { lock.lock(); defer { lock.unlock() }; value = newValue }
        func get() -> Value { lock.lock(); defer { lock.unlock() }; return value }
    }

    /// Thread-safe one-shot flag used for cancellation and pre-action timeout checks.
    private final class AtomicFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var flagged = false

        var isSet: Bool {
            lock.lock(); defer { lock.unlock() }
            return flagged
        }

        func set() {
            lock.lock(); defer { lock.unlock() }
            flagged = true
        }
    }

    /// The access decisions (WebContentAccess), per-process reference counts, active cancellation
    /// flags, and the last AXManualAccessibility error per `(pid, startSec, startUsec)` identity,
    /// behind one lock so PID reuse never skips enablement.
    private final class WebContentState: @unchecked Sendable {
        typealias Key = AXElectronEnabler.ProcessIdentity

        private let lock = NSLock()
        private var access = WebContentAccess<Key>()
        private var activeIdentityByPid: [pid_t: Key] = [:]
        private var lastManualResults: [Key: Int32] = [:]
        private var activeCounts: [Key: Int] = [:]
        private var cancellationFlags: [Key: [AtomicFlag]] = [:]

        private func currentKey(for pid: pid_t) -> Key {
            if let live = AXElectronEnabler.processIdentity(for: pid) {
                return live
            }
            if let existing = activeIdentityByPid[pid] {
                return existing
            }
            return Key(pid: pid, startSec: 0, startUsec: 0)
        }

        func acquire(pid: pid_t) -> AtomicFlag {
            lock.lock(); defer { lock.unlock() }
            let key = currentKey(for: pid)
            activeIdentityByPid[pid] = key
            activeCounts[key, default: 0] += 1
            let flag = AtomicFlag()
            cancellationFlags[key, default: []].append(flag)
            return flag
        }

        func releaseFlag(_ flag: AtomicFlag, for pid: pid_t) {
            lock.lock(); defer { lock.unlock() }
            let key = activeIdentityByPid[pid] ?? currentKey(for: pid)
            guard var list = cancellationFlags[key] else { return }
            list.removeAll { $0 === flag }
            cancellationFlags[key] = list.isEmpty ? nil : list
        }

        func nextAction(for pid: pid_t, now: Double) -> WebContentAccess<Key>.Action? {
            lock.lock(); defer { lock.unlock() }
            let key = currentKey(for: pid)
            activeIdentityByPid[pid] = key
            return access.nextAction(for: key, now: now)
        }

        func recordManual(code: Int32, for pid: pid_t) {
            lock.lock(); defer { lock.unlock() }
            let key = currentKey(for: pid)
            activeIdentityByPid[pid] = key
            lastManualResults[key] = code
            access.recordManual(code: code, for: key)
        }

        func recordPrevious(_ value: Bool?, voiceOverOn: Bool, for pid: pid_t) {
            lock.lock(); defer { lock.unlock() }
            let key = currentKey(for: pid)
            activeIdentityByPid[pid] = key
            access.recordPrevious(value, voiceOverOn: voiceOverOn, for: key)
        }

        func recordEnhanced(code: Int32, for pid: pid_t) {
            lock.lock(); defer { lock.unlock() }
            let key = currentKey(for: pid)
            activeIdentityByPid[pid] = key
            access.recordEnhanced(code: code, for: key)
        }

        func mode(for pid: pid_t) -> WebContentAccessMode {
            lock.lock(); defer { lock.unlock() }
            let key = activeIdentityByPid[pid] ?? currentKey(for: pid)
            return access.mode(for: key)
        }

        func isSettled(for pid: pid_t) -> Bool {
            lock.lock(); defer { lock.unlock() }
            let key = currentKey(for: pid)
            return access.isSettled(for: key)
        }

        func finish(_ pid: pid_t, voiceOverOn: Bool) -> Bool? {
            lock.lock(); defer { lock.unlock() }
            let key = activeIdentityByPid[pid] ?? currentKey(for: pid)
            if let count = activeCounts[key], count > 1 {
                activeCounts[key] = count - 1
                return nil
            }
            activeCounts[key] = nil
            cancellationFlags[key]?.forEach { $0.set() }
            cancellationFlags[key] = nil
            lastManualResults[key] = nil
            if activeIdentityByPid[pid] == key {
                activeIdentityByPid[pid] = nil
            }
            return access.finish(key, voiceOverOn: voiceOverOn)
        }

        func lastManualResult(for pid: pid_t) -> Int32? {
            lock.lock(); defer { lock.unlock() }
            let key = activeIdentityByPid[pid] ?? currentKey(for: pid)
            return lastManualResults[key]
        }
    }

    // These four read helpers are copied from AccessibilityHarvester on purpose:
    // moving the harvester here would be churn with no behaviour change.

    static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let list = raw as? [AXUIElement] else { return [] }
        return list
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success, let raw else { return nil }
        if let text = raw as? String { return text }
        if CFGetTypeID(raw) == CFURLGetTypeID() { return (raw as! URL).absoluteString }
        if let number = raw as? NSNumber { return number.stringValue }
        return nil
    }

    /// AXPosition and AXSize are already in Core Graphics top-left coordinates.
    static func frame(of element: AXUIElement) -> CGRect {
        var positionRaw: CFTypeRef?
        var sizeRaw: CFTypeRef?
        var position = CGPoint.zero
        var size = CGSize.zero
        guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &positionRaw) == .success,
              AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &sizeRaw) == .success,
              let positionRaw, let sizeRaw,
              CFGetTypeID(positionRaw) == AXValueGetTypeID(), CFGetTypeID(sizeRaw) == AXValueGetTypeID(),
              AXValueGetValue(positionRaw as! AXValue, .cgPoint, &position),
              AXValueGetValue(sizeRaw as! AXValue, .cgSize, &size) else { return .zero }
        return CGRect(origin: position, size: size)
    }
}
