//
//  DriveAgentRun.swift
//  LocalClicky
//
//  One model-driven "drive the mac" run in the app: the AgentWorld that AgentLoop drives.
//  Per step it captures the display holding the front app's window, harvests a bounded
//  Accessibility summary, calls the selected drive vision model via InferenceProvider, resolves
//  the target element, runs background AX actions or (after consent / explicit foreground request)
//  foreground CGEvent input tagged with InputInterlock.agentEventTag, updates DriveRunPanel,
//  and announces steps according to DriveNarration.
//

import AppKit
import ApplicationServices
import Combine
import LocalBrainKit
import LocalClickyActions

struct DriveInitialPrefetch: Sendable {
    let pid: pid_t
    let bundleID: String
    let appName: String
    let capturedAtNanoseconds: UInt64
    let windowFrame: CGRect?
    let pageHost: String?
    let liveElements: [ScreenElement]
    let capture: CompanionScreenCapture?
    let axWalkMs: Double
    let speculativeIntent: SpeculativeIntentSnapshot?

    init(
        pid: pid_t,
        bundleID: String,
        appName: String,
        capturedAtNanoseconds: UInt64,
        windowFrame: CGRect?,
        pageHost: String?,
        liveElements: [ScreenElement],
        capture: CompanionScreenCapture?,
        axWalkMs: Double,
        speculativeIntent: SpeculativeIntentSnapshot? = nil
    ) {
        self.pid = pid
        self.bundleID = bundleID
        self.appName = appName
        self.capturedAtNanoseconds = capturedAtNanoseconds
        self.windowFrame = windowFrame
        self.pageHost = pageHost
        self.liveElements = liveElements
        self.capture = capture
        self.axWalkMs = axWalkMs
        self.speculativeIntent = speculativeIntent
    }

    func withCapture(_ capture: CompanionScreenCapture, capturedAtNanoseconds: UInt64) -> DriveInitialPrefetch {
        DriveInitialPrefetch(
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            capturedAtNanoseconds: min(self.capturedAtNanoseconds, capturedAtNanoseconds),
            windowFrame: windowFrame,
            pageHost: pageHost,
            liveElements: liveElements,
            capture: capture,
            axWalkMs: axWalkMs,
            speculativeIntent: speculativeIntent
        )
    }

    func withSpeculativeIntent(_ speculativeIntent: SpeculativeIntentSnapshot?) -> DriveInitialPrefetch {
        DriveInitialPrefetch(
            pid: pid,
            bundleID: bundleID,
            appName: appName,
            capturedAtNanoseconds: capturedAtNanoseconds,
            windowFrame: windowFrame,
            pageHost: pageHost,
            liveElements: liveElements,
            capture: capture,
            axWalkMs: axWalkMs,
            speculativeIntent: speculativeIntent
        )
    }
}

@MainActor
final class DriveAgentRun: AgentWorld {
    private static let appLaunchSettleSeconds = 0.4
    private static let urlOpenSettleSeconds = 0.5

    private let inferenceProvider: any InferenceProvider
    private let inferenceBackend: InferenceBackend
    private let modelProfile: ModelProfile?
    let providerName: String?
    private let model: String
    private let isVisionCapable: Bool
    let executionMode: DriveExecutionMode
    let accessibilityAvailable: Bool
    private let maxScreenshotEdge: Int?
    private let contextWindow: Int
    private let caps: AgentCaps
    private let dryRun: Bool
    private let interlockSensitivity: InterlockSensitivity
    private let keyDowns: AnyPublisher<(userData: Int64, flags: UInt64), Never>
    private let speak: (String) async -> Void
    private let onAXWalkMeasured: (@MainActor (Double) -> Void)?
    private let onTurnMetrics: (@MainActor (InferenceTurnMetrics) -> Void)?
    private let systemOneClient: SystemOneDecisionClient

    private let backend: ActionBackend = ActionBackends.current()
    private let ghost = GhostPointerWindow()
    private let interlockMonitor = AgentInterlockMonitor()
    private lazy var panel = DriveRunPanel(
        onAnswer: { [weak self] in self?.resolveConsent($0) },
        onStop: { [weak self] in self?.stopPressed() },
        onClose: { [weak self] in self?.dismiss() },
        onPauseToggle: { [weak self] in
            guard let self else { return }
            if self.isPaused { self.resume() } else { self.pause() }
        },
        onSteer: { [weak self] instruction in self?.steer(instruction) },
        onUndo: { [weak self] in self?.requestUndoLastStep() },
        onSteeringActiveChanged: { [weak self] active in
            self?.isSteeringInputActive = active
        }
    )

    private struct UndoCheckpoint {
        let stepSummary: String
        let pid: pid_t
        let typedElement: ScreenElement?
        let priorAXValue: String?
        let wasBackgroundAXType: Bool
    }

    private static let maxUndoCheckpoints = 20

    private var taskText = ""
    private var steps = DriveStepList(total: AgentCaps.drive.maxSteps)
    private var runTask: Task<Void, Never>?
    private var activeStreamProducerTask: Task<(text: String, metrics: InferenceTurnMetrics)?, Never>?
    private var stopFlag = false
    private var isDismissed = false
    private var interruptedByTalkPress = false
    private var interruptedByPanicEscape = false
    private var pendingDirectives: [AgentDirective] = []
    private var pauseContinuations: [CheckedContinuation<Void, Never>] = []
    private var undoCheckpoints: [UndoCheckpoint] = [] {
        didSet { panel.setCanUndo(!undoCheckpoints.isEmpty) }
    }
    private(set) var isPaused = false {
        didSet {
            panel.setPaused(isPaused)
            updateInterlockPauseState()
        }
    }
    private var isSteeringInputActive = false {
        didSet {
            if !isSteeringInputActive {
                interlockMonitor.resetMouseBaseline()
            }
            updateInterlockPauseState()
        }
    }
    private var isExecutingForegroundMouseAction = false {
        didSet { updateInterlockPauseState() }
    }

    private var consentContinuation: CheckedContinuation<ConsentAnswer?, Never>?
    private var earlyConsent: ConsentAnswer?
    private var consentPreviousApp: NSRunningApplication?

    /// State remembered from the latest `observe()` / `target(for:)` for `readBack` and `execute`.
    private var lastMapping: ScreenMapping?
    private var lastCapturedJPEG: Data?
    private var lastObservedScreenHash: UInt32?
    private var lastCaptureScreen: NSScreen?
    private var lastFrontPid: pid_t = 0
    private var lastBackgroundWindowID: CGWindowID?
    private var lastFrontBundleID: String = ""
    private var lastFrontAppName: String = ""
    private var lastObservationWasSingleWindow: Bool = false
    private var preferredTargetBundleID: String?
    private var lastWindowFrame: CGRect?
    private var lastClickCGPoint: CGPoint?
    private var cachedElement: (originalTarget: AgentTarget, element: ScreenElement)?
    private var indexedElements: [String: ScreenElement] = [:]
    private var visualIconElements: [String: AXIndexedElement] = [:]
    private var currentIndexedElements: [AXIndexedElement] = []
    private var previousIndexedElements: [AXIndexedElement] = []
    private var accessBegunPids: Set<pid_t> = []
    private var currentStepNumber: Int = 0
    private var currentBatchTotal: Int = 0
    private var currentBatchIndex: Int = 0
    private var loadedUserAppSkills: [AppSkillHint] = []
    private var pendingInitialPrefetch: DriveInitialPrefetch?
    private var initialSpeculativeIntent: SpeculativeIntentSnapshot?
    private var lastObservedElementCount: Int?
    private var lastStepNeededDetailEscalation: Bool = false
    private var lastStaticScreenKey: StaticScreenReuseKey?
    private var cachedStaticVisualFused: [AXIndexedElement] = []
    private var runStartedAtUptime: TimeInterval = 0

    private(set) var isActive = false
    private(set) var isAsking = false {
        didSet { updateInterlockPauseState() }
    }

    var isAwaitingConsent: Bool { isAsking }

    init(
        inferenceProvider: any InferenceProvider,
        backend: InferenceBackend,
        profile: ModelProfile? = nil,
        providerName: String? = nil,
        model: String,
        isVisionCapable: Bool = false,
        executionMode: DriveExecutionMode? = nil,
        accessibilityAvailable: Bool = true,
        maxScreenshotEdge: Int? = nil,
        contextWindow: Int,
        timeoutChoice: Int,
        dryRun: Bool = ModelPreferences.driveDryRun,
        interlockSensitivity: InterlockSensitivity = ModelPreferences.interlockSensitivity,
        keyDowns: AnyPublisher<(userData: Int64, flags: UInt64), Never>,
        speak: @escaping (String) async -> Void,
        onAXWalkMeasured: (@MainActor (Double) -> Void)? = nil,
        onTurnMetrics: (@MainActor (InferenceTurnMetrics) -> Void)? = nil,
        systemOneClient: SystemOneDecisionClient? = nil
    ) {
        self.inferenceProvider = inferenceProvider
        self.inferenceBackend = backend
        self.modelProfile = profile
        self.providerName = providerName
        self.model = model
        self.isVisionCapable = isVisionCapable
        self.accessibilityAvailable = accessibilityAvailable
        self.executionMode = executionMode
            ?? DriveModelGuard.executionMode(
                model: model,
                backend: backend,
                profile: profile,
                isVisionCapable: isVisionCapable,
                accessibilityAvailable: accessibilityAvailable
            )
            ?? .visionAndAX
        self.maxScreenshotEdge = maxScreenshotEdge
        self.contextWindow = contextWindow
        self.caps = DriveSettings.caps(timeoutChoice: timeoutChoice)
        self.dryRun = dryRun
        self.interlockSensitivity = interlockSensitivity
        self.keyDowns = keyDowns
        self.speak = speak
        self.onAXWalkMeasured = onAXWalkMeasured
        self.onTurnMetrics = onTurnMetrics

        let configuredSystemOneMode = ModelPreferences.systemOneBackendMode
        let effectiveSystemOneMode: SystemOneBackendMode = (backend == .piMaple && configuredSystemOneMode == .auto)
            ? .sidecarOnly
            : configuredSystemOneMode
        self.systemOneClient = systemOneClient ?? SystemOneDecisionClient(
            mode: effectiveSystemOneMode,
            sidecarURL: ModelPreferences.resolvedSystemOneSidecarURL,
            omlxBaseURL: ModelPreferences.resolvedStudioBrokerURL,
            omlxModelId: ModelPreferences.systemOneOMLXModel
        )
    }

    // MARK: - Lifecycle

