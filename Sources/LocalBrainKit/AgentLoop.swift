//
//  AgentLoop.swift
//  LocalBrainKit
//
//  Runs one model-driven "drive the mac" task from the first look to a final outcome. Every side effect
//  (screenshot, model call, Accessibility hit test, the action itself, cards, speech, the clock) goes
//  through AgentWorld, so the whole loop is tested with a fake, as MediaRunDriver is.
//
//  Per step: stop if the user took over or a cap is hit; look; ask the model; read its reply as one
//  action (two unreadable replies in a row end the run); judge it with RiskGate (refuse is spoken and
//  skipped, two in a row end the run; ask shows a card and anything but a yes ends the run); when the
//  step needs the real keys or mouse and the task did not say foreground, show a foreground card; read
//  the target again and press nothing if its label or place moved; run it. The model sees the last
//  three steps as text and the current screenshot only.
//
//  The run log never carries screen text: a record has the action's case name, flags and timings.
//

import CoreGraphics
import Foundation

/// What the run looks at each step. `frontAppName` and `frontBundleID` name the app the step would act on.
public struct Observation: Sendable {
    public let jpeg: Data
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let frontAppName: String
    public let frontBundleID: String
    /// The page's host when that app is a browser.
    public let pageHost: String?
    /// A short summary of the app's Accessibility tree, for the model.
    public let accessibilitySummary: String

    public init(jpeg: Data, pixelWidth: Int, pixelHeight: Int, frontAppName: String, frontBundleID: String,
                pageHost: String? = nil, accessibilitySummary: String = "") {
        self.jpeg = jpeg
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.frontAppName = frontAppName
        self.frontBundleID = frontBundleID
        self.pageHost = pageHost
        self.accessibilitySummary = accessibilitySummary
    }
}

/// An Accessibility element an action lands on. `frame` is in Core Graphics global points.
public struct AgentTarget: Equatable, Sendable {
    public let role: String
    public let label: String
    public let frame: CGRect
    public let isSecure: Bool

    public init(role: String, label: String, frame: CGRect, isSecure: Bool = false) {
        self.role = role
        self.label = label
        self.frame = frame
        self.isSecure = isSecure
    }
}

/// A question for the user. `text` may name the control, so it goes to the card, not into the log.
/// `reason` is the gate's fixed phrase, empty for a foreground card. `timeoutSeconds` is the setting's
/// value as it is, and infinite when the card waits until it is answered.
public struct AgentCard: Equatable, Sendable {
    public enum Kind: Equatable, Sendable { case risk, foreground }
    public let kind: Kind
    public let text: String
    public let timeoutSeconds: Double
    public let reason: String
    public let action: AgentAction
    public let appName: String
    /// The label of the element the step lands on, when it has one.
    public let targetLabel: String?
    /// True when the card may offer an "Always for App/Site" trust action.
    public let canTrustApp: Bool
    /// Display label for the trust target (e.g., `"Notes"` or `"mail.google.com"`).
    public let trustLabel: String?

    public init(
        kind: Kind,
        text: String,
        timeoutSeconds: Double,
        reason: String,
        action: AgentAction,
        appName: String,
        targetLabel: String?,
        canTrustApp: Bool = false,
        trustLabel: String? = nil
    ) {
        self.kind = kind
        self.text = text
        self.timeoutSeconds = timeoutSeconds
        self.reason = reason
        self.action = action
        self.appName = appName
        self.targetLabel = targetLabel
        self.canTrustApp = canTrustApp
        self.trustLabel = trustLabel
    }
}

/// Live user control directive processed by `AgentLoop` between turns and between batched actions.
public enum AgentDirective: Equatable, Sendable {
    case pause
    case resume
    case steer(String)
    case undoLastStep
}

/// What a line given to `announce` is, so the world can pick its priority and its wording.
public enum AnnouncementKind: Equatable, Sendable {
    /// The line for a step about to run.
    case step(AgentAction)
    /// A step the gate refused; the line starts with `AgentLoop.refusalPrefix`.
    case refusal
    /// A step skipped or an event that is not a step.
    case notice
    /// The last line of the run.
    case end(AgentRunEnd)
}

public enum AgentRunEnd: Equatable, Sendable {
    case done(String)
    case askedUser(String)
    /// The user said no to a card, or did not answer.
    case declined
    case interrupted
    case capped(CapReason)
    /// Two replies in a row held no usable action.
    case unreadable
    /// Two steps in a row were refused.
    case refused
}

