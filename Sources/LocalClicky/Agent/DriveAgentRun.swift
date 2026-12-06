//
//  DriveAgentRun.swift
//  LocalClicky
//
//  One model-driven "drive the mac" run in the app: the AgentWorld that AgentLoop drives.
//  Per step it captures the display holding the front app's window, harvests a bounded
//  Accessibility summary, calls the local drive: model via OllamaClient, resolves the target
//  element, runs background AX actions or (after consent / explicit foreground request)
//  foreground CGEvent input tagged with InputInterlock.agentEventTag, updates DriveRunPanel,
//  and announces steps according to DriveNarration.
//

import AppKit
import ApplicationServices
import Combine
import LocalBrainKit
import LocalClickyActions

@MainActor
final class DriveAgentRun: AgentWorld {
    private static let mousePollSeconds = 0.05
    private static let appLaunchSettleSeconds = 0.4
    private static let urlOpenSettleSeconds = 0.5
    private static let browserBundlePrefixes = [
        "com.google.Chrome",
        "org.chromium.Chromium",
        "com.brave.Browser",
        "com.microsoft.edgemac",
        "company.thebrowser.Browser",
        "com.apple.Safari",
        "org.mozilla.firefox",
    ]

    private let client: OllamaClient
    private let model: String
    private let keepAlive: String
    private let contextWindow: Int
    private let caps: AgentCaps
    private let keyDowns: AnyPublisher<(userData: Int64, flags: UInt64), Never>
    private let speak: (String) async -> Void

    private let backend: ActionBackend = ActionBackends.current()
    private let ghost = GhostPointerWindow()
    private lazy var panel = DriveRunPanel(
        onAnswer: { [weak self] in self?.resolveConsent($0) },
        onStop: { [weak self] in self?.stopPressed() },
        onClose: { [weak self] in self?.dismiss() }
    )

    private var taskText = ""
    private var steps = DriveStepList(total: AgentCaps.drive.maxSteps)
    private var runTask: Task<Void, Never>?
    private var stopFlag = false
    private var interruptedByTalkPress = false
    private var foregroundInterlocksActive = false
    private var isExecutingForegroundMouseAction = false

    private var mouseTimer: Timer?
    private var mouseBaseline: CGPoint?
    private var keyDownCancellable: AnyCancellable?

    private var consentContinuation: CheckedContinuation<ConsentAnswer?, Never>?
    private var earlyConsent: ConsentAnswer?
    private var consentPreviousApp: NSRunningApplication?

    /// State remembered from the latest `observe()` / `target(for:)` for `readBack` and `execute`.
    private var lastMapping: ScreenMapping?
    private var lastCaptureScreen: NSScreen?
    private var lastFrontPid: pid_t = 0
    private var lastWindowFrame: CGRect?
    private var lastClickCGPoint: CGPoint?
    private var cachedElement: (originalTarget: AgentTarget, element: ScreenElement)?
    private var accessBegunPids: Set<pid_t> = []

    private(set) var isActive = false
    private(set) var isAsking = false

    var isAwaitingConsent: Bool { isAsking }

    init(
        client: OllamaClient,
        model: String,
        keepAlive: String,
        contextWindow: Int,
        timeoutChoice: Int,
        keyDowns: AnyPublisher<(userData: Int64, flags: UInt64), Never>,
        speak: @escaping (String) async -> Void
    ) {
        self.client = client
        self.model = model
        self.keepAlive = keepAlive
        self.contextWindow = contextWindow
        self.caps = DriveSettings.caps(timeoutChoice: timeoutChoice)
        self.keyDowns = keyDowns
        self.speak = speak
    }

    // MARK: - Lifecycle

    func start(
        task: String,
        foreground: Bool,
        taskHost: String?,
        onEnd: @escaping @MainActor (AgentRunEnd) -> Void
    ) {
        taskText = task
        steps = DriveStepList(total: caps.maxSteps)
        stopFlag = false
        interruptedByTalkPress = false
        isActive = true

        if foreground { startForegroundInterlocks() }

        let talkKey = BuddyPushToTalkShortcut.currentShortcutOption.displayText
        let driveKey = ModelPreferences.driveShortcut.displayText
        panel.showProgress(
            task: task,
            steps: steps,
            stopNote: DriveNarration.stopNote(foreground: foreground, talkKey: talkKey, driveKey: driveKey),
            targetCGFrame: nil,
            screen: NSScreen.main ?? NSScreen.screens.first
        )

        runTask = Task { [weak self] in
            guard let self else { return }
            let end = await AgentLoop(world: self, caps: caps, model: model).run(
                task: task,
                foreground: foreground,
                taskHost: taskHost
            )
            self.finishRunCleanup()
            onEnd(end)
        }
    }