    func start(
        task: String,
        foreground: Bool,
        taskHost: String?,
        initialPrefetch: DriveInitialPrefetch? = nil,
        onEnd: @escaping @MainActor (AgentRunEnd) -> Void
    ) {
        taskText = task
        pendingInitialPrefetch = initialPrefetch
        initialSpeculativeIntent = initialPrefetch?.speculativeIntent
        steps = DriveStepList(total: caps.maxSteps)
        stopFlag = false
        isDismissed = false
        interruptedByTalkPress = false
        interruptedByPanicEscape = false
        pendingDirectives.removeAll()
        undoCheckpoints.removeAll()
        isPaused = false
        isSteeringInputActive = false
        resumePauseWaiters()
        indexedElements.removeAll()
        visualIconElements.removeAll()
        currentIndexedElements.removeAll()
        previousIndexedElements.removeAll()
        currentStepNumber = 0
        lastObservedElementCount = nil
        lastStepNeededDetailEscalation = false
        lastStaticScreenKey = nil
        cachedStaticVisualFused.removeAll()
        runStartedAtUptime = ProcessInfo.processInfo.systemUptime
        currentBatchTotal = 0
        currentBatchIndex = 0
        preferredTargetBundleID = nil
        lastBackgroundWindowID = nil
        lastFrontBundleID = ""
        lastFrontAppName = ""
        lastObservationWasSingleWindow = false
        isActive = true

        startPanicEscapeMonitor()
        if foreground { startForegroundInterlocks() }

        let appSkillsDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("LocalClicky/app-skills", isDirectory: true)
        let userAppSkills = appSkillsDir.map { AppSkillRegistry.loadUserSkills(from: $0) } ?? []
        loadedUserAppSkills = userAppSkills
        let initialApp = resolveTargetApplication(ownPid: ProcessInfo.processInfo.processIdentifier)
        let initialBundleID = initialApp?.bundleIdentifier
        let initialPid = initialApp?.processIdentifier ?? 0

        panel.setRunMetadata(
            isDryRun: isDryRun,
            executionModeBadge: executionModeBadgeText(foreground: foreground),
            activeSkillName: resolvedSkillBadge(bundleID: initialBundleID, pageHost: taskHost)
        )

        let talkKey = BuddyPushToTalkShortcut.currentShortcutOption.displayText
        let driveKey = BuddyPushToTalkShortcut.currentShortcutOption.displayText
        panel.showProgress(
            task: task,
            steps: steps,
            stopNote: DriveNarration.stopNote(foreground: foreground, talkKey: talkKey, driveKey: driveKey),
            targetCGFrame: nil,
            screen: NSScreen.main ?? NSScreen.screens.first
        )

        runTask = Task { [weak self] in
            guard let self else { return }
            var initialHost = taskHost
            if (initialHost?.isEmpty ?? true),
               initialPid != 0,
               let bundleID = initialBundleID,
               Self.isBrowser(bundleIdentifier: bundleID),
               let initialPrefetch,
               initialPrefetch.pid == initialPid,
               let prefetchedHost = initialPrefetch.pageHost {
                let ageSeconds = Double(DispatchTime.now().uptimeNanoseconds &- initialPrefetch.capturedAtNanoseconds) / 1_000_000_000.0
                if ageSeconds >= 0 && ageSeconds <= SpeculativePrefetchPolicy.maxReuseAgeSeconds {
                    initialHost = prefetchedHost
                }
            }
            self.panel.setActiveSkillName(
                self.resolvedSkillBadge(bundleID: initialBundleID, pageHost: initialHost)
            )
            let appSkillHint = AppSkillRegistry.promptBlock(
                bundleID: initialBundleID,
                pageHost: initialHost,
                extraSkills: userAppSkills
            )
            let systemPrompt = ComputerUsePrompts.systemPrompt(
                task: task,
                mode: self.executionMode,
                appSkillHint: appSkillHint,
                personalFacts: ModelPreferences.personalQuickFacts
            )
            let end = await AgentLoop(world: self, caps: self.caps, model: self.model).run(
                task: task,
                foreground: foreground,
                taskHost: taskHost,
                systemPrompt: systemPrompt
            )
            self.finishRunCleanup()
            onEnd(end)
        }
    }

    /// Stops the active run. While a consent card is up, resolves it so the loop exits cleanly.
    func stop(byTalkPress: Bool = false) {
        guard isActive else { return }
        DriveInputExecutor.releaseAllHeldInputs()
        if byTalkPress { interruptedByTalkPress = true }
        stopFlag = true
        initialSpeculativeIntent = nil
        isPaused = false
        resumePauseWaiters()
        if isAsking { resolveConsent(nil) }
        activeStreamProducerTask?.cancel()
        activeStreamProducerTask = nil
        abortInFlightModelRequest()
    }

    /// Pauses the active run between steps until `resume()`, `steer(_:)`, or `stop()`.
    func pause() {
        guard isActive, !isPaused else { return }
        isPaused = true
        pendingDirectives.append(.pause)
        panel.setPhaseStatus("Paused")
    }

    /// Resumes a paused run and resets the foreground interlock mouse baseline.
    func resume() {
        guard isActive else { return }
        let wasPaused = isPaused
        isPaused = false
        interlockMonitor.resetMouseBaseline()
        if wasPaused {
            pendingDirectives.append(.resume)
            panel.setPhaseStatus(nil)
            resumePauseWaiters()
        }
    }

    /// Returns a pure-value snapshot of the running Drive task for 0-LLM foreground status
    /// checks and dual-system HUD badges while the user converses concurrently.
    func liveStatusSnapshot() -> BackgroundTaskSnapshot {
        let elapsed = isActive && runStartedAtUptime > 0
            ? Int(max(0, ProcessInfo.processInfo.systemUptime - runStartedAtUptime))
            : 0
        return BackgroundTaskSnapshot(
            isRunning: isActive,
            isPaused: isPaused,
            taskSummary: taskText,
            activeAppName: lastFrontAppName,
            currentStep: currentStepNumber,
            totalSteps: caps.maxSteps,
            lastActionLabel: undoCheckpoints.last?.stepSummary,
            elapsedSeconds: elapsed
        )
    }

    /// Sends a mid-flight steering instruction to the running loop (auto-resuming if paused).
    /// When `requiresFreshReGround` is true (default), invalidates the static-screen cache and
    /// escalates the next capture to `1280px` detail so the correction never acts on stale refs.
    func steer(_ instruction: String, requiresFreshReGround: Bool = true) {
        let trimmed = instruction.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isActive, !trimmed.isEmpty else { return }
        if requiresFreshReGround {
            lastStaticScreenKey = nil
            cachedStaticVisualFused.removeAll()
            lastStepNeededDetailEscalation = true
        }
        pendingDirectives.append(.steer(trimmed))
        if isPaused {
            isPaused = false
            interlockMonitor.resetMouseBaseline()
            panel.setPhaseStatus(nil)
            resumePauseWaiters()
        } else {
            panel.setPhaseStatus(requiresFreshReGround ? "Re-grounding & steering…" : "Steering queued…")
        }
    }

    /// Requests one-tap undo of the most recently executed reversible step.
    func requestUndoLastStep() {
        guard isActive, !undoCheckpoints.isEmpty else { return }
        if isPaused {
            panel.setPhaseStatus("Undoing last step…")
            Task { @MainActor [weak self] in
                guard let self, self.isActive else { return }
                if let summary = await self.undoLastExecutedStep() {
                    self.pendingDirectives.append(.steer("User undid the previous step: \(summary). Adjust your next step accordingly."))
                    self.panel.setPhaseStatus(self.isPaused ? "Paused · \(summary)" : nil)
                } else {
                    self.panel.setPhaseStatus(self.isPaused ? "Paused" : nil)
                }
            }
        } else {
            pendingDirectives.append(.undoLastStep)
            panel.setPhaseStatus("Undoing last step…")
        }
    }