public struct WaitConditionOutcome: Equatable, Sendable {
    public let matched: Bool
    public let elapsedMs: Int
    public let updatedAccessibilitySummary: String?

    public init(matched: Bool, elapsedMs: Int, updatedAccessibilitySummary: String? = nil) {
        self.matched = matched
        self.elapsedMs = elapsedMs
        self.updatedAccessibilitySummary = updatedAccessibilitySummary
    }
}

@MainActor
public protocol AgentWorld: AnyObject {
    func observe() async -> Observation
    /// One model call. `history` is the last three steps as text; the screenshot is the observation's.
    func askModel(system: String, history: [String], observation: Observation) async -> String
    /// Streaming variant of `askModel`: invokes `onAction` as complete actions arrive so the loop
    /// can execute them immediately. Returning `false` from `onAction` tells the streamer to stop
    /// executing further actions this turn. Returns the full raw reply text.
    func askModelStreaming(
        system: String,
        history: [String],
        observation: Observation,
        onAction: @escaping @MainActor (AgentAction) async -> Bool
    ) async -> String
    /// The element a click lands on (hit test at its point), or the focused field for a type. Nil when
    /// there is none, and always nil for the other actions.
    func target(for action: AgentAction) async -> AgentTarget?
    func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect
    /// The element again, nil when it is gone.
    func readBack(_ target: AgentTarget) async -> AgentTarget?
    /// Shows the card and waits. Nil is silence, which counts as no.
    func consent(card: AgentCard) async -> ConsentAnswer?
    /// Whether this step needs the real keys or mouse: key combos, drags, a click with no element.
    func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool
    /// A line for the card and the voice. Step lines may name a control or the typed words, so the
    /// world keeps those on the card; the refusal and ending lines are fixed.
    func announce(_ line: String, kind: AnnouncementKind) async
    /// True once since the last call if the user took over or pressed stop.
    func interrupted() -> Bool
    /// Seconds on a monotonic clock.
    func now() -> Double
    func record(_ record: StepRecord)
    /// Drains one queued live directive (pause, resume, steer, undo), if any.
    func nextDirective() async -> AgentDirective?
    /// Suspends while the run is paused by the user.
    func waitWhilePaused() async
    /// Undoes the most recently executed step and returns a short summary, or nil if unavailable.
    func undoLastExecutedStep() async -> String?
    /// Persists trust after the user chooses `.alwaysForApp` on a trustable consent card.
    func didTrustApp(bundleID: String?, pageHost: String?)
    /// Active per-app/per-host trust allowlist.
    var trustPolicy: DriveTrustPolicy { get }
    /// Returns a fast FNV-1a 32-bit hash of the current screen observation, if available.
    func currentScreenDiffHash() async -> UInt32?
    /// Polls locally for an inline wait predicate without burning an LLM turn.
    func waitForCondition(
        _ condition: WaitCondition,
        baselineHash: UInt32?,
        timeoutSeconds: Double
    ) async -> WaitConditionOutcome
}

public extension AgentWorld {
    func askModelStreaming(
        system: String,
        history: [String],
        observation: Observation,
        onAction: @escaping @MainActor (AgentAction) async -> Bool
    ) async -> String {
        await askModel(system: system, history: history, observation: observation)
    }
    func nextDirective() async -> AgentDirective? { nil }
    func waitWhilePaused() async {}
    func undoLastExecutedStep() async -> String? { nil }
    func didTrustApp(bundleID: String?, pageHost: String?) {}
    var trustPolicy: DriveTrustPolicy { DriveTrustPolicy() }
    func currentScreenDiffHash() async -> UInt32? { nil }
    func waitForCondition(
        _ condition: WaitCondition,
        baselineHash: UInt32?,
        timeoutSeconds: Double
    ) async -> WaitConditionOutcome {
        WaitConditionOutcome(matched: false, elapsedMs: 0, updatedAccessibilitySummary: nil)
    }
}

@MainActor
public final class AgentLoop {
    private let world: AgentWorld
    private let caps: AgentCaps
    private let model: String