    /// Stops the active run. While a consent card is up, resolves it so the loop exits cleanly.
    func stop(byTalkPress: Bool = false) {
        guard isActive else { return }
        if byTalkPress { interruptedByTalkPress = true }
        stopFlag = true
        if isAsking { resolveConsent(nil) }
    }

    /// Delivers a spoken yes/no answer while a consent card is waiting.
    func deliverSpokenConsent(_ answer: ConsentAnswer) {
        resolveConsent(answer)
    }

    /// Closes the card of a finished run immediately (or stops and closes an active one).
    func dismiss() {
        if isActive { stop() }
        runTask?.cancel()
        runTask = nil
        finishRunCleanup()
        panel.hide()
    }

    private func finishRunCleanup() {
        isActive = false
        isAsking = false
        stopForegroundInterlocks()
        ghost.hide()
        endAllWebContentAccess()
    }

    private func stopPressed() {
        if isAsking {
            resolveConsent(.no)
        } else {
            stop(byTalkPress: false)
        }
    }

    private func resolveConsent(_ answer: ConsentAnswer?) {
        guard isAsking else { return }
        isAsking = false
        mouseBaseline = nil
        panel.endAsking(restoring: consentPreviousApp)
        consentPreviousApp = nil
        if let continuation = consentContinuation {
            consentContinuation = nil
            continuation.resume(returning: answer)
        } else {
            earlyConsent = answer
        }
    }

    // MARK: - Foreground interlocks