    private func resumePauseWaiters() {
        guard !pauseContinuations.isEmpty else { return }
        let waiters = pauseContinuations
        pauseContinuations.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// Delivers a spoken yes/no answer while a consent card is waiting.
    func deliverSpokenConsent(_ answer: ConsentAnswer) {
        resolveConsent(answer)
    }

    /// Closes the card of a finished run immediately (or stops and closes an active one).
    func dismiss() {
        isDismissed = true
        if isActive { stop() }
        runTask?.cancel()
        runTask = nil
        finishRunCleanup()
        panel.hide()
    }

    private var isDryRun: Bool {
        dryRun || ModelPreferences.driveDryRun
    }

    private func executionModeBadgeText(foreground: Bool) -> String {
        if isDryRun { return "Dry-Run" }
        return foreground ? "Foreground" : "Background AX"
    }

    private func resolvedSkillBadge(bundleID: String?, pageHost: String?) -> String? {
        AppSkillRegistry.resolve(
            bundleID: bundleID,
            pageHost: pageHost,
            extraSkills: loadedUserAppSkills
        ).map { "Skill: \($0.displayName)" }
    }

    private func finishRunCleanup() {
        DriveInputExecutor.releaseAllHeldInputs()
        activeStreamProducerTask?.cancel()
        activeStreamProducerTask = nil
        isActive = false
        isAsking = false
        isPaused = false
        isSteeringInputActive = false
        pendingDirectives.removeAll()
        undoCheckpoints.removeAll()
        resumePauseWaiters()
        lastCapturedJPEG = nil
        lastObservedScreenHash = nil
        indexedElements.removeAll()
        visualIconElements.removeAll()
        currentIndexedElements.removeAll()
        previousIndexedElements.removeAll()
        currentBatchTotal = 0
        currentBatchIndex = 0
        preferredTargetBundleID = nil
        lastBackgroundWindowID = nil
        lastFrontBundleID = ""
        lastFrontAppName = ""
        lastObservationWasSingleWindow = false
        pendingInitialPrefetch = nil
        initialSpeculativeIntent = nil
        panel.setPhaseStatus(nil)
        panel.setBatchProgressLabel(nil)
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
        interlockMonitor.resetMouseBaseline()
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

    private func updateInterlockPauseState() {
        interlockMonitor.isPaused = !isActive || isAsking || isPaused || isSteeringInputActive || isExecutingForegroundMouseAction
    }

    private func startPanicEscapeMonitor() {
        interlockMonitor.startPanicEscapeMonitor { [weak self] in
            self?.handlePanicEscapeStop()
        }
    }

    private func handlePanicEscapeStop() {
        guard isActive else { return }
        DriveInputExecutor.releaseAllHeldInputs()
        interruptedByPanicEscape = true
        panel.setPhaseStatus("Stopped (Esc twice)")
        stop(byTalkPress: false)
    }

    private func startForegroundInterlocks() {
        updateInterlockPauseState()
        interlockMonitor.start(
            keyDowns: keyDowns,
            sensitivity: interlockSensitivity
        ) { [weak self] in
            DriveInputExecutor.releaseAllHeldInputs()
            self?.stopFlag = true
            self?.isPaused = false
            self?.resumePauseWaiters()
            self?.abortInFlightModelRequest()
        }
    }

    private func abortInFlightModelRequest() {
        let provider = inferenceProvider
        Task {
            await provider.abortActiveRequest()
        }
    }

    private func stopForegroundInterlocks() {
        interlockMonitor.stop()
    }

    // MARK: - AgentWorld

    func observe() async -> Observation {
        currentStepNumber += 1
        if currentStepNumber > 1 {
            initialSpeculativeIntent = nil
        }
        currentBatchTotal = 0
        currentBatchIndex = 0
        panel.setStepCountLabel("Step \(currentStepNumber) / \(caps.maxSteps)")
        panel.setBatchProgressLabel(nil)
        panel.setPhaseStatus(nil)

        let ownPid = ProcessInfo.processInfo.processIdentifier
        let targetApp = resolveTargetApplication(ownPid: ownPid)
        let pid = targetApp?.processIdentifier ?? 0
        let frontAppName = targetApp?.localizedName ?? "Finder"
        let frontBundleID = targetApp?.bundleIdentifier ?? ""
        lastFrontPid = pid
        lastFrontBundleID = frontBundleID
        lastFrontAppName = frontAppName
        lastBackgroundWindowID = nil
        lastObservationWasSingleWindow = false
        cachedElement = nil
        lastClickCGPoint = nil
        lastObservedScreenHash = nil
        indexedElements.removeAll()
        visualIconElements.removeAll()
        currentIndexedElements.removeAll()

        if LocalPrivacyShield.isPrivacyExcludedApp(bundleID: frontBundleID, appName: frontAppName) {
            panel.setPhaseStatus("Privacy Shield · excluded app")
            return Observation(
                jpeg: Data(),
                pixelWidth: 0,
                pixelHeight: 0,
                frontAppName: frontAppName,
                frontBundleID: frontBundleID,
                pageHost: nil,
                accessibilitySummary: "Privacy Shield: password manager or vault window excluded."
            )
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0

        if currentStepNumber == 1, let prefetch = pendingInitialPrefetch {
            pendingInitialPrefetch = nil
            let ageSeconds = Double(DispatchTime.now().uptimeNanoseconds &- prefetch.capturedAtNanoseconds) / 1_000_000_000.0
            if SpeculativePrefetchPolicy.shouldReuse(
                ageSeconds: ageSeconds,
                capturedPid: prefetch.pid,
                currentPid: pid,
                capturedBundleID: prefetch.bundleID,
                currentBundleID: frontBundleID,
                requiresCapture: executionMode != .accessibilityOnly,
                hasCapture: prefetch.capture != nil
            ) {
                lastWindowFrame = prefetch.windowFrame
                let focusAppKitPoint = prefetch.windowFrame.map {
                    CGPoint(x: $0.midX, y: primaryHeight - $0.midY)
                }
                panel.setPhaseStatus("Prefetched · 0 ms observe")
                return await buildObservation(
                    frontAppName: frontAppName,
                    frontBundleID: frontBundleID,
                    windowFrame: prefetch.windowFrame,
                    focusAppKitPoint: focusAppKitPoint,
                    primaryHeight: primaryHeight,
                    pageHost: prefetch.pageHost,
                    capture: prefetch.capture,
                    liveElements: prefetch.liveElements,
                    measuredAXMs: prefetch.axWalkMs,
                    allowGridFallback: false
                )
            }
        } else if currentStepNumber == 1 {
            pendingInitialPrefetch = nil
        }

        let needsWebNudge = pid != 0 && WebPageReading.needsAssistiveClientNudge(bundleIdentifier: frontBundleID)
        let windowFrame = pid != 0 ? await backend.focusedWindowFrame(pid: pid) : nil
        lastWindowFrame = windowFrame

        let actionBackend = backend
        let shouldQueryPageState = pid != 0 && Self.isBrowser(bundleIdentifier: frontBundleID)
        let shouldCaptureScreen = executionMode != .accessibilityOnly
        let captureEdgeCap = AdaptiveCapturePolicy.effectiveLongEdge(
            userCap: maxScreenshotEdge,
            stepNumber: currentStepNumber,
            knownElementCount: lastObservedElementCount,
            previousStepHadRetryOrNoChange: lastStepNeededDetailEscalation
        )
        let focusAppKitPoint = windowFrame.map {
            CGPoint(x: $0.midX, y: primaryHeight - $0.midY)
        }
        let useSingleWindowCapture = shouldCaptureScreen
            && pid != 0
            && backgroundCapability(pid: pid, bundleID: frontBundleID, appName: frontAppName) == .backgroundNative

        struct CaptureOutcome: Sendable {
            let capture: CompanionScreenCapture?
            let backgroundWindowID: CGWindowID?
            let backgroundWindowFrameCG: CGRect?
            let isSingleWindow: Bool
            let singleWindowImageHash: UInt32?
        }

        let axStart = ProcessInfo.processInfo.systemUptime
        async let pageHostTask: String? = {
            guard shouldQueryPageState,
                  let pageURL = await actionBackend.pageState(pid: pid)?.pageURL else {
                return nil
            }
            return RiskGate.host(of: pageURL)
        }()
        async let captureTask: CaptureOutcome = {
            guard shouldCaptureScreen else {
                return CaptureOutcome(
                    capture: nil,
                    backgroundWindowID: nil,
                    backgroundWindowFrameCG: nil,
                    isSingleWindow: false,
                    singleWindowImageHash: nil
                )
            }
            if useSingleWindowCapture,
               let result = try? await BackgroundWindowCaptureCache.shared.captureSingleWindow(
                   pid: pid,
                   maxLongEdge: captureEdgeCap
               ),
               let jpegData = CompanionScreenCaptureUtility.encodeJPEG(result.cgImage, compressionQuality: 0.8),
               !jpegData.isEmpty
            {
                let frameCG = result.windowFrameCG
                let appKitFrame = CGRect(
                    x: frameCG.origin.x,
                    y: primaryHeight - frameCG.maxY,
                    width: frameCG.width,
                    height: frameCG.height
                )
                let singleCapture = CompanionScreenCapture(
                    imageData: jpegData,
                    label: frontAppName,
                    isCursorScreen: true,
                    displayWidthInPoints: max(1, Int(frameCG.width.rounded())),
                    displayHeightInPoints: max(1, Int(frameCG.height.rounded())),
                    displayFrame: appKitFrame,
                    screenshotWidthInPixels: result.cgImage.width,
                    screenshotHeightInPixels: result.cgImage.height
                )
                return CaptureOutcome(
                    capture: singleCapture,
                    backgroundWindowID: result.windowID,
                    backgroundWindowFrameCG: frameCG,
                    isSingleWindow: true,
                    singleWindowImageHash: FrameDiffHash.fnv1a32(image: result.cgImage)
                )
            }
            let fallbackCapture: CompanionScreenCapture?
            if let focusAppKitPoint {
                fallbackCapture = try? await CompanionScreenCaptureUtility.captureDisplayAsJPEG(
                    containing: focusAppKitPoint,
                    maxLongEdge: captureEdgeCap
                )
            } else {
                fallbackCapture = try? await CompanionScreenCaptureUtility.captureCursorScreenAsJPEG(
                    maxLongEdge: captureEdgeCap
                )
            }
            return CaptureOutcome(
                capture: fallbackCapture,
                backgroundWindowID: nil,
                backgroundWindowFrameCG: nil,
                isSingleWindow: false,
                singleWindowImageHash: nil
            )
        }()
        async let elementsTask: [ScreenElement] = {
            guard pid != 0 else { return [] }
            if needsWebNudge {
                await self.ensureWebContentAccess(pid: pid)
            }
            return await actionBackend.interactiveElements(pid: pid, budget: 0.35)
        }()

        let (pageHost, captureOutcome, liveElements) = await (pageHostTask, captureTask, elementsTask)
        let axWalkMs = (ProcessInfo.processInfo.systemUptime - axStart) * 1000
        let effectiveWindowFrame = captureOutcome.backgroundWindowFrameCG ?? windowFrame
        lastWindowFrame = effectiveWindowFrame
        lastBackgroundWindowID = captureOutcome.backgroundWindowID
        lastObservationWasSingleWindow = captureOutcome.isSingleWindow
        let effectiveFocusAppKitPoint = effectiveWindowFrame.map {
            CGPoint(x: $0.midX, y: primaryHeight - $0.midY)
        }
        return await buildObservation(
            frontAppName: frontAppName,
            frontBundleID: frontBundleID,
            windowFrame: effectiveWindowFrame,
            focusAppKitPoint: effectiveFocusAppKitPoint,
            primaryHeight: primaryHeight,
            pageHost: pageHost,
            capture: captureOutcome.capture,
            liveElements: liveElements,
            measuredAXMs: axWalkMs,
            allowGridFallback: true,
            gridFallbackStartTime: axStart,
            singleWindowImageHash: captureOutcome.singleWindowImageHash
        )
    }

    private func buildObservation(
        frontAppName: String,
        frontBundleID: String,
        windowFrame: CGRect?,
        focusAppKitPoint: CGPoint?,
        primaryHeight: CGFloat,
        pageHost: String?,
        capture: CompanionScreenCapture?,
        liveElements: [ScreenElement],
        measuredAXMs: Double,
        allowGridFallback: Bool,
        gridFallbackStartTime: TimeInterval? = nil,
        singleWindowImageHash: UInt32? = nil
    ) async -> Observation {
        panel.setActiveSkillName(resolvedSkillBadge(bundleID: frontBundleID, pageHost: pageHost))

        let jpeg: Data
        let pixelWidth: Int
        let pixelHeight: Int

        if executionMode == .accessibilityOnly {
            jpeg = Data()
            pixelWidth = 0
            pixelHeight = 0
            lastMapping = nil
            lastCapturedJPEG = nil
            lastObservedScreenHash = nil
            if let focusAppKitPoint {
                lastCaptureScreen = NSScreen.screens.first { $0.frame.contains(focusAppKitPoint) }
                    ?? NSScreen.main ?? NSScreen.screens.first
            } else {
                lastCaptureScreen = NSScreen.main ?? NSScreen.screens.first
            }
        } else {
            if let capture {
                jpeg = capture.imageData
                lastCapturedJPEG = capture.imageData
                if let singleWindowImageHash {
                    lastObservedScreenHash = singleWindowImageHash
                } else {
                    lastObservedScreenHash = !jpeg.isEmpty ? FrameDiffHash.fnv1a32(jpeg) : nil
                }
                pixelWidth = capture.screenshotWidthInPixels
                pixelHeight = capture.screenshotHeightInPixels
                lastMapping = ScreenMapping(
                    displayFrame: capture.displayFrame,
                    displayWidthInPoints: capture.displayWidthInPoints,
                    displayHeightInPoints: capture.displayHeightInPoints,
                    screenshotWidthInPixels: capture.screenshotWidthInPixels,
                    screenshotHeightInPixels: capture.screenshotHeightInPixels
                )
                let windowCenter = CGPoint(x: capture.displayFrame.midX, y: capture.displayFrame.midY)
                lastCaptureScreen = NSScreen.screens.first { $0.frame == capture.displayFrame }
                    ?? NSScreen.screens.first { $0.frame.contains(windowCenter) }
                    ?? NSScreen.main ?? NSScreen.screens.first
            } else {
                jpeg = Data()
                lastCapturedJPEG = nil
                lastObservedScreenHash = nil
                pixelWidth = 0
                pixelHeight = 0
                lastMapping = nil
                lastCaptureScreen = nil
            }
        }

        let maxChars = (executionMode == .accessibilityOnly)
            ? DriveSettings.maxTextOnlySummaryCharacters
            : DriveSettings.maxSummaryCharacters

        let (indexed, refLookup) = Self.buildIndexedElements(from: liveElements)
        indexedElements = refLookup
        var effectiveIndexed = indexed
        let currentAXSignature = indexed.prefix(24)
            .map { "\($0.ref)|\($0.role)|\($0.label)" }
            .joined(separator: ";")
        let staticKey: StaticScreenReuseKey? = lastObservedScreenHash.map {
            StaticScreenReuseKey(
                pid: lastFrontPid,
                bundleID: frontBundleID,
                frameHash: $0,
                axSignature: currentAXSignature
            )
        }
        let isUnchangedStaticScreen = staticKey?.matches(lastStaticScreenKey) ?? false
        lastObservedElementCount = indexed.count
        lastStepNeededDetailEscalation = isUnchangedStaticScreen

        if isUnchangedStaticScreen, !cachedStaticVisualFused.isEmpty {
            effectiveIndexed = cachedStaticVisualFused
            for el in cachedStaticVisualFused where el.role == VisualElementFusion.visualIconRole {
                visualIconElements[el.ref] = el
            }
        } else if indexed.count < 8,
           executionMode != .accessibilityOnly,
           !jpeg.isEmpty,
           let mapping = lastMapping,
           (lastObservationWasSingleWindow || windowFrame != nil) {
            let allowedBoundsCG: CGRect? = lastObservationWasSingleWindow ? nil : windowFrame
            let excludedSecureFrames = liveElements.filter(\.isSecure).map(\.frame)
            async let iconResult = OnDeviceIconDetector.detectIcons(inJPEG: jpeg, timeoutSeconds: 0.08)
            async let ocrBoxes = ScreenTextRecognizer.recognizeTextBoxes(
                inJPEG: jpeg,
                accurate: false,
                maxBoxes: 40,
                timeoutSeconds: 0.12
            )
            let (icons, boxes) = await (iconResult, ocrBoxes)
            if !icons.elements.isEmpty {
                let fused = VisualElementFusion.mergeIntoRefIndex(
                    axElements: indexed,
                    detections: icons.elements,
                    ocrBoxes: boxes,
                    imageToCGTransform: { box in
                        let topLeftCG = mapping.cgGlobalPoint(
                            forDisplayLocalPoint: mapping.displayLocalPoint(
                                forImagePoint: CGPoint(x: box.minX, y: box.minY)
                            ),
                            primaryScreenHeight: primaryHeight
                        )
                        let bottomRightCG = mapping.cgGlobalPoint(
                            forDisplayLocalPoint: mapping.displayLocalPoint(
                                forImagePoint: CGPoint(x: box.maxX, y: box.maxY)
                            ),
                            primaryScreenHeight: primaryHeight
                        )
                        return CGRect(
                            x: min(topLeftCG.x, bottomRightCG.x),
                            y: min(topLeftCG.y, bottomRightCG.y),
                            width: abs(bottomRightCG.x - topLeftCG.x),
                            height: abs(bottomRightCG.y - topLeftCG.y)
                        )
                    },
                    excludedSecureFrames: excludedSecureFrames,
                    allowedBoundsCG: allowedBoundsCG
                )
                effectiveIndexed = fused
                for el in fused where el.role == VisualElementFusion.visualIconRole {
                    visualIconElements[el.ref] = el
                }
            }
        }

        if !isUnchangedStaticScreen {
            lastStaticScreenKey = staticKey
            cachedStaticVisualFused = (effectiveIndexed.count > indexed.count) ? effectiveIndexed : []
        }

        currentIndexedElements = effectiveIndexed

        let summary: String
        if !effectiveIndexed.isEmpty {
            onAXWalkMeasured?(measuredAXMs)
            summary = ComputerUseRefFormatter.diffSummary(
                previous: previousIndexedElements,
                current: effectiveIndexed,
                maxCharacters: maxChars
            )
            previousIndexedElements = effectiveIndexed
        } else {
            previousIndexedElements = []
            let probeRect: CGRect? = allowGridFallback ? (windowFrame ?? capture.map {
                Self.cgRect(forAppKitRect: $0.displayFrame, primaryHeight: primaryHeight)
            }) : nil
            if let probeRect {
                let cgPoints = InkAccessibilityGrid.probePoints(in: probeRect, columns: 6, rows: 6)
                let records = await AccessibilityHarvester.harvest(atCGPoints: cgPoints, inkRect: probeRect)
                let axMs = gridFallbackStartTime.map { (ProcessInfo.processInfo.systemUptime - $0) * 1000 } ?? measuredAXMs
                onAXWalkMeasured?(axMs)
                let rawSummary = AccessibilitySummary.summarize(
                    records,
                    heading: "Elements in the front window, in reading order:"
                )
                summary = DriveSettings.clipped(summary: rawSummary, maxCharacters: maxChars)
            } else {
                onAXWalkMeasured?(measuredAXMs)
                summary = ""
            }
        }

        return Observation(
            jpeg: jpeg,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            frontAppName: frontAppName,
            frontBundleID: frontBundleID,
            pageHost: pageHost,
            accessibilitySummary: LocalPrivacyShield.redactSecrets(in: summary)
        )
    }

    func askModel(system: String, history: [String], observation: Observation) async -> String {
        guard canRunDriveModelTurn() else { return "" }

        // Never attempt to click, solve, or bypass a CAPTCHA / human-verification gate:
        // immediately hand off to the user via `ask_user` at 0 LLM calls so they can
        // complete verification in their browser and say "continue" to resume seamlessly.
        if let captchaPrompt = CaptchaGateDetector.detectInObservation(
            accessibilitySummary: observation.accessibilitySummary,
            pageHost: observation.pageHost
        ) {
            resetBatchProgress()
            panel.setPhaseStatus("CAPTCHA · waiting for you")
            if let data = try? JSONSerialization.data(
                withJSONObject: ["action": "ask_user", "question": captchaPrompt]
            ),
               let reply = String(data: data, encoding: .utf8) {
                return reply
            }
        }

        if let fastAction = await trySystemOneFastChoice(history: history, observation: observation) {
            resetBatchProgress()
            return DriveFastChoiceSelector.encodeJSONReply(for: fastAction) ?? ""
        }
        guard !interrupted() else { return "" }

        let request = buildDriveChatRequest(system: system, history: history, observation: observation)
        do {
            let (text, metrics) = try await inferenceProvider.streamChat(request, onToken: { _ in })
            onTurnMetrics?(metrics)
            updateBatchProgress(forFullReply: text)
            return text
        } catch InferenceError.cancelled, is CancellationError {
            return ""
        } catch {
            print("⚠️ Drive model call error (\(inferenceBackend.rawValue)): \(error)")
            return ""
        }
    }

    func askModelStreaming(
        system: String,
        history: [String],
        observation: Observation,
        onAction: @escaping @MainActor (AgentAction) async -> Bool
    ) async -> String {
        guard canRunDriveModelTurn() else { return "" }

        if let fastAction = await trySystemOneFastChoice(history: history, observation: observation) {
            resetBatchProgress()
            _ = await onAction(fastAction)
            return DriveFastChoiceSelector.encodeJSONReply(for: fastAction) ?? ""
        }
        guard !interrupted() else { return "" }

        let request = buildDriveChatRequest(system: system, history: history, observation: observation)
        let (deltaStream, continuation) = AsyncStream<String>.makeStream()
        let provider = inferenceProvider
        let backendLabel = inferenceBackend.rawValue

        let producerTask = Task<(text: String, metrics: InferenceTurnMetrics)?, Never> {
            defer { continuation.finish() }
            do {
                return try await provider.streamChat(request) { delta in
                    continuation.yield(delta)
                }
            } catch InferenceError.cancelled, is CancellationError {
                return nil
            } catch {
                print("⚠️ Drive model call error (\(backendLabel)): \(error)")
                return nil
            }
        }
        activeStreamProducerTask = producerTask
        defer {
            if activeStreamProducerTask == producerTask {
                activeStreamProducerTask = nil
            }
        }

        return await withTaskCancellationHandler {
            var parser = StreamingActionLineParser()
            var abortedEarly = false
            var stoppedByConsumer = false

            for await delta in deltaStream {
                if Task.isCancelled || interrupted() {
                    abortedEarly = true
                    break
                }
                let events = parser.consume(delta)
                let keepConsuming = await dispatchStreamEvents(events, onAction: onAction)
                if !keepConsuming || parser.haltedOnError != nil {
                    stoppedByConsumer = true
                    break
                }
            }

            if abortedEarly || stoppedByConsumer || Task.isCancelled || interrupted() {
                continuation.finish()
                producerTask.cancel()
                await provider.abortActiveRequest()
            } else {
                let trailingEvents = parser.finish()
                let keepConsuming = await dispatchStreamEvents(trailingEvents, onAction: onAction)
                if !keepConsuming || parser.haltedOnError != nil {
                    continuation.finish()
                    producerTask.cancel()
                    await provider.abortActiveRequest()
                }
            }

            let outcome = await producerTask.value
            if let outcome {
                onTurnMetrics?(outcome.metrics)
                if parser.emittedCount == 0 {
                    updateBatchProgress(forFullReply: outcome.text)
                }
                return outcome.text
            }

            if parser.wasRefused || parser.haltedOnError != nil {
                return parser.accumulatedText
            }
            return ""
        } onCancel: {
            continuation.finish()
            producerTask.cancel()
            Task {
                await provider.abortActiveRequest()
            }
        }
    }

    private func canRunDriveModelTurn() -> Bool {
        guard DriveModelGuard.allowsComputerUse(
            model: model,
            backend: inferenceBackend,
            profile: modelProfile,
            isVisionCapable: isVisionCapable,
            accessibilityAvailable: accessibilityAvailable
        ) else { return false }
        return !interrupted()
    }

    private func trySystemOneFastChoice(
        history: [String],
        observation: Observation
    ) async -> AgentAction? {
        defer { initialSpeculativeIntent = nil }
        guard !interrupted(),
              !currentIndexedElements.isEmpty,
              DriveFastChoiceSelector.isEligible(
                  task: taskText,
                  elements: currentIndexedElements,
                  history: history
              ) else {
            return nil
        }

        let preShortlisted: [AXIndexedElement]?
        if currentStepNumber == 1,
           visualIconElements.isEmpty,
           currentIndexedElements.count > DriveFastChoiceSelector.shortlistLimit,
           let snapshot = initialSpeculativeIntent,
           snapshot.sourceElementCount == currentIndexedElements.filter({ !$0.isSecure }).count,
           SpeculativeIntentRouter.canReuseShortlist(
               snapshot: snapshot,
               finalTranscript: taskText,
               nowNanoseconds: DispatchTime.now().uptimeNanoseconds
           ) {
            let currentByRef = Dictionary(
                currentIndexedElements.map { ($0.ref, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            var liveReused: [AXIndexedElement] = []
            liveReused.reserveCapacity(snapshot.shortlistedElements.count)
            var allValid = true
            for el in snapshot.shortlistedElements {
                guard let live = currentByRef[el.ref],
                      !live.isSecure,
                      live.role == el.role,
                      live.label == el.label else {
                    allValid = false
                    break
                }
                liveReused.append(live)
            }
            preShortlisted = allValid && !liveReused.isEmpty ? liveReused : nil
        } else {
            preShortlisted = nil
        }

        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let cgDisplayFrame = lastMapping.map {
            Self.cgRect(forAppKitRect: $0.displayFrame, primaryHeight: primaryHeight)
        }
        let request = DriveFastChoiceSelector.buildRequest(
            task: taskText,
            frontAppName: observation.frontAppName,
            elements: currentIndexedElements,
            history: history,
            displayFrame: cgDisplayFrame,
            preShortlistedElements: preShortlisted
        )
        guard let result = await systemOneClient.choose(request),
              !interrupted(),
              let action = DriveFastChoiceSelector.resolveAction(result: result, threshold: .balanced) else {
            return nil
        }

        panel.setPhaseStatus("System-1 · \(Int(result.latencyMs.rounded())) ms")
        return action
    }

    private func buildDriveChatRequest(
        system: String,
        history: [String],
        observation: Observation
    ) -> InferenceChatRequest {
        let effectiveSystem: String = {
            if let custom = modelProfile?.systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines),
               !custom.isEmpty {
                return system + "\n\n" + custom
            }
            return system
        }()
        let maxSummaryCharacters = (executionMode == .accessibilityOnly)
            ? DriveSettings.maxTextOnlySummaryCharacters
            : DriveSettings.maxSummaryCharacters
        let userText = DriveModelInput.userText(
            history: history,
            observation: observation,
            maxSummaryCharacters: maxSummaryCharacters
        )

        let imageData: [Data] = (executionMode == .accessibilityOnly || observation.jpeg.isEmpty)
            ? []
            : [observation.jpeg]
        return InferenceChatRequest(
            backend: inferenceBackend,
            provider: modelProfile?.provider ?? providerName,
            modelId: model,
            messages: [
                .system(effectiveSystem),
                .user(userText, images: imageData),
            ],
            thinkingLevel: .off,
            numCtx: contextWindow,
            temperature: LocalModels.isDedicatedGroundingModel(model) ? 0.0 : 0.1,
            maxTokens: 512,
            resetSession: true,
            turn: InferenceTurnHeader.drive
        )
    }

    private func dispatchStreamEvents(
        _ events: [StreamingActionLineParser.StreamEvent],
        onAction: @escaping @MainActor (AgentAction) async -> Bool
    ) async -> Bool {
        for event in events {
            switch event {
            case .refusedChannel:
                return false
            case .actions(let batch):
                for action in batch {
                    if Task.isCancelled || interrupted() {
                        return false
                    }
                    let keepGoing = await onAction(action)
                    if !keepGoing {
                        return false
                    }
                }
            }
        }
        return true
    }

    private func updateBatchProgress(forFullReply text: String) {
        if case .success(let parsed) = ActionAdapter.parseReply(text), parsed.actions.count > 1 {
            currentBatchTotal = parsed.actions.count
            currentBatchIndex = 0
        } else {
            resetBatchProgress()
        }
    }

    private func resetBatchProgress() {
        currentBatchTotal = 0
        currentBatchIndex = 0
        panel.setBatchProgressLabel(nil)
    }

    func target(for action: AgentAction) async -> AgentTarget? {
        cachedElement = nil
        lastClickCGPoint = nil
        guard lastFrontPid != 0 else { return nil }

        switch action {
        case .clickRef(let ref, _):
            if let element = indexedElements[ref] {
                lastClickCGPoint = CGPoint(x: element.frame.midX, y: element.frame.midY)
                let target = AgentTarget(
                    role: element.role,
                    label: element.label,
                    frame: element.frame,
                    isSecure: element.isSecure
                )
                cachedElement = (target, element)
                return target
            }
            if let icon = visualIconElements[ref] {
                let point = CGPoint(x: icon.frame.midX, y: icon.frame.midY)
                lastClickCGPoint = point
                // Always perform a live AX hit-test under the visual icon center so
                // secure fields or labeled AX controls (Send/Delete/Password) are never bypassed.
                if let liveHit = await backend.element(at: point, pid: lastFrontPid),
                   FrameGuard.contains(point, in: liveHit.frame) {
                    let target = AgentTarget(
                        role: liveHit.role,
                        label: liveHit.label,
                        frame: liveHit.frame,
                        isSecure: liveHit.isSecure
                    )
                    cachedElement = (target, liveHit)
                    return target
                }
                cachedElement = nil
                return AgentTarget(
                    role: icon.role,
                    label: icon.label,
                    frame: icon.frame,
                    isSecure: false
                )
            }
            cachedElement = nil
            return nil

        case .typeRef(let ref, _, _):
            guard let element = indexedElements[ref] else {
                cachedElement = nil
                return nil
            }
            lastClickCGPoint = CGPoint(x: element.frame.midX, y: element.frame.midY)
            let target = AgentTarget(
                role: element.role,
                label: element.label,
                frame: element.frame,
                isSecure: element.isSecure
            )
            cachedElement = (target, element)
            return target

        case .click(let x, let y, let label),
             .doubleClick(let x, let y, let label),
             .rightClick(let x, let y, let label):
            guard let mapping = lastMapping else { return nil }
            let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
            let pass1Norm = CGPoint(x: x, y: y)
            let cgPoint = mapping.cgGlobalPoint(
                forNormalizedPoint: pass1Norm,
                primaryScreenHeight: primaryHeight
            )
            lastClickCGPoint = cgPoint
            if let element = await backend.element(at: cgPoint, pid: lastFrontPid),
               FrameGuard.contains(cgPoint, in: element.frame) {
                let target = AgentTarget(
                    role: element.role,
                    label: element.label,
                    frame: element.frame,
                    isSecure: element.isSecure
                )
                cachedElement = (target, element)
                return target
            }

            // Conditional 2-pass Crop-Zoom when AX hit-testing missed in vision+AX mode.
            if executionMode == .visionAndAX,
               (isVisionCapable || modelProfile?.supportsVision == true),
               !interrupted(),
               let jpeg = lastCapturedJPEG,
               !jpeg.isEmpty,
               let refinedNorm = await refineCoordinateWithCropZoom(
                   normalizedPoint: pass1Norm,
                   label: label,
                   jpegData: jpeg
               ) {
                let refinedCG = mapping.cgGlobalPoint(
                    forNormalizedPoint: refinedNorm,
                    primaryScreenHeight: primaryHeight
                )
                lastClickCGPoint = refinedCG
                if let element = await backend.element(at: refinedCG, pid: lastFrontPid),
                   FrameGuard.contains(refinedCG, in: element.frame) {
                    let target = AgentTarget(
                        role: element.role,
                        label: element.label,
                        frame: element.frame,
                        isSecure: element.isSecure
                    )
                    cachedElement = (target, element)
                    return target
                }
            }
            return nil

        case .scrollAt(_, _, let ref, let x, let y):
            if let ref, let element = indexedElements[ref] {
                lastClickCGPoint = CGPoint(x: element.frame.midX, y: element.frame.midY)
                let target = AgentTarget(
                    role: element.role,
                    label: element.label,
                    frame: element.frame,
                    isSecure: element.isSecure
                )
                cachedElement = (target, element)
                return target
            }
            if let x, let y, let mapping = lastMapping {
                let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
                lastClickCGPoint = mapping.cgGlobalPoint(
                    forNormalizedPoint: CGPoint(x: x, y: y),
                    primaryScreenHeight: primaryHeight
                )
            }
            return nil

        case .hover(let x, let y, let ref, _):
            if let ref, let element = indexedElements[ref] {
                lastClickCGPoint = CGPoint(x: element.frame.midX, y: element.frame.midY)
                let target = AgentTarget(
                    role: element.role,
                    label: element.label,
                    frame: element.frame,
                    isSecure: element.isSecure
                )
                cachedElement = (target, element)
                return target
            }
            if let mapping = lastMapping {
                let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
                let cgPoint = mapping.cgGlobalPoint(
                    forNormalizedPoint: CGPoint(x: x, y: y),
                    primaryScreenHeight: primaryHeight
                )
                lastClickCGPoint = cgPoint
                if let element = await backend.element(at: cgPoint, pid: lastFrontPid),
                   FrameGuard.contains(cgPoint, in: element.frame) {
                    let target = AgentTarget(
                        role: element.role,
                        label: element.label,
                        frame: element.frame,
                        isSecure: element.isSecure
                    )
                    cachedElement = (target, element)
                    return target
                }
            }
            return nil

        case .drag(let fromX, let fromY, _, _, _):
            if let mapping = lastMapping {
                let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
                lastClickCGPoint = mapping.cgGlobalPoint(
                    forNormalizedPoint: CGPoint(x: fromX, y: fromY),
                    primaryScreenHeight: primaryHeight
                )
            }
            return nil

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

        case .key, .scroll, .menu, .openApp, .openURL, .wait, .waitUntil, .askUser, .done:
            return nil
        }
    }

    func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool {
        if isDryRun { return false }
        let isBackgroundNative = backgroundCapability(
            pid: lastFrontPid,
            bundleID: lastFrontBundleID,
            appName: lastFrontAppName,
            for: action
        ) == .backgroundNative
        switch action {
        case .menu:
            return false
        case .doubleClick, .rightClick, .scrollAt:
            if isBackgroundNative && (lastBackgroundWindowID != nil || cachedScreenElement(for: target) != nil) {
                return false
            }
            return true
        case .drag, .hover:
            return true
        case .click, .clickRef, .type, .typeRef, .scroll:
            let matchedElement = cachedScreenElement(for: target)
            if isBackgroundNative && (lastBackgroundWindowID != nil || matchedElement != nil) {
                return false
            }
            let canSetValue = matchedElement?.canSetValue ?? false
            let canPress = matchedElement != nil
            let isBrowserApp = BackgroundDrivePolicy.isBrowser(bundleID: lastFrontBundleID)
            return DriveForeground.needs(
                action,
                hasTarget: target != nil,
                canSetValue: canSetValue,
                canPress: canPress,
                isBrowser: isBrowserApp
            )
        case .key, .openApp, .openURL, .wait, .waitUntil, .askUser, .done:
            let matchedElement = cachedScreenElement(for: target)
            let canSetValue = matchedElement?.canSetValue ?? false
            let canPress = matchedElement != nil
            return DriveForeground.needs(
                action,
                hasTarget: target != nil,
                canSetValue: canSetValue,
                canPress: canPress
            )
        }
    }

    func readBack(_ target: AgentTarget) async -> AgentTarget? {
        if cachedElement == nil && target.role == VisualElementFusion.visualIconRole {
            guard lastFrontPid != 0 else { return nil }
            let center = CGPoint(x: target.frame.midX, y: target.frame.midY)
            // Re-verify the target window still contains this icon and no secure field appeared underneath.
            if let liveFrame = await backend.focusedWindowFrame(pid: lastFrontPid),
               !liveFrame.contains(center) {
                return nil
            }
            if let liveHit = await backend.element(at: center, pid: lastFrontPid),
               FrameGuard.contains(center, in: liveHit.frame),
               liveHit.isSecure {
                return nil
            }
            return target
        }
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
        panel.setPhaseStatus(nil)
        panel.setExecutionModeBadge(executionModeBadgeText(foreground: foreground || interlockMonitor.isActive))

        if isDryRun {
            if let previewPoint = dryRunPreviewPoint(for: action, target: target) {
                ghost.show(atCGGlobalPoint: previewPoint, isDryRun: isDryRun)
            }
            print("🧪 [dry-run] Drive planned \(action.caseName): \(DriveNarration.stepText(action))")
            return .confirmed
        }

        let isMutatingAction: Bool
        switch action {
        case .click, .clickRef, .doubleClick, .rightClick, .type, .typeRef,
             .key, .scroll, .scrollAt, .menu, .drag, .hover, .openApp, .openURL:
            isMutatingAction = true
        case .wait, .waitUntil, .askUser, .done:
            isMutatingAction = false
        }

        let ownPid = ProcessInfo.processInfo.processIdentifier
        let preActionPid: pid_t = lastFrontPid > 0
            ? lastFrontPid
            : (resolveTargetApplication(ownPid: ownPid)?.processIdentifier ?? 0)
        let preTypedElement: ScreenElement?
        let preTypedValue: String?
        let willUseBackgroundAXType: Bool
        switch action {
        case .type, .typeRef:
            let element = cachedScreenElement(for: target)
            preTypedElement = element
            preTypedValue = element?.value
            willUseBackgroundAXType = !foreground && (element?.canSetValue == true)
        default:
            preTypedElement = nil
            preTypedValue = nil
            willUseBackgroundAXType = false
        }

        let baselineSignature: String?
        let baselineWindowIDs: Set<CGWindowID>
        if isMutatingAction, preActionPid > 0 {
            baselineSignature = await backend.currentAXSignature(pid: preActionPid)
            baselineWindowIDs = AXBackend.currentLayer0WindowIDs(for: preActionPid)
        } else {
            baselineSignature = nil
            baselineWindowIDs = []
        }

        let effect = await performAction(action, target: target, foreground: foreground)
        guard isMutatingAction, effect != .noop, !interrupted() else {
            return effect
        }

        recordUndoCheckpointIfReversible(
            action: action,
            pid: preActionPid,
            typedElement: preTypedElement,
            priorAXValue: preTypedValue,
            wasBackgroundAXType: willUseBackgroundAXType
        )

        let postActionPid: pid_t
        switch action {
        case .openApp, .openURL:
            postActionPid = resolveTargetApplication(ownPid: ownPid)?.processIdentifier ?? preActionPid
        default:
            postActionPid = preActionPid
        }

        if postActionPid > 0 {
            let isConfirmedType: Bool = switch action {
            case .type, .typeRef:
                effect == .confirmed
            default:
                false
            }
            if isConfirmedType {
                _ = await backend.waitUntilSettled(
                    pid: postActionPid,
                    baselineSignature: baselineSignature,
                    baselineWindowIDs: baselineWindowIDs,
                    stabilityMs: 30,
                    noChangeFastExitMs: 45,
                    maxWaitMs: 120
                )
            } else {
                _ = await backend.waitUntilSettled(
                    pid: postActionPid,
                    baselineSignature: baselineSignature,
                    baselineWindowIDs: baselineWindowIDs
                )
            }
        } else {
            switch action {
            case .openApp:
                await interruptibleSleep(seconds: Self.appLaunchSettleSeconds)
            case .openURL:
                await interruptibleSleep(seconds: Self.urlOpenSettleSeconds)
            default:
                break
            }
        }
        return effect
    }

    private func performAction(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
        if case .readOnlyGuarded = backgroundCapability(
            pid: lastFrontPid,
            bundleID: lastFrontBundleID,
            appName: lastFrontAppName,
            for: action
        ) {
            return .noop
        }
        switch action {
        case .click, .clickRef:
            if let targetLabel = target?.label, !SendGuard.mayPress(label: targetLabel) {
                return .noop
            }
            if let element = cachedScreenElement(for: target), !SendGuard.mayPress(label: element.label) {
                return .noop
            }
            if let cachedLabel = cachedElement?.element.label, !SendGuard.mayPress(label: cachedLabel) {
                return .noop
            }
            let point = lastClickCGPoint ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            if let point {
                ghost.show(atCGGlobalPoint: point, isDryRun: isDryRun)
            }
            if !foreground, let element = cachedScreenElement(for: target) {
                let axEffect = await backend.press(element)
                if axEffect != .noop {
                    return axEffect
                }
            }
            guard let point else { return .noop }
            if !foreground {
                guard let winInfo = await resolveBackgroundWindowInfo(for: action) else {
                    return .noop
                }
                let bgResult = await BackgroundInputExecutor.postClick(
                    globalCGPoint: point,
                    pid: lastFrontPid,
                    windowID: winInfo.windowID,
                    windowFrameCG: winInfo.frameCG,
                    button: .left,
                    clickCount: 1
                )
                switch bgResult {
                case .confirmed:
                    return .confirmed
                case .unverifiable:
                    return .unverifiable
                case .refused, .needsFocus:
                    return .noop
                }
            }
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                ClickActionExecutor.click(atCGGlobalPoint: point)
            }.value
            return .unverifiable

        case .doubleClick:
            if let targetLabel = target?.label, !SendGuard.mayPress(label: targetLabel) {
                return .noop
            }
            if let element = cachedScreenElement(for: target), !SendGuard.mayPress(label: element.label) {
                return .noop
            }
            if let cachedLabel = cachedElement?.element.label, !SendGuard.mayPress(label: cachedLabel) {
                return .noop
            }
            let point = lastClickCGPoint ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            if let point {
                ghost.show(atCGGlobalPoint: point, isDryRun: isDryRun)
            }
            guard let point else { return .noop }
            if !foreground {
                guard let winInfo = await resolveBackgroundWindowInfo(for: action) else {
                    return .noop
                }
                let bgResult = await BackgroundInputExecutor.postClick(
                    globalCGPoint: point,
                    pid: lastFrontPid,
                    windowID: winInfo.windowID,
                    windowFrameCG: winInfo.frameCG,
                    button: .left,
                    clickCount: 2
                )
                switch bgResult {
                case .confirmed:
                    return .confirmed
                case .unverifiable:
                    return .unverifiable
                case .refused, .needsFocus:
                    return .noop
                }
            }
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.doubleClick(atCGGlobalPoint: point)
            }.value
            return .unverifiable

        case .rightClick:
            if let targetLabel = target?.label, !SendGuard.mayPress(label: targetLabel) {
                return .noop
            }
            if let element = cachedScreenElement(for: target), !SendGuard.mayPress(label: element.label) {
                return .noop
            }
            if let cachedLabel = cachedElement?.element.label, !SendGuard.mayPress(label: cachedLabel) {
                return .noop
            }
            let point = lastClickCGPoint ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            if let point {
                ghost.show(atCGGlobalPoint: point, isDryRun: isDryRun)
            }
            guard let point else { return .noop }
            if !foreground {
                guard let winInfo = await resolveBackgroundWindowInfo(for: action) else {
                    return .noop
                }
                let bgResult = await BackgroundInputExecutor.postClick(
                    globalCGPoint: point,
                    pid: lastFrontPid,
                    windowID: winInfo.windowID,
                    windowFrameCG: winInfo.frameCG,
                    button: .right,
                    clickCount: 1
                )
                switch bgResult {
                case .confirmed:
                    return .confirmed
                case .unverifiable:
                    return .unverifiable
                case .refused, .needsFocus:
                    return .noop
                }
            }
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.rightClick(atCGGlobalPoint: point)
            }.value
            return .unverifiable

        case .typeRef(_, let text, _):
            let isBrowserApp = BackgroundDrivePolicy.isBrowser(bundleID: lastFrontBundleID)
            if !foreground, !isBrowserApp, let element = cachedScreenElement(for: target), element.canSetValue {
                return await backend.type(text, into: element)
            }
            if !foreground {
                guard let winInfo = await resolveBackgroundWindowInfo(for: action) else {
                    return .noop
                }
                if let point = lastClickCGPoint ?? target.map({ CGPoint(x: $0.frame.midX, y: $0.frame.midY) }) {
                    ghost.show(atCGGlobalPoint: point, isDryRun: isDryRun)
                    let clickResult = await BackgroundInputExecutor.postClick(
                        globalCGPoint: point,
                        pid: lastFrontPid,
                        windowID: winInfo.windowID,
                        windowFrameCG: winInfo.frameCG,
                        button: .left,
                        clickCount: 1
                    )
                    switch clickResult {
                    case .refused, .needsFocus:
                        return .noop
                    case .confirmed, .unverifiable:
                        try? await Task.sleep(nanoseconds: 80_000_000)
                    }
                }
                let bgType = await performBackgroundType(text, pid: lastFrontPid, windowID: winInfo.windowID)
                switch bgType {
                case .confirmed:
                    return .confirmed
                case .unverifiable:
                    return .unverifiable
                case .refused, .needsFocus:
                    return .noop
                }
            }
            let liveElement = cachedScreenElement(for: target)
            let liveBefore: ScreenElement? = if let liveElement {
                await backend.readBack(liveElement)
            } else {
                nil
            }
            if DriveFormTypeVerifier.alreadyMatches(liveValue: liveBefore?.value, intendedText: text) {
                return .confirmed
            }
            let liveClickPoint: CGPoint? = {
                if let frame = liveBefore?.frame, frame.width >= 4, frame.height >= 4 {
                    return CGPoint(x: frame.midX, y: frame.midY)
                }
                return lastClickCGPoint ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
            }()
            await activateTargetAppIfNeeded()
            if let point = liveClickPoint {
                ghost.show(atCGGlobalPoint: point, isDryRun: isDryRun)
                isExecutingForegroundMouseAction = true
                await Task.detached(priority: .userInitiated) {
                    ClickActionExecutor.click(atCGGlobalPoint: point)
                }.value
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
            if isBrowserApp,
               liveElement?.role == "AXTextField",
               let existing = liveBefore?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
               !existing.isEmpty {
                _ = await Task.detached(priority: .userInitiated) {
                    DriveInputExecutor.press(KeyCombo("cmd+a"))
                }.value
                try? await Task.sleep(nanoseconds: 35_000_000)
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.type(text)
            }.value
            if let liveElement, liveElement.canSetValue {
                try? await Task.sleep(nanoseconds: 55_000_000)
                var liveAfter = await backend.readBack(liveElement)
                if !DriveFormTypeVerifier.didLand(
                    beforeValue: liveBefore?.value,
                    afterValue: liveAfter?.value,
                    intendedText: text
                ) {
                    try? await Task.sleep(nanoseconds: 85_000_000)
                    liveAfter = await backend.readBack(liveElement)
                }
                return DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                    hadReadableSettableElement: liveBefore != nil || liveAfter != nil,
                    beforeValue: liveBefore?.value,
                    afterValue: liveAfter?.value,
                    intendedText: text
                )
            }
            return .unverifiable

        case .type(let text, _):
            let isBrowserApp = BackgroundDrivePolicy.isBrowser(bundleID: lastFrontBundleID)
            if !foreground, !isBrowserApp, let element = cachedScreenElement(for: target), element.canSetValue {
                return await backend.type(text, into: element)
            }
            if !foreground {
                guard let winInfo = await resolveBackgroundWindowInfo(for: action) else {
                    return .noop
                }
                let bgType = await performBackgroundType(text, pid: lastFrontPid, windowID: winInfo.windowID)
                switch bgType {
                case .confirmed:
                    return .confirmed
                case .unverifiable:
                    return .unverifiable
                case .refused, .needsFocus:
                    return .noop
                }
            }
            let liveElement = cachedScreenElement(for: target)
            let liveBefore: ScreenElement? = if let liveElement {
                await backend.readBack(liveElement)
            } else {
                nil
            }
            if DriveFormTypeVerifier.alreadyMatches(liveValue: liveBefore?.value, intendedText: text) {
                return .confirmed
            }
            await activateTargetAppIfNeeded()
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.type(text)
            }.value
            if let liveElement, liveElement.canSetValue {
                try? await Task.sleep(nanoseconds: 55_000_000)
                var liveAfter = await backend.readBack(liveElement)
                if !DriveFormTypeVerifier.didLand(
                    beforeValue: liveBefore?.value,
                    afterValue: liveAfter?.value,
                    intendedText: text
                ) {
                    try? await Task.sleep(nanoseconds: 85_000_000)
                    liveAfter = await backend.readBack(liveElement)
                }
                return DriveFormTypeVerifier.classifyForegroundTypeOutcome(
                    hadReadableSettableElement: liveBefore != nil || liveAfter != nil,
                    beforeValue: liveBefore?.value,
                    afterValue: liveAfter?.value,
                    intendedText: text
                )
            }
            return .unverifiable

        case .key(let combo):
            let keyCombo = KeyCombo(combo)
            await activateTargetAppIfNeeded()
            let pressed = await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.press(keyCombo)
            }.value
            return pressed ? .unverifiable : .noop

        case .scroll(let direction, let amount):
            let scrollPoint = lastWindowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
            if !foreground {
                guard let winInfo = await resolveBackgroundWindowInfo(for: action) else {
                    return .noop
                }
                let targetPoint = scrollPoint ?? CGPoint(x: winInfo.frameCG.midX, y: winInfo.frameCG.midY)
                let bgResult = await backend.backgroundScroll(
                    at: targetPoint,
                    pid: lastFrontPid,
                    windowID: winInfo.windowID,
                    direction: direction,
                    pages: Double(max(1, amount)) / 3.0
                )
                switch bgResult {
                case .confirmed:
                    return .confirmed
                case .unverifiable:
                    return .unverifiable
                case .refused, .needsFocus:
                    return .noop
                }
            }
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.scroll(direction, amount: amount, atCGGlobalPoint: scrollPoint)
            }.value
            return .unverifiable

        case .scrollAt(let direction, let amount, let ref, let x, let y):
            let scrollPoint = resolveScrollAtPoint(ref: ref, x: x, y: y, target: target)
            if let scrollPoint {
                ghost.show(atCGGlobalPoint: scrollPoint, isDryRun: isDryRun)
            }
            if !foreground {
                guard let winInfo = await resolveBackgroundWindowInfo(for: action) else {
                    return .noop
                }
                let targetPoint = scrollPoint ?? CGPoint(x: winInfo.frameCG.midX, y: winInfo.frameCG.midY)
                let bgResult = await backend.backgroundScroll(
                    at: targetPoint,
                    pid: lastFrontPid,
                    windowID: winInfo.windowID,
                    direction: direction,
                    pages: Double(max(1, amount)) / 3.0
                )
                switch bgResult {
                case .confirmed:
                    return .confirmed
                case .unverifiable:
                    return .unverifiable
                case .refused, .needsFocus:
                    return .noop
                }
            }
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.scroll(direction, amount: amount, atCGGlobalPoint: scrollPoint)
            }.value
            return .unverifiable