    private var startedAt = 0.0
    /// Seconds spent waiting on cards; the wall clock does not count them.
    private var pausedSeconds = 0.0
    private var stepsTaken = 0
    private var recordCount = 0
    private var history: [String] = []
    private var unreadableInARow = 0
    private var refusedInARow = 0
    private var refusedChannelTurnsInARow = 0
    private var taskApp: String?
    /// Apps already acted in; the first action in any other app asks.
    private var actedApps: Set<String> = []
    /// An openApp/openURL ran: the next look says which app it led to.
    private var justOpened = false
    private var preOpenFrontAppName: String?
    private var preOpenForeground = false
    private var turnBaselineScreenHash: UInt32?
    private var loopGuard = DriveLoopGuard()
    private let runId = UUID().uuidString

    @MainActor
    private final class StreamTurnState {
        var dispatchedCount = 0
        var terminalEnd: AgentRunEnd?
        var stoppedBatch = false
        var awaitingWaitAfterUnverifiable = false
    }

    private enum StepExecutionOutcome {
        case continueBatch
        case continueOnlyForWait
        case breakBatch
        case terminal(AgentRunEnd)
    }

    private static func isWaitUntil(_ action: AgentAction) -> Bool {
        if case .waitUntil = action { return true }
        return false
    }

    /// How far a target may move between choosing it and acting on it, per edge, in points.
    static let frameToleranceInPoints: CGFloat = 8
    static let historySteps = 6
    /// The start of a refusal line; the rest is the gate's reason.
    public nonisolated static let refusalPrefix = "i won't do that: "

    public init(world: AgentWorld, caps: AgentCaps = .drive, model: String = "") {
        self.world = world
        self.caps = caps
        self.model = model
    }