    private func startForegroundInterlocks() {
        guard !foregroundInterlocksActive else { return }
        foregroundInterlocksActive = true
        mouseBaseline = nil
        let timer = Timer(timeInterval: Self.mousePollSeconds, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkMouse() }
        }
        RunLoop.main.add(timer, forMode: .common)
        mouseTimer = timer
        keyDownCancellable = keyDowns
            .receive(on: DispatchQueue.main)
            .sink { [weak self] event in
                guard let self, self.isActive, !self.isAsking else { return }
                if InputInterlock.shouldStop(
                    keyDownWithUserData: event.userData,
                    modifierFlagsRawValue: event.flags
                ) {
                    self.stopFlag = true
                }
            }
    }

    private func stopForegroundInterlocks() {
        foregroundInterlocksActive = false
        mouseTimer?.invalidate()
        mouseTimer = nil
        mouseBaseline = nil
        keyDownCancellable = nil
    }

    private func checkMouse() {
        guard isActive, !isAsking, !isExecutingForegroundMouseAction else { return }
        let location = NSEvent.mouseLocation
        guard let baseline = mouseBaseline else {
            mouseBaseline = location
            return
        }
        let travel = hypot(location.x - baseline.x, location.y - baseline.y)
        if InputInterlock.shouldStop(mouseTravel: travel) {
            stopFlag = true
        }
    }

    // MARK: - AgentWorld

    func observe() async -> Observation {
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let targetApp = resolveTargetApplication(ownPid: ownPid)
        let pid = targetApp?.processIdentifier ?? 0
        let frontAppName = targetApp?.localizedName ?? "Finder"
        let frontBundleID = targetApp?.bundleIdentifier ?? ""
        lastFrontPid = pid
        cachedElement = nil
        lastClickCGPoint = nil

        if pid != 0, WebPageReading.needsAssistiveClientNudge(bundleIdentifier: frontBundleID) {
            await ensureWebContentAccess(pid: pid)
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let windowFrame = pid != 0 ? await backend.focusedWindowFrame(pid: pid) : nil
        lastWindowFrame = windowFrame

        let capture: CompanionScreenCapture?
        if let windowFrame {
            let focusAppKitPoint = CGPoint(x: windowFrame.midX, y: primaryHeight - windowFrame.midY)
            capture = try? await CompanionScreenCaptureUtility.captureDisplayAsJPEG(containing: focusAppKitPoint)
        } else {
            capture = try? await CompanionScreenCaptureUtility.captureCursorScreenAsJPEG()
        }

        var pageHost: String?
        if pid != 0, Self.isBrowser(bundleIdentifier: frontBundleID) {
            if let pageURL = await backend.pageState(pid: pid)?.pageURL {
                pageHost = RiskGate.host(of: pageURL)
            }
        }

        guard let capture else {
            lastMapping = nil
            lastCaptureScreen = nil
            return Observation(
                jpeg: Data(),
                pixelWidth: 0,
                pixelHeight: 0,
                frontAppName: frontAppName,
                frontBundleID: frontBundleID,
                pageHost: pageHost,
                accessibilitySummary: ""
            )
        }

        let mapping = ScreenMapping(
            displayFrame: capture.displayFrame,
            displayWidthInPoints: capture.displayWidthInPoints,
            displayHeightInPoints: capture.displayHeightInPoints,
            screenshotWidthInPixels: capture.screenshotWidthInPixels,
            screenshotHeightInPixels: capture.screenshotHeightInPixels
        )
        lastMapping = mapping
        lastCaptureScreen = NSScreen.screens.first { $0.frame == capture.displayFrame }

        let probeRect = windowFrame ?? Self.cgRect(forAppKitRect: capture.displayFrame, primaryHeight: primaryHeight)
        let cgPoints = InkAccessibilityGrid.probePoints(in: probeRect, columns: 6, rows: 6)
        let records = await AccessibilityHarvester.harvest(atCGPoints: cgPoints, inkRect: probeRect)
        let rawSummary = AccessibilitySummary.summarize(
            records,
            heading: "Elements in the front window, in reading order:"
        )
        let clippedSummary = DriveSettings.clipped(summary: rawSummary)

        return Observation(
            jpeg: capture.imageData,
            pixelWidth: capture.screenshotWidthInPixels,
            pixelHeight: capture.screenshotHeightInPixels,
            frontAppName: frontAppName,
            frontBundleID: frontBundleID,
            pageHost: pageHost,
            accessibilitySummary: clippedSummary
        )
    }

    func askModel(system: String, history: [String], observation: Observation) async -> String {
        guard DriveModelGuard.allows(model) else { return "" }
        guard !interrupted() else { return "" }

        let userText = DriveModelInput.userText(history: history, observation: observation)
        let images = observation.jpeg.isEmpty ? [] : [observation.jpeg.base64EncodedString()]
        let messages: [OllamaChatMessage] = [
            .system(system),
            .user(userText, imagesBase64: images),
        ]

        do {
            let result = try await client.streamChat(
                model: model,
                messages: messages,
                temperature: 0.1,
                maxTokens: 256,
                keepAlive: keepAlive,
                contextWindow: contextWindow,
                turn: OllamaClient.driveTurn,
                onText: { _ in }
            )
            return result.text
        } catch is CancellationError {
            return ""
        } catch {
            print("⚠️ Drive model call error: \(error)")
            return ""
        }
    }

    func target(for action: AgentAction) async -> AgentTarget? {
        cachedElement = nil
        lastClickCGPoint = nil
        guard lastFrontPid != 0 else { return nil }

        switch action {
        case .click(let x, let y, _):
            guard let mapping = lastMapping else { return nil }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
            let cgPoint = mapping.cgGlobalPoint(
                forNormalizedPoint: CGPoint(x: x, y: y),
                primaryScreenHeight: primaryHeight
            )
            lastClickCGPoint = cgPoint
            guard let element = await backend.element(at: cgPoint, pid: lastFrontPid),
                  FrameGuard.contains(cgPoint, in: element.frame) else {
                return nil
            }
            let target = AgentTarget(
                role: element.role,
                label: element.label,
                frame: element.frame,
                isSecure: element.isSecure
            )
            cachedElement = (target, element)
            return target

        case .type:
            guard let element = await backend.focusedElement(pid: lastFrontPid) else { return nil }
            let target = AgentTarget(
                role: element.role,
                label: element.label,
                frame: element.frame,
                isSecure: element.isSecure
            )
            cachedElement = (target, element)
            return target

        default:
            return nil
        }
    }

    func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool {
        let canSetValue = target != nil
            && cachedElement?.originalTarget == target
            && cachedElement?.element.canSetValue == true
        return DriveForeground.needs(action, hasTarget: target != nil, canSetValue: canSetValue)
    }

    func readBack(_ target: AgentTarget) async -> AgentTarget? {
        guard let cached = cachedElement, cached.originalTarget == target else { return nil }
        guard let refreshed = await backend.readBack(cached.element) else { return nil }
        cachedElement = (target, refreshed)
        return AgentTarget(
            role: refreshed.role,
            label: refreshed.label,
            frame: refreshed.frame,
            isSecure: refreshed.isSecure
        )
    }

    func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
        switch action {
        case .click:
            let point = lastClickCGPoint ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            if let point {
                ghost.show(atCGGlobalPoint: point)
            }
            if !foreground, let element = cachedScreenElement(for: target) {
                return await backend.press(element)
            }
            guard let point else { return .noop }
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                mouseBaseline = nil
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                ClickActionExecutor.click(atCGGlobalPoint: point)
            }.value
            return .unverifiable

        case .type(let text, _):
            if !foreground, let element = cachedScreenElement(for: target), element.canSetValue {
                return await backend.type(text, into: element)
            }
            await activateTargetAppIfNeeded()
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.type(text)
            }.value
            return .unverifiable

        case .key(let combo):
            let keyCombo = KeyCombo(combo)
            await activateTargetAppIfNeeded()
            let pressed = await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.press(keyCombo)
            }.value
            return pressed ? .unverifiable : .noop

        case .scroll(let direction, let amount):
            await activateTargetAppIfNeeded()
            let scrollPoint = lastWindowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
            isExecutingForegroundMouseAction = true
            defer {
                mouseBaseline = nil
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.scroll(direction, amount: amount, atCGGlobalPoint: scrollPoint)
            }.value
            return .unverifiable

        case .openApp(let name):
            let launched = LocalAppLauncher.launchApp(named: name, activates: foreground)
            if launched != nil {
                await interruptibleSleep(seconds: Self.appLaunchSettleSeconds)
                return .unverifiable
            }
            return .noop

        case .openURL(let raw):
            guard let validURL = DriveTask.webAddress(raw) else { return .noop }
            let plan = BrowserPlan(actions: [BrowserAction(url: validURL, label: raw)], spokenSummary: "")
            let opened = BrowserActionExecutor.execute(plan, activates: foreground)
            if opened > 0 {
                await interruptibleSleep(seconds: Self.urlOpenSettleSeconds)
                return .unverifiable
            }
            return .noop

        case .wait(let seconds):
            await interruptibleSleep(seconds: max(0, min(seconds, 30)))
            return .confirmed

        case .askUser, .done:
            return .confirmed
        }
    }

    func consent(card: AgentCard) async -> ConsentAnswer? {
        guard !interrupted() else { return nil }
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        consentPreviousApp = (front?.processIdentifier != ownPid) ? front : nil

        isAsking = true
        earlyConsent = nil
        panel.beginAsking(card)

        let keyboardAnswers = await panel.confirmKeyboardAnswers()
        let spoken = DriveNarration.spokenQuestion(card, keyboardAnswers: keyboardAnswers)
        if NSWorkspace.shared.isVoiceOverEnabled {
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: DriveNarration.voiceOverLabel(card),
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ]
            )
        } else {
            await speak(spoken)
        }

        let answer: ConsentAnswer?
        if let early = earlyConsent {
            earlyConsent = nil
            answer = early
        } else if !isAsking {
            answer = nil
        } else {
            var timeoutTask: Task<Void, Never>?
            if card.timeoutSeconds.isFinite {
                let nanos = UInt64(max(0, card.timeoutSeconds) * 1_000_000_000)
                timeoutTask = Task { [weak self] in
                    try? await Task.sleep(nanoseconds: nanos)
                    if !Task.isCancelled { self?.resolveConsent(nil) }
                }
            }
            answer = await withCheckedContinuation { consentContinuation = $0 }
            timeoutTask?.cancel()
        }

        if card.kind == .foreground && answer == .yes {
            startForegroundInterlocks()
        }
        return answer
    }

    func announce(_ line: String, kind: AnnouncementKind) async {
        switch kind {
        case .step(let action):
            steps.begin(DriveNarration.stepText(action))
        case .refusal:
            steps.refuse(reason: DriveNarration.refusalReason(fromLine: line))
        case .notice:
            steps.skipCurrent()
        case .end(let end):
            switch end {
            case .done, .askedUser:
                steps.finish(completed: true)
            default:
                steps.finish(completed: false)
            }
        }

        let talkKey = BuddyPushToTalkShortcut.currentShortcutOption.displayText
        let driveKey = ModelPreferences.driveShortcut.displayText

        if case .end(let end) = kind {
            let endCard = DriveNarration.endCard(end, driveKey: driveKey)
            panel.showEnd(title: endCard.title, body: endCard.body, steps: steps)
            ghost.hide()
        } else {
            let targetCGFrame: CGRect? = {
                if case .step = kind { return cachedElement?.element.frame }
                return nil
            }()
            panel.showProgress(
                task: taskText,
                steps: steps,
                stopNote: DriveNarration.stopNote(
                    foreground: foregroundInterlocksActive,
                    talkKey: talkKey,
                    driveKey: driveKey
                ),
                targetCGFrame: targetCGFrame,
                screen: lastCaptureScreen
            )
        }

        guard DriveNarration.delivers(kind, speakEachStep: ModelPreferences.driveSpeakEachStep) else { return }

        if NSWorkspace.shared.isVoiceOverEnabled {
            let voLine = DriveNarration.voiceOverLine(line, kind: kind)
            let priority: NSAccessibilityPriorityLevel = DriveNarration.priority(of: kind) == .high ? .high : .medium
            NSAccessibility.post(
                element: NSApp as Any,
                notification: .announcementRequested,
                userInfo: [
                    .announcement: voLine,
                    .priority: priority.rawValue,
                ]
            )
        } else {
            if case .end(.interrupted) = kind, interruptedByTalkPress { return }
            let spoken = DriveNarration.spoken(line, kind: kind)
            if !spoken.isEmpty {
                await speak(spoken)
            }
        }
    }

    func interrupted() -> Bool {
        stopFlag || Task.isCancelled
    }

    func now() -> Double {
        ProcessInfo.processInfo.systemUptime
    }

    func record(_ record: StepRecord) {
        guard let data = try? JSONEncoder().encode(record),
              let fields = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        // TEMP debug logger (remove at project end)
        TempAppDebugLog.append("agent", fields)
    }

    // MARK: - Helpers

    private func cachedScreenElement(for target: AgentTarget?) -> ScreenElement? {
        guard let target, let cached = cachedElement, cached.originalTarget == target else { return nil }
        return cached.element
    }

    private func activateTargetAppIfNeeded() async {
        guard lastFrontPid != 0,
              let app = NSRunningApplication(processIdentifier: lastFrontPid),
              !app.isTerminated else { return }
        if !app.isActive {
            app.activate(options: [])
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
    }

    private func interruptibleSleep(seconds: Double) async {
        let deadline = now() + seconds
        while now() < deadline, !interrupted() {
            let chunk = min(0.1, max(0, deadline - now()))
            try? await Task.sleep(nanoseconds: UInt64(chunk * 1_000_000_000))
        }
    }

    private func resolveTargetApplication(ownPid: pid_t) -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != ownPid {
            return front
        }
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for entry in list {
            guard let pid = entry[kCGWindowOwnerPID as String] as? Int32, pid != ownPid,
                  (entry[kCGWindowLayer as String] as? Int ?? 0) == 0,
                  (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.01 else { continue }
            if let app = NSRunningApplication(processIdentifier: pid) { return app }
        }
        return nil
    }

    private func ensureWebContentAccess(pid: pid_t) async {
        guard !accessBegunPids.contains(pid) else { return }
        accessBegunPids.insert(pid)
        for attempt in await backend.beginWebContentAccess(pid: pid) {
            // TEMP debug logger (remove at project end)
            TempAppDebugLog.append("agent-ax", attempt.logFields)
        }
    }

    private func endAllWebContentAccess() {
        for pid in accessBegunPids {
            let mode = backend.webContentMode(pid: pid)
            let restore = backend.endWebContentAccess(pid: pid)
            // TEMP debug logger (remove at project end)
            TempAppDebugLog.append("drive-end", [
                "axMode": mode.rawValue,
                "restored": restore.restored,
                "restoreAXError": restore.axError.map { Int($0) } ?? NSNull(),
                "readBackAfterRestore": restore.readBackAfterRestore ?? NSNull(),
            ])
        }
        accessBegunPids.removeAll()
    }

    private static func isBrowser(bundleIdentifier: String) -> Bool {
        browserBundlePrefixes.contains { bundleIdentifier.hasPrefix($0) }
    }

    private static func cgRect(forAppKitRect rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}