        case .menu(let path):
            let ownPid = ProcessInfo.processInfo.processIdentifier
            let pid: pid_t = lastFrontPid > 0
                ? lastFrontPid
                : (resolveTargetApplication(ownPid: ownPid)?.processIdentifier ?? 0)
            guard pid != 0 else { return .noop }
            return await backend.pressMenuItem(path: path, pid: pid)

        case .drag(let fromX, let fromY, let toX, let toY, _):
            guard let (startPoint, endPoint) = resolveDragPoints(
                fromX: fromX,
                fromY: fromY,
                toX: toX,
                toY: toY
            ) else {
                return .noop
            }
            ghost.show(atCGGlobalPoint: startPoint, isDryRun: isDryRun)
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.drag(fromCGGlobalPoint: startPoint, toCGGlobalPoint: endPoint)
            }.value
            if !interrupted() {
                ghost.show(atCGGlobalPoint: endPoint, isDryRun: isDryRun)
            }
            return interrupted() ? .noop : .unverifiable

        case .hover(let x, let y, let ref, _):
            guard let point = resolveHoverPoint(x: x, y: y, ref: ref, target: target) else {
                return .noop
            }
            ghost.show(atCGGlobalPoint: point, isDryRun: isDryRun)
            await activateTargetAppIfNeeded()
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                DriveInputExecutor.hover(atCGGlobalPoint: point)
            }.value
            return .unverifiable

        case .openApp(let name):
            let launched = LocalAppLauncher.launchApp(named: name, activates: foreground)
            if launched != nil,
               let appURL = LocalAppLauncher.resolveAppURL(for: name),
               let bundleID = Bundle(url: appURL)?.bundleIdentifier {
                preferredTargetBundleID = bundleID
            }
            return launched != nil ? .unverifiable : .noop

        case .openURL(let raw):
            guard let validURL = DriveTask.webAddress(raw) else { return .noop }
            let plan = BrowserPlan(actions: [BrowserAction(url: validURL, label: raw)], spokenSummary: "")
            let opened = BrowserActionExecutor.execute(plan, activates: foreground)
            if opened > 0 {
                if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") != nil
                    || FileManager.default.fileExists(atPath: "/Applications/Google Chrome.app") {
                    preferredTargetBundleID = "com.google.Chrome"
                } else if let probeURL = URL(string: "https://example.com"),
                          let browserURL = NSWorkspace.shared.urlForApplication(toOpen: probeURL),
                          let bundleID = Bundle(url: browserURL)?.bundleIdentifier {
                    preferredTargetBundleID = bundleID
                }
                return .unverifiable
            }
            return .noop

        case .wait(let seconds):
            await interruptibleSleep(seconds: max(0, min(seconds, 30)))
            return .confirmed

        case .waitUntil:
            return .confirmed

        case .askUser, .done:
            return .confirmed
        }
    }

    func consent(card: AgentCard) async -> ConsentAnswer? {
        guard !interrupted(), !isDismissed else { return nil }
        let ownPid = ProcessInfo.processInfo.processIdentifier
        let front = NSWorkspace.shared.frontmostApplication
        consentPreviousApp = (front?.processIdentifier != ownPid) ? front : nil

        isAsking = true
        earlyConsent = nil
        panel.beginAsking(card)

        let keyboardAnswers = await panel.confirmKeyboardAnswers()
        guard !isDismissed else {
            resolveConsent(nil)
            return nil
        }
        let spoken = DriveNarration.spokenQuestion(card, keyboardAnswers: keyboardAnswers)
        if NSWorkspace.shared.isVoiceOverEnabled {
            AgentAccessibilityAnnouncement.post(DriveNarration.voiceOverLabel(card), priority: .high)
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

        if card.kind == .foreground && (answer == .yes || answer == .alwaysForApp) {
            startForegroundInterlocks()
            panel.setExecutionModeBadge(executionModeBadgeText(foreground: true))
        }
        return answer
    }

    func announce(_ line: String, kind: AnnouncementKind) async {
        guard !isDismissed else { return }
        switch kind {
        case .step(let action):
            let text = DriveNarration.stepText(action)
            steps.begin(isDryRun ? "[dry-run] \(text)" : text)
            if currentBatchTotal > 1 {
                currentBatchIndex = min(currentBatchTotal, currentBatchIndex + 1)
                panel.setBatchProgressLabel("Batch \(currentBatchIndex)/\(currentBatchTotal)")
            } else {
                panel.setBatchProgressLabel(nil)
            }
        case .refusal:
            steps.refuse(reason: DriveNarration.refusalReason(fromLine: line))
        case .notice:
            steps.skipCurrent()
        case .end(let end):
            panel.setPhaseStatus(nil)
            panel.setBatchProgressLabel(nil)
            switch end {
            case .done, .askedUser:
                steps.finish(completed: true)
            default:
                steps.finish(completed: false)
            }
        }

        let talkKey = BuddyPushToTalkShortcut.currentShortcutOption.displayText
        let driveKey = BuddyPushToTalkShortcut.currentShortcutOption.displayText

        guard !isDismissed else { return }
        if case .end(let end) = kind {
            let endCard = DriveNarration.endCard(end, driveKey: driveKey)
            let body = (end == .interrupted && interruptedByPanicEscape) ? "Stopped (Esc twice)." : endCard.body
            panel.showEnd(title: endCard.title, body: body, steps: steps)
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
                    foreground: interlockMonitor.isActive,
                    talkKey: talkKey,
                    driveKey: driveKey
                ),
                targetCGFrame: targetCGFrame,
                screen: lastCaptureScreen
            )
        }

        guard !isDismissed, DriveNarration.delivers(kind, speakEachStep: ModelPreferences.driveSpeakEachStep) else { return }

        if NSWorkspace.shared.isVoiceOverEnabled {
            let baseVOLine = DriveNarration.voiceOverLine(line, kind: kind)
            let voLine: String
            if case .end(.interrupted) = kind, interruptedByPanicEscape {
                voLine = "stopped (Esc twice)."
            } else if isDryRun, case .step = kind {
                voLine = "Dry run: \(baseVOLine)"
            } else {
                voLine = baseVOLine
            }
            let priority: NSAccessibilityPriorityLevel = DriveNarration.priority(of: kind) == .high ? .high : .medium
            AgentAccessibilityAnnouncement.post(voLine, priority: priority)
        } else {
            if case .end(.interrupted) = kind, interruptedByTalkPress { return }
            let baseSpoken = DriveNarration.spoken(line, kind: kind)
            let spoken: String
            if case .end(.interrupted) = kind, interruptedByPanicEscape {
                spoken = "stopped (Esc twice)."
            } else if isDryRun, case .step = kind, !baseSpoken.isEmpty {
                spoken = "dry run: \(baseSpoken)"
            } else {
                spoken = baseSpoken
            }
            if !spoken.isEmpty, !isDismissed {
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

    func record(_ record: StepRecord) {}

    func currentScreenDiffHash() async -> UInt32? {
        if let lastObservedScreenHash {
            return lastObservedScreenHash
        }
        let capturedHash = await captureDisplayDiffHash()
        if let capturedHash {
            lastObservedScreenHash = capturedHash
        }
        return capturedHash
    }

    func waitForCondition(
        _ condition: WaitCondition,
        baselineHash: UInt32?,
        timeoutSeconds: Double
    ) async -> WaitConditionOutcome {
        if isDryRun {
            print("🧪 [dry-run] Drive inline wait \(condition)")
            return WaitConditionOutcome(matched: true, elapsedMs: 0, updatedAccessibilitySummary: nil)
        }

        let clampedTimeout = min(15.0, max(0.5, timeoutSeconds))
        let pollIntervalNs: UInt64 = 250_000_000
        let startTime = now()
        let deadline = startTime + clampedTimeout

        func elapsedMs() -> Int {
            max(0, Int(((now() - startTime) * 1000.0).rounded()))
        }

        switch condition {
        case .axContains(let rawNeedle), .axAbsent(let rawNeedle):
            let needle = rawNeedle.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let expectPresent: Bool
            if case .axContains = condition {
                expectPresent = true
            } else {
                expectPresent = false
            }
            guard !needle.isEmpty else {
                return WaitConditionOutcome(matched: false, elapsedMs: 0, updatedAccessibilitySummary: nil)
            }

            let ownPid = ProcessInfo.processInfo.processIdentifier
            let maxChars = (executionMode == .accessibilityOnly)
                ? DriveSettings.maxTextOnlySummaryCharacters
                : DriveSettings.maxSummaryCharacters

            while true {
                if Task.isCancelled || interrupted() {
                    return WaitConditionOutcome(matched: false, elapsedMs: elapsedMs(), updatedAccessibilitySummary: nil)
                }

                let pid = lastFrontPid > 0
                    ? lastFrontPid
                    : (resolveTargetApplication(ownPid: ownPid)?.processIdentifier ?? 0)
                if pid > 0 {
                    lastFrontPid = pid
                    async let elementsTask = backend.interactiveElements(pid: pid, budget: 0.35)
                    async let visibleTextTask = backend.visibleWindowTextSnapshot(pid: pid, budget: 0.25)
                    let (liveElements, visibleWindowText) = await (elementsTask, visibleTextTask)
                    let (indexed, refLookup) = Self.buildIndexedElements(from: liveElements)
                    let summary = ComputerUseRefFormatter.formatSummary(indexed, maxCharacters: maxChars)
                    let containsNeedle = summary.lowercased().contains(needle)
                        || visibleWindowText.lowercased().contains(needle)
                        || liveElements.contains {
                            $0.label.lowercased().contains(needle)
                                || ($0.value?.lowercased().contains(needle) ?? false)
                        }
                    let isMatch = expectPresent ? containsNeedle : !containsNeedle
                    if isMatch {
                        indexedElements = refLookup
                        visualIconElements.removeAll()
                        currentIndexedElements = indexed
                        previousIndexedElements = indexed
                        return WaitConditionOutcome(
                            matched: true,
                            elapsedMs: elapsedMs(),
                            updatedAccessibilitySummary: summary
                        )
                    }
                }

                let remaining = deadline - now()
                if remaining <= 0 || Task.isCancelled || interrupted() {
                    return WaitConditionOutcome(matched: false, elapsedMs: elapsedMs(), updatedAccessibilitySummary: nil)
                }
                let sleepNs = min(pollIntervalNs, UInt64(max(0, remaining) * 1_000_000_000))
                try? await Task.sleep(nanoseconds: sleepNs)
            }

        case .screenChanged:
            var baseline = baselineHash
            if baseline == nil {
                baseline = await currentScreenDiffHash()
            }
            guard let baseline else {
                return WaitConditionOutcome(matched: false, elapsedMs: 0, updatedAccessibilitySummary: nil)
            }

            while true {
                if Task.isCancelled || interrupted() {
                    return WaitConditionOutcome(matched: false, elapsedMs: elapsedMs(), updatedAccessibilitySummary: nil)
                }
                if let currentHash = await captureDisplayDiffHash(), currentHash != baseline {
                    lastObservedScreenHash = currentHash
                    return WaitConditionOutcome(
                        matched: true,
                        elapsedMs: elapsedMs(),
                        updatedAccessibilitySummary: nil
                    )
                }
                let remaining = deadline - now()
                if remaining <= 0 || Task.isCancelled || interrupted() {
                    return WaitConditionOutcome(matched: false, elapsedMs: elapsedMs(), updatedAccessibilitySummary: nil)
                }
                let sleepNs = min(pollIntervalNs, UInt64(max(0, remaining) * 1_000_000_000))
                try? await Task.sleep(nanoseconds: sleepNs)
            }
        }
    }

    private func captureDisplayDiffHash() async -> UInt32? {
        // Match observe()'s capture edge in vision+AX so baseline and poll hashes compare identical scales;
        // use 640px for fast diffing when running in accessibility-only mode.
        let diffLongEdge: Int? = (executionMode == .accessibilityOnly) ? 640 : maxScreenshotEdge
        if lastObservationWasSingleWindow && lastFrontPid > 0 {
            if let singleWindow = try? await BackgroundWindowCaptureCache.shared.captureSingleWindow(
                pid: lastFrontPid,
                windowID: lastBackgroundWindowID,
                maxLongEdge: diffLongEdge
            ),
               let hash = FrameDiffHash.fnv1a32(image: singleWindow.cgImage) {
                return hash
            }
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let focusAppKitPoint = lastWindowFrame.map {
            CGPoint(x: $0.midX, y: primaryHeight - $0.midY)
        }
        let capture: CompanionScreenCapture?
        if let focusAppKitPoint {
            capture = try? await CompanionScreenCaptureUtility.captureDisplayAsJPEG(
                containing: focusAppKitPoint,
                maxLongEdge: diffLongEdge
            )
        } else {
            capture = try? await CompanionScreenCaptureUtility.captureCursorScreenAsJPEG(
                maxLongEdge: diffLongEdge
            )
        }
        guard let capture, !capture.imageData.isEmpty else { return nil }
        return FrameDiffHash.fnv1a32(capture.imageData)
    }

    var trustPolicy: DriveTrustPolicy {
        ModelPreferences.driveTrustPolicy
    }

    func didTrustApp(bundleID: String?, pageHost: String?) {
        var policy = ModelPreferences.driveTrustPolicy
        policy.trust(bundleID: bundleID, pageHost: pageHost)
        ModelPreferences.driveTrustPolicy = policy
    }

    func nextDirective() async -> AgentDirective? {
        guard !pendingDirectives.isEmpty else { return nil }
        return pendingDirectives.removeFirst()
    }

    func waitWhilePaused() async {
        while isPaused && !interrupted() && !isDismissed {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                pauseContinuations.append(continuation)
            }
        }
    }

    func undoLastExecutedStep() async -> String? {
        defer {
            if !isPaused {
                panel.setPhaseStatus(nil)
            }
        }
        guard let checkpoint = undoCheckpoints.popLast() else { return nil }
        if isDryRun {
            return "Undid \(checkpoint.stepSummary) (dry-run)"
        }

        // For background AX text edits where we captured a live element + unclipped prior value,
        // select-all + delete and restore the prior value (since AX setValue often skips NSUndoManager).
        if checkpoint.wasBackgroundAXType,
           let element = checkpoint.typedElement,
           let priorValue = checkpoint.priorAXValue,
           !priorValue.hasSuffix("…"),
           let refreshed = await backend.readBack(element) {
            if refreshed.value == priorValue {
                return "Restored \(checkpoint.stepSummary)"
            }
            let focusPoint = CGPoint(x: refreshed.frame.midX, y: refreshed.frame.midY)
            await activateApplication(pid: checkpoint.pid)
            isExecutingForegroundMouseAction = true
            defer {
                interlockMonitor.resetMouseBaseline()
                isExecutingForegroundMouseAction = false
            }
            await Task.detached(priority: .userInitiated) {
                ClickActionExecutor.click(atCGGlobalPoint: focusPoint)
                usleep(80_000)
                DriveInputExecutor.press(KeyCombo("cmd+a"))
                usleep(40_000)
                DriveInputExecutor.press(KeyCombo("delete"))
            }.value
            if !priorValue.isEmpty {
                let axRestore = await backend.type(priorValue, into: refreshed)
                if axRestore == .noop {
                    await Task.detached(priority: .userInitiated) {
                        DriveInputExecutor.type(priorValue)
                    }.value
                }
            }
            return "Restored prior text for \(checkpoint.stepSummary)"
        }

        // Try background-safe Edit > Undo first when a target pid is known.
        if checkpoint.pid > 0 {
            let menuUndo = await backend.pressMenuItem(path: "Edit > Undo", pid: checkpoint.pid)
            if menuUndo != .noop {
                return "Undid \(checkpoint.stepSummary)"
            }
        }

        // Fallback: activate the target app and send Cmd+Z.
        await activateApplication(pid: checkpoint.pid)
        isExecutingForegroundMouseAction = true
        defer {
            interlockMonitor.resetMouseBaseline()
            isExecutingForegroundMouseAction = false
        }
        let pressed = await Task.detached(priority: .userInitiated) {
            DriveInputExecutor.press(KeyCombo("cmd+z"))
        }.value
        return pressed ? "Undid \(checkpoint.stepSummary) (⌘Z)" : nil
    }

    // MARK: - Helpers

    private func recordUndoCheckpointIfReversible(
        action: AgentAction,
        pid: pid_t,
        typedElement: ScreenElement?,
        priorAXValue: String?,
        wasBackgroundAXType: Bool
    ) {
        switch action {
        case .type, .typeRef, .click, .clickRef, .doubleClick, .rightClick, .key, .drag, .menu:
            let checkpoint = UndoCheckpoint(
                stepSummary: DriveNarration.stepText(action),
                pid: pid,
                typedElement: typedElement,
                priorAXValue: priorAXValue,
                wasBackgroundAXType: wasBackgroundAXType
            )
            undoCheckpoints.append(checkpoint)
            if undoCheckpoints.count > Self.maxUndoCheckpoints {
                undoCheckpoints.removeFirst(undoCheckpoints.count - Self.maxUndoCheckpoints)
            }
        case .scroll, .scrollAt, .hover, .openApp, .openURL, .wait, .waitUntil, .askUser, .done:
            break
        }
    }

    private func resolveDragPoints(
        fromX: Int,
        fromY: Int,
        toX: Int,
        toY: Int
    ) -> (start: CGPoint, end: CGPoint)? {
        guard let mapping = lastMapping else { return nil }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let start = mapping.cgGlobalPoint(
            forNormalizedPoint: CGPoint(x: fromX, y: fromY),
            primaryScreenHeight: primaryHeight
        )
        let end = mapping.cgGlobalPoint(
            forNormalizedPoint: CGPoint(x: toX, y: toY),
            primaryScreenHeight: primaryHeight
        )
        return (start, end)
    }

    private func resolveHoverPoint(
        x: Int,
        y: Int,
        ref: String?,
        target: AgentTarget?
    ) -> CGPoint? {
        if let ref, let element = indexedElements[ref] {
            return CGPoint(x: element.frame.midX, y: element.frame.midY)
        }
        if let target {
            return CGPoint(x: target.frame.midX, y: target.frame.midY)
        }
        if let lastClickCGPoint {
            return lastClickCGPoint
        }
        if let mapping = lastMapping {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
            return mapping.cgGlobalPoint(
                forNormalizedPoint: CGPoint(x: x, y: y),
                primaryScreenHeight: primaryHeight
            )
        }
        return nil
    }

    private func resolveScrollAtPoint(
        ref: String?,
        x: Int?,
        y: Int?,
        target: AgentTarget?
    ) -> CGPoint? {
        if let ref, let element = indexedElements[ref] {
            return CGPoint(x: element.frame.midX, y: element.frame.midY)
        }
        if let target {
            return CGPoint(x: target.frame.midX, y: target.frame.midY)
        }
        if let x, let y, let mapping = lastMapping {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
            return mapping.cgGlobalPoint(
                forNormalizedPoint: CGPoint(x: x, y: y),
                primaryScreenHeight: primaryHeight
            )
        }
        if let lastClickCGPoint {
            return lastClickCGPoint
        }
        return lastWindowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
    }

    private func dryRunPreviewPoint(for action: AgentAction, target: AgentTarget?) -> CGPoint? {
        switch action {
        case .click, .clickRef, .doubleClick, .rightClick, .typeRef:
            return lastClickCGPoint ?? target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        case .drag(let fromX, let fromY, let toX, let toY, _):
            return resolveDragPoints(fromX: fromX, fromY: fromY, toX: toX, toY: toY)?.start ?? lastClickCGPoint
        case .hover(let x, let y, let ref, _):
            return resolveHoverPoint(x: x, y: y, ref: ref, target: target)
        case .scroll:
            return lastWindowFrame.map { CGPoint(x: $0.midX, y: $0.midY) }
        case .scrollAt(_, _, let ref, let x, let y):
            return resolveScrollAtPoint(ref: ref, x: x, y: y, target: target)
        case .type:
            return target.map { CGPoint(x: $0.frame.midX, y: $0.frame.midY) }
        case .key, .menu, .openApp, .openURL, .wait, .waitUntil, .askUser, .done:
            return nil
        }
    }

    /// Conditional Pass-2 crop-zoom refinement for coordinate click/doubleClick/rightClick
    /// targets that missed Accessibility hit-testing. Fail-safe: returns `nil` on any failure
    /// so the caller keeps the Pass-1 coordinate.
    private func refineCoordinateWithCropZoom(
        normalizedPoint: CGPoint,
        label: String,
        jpegData: Data
    ) async -> CGPoint? {
        guard !interrupted(),
              let crop = CompanionScreenCaptureUtility.makeCropZoomJPEG(
                  from: jpegData,
                  aroundNormalizedPoint: normalizedPoint
              ) else {
            return nil
        }

        panel.setPhaseStatus("Refining target · crop-zoom…")
        defer { panel.setPhaseStatus(nil) }

        let usesNorm1000 = LocalModels.usesNormalized1000PointingCoordinates(model)
        let cropSystem: String
        if usesNorm1000 {
            cropSystem = "you are localclicky. this is a zoomed-in crop (\(crop.cropWidthInPixels)x\(crop.cropHeightInPixels) px) around a target UI element. reply with ONLY one tag: [POINT:x,y:label] where x,y are integer coordinates on a 0 to 1000 grid inside THIS zoomed crop (0,0 top-left, 1000,1000 bottom-right) marking the exact center of the target. if the target is not visible in this crop, reply [POINT:none]."
        } else {
            cropSystem = "you are localclicky. this is a zoomed-in crop (\(crop.cropWidthInPixels)x\(crop.cropHeightInPixels) px) around a target UI element. reply with ONLY one tag: [POINT:x,y:label] where x,y are integer pixel coordinates inside THIS \(crop.cropWidthInPixels)x\(crop.cropHeightInPixels) crop (0,0 top-left, x right, y down) marking the exact center of the target. if the target is not visible in this crop, reply [POINT:none]."
        }
        let cleanedLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetDescription = cleanedLabel.isEmpty ? "the target control" : "\"\(cleanedLabel)\""
        let cropUser = "Locate the exact center of \(targetDescription) in this zoomed crop."

        let request = InferenceChatRequest(
            backend: inferenceBackend,
            provider: modelProfile?.provider ?? providerName,
            modelId: model,
            messages: [
                .system(cropSystem),
                .user(cropUser, images: [crop.jpegData]),
            ],
            thinkingLevel: .off,
            numCtx: contextWindow,
            temperature: 0.0,
            maxTokens: 96,
            resetSession: true,
            turn: InferenceTurnHeader.drive
        )

        do {
            let reply: String
            let metrics: InferenceTurnMetrics
            if let openAIClient = inferenceProvider as? OpenAICompatClient {
                let result = try await openAIClient.streamChatEarlyAbort(
                    request,
                    shouldAbort: { GroundingEarlyStopParser.shouldAbortSingleTargetStream($0) }
                )
                reply = result.text
                metrics = result.metrics
            } else {
                (reply, metrics) = try await inferenceProvider.streamChat(request, onToken: { _ in })
            }
            onTurnMetrics?(metrics)
            guard !interrupted() else { return nil }
            let parsed = PointingTagParser.parse(from: reply)
            guard let rawCenter = parsed.centerInImagePixels else { return nil }

            let remapped: (pixelPoint: CGPoint, normalizedPoint: CGPoint)
            if usesNorm1000 {
                guard rawCenter.x >= 0, rawCenter.x <= 1000,
                      rawCenter.y >= 0, rawCenter.y <= 1000 else {
                    return nil
                }
                remapped = CropZoomGeometry.remapPoint(
                    cropNormalizedPoint: rawCenter,
                    cropRect: crop.cropRect,
                    fullImageSize: crop.fullImageSize
                )
            } else {
                guard rawCenter.x >= 0, rawCenter.x <= CGFloat(crop.cropWidthInPixels),
                      rawCenter.y >= 0, rawCenter.y <= CGFloat(crop.cropHeightInPixels) else {
                    return nil
                }
                remapped = CropZoomGeometry.remapPixelPoint(
                    cropPixelPoint: rawCenter,
                    cropRect: crop.cropRect,
                    fullImageSize: crop.fullImageSize
                )
            }

            print("🔍 Drive crop-zoom refined \(targetDescription): (\(Int(normalizedPoint.x)),\(Int(normalizedPoint.y))) → (\(Int(remapped.normalizedPoint.x.rounded())),\(Int(remapped.normalizedPoint.y.rounded())))")
            return remapped.normalizedPoint
        } catch {
            print("⚠️ Drive crop-zoom refinement skipped (\(error.localizedDescription)); keeping Pass-1 point.")
            return nil
        }
    }

    private func backgroundCapability(
        pid: pid_t,
        bundleID: String,
        appName: String,
        for action: AgentAction? = nil
    ) -> BackgroundDriveCapability {
        let isCanvasOrDrag: Bool
        switch action {
        case .drag, .hover:
            isCanvasOrDrag = true
        default:
            isCanvasOrDrag = false
        }
        let isElectron = pid > 0 && BackgroundWindowResolver.isElectronApplication(pid: pid)
        return BackgroundDrivePolicy.classify(
            bundleID: bundleID,
            appName: appName,
            isElectronBundle: isElectron,
            isCanvasOrDragAction: isCanvasOrDrag
        )
    }

    private func resolveBackgroundWindowInfo(for action: AgentAction) async -> (windowID: CGWindowID, frameCG: CGRect)? {
        guard lastFrontPid > 0,
              backgroundCapability(
                  pid: lastFrontPid,
                  bundleID: lastFrontBundleID,
                  appName: lastFrontAppName,
                  for: action
              ) == .backgroundNative
        else {
            return nil
        }
        if let id = lastBackgroundWindowID,
           let live = BackgroundWindowResolver.windowInfo(pid: lastFrontPid, windowID: id) {
            lastWindowFrame = live.frameCG
            return live
        }
        if let primary = await backend.primaryWindowInfo(pid: lastFrontPid) {
            lastBackgroundWindowID = primary.windowID
            lastWindowFrame = primary.frameCG
            return primary
        }
        return nil
    }

    private func performBackgroundType(
        _ text: String,
        pid: pid_t,
        windowID: CGWindowID
    ) async -> BackgroundActionResult {
        let axResult = await backend.backgroundTypeSelectedText(text, pid: pid)
        switch axResult {
        case .confirmed, .unverifiable, .refused:
            return axResult
        case .needsFocus:
            return await BackgroundInputExecutor.postUnicode(text, pid: pid, windowID: windowID)
        }
    }

    private func cachedScreenElement(for target: AgentTarget?) -> ScreenElement? {
        guard let target, let cached = cachedElement, cached.originalTarget == target else { return nil }
        return cached.element
    }

    private func activateTargetAppIfNeeded() async {
        await activateApplication(pid: lastFrontPid)
    }

    private func activateApplication(pid: pid_t) async {
        guard pid != 0,
              let app = NSRunningApplication(processIdentifier: pid),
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
        if let preferred = preferredTargetBundleID,
           let preferredApp = NSRunningApplication.runningApplications(withBundleIdentifier: preferred)
               .first(where: { !$0.isTerminated && $0.processIdentifier != ownPid }) {
            return preferredApp
        }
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
        _ = await backend.beginWebContentAccess(pid: pid, budget: 0.6)
    }

    private func endAllWebContentAccess() {
        for pid in accessBegunPids {
            _ = backend.endWebContentAccess(pid: pid)
        }
        accessBegunPids.removeAll()
    }

    private static func isBrowser(bundleIdentifier: String) -> Bool {
        BrowserPageContext.isSupportedBrowser(bundleIdentifier: bundleIdentifier)
    }

    private static func cgRect(forAppKitRect rect: CGRect, primaryHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private struct ElementMatchKey: Hashable {
        let role: String
        let label: String
        let x: Int
        let y: Int
        let width: Int
        let height: Int

        init(role: String, label: String, frame: CGRect) {
            self.role = role.trimmingCharacters(in: .whitespacesAndNewlines)
            self.label = label.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).joined(separator: " ")
            self.x = frame.origin.x.isFinite ? Int(frame.origin.x.rounded()) : 0
            self.y = frame.origin.y.isFinite ? Int(frame.origin.y.rounded()) : 0
            self.width = frame.size.width.isFinite ? Int(frame.size.width.rounded()) : 0
            self.height = frame.size.height.isFinite ? Int(frame.size.height.rounded()) : 0
        }
    }

    /// Indexes live `ScreenElement` handles into deterministic `[e1]..[eN]` refs
    /// and returns both the ordered `AXIndexedElement` list and a direct `[ref: ScreenElement]` lookup.
    private static func buildIndexedElements(
        from liveElements: [ScreenElement]
    ) -> ([AXIndexedElement], [String: ScreenElement]) {
        guard !liveElements.isEmpty else { return ([], [:]) }

        var byKey: [ElementMatchKey: ScreenElement] = [:]
        byKey.reserveCapacity(liveElements.count)
        let rawItems = liveElements.map { element in
            let key = ElementMatchKey(role: element.role, label: element.label, frame: element.frame)
            if byKey[key] == nil {
                byKey[key] = element
            }
            return (
                role: element.role,
                label: element.label,
                value: element.value,
                frame: element.frame,
                canPress: !element.canSetValue,
                canSetValue: element.canSetValue,
                isSecure: element.isSecure
            )
        }

        let indexed = ComputerUseRefFormatter.buildIndex(from: rawItems)
        var lookup: [String: ScreenElement] = [:]
        lookup.reserveCapacity(indexed.count)
        for item in indexed {
            let key = ElementMatchKey(role: item.role, label: item.label, frame: item.frame)
            if let live = byKey[key] {
                lookup[item.ref] = live
            }
        }
        return (indexed, lookup)
    }
}