    /// `foreground` is the task's own "do it in the foreground". `taskHost` is the site the task names.
    /// `systemPrompt` overrides the default `LocalPrompts.agentSystem + "\n\ntask: ..."` when non-empty.
    public func run(task: String, foreground: Bool = false, taskHost: String? = nil,
                    systemPrompt: String? = nil) async -> AgentRunEnd {
        startedAt = world.now()
        pausedSeconds = 0
        loopGuard = DriveLoopGuard()
        let trimmedPrompt = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        let system = (trimmedPrompt?.isEmpty == false ? trimmedPrompt! : LocalPrompts.agentSystem + "\n\ntask: \(task)")
        while true {
            let preTurn = await drainDirectives()
            if let end = preTurn.stopEnd { return await finish(end) }
            if let end = stopReason() { return await finish(end) }
            if stepsTaken >= caps.maxSteps { return await finish(.capped(.steps)) }
            stepsTaken += 1

            let observation = await world.observe()
            noteOpened(in: observation)
            turnBaselineScreenHash = observation.jpeg.isEmpty ? nil : await world.currentScreenDiffHash()
            let screenSignature = DriveLoopGuard.normalizeScreenSignature(observation.accessibilitySummary)
            let askedAt = world.now()
            let streamState = StreamTurnState()

            let reply = await world.askModelStreaming(
                system: system,
                history: Array(history.suffix(Self.historySteps)),
                observation: observation
            ) { [self] action in
                if streamState.terminalEnd != nil
                    || streamState.stoppedBatch
                    || streamState.dispatchedCount >= ActionAdapter.maxBatchActions {
                    return false
                }
                if streamState.awaitingWaitAfterUnverifiable {
                    guard Self.isWaitUntil(action) else {
                        streamState.stoppedBatch = true
                        return false
                    }
                    streamState.awaitingWaitAfterUnverifiable = false
                }
                let actionIndex = streamState.dispatchedCount
                streamState.dispatchedCount += 1
                let stepModelMillis = actionIndex == 0 ? Int((self.world.now() - askedAt) * 1000) : 0
                let outcome = await self.executeParsedAction(
                    action,
                    batchIndex: actionIndex,
                    isBatch: actionIndex > 0,
                    extraActionsCount: 0,
                    stepModelMillis: stepModelMillis,
                    checkDirectivesBeforeStep: true,
                    nextActionIsWait: false,
                    allowWaitAfterUnverifiable: true,
                    task: task,
                    foreground: foreground,
                    taskHost: taskHost,
                    observation: observation,
                    screenSignature: screenSignature
                )
                switch outcome {
                case .continueBatch:
                    return true
                case .continueOnlyForWait:
                    streamState.awaitingWaitAfterUnverifiable = true
                    return true
                case .breakBatch:
                    streamState.stoppedBatch = true
                    return false
                case .terminal(let end):
                    streamState.terminalEnd = end
                    return false
                }
            }

            if let end = streamState.terminalEnd {
                return await finish(end)
            }
            if streamState.dispatchedCount > 0 {
                unreadableInARow = 0
                if case .failure(let parseError) = ActionAdapter.parseReply(reply) {
                    switch parseError {
                    case .refusedChannel(let word):
                        refusedChannelTurnsInARow += 1
                        let reason = "'\(word)' is not allowed."
                        await world.announce(Self.refusalPrefix + reason, kind: .refusal)
                        log(step: "refused_channel", verdict: "refuse", outcome: "refused", modelMillis: 0)
                        history.append(parseError.modelFeedback)
                        if refusedChannelTurnsInARow >= 2 { return await finish(.refused) }
                    default:
                        refusedChannelTurnsInARow = 0
                        if !streamState.stoppedBatch {
                            history.append(parseError.modelFeedback)
                        }
                    }
                } else {
                    refusedChannelTurnsInARow = 0
                }
                continue
            }

            let modelMillis = Int((world.now() - askedAt) * 1000)
            let postModel = await drainDirectives()
            if let end = postModel.stopEnd { return await finish(end) }
            if let end = stopReason() { return await finish(end) }
            if postModel.shouldBreakBatch { continue }

            let parsed: ParsedReply
            switch ActionAdapter.parseReply(reply) {
            case .failure(.refusedChannel(let word)):
                refusedChannelTurnsInARow += 1
                let reason = "'\(word)' is not allowed."
                await world.announce(Self.refusalPrefix + reason, kind: .refusal)
                log(step: "refused_channel", verdict: "refuse", outcome: "refused", modelMillis: modelMillis)
                history.append(ParseError.refusedChannel(word).modelFeedback)
                if refusedChannelTurnsInARow >= 2 { return await finish(.refused) }
                continue
            case .failure(let parseError):
                refusedChannelTurnsInARow = 0
                unreadableInARow += 1
                log(step: "unreadable", outcome: "unreadable", modelMillis: modelMillis)
                history.append(parseError.modelFeedback)
                if unreadableInARow >= 2 { return await finish(.unreadable) }
                continue
            case .success(let reply):
                refusedChannelTurnsInARow = 0
                unreadableInARow = 0
                parsed = reply
            }

            let isBatch = parsed.actions.count > 1
            if turnBaselineScreenHash == nil,
               parsed.actions.contains(where: {
                   if case .waitUntil(.screenChanged, _) = $0 { return true }
                   return false
               }) {
                turnBaselineScreenHash = await world.currentScreenDiffHash()
            }

            batchLoop: for (batchIndex, action) in parsed.actions.enumerated() {
                let nextActionIsWait = (batchIndex + 1 < parsed.actions.count)
                    && Self.isWaitUntil(parsed.actions[batchIndex + 1])
                let outcome = await executeParsedAction(
                    action,
                    batchIndex: batchIndex,
                    isBatch: isBatch,
                    extraActionsCount: parsed.extraActionsCount,
                    stepModelMillis: batchIndex == 0 ? modelMillis : 0,
                    checkDirectivesBeforeStep: batchIndex > 0,
                    nextActionIsWait: nextActionIsWait,
                    allowWaitAfterUnverifiable: false,
                    task: task,
                    foreground: foreground,
                    taskHost: taskHost,
                    observation: observation,
                    screenSignature: screenSignature
                )
                switch outcome {
                case .continueBatch:
                    continue
                case .continueOnlyForWait, .breakBatch:
                    break batchLoop
                case .terminal(let end):
                    return await finish(end)
                }
            }
        }
    }

    // MARK: - Steps

    private func executeParsedAction(
        _ action: AgentAction,
        batchIndex: Int,
        isBatch: Bool,
        extraActionsCount: Int,
        stepModelMillis: Int,
        checkDirectivesBeforeStep: Bool,
        nextActionIsWait: Bool = false,
        allowWaitAfterUnverifiable: Bool = false,
        task: String,
        foreground: Bool,
        taskHost: String?,
        observation: Observation,
        screenSignature: String
    ) async -> StepExecutionOutcome {
        if checkDirectivesBeforeStep {
            let midBatch = await drainDirectives()
            if let end = midBatch.stopEnd { return .terminal(end) }
            if let end = stopReason() { return .terminal(end) }
            if midBatch.shouldBreakBatch { return .breakBatch }
        }

        let summary = Self.summary(of: action)

        let hasTarget: Bool
        let requiresResolvedTarget: Bool
        switch action {
        case .click, .doubleClick, .rightClick, .type:
            hasTarget = true
            requiresResolvedTarget = false
        case .clickRef, .typeRef:
            hasTarget = true
            requiresResolvedTarget = batchIndex > 0
        case .scrollAt(_, _, let ref, _, _), .hover(_, _, let ref, _):
            hasTarget = ref != nil
            requiresResolvedTarget = false
        default:
            hasTarget = false
            requiresResolvedTarget = false
        }
        let target = hasTarget ? await world.target(for: action) : nil
        if requiresResolvedTarget && target == nil {
            history.append("\(summary) -> skipped (target ref unavailable in batch)")
            return .breakBatch
        }

        let context = StepContext(
            taskText: task, taskApp: taskApp, frontAppName: observation.frontAppName,
            frontBundleID: observation.frontBundleID, targetRole: target?.role, targetLabel: target?.label,
            targetIsSecureField: target?.isSecure ?? false, pageHost: observation.pageHost, taskHost: taskHost,
            isFirstActionInApp: !actedApps.contains(Self.appKey(observation)))

        var consent: ConsentRecord?
        let verdict = RiskGate.judge(action, context)
        switch verdict {
        case .refuse(let reason):
            refusedInARow += 1
            await world.announce(Self.refusalPrefix + reason, kind: .refusal)
            log(step: action.caseName, action: action, verdict: "refuse", outcome: "refused", modelMillis: stepModelMillis)
            history.append("\(summary) -> refused. \(reason)")
            if refusedInARow >= 2 { return .terminal(.refused) }
            return .breakBatch
        case .ask(let reason):
            refusedInARow = 0
            let canTrust = DriveTrustPolicy.mayTrust(verdict: .ask(reason), action: action, context: context)
            if canTrust && world.trustPolicy.isTrusted(bundleID: observation.frontBundleID, pageHost: observation.pageHost) {
                consent = ConsentRecord(shown: false, answer: "trusted", millis: 0)
            } else {
                let trustLabel = canTrust ? Self.trustLabel(for: observation) : nil
                let (answer, record) = await ask(
                    .risk,
                    "\(reason) \(summary). yes or no?",
                    reason: reason,
                    action: action,
                    observation: observation,
                    target: target,
                    canTrustApp: canTrust,
                    trustLabel: trustLabel
                )
                consent = record
                if answer == .alwaysForApp {
                    if canTrust {
                        world.didTrustApp(bundleID: observation.frontBundleID, pageHost: observation.pageHost)
                    }
                } else if answer != .yes {
                    log(step: action.caseName, action: action, verdict: "ask", consent: consent, outcome: "declined",
                        modelMillis: stepModelMillis)
                    return .terminal(.declined)
                }
            }
        case .allow:
            refusedInARow = 0
        }

        // done and ask_user end the run; they only reach here as allowed.
        switch action {
        case .done(let text):
            log(step: action.caseName, action: action, verdict: "allow", outcome: "done", modelMillis: stepModelMillis)
            return .terminal(.done(text))
        case .askUser(let question):
            log(step: action.caseName, action: action, verdict: "allow", outcome: "askedUser", modelMillis: stepModelMillis)
            return .terminal(.askedUser(question))
        case .waitUntil(let condition, let timeoutSeconds):
            if case .screenChanged = condition, turnBaselineScreenHash == nil {
                turnBaselineScreenHash = await world.currentScreenDiffHash()
            }
            await world.announce(summary, kind: .step(action))
            let outcome = await world.waitForCondition(
                condition,
                baselineHash: turnBaselineScreenHash,
                timeoutSeconds: timeoutSeconds
            )
            if world.interrupted() {
                return .terminal(.interrupted)
            }
            if let end = stopReason() {
                return .terminal(end)
            }
            log(
                step: action.caseName,
                action: action,
                verdict: Self.name(verdict),
                effect: outcome.matched ? .confirmed : .noop,
                consent: consent,
                foreground: false,
                outcome: outcome.matched ? "confirmed" : "timed_out",
                modelMillis: stepModelMillis
            )
            history.append(Self.waitConditionHistoryLine(condition: condition, outcome: outcome))
            if outcome.matched {
                turnBaselineScreenHash = await world.currentScreenDiffHash()
                return .continueBatch
            }
            _ = loopGuard.record(action: action, screenSignature: screenSignature, effect: .noop)
            return .breakBatch
        default: break
        }

        var useForeground = foreground
        if !foreground && world.needsForeground(action, target: target) {
            let canTrustFg = DriveTrustPolicy.mayTrustForeground(
                bundleID: observation.frontBundleID,
                pageHost: observation.pageHost
            )
            if canTrustFg && world.trustPolicy.isTrusted(
                bundleID: observation.frontBundleID,
                pageHost: observation.pageHost
            ) {
                useForeground = true
            } else {
                let trustLabel = canTrustFg ? Self.trustLabel(for: observation) : nil
                let (answer, record) = await ask(
                    .foreground,
                    "this step needs the real keys or mouse in \(observation.frontAppName): \(summary). bring it to the front? yes or no.",
                    reason: "",
                    action: action,
                    observation: observation,
                    target: target,
                    canTrustApp: canTrustFg,
                    trustLabel: trustLabel
                )
                consent = record
                if answer == .alwaysForApp {
                    if canTrustFg {
                        world.didTrustApp(bundleID: observation.frontBundleID, pageHost: observation.pageHost)
                    }
                } else if answer != .yes {
                    log(step: action.caseName, action: action, verdict: Self.name(verdict), consent: consent,
                        outcome: "declined", modelMillis: stepModelMillis)
                    return .terminal(.declined)
                }
                useForeground = true
            }
        }
        // A card can wait for the whole consent window; the user may have taken over meanwhile.
        if let end = stopReason() { return .terminal(end) }

        if let target, !(await targetUnchanged(target)) {
            await world.announce("the screen changed before i acted, so i skipped that step. nothing was done.",
                                 kind: .notice)
            log(step: action.caseName, action: action, verdict: Self.name(verdict), consent: consent,
                foreground: useForeground, outcome: "targetChanged", modelMillis: stepModelMillis)
            history.append("\(summary) -> the target changed, nothing was done.")
            return .breakBatch
        }

        if turnBaselineScreenHash == nil {
            turnBaselineScreenHash = await world.currentScreenDiffHash()
        }
        await world.announce(summary, kind: .step(action))
        let effect = await world.execute(action, target: target, foreground: useForeground)
        switch action {
        case .openApp, .openURL:
            justOpened = true
            preOpenFrontAppName = observation.frontAppName
            preOpenForeground = useForeground
        case .click, .clickRef, .doubleClick, .rightClick, .type, .typeRef, .key, .scroll, .scrollAt, .menu, .drag:
            actedApps.insert(Self.appKey(observation))
        default: break
        }

        let outcome: String
        if isBatch {
            outcome = "executed.batch"
        } else if extraActionsCount > 0 {
            outcome = "executed.firstOfMany"
        } else {
            outcome = "executed"
        }
        log(step: action.caseName, action: action, verdict: Self.name(verdict), effect: effect, consent: consent,
            foreground: useForeground, outcome: outcome, modelMillis: stepModelMillis)

        let intervention = loopGuard.record(action: action, screenSignature: screenSignature, effect: effect)
        var historyLine = "\(summary) -> \(effect.rawValue)"
        switch intervention {
        case .none:
            break
        case .hint(let msg), .stop(let msg):
            historyLine += " [hint: \(msg)]"
        }
        history.append(historyLine)

        if effect == .confirmed {
            return .continueBatch
        }
        if effect == .unverifiable {
            if nextActionIsWait {
                return .continueBatch
            }
            if allowWaitAfterUnverifiable {
                return .continueOnlyForWait
            }
        }
        return .breakBatch
    }

    private struct DirectiveDrainResult {
        var shouldBreakBatch = false
        var stopEnd: AgentRunEnd?
    }

    private func waitWhilePausedTrackingClock() async {
        let waitStartedAt = world.now()
        await world.waitWhilePaused()
        let waited = world.now() - waitStartedAt
        if waited > 0 { pausedSeconds += waited }
    }

    private func drainDirectives() async -> DirectiveDrainResult {
        var result = DirectiveDrainResult()
        await waitWhilePausedTrackingClock()
        if let end = stopReason() {
            result.stopEnd = end
            return result
        }
        while let directive = await world.nextDirective() {
            switch directive {
            case .pause:
                await waitWhilePausedTrackingClock()
                if let end = stopReason() {
                    result.stopEnd = end
                    return result
                }
            case .resume:
                break
            case .steer(let rawText):
                let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                history.append("USER STEERED MID-RUN: \(text)")
                await world.announce("steering: \(text)", kind: .notice)
                result.shouldBreakBatch = true
            case .undoLastStep:
                if let summary = await world.undoLastExecutedStep() {
                    history.append("USER UNDID LAST STEP: \(summary)")
                    await world.announce("undid last step.", kind: .notice)
                } else {
                    history.append("USER UNDID LAST STEP: nothing to undo")
                    await world.announce("nothing to undo.", kind: .notice)
                }
                result.shouldBreakBatch = true
            }
            if let end = stopReason() {
                result.stopEnd = end
                return result
            }
        }
        await waitWhilePausedTrackingClock()
        if let end = stopReason() {
            result.stopEnd = end
        }
        return result
    }

    private func ask(_ kind: AgentCard.Kind, _ text: String, reason: String, action: AgentAction,
                     observation: Observation, target: AgentTarget?,
                     canTrustApp: Bool = false, trustLabel: String? = nil) async -> (ConsentAnswer?, ConsentRecord) {
        let askedAt = world.now()
        let answer = await world.consent(card: AgentCard(
            kind: kind, text: text, timeoutSeconds: caps.consentTimeoutSeconds, reason: reason, action: action,
            appName: observation.frontAppName, targetLabel: target?.label,
            canTrustApp: canTrustApp, trustLabel: trustLabel))
        pausedSeconds += world.now() - askedAt
        let name: String
        switch answer {
        case .yes: name = "yes"
        case .alwaysForApp: name = "alwaysForApp"
        case .no: name = "no"
        case nil: name = "timeout"
        }
        return (answer, ConsentRecord(shown: true, answer: name, millis: Int((world.now() - askedAt) * 1000)))
    }

    private static func trustLabel(for observation: Observation) -> String? {
        if let host = observation.pageHost?.trimmingCharacters(in: .whitespacesAndNewlines), !host.isEmpty {
            return host
        }
        let app = observation.frontAppName.trimmingCharacters(in: .whitespacesAndNewlines)
        return app.isEmpty ? nil : app
    }

    /// The same element still: same label, every edge within the tolerance.
    private func targetUnchanged(_ target: AgentTarget) async -> Bool {
        guard let now = await world.readBack(target), now.label == target.label else { return false }
        let a = target.frame, b = now.frame, limit = Self.frameToleranceInPoints
        return abs(a.minX - b.minX) <= limit && abs(a.maxX - b.maxX) <= limit
            && abs(a.minY - b.minY) <= limit && abs(a.maxY - b.maxY) <= limit
    }

    private func stopReason() -> AgentRunEnd? {
        if world.interrupted() { return .interrupted }
        return world.now() - startedAt - pausedSeconds >= caps.wallClockSeconds ? .capped(.time) : nil
    }

    /// The app an openApp/openURL led to becomes the task app, and counts as already acted in: the user
    /// said yes to opening it.
    private func noteOpened(in observation: Observation) {
        guard justOpened else { return }
        justOpened = false
        let previousApp = preOpenFrontAppName
        let openedInForeground = preOpenForeground
        preOpenFrontAppName = nil
        preOpenForeground = false
        guard openedInForeground || observation.frontAppName != previousApp else { return }
        if taskApp == nil { taskApp = observation.frontAppName }
        actedApps.insert(Self.appKey(observation))
    }

    private func finish(_ end: AgentRunEnd) async -> AgentRunEnd {
        await world.announce(Self.line(for: end), kind: .end(end))
        log(step: "end", outcome: Self.name(end))
        return end
    }

    private func log(step: String, action: AgentAction? = nil, verdict: String? = nil, effect: ActionEffect? = nil,
                     consent: ConsentRecord? = nil, foreground: Bool? = nil, outcome: String, modelMillis: Int? = nil) {
        recordCount += 1
        world.record(StepRecord(runId: runId, task: "drive", index: recordCount, step: step, effect: effect,
                                consent: consent, millisSinceStart: Int((world.now() - startedAt) * 1000),
                                outcome: outcome, model: model.isEmpty ? nil : model, action: action?.caseName,
                                verdict: verdict, foreground: foreground, modelMillis: modelMillis))
    }

    // MARK: - Words

    private static func appKey(_ observation: Observation) -> String {
        observation.frontBundleID.isEmpty ? observation.frontAppName.lowercased() : observation.frontBundleID.lowercased()
    }

    private static func name(_ verdict: RiskVerdict) -> String {
        switch verdict {
        case .refuse: return "refuse"
        case .ask: return "ask"
        case .allow: return "allow"
        }
    }

    private static func name(_ end: AgentRunEnd) -> String {
        switch end {
        case .done: return "done"
        case .askedUser: return "askedUser"
        case .declined: return "declined"
        case .interrupted: return "interrupted"
        case .capped(let reason): return "capped.\(reason)"
        case .unreadable: return "unreadable"
        case .refused: return "refused"
        }
    }

    /// What is spoken when a run ends. Fixed lines, except the model's own summary or question.
    nonisolated static func line(for end: AgentRunEnd) -> String {
        switch end {
        case .done(let summary): return summary.isEmpty ? "done." : summary
        case .askedUser(let question): return question
        case .declined: return "okay, i stopped."
        case .interrupted: return "stopped."
        case .capped(.steps): return "that took too many steps, so i stopped."
        case .capped(.time): return "that took too long, so i stopped."
        case .unreadable: return "i couldn't read the model's answer twice, so i stopped."
        case .refused: return "two steps in a row were not allowed, so i stopped."
        }
    }

    /// One action as a short line for the card, the voice and the model's history.
    static func summary(of action: AgentAction) -> String {
        switch action {
        case .click(let x, let y, let label): return label.isEmpty ? "click at \(x),\(y)" : "click \(label) at \(x),\(y)"
        case .doubleClick(let x, let y, let label): return label.isEmpty ? "double-click at \(x),\(y)" : "double-click \(label) at \(x),\(y)"
        case .rightClick(let x, let y, let label): return label.isEmpty ? "right-click at \(x),\(y)" : "right-click \(label) at \(x),\(y)"
        case .clickRef(let ref, let label): return label.isEmpty ? "click [\(ref)]" : "click \(label) [\(ref)]"
        case .type(let text, let into): return "type \"\(text)\"" + (into.map { " into \($0)" } ?? "")
        case .typeRef(let ref, let text, let into): return "type \"\(text)\"" + (into.map { " into \($0)" } ?? "") + " [\(ref)]"
        case .key(let combo): return "press \(combo)"
        case .scroll(let direction, let amount): return "scroll \(direction.rawValue) \(amount)"
        case .scrollAt(let direction, let amount, let ref, let x, let y):
            if let ref { return "scroll \(direction.rawValue) \(amount) at [\(ref)]" }
            if let x, let y { return "scroll \(direction.rawValue) \(amount) at \(x),\(y)" }
            return "scroll \(direction.rawValue) \(amount)"
        case .menu(let path): return "menu \(path)"
        case .drag(let fx, let fy, let tx, let ty, let label):
            return label.isEmpty ? "drag \(fx),\(fy) to \(tx),\(ty)" : "drag \(label) from \(fx),\(fy) to \(tx),\(ty)"
        case .hover(let x, let y, let ref, let label):
            if let ref { return label.isEmpty ? "hover [\(ref)]" : "hover \(label) [\(ref)]" }
            return label.isEmpty ? "hover at \(x),\(y)" : "hover \(label) at \(x),\(y)"
        case .openApp(let name): return "open \(name)"
        case .openURL(let url): return "open \(url)"
        case .wait(let seconds): return "wait \(seconds) seconds"
        case .waitUntil(let condition, let timeoutSeconds):
            switch condition {
            case .axContains(let text): return "wait until \"\(text)\" appears (\(Int(timeoutSeconds.rounded()))s)"
            case .axAbsent(let text): return "wait until \"\(text)\" disappears (\(Int(timeoutSeconds.rounded()))s)"
            case .screenChanged: return "wait for screen change (\(Int(timeoutSeconds.rounded()))s)"
            }
        case .askUser(let question): return "ask: \(question)"
        case .done(let text): return "done: \(text)"
        }
    }

    private static func waitConditionHistoryLine(
        condition: WaitCondition,
        outcome: WaitConditionOutcome
    ) -> String {
        let verb: String
        switch condition {
        case .axContains(let text): verb = "wait_ax_contains \"\(text)\""
        case .axAbsent(let text): verb = "wait_ax_absent \"\(text)\""
        case .screenChanged: verb = "wait_screen_changed"
        }
        let status = outcome.matched
            ? "matched (\(outcome.elapsedMs)ms)"
            : "timed out (\(outcome.elapsedMs)ms)"
        return "\(verb) -> \(status)"
    }
}
