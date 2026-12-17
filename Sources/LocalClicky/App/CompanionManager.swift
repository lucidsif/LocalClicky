//
//  CompanionManager.swift
//  LocalClicky
//
//  Central state manager for the companion voice mode — the fully-local
//  rebuild. Owns the push-to-talk pipeline (dictation manager + global shortcut
//  monitor + overlay) and runs the answer pipeline across our local engines
//  (Studio Broker, T3 Pi, T3 Maple):
//
//    push-to-talk → Apple on-device speech-to-text → screenshot → local vision
//    model → spoken answer (Piper / AVSpeechSynthesizer) + a
//    [POINT:x,y] tag that flies the blue cursor to the right UI element.
//
//  Nothing in this file ever calls an unconfigured cloud service — all
//  inference routes through Studio Broker (loopback), T3 Pi, or T3 Maple.
//

import ClickyChromeKit
import LocalVoiceKit
import AppKit
import AVFoundation
import Combine
import Foundation
import LocalBrainKit
import LocalClickyActions
import ScreenCaptureKit
import Speech
import SwiftUI

enum CompanionVoiceState {
    case idle
    case listening
    case processing
    case responding
}

struct RecentTurnSummary: Identifiable, Equatable {
    let id: UUID
    let timestamp: Date
    let label: String
    let backend: InferenceBackend
    let modelId: String
    let ttftMs: Double?
    let totalMs: Double
    let tokensPerSecond: Double?
    let succeeded: Bool

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        label: String,
        backend: InferenceBackend,
        modelId: String,
        ttftMs: Double?,
        totalMs: Double,
        tokensPerSecond: Double?,
        succeeded: Bool
    ) {
        self.id = id
        self.timestamp = timestamp
        self.label = label
        self.backend = backend
        self.modelId = modelId
        self.ttftMs = ttftMs
        self.totalMs = totalMs
        self.tokensPerSecond = tokensPerSecond
        self.succeeded = succeeded
    }
}

struct LastPointingDiagnostic: Equatable, Sendable {
    let timestamp: Date
    let modelId: String
    let rawTagExcerpt: String
    let modelPointPx: CGPoint?
    let snappedPointPx: CGPoint?
    let snapKind: String
    let matchedLabel: String?
    let displaySummary: String
    let succeeded: Bool

    init(
        timestamp: Date = Date(),
        modelId: String,
        rawTagExcerpt: String,
        modelPointPx: CGPoint?,
        snappedPointPx: CGPoint?,
        snapKind: String,
        matchedLabel: String?,
        displaySummary: String,
        succeeded: Bool
    ) {
        self.timestamp = timestamp
        self.modelId = modelId
        self.rawTagExcerpt = rawTagExcerpt
        self.modelPointPx = modelPointPx
        self.snappedPointPx = snappedPointPx
        self.snapKind = snapKind
        self.matchedLabel = matchedLabel
        self.displaySummary = displaySummary
        self.succeeded = succeeded
    }
}

@MainActor
final class CompanionManager: ObservableObject {
    @Published private(set) var voiceState: CompanionVoiceState = .idle {
        didSet {
            if voiceState != .processing && liveActivityStatus != nil {
                liveActivityStatus = nil
            }
            syncChatHistoryNotchStatus()
        }
    }
    /// Live turn activity status shown beside the spinning blue cursor and in
    /// the menu-bar panel header during `.processing` (page read, screen read,
    /// web search, thinking, sketching, visual stage). Cleared automatically
    /// when speech/responding begins or the turn returns to listening/idle.
    @Published private(set) var liveActivityStatus: TurnActivityStatus? {
        didSet {
            syncChatHistoryNotchStatus()
        }
    }
    @Published private(set) var lastTranscript: String?
    @Published private(set) var currentAudioPowerLevel: CGFloat = 0
    @Published private(set) var hasAccessibilityPermission = false
    @Published private(set) var hasScreenRecordingPermission = false
    @Published private(set) var hasMicrophonePermission = false

    /// Screen location (global AppKit coords) of a detected UI element the buddy
    /// should fly to and point at. Parsed from the local model's response;
    /// observed by BlueCursorView to trigger the flight animation.
    @Published var detectedElementScreenLocation: CGPoint?
    /// The display frame (global AppKit coords) of the screen the detected
    /// element is on, so BlueCursorView knows which overlay should animate.
    @Published var detectedElementDisplayFrame: CGRect?
    /// Custom speech bubble text for the pointing animation. When set,
    /// BlueCursorView uses this instead of a random pointer phrase.
    @Published var detectedElementBubbleText: String?

    // MARK: - Blue side-text (cursor-adjacent text, independent of pointing)

    /// Text shown in the blue bubble beside the cursor *without* flying anywhere.
    /// This is the channel for the first-run intro, the screen-aware joke, and
    /// "give me X in text" answers. nil means hidden. BlueCursorView observes
    /// it and renders it next to the cursor.
    @Published var companionSideText: String?
    @Published var companionSideTextOpacity: Double = 0.0
    /// Cancels an in-progress side-text streamer (so a new one, or push-to-talk,
    /// doesn't race a half-finished message).
    private var sideTextStreamTask: Task<Void, Never>?

    /// Provider + first-token latency for the most recent response, shown as a
    /// small badge near the cursor ("studio · 0.6s · 41 tok/s"). Cleared when the
    /// next push-to-talk begins.
    @Published private(set) var lastResponseLatencyDescription: String?

    /// "Let Clicky draw (beta)": when on, a turn that asks to circle, outline,
    /// underline, highlight or mark something goes to the shape route. Off by
    /// default; with it off, routing is exactly what it was.
    @Published private(set) var drawingEnabled: Bool = ModelPreferences.drawingEnabled

    /// Spoken & response language preference (`auto`, `english`, or `bengali`).
    /// Persisted to UserDefaults; changing it reloads optional local voices and
    /// swaps the on-device speech-to-text provider cleanly.
    @Published var spokenLanguageMode: SpokenLanguageMode = ModelPreferences.spokenLanguageMode {
        didSet {
            guard spokenLanguageMode != oldValue else { return }
            ModelPreferences.spokenLanguageMode = spokenLanguageMode
            refreshVoiceEngines()
        }
    }
    @Published var voiceSTTPreference: VoiceSTTPreference = ModelPreferences.voiceSTTPreference
    @Published var voiceTTSPreference: VoiceTTSPreference = ModelPreferences.voiceTTSPreference
    @Published var speechServerURL: String = ModelPreferences.speechServerURL
    @Published var dictationTriggerMode: DictationTriggerMode = ModelPreferences.dictationTriggerMode
    @Published private(set) var isSpeechServerHealthy: Bool = false
    @Published private(set) var voiceEngineRevision: Int = 0
    private var speechServerHealthGeneration: Int = 0

    // MARK: - Continuous Live Companion (Hands-Free Voice + Screen Watching)

    @Published var liveCompanionShortcut: BuddyPushToTalkShortcut.ShortcutOption = ModelPreferences.liveCompanionShortcut
    @Published var liveCompanionWatchScreen: Bool = ModelPreferences.liveCompanionWatchScreen
    @Published var fullDuplexVoiceBargeIn: Bool = ModelPreferences.fullDuplexVoiceBargeIn {
        didSet {
            guard fullDuplexVoiceBargeIn != oldValue else { return }
            ModelPreferences.fullDuplexVoiceBargeIn = fullDuplexVoiceBargeIn
            liveCompanionOverlayModel.isFullDuplex = fullDuplexVoiceBargeIn
        }
    }
    @Published private(set) var isLiveCompanionActive: Bool = false {
        didSet {
            syncChatHistoryNotchStatus()
        }
    }
    @Published private(set) var liveCompanionCallsUsed: Int = 0
    let liveCompanionOverlayModel = LiveCompanionOverlayModel()
    private let liveCompanionOverlayController = LiveCompanionOverlayWindowController()
    private var liveCompanionEchoGate = LiveCompanionEchoGate()
    private var lastLiveCompanionUtterance: String?
    private var liveCompanionTurnTask: Task<Void, Never>?
    private var foregroundDuringDriveTask: Task<Void, Never>?
    private var liveCompanionBargeInTask: Task<Void, Never>?
    private var liveCompanionBargeInActiveForUtterance: Bool = false
    private var liveCompanionLevelCancellable: AnyCancellable?
    private var liveCompanionSpeechDrainTask: Task<Void, Never>?

    // MARK: - Top-Center Chat History Notch HUD

    @Published var showChatHistoryNotch: Bool = ModelPreferences.showChatHistoryNotch {
        didSet {
            guard showChatHistoryNotch != oldValue else { return }
            ModelPreferences.showChatHistoryNotch = showChatHistoryNotch
            updateChatHistoryNotchVisibility()
        }
    }
    @Published var speakTextChatReplies: Bool = ModelPreferences.speakTextChatReplies {
        didSet {
            guard speakTextChatReplies != oldValue else { return }
            ModelPreferences.speakTextChatReplies = speakTextChatReplies
            chatHistoryNotchModel.speakTypedReplies = speakTextChatReplies
        }
    }
    let chatHistoryNotchModel = ChatHistoryNotchModel()
    private let chatHistoryNotchController = ChatHistoryNotchWindowController()
    private var chatHistoryCopyResetTask: Task<Void, Never>?
    private var chatHistoryCopyUserResetTask: Task<Void, Never>?
    private var chatHistoryCopyAllResetTask: Task<Void, Never>?

    // MARK: - Silent Real-Time Conversational Advocate

    @Published var advocateBrief: AdvocateBrief = ModelPreferences.advocateBrief
    @Published var personalQuickFacts: String = ModelPreferences.personalQuickFacts
    @Published var advocateBackendOverride: InferenceBackend? = ModelPreferences.advocateBackendOverride
    @Published var advocateShortcut: BuddyPushToTalkShortcut.ShortcutOption = ModelPreferences.advocateShortcut
    @Published private(set) var isAdvocateActive: Bool = false
    @Published private(set) var isAdvocateSystemAudioActive: Bool = false
    @Published private(set) var advocateClaimsLedger: [String] = []
    @Published private(set) var enrolledAllyVoiceprints: [EnrolledAllyVoiceprint] = ModelPreferences.enrolledAllyVoiceprints
    @Published private(set) var enrolledUserVoiceprint: EnrolledUserVoiceprint? = ModelPreferences.enrolledUserVoiceprint
    @Published private(set) var isEnrollingUserVoice: Bool = false
    @Published private(set) var enrollingVoiceName: String = "Me"
    @Published private(set) var enrollingIsPrimaryUser: Bool = true
    @Published private(set) var voiceEnrollmentStep: Int = 0
    @Published private(set) var voiceEnrollmentStatus: String? = nil
    @Published private(set) var voiceEnrollmentAudioLevel: CGFloat = 0
    let advocateOverlayModel = AdvocateOverlayModel()
    private let advocateOverlayController = AdvocateOverlayWindowController()
    private let advocateAudioListener = AdvocateAudioListener()
    private let systemAudioListener = SystemAudioListener()
    private var callEchoDeduplicator = CallEchoDeduplicator()
    private var advocateSystemAudioStartTask: Task<Void, Never>?
    private var advocateState = AdvocateSessionState()
    private var advocateEvaluationTask: Task<Void, Never>?
    private var advocatePendingSegments: [AdvocateAudioSegment] = []
    private var advocateExpiryTimer: Timer?
    private var advocateLevelCancellable: AnyCancellable?
    private var voiceEnrollmentSamples: [SpeakerVoiceProfile] = []
    private var voiceEnrollmentLevelCancellable: AnyCancellable?
    private var voiceEnrollmentGeneration: Int = 0
    private var enrollingTargetAllyID: UUID? = nil
    private var advocateLastEvaluationAt: Date?
    private var advocatePendingCoalescedText: String?
    private var advocateCoalesceFlushTask: Task<Void, Never>?
    private var advocateAnswerCueStreamGeneration: Int = 0
    private var advocateCoachStreamGeneration: Int = 0
    private var advocateSpeakerTracker = SpeakerVoiceTracker(enrolledAllies: ModelPreferences.enrolledAllyVoiceprints)
    private var lastAdvocateEvaluatedSpeaker: SpeakerRole = .counterparty
    private var lastAdvocateEvaluatedSpeakerLabel: String = SpeakerRole.counterparty.promptTag
    private static let advocateMinEvaluationIntervalSeconds: TimeInterval = 1.2
    private static let advocateFastCueIntervalSeconds: TimeInterval = 0.25

    var isNeuralSpeakerIDInstalled: Bool { SherpaSpeakerEmbeddingProvider.isModelInstalled }
    var neuralSpeakerIDModelName: String? { SherpaSpeakerEmbeddingProvider.modelDisplayName }
    var hasTrainedNeuralVoiceprint: Bool { enrolledAllyVoiceprints.contains(where: { $0.profile.hasNeuralEmbedding }) }

    var isBengaliSTTInstalled: Bool { SherpaWhisperTranscriptionProvider.isModelInstalled }
    var isBengaliTTSAvailable: Bool { speechSynthesizer.hasBengaliVoice }
    var activeEnglishVoiceDescription: String { speechSynthesizer.activeEnglishVoiceDescription }
    var bengaliTTSDescription: String { speechSynthesizer.bengaliVoiceDescription }
    var activeSTTDescription: String {
        if voiceSTTPreference == .auto && spokenLanguageMode == .english {
            return "Apple Speech (ANE)"
        }
        switch voiceSTTPreference.effectivePreference(activeBackend: activeBackend) {
        case .appleBuiltIn:
            return "Apple Speech (ANE)"
        case .onDeviceCPU:
            return SherpaWhisperTranscriptionProvider.isModelInstalled ? "Whisper CPU" : "Apple Speech (ANE)"
        case .speechServer, .auto:
            if isSpeechServerHealthy {
                let port = ModelPreferences.resolvedSpeechServerURL.port ?? 8301
                return "Speech Server (\(port))"
            }
            if spokenLanguageMode == .english {
                return "Apple Speech (ANE)"
            }
            return SherpaWhisperTranscriptionProvider.isModelInstalled ? "Whisper CPU" : "Apple Speech (ANE)"
        }
    }

    private var missingVoiceAccumulatedText: String = ""
    private var missingVoiceTurnIdentifier: UUID?
    private var hasLoggedMissingBengaliVoiceHint = false

    /// Active inference backend and multi-backend catalog/diagnostics.
    @Published private(set) var activeBackend: InferenceBackend = ModelPreferences.activeBackend {
        didSet {
            syncChatHistoryNotchStatus()
        }
    }
    @Published private(set) var providerCatalog: ProviderCatalog = ProviderCatalog()
    @Published private(set) var customProfiles: [ModelProfile] = []
    @Published private(set) var selectionRevision: Int = 0
    @Published private(set) var isProbingProviders = false
    @Published private(set) var lastTurnMetrics: InferenceTurnMetrics?
    @Published private(set) var recentTurns: [RecentTurnSummary] = []
    @Published private(set) var lastPointingDiagnostic: LastPointingDiagnostic?
    @Published private(set) var isRunningLatencyPing = false
    @Published private(set) var lastPingStatus: String?
    @Published private(set) var lastAXWalkMs: Double?
    @Published private(set) var piT3WorkerState: PiWorkerState = .cold
    @Published private(set) var piMapleWorkerState: PiWorkerState = .cold
    @Published private(set) var profileStoreError: String?

    var isActiveBackendReady: Bool {
        providerCatalog.status(for: activeBackend)?.ready ?? false
    }

    private var providerProbeGeneration: Int = 0

    /// The companion's most recent real spoken answer, for the "copy your answer"
    /// clipboard action. Set only by the text/vision answer path (not by browser
    /// or app-launch actions), so "copy that" always grabs the actual answer.
    private var lastSpokenAnswer: String?

    let buddyDictationManager = BuddyDictationManager()
    let globalPushToTalkShortcutMonitor = GlobalPushToTalkShortcutMonitor()
    let overlayWindowManager = OverlayWindowManager()
    /// The live ink trail drawn on every overlay while the keys are held.
    let inkTrail = InkTrailModel()
    /// The assistant's own marks (circle, arrow, highlight...) drawn on the
    /// overlays while it speaks. Only filled when the drawing setting is on.
    let assistantMarks = AssistantMarksModel()
    /// The marks of a kept sketch, in their own windows (KeptSketchWindows.swift). A key press clears
    /// `assistantMarks` and leaves these; "clear" clears both.
    let keptMarks = AssistantMarksModel()
    private let keptSketchWindows = KeptSketchWindowManager()
    private let visualStageWindowManager = VisualStageWindowManager()
    private var activeVisualStageResponseIdentifier: UUID?
    private lazy var voiceSessionController = VoiceSessionController(
        dictationManager: buddyDictationManager,
        shortcutMonitor: globalPushToTalkShortcutMonitor
    )
    private lazy var overlaySceneCoordinator: OverlaySceneCoordinator = {
        let coordinator = OverlaySceneCoordinator(
            overlayWindowManager: overlayWindowManager,
            keptSketchWindows: keptSketchWindows,
            inkTrail: inkTrail,
            assistantMarks: assistantMarks,
            keptMarks: keptMarks
        )
        coordinator.onKeepSketch = { [weak self] in self?.keepCurrentSketch() }
        coordinator.onClearSketch = { [weak self] in self?.clearCurrentSketch() }
        coordinator.onToggleSketchPause = { [weak self] in self?.handleSketchPauseToggled() }
        coordinator.onReplaySketch = { [weak self] in self?.handleSketchReplayed() }
        coordinator.onAssistantMarksAutoCleared = { [weak self] in self?.discardUnkeptSketch() }
        return coordinator
    }()
    /// The record behind the sketch on the screen (or just taken off it by a key press), and the screen it
    /// was drawn for. The marks are only a drawing of it (SketchCanvas). Not saved to disk.
    private var sketchCanvas = SketchCanvas()
    private var sketchMapping: ScreenMapping?
    private var sketchShowsBackdropPlate = false
    private var pendingKeepFromPill = false
    /// Forgets an unkept sketch once its hold and fade have ended, so "keep it" after that says nothing is drawn.
    private var sketchExpiryTask: Task<Void, Never>?

    // MARK: - Local inference

    private let piHarnessRuntime = PiHarnessRuntime()
    var piT3Client: PiHarnessClient { piHarnessRuntime.piT3Client }
    var piMapleClient: PiHarnessClient { piHarnessRuntime.piMapleClient }
    private(set) var studioBrokerClient = OpenAICompatClient(baseURL: ModelPreferences.resolvedStudioBrokerURL)
    let profileStore = ModelProfileStore()

    /// On-device voice. Prefers the natural-sounding neural Piper voice and
    /// falls back to Apple's synthesizer if it's unavailable. Replaces the cloud
    /// TTS; works with the network off.
    private let speechSynthesizer = SpeechSynthesisCoordinator()
    var isUsingNeuralVoice: Bool { speechSynthesizer.isUsingNeuralVoice }

    /// In-app countdown timers ("set a timer for 4 minutes"). Announces out loud
    /// when each one finishes.
    private let timerService = TimerService()

    /// Model-picker identities. "Vision" sends a screenshot to the local VLM so
    /// Clicky can see the screen and point; "Text" uses the faster text-only
    /// model when the screen isn't relevant.
    static let visionModeID = "local-vision"
    static let textModeID = "local-text"

    /// Full session chat history backing both the top-center Chat History notch HUD
    /// (up to 50 rich turns) and the LLM prompt window (latest 10 exchanges).
    private var chatHistoryStore = ChatHistoryStore()

    /// Conversation history so the model remembers prior exchanges this session.
    private var conversationHistory: [TurnHistoryExchange] {
        chatHistoryStore.promptExchanges()
    }

    /// Whether the immediately-preceding answered turn actually used the screen.
    /// The router reads this so a pronoun like "that" in "add two to that" is
    /// understood as the last answer (after a text turn) rather than something
    /// on screen.
    private var previousTurnUsedScreen = false

    /// Most recent zero-LLM desktop scroll command, enabling short follow-ups
    /// like "keep scrolling" / "more" / "scroll further" within the repeat window.
    private var lastDesktopScroll: DesktopScrollRepeatState?

    /// Cached user-supplied App/Site `SKILL.md` spatial hints loaded from
    /// `~/Library/Application Support/LocalClicky/app-skills`.
    private var cachedUserAppSkills: [AppSkillHint] = []
    private var userAppSkillsLoadedAt: Date?
    private static let userAppSkillsRefreshInterval: TimeInterval = 30

    /// The currently running AI response task, if any. Cancelled when the user
    /// speaks again so a new response can begin immediately.
    private var currentResponseTask: Task<Void, Never>?
    /// The play-a-video run in progress, if any. It has its own task: a key press cancels
    /// `currentResponseTask`, and that must not end a run.
    private var mediaAgentRun: MediaAgentRun?
    private var draftAgentRun: DraftAgentRun?
    private var driveAgentRun: DriveAgentRun?
    /// A drive task that ended with `ask_user`, kept for the next drive turn's answer.
    private var pendingDriveFollowUp: (task: String, question: String)?
    /// A draft request that named no service, kept for the next turn's "gmail" or "fastmail".
    private var pendingDraftRequest: EmailDraftRequest?
    private var currentResponseIdentifier: UUID?
    private var willSleepCancellable: AnyCancellable?

    @Published private(set) var isDriving = false {
        didSet {
            syncChatHistoryNotchStatus()
        }
    }

    /// Stage timing for the turn in progress, from key down to the cursor
    /// landing. Timings only, never the question or the answer (see TurnTimer).
    private var turnTimer: TurnTimer?
    /// Set once a turn's response task has ended. While the cursor is still in
    /// flight the record stays open: it is written on arrival, or by the flush
    /// timeout.
    private var finishedTurnOutcome: String?
    private var turnRecordFlushTask: Task<Void, Never>?

    /// A click turn clicks after the cursor lands, not after a fixed delay.
    private var clickGate = ClickGate()
    private var pendingClickCGPoint: CGPoint?
    private var clickFallbackTask: Task<Void, Never>?

    /// The screenshot started at key press, in parallel with listening. The
    /// transcript handler claims it (and clears this); a press that ends with no
    /// transcript, or a newer press, discards it. It lives only in memory.
    private struct PressCapture {
        let task: Task<CompanionScreenCapture?, Never>
        let startedAtNanoseconds: UInt64
        let maxLongEdge: Int?
    }
    private var pressCapture: PressCapture?

    /// The user's ink prepared for this turn (analysis, composite, close-up and
    /// Accessibility harvest). Started at key up so it overlaps the transcript
    /// finalising; the transcript handler claims it, and a press that ends with
    /// no transcript, or a newer press, discards it. Only in memory.
    private var pendingInkTask: Task<InkTurnPackage?, Never>?
    private var pendingSelectionTask: Task<SelectedTextSnapshot?, Never>?
    private var pendingAXPrefetchTask: Task<DriveInitialPrefetch?, Never>?
    private var pressCaptureGeneration: UInt64 = 0
    private var latestSpeculativeIntent: SpeculativeIntentSnapshot?
    private var lastSpeculativePartialTranscript: String?
    private var lastSpeculativeEvalUptime: TimeInterval = 0
    private var prefetchedAXIndexedForSpeculation: [AXIndexedElement] = []

    /// Decides when an idle voice state means the press was abandoned and its
    /// capture and ink can go (see bindVoiceStateObservation).
    private lazy var pressCaptureLifetime = PressCaptureLifetime(
        isSettledIdle: { [unowned self] in !buddyDictationManager.isDictationInProgress },
        discard: { [unowned self] in discardPressCapture() }
    )

    /// Pointing state for one response, touched only on the main actor. It lets
    /// the stream-end path know whether the cursor already left early, and stops
    /// a late early-dispatch from running after the final parse took over.
    private struct SnappedPointOutcome: Sendable {
        let imagePoint: CGPoint
        let snapKind: String
        let matchedLabel: String?
    }

    @MainActor
    private final class TurnPointingState {
        var earlyDispatchedImagePoint: CGPoint?
        /// Where the early flight went (global AppKit points, after the snap): a click turn clicks there.
        var earlyDispatchedLocation: CGPoint?
        var isFinalized = false
        /// The snap of the early point, running or done. The final path awaits it when the stream ended before
        /// the early flight, so one point is never snapped (harvested) twice.
        var earlySnap: Task<SnappedPointOutcome, Never>?
        var earlySnapOutcome: SnappedPointOutcome?
    }

    /// What the pointing step of one turn knows besides the model's point: the words the model got, the
    /// object put into them for a follow-up, and whether the request names a window (the snap picks the
    /// window's title bar for one, an Accessibility element for anything else).
    private struct PointingTurnInfo: Sendable {
        let transcript: String
        let substitutedObject: String?
        /// The requested object ("the chat window"): the substituted one, else the words' own. Nil when none.
        let object: String?
        let namesWindow: Bool
    }

    /// The noun phrase of the last pointing or click request ("the chat window"), for "point out to me again"
    /// (PointingFollowUp). Replaced by the next request that has an object of its own.
    private var lastPointingObject: String?
    /// The previous turn pointed at or clicked something, so a bare "again" or "that one" points too.
    private var previousTurnWasPointing = false
    /// Marks were on screen (or waiting for their sentence) when the key was pressed. The press clears them
    /// before the words are heard, so "clear the tic tac toe" needs this to know there was a drawing to clear.
    private var marksShownAtPress = false

    /// The current drawing turn's marks waiting for their sentence to be
    /// spoken (SpeechMarkScheduler), the task that shows them when due, and the
    /// base the next turn's speech clip ids start from (so a late clip start
    /// from an earlier turn can never match this turn's marks).
    private var markScheduler: SpeechMarkSchedulerBox<ScheduledSketchItem>?
    private var markDriverTask: Task<Void, Never>?
    private var nextClipIDBase = 1

    private var accessibilityCheckTimer: Timer?

    /// True when all required permissions are granted.
    var allPermissionsGranted: Bool {
        hasAccessibilityPermission && hasScreenRecordingPermission && hasMicrophonePermission
    }

    /// Whether the blue cursor overlay is currently visible on screen.
    @Published private(set) var isOverlayVisible: Bool = false

    /// The selected response mode (vision or text). Persisted to UserDefaults.
    @Published var selectedModel: String = CompanionManager.validatedStoredModeSelection()

    private static let knownModeIDs = [visionModeID, textModeID]

    private static func validatedStoredModeSelection() -> String {
        guard let stored = UserDefaults.standard.string(forKey: "localClickyMode"),
              knownModeIDs.contains(stored) else {
            return visionModeID
        }
        return stored
    }

    /// True when the picker is on the text-only (no screen) model.
    var isTextOnlyMode: Bool { selectedModel == Self.textModeID }

    func setSelectedModel(_ mode: String) {
        selectedModel = mode
        UserDefaults.standard.set(mode, forKey: "localClickyMode")
    }

    /// User preference for whether the Clicky cursor should be shown. When off,
    /// the overlay is hidden and push-to-talk briefly fades it in for each
    /// interaction. Persisted across launches.
    @Published var isClickyCursorEnabled: Bool = UserDefaults.standard.object(forKey: "isClickyCursorEnabled") == nil
        ? true
        : UserDefaults.standard.bool(forKey: "isClickyCursorEnabled")

    func setClickyCursorEnabled(_ enabled: Bool) {
        isClickyCursorEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "isClickyCursorEnabled")
        overlaySceneCoordinator.cancelTransientHide()

        if enabled {
            presentOverlayAndIntroIfNeeded()
        } else {
            overlaySceneCoordinator.hideOverlayNow()
            isOverlayVisible = false
        }
    }

    /// Whether the first-run intro (blue-text greeting + screen-aware joke) has
    /// already played. Replaces the old onboarding flag — there is no onboarding
    /// video or music anymore.
    var hasSeenIntro: Bool {
        get { UserDefaults.standard.bool(forKey: "hasSeenIntro") }
        set { UserDefaults.standard.set(newValue, forKey: "hasSeenIntro") }
    }

    init() {
        speechSynthesizer.activeBackend = activeBackend
        speechSynthesizer.ttsPreference = voiceTTSPreference
        speechSynthesizer.speechServerURL = ModelPreferences.resolvedSpeechServerURL
        speechSynthesizer.onSpeechServerHealthChanged = { [weak self] healthy in
            self?.isSpeechServerHealthy = healthy
        }
        configureMissingVoiceFallback()
        configureAdvocateOverlayCallbacks()
        configureLiveCompanionOverlayCallbacks()
        configureChatHistoryNotchCallbacks()
        syncChatHistoryNotchStatus()
    }

    func setShowChatHistoryNotch(_ enabled: Bool) {
        guard enabled != showChatHistoryNotch else { return }
        showChatHistoryNotch = enabled
    }

    func setSpeakTextChatReplies(_ enabled: Bool) {
        guard enabled != speakTextChatReplies else { return }
        speakTextChatReplies = enabled
    }

    private func updateChatHistoryNotchVisibility() {
        if showChatHistoryNotch {
            syncChatHistoryNotchStatus()
            syncChatHistoryNotchEntries()
            chatHistoryNotchController.show(model: chatHistoryNotchModel)
        } else {
            chatHistoryNotchController.hide()
        }
    }

    private func configureChatHistoryNotchCallbacks() {
        chatHistoryNotchModel.onCopyEntry = { [weak self] entry in
            guard let self else { return }
            let trimmedAssistant = entry.assistantText.trimmingCharacters(in: .whitespacesAndNewlines)
            let payload = trimmedAssistant.isEmpty ? entry.userText : entry.assistantText
            guard !payload.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(payload, forType: .string)
            self.chatHistoryNotchModel.copiedEntryID = entry.id
            self.chatHistoryCopyResetTask?.cancel()
            self.chatHistoryCopyResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.chatHistoryNotchModel.copiedEntryID == entry.id {
                    self.chatHistoryNotchModel.copiedEntryID = nil
                }
            }
        }

        chatHistoryNotchModel.onCopyUserText = { [weak self] entry in
            guard let self else { return }
            let trimmed = entry.userText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(entry.userText, forType: .string)
            self.chatHistoryNotchModel.copiedUserEntryID = entry.id
            self.chatHistoryCopyUserResetTask?.cancel()
            self.chatHistoryCopyUserResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard let self, !Task.isCancelled else { return }
                if self.chatHistoryNotchModel.copiedUserEntryID == entry.id {
                    self.chatHistoryNotchModel.copiedUserEntryID = nil
                }
            }
        }

        chatHistoryNotchModel.onCopyAll = { [weak self] in
            guard let self else { return }
            let transcript = self.chatHistoryStore.formattedTranscriptForClipboard()
            guard !transcript.isEmpty else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(transcript, forType: .string)
            self.chatHistoryNotchModel.copiedAllRecently = true
            self.chatHistoryCopyAllResetTask?.cancel()
            self.chatHistoryCopyAllResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 1_600_000_000)
                guard let self, !Task.isCancelled else { return }
                self.chatHistoryNotchModel.copiedAllRecently = false
            }
        }

        chatHistoryNotchModel.onClearHistory = { [weak self] in
            guard let self else { return }
            self.chatHistoryStore.clear()
            self.lastSpokenAnswer = nil
            self.chatHistoryNotchModel.copiedEntryID = nil
            self.chatHistoryNotchModel.copiedUserEntryID = nil
            self.chatHistoryNotchModel.copiedAllRecently = false
            self.syncChatHistoryNotchEntries()
        }

        chatHistoryNotchModel.onSubmitText = { [weak self] text in
            self?.sendTypedChatMessage(text)
        }

        chatHistoryNotchModel.onStopResponding = { [weak self] in
            guard let self else { return }
            self.pendingKeepFromPill = false
            self.currentResponseTask?.cancel()
            self.currentResponseTask = nil
            self.currentResponseIdentifier = nil
            self.speechSynthesizer.stopPlayback()
            self.cancelPendingMarks()
            self.setActivityStatus(nil)
            if !self.buddyDictationManager.isDictationInProgress {
                self.voiceState = .idle
                self.scheduleTransientHideIfNeeded()
            }
            self.syncChatHistoryNotchStatus()
        }

        chatHistoryNotchModel.onToggleSpeakTypedReplies = { [weak self] in
            guard let self else { return }
            self.setSpeakTextChatReplies(!self.speakTextChatReplies)
        }

        chatHistoryNotchModel.onToggleVoiceFromNotch = { [weak self] in
            guard let self else { return }
            if self.voiceState == .listening || self.buddyDictationManager.isDictationInProgress {
                self.handleTalkShortcutReleased()
            } else {
                self.handleTalkShortcutPressed()
            }
        }
    }

    private func syncChatHistoryNotchEntries() {
        chatHistoryNotchModel.entries = chatHistoryStore.entries
    }

    private func syncChatHistoryNotchStatus() {
        let backendLabel = roleBackend(for: .chat).shortName
        if chatHistoryNotchModel.activeBackendLabel != backendLabel {
            chatHistoryNotchModel.activeBackendLabel = backendLabel
        }

        let desiredText: String?
        let desiredTone: ChatHistoryNotchModel.StatusTone
        switch voiceState {
        case .listening:
            desiredText = "Listening…"
            desiredTone = .listening
        case .processing:
            desiredText = liveActivityStatus?.shortText ?? "Thinking…"
            desiredTone = .thinking
        case .responding:
            desiredText = "Speaking…"
            desiredTone = .speaking
        case .idle:
            if isLiveCompanionActive {
                if liveCompanionOverlayModel.isSpeaking {
                    desiredText = "Speaking…"
                    desiredTone = .speaking
                } else if liveCompanionOverlayModel.isThinking {
                    desiredText = liveActivityStatus?.shortText ?? "Thinking…"
                    desiredTone = .thinking
                } else {
                    desiredText = "Live"
                    desiredTone = .live
                }
            } else if isDriving {
                desiredText = "Driving…"
                desiredTone = .thinking
            } else {
                desiredText = nil
                desiredTone = .idle
            }
        }

        if chatHistoryNotchModel.activeStatusText != desiredText {
            chatHistoryNotchModel.activeStatusText = desiredText
        }
        if chatHistoryNotchModel.statusTone != desiredTone {
            chatHistoryNotchModel.statusTone = desiredTone
        }

        let isRespondingNow =
            currentResponseTask != nil
            || voiceState == .processing
            || voiceState == .responding
            || isDriving
            || (isLiveCompanionActive && (liveCompanionOverlayModel.isThinking || liveCompanionOverlayModel.isSpeaking))
        if chatHistoryNotchModel.isResponding != isRespondingNow {
            chatHistoryNotchModel.isResponding = isRespondingNow
        }

        let isListeningNow = (voiceState == .listening)
        if chatHistoryNotchModel.isListeningVoice != isListeningNow {
            chatHistoryNotchModel.isListeningVoice = isListeningNow
        }

        if chatHistoryNotchModel.speakTypedReplies != speakTextChatReplies {
            chatHistoryNotchModel.speakTypedReplies = speakTextChatReplies
        }
    }

    private func configureMissingVoiceFallback() {
        speechSynthesizer.onMissingVoiceForLanguage = { [weak self] language, text in
            guard let self, language == .bengali else { return }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { return }
            if !self.hasLoggedMissingBengaliVoiceHint {
                self.hasLoggedMissingBengaliVoiceHint = true
                print("ℹ️ Bengali TTS voice not installed — showing Bengali reply beside cursor. Run ./scripts/fetch-bengali-voice.sh for spoken Bengali audio.")
            }
            if self.missingVoiceTurnIdentifier != self.currentResponseIdentifier {
                self.missingVoiceTurnIdentifier = self.currentResponseIdentifier
                self.missingVoiceAccumulatedText = trimmed
            } else if self.missingVoiceAccumulatedText.isEmpty {
                self.missingVoiceAccumulatedText = trimmed
            } else if !self.missingVoiceAccumulatedText.contains(trimmed) {
                self.missingVoiceAccumulatedText += " " + trimmed
            }
            self.showImmediateSideText(self.missingVoiceAccumulatedText, holdSeconds: 10)
        }
    }

    func setSpokenLanguageMode(_ mode: SpokenLanguageMode) {
        guard mode != spokenLanguageMode else { return }
        spokenLanguageMode = mode
    }

    func setDictationTriggerMode(_ mode: DictationTriggerMode) {
        guard mode != dictationTriggerMode else { return }
        dictationTriggerMode = mode
        ModelPreferences.dictationTriggerMode = mode
        voiceSessionController.isTapToToggleDictationEnabled = (mode == .tapToToggle)
    }

    func setVoiceSTTPreference(_ preference: VoiceSTTPreference) {
        guard preference != voiceSTTPreference else { return }
        voiceSTTPreference = preference
        ModelPreferences.voiceSTTPreference = preference
        refreshVoiceEngines()
    }

    func setVoiceTTSPreference(_ preference: VoiceTTSPreference) {
        guard preference != voiceTTSPreference else { return }
        voiceTTSPreference = preference
        ModelPreferences.voiceTTSPreference = preference
        speechSynthesizer.ttsPreference = preference
        refreshVoiceEngines()
    }

    func setSpeechServerURL(_ urlString: String) {
        ModelPreferences.speechServerURL = urlString
        let normalized = ModelPreferences.speechServerURL
        speechServerURL = normalized
        speechSynthesizer.speechServerURL = ModelPreferences.resolvedSpeechServerURL
        refreshVoiceEngines()
    }

    func refreshVoiceEngines() {
        let resolvedURL = ModelPreferences.resolvedSpeechServerURL
        speechSynthesizer.activeBackend = activeBackend
        speechSynthesizer.ttsPreference = voiceTTSPreference
        speechSynthesizer.speechServerURL = resolvedURL
        speechSynthesizer.reloadOptionalVoices()
        if speechSynthesizer.hasBengaliVoice {
            hasLoggedMissingBengaliVoiceHint = false
        }
        SherpaWhisperTranscriptionProvider.shared.languageHint = spokenLanguageMode.whisperLanguageHint
        buddyDictationManager.setTranscriptionProvider(
            BuddyTranscriptionProviderFactory.makeProvider(
                for: spokenLanguageMode,
                sttPreference: voiceSTTPreference,
                activeBackend: activeBackend,
                speechServerURL: resolvedURL
            )
        )
        voiceEngineRevision &+= 1

        speechServerHealthGeneration &+= 1
        let generation = speechServerHealthGeneration
        let allowsServer = voiceSTTPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend)
            || voiceTTSPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend)
        if allowsServer {
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.probeSpeechServerHealth(generation: generation)
            }
        } else {
            isSpeechServerHealthy = false
        }
    }

    func probeSpeechServerHealth() async {
        speechServerHealthGeneration &+= 1
        await probeSpeechServerHealth(generation: speechServerHealthGeneration)
    }

    private func probeSpeechServerHealth(generation: Int) async {
        let allowsServer = voiceSTTPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend)
            || voiceTTSPreference.effectiveAllowsStudioSpeechServer(activeBackend: activeBackend)
        guard allowsServer else {
            isSpeechServerHealthy = false
            return
        }
        let healthy = await speechSynthesizer.refreshSpeechServerHealth()
        guard generation == speechServerHealthGeneration else { return }
        isSpeechServerHealthy = healthy
        voiceEngineRevision &+= 1
    }

    private func effectiveResponseLanguage(for transcript: String) -> SpokenLanguage {
        return SpokenLanguageDetector.effectiveResponseLanguage(
            mode: spokenLanguageMode,
            transcript: transcript,
            conversationHistory: conversationHistory
        )
    }

    func start() {
        customProfiles = profileStore.load()
        timerService.onTimerFinished = { [weak self] spokenDuration in
            guard let self else { return }
            let message = "time's up — your \(spokenDuration) timer is done."
            self.streamSideText(message, holdSeconds: 8, autoDismiss: true)
            self.voiceState = .responding
            Task { try? await self.speechSynthesizer.speakText(message); self.voiceState = .idle }
        }
        refreshAllPermissions()
        print("🔑 LocalClicky start — accessibility: \(hasAccessibilityPermission), screen: \(hasScreenRecordingPermission), mic: \(hasMicrophonePermission), introSeen: \(hasSeenIntro)")
        startPermissionPolling()
        bindVoiceAndShortcutControllers()
        willSleepCancellable?.cancel()
        willSleepCancellable = NSWorkspace.shared.notificationCenter
            .publisher(for: NSWorkspace.willSleepNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.handleSystemWillSleep()
            }
        refreshVoiceEngines()
        refreshProviders()

        // Pay one-time warm-up cost now, in the background, so the neural voice is ready.
        speechSynthesizer.warmUp()

        // Permissions granted → show the cursor now (and, on first launch, play
        // the intro + screen-aware joke in the blue side-text beside the cursor).
        if allPermissionsGranted && isClickyCursorEnabled {
            presentOverlayAndIntroIfNeeded()
        }

        syncChatHistoryNotchStatus()
        syncChatHistoryNotchEntries()
        if showChatHistoryNotch {
            chatHistoryNotchController.show(model: chatHistoryNotchModel)
        }
    }

    /// Shows the cursor overlay and, the very first time, kicks off the blue-text
    /// intro + screen-aware joke. Kept in one place so every path that first
    /// reveals the cursor (launch, cursor toggle, permission grant) plays the
    /// intro exactly once.
    private func presentOverlayAndIntroIfNeeded() {
        overlaySceneCoordinator.showOverlay(companionManager: self)
        isOverlayVisible = true
        guard !hasSeenIntro else { return }
        // Mark it seen now so the greeting + joke play exactly once, ever — not on
        // every launch. (Persisted immediately rather than after the async intro so
        // a quick relaunch can't replay it.)
        hasSeenIntro = true
        // Small delay so the cursor has faded in before the intro starts typing.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            self?.playFirstRunIntro()
        }
    }

    /// Per-role context window: pure text turns keep a compact window for faster
    /// prefill, while vision and grounding turns keep a roomier window.
    private func contextWindow(for role: ModelRole) -> Int {
        switch role {
        case .chat:
            return LocalModels.textContextWindow
        case .vision, .grounding:
            return LocalModels.visionContextWindow
        }
    }

    func roleBackend(for role: ModelRole) -> InferenceBackend {
        ModelPreferences.backend(for: role)
    }

    func roleBackendOverride(for role: ModelRole) -> InferenceBackend? {
        ModelPreferences.roleBackendOverride(for: role)
    }

    var hasRoleBackendOverrides: Bool {
        ModelRole.allCases.contains { ModelPreferences.roleBackendOverride(for: $0) != nil }
    }

    func setRoleBackend(_ backend: InferenceBackend?, for role: ModelRole) {
        ModelPreferences.setBackend(backend, for: role)
        selectionRevision &+= 1
        syncChatHistoryNotchStatus()
        let effective = ModelPreferences.backend(for: role)
        if providerCatalog.status(for: effective) == nil {
            refreshProviders()
        }
        prewarmActiveHarnesses()
    }

    func clearRoleBackendOverrides() {
        ModelPreferences.clearAllRoleBackendOverrides()
        selectionRevision &+= 1
        syncChatHistoryNotchStatus()
        if providerCatalog.status(for: activeBackend) == nil {
            refreshProviders()
        }
        prewarmActiveHarnesses()
    }

    var currentDeploymentMode: RuntimeDeploymentMode {
        var overrides: [ModelRole: InferenceBackend] = [:]
        for role in ModelRole.allCases {
            overrides[role] = roleBackend(for: role)
        }
        return RuntimeDeploymentMode.infer(
            activeBackend: activeBackend,
            roleBackends: overrides,
            driveBackend: ModelPreferences.driveBackend,
            autoFailoverToMaple: ModelPreferences.autoFailoverToMaple
        )
    }

    func applyDeploymentMode(_ mode: RuntimeDeploymentMode) {
        let cfg = mode.configuration
        if cfg.clearPerRoleBackendOverrides {
            ModelPreferences.clearAllRoleBackendOverrides()
            advocateBackendOverride = nil
            ModelPreferences.advocateBackendOverride = nil
        }
        ModelPreferences.autoFailoverToMaple = cfg.autoFailoverToMaple
        ModelPreferences.systemOneBackendMode = cfg.systemOneBackendMode
        ModelPreferences.driveBackend = cfg.driveBackend
        activeBackend = cfg.primaryBackend
        ModelPreferences.activeBackend = cfg.primaryBackend
        selectionRevision &+= 1
        refreshVoiceEngines()
        refreshProviders()
        prewarmActiveHarnesses()
    }

    func setActiveBackend(_ backend: InferenceBackend) {
        guard backend != activeBackend else { return }
        let previousBackend = activeBackend
        activeBackend = backend
        ModelPreferences.activeBackend = backend
        if backend == .piMaple {
            advocateBackendOverride = nil
            ModelPreferences.advocateBackendOverride = nil
            ModelPreferences.driveBackend = .piMaple
        } else if ModelPreferences.driveBackend == previousBackend {
            ModelPreferences.driveBackend = backend
        }
        selectionRevision &+= 1
        refreshVoiceEngines()
        refreshProviders()
        prewarmActiveHarnesses()
    }

    func setStudioBrokerURL(_ urlString: String) {
        ModelPreferences.studioBrokerURL = urlString
        studioBrokerClient = OpenAICompatClient(baseURL: ModelPreferences.resolvedStudioBrokerURL)
        selectionRevision &+= 1
        refreshProviders()
    }

    func setMapleWorkingDirectory(_ path: String) {
        ModelPreferences.mapleWorkingDirectory = path
        piHarnessRuntime.syncMapleWorkingDirectoryIfNeeded()
        selectionRevision &+= 1
        refreshProviders()
    }

    func setMaxScreenshotEdge(_ edge: Int) {
        ModelPreferences.maxScreenshotEdge = edge
        selectionRevision &+= 1
    }

    func setSelection(_ identifier: String?, for role: ModelRole, backend: InferenceBackend? = nil) {
        let targetBackend = backend ?? roleBackend(for: role)
        let trimmed = identifier?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty {
            ModelPreferences.setSelectedProfileID(nil, for: role, backend: targetBackend)
            ModelPreferences.setSelectedModel(nil, for: targetBackend, role: role)
        } else if ModelPreferences.isProfileIdentifier(trimmed) {
            ModelPreferences.setSelectedProfileID(trimmed, for: role, backend: targetBackend)
        } else {
            ModelPreferences.setSelectedProfileID(nil, for: role, backend: targetBackend)
            ModelPreferences.setSelectedModel(trimmed, for: targetBackend, role: role)
        }
        selectionRevision &+= 1
    }

    func clearSelection(for role: ModelRole, backend: InferenceBackend? = nil) {
        setSelection(nil, for: role, backend: backend)
    }

    private func preferredDriveModelIdForPreset(backend: InferenceBackend) -> String? {
        let visionModels = providerCatalog.models(for: backend, role: .vision)
        if let preferredVision = SelectionContext.preferredModel(
            for: .grounding,
            in: visionModels,
            backend: backend
        )?.id ?? visionModels.first?.id {
            return preferredVision
        }
        let chatModels = providerCatalog.models(for: backend, role: .chat)
        return SelectionContext.preferredModel(
            for: .chat,
            in: chatModels,
            backend: backend
        )?.id ?? chatModels.first?.id
    }

    func applyStudioBestPreset() {
        applySingleBackendPreset(.studioBroker)
    }

    /// Strict Maple-only mode: routes all roles through T3 Maple and clears any
    /// Studio Broker / T3 Pi overrides so local Mac Studio engines are never called.
    func applyMapleOnlyPreset() {
        applySingleBackendPreset(.piMaple)
    }

    func applyPiT3Preset() {
        applySingleBackendPreset(.piT3)
    }

    private func applySingleBackendPreset(_ backend: InferenceBackend) {
        let backendChanged = activeBackend != backend
        activeBackend = backend
        ModelPreferences.activeBackend = backend
        ModelPreferences.clearAllRoleBackendOverrides()
        advocateBackendOverride = nil
        ModelPreferences.advocateBackendOverride = nil
        ModelPreferences.driveBackend = backend
        for role in ModelRole.allCases {
            let preferredId = SelectionContext.preferredModel(
                for: role,
                in: providerCatalog.models(for: backend, role: role),
                backend: backend
            )?.id
            ModelPreferences.setSelectedProfileID(nil, for: role, backend: backend)
            ModelPreferences.setSelectedModel(preferredId, for: backend, role: role)
        }
        let driveId = preferredDriveModelIdForPreset(backend: backend)
        ModelPreferences.setSelectedDriveProfileID(nil, backend: backend)
        ModelPreferences.setSelectedDriveModel(driveId, for: backend)
        selectionRevision &+= 1
        syncChatHistoryNotchStatus()
        if backendChanged {
            refreshVoiceEngines()
        }
        if providerCatalog.status(for: backend)?.ready != true {
            refreshProviders()
        }
        prewarmActiveHarnesses()
    }

    func selectedIdentifier(for role: ModelRole, backend: InferenceBackend? = nil) -> String? {
        let targetBackend = backend ?? roleBackend(for: role)
        if let profileID = ModelPreferences.selectedProfileID(for: role, backend: targetBackend),
           customProfiles.contains(where: { $0.id == profileID && $0.backend == targetBackend }) {
            return profileID
        }
        let roleModels = providerCatalog.models(for: targetBackend, role: role)
        let stored = ModelPreferences.selectedModel(for: targetBackend, role: role)
        if role == .vision || role == .grounding {
            if let stored, !stored.isEmpty {
                if roleModels.contains(where: { $0.id == stored || $0.name == stored })
                    || providerCatalog.status(for: targetBackend) == nil {
                    return stored
                }
                if roleModels.isEmpty {
                    let chatModels = providerCatalog.models(for: targetBackend, role: .chat)
                    if chatModels.contains(where: { $0.id == stored || $0.name == stored }) {
                        return stored
                    }
                }
            }
            return SelectionContext.preferredModel(for: role, in: roleModels, backend: targetBackend)?.id
                ?? roleModels.first?.id
        }
        return stored
            ?? SelectionContext.preferredModel(for: role, in: roleModels, backend: targetBackend)?.id
            ?? roleModels.first?.id
            ?? providerCatalog.status(for: targetBackend)?.defaultModel
    }

    func provider(for backend: InferenceBackend) -> any InferenceProvider {
        switch backend {
        case .piT3:
            return piHarnessRuntime.piT3Client
        case .piMaple:
            piHarnessRuntime.syncMapleWorkingDirectoryIfNeeded()
            return piHarnessRuntime.piMapleClient
        case .studioBroker:
            let desiredURL = ModelPreferences.resolvedStudioBrokerURL
            if studioBrokerClient.baseURL != desiredURL {
                studioBrokerClient = OpenAICompatClient(baseURL: desiredURL)
            }
            return studioBrokerClient
        }
    }

    /// Probes Studio Broker, T3 Pi, and T3 Maple concurrently and publishes
    /// the resulting `ProviderCatalog` and Pi worker states.
    func refreshProviders() {
        providerProbeGeneration &+= 1
        let generation = providerProbeGeneration
        isProbingProviders = true
        piHarnessRuntime.syncMapleWorkingDirectoryIfNeeded()
        let desiredURL = ModelPreferences.resolvedStudioBrokerURL
        if studioBrokerClient.baseURL != desiredURL {
            studioBrokerClient = OpenAICompatClient(baseURL: desiredURL)
        }

        let providers: [any InferenceProvider] = [
            studioBrokerClient,
            piHarnessRuntime.piT3Client,
            piHarnessRuntime.piMapleClient,
        ]

        Task { [weak self] in
            var statuses: [InferenceBackend: ProviderStatus] = [:]
            await withTaskGroup(of: (InferenceBackend, ProviderStatus).self) { group in
                for provider in providers {
                    group.addTask {
                        let status = await provider.probe()
                        return (provider.backend, status)
                    }
                }
                for await (backend, status) in group {
                    statuses[backend] = status
                }
            }
            let states = await self?.piHarnessRuntime.workerStates()
            await MainActor.run {
                guard let self, self.providerProbeGeneration == generation else { return }
                self.providerCatalog = ProviderCatalog(statuses: statuses)
                if let states {
                    self.piT3WorkerState = states.piT3
                    self.piMapleWorkerState = states.piMaple
                }
                self.isProbingProviders = false
                self.prewarmActiveHarnesses()
            }
        }
    }

    /// Warms up only the persistent Pi RPC workers (`pi-t3` / `pi-maple`) that are
    /// currently configured/active across the default engine, per-role overrides,
    /// Drive, or Advocate. Never spawns a Pi worker that is not active/configured.
    func prewarmActiveHarnesses() {
        var inUse: Set<InferenceBackend> = [activeBackend, ModelPreferences.driveBackend]
        for role in ModelRole.allCases {
            inUse.insert(roleBackend(for: role))
        }
        if let adv = advocateBackendOverride {
            inUse.insert(adv)
        }

        if inUse.contains(.piT3),
           providerCatalog.status(for: .piT3)?.ready != false {
            let piT3 = piHarnessRuntime.piT3Client
            Task.detached(priority: .utility) { [weak self] in
                await piT3.prewarm()
                await self?.refreshWorkerStates()
            }
        }

        if inUse.contains(.piMaple),
           providerCatalog.status(for: .piMaple)?.ready != false {
            piHarnessRuntime.syncMapleWorkingDirectoryIfNeeded()
            let piMaple = piHarnessRuntime.piMapleClient
            Task.detached(priority: .utility) { [weak self] in
                await piMaple.prewarm()
                await self?.refreshWorkerStates()
            }
        }
    }

    func refreshWorkerStates() {
        Task { [weak self] in
            guard let self else { return }
            let states = await self.piHarnessRuntime.workerStates()
            await MainActor.run {
                self.piT3WorkerState = states.piT3
                self.piMapleWorkerState = states.piMaple
            }
        }
    }

    func restartPiWorker(for backend: InferenceBackend) {
        guard backend == .piT3 || backend == .piMaple else { return }
        if backend == .piT3 {
            piT3WorkerState = .starting
        } else {
            piMapleWorkerState = .starting
        }
        Task { [weak self] in
            guard let self else { return }
            await self.piHarnessRuntime.restartWorker(for: backend)
            self.refreshWorkerStates()
            self.refreshProviders()
        }
    }

    func runQuickLatencyPing() {
        guard !isRunningLatencyPing else { return }
        let pingBackend = activeBackend
        isRunningLatencyPing = true
        lastPingStatus = "Pinging \(pingBackend.shortName)…"

        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.isRunningLatencyPing = false }
            let startedAt = Date()
            var targetModelId = self.selectedIdentifier(for: .chat, backend: pingBackend) ?? pingBackend.shortName

            do {
                let target = try await self.resolveTarget(role: .chat, backend: pingBackend, requiresVision: false)
                targetModelId = target.modelId
                let (_, metrics) = try await self.streamInferenceTurn(
                    target: target,
                    role: .chat,
                    messages: [.user("Reply with the single word: pong.")],
                    temperature: 0.0,
                    maxTokens: 16,
                    thinkingLevel: .off,
                    resetSession: true,
                    turnHeader: nil,
                    allowFailover: false,
                    onAccumulated: { _ in }
                )
                self.recordRecentTurn(label: "Ping", metrics: metrics, succeeded: true)
                let latencyText = metrics.ttftMs.map { String(format: "TTFT %.0f ms", $0) }
                    ?? String(format: "%.0f ms", metrics.totalMs)
                let tpsText = metrics.tokensPerSecond.map { String(format: " · %.1f tok/s", $0) } ?? ""
                self.lastPingStatus = "OK · \(latencyText)\(tpsText)"
            } catch InferenceError.cancelled, is CancellationError {
                self.lastPingStatus = "Cancelled"
            } catch let error as InferenceError {
                self.recordFailedTurn(
                    label: "Ping",
                    backend: pingBackend,
                    modelId: targetModelId,
                    startedAt: startedAt
                )
                self.lastPingStatus = "Error: \(error.localizedDescription)"
                if error.isProviderOrModelIssue { self.refreshProviders() }
            } catch {
                self.recordFailedTurn(
                    label: "Ping",
                    backend: pingBackend,
                    modelId: targetModelId,
                    startedAt: startedAt
                )
                self.lastPingStatus = "Error: \(error.localizedDescription)"
            }
        }
    }

    func saveCustomProfile(_ profile: ModelProfile) {
        do {
            try profileStore.upsert(profile)
            profileStoreError = nil
            customProfiles = profileStore.load()
            selectionRevision &+= 1
        } catch {
            profileStoreError = error.localizedDescription
            print("⚠️ Failed to save custom profile: \(error)")
        }
    }

    func deleteCustomProfile(id: String) {
        do {
            try profileStore.delete(id: id)
            profileStoreError = nil
            for backend in InferenceBackend.allCases {
                for role in ModelRole.allCases where ModelPreferences.selectedProfileID(for: role, backend: backend) == id {
                    ModelPreferences.setSelectedProfileID(nil, for: role, backend: backend)
                }
                if ModelPreferences.selectedDriveProfileID(backend: backend) == id {
                    ModelPreferences.setSelectedDriveProfileID(nil, backend: backend)
                }
            }
            customProfiles = profileStore.load()
            selectionRevision &+= 1
        } catch {
            profileStoreError = error.localizedDescription
            print("⚠️ Failed to delete custom profile: \(error)")
        }
    }

    func setDrawingEnabled(_ enabled: Bool) {
        guard enabled != drawingEnabled else { return }
        drawingEnabled = enabled
        ModelPreferences.drawingEnabled = enabled
        if !enabled { overlaySceneCoordinator.clearAssistantMarksNow() }
    }

    /// Restores per-role engine overrides and per-backend model/profile selections to defaults.
    func resetModelsToDefaults() {
        ModelPreferences.resetToDefaults()
        advocateBackendOverride = nil
        selectionRevision &+= 1
        syncChatHistoryNotchStatus()
        refreshProviders()
    }

    func clearDetectedElementLocation() {
        detectedElementScreenLocation = nil
        detectedElementDisplayFrame = nil
        detectedElementBubbleText = nil
    }

    // MARK: - Blue side-text channel

    /// Fades out and clears any blue side-text shown beside the cursor.
    func dismissSideText() {
        sideTextStreamTask?.cancel()
        sideTextStreamTask = nil
        missingVoiceAccumulatedText = ""
        missingVoiceTurnIdentifier = nil
        guard companionSideText != nil else { return }
        withAnimation(.easeOut(duration: 0.25)) { companionSideTextOpacity = 0.0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.companionSideTextOpacity == 0.0 else { return }
            self.companionSideText = nil
        }
    }

    /// Shows `message` immediately in the blue side-text bubble (updating cleanly
    /// in place without restarting typewriter animations), then auto-dismisses
    /// after `holdSeconds`.
    private func showImmediateSideText(_ message: String, holdSeconds: TimeInterval = 10.0) {
        sideTextStreamTask?.cancel()
        companionSideText = message
        if companionSideTextOpacity < 1.0 {
            withAnimation(.easeIn(duration: 0.2)) { companionSideTextOpacity = 1.0 }
        }
        sideTextStreamTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(holdSeconds * 1_000_000_000))
            if Task.isCancelled { return }
            self?.dismissSideText()
        }
    }

    /// Ensures Bengali replies are visibly shown beside the cursor when no local
    /// Bengali TTS voice is installed yet, so the companion never goes silent.
    private func presentBengaliVoiceFallbackTextIfNeeded(
        spokenText: String,
        responseLanguage: SpokenLanguage
    ) {
        guard responseLanguage == .bengali, !speechSynthesizer.hasBengaliVoice else { return }
        let cleanBengali = SpokenTextSanitizer.sanitize(spokenText)
        guard !cleanBengali.isEmpty else { return }
        let display = cleanBengali + "\n\n(Run ./scripts/fetch-bengali-voice.sh for spoken Bengali audio)"
        if companionSideText == nil {
            streamSideText(display, holdSeconds: 10, autoDismiss: true)
        } else {
            showImmediateSideText(display, holdSeconds: 10)
        }
    }

    /// Types `message` into the blue side-text bubble one character at a time
    /// (the signature streamed-text feel), holds it, then fades out — unless
    /// `autoDismiss` is false, in which case it stays until something replaces it.
    /// `onFinished` runs after the full message is on screen (used to chain the
    /// first-run intro into the screen-aware joke).
    func streamSideText(_ message: String,
                        characterInterval: TimeInterval = 0.03,
                        holdSeconds: TimeInterval = 6.0,
                        autoDismiss: Bool = true,
                        onFinished: (@MainActor () -> Void)? = nil) {
        sideTextStreamTask?.cancel()
        let characters = Array(message)
        companionSideText = ""
        companionSideTextOpacity = 0.0
        withAnimation(.easeIn(duration: 0.35)) { companionSideTextOpacity = 1.0 }

        sideTextStreamTask = Task { @MainActor [weak self] in
            guard let self else { return }
            var shown = ""
            for character in characters {
                if Task.isCancelled { return }
                shown.append(character)
                self.companionSideText = shown
                try? await Task.sleep(nanoseconds: UInt64(characterInterval * 1_000_000_000))
            }
            if Task.isCancelled { return }
            onFinished?()
            guard autoDismiss else { return }
            try? await Task.sleep(nanoseconds: UInt64(holdSeconds * 1_000_000_000))
            if Task.isCancelled { return }
            self.dismissSideText()
        }
    }

    /// Tears down active microphone capture, Advocate/System audio listeners, Live Companion,
    /// and TTS playback right before macOS sleeps so CoreAudio / AudioUnit graphs never wedge across wake.
    private func handleSystemWillSleep() {
        print("😴 System will sleep — tearing down active audio capture, listeners, Live Companion, and TTS.")
        cancelPendingClick()
        if isAdvocateActive {
            stopAdvocateMode()
        }
        if isLiveCompanionActive {
            stopLiveCompanionMode()
        }
        if isEnrollingUserVoice {
            cancelUserVoiceEnrollment()
        }
        advocateAudioListener.stop()
        systemAudioListener.stop()
        voiceSessionController.cancelActiveDictation()
        speechSynthesizer.stopPlayback()
        currentResponseTask?.cancel()
        currentResponseTask = nil
        currentResponseIdentifier = nil
        if voiceState != .idle {
            voiceState = .idle
        }
    }

    func stop() {
        willSleepCancellable?.cancel()
        willSleepCancellable = nil
        stopAdvocateMode()
        stopLiveCompanionMode()
        chatHistoryCopyResetTask?.cancel()
        chatHistoryCopyResetTask = nil
        chatHistoryCopyUserResetTask?.cancel()
        chatHistoryCopyUserResetTask = nil
        chatHistoryCopyAllResetTask?.cancel()
        chatHistoryCopyAllResetTask = nil
        chatHistoryNotchController.hide()
        voiceSessionController.stopAll()
        overlaySceneCoordinator.stopAll()
        pendingKeepFromPill = false
        pendingDriveFollowUp = nil
        currentResponseTask?.cancel()
        currentResponseTask = nil
        currentResponseIdentifier = nil
        turnRecordFlushTask?.cancel()
        turnRecordFlushTask = nil
        clickFallbackTask?.cancel()
        clickFallbackTask = nil
        sketchExpiryTask?.cancel()
        sketchExpiryTask = nil
        sideTextStreamTask?.cancel()
        sideTextStreamTask = nil
        mediaAgentRun?.interrupt(.pushToTalk)
        mediaAgentRun?.dismiss()
        draftAgentRun?.interrupt()
        draftAgentRun?.dismiss()
        driveAgentRun?.stop()
        driveAgentRun?.dismiss()
        isDriving = false
        cancelPendingMarks()
        accessibilityCheckTimer?.invalidate()
        accessibilityCheckTimer = nil
        let runtime = piHarnessRuntime
        Task { await runtime.shutdownAll() }
    }

    func requestAccessibilityPermission() {
        WindowPositionManager.requestAccessibilityPermission()
        refreshAllPermissions()
        schedulePermissionRefreshesAfterAccessibilityRequest()
    }

    func requestScreenRecordingPermission() {
        let destination = WindowPositionManager.requestScreenRecordingPermission()
        if destination != .alreadyGranted {
            markScreenRecordingGrantPendingFreshProcess()
        }
        refreshAllPermissions()
        schedulePermissionRefreshesAfterScreenRecordingRequest()
        if destination != .alreadyGranted {
            scheduleAutomaticRelaunchAfterScreenRecordingGrant()
        }
    }

    func refreshAllPermissions() {
        let hadAllPermissionsBeforeRefresh = allPermissionsGranted
        UserDefaults.standard.removeObject(forKey: "hasScreenContentPermission")

        let currentlyHasAccessibility = WindowPositionManager.hasAccessibilityPermission()
        hasAccessibilityPermission = currentlyHasAccessibility

        voiceSessionController.setShortcutMonitoringActive(currentlyHasAccessibility)

        let currentlyHasScreenRecording = WindowPositionManager.hasScreenRecordingPermission()
        let hadPreviouslyConfirmedScreenRecording = WindowPositionManager.hasPreviouslyConfirmedScreenRecordingPermission()
        hasScreenRecordingPermission = currentlyHasScreenRecording || hadPreviouslyConfirmedScreenRecording
        if hasScreenRecordingPermission {
            clearPendingScreenRecordingFreshProcess()
        }
        // Trust System Settings: whenever the fast cached check isn't already a
        // definite "yes", ask the OS directly (via ScreenCaptureKit) whether we
        // can actually capture, and reconcile in both directions. This flips the
        // app to "granted" the moment a grant made while running takes effect —
        // even though CGPreflightScreenCaptureAccess() is still returning a stale
        // false — and flips it back to "not granted" if the grant was revoked.
        if !currentlyHasScreenRecording {
            reconcileScreenRecordingPermissionWithSystem()
        }

        let micAuthStatus = AVCaptureDevice.authorizationStatus(for: .audio)
        hasMicrophonePermission = micAuthStatus == .authorized

        if !hadAllPermissionsBeforeRefresh
            && allPermissionsGranted
            && !isOverlayVisible
            && isClickyCursorEnabled {
            presentOverlayAndIntroIfNeeded()
        }
    }

    func refreshPermissionsAfterAppBecameActive() {
        refreshAllPermissions()
        guard UserDefaults.standard.bool(forKey: pendingScreenRecordingFreshProcessKey),
              !hasScreenRecordingPermission else { return }
        hasScheduledAutomaticScreenRecordingRelaunch = false
        scheduleAutomaticRelaunchAfterScreenRecordingGrant()
    }

    private func schedulePermissionRefreshesAfterAccessibilityRequest() {
        for delay in [0.4, 1.5, 3.0, 6.0, 10.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refreshAllPermissions()
            }
        }
    }

    private func schedulePermissionRefreshesAfterScreenRecordingRequest() {
        for delay in [0.6, 2.0, 5.0, 10.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                self?.refreshAllPermissions()
            }
        }
    }

    private var hasScheduledAutomaticScreenRecordingRelaunch = false
    private let pendingScreenRecordingFreshProcessKey = "pendingScreenRecordingFreshProcess"
    private let pendingScreenRecordingFreshProcessAttemptsKey = "pendingScreenRecordingFreshProcessAttempts"

    private func scheduleAutomaticRelaunchAfterScreenRecordingGrant() {
        guard !hasScheduledAutomaticScreenRecordingRelaunch else { return }
        hasScheduledAutomaticScreenRecordingRelaunch = true

        DispatchQueue.main.asyncAfter(deadline: .now() + 6.0) { [weak self] in
            self?.relaunchIfScreenRecordingGrantNeedsFreshProcess()
        }
    }

    private func relaunchIfScreenRecordingGrantNeedsFreshProcess() {
        refreshAllPermissions()
        guard NSApp.isActive else {
            hasScheduledAutomaticScreenRecordingRelaunch = false
            return
        }
        guard UserDefaults.standard.bool(forKey: pendingScreenRecordingFreshProcessKey) else { return }
        guard UserDefaults.standard.integer(forKey: pendingScreenRecordingFreshProcessAttemptsKey) < 1 else { return }
        guard !hasScreenRecordingPermission, hasAccessibilityPermission, hasMicrophonePermission else { return }

        print("🔁 Screen Recording still unavailable after grant flow; relaunching LocalClicky to refresh TCC.")
        UserDefaults.standard.set(1, forKey: pendingScreenRecordingFreshProcessAttemptsKey)
        relaunchInstalledAppAndTerminate()
    }

    private func markScreenRecordingGrantPendingFreshProcess() {
        UserDefaults.standard.set(true, forKey: pendingScreenRecordingFreshProcessKey)
        UserDefaults.standard.set(0, forKey: pendingScreenRecordingFreshProcessAttemptsKey)
    }

    private func clearPendingScreenRecordingFreshProcess() {
        UserDefaults.standard.removeObject(forKey: pendingScreenRecordingFreshProcessKey)
        UserDefaults.standard.removeObject(forKey: pendingScreenRecordingFreshProcessAttemptsKey)
    }

    private func relaunchInstalledAppAndTerminate() {
        let systemAppURL = URL(fileURLWithPath: "/Applications/LocalClicky.app").standardizedFileURL
        let userAppURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/LocalClicky.app", isDirectory: true)
            .standardizedFileURL
        let currentAppURL = Bundle.main.bundleURL.standardizedFileURL

        let targetURL: URL
        if currentAppURL.pathExtension == "app",
           (currentAppURL.path == systemAppURL.path || currentAppURL.path == userAppURL.path) {
            targetURL = currentAppURL
        } else if FileManager.default.fileExists(atPath: systemAppURL.path) {
            targetURL = systemAppURL
        } else if FileManager.default.fileExists(atPath: userAppURL.path) {
            targetURL = userAppURL
        } else if currentAppURL.pathExtension == "app" {
            targetURL = currentAppURL
        } else {
            targetURL = systemAppURL
        }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "sleep 0.5; open \"$1\"", "sh", targetURL.path]
        do {
            try process.run()
        } catch {
            NSWorkspace.shared.open(targetURL)
        }
        NSApp.terminate(nil)
    }

    private var isReconcilingScreenRecordingWithSystem = false
    private var lastScreenRecordingReconcileTime = Date.distantPast

    /// Asks the OS (authoritatively, via ScreenCaptureKit) whether the app can
    /// actually read the screen right now and updates `hasScreenRecordingPermission`
    /// to match — in both directions. This is what lets the app believe System
    /// Settings over the stale `CGPreflightScreenCaptureAccess()` cache: a grant
    /// made while the app is running starts working without the preflight value
    /// ever flipping to true, and a revoked grant should drop us back to "not
    /// granted" so the Grant button reappears instead of capture silently failing.
    /// Single-flight and throttled so the 1.5 s permission poll can call it freely
    /// without spawning overlapping capture queries.
    private func reconcileScreenRecordingPermissionWithSystem() {
        guard !isReconcilingScreenRecordingWithSystem else { return }
        guard Date().timeIntervalSince(lastScreenRecordingReconcileTime) > 2.5 else { return }
        isReconcilingScreenRecordingWithSystem = true
        lastScreenRecordingReconcileTime = Date()
        Task {
            let canCapture = await WindowPositionManager.canCaptureScreenContentNow()
            await MainActor.run {
                self.isReconcilingScreenRecordingWithSystem = false
                if canCapture {
                    // The OS is letting us capture → System Settings really did
                    // grant it. Believe that even if the cached preflight value
                    // still says no.
                    if !self.hasScreenRecordingPermission {
                        print("✅ Screen Recording is actually working now (System Settings grant is active); clearing the prompt.")
                    }
                    WindowPositionManager.markScreenRecordingPermissionConfirmed()
                    let wasMissingAPermission = !self.allPermissionsGranted
                    self.hasScreenRecordingPermission = true
                    self.clearPendingScreenRecordingFreshProcess()
                    // Granting screen recording may have completed the full set —
                    // reveal the cursor/intro just as the synchronous path would.
                    if wasMissingAPermission && self.allPermissionsGranted
                        && self.isClickyCursorEnabled && !self.isOverlayVisible {
                        self.presentOverlayAndIntroIfNeeded()
                    }
                } else if !WindowPositionManager.hasScreenRecordingPermission() {
                    // The OS won't let us capture AND the cached flag agrees → the
                    // grant is gone (revoked, or it was a stale saved confirmation).
                    if WindowPositionManager.hasPreviouslyConfirmedScreenRecordingPermission() {
                        WindowPositionManager.clearPreviouslyConfirmedScreenRecordingPermission()
                        print("⚠️ Screen Recording is no longer available; cleared the saved confirmation.")
                    }
                    self.hasScreenRecordingPermission = false
                }
            }
        }
    }

    // MARK: - Private

    private func startPermissionPolling() {
        accessibilityCheckTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refreshAllPermissions() }
        }
    }

    private func bindVoiceAndShortcutControllers() {
        voiceSessionController.isTapToToggleDictationEnabled = (dictationTriggerMode == .tapToToggle)
        voiceSessionController.setLiveCompanionShortcut(liveCompanionShortcut)
        buddyDictationManager.onPartialTranscript = { [weak self] partial in
            self?.handlePartialDictationTranscript(partial)
        }
        voiceSessionController.bind(
            onAudioPower: { [weak self] powerLevel in
                self?.currentAudioPowerLevel = powerLevel
            },
            onVoiceActivity: { [weak self] isRecording, isFinalizing, isPreparing in
                self?.handleVoiceActivity(isRecording: isRecording, isFinalizing: isFinalizing, isPreparing: isPreparing)
            },
            onListeningStarted: { [weak self] in
                self?.turnTimer?.mark(.listeningStarted)
            },
            onTalkPressed: { [weak self] in
                self?.handleTalkShortcutPressed()
            },
            onTalkReleased: { [weak self] in
                self?.handleTalkShortcutReleased()
            },
            onEscapePressed: { [weak self] in
                self?.handleEscapePressed()
            },
            onAdvocateToggle: { [weak self] in
                self?.toggleAdvocateMode()
            },
            onLiveCompanionToggle: { [weak self] in
                self?.toggleLiveCompanionMode()
            }
        )
    }

    /// Stops LocalClicky talking / cancels an active response when the user taps
    /// plain Escape. Never runs when LocalClicky is completely idle and silent.
    private func handleEscapePressed() {
        let isActive = speechSynthesizer.isPlaying
            || currentResponseTask != nil
            || voiceState == .processing
            || voiceState == .responding
            || companionSideText != nil
            || overlaySceneCoordinator.assistantMarks.isShowing
            || visualStageWindowManager.isShowing
        guard isActive else { return }

        pendingKeepFromPill = false
        pendingDriveFollowUp = nil
        currentResponseTask?.cancel()
        currentResponseTask = nil
        currentResponseIdentifier = nil
        speechSynthesizer.stopPlayback()
        cancelPendingMarks()
        overlaySceneCoordinator.cancelScheduledMarksClear()
        overlaySceneCoordinator.clearAssistantMarksNow()
        discardUnkeptSketch()
        visualStageWindowManager.hide()
        cancelPendingClick()
        dismissSideText()
        setActivityStatus(nil)
        if !buddyDictationManager.isDictationInProgress {
            voiceState = .idle
            scheduleTransientHideIfNeeded()
        }
    }

    private func handleVoiceActivity(isRecording: Bool, isFinalizing: Bool, isPreparing: Bool) {
        let userIsInteracting = isRecording || isFinalizing || isPreparing
        pressCaptureLifetime.voiceActivityEmitted(isIdle: !userIsInteracting)
        if voiceState == .responding && !userIsInteracting { return }
        if isFinalizing {
            voiceState = .processing
        } else if isRecording {
            setActivityStatus(nil)
            voiceState = .listening
        } else if isPreparing {
            voiceState = .processing
        } else {
            setActivityStatus(nil)
            voiceState = .idle
            if currentResponseTask == nil {
                scheduleTransientHideIfNeeded()
            }
        }
    }

    private func prepareForShortcutPress() {
        // A press during a run is the user taking over, except while it asks: then the press
        // starts the spoken answer (the run ignores the interrupt in that state).
        mediaAgentRun?.interrupt(.pushToTalk)
        draftAgentRun?.interrupt()
        if let driveAgentRun, !driveAgentRun.isAwaitingConsent {
            driveAgentRun.stop(byTalkPress: true)
        }

        if overlaySceneCoordinator.showTransientOverlayIfNeeded(
            isClickyCursorEnabled: isClickyCursorEnabled,
            isOverlayVisible: isOverlayVisible,
            companionManager: self
        ) {
            isOverlayVisible = true
        }

        NotificationCenter.default.post(name: .clickyDismissPanel, object: nil)

        pendingKeepFromPill = false
        currentResponseTask?.cancel()
        currentResponseTask = nil
        currentResponseIdentifier = nil
        speechSynthesizer.stopPlayback()
        marksShownAtPress = assistantMarks.isShowing || markScheduler?.hasPending == true
        cancelPendingMarks()
        overlaySceneCoordinator.cancelScheduledMarksClear()
        sketchExpiryTask?.cancel()
        sketchExpiryTask = nil
        overlaySceneCoordinator.clearAssistantMarksNow()
        clearDetectedElementLocation()
        dismissSideText()
        lastResponseLatencyDescription = nil
        cancelPendingClick()
    }

    private func handleTalkShortcutPressed() {
        prepareForShortcutPress()
        if spokenLanguageMode == .bengali && !isBengaliSTTInstalled && !isSpeechServerHealthy {
            streamSideText(
                "Bengali mic needs Whisper — run ./scripts/fetch-bengali-voice.sh",
                holdSeconds: 4.5,
                autoDismiss: true
            )
        }
        inkTrail.beginStrokeIfNeeded(at: NSEvent.mouseLocation)
        beginTurnTimer()
        startPressCapture(timer: turnTimer)

        voiceSessionController.beginDictation { [weak self] finalTranscript in
            guard let self else { return }
            self.lastTranscript = finalTranscript
            self.turnTimer?.mark(.transcriptFinal)
            print("🗣️ LocalClicky received transcript: \(finalTranscript)")
            self.sendTranscriptToLocalModel(transcript: finalTranscript)
        }
    }

    private func handleTalkShortcutReleased() {
        turnTimer?.mark(.keyUp)
        // End the ink now rather than on the poll's next tick, so the hold
        // and fade start at the release.
        let inkSamples = inkTrail.endStroke(finalPoint: NSEvent.mouseLocation)
        startInkPreparation(samples: inkSamples)
        voiceSessionController.endDictation()
    }

    // MARK: - Screenshot at key press

    private func effectiveCaptureMaxLongEdge(profile: ModelProfile? = nil) -> Int? {
        profile?.maxScreenshotEdge ?? ModelPreferences.maxScreenshotEdge
    }

    /// Starts the capture the instant the key goes down so it overlaps the
    /// speaking time instead of adding to the wait after release. Only runs
    /// when a screen turn is possible; if it fails, the turn falls back to
    /// capturing after the transcript, as before.
    private func startPressCapture(timer: TurnTimer?) {
        discardPressCapture()
        pressCaptureLifetime.beginPress()
        if hasAccessibilityPermission {
            pendingSelectionTask = Task { await SelectedTextReader.readFrontmostSelection() }
        }
        if PressCapturePolicy.shouldCapture(
            textOnlyMode: isTextOnlyMode,
            screenPermissionGranted: hasScreenRecordingPermission
        ) {
            let maxLongEdge = effectiveCaptureMaxLongEdge()
            let task = Task { () -> CompanionScreenCapture? in
                guard let capture = try? await CompanionScreenCaptureUtility.captureCursorScreenAsJPEG(maxLongEdge: maxLongEdge),
                      !Task.isCancelled else { return nil }
                timer?.mark(.screenshotReady)
                return capture
            }
            pressCapture = PressCapture(
                task: task,
                startedAtNanoseconds: DispatchTime.now().uptimeNanoseconds,
                maxLongEdge: maxLongEdge
            )
        }

        let ownPid = ProcessInfo.processInfo.processIdentifier
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != ownPid {
            let targetPid = frontApp.processIdentifier
            let targetBundleID = frontApp.bundleIdentifier ?? ""
            let targetAppName = frontApp.localizedName ?? ""
            if SpeculativePrefetchPolicy.shouldPrefetchAX(
                accessibilityGranted: hasAccessibilityPermission,
                frontBundleID: targetBundleID,
                frontAppName: targetAppName
            ) {
                let captureGeneration = pressCaptureGeneration
                pendingAXPrefetchTask = Task { [weak self] in
                    let actionBackend = ActionBackends.current()
                    let isBrowser = BrowserPageContext.isSupportedBrowser(bundleIdentifier: targetBundleID)
                    let axStart = ProcessInfo.processInfo.systemUptime
                    async let windowFrameTask = actionBackend.focusedWindowFrame(pid: targetPid)
                    async let pageHostTask: String? = {
                        guard isBrowser,
                              let pageURL = await actionBackend.pageState(pid: targetPid)?.pageURL else {
                            return nil
                        }
                        return RiskGate.host(of: pageURL)
                    }()
                    async let elementsTask = actionBackend.interactiveElements(
                        pid: targetPid,
                        budget: SpeculativePrefetchPolicy.axWalkBudgetSeconds
                    )

                    let (windowFrame, pageHost, liveElements) = await (windowFrameTask, pageHostTask, elementsTask)
                    guard !Task.isCancelled else { return nil }
                    let axWalkMs = (ProcessInfo.processInfo.systemUptime - axStart) * 1000
                    let rawItems = liveElements.map { element in
                        (
                            role: element.role,
                            label: element.label,
                            value: element.value,
                            frame: element.frame,
                            canPress: !element.canSetValue,
                            canSetValue: element.canSetValue,
                            isSecure: element.isSecure
                        )
                    }
                    let indexedForSpeculation = ComputerUseRefFormatter.buildIndex(from: rawItems)
                    await MainActor.run { [weak self] in
                        guard let self,
                              !Task.isCancelled,
                              self.pressCaptureGeneration == captureGeneration else {
                            return
                        }
                        self.prefetchedAXIndexedForSpeculation = indexedForSpeculation
                        if let existingPartial = self.lastSpeculativePartialTranscript,
                           !indexedForSpeculation.isEmpty,
                           (self.latestSpeculativeIntent?.shortlistedElements.isEmpty ?? true) {
                            self.evaluateSpeculativePartial(existingPartial, at: ProcessInfo.processInfo.systemUptime)
                        }
                    }
                    return DriveInitialPrefetch(
                        pid: targetPid,
                        bundleID: targetBundleID,
                        appName: targetAppName,
                        capturedAtNanoseconds: DispatchTime.now().uptimeNanoseconds,
                        windowFrame: windowFrame,
                        pageHost: pageHost,
                        liveElements: liveElements,
                        capture: nil,
                        axWalkMs: axWalkMs
                    )
                }
            }
        }
    }

    private func discardPressCapture() {
        pressCaptureGeneration &+= 1
        pressCapture?.task.cancel()
        pressCapture = nil
        pendingInkTask?.cancel()
        pendingInkTask = nil
        pendingSelectionTask?.cancel()
        pendingSelectionTask = nil
        pendingAXPrefetchTask?.cancel()
        pendingAXPrefetchTask = nil
        clearSpeculativeIntentState()
    }

    private func clearSpeculativeIntentState() {
        latestSpeculativeIntent = nil
        lastSpeculativePartialTranscript = nil
        lastSpeculativeEvalUptime = 0
        prefetchedAXIndexedForSpeculation = []
    }

    /// Strictly read-only speculative intent & AX candidate pre-scoring during
    /// push-to-talk partial transcription. Never executes any action, never calls
    /// any LLM, and never touches keys, mouse, or clipboard.
    private func handlePartialDictationTranscript(_ partial: String) {
        let now = ProcessInfo.processInfo.systemUptime
        guard SpeculativeIntentRouter.shouldEvaluate(
            partialTranscript: partial,
            previousTranscript: lastSpeculativePartialTranscript,
            elapsedSinceLastEvalSeconds: now - lastSpeculativeEvalUptime
        ) else {
            return
        }
        evaluateSpeculativePartial(partial, at: now)
    }

    private func evaluateSpeculativePartial(_ partial: String, at now: TimeInterval) {
        let context = ConversationRouter.Context(
            visionModeSelected: !isTextOnlyMode,
            screenAvailable: hasScreenRecordingPermission,
            previousTurnUsedScreen: previousTurnUsedScreen,
            hasConversationHistory: !chatHistoryStore.entries.isEmpty,
            previousTurnWasPointing: previousTurnWasPointing,
            customSites: ModelPreferences.customSites,
            hasRecentDesktopScroll: lastDesktopScroll?.isValid(at: Date().timeIntervalSinceReferenceDate) ?? false
        )
        let snapshot = SpeculativeIntentRouter.evaluate(
            partialTranscript: partial,
            context: context,
            elements: prefetchedAXIndexedForSpeculation,
            capturedAtNanoseconds: DispatchTime.now().uptimeNanoseconds
        )
        latestSpeculativeIntent = snapshot
        lastSpeculativePartialTranscript = partial
        lastSpeculativeEvalUptime = now
    }

    /// At key up: if the user drew something real, start preparing it for the
    /// turn. Reuses the press-time capture when it is fresh and covers the ink's
    /// display; if the user moved to another monitor while holding the shortcut
    /// or held longer than `PressCapturePolicy.maxReuseAgeSeconds`, captures the
    /// display where the ink was drawn so real circles are never silently dropped.
    private func startInkPreparation(samples: [InkSample]) {
        pendingInkTask?.cancel()
        pendingInkTask = nil
        guard !InkStroke(samples: samples).isJiggle,
              let inkBounds = InkGeometry.boundingBox(samples.map(\.point)),
              PressCapturePolicy.shouldCapture(
                  textOnlyMode: isTextOnlyMode,
                  screenPermissionGranted: hasScreenRecordingPermission
              ) else { return }

        let press = pressCapture
        let canReusePress: Bool = {
            guard let press else { return false }
            let ageSeconds = Double(DispatchTime.now().uptimeNanoseconds - press.startedAtNanoseconds) / 1_000_000_000
            return PressCapturePolicy.shouldReuse(ageSeconds: ageSeconds)
        }()
        let inkCenter = CGPoint(x: inkBounds.midX, y: inkBounds.midY)
        let maxLongEdge = effectiveCaptureMaxLongEdge()
        let timer = turnTimer

        pendingInkTask = Task { [weak self] in
            guard let self else { return nil }
            var resolvedCapture: CompanionScreenCapture?
            if canReusePress, let pressCaptureValue = await press?.task.value,
               samples.contains(where: { pressCaptureValue.displayFrame.contains($0.point) }) {
                resolvedCapture = pressCaptureValue
            }
            if resolvedCapture == nil {
                resolvedCapture = try? await CompanionScreenCaptureUtility.captureDisplayAsJPEG(
                    containing: inkCenter,
                    maxLongEdge: maxLongEdge
                )
                if resolvedCapture != nil {
                    timer?.mark(.screenshotReady)
                }
            }
            guard let capture = resolvedCapture else { return nil }
            return await InkTurnPreparer.prepare(samples: samples, capture: capture,
                                                 trail: self.inkTrail, timer: timer)
        }
    }

    /// The screenshot for a screen turn: the key-press capture when it is
    /// there and fresh enough, else a new capture now (the old timing path).
    private func screenCaptureForTurn(
        claimed: PressCapture?,
        timer: TurnTimer?,
        maxLongEdge: Int? = nil
    ) async -> CompanionScreenCapture? {
        if let claimed {
            let ageSeconds = Double(DispatchTime.now().uptimeNanoseconds - claimed.startedAtNanoseconds) / 1_000_000_000
            if PressCapturePolicy.shouldReuse(ageSeconds: ageSeconds),
               let capture = await claimed.task.value {
                timer?.setScreenshotCapturedAtPress(true)
                if let maxLongEdge {
                    return await Task.detached(priority: .userInitiated) {
                        CompanionScreenCaptureUtility.capped(capture, maxLongEdge: maxLongEdge)
                    }.value
                }
                return capture
            }
        }
        timer?.setScreenshotCapturedAtPress(false)
        let resolvedEdge = maxLongEdge ?? effectiveCaptureMaxLongEdge()
        guard let capture = try? await CompanionScreenCaptureUtility.captureCursorScreenAsJPEG(maxLongEdge: resolvedEdge) else {
            return nil
        }
        timer?.mark(.screenshotReady)
        return capture
    }

    // MARK: - Turn timing

    private func beginTurnTimer() {
        flushTurnTimer()
        turnTimer = TurnTimer()
    }

    /// Writes the record of a turn that has a transcript. A press that never
    /// produced one (empty or cancelled) is dropped without a trace.
    private func writeTurnRecord(_ timer: TurnTimer, outcome: String) {
        guard timer.hasMarked(.transcriptFinal) else { return }
        let record = timer.snapshot(outcome: outcome)
        print("⏱️ turn timing: \(record.jsonLine())")
        if !TurnTimingLog.append(record) {
            print("⚠️ could not write the turn timing log")
        }
    }

    /// Writes any record still open (a turn waiting on its cursor, or one cut
    /// off by the next press) and clears the timer.
    private func flushTurnTimer() {
        turnRecordFlushTask?.cancel()
        turnRecordFlushTask = nil
        if let timer = turnTimer {
            writeTurnRecord(timer, outcome: finishedTurnOutcome ?? "interrupted")
        }
        turnTimer = nil
        finishedTurnOutcome = nil
    }

    /// Called when a turn's response task ends. A turn that pointed keeps its
    /// record open until the cursor lands, so "cursor arrival" can be in it.
    private func finishTurnTimer(_ timer: TurnTimer, outcome: String) {
        guard turnTimer === timer else { return }
        finishedTurnOutcome = outcome
        if timer.snapshot(outcome: outcome).pointParsed && !timer.hasMarked(.cursorArrival) {
            turnRecordFlushTask?.cancel()
            turnRecordFlushTask = Task { [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled else { return }
                self?.flushTurnTimer()
            }
            return
        }
        flushTurnTimer()
    }

    /// The overlay calls this when the blue cursor lands on the target.
    func noteCursorArrival() {
        if clickGate.noteArrival() { firePendingClick() }
        guard let timer = turnTimer, timer.hasMarked(.tagParsed) else { return }
        timer.mark(.cursorArrival)
        if finishedTurnOutcome != nil { flushTurnTimer() }
    }

    // MARK: - AI Response Pipeline (fully local)

    /// Submits a typed message from the Chat History notch composer through the
    /// exact same local router and inference pipeline as voice turns, honoring
    /// `speakTextChatReplies` (silent by default) and tagging the turn `.text`.
    func sendTypedChatMessage(_ rawText: String) {
        guard let normalized = ChatHistoryStore.normalizeTypedInput(rawText) else { return }

        speechSynthesizer.stopPlayback()
        cancelPendingMarks()
        overlaySceneCoordinator.cancelScheduledMarksClear()
        sketchExpiryTask?.cancel()
        sketchExpiryTask = nil
        overlaySceneCoordinator.clearAssistantMarksNow()
        clearDetectedElementLocation()
        dismissSideText()
        lastResponseLatencyDescription = nil
        cancelPendingClick()

        pendingSelectionTask?.cancel()
        if hasAccessibilityPermission {
            pendingSelectionTask = Task { await SelectedTextReader.readFrontmostSelection() }
        } else {
            pendingSelectionTask = nil
        }
        pendingAXPrefetchTask?.cancel()
        pendingAXPrefetchTask = nil
        pressCaptureGeneration &+= 1
        clearSpeculativeIntentState()

        lastTranscript = normalized
        beginTurnTimer()
        turnTimer?.mark(.transcriptFinal)
        if chatHistoryNotchController.isVisible {
            chatHistoryNotchController.expandForActiveResponse()
        }
        sendTranscriptToLocalModel(
            transcript: normalized,
            fromLiveCompanion: false,
            speakAloud: speakTextChatReplies,
            inputSource: .text
        )
    }

    /// Captures a screenshot, sends it with the transcript to the local vision
    /// model, plays the spoken answer via on-device TTS (when `speakAloud` is true),
    /// and — if the model returned a [POINT:x,y] tag — flies the blue cursor to that element.
    private func sendTranscriptToLocalModel(
        transcript: String,
        fromLiveCompanion: Bool = false,
        speakAloud: Bool = true,
        inputSource: ChatInputSource? = nil
    ) {
        let resolvedInputSource: ChatInputSource = inputSource ?? (fromLiveCompanion ? .liveCompanion : .voice)
        // While a run waits for its yes, whatever was said is the answer, not a new turn.
        if let run = mediaAgentRun, run.isAsking {
            run.answer(ConsentAnswer.parse(transcript) ?? .no)
            discardPressCapture()
            if let timer = turnTimer { finishTurnTimer(timer, outcome: "consent") }
            settleAfterAction()
            return
        }
        // The answer to "gmail or fastmail?": a turn that is only a service name finishes the draft.
        if let pending = pendingDraftRequest {
            pendingDraftRequest = nil
            if let service = EmailDraftPlanner.serviceAnswer(from: transcript) {
                discardPressCapture()
                if let timer = turnTimer { finishTurnTimer(timer, outcome: "draft") }
                pendingKeepFromPill = false
                currentResponseTask?.cancel()
                let responseIdentifier = UUID()
                currentResponseIdentifier = responseIdentifier
                currentResponseTask = Task { @MainActor [weak self] in
                    guard let self else { return }
                    defer {
                        if self.currentResponseIdentifier == responseIdentifier {
                            self.currentResponseTask = nil
                            self.currentResponseIdentifier = nil
                            self.syncChatHistoryNotchStatus()
                        }
                    }
                    await self.startDraftRun(
                        pending.withService(service),
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    self.settleAfterAction()
                }
                return
            }
        }
        // The same for the draft run's "add to the open draft?" question.
        if let run = draftAgentRun, run.isAsking {
            run.answer(ConsentAnswer.parse(transcript) ?? .no)
            discardPressCapture()
            if let timer = turnTimer { finishTurnTimer(timer, outcome: "consent") }
            settleAfterAction()
            return
        }
        // The same for a drive run's consent card.
        if let run = driveAgentRun, run.isAwaitingConsent {
            run.deliverSpokenConsent(ConsentAnswer.parse(transcript) ?? .no)
            discardPressCapture()
            if let timer = turnTimer { finishTurnTimer(timer, outcome: "consent") }
            settleAfterAction()
            return
        }
        pendingKeepFromPill = false
        currentResponseTask?.cancel()
        currentResponseTask = nil
        currentResponseIdentifier = nil
        speechSynthesizer.stopPlayback()
        cancelPendingMarks()

        let responseIdentifier = UUID()
        currentResponseIdentifier = responseIdentifier
        missingVoiceAccumulatedText = ""
        missingVoiceTurnIdentifier = responseIdentifier
        let timer = turnTimer
        let claimedPressCapture = pressCapture
        pressCapture = nil
        let claimedInk = pendingInkTask
        pendingInkTask = nil
        let claimedSelection = pendingSelectionTask
        pendingSelectionTask = nil
        let claimedAXPrefetch = pendingAXPrefetchTask
        pendingAXPrefetchTask = nil
        pressCaptureGeneration &+= 1
        let claimedSpeculativeIntent = latestSpeculativeIntent
        clearSpeculativeIntentState()
        currentResponseTask = Task {
            voiceState = .processing
            var turnOutcome = "completed"
            let inferenceStartedAt = Date()
            var inferenceTurnBackend = roleBackend(for: .chat)
            var inferenceTurnModelId = selectedIdentifier(for: .chat, backend: inferenceTurnBackend)
                ?? inferenceTurnBackend.shortName
            var inferenceTurnLabel = "Chat"
            var activeStreamingHistoryID: UUID? = nil
            var handedOffAXPrefetch = false
            defer {
                if !handedOffAXPrefetch {
                    claimedAXPrefetch?.cancel()
                }
                if let orphanedID = activeStreamingHistoryID {
                    chatHistoryStore.cancelStreamingTurn(id: orphanedID)
                    activeStreamingHistoryID = nil
                    syncChatHistoryNotchEntries()
                }
                // Marks the turn drew clear 1.5 s after the speech ends.
                if !Task.isCancelled { scheduleMarksClearAfterSpeech() }
                if let timer { finishTurnTimer(timer, outcome: Task.isCancelled ? "interrupted" : turnOutcome) }
                if currentResponseIdentifier == responseIdentifier {
                    currentResponseTask = nil
                    currentResponseIdentifier = nil
                    setActivityStatus(nil)
                    syncChatHistoryNotchStatus()
                }
                if fromLiveCompanion {
                    if speechSynthesizer.isPlaying {
                        scheduleLiveCompanionSpeechDrain()
                    } else {
                        liveCompanionOverlayModel.isThinking = false
                        liveCompanionOverlayModel.isSpeaking = false
                        syncChatHistoryNotchStatus()
                    }
                }
            }

            do {
                // Route this turn. The router decides screen vs text vs browser
                // command, so a self-contained follow-up ("add two to that")
                // doesn't trigger a screenshot + screen-grounded prompt the way
                // it used to. Browser commands are handled before any capture.
                //
                // Ink first: a stroke the user drew while holding the keys makes
                // this a screen turn whatever the words say (see InkRouting). The
                // package was started at key up, so this usually returns at once.
                let inkPackage = await claimedInk?.value
                if let inkPackage {
                    lastAXWalkMs = inkPackage.axWalkMs
                }
                let selectedText = await claimedSelection?.value
                let route = DrawingRouting.route(
                    transcript: transcript,
                    context: ConversationRouter.Context(
                        visionModeSelected: !isTextOnlyMode,
                        screenAvailable: hasScreenRecordingPermission,
                        previousTurnUsedScreen: previousTurnUsedScreen,
                        hasConversationHistory: !conversationHistory.isEmpty,
                        previousTurnWasPointing: previousTurnWasPointing,
                        customSites: ModelPreferences.customSites,
                        hasRecentDesktopScroll: lastDesktopScroll?.isValid(at: Date().timeIntervalSinceReferenceDate) ?? false,
                        hasSelectedText: SelectedTextReader.hasNonEmptySelection()
                    ),
                    hasUsableInk: inkPackage != nil,
                    drawingEnabled: drawingEnabled,
                    sketchCanvas: sketchCanvas.status
                )
                if let explicitSwitch = SpokenLanguageDetector.explicitConversationModeSwitch(in: transcript) {
                    switch explicitSwitch {
                    case .bengali:
                        if spokenLanguageMode != .bengali {
                            spokenLanguageMode = .bengali
                        }
                    case .english:
                        if spokenLanguageMode != .english {
                            spokenLanguageMode = .english
                        }
                    }
                }
                let responseLanguage = effectiveResponseLanguage(for: transcript)
                previousTurnWasPointing = (route == .screenPoint || route == .screenClick)
                let drawnAtPress = marksShownAtPress
                marksShownAtPress = false
                // An unkept sketch a key press took off the screen is forgotten by any turn that is not about it.
                if !Self.sketchRoutes.contains(route) { discardUnkeptSketch() }

                timer?.setRoute(String(describing: route))

                if inkPackage == nil,
                   let standaloneSwitch = SpokenLanguageDetector.isStandaloneLanguageSwitchCommand(transcript) {
                    claimedPressCapture?.task.cancel()
                    let confirmation: String = (standaloneSwitch == .bengali)
                        ? "হ্যাঁ, এখন থেকে আমি বাংলায় উত্তর দেব।"
                        : "sure, i'll respond in english now."
                    recordConversationExchange(
                        user: transcript,
                        assistant: confirmation,
                        routeLabel: "Language",
                        isLiveCompanion: fromLiveCompanion,
                        inputSource: resolvedInputSource
                    )
                    lastSpokenAnswer = confirmation
                    previousTurnUsedScreen = false
                    if speakAloud {
                        voiceState = .responding
                        do {
                            try await speechSynthesizer.speakText(confirmation)
                        } catch is CancellationError {
                            return
                        } catch {
                            print("⚠️ TTS error during language switch confirmation: \(error)")
                        }
                        if !Task.isCancelled {
                            presentBengaliVoiceFallbackTextIfNeeded(
                                spokenText: confirmation,
                                responseLanguage: standaloneSwitch
                            )
                        }
                        if fromLiveCompanion {
                            await drainLiveCompanionSpeechIfNeeded()
                            liveCompanionEchoGate.recordSpeechEnded()
                        }
                    }
                    settleAfterAction()
                    return
                }

                // A follow-up answer to a drive run's question continues (or cancels) that run.
                if pendingDriveFollowUp != nil {
                    if ConsentAnswer.parse(transcript) == .no {
                        claimedPressCapture?.task.cancel()
                        claimedAXPrefetch?.cancel()
                        pendingDriveFollowUp = nil
                        await speakReply(
                            "okay, i stopped.",
                            for: transcript,
                            speakAloud: speakAloud,
                            inputSource: resolvedInputSource
                        )
                        if fromLiveCompanion {
                            liveCompanionEchoGate.recordSpeechEnded()
                        }
                        settleAfterAction()
                        return
                    }
                    let canHandOffPrefetch = !fromLiveCompanion && resolvedInputSource != .text
                    if canHandOffPrefetch {
                        handedOffAXPrefetch = true
                    } else {
                        claimedPressCapture?.task.cancel()
                        claimedAXPrefetch?.cancel()
                    }
                    await handleDriveTranscript(
                        transcript,
                        fromLiveCompanion: fromLiveCompanion,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource,
                        prefetchedAXTask: canHandOffPrefetch ? claimedAXPrefetch : nil,
                        prefetchedPressCapture: canHandOffPrefetch ? claimedPressCapture : nil,
                        prefetchedSpeculativeIntent: canHandOffPrefetch ? claimedSpeculativeIntent : nil
                    )
                    settleAfterAction()
                    return
                }

                // Zero-LLM custom voice routines (`~/Library/Application Support/LocalClicky/shortcuts.md`).
                // Zero disk I/O when the file does not exist; enforces RiskGate safety on all targets.
                if inkPackage == nil,
                   let routine = VoiceRoutineRegistry.match(transcript, in: VoiceRoutineRegistry.loadIfPresent()) {
                    timer?.setRoute("voiceRoutine")
                    switch routine.action {
                    case .openURL(let url):
                        claimedPressCapture?.task.cancel()
                        claimedAXPrefetch?.cancel()
                        NSWorkspace.shared.open(url)
                        let reply = "opened \(url.host ?? url.absoluteString)."
                        recordConversationExchange(
                            user: transcript,
                            assistant: reply,
                            routeLabel: "Routine",
                            isLiveCompanion: fromLiveCompanion,
                            inputSource: resolvedInputSource
                        )
                        previousTurnUsedScreen = false
                        await speakOnly(reply, speakAloud: speakAloud)
                        if fromLiveCompanion && speakAloud {
                            await drainLiveCompanionSpeechIfNeeded()
                            liveCompanionEchoGate.recordSpeechEnded()
                        }
                        settleAfterAction()
                        return
                    case .openApp(let appName):
                        claimedPressCapture?.task.cancel()
                        claimedAXPrefetch?.cancel()
                        await handleOpenAppCommand(
                            transcript: "open \(appName)",
                            speakAloud: speakAloud,
                            inputSource: resolvedInputSource
                        )
                        settleAfterAction()
                        return
                    case .keyCombo(let combo):
                        claimedPressCapture?.task.cancel()
                        claimedAXPrefetch?.cancel()
                        let reply: String
                        if !WindowPositionManager.hasAccessibilityPermission() {
                            reply = "i need accessibility permission to send shortcuts. enable localclicky in system settings."
                        } else {
                            let keyCombo = KeyCombo(combo)
                            let pressed = await Task.detached(priority: .userInitiated) {
                                DriveInputExecutor.press(keyCombo)
                            }.value
                            reply = pressed ? "ran \(routine.phrase)." : "i couldn't send that shortcut."
                        }
                        recordConversationExchange(
                            user: transcript,
                            assistant: reply,
                            routeLabel: "Routine",
                            isLiveCompanion: fromLiveCompanion,
                            inputSource: resolvedInputSource
                        )
                        previousTurnUsedScreen = false
                        await speakOnly(reply, speakAloud: speakAloud)
                        if fromLiveCompanion && speakAloud {
                            await drainLiveCompanionSpeechIfNeeded()
                            liveCompanionEchoGate.recordSpeechEnded()
                        }
                        settleAfterAction()
                        return
                    case .driveTask(let task):
                        let canHandOffPrefetch = !fromLiveCompanion && resolvedInputSource != .text
                        if canHandOffPrefetch {
                            handedOffAXPrefetch = true
                        } else {
                            claimedPressCapture?.task.cancel()
                            claimedAXPrefetch?.cancel()
                        }
                        await handleDriveTranscript(
                            task,
                            fromLiveCompanion: fromLiveCompanion,
                            speakAloud: speakAloud,
                            inputSource: resolvedInputSource,
                            prefetchedAXTask: canHandOffPrefetch ? claimedAXPrefetch : nil,
                            prefetchedPressCapture: canHandOffPrefetch ? claimedPressCapture : nil,
                            prefetchedSpeculativeIntent: canHandOffPrefetch ? claimedSpeculativeIntent : nil
                        )
                        settleAfterAction()
                        return
                    }
                }

                if route != .computerUse {
                    claimedAXPrefetch?.cancel()
                }

                // Deterministic action requests (direct dictation, desktop
                // shortcuts/scroll/screenshot, browser nav, launching an app,
                // copying the last answer) and text-only in-place rewrites are
                // handled before any screenshot — zero images, structurally safe.
                if route == .directDictate {
                    claimedPressCapture?.task.cancel()
                    await handleDirectDictate(
                        transcript: transcript,
                        fromLiveCompanion: fromLiveCompanion,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .rewriteSelection {
                    claimedPressCapture?.task.cancel()
                    await handleRewriteSelection(
                        transcript: transcript,
                        preCapturedSelection: selectedText,
                        fromLiveCompanion: fromLiveCompanion,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .desktopCommand {
                    claimedPressCapture?.task.cancel()
                    await handleDesktopCommand(
                        transcript: transcript,
                        fromLiveCompanion: fromLiveCompanion,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .browserCommand {
                    await handleBrowserCommand(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .openApp {
                    await handleOpenAppCommand(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .copyLastAnswer {
                    await handleCopyLastAnswer(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .showText {
                    await handleShowTextCommand(
                        transcript: transcript,
                        selectedText: selectedText,
                        responseLanguage: responseLanguage,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .webReach {
                    let explicitPageRef = BrowserPageIntent.explicitlyReferencesWebPage(transcript)
                    let browserPage: BrowserPageSnapshot?
                    if explicitPageRef || BrowserPageIntent.shouldCheckAmbientBrowserPage(transcript) {
                        browserPage = await readFrontBrowserPageIfApplicable(
                            transcript: transcript,
                            route: route,
                            requireRelevanceOverlap: !explicitPageRef
                        )
                    } else {
                        browserPage = nil
                    }
                    await handleWebReachCommand(
                        transcript: transcript,
                        selectedText: selectedText,
                        inkPackage: inkPackage,
                        browserPage: browserPage,
                        responseLanguage: responseLanguage,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .setTimer {
                    await handleSetTimer(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .spotify {
                    await handleSpotifyCommand(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .playMedia {
                    await handlePlayMedia(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .draftEmail {
                    await handleDraftEmail(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .bearNote {
                    await handleBearNote(
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .refuseSend {
                    await speakReply(
                        SendGuard.refusalLine,
                        for: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .clearMarks || (visualStageWindowManager.isShowing && VisualStageIntent.wantsClose(transcript)) {
                    await handleClearMarks(
                        drawnAtPress: drawnAtPress,
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .visualStage {
                    claimedPressCapture?.task.cancel()
                    await handleVisualStage(
                        transcript: transcript,
                        responseIdentifier: responseIdentifier,
                        timer: timer,
                        startedAt: inferenceStartedAt,
                        responseLanguage: responseLanguage,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                if route == .computerUse {
                    let canHandOffPrefetch = !fromLiveCompanion && resolvedInputSource != .text
                    if canHandOffPrefetch {
                        handedOffAXPrefetch = true
                    } else {
                        claimedPressCapture?.task.cancel()
                        claimedAXPrefetch?.cancel()
                    }
                    await handleDriveTranscript(
                        transcript,
                        fromLiveCompanion: fromLiveCompanion,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource,
                        prefetchedAXTask: canHandOffPrefetch ? claimedAXPrefetch : nil,
                        prefetchedPressCapture: canHandOffPrefetch ? claimedPressCapture : nil,
                        prefetchedSpeculativeIntent: canHandOffPrefetch ? claimedSpeculativeIntent : nil
                    )
                    settleAfterAction()
                    return
                }
                if route == .keepSketch || route == .undoSketch || route == .describeSketch {
                    await handleSketchCanvasCommand(
                        route,
                        transcript: transcript,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }

                // A click turn grounds the element exactly like a pointing turn
                // (same grounding model + tag); it just also clicks at the end.
                let performClick = (route == .screenClick)
                let wantsDrawing = (route == .screenDraw)
                // A sketch marks nothing: a template figure is composed by the app, a
                // freeform one is drawn by the chat model on a 0..1000 grid (see Sketch.swift).
                // An extend is a freeform sketch turn too: the same reply format, drawn over the kept sketch.
                let wantsExtend = (route == .extendSketch)
                let wantsSketch = (route == .screenSketch || wantsExtend)
                let sketchRequest = (wantsSketch && !wantsExtend) ? SketchIntent.parse(transcript) : nil
                // Kept from the start: asked for in the request, or extending a kept sketch.
                let sketchKeptFromStart = wantsExtend || sketchRequest?.keep == true
                if wantsExtend, !sketchCanvas.beginExtend() {
                    if !speakAloud {
                        recordConversationExchange(
                            user: transcript,
                            assistant: SketchLimits.nothingDrawnSentence,
                            routeLabel: "Sketch",
                            inputSource: resolvedInputSource
                        )
                    }
                    await speakOnly(SketchLimits.nothingDrawnSentence, speakAloud: speakAloud)
                    settleAfterAction()
                    return
                }
                // However the turn ends, an extend that did not record a group is over.
                defer { sketchCanvas.finishExtend(with: nil) }
                // Conceptual sketches run without a screenshot so Studio Broker, T3 Pi, and text-only T3 Maple
                // can all draw directly on the chat role with zero VLM prefill.
                let liveWatchScreen = fromLiveCompanion && LiveCompanionPolicy.shouldAttachLiveScreenContext(
                    route: route,
                    watchScreenEnabled: liveCompanionWatchScreen
                )
                var useScreen = (route == .screen || route == .screenPoint || route == .screenClick || wantsDrawing)
                    || (liveWatchScreen && hasScreenRecordingPermission && !isTextOnlyMode)
                let wantsPointing = (route == .screenPoint || route == .screenClick)
                // A drawing turn grounds like a pointing turn: the model's
                // coordinates are in the full image, so no close-up, a tight
                // prompt and no clock context.
                let wantsGrounding = wantsPointing || wantsDrawing
                // A pointing turn with no object of its own ("point out to me again") gets the last one put into
                // the words the model sees. History stays off for it, so a refusal is never restored.
                let followUp = wantsPointing ? PointingFollowUp.resolve(transcript: transcript, lastObject: lastPointingObject) : nil
                if let followUp { lastPointingObject = followUp.object }
                let groundingTranscript = followUp?.transcript ?? transcript
                // A circle or arrow request is drawn from a point: the grounding
                // model gets the pointing prompt and the app builds the mark
                // (PointThenDraw). Other marks, and the flag off, keep the shape tags.
                var pointThenDrawKind: PointDrawKind? = wantsDrawing
                    ? DrawingIntent.pointThenDrawKind(transcript, pointThenDrawEnabled: PointThenDraw.isEnabled())
                    : nil

                var cursorScreenCapture: CompanionScreenCapture?
                var roleForTurn: ModelRole
                let resolvedTarget: ResolvedRoleTarget
                var mapleTextOnlyFallbackFromScreen = false
                var fallbackScreenOCR: String? = nil
                var fallbackScreenAppName: String? = nil
                var fallbackTextGroundingBlock: String? = nil
                var fallbackGroundingCapture: CompanionScreenCapture? = nil

                if !useScreen { claimedPressCapture?.task.cancel() }
                // With ink, the turn's screenshot is the press-time capture with
                // the stroke composited into it (same size and mapping).
                let usableInk = (useScreen && !wantsSketch) ? inkPackage : nil

                // When a supported browser (Safari, Chrome, Arc, etc.) is active/targeted
                // and this is a screen turn, explicit page reference, or relevant ambient
                // question, read the full DOM text via Accessibility (100% local, bounded
                // budget) so Q&A can answer from the whole webpage across all 3 backends —
                // even off-screen text.
                let explicitPageRef = BrowserPageIntent.explicitlyReferencesWebPage(transcript)
                let browserPage: BrowserPageSnapshot?
                if route == .screen || (route == .text && explicitPageRef) || liveWatchScreen {
                    browserPage = await readFrontBrowserPageIfApplicable(
                        transcript: transcript,
                        route: liveWatchScreen ? .screen : route,
                        requireRelevanceOverlap: false
                    )
                } else if route == .text, BrowserPageIntent.shouldCheckAmbientBrowserPage(transcript) {
                    browserPage = await readFrontBrowserPageIfApplicable(
                        transcript: transcript,
                        route: route,
                        requireRelevanceOverlap: true
                    )
                } else {
                    browserPage = nil
                }

                // Opt-in web enrichment (default false): when enabled and the question asks
                // for live/external facts not guaranteed to be on the open page, combine the
                // open page with live WebReachTool results (announces "checking the web…").
                if let browserPage,
                   ModelPreferences.autoWebSearchOnPageGap,
                   BrowserPageIntent.mayBenefitFromWebEnrichment(transcript),
                   inkPackage == nil {
                    claimedPressCapture?.task.cancel()
                    await handleWebReachCommand(
                        transcript: transcript,
                        selectedText: selectedText,
                        inkPackage: nil,
                        browserPage: browserPage,
                        responseLanguage: responseLanguage,
                        speakAloud: speakAloud,
                        inputSource: resolvedInputSource
                    )
                    settleAfterAction()
                    return
                }
                // A describe turn with ink is naming (the eval's A1FPC request: the
                // ink system prompt and mark line, no Accessibility block, no
                // history) or explain (every other question about the marked area).
                // Grounding turns keep theirs. See InkTurnPolicy.
                let inkPlan = InkTurnPolicy.plan(transcript: transcript, hasUsableInk: usableInk != nil,
                                                 wantsGrounding: wantsGrounding)
                if let inkPlan { timer?.setRoute(String(describing: route) + "+ink-\(inkPlan.kind)") }

                // Determine the role early so any profile-specific screenshot cap applies.
                // Circled explain questions route to `.grounding` (the stronger 35B
                // VLM on Studio) so dense UI/code inside the circle is read accurately.
                if useScreen {
                    if wantsPointing || wantsDrawing || inkPlan?.kind == .explain {
                        roleForTurn = .grounding
                    } else {
                        roleForTurn = .vision
                    }
                } else {
                    roleForTurn = .chat
                }
                inferenceTurnLabel = Self.recentTurnLabel(
                    wantsPointing: wantsPointing,
                    performClick: performClick,
                    wantsDrawing: wantsDrawing,
                    wantsSketch: wantsSketch,
                    useScreen: useScreen
                )
                do {
                    resolvedTarget = try await resolveTargetForTurn(role: roleForTurn, requiresVision: useScreen)
                } catch InferenceError.visionUnsupported where useScreen {
                    // Generalized text-only screen, ink OCR, and AX+OCR pointing fallback
                    // across all 3 backends (Studio Broker, T3 Pi, and Strict Maple).
                    let fallbackBackend = roleBackend(for: roleForTurn)
                    if wantsGrounding && !wantsSketch {
                        setActivityStatus(.readingScreen(isCircledInk: false))
                        if let cap = await screenCaptureForTurn(
                            claimed: claimedPressCapture,
                            timer: timer,
                            maxLongEdge: 1440
                        ) {
                            fallbackGroundingCapture = cap
                            let mapping = ScreenMapping(
                                displayFrame: cap.displayFrame,
                                displayWidthInPoints: cap.displayWidthInPoints,
                                displayHeightInPoints: cap.displayHeightInPoints,
                                screenshotWidthInPixels: cap.screenshotWidthInPixels,
                                screenshotHeightInPixels: cap.screenshotHeightInPixels
                            )
                            let primaryHeight = NSScreen.screens.first?.frame.height ?? cap.displayFrame.height
                            let frontApp = NSWorkspace.shared.frontmostApplication
                            let frontPid = frontApp?.processIdentifier ?? 0
                            async let ocrBoxesTask = ScreenTextRecognizer.recognizeTextBoxes(
                                inJPEG: cap.imageData,
                                accurate: false,
                                maxBoxes: 90,
                                timeoutSeconds: 0.7
                            )
                            async let liveAXTask = Self.fetchInteractiveElements(
                                pid: frontPid,
                                budget: 0.35
                            )
                            let (ocrBoxes, liveAX) = await (ocrBoxesTask, liveAXTask)
                            let imageWidthPx = CGFloat(cap.screenshotWidthInPixels)
                            let imageHeightPx = CGFloat(cap.screenshotHeightInPixels)
                            let axTargets: [TextGroundingAXElement] = liveAX.compactMap { el in
                                let topLeftPx = mapping.imagePoint(
                                    forCGGlobalPoint: CGPoint(x: el.frame.minX, y: el.frame.minY),
                                    primaryScreenHeight: primaryHeight
                                )
                                let bottomRightPx = mapping.imagePoint(
                                    forCGGlobalPoint: CGPoint(x: el.frame.maxX, y: el.frame.maxY),
                                    primaryScreenHeight: primaryHeight
                                )
                                let centerPx = CGPoint(
                                    x: (topLeftPx.x + bottomRightPx.x) / 2,
                                    y: (topLeftPx.y + bottomRightPx.y) / 2
                                )
                                guard centerPx.x >= 0, centerPx.x <= imageWidthPx,
                                      centerPx.y >= 0, centerPx.y <= imageHeightPx else {
                                    return nil
                                }
                                let framePx = CGRect(
                                    x: min(topLeftPx.x, bottomRightPx.x),
                                    y: min(topLeftPx.y, bottomRightPx.y),
                                    width: abs(bottomRightPx.x - topLeftPx.x),
                                    height: abs(bottomRightPx.y - topLeftPx.y)
                                )
                                return TextGroundingAXElement(
                                    role: el.role,
                                    label: el.label,
                                    value: el.value,
                                    centerInImagePixels: centerPx,
                                    frameInImagePixels: framePx,
                                    isInteractive: true
                                )
                            }
                            fallbackTextGroundingBlock = TextGroundingContext.promptBlock(
                                appName: frontApp?.localizedName,
                                imageWidth: cap.screenshotWidthInPixels,
                                imageHeight: cap.screenshotHeightInPixels,
                                axElements: axTargets,
                                ocrBoxes: ocrBoxes
                            )
                            fallbackScreenAppName = frontApp?.localizedName
                        }
                    } else if usableInk == nil, browserPage == nil, !wantsGrounding, !wantsSketch {
                        if liveActivityStatus?.kind != .pageFallback {
                            setActivityStatus(.readingScreen(isCircledInk: false))
                        }
                        if let cap = await screenCaptureForTurn(
                            claimed: claimedPressCapture,
                            timer: timer,
                            maxLongEdge: 1440
                        ) {
                            let ocr = await ScreenTextRecognizer.recognizeText(
                                inJPEG: cap.imageData,
                                accurate: false,
                                maxCharacters: 2200,
                                timeoutSeconds: 0.7
                            )
                            fallbackScreenOCR = ocr.isEmpty ? nil : ocr
                            fallbackScreenAppName = NSWorkspace.shared.frontmostApplication?.localizedName
                        }
                    }
                    switch TurnTargetPlanner.decideNoVisionFallback(
                        backend: fallbackBackend,
                        wantsGrounding: wantsGrounding,
                        wantsSketch: wantsSketch,
                        hasUsableInk: usableInk != nil,
                        hasSelectedText: selectedText != nil,
                        inkOCRText: usableInk?.ocrText,
                        inkAccessibilityBlock: usableInk?.accessibilityBlock,
                        screenOCRText: fallbackScreenOCR,
                        hasBrowserPage: browserPage != nil,
                        hasTextGrounding: fallbackTextGroundingBlock != nil
                    ) {
                    case .answerAsText(let showAppTextNotice):
                        mapleTextOnlyFallbackFromScreen = true
                        useScreen = false
                        let originalRole = roleForTurn
                        roleForTurn = .chat
                        claimedPressCapture?.task.cancel()
                        let explicitStoredModel = ModelPreferences.selectedModel(for: fallbackBackend, role: originalRole)
                        let hasExplicitStoredModel: Bool = {
                            guard let explicitStoredModel, !explicitStoredModel.isEmpty else { return false }
                            if let status = providerCatalog.status(for: fallbackBackend), !status.models.isEmpty {
                                return status.models.contains {
                                    $0.id == explicitStoredModel || $0.name == explicitStoredModel
                                }
                            }
                            return true
                        }()
                        let hasExplicitRoleSelection =
                            hasExplicitStoredModel
                            || resolvedProfile(for: originalRole, backend: fallbackBackend) != nil
                        if hasExplicitRoleSelection,
                           let explicitTarget = try? await resolveTarget(
                               role: originalRole,
                               backend: fallbackBackend,
                               requiresVision: false
                           ) {
                            resolvedTarget = explicitTarget
                        } else {
                            resolvedTarget = try await resolveTarget(
                                role: .chat,
                                backend: fallbackBackend,
                                requiresVision: false
                            )
                        }
                        if showAppTextNotice {
                            let notice = fallbackTextGroundingBlock != nil
                                ? "\(fallbackBackend.shortName.lowercased()) is text-only — using AX + OCR"
                                : "\(fallbackBackend.shortName.lowercased()) is text-only — using screen text"
                            streamSideText(notice, holdSeconds: 3.5, autoDismiss: true)
                        }
                    case .refuse(let msg):
                        claimedPressCapture?.task.cancel()
                        streamSideText(msg, holdSeconds: 5, autoDismiss: true)
                        await speakReply(
                            msg,
                            for: transcript,
                            speakAloud: speakAloud,
                            inputSource: resolvedInputSource
                        )
                        settleAfterAction()
                        return
                    }
                }
                inferenceTurnBackend = resolvedTarget.backend
                inferenceTurnModelId = resolvedTarget.modelId
                let captureEdgeCap = effectiveCaptureMaxLongEdge(profile: resolvedTarget.profile)

                let screenCapture: CompanionScreenCapture?
                if mapleTextOnlyFallbackFromScreen {
                    screenCapture = nil
                } else if let usableInk {
                    if browserPage == nil, liveActivityStatus?.kind != .pageFallback {
                        setActivityStatus(.readingScreen(isCircledInk: true))
                    }
                    timer?.setScreenshotCapturedAtPress(true)
                    screenCapture = usableInk.capture
                } else if useScreen {
                    if browserPage == nil, liveActivityStatus?.kind != .pageFallback {
                        setActivityStatus(.readingScreen(isCircledInk: false))
                    }
                    screenCapture = await screenCaptureForTurn(
                        claimed: claimedPressCapture,
                        timer: timer,
                        maxLongEdge: captureEdgeCap
                    )
                } else {
                    screenCapture = nil
                }
                let activeSketchMapping: ScreenMapping? = wantsSketch
                    ? (wantsExtend ? (sketchMapping ?? activeDisplayScreenMapping()) : activeDisplayScreenMapping())
                    : nil
                if let capture = screenCapture ?? fallbackGroundingCapture {
                    cursorScreenCapture = capture
                }
                if wantsSketch, let mapping = activeSketchMapping {
                    // A figure with a template is drawn and spoken by the app, with no model call.
                    if !wantsExtend, let plan = sketchPlan(for: transcript, in: mapping) {
                        await showSketch(
                            plan,
                            transcript: transcript,
                            mapping: mapping,
                            timer: timer,
                            speakAloud: speakAloud,
                            inputSource: resolvedInputSource
                        )
                        settleAfterAction()
                        return
                    }
                    if wantsExtend, !SketchLimits.freeformEnabled {
                        if !speakAloud {
                            recordConversationExchange(
                                user: transcript,
                                assistant: SketchLimits.cannotExtendSentence,
                                routeLabel: "Sketch",
                                inputSource: resolvedInputSource
                            )
                        }
                        await speakOnly(SketchLimits.cannotExtendSentence, speakAloud: speakAloud)
                        settleAfterAction()
                        return
                    }
                }
                var turnEnvironmentContext = Self.currentEnvironmentContext()
                if liveWatchScreen {
                    turnEnvironmentContext += "\n\n" + LiveCompanionPolicy.liveScreenWatchingHint
                }
                if SelfIntrospectionIntent.isAskingAboutLocalClicky(transcript) {
                    turnEnvironmentContext += "\n\n" + LocalClickySelfGuide.promptBlock(for: currentRuntimeCapabilities())
                }
                let activeApp = activeForegroundApplication()
                let turnFrontBundleID = browserPage?.bundleIdentifier ?? activeApp?.bundleIdentifier
                var turnPageHost = BrowserPageContext.normalizedHost(from: browserPage?.url)
                if turnPageHost == nil,
                   (useScreen || wantsGrounding),
                   hasAccessibilityPermission,
                   let bundleID = turnFrontBundleID,
                   BrowserPageContext.isSupportedBrowser(bundleIdentifier: bundleID),
                   let pid = activeApp?.processIdentifier,
                   pid != 0,
                   let pageURL = await ActionBackends.current().pageState(pid: pid)?.pageURL {
                    turnPageHost = BrowserPageContext.normalizedHost(from: pageURL)
                }
                let turnUserAppSkills = loadedUserAppSkills()

                let plannedPrompt = TurnPromptPlanner.build(
                    TurnPromptInput(
                        transcript: transcript,
                        groundingTranscript: groundingTranscript,
                        wantsPointing: wantsPointing,
                        performClick: performClick,
                        wantsDrawing: wantsDrawing,
                        wantsSketch: wantsSketch,
                        wantsExtend: wantsExtend,
                        pointThenDrawKind: pointThenDrawKind,
                        inkPlan: inkPlan,
                        usableInk: usableInk.map {
                            TurnInkInput(
                                markKind: $0.markKind,
                                markerColourName: $0.markerColourName,
                                gestureSummary: $0.gestureSummary,
                                accessibilityBlock: $0.accessibilityBlock,
                                markedCropImageData: $0.markedCropImageData,
                                cleanCropImageData: $0.cropImageData,
                                ocrText: $0.ocrText,
                                contextOCRText: $0.contextOCRText
                            )
                        },
                        selectedText: selectedText,
                        screenshotImageData: screenCapture?.imageData,
                        screenshotWidthInPixels: screenCapture?.screenshotWidthInPixels ?? fallbackGroundingCapture?.screenshotWidthInPixels ?? 0,
                        screenshotHeightInPixels: screenCapture?.screenshotHeightInPixels ?? fallbackGroundingCapture?.screenshotHeightInPixels ?? 0,
                        modelId: resolvedTarget.modelId,
                        mapleTextOnlyFallbackFromScreen: mapleTextOnlyFallbackFromScreen,
                        environmentContext: turnEnvironmentContext,
                        customSystemPrompt: resolvedTarget.profile?.systemPrompt,
                        conversationHistory: conversationHistory,
                        keptSketchGroups: sketchCanvas.groups.map(\.tags),
                        baseTurnLabel: inferenceTurnLabel,
                        screenOCRText: fallbackScreenOCR,
                        screenAppName: fallbackScreenAppName,
                        browserPage: browserPage,
                        textGroundingBlock: fallbackTextGroundingBlock,
                        responseLanguage: responseLanguage,
                        frontBundleID: turnFrontBundleID,
                        pageHost: turnPageHost,
                        extraAppSkills: turnUserAppSkills
                    )
                )
                let inkCloseUpAttached = plannedPrompt.inkCloseUpAttached
                pointThenDrawKind = plannedPrompt.resolvedPointThenDrawKind
                inferenceTurnLabel = plannedPrompt.turnLabel
                let chatMessages = plannedPrompt.messages
                let windowLine = plannedPrompt.windowLineIncluded
                if let usableInk, screenCapture != nil {
                    timer?.setInk(marks: usableInk.markCount, crop: inkCloseUpAttached)
                }
                let model = resolvedTarget.modelId

                guard !Task.isCancelled else { return }

                timer?.setModel(model)
                if let capture = cursorScreenCapture {
                    timer?.setImageSize(width: capture.screenshotWidthInPixels,
                                        height: capture.screenshotHeightInPixels)
                }

                let pointingInfo = PointingTurnInfo(transcript: transcript, substitutedObject: followUp?.substitutedObject,
                                                    object: followUp?.substitutedObject ?? PointingFollowUp.object(in: transcript),
                                                    namesWindow: wantsPointing && windowLine)

                // Stream the answer and speak it sentence-by-sentence as it
                // arrives, so the companion starts talking before the whole
                // answer finishes generating. A single serial consumer task
                // speaks each ready sentence in order; the pointing tag is never
                // spoken (speakablePrefix stops at it).
                let (sentenceStream, sentenceContinuation) = AsyncStream<(clipID: Int?, text: String)>.makeStream()
                let speechProgress = StreamingSpeechProgress()
                defer { sentenceContinuation.finish() }

                let speakingTask = Task { @MainActor [weak self] in
                    var emittedSilentSketchStep = false
                    for await sentence in sentenceStream {
                        if Task.isCancelled { break }
                        guard let self else { break }
                        self.setActivityStatus(nil)
                        if !speakAloud {
                            if let clipID = sentence.clipID {
                                if wantsSketch && emittedSilentSketchStep {
                                    try? await Task.sleep(nanoseconds: 150_000_000)
                                    if Task.isCancelled { break }
                                }
                                self.markScheduler?.clipStarted(id: clipID)
                                if wantsSketch { emittedSilentSketchStep = true }
                            }
                            continue
                        }
                        if fromLiveCompanion && self.isLiveCompanionActive {
                            self.liveCompanionOverlayModel.isThinking = false
                            self.liveCompanionOverlayModel.isSpeaking = true
                            self.syncChatHistoryNotchStatus()
                        }
                        do {
                            try await self.speechSynthesizer.speakText(sentence.text, clipID: sentence.clipID)
                            timer?.mark(.firstAudio)
                        }
                        catch is CancellationError { break }
                        catch { print("⚠️ TTS error: \(error)") }
                    }
                }
                defer { speakingTask.cancel() }

                // Pointing/click turns want just a sentence + tag; describe and
                // text turns get enough room to finish a real thought (the prompt
                // still asks for brevity) so answers don't get truncated mid-word.
                let answerMaxTokens: Int = {
                    if wantsPointing || pointThenDrawKind != nil { return 130 }
                    // Up to three tag-first beat lines: tags are token-heavy.
                    if wantsDrawing { return 260 }
                    // Up to SketchLimits.maxSteps steps and maxStepTags tags (the number is justified there).
                    if wantsSketch { return SketchLimits.freeformAnswerMaxTokens }
                    if browserPage != nil { return responseLanguage == .bengali ? 600 : 480 }
                    if cursorScreenCapture == nil { return responseLanguage == .bengali ? 540 : 420 }
                    return responseLanguage == .bengali ? 420 : 320
                }()
                // Fly the cursor as soon as the tag's closing bracket streams in,
                // rather than after the stream ends. The final parse below still
                // decides: if it disagrees, the final point wins.
                // A point-then-draw turn draws the mark, so the blue cursor stays put.
                let drawFromPointKind = pointThenDrawKind
                let pointingCapture = (drawFromPointKind == nil && !wantsSketch) ? cursorScreenCapture : nil
                let pointDetector = StreamingPointDetector()
                let pointingState = TurnPointingState()
                // Ink out: each closed SHAPE or HIGHLIGHT tag is shown the moment
                // it closes. Only a drawing turn reads them.
                let drawingCapture = wantsDrawing ? cursorScreenCapture : nil
                let drawingMapping: ScreenMapping? = {
                    if wantsSketch { return activeSketchMapping }
                    if let drawingCapture { return screenMapping(for: drawingCapture) }
                    return nil
                }()
                let shapeDetector = StreamingShapeDetector()
                // Marks wait for their sentence to be spoken: a tag binds to the
                // next sentence queued after it, and shows when that clip starts.
                // A step sketch holds each step's marks for its own sentence (hold mode), because it closes a
                // step's marks as soon as the step is complete, long before the later steps are spoken.
                let scheduler: SpeechMarkSchedulerBox<ScheduledSketchItem>? = drawingMapping == nil ? nil : {
                    let box = SpeechMarkSchedulerBox<ScheduledSketchItem>(firstClipID: nextClipIDBase, holdsBoundMarks: wantsSketch)
                    nextClipIDBase += 100_000
                    return box
                }()
                defer { scheduler?.finishInput() }
                if let scheduler, let mapping = drawingMapping {
                    startMarkDriver(scheduler, mapping: mapping,
                                    timer: timer, showsLabels: wantsSketch, toKeptLayer: sketchKeptFromStart,
                                    showsBackdropPlate: wantsSketch)
                    if wantsSketch, !sketchKeptFromStart { overlaySceneCoordinator.marksHoldSeconds = SketchTiming.holdSeconds }
                }

                // A step sketch streams: each step is closed and queued the moment it is complete (the next
                // [STEP] marker has fully arrived), so step 1 is spoken and drawn while the model writes step 2.
                // Its marks close first, then its sentence is queued, so they bind to it and (hold mode) show when
                // that clip starts, never before. The canvas record is written when the stream ends.
                let sketchStream = SketchStepStream()
                let targetPixels = drawingMapping.map { (width: $0.screenshotWidthInPixels, height: $0.screenshotHeightInPixels) }
                let sketchFirstStep = OneShotFlag()
                let emitSketchStep: @Sendable (SketchStep) -> Void = { [weak self] step in
                    guard let scheduler, let targetPixels else { return }
                    // The previous kept sketch goes when the new one's first step starts, not when the reply ends.
                    if !wantsExtend, sketchFirstStep.trip() {
                        Task { @MainActor [weak self] in self?.clearKeptLayer() }
                    }
                    let shapes = SketchCanvas.pixelTags(
                        from: step.shapes,
                        imageWidth: targetPixels.width,
                        imageHeight: targetPixels.height
                    )
                    for shape in shapes { scheduler.markClosed(.drawing(.shape(shape))) }
                    let motions = SketchMotionParser.pixelTags(
                        from: step.motions,
                        imageWidth: targetPixels.width,
                        imageHeight: targetPixels.height
                    )
                    for motion in motions { scheduler.markClosed(.motion(motion)) }
                    // A step with no sentence queues none: its marks bind to the next step's sentence.
                    guard !step.sentence.isEmpty else { return }
                    sentenceContinuation.yield((clipID: scheduler.sentenceQueued(), text: step.sentence))
                }

                timer?.mark(.requestSent)
                if wantsSketch {
                    setActivityStatus(.sketching())
                } else if let browserPage {
                    setActivityStatus(
                        .browserPageReady(
                            appName: browserPage.appName,
                            characterCount: browserPage.fullText.count,
                            host: BrowserPageContext.normalizedHost(from: browserPage.url),
                            backendLabel: resolvedTarget.backend.shortName
                        )
                    )
                } else {
                    let baseContextNote: String? = usableInk != nil
                        ? "Read mark"
                        : ((screenCapture != nil || fallbackScreenOCR != nil || fallbackTextGroundingBlock != nil) ? "Read screen" : nil)
                    let contextNote: String? = responseLanguage == .bengali
                        ? (baseContextNote.map { "\($0) · বাংলা" } ?? "বাংলা")
                        : baseContextNote
                    setActivityStatus(
                        .thinking(
                            backendShortName: resolvedTarget.backend.shortName,
                            contextNote: contextNote
                        )
                    )
                }
                let isVisualStructuredTurn = useScreen || wantsSketch || wantsGrounding
                let turnThinkingLevel: ThinkingLevel = isVisualStructuredTurn ? .off : (resolvedTarget.profile?.thinkingLevel ?? .off)
                let shouldResetSession = isVisualStructuredTurn || mapleTextOnlyFallbackFromScreen || plannedPrompt.messages.count > 2
                let useExactPixelPointingCoordinates = mapleTextOnlyFallbackFromScreen
                let historyTurnID = chatHistoryStore.beginStreamingTurn(
                    userText: transcript,
                    routeLabel: inferenceTurnLabel,
                    backendShortName: resolvedTarget.backend.shortName,
                    modelName: resolvedTarget.modelId,
                    isLiveCompanion: fromLiveCompanion,
                    inputSource: resolvedInputSource
                )
                activeStreamingHistoryID = historyTurnID
                syncChatHistoryNotchEntries()
                let notchStreamThrottle = NotchStreamThrottle(minInterval: 0.08)
                let streamRouteLabel = inferenceTurnLabel
                let turnTemperature: Double = {
                    if (wantsPointing || roleForTurn == .grounding),
                       LocalModels.isDedicatedGroundingModel(resolvedTarget.modelId) {
                        return 0.0
                    }
                    return (cursorScreenCapture == nil && !wantsSketch) ? 0.7 : 0.3
                }()
                let (responseText, turnMetrics) = try await streamInferenceTurn(
                    target: resolvedTarget,
                    role: roleForTurn,
                    messages: chatMessages,
                    temperature: turnTemperature,
                    maxTokens: answerMaxTokens,
                    thinkingLevel: turnThinkingLevel,
                    resetSession: shouldResetSession,
                    turnHeader: inkPlan?.turnHeader,
                    onAccumulated: { accumulated in
                        timer?.mark(.firstToken)
                        if notchStreamThrottle.shouldEmit() {
                            let partialSnapshot = accumulated
                            Task { @MainActor [weak self] in
                                guard let self,
                                      self.currentResponseIdentifier == responseIdentifier else { return }
                                self.chatHistoryStore.updateStreamingReply(
                                    id: historyTurnID,
                                    partialRawText: partialSnapshot,
                                    routeLabel: streamRouteLabel
                                )
                                self.syncChatHistoryNotchEntries()
                            }
                        }
                        // Tags first, then sentences: a tag-first beat line
                        // delivered in one chunk must close its mark before its
                        // sentence is queued, so the mark binds to that sentence.
                        // A step sketch is read step by step (SketchStepStream, below).
                        if wantsSketch {
                            for step in sketchStream.feed(accumulated: accumulated) { emitSketchStep(step) }
                        }
                        if let scheduler, drawFromPointKind == nil, !wantsSketch {
                            for drawing in shapeDetector.feed(accumulated: accumulated) {
                                scheduler.markClosed(.drawing(drawing))
                            }
                        }
                        // A point-then-draw turn speaks its own sentence once the
                        // mark is built, not the pointing prompt's "click the...".
                        // A sketch speaks at the end, once it is known to hold a tag.
                        if drawFromPointKind == nil, !wantsSketch {
                            let speakable = SpokenTextSegmenter.speakablePrefix(accumulated)
                            if let (sentence, _) = speechProgress.advance(speakable: speakable) {
                                sentenceContinuation.yield((clipID: scheduler?.sentenceQueued(), text: sentence))
                            }
                        }
                        if let capture = pointingCapture,
                           let rawTag = pointDetector.feed(accumulated: accumulated) {
                            let tag = useExactPixelPointingCoordinates
                                ? rawTag
                                : PointingTagParser.rescaledIfNeeded(
                                    rawTag,
                                    modelId: model,
                                    imageWidth: capture.screenshotWidthInPixels,
                                    imageHeight: capture.screenshotHeightInPixels
                                )
                            if let center = tag.centerInImagePixels {
                                Task { @MainActor [weak self] in
                                    guard let self,
                                          !pointingState.isFinalized,
                                          self.currentResponseIdentifier == responseIdentifier else { return }
                                    // The tag is parsed now, so the timing is marked before the snap. The reconcile below
                                    // compares the model's own points, so it gets `center`.
                                    pointingState.earlyDispatchedImagePoint = center
                                    timer?.mark(.tagParsed)
                                    timer?.setPointParsed(true)
                                    // Snapped to the window or control the model named (at most about 150 ms).
                                    let snap = Task { @MainActor in
                                        await self.snappedImageOutcome(center, label: tag.label, info: pointingInfo, in: capture)
                                    }
                                    pointingState.earlySnap = snap
                                    let outcome = await snap.value
                                    pointingState.earlySnapOutcome = outcome
                                    guard !pointingState.isFinalized,
                                          self.currentResponseIdentifier == responseIdentifier else { return }
                                    pointingState.earlyDispatchedLocation = self.dispatchPointerFlight(toImagePoint: outcome.imagePoint, label: tag.label, in: capture)
                                }
                            }
                        }
                    }
                )
                pointingState.isFinalized = true
                recordRecentTurn(label: inferenceTurnLabel, metrics: turnMetrics, succeeded: true)

                // Circle or arrow request: build the mark from the point reply. The
                // mark closes before its sentence is queued, so it binds to it and
                // shows when that sentence starts. With no point ([POINT:none]) the
                // model's own sentence is spoken and nothing is drawn.
                var drawnFromPointSentence: String?
                if let kind = drawFromPointKind, let scheduler, let capture = cursorScreenCapture, !Task.isCancelled {
                    let rawReply = PointingTagParser.parse(from: responseText)
                    let reply = useExactPixelPointingCoordinates
                        ? rawReply
                        : PointingTagParser.rescaledIfNeeded(
                            rawReply,
                            modelId: turnMetrics.modelId,
                            imageWidth: capture.screenshotWidthInPixels,
                            imageHeight: capture.screenshotHeightInPixels
                        )
                    if let centre = reply.centerInImagePixels {
                        let plan = PointThenDraw.plan(
                            kind: kind,
                            pointInImagePixels: centre,
                            label: reply.label,
                            controlFrameInDisplayPoints: await controlFrameInDisplayPoints(atImagePoint: centre, in: capture),
                            mapping: screenMapping(for: capture))
                        scheduler.markClosed(.drawing(plan.drawing))
                        drawnFromPointSentence = plan.spokenSentence
                    }
                }

                // A tag that closed in the very last chunk. The detector never
                // returns a tag twice, so this only adds what the stream missed.
                var sketchReply: SketchReply?
                if let scheduler, !Task.isCancelled {
                    for drawing in drawFromPointKind == nil && !wantsSketch ? shapeDetector.feed(accumulated: responseText) : [] {
                        scheduler.markClosed(.drawing(drawing))
                    }
                    // A step sketch: each step's marks close, then its sentence is queued, so the marks bind to
                    // it and (hold mode) show when that sentence starts. A reply with no valid tag says so.
                    if wantsSketch {
                        // The open step is complete now. The reply read whole is the same steps the stream gave.
                        for step in sketchStream.finish(accumulated: responseText) { emitSketchStep(step) }
                        let reply = SketchStepParser.parse(responseText)
                        sketchReply = reply
                        if reply.isEmpty { drawnFromPointSentence = SketchLimits.failureSentence }
                    }
                    // A step sketch closes its marks below, with the sentences, and finishes its input there.
                    if sketchReply == nil || sketchReply?.isEmpty == true { scheduler.finishInput() }
                    timer?.setMarks(sketchReply?.tagCount ?? scheduler.closedCount)
                }

                guard !Task.isCancelled else {
                    sentenceContinuation.finish()
                    speakingTask.cancel()
                    return
                }

                let rawPointing = PointingTagParser.parse(from: responseText)
                let pointing = (!useExactPixelPointingCoordinates ? cursorScreenCapture : nil).map { capture in
                    PointingTagParser.rescaledIfNeeded(
                        rawPointing,
                        modelId: turnMetrics.modelId,
                        imageWidth: capture.screenshotWidthInPixels,
                        imageHeight: capture.screenshotHeightInPixels
                    )
                } ?? rawPointing
                // A drawing turn's words carry SHAPE and HIGHLIGHT tags too; none goes into the history.
                let spokenText = drawnFromPointSentence
                    ?? (sketchReply.map { $0.steps.map(\.sentence).filter { !$0.isEmpty }.joined(separator: " ") })
                    ?? (drawingMapping != nil ? ShapeTagParser.parse(from: responseText).spokenText : pointing.spokenText)
                if pointing.hasPoint {
                    timer?.mark(.tagParsed)
                    timer?.setPointParsed(true)
                }

                // Flush the final sentence (no trailing space, so not emitted
                // during streaming), then close the stream so the speaker drains.
                let remainder = speechProgress.remainder(
                    speakable: SpokenTextSegmenter.speakablePrefix(responseText))
                if let drawnFromPointSentence {
                    sentenceContinuation.yield((clipID: scheduler?.sentenceQueued(), text: drawnFromPointSentence))
                } else if let scheduler, let sketchReply, let mapping = drawingMapping {
                    // Store the model's 0..1000 grid tags and motions directly without re-dividing by screen size.
                    let group = SketchCanvas.groupFromGrid(
                        steps: sketchReply.steps.map(\.sentence),
                        gridTags: sketchReply.steps.flatMap(\.shapes),
                        gridMotions: sketchReply.steps.flatMap(\.motions)
                    )
                    let keepNow = sketchKeptFromStart || pendingKeepFromPill
                    pendingKeepFromPill = false
                    if wantsExtend {
                        sketchCanvas.finishExtend(with: group)
                        if keepNow { redrawKeptLayer() }
                    } else {
                        // (The old kept layer was cleared when the first step started; this turn's own kept marks stay.)
                        sketchCanvas.begin(
                            group,
                            kept: keepNow,
                            imageWidth: mapping.screenshotWidthInPixels,
                            imageHeight: mapping.screenshotHeightInPixels
                        )
                        sketchMapping = mapping
                        sketchShowsBackdropPlate = true
                        if keepNow && !sketchKeptFromStart {
                            overlaySceneCoordinator.cancelScheduledMarksClear()
                            cancelPendingMarks()
                            overlaySceneCoordinator.clearAssistantMarksNow()
                            redrawKeptLayer()
                        }
                    }
                    // Tags but not one sentence: the marks are all closed and unbound, so one sentence says it drew.
                    if SketchStepParser.needsDrawnSentence(sketchReply) {
                        sentenceContinuation.yield((clipID: scheduler.sentenceQueued(), text: SketchLimits.drawnSentence))
                    }
                    scheduler.finishInput()
                } else if !remainder.isEmpty && !wantsSketch {
                    sentenceContinuation.yield((clipID: scheduler?.sentenceQueued(), text: remainder))
                }
                sentenceContinuation.finish()

                if drawFromPointKind == nil, !wantsSketch, let capture = cursorScreenCapture {
                    var clickLocation: CGPoint?
                    var snappedPointPx: CGPoint?
                    var snapKind = "none"
                    var matchedLabel: String? = pointing.label
                    var pointingSucceeded = false
                    switch PointReconciliation.reconcile(
                        early: pointingState.earlyDispatchedImagePoint,
                        final: pointing.centerInImagePixels
                    ) {
                    case .nothing:
                        break
                    case .keepEarly:
                        pointingSucceeded = true
                        // The early flight went to the snapped point; a click goes there too.
                        if let early = pointingState.earlyDispatchedLocation {
                            clickLocation = early
                            if let outcome = pointingState.earlySnapOutcome {
                                snappedPointPx = outcome.imagePoint
                                snapKind = outcome.snapKind
                                matchedLabel = outcome.matchedLabel ?? pointing.label
                            } else if let center = pointing.centerInImagePixels {
                                snappedPointPx = center
                            }
                        } else if let snap = pointingState.earlySnap {
                            // The stream ended while the early point was being snapped: use that snap.
                            let outcome = await snap.value
                            snappedPointPx = outcome.imagePoint
                            snapKind = outcome.snapKind
                            matchedLabel = outcome.matchedLabel ?? pointing.label
                            clickLocation = dispatchPointerFlight(toImagePoint: outcome.imagePoint, label: pointing.label, in: capture)
                        } else if let center = pointing.centerInImagePixels {
                            snappedPointPx = center
                            clickLocation = dispatchPointerFlight(toImagePoint: center, label: pointing.label, in: capture)
                        }
                    case .dispatchFinal(let center):
                        pointingSucceeded = true
                        let outcome = await snappedImageOutcome(center, label: pointing.label, info: pointingInfo, in: capture)
                        snappedPointPx = outcome.imagePoint
                        snapKind = outcome.snapKind
                        matchedLabel = outcome.matchedLabel ?? pointing.label
                        clickLocation = dispatchPointerFlight(toImagePoint: outcome.imagePoint, label: pointing.label, in: capture)
                    case .earlyWithdrawn:
                        print("⚠️ The final parse has no point but the cursor already left early; not clicking.")
                    }

                    // Conditional 2-pass Crop-Zoom on .screenPoint / .screenClick vision turns when
                    // PointSnap returned .none (AX/window snap missed) and the image is large enough.
                    if wantsPointing,
                       !useExactPixelPointingCoordinates,
                       resolvedTarget.supportsVision,
                       pointingSucceeded,
                       snapKind == "none",
                       !Task.isCancelled,
                       let pass1Px = snappedPointPx ?? pointing.centerInImagePixels,
                       max(capture.screenshotWidthInPixels, capture.screenshotHeightInPixels) >= 640,
                       let refinedPx = await refinePointWithCropZoom(
                           pass1ImagePoint: pass1Px,
                           label: matchedLabel ?? pointing.label ?? pointingInfo.object,
                           userQuestion: transcript,
                           capture: capture,
                           target: resolvedTarget,
                           role: roleForTurn,
                           activeModelId: turnMetrics.modelId
                       ),
                       !Task.isCancelled {
                        let refinedOutcome = await snappedImageOutcome(
                            refinedPx,
                            label: pointing.label,
                            info: pointingInfo,
                            in: capture
                        )
                        snappedPointPx = refinedOutcome.imagePoint
                        snapKind = refinedOutcome.snapKind
                        matchedLabel = refinedOutcome.matchedLabel ?? matchedLabel
                        clickLocation = dispatchPointerFlight(
                            toImagePoint: refinedOutcome.imagePoint,
                            label: matchedLabel ?? pointing.label,
                            in: capture
                        )
                    }

                    if wantsGrounding {
                        let frame = capture.displayFrame
                        let displaySummary = "(\(Int(frame.origin.x.rounded())), \(Int(frame.origin.y.rounded()))) \(Int(frame.width.rounded()))x\(Int(frame.height.rounded()))"
                        lastPointingDiagnostic = LastPointingDiagnostic(
                            modelId: turnMetrics.modelId,
                            rawTagExcerpt: Self.extractPointTagExcerpt(from: responseText),
                            modelPointPx: pointing.centerInImagePixels,
                            snappedPointPx: snappedPointPx,
                            snapKind: snapKind,
                            matchedLabel: matchedLabel,
                            displaySummary: displaySummary,
                            succeeded: pointingSucceeded
                        )
                    }
                    // On a click turn, let the blue cursor visibly fly to the
                    // target first, then perform a real click there so the user
                    // sees exactly what's about to be clicked.
                    if performClick, let clickLocation {
                        scheduleRealClick(atGlobalAppKitPoint: clickLocation)
                    }
                }

                // A sketch records a neutral note, not its sentence, so a later chat turn has nothing to recite
                // for a drawing that is gone (or never was). lastSpokenAnswer below keeps the real sentence.
                let historyText = wantsExtend
                    ? ((scheduler?.closedCount ?? 0) > 0 ? "(added to the sketch)" : "(could not add to the sketch)")
                    : wantsSketch
                    ? SketchHistory.note(for: SketchIntent.figure(transcript) ?? .freeform("something"),
                                         drew: (scheduler?.closedCount ?? 0) > 0)
                    : spokenText
                chatHistoryStore.finishStreamingTurn(
                    id: historyTurnID,
                    finalText: historyText,
                    routeLabel: inferenceTurnLabel,
                    backendShortName: turnMetrics.backend.shortName,
                    modelName: turnMetrics.modelId,
                    latencyMs: Int(turnMetrics.totalMs.rounded())
                )
                activeStreamingHistoryID = nil
                syncChatHistoryNotchEntries()
                // Remember the answer so "copy your answer" can put it on the
                // clipboard (only real answers — not browser/app confirmations).
                let trimmedSpoken = spokenText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedSpoken.isEmpty { lastSpokenAnswer = trimmedSpoken }
                // Remember whether we actually looked at the screen, so the next
                // turn's router can read pronouns correctly.
                previousTurnUsedScreen = (cursorScreenCapture != nil)

                lastResponseLatencyDescription = formatLatencyBadge(metrics: turnMetrics)

                // Wait until every sentence has been synthesized and queued, then
                // reflect that we're speaking.
                await speakingTask.value
                if speakAloud && !Task.isCancelled {
                    presentBengaliVoiceFallbackTextIfNeeded(
                        spokenText: trimmedSpoken,
                        responseLanguage: responseLanguage
                    )
                }
                // Every sentence is with the speech client now: a step sketch's held marks wait only for its clips.
                scheduler?.markSpeechQueued()
                // Let the first mark reach the screen before the turn record is
                // written, so first_mark is the real display time. Bounded: a
                // mark is never held longer than SpeechMarkTiming.startTimeout.
                if let scheduler {
                    let give = Date().addingTimeInterval(SpeechMarkTiming.startTimeout + 0.5)
                    while scheduler.releasedCount == 0, scheduler.hasPending, !Task.isCancelled, Date() < give {
                        try? await Task.sleep(nanoseconds: 25_000_000)
                    }
                }
                if speakAloud && !spokenText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    voiceState = .responding
                }
                if fromLiveCompanion && isLiveCompanionActive {
                    await drainLiveCompanionSpeechIfNeeded()
                }
            } catch InferenceError.cancelled, is CancellationError {
                // User spoke again — response was interrupted.
                if let streamingID = activeStreamingHistoryID {
                    chatHistoryStore.cancelStreamingTurn(id: streamingID)
                    activeStreamingHistoryID = nil
                    syncChatHistoryNotchEntries()
                }
                if !buddyDictationManager.isDictationInProgress {
                    voiceState = .idle
                    scheduleTransientHideIfNeeded()
                }
            } catch let error as InferenceError {
                if let streamingID = activeStreamingHistoryID {
                    chatHistoryStore.cancelStreamingTurn(id: streamingID)
                    activeStreamingHistoryID = nil
                    syncChatHistoryNotchEntries()
                }
                turnOutcome = "error"
                recordFailedTurn(
                    label: inferenceTurnLabel,
                    backend: inferenceTurnBackend,
                    modelId: inferenceTurnModelId,
                    startedAt: inferenceStartedAt
                )
                print("⚠️ Inference error: \(error.localizedDescription)")
                if error.isProviderOrModelIssue { refreshProviders() }
                let reason = speakableInferenceError(error, backend: inferenceTurnBackend)
                if !speakAloud {
                    recordConversationExchange(
                        user: transcript,
                        assistant: reason,
                        routeLabel: inferenceTurnLabel,
                        backendShortName: inferenceTurnBackend.shortName,
                        modelName: inferenceTurnModelId,
                        isLiveCompanion: fromLiveCompanion,
                        inputSource: resolvedInputSource
                    )
                }
                streamSideText(reason, holdSeconds: 6, autoDismiss: true)
                speakErrorFallback(reason: reason, backend: inferenceTurnBackend, speakAloud: speakAloud)
            } catch {
                if let streamingID = activeStreamingHistoryID {
                    chatHistoryStore.cancelStreamingTurn(id: streamingID)
                    activeStreamingHistoryID = nil
                    syncChatHistoryNotchEntries()
                }
                turnOutcome = "error"
                recordFailedTurn(
                    label: inferenceTurnLabel,
                    backend: inferenceTurnBackend,
                    modelId: inferenceTurnModelId,
                    startedAt: inferenceStartedAt
                )
                print("⚠️ Companion response error: \(error)")
                if !speakAloud {
                    recordConversationExchange(
                        user: transcript,
                        assistant: "\(inferenceTurnBackend.displayName) hiccuped. give it another try.",
                        routeLabel: inferenceTurnLabel,
                        backendShortName: inferenceTurnBackend.shortName,
                        modelName: inferenceTurnModelId,
                        isLiveCompanion: fromLiveCompanion,
                        inputSource: resolvedInputSource
                    )
                }
                speakErrorFallback(backend: inferenceTurnBackend, speakAloud: speakAloud)
            }

            if !Task.isCancelled {
                voiceState = .idle
                scheduleTransientHideIfNeeded()
            }
        }
    }

    /// Returns the frontmost non-LocalClicky application, falling back to the
    /// topmost normal-layer on-screen window when LocalClicky's own panel or notch
    /// currently has focus.
    private func activeForegroundApplication() -> NSRunningApplication? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let frontApp = NSWorkspace.shared.frontmostApplication,
           frontApp.processIdentifier != selfPID {
            return frontApp
        }
        guard let windowList = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements],
            kCGNullWindowID
        ) as? [[String: Any]] else {
            return nil
        }
        for entry in windowList {
            guard (entry[kCGWindowLayer as String] as? Int) == 0,
                  let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber else {
                continue
            }
            let ownerPID = pid_t(pidNumber.int32Value)
            guard ownerPID != selfPID else { continue }
            if let alpha = entry[kCGWindowAlpha as String] as? Double, alpha <= 0.01 {
                continue
            }
            if let runningApp = NSRunningApplication(processIdentifier: ownerPID) {
                return runningApp
            }
        }
        return nil
    }

    /// Loads and caches user-supplied `SKILL.md` spatial hints from
    /// `~/Library/Application Support/LocalClicky/app-skills`.
    private func loadedUserAppSkills() -> [AppSkillHint] {
        let now = Date()
        if let loadedAt = userAppSkillsLoadedAt,
           now.timeIntervalSince(loadedAt) < Self.userAppSkillsRefreshInterval {
            return cachedUserAppSkills
        }
        userAppSkillsLoadedAt = now
        guard let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("LocalClicky/app-skills", isDirectory: true) else {
            cachedUserAppSkills = []
            return []
        }
        cachedUserAppSkills = AppSkillRegistry.loadUserSkills(from: dir)
        return cachedUserAppSkills
    }

    /// Inserts spoken dictation directly into the currently focused external text
    /// field with zero LLM calls and strict secure-field refusal.
    private func handleDirectDictate(
        transcript: String,
        fromLiveCompanion: Bool = false,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let confirmation: String
        if case let .directDictate(text) = VoiceWritingIntent.detect(
            transcript: transcript,
            hasSelectedText: false
        ), !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let outcome = await SelectedTextReader.insertOrReplaceFocusedText(text)
            switch outcome {
            case .appliedDirectAX, .appliedClipboardPaste:
                confirmation = "typed."
                print("⌨️ Direct dictate (\(outcome)): inserted \(text.count) chars")
            case .refusedSecureField:
                confirmation = "can't type into a password field."
                print("🔒 Direct dictate refused: focused element is a secure text field")
            case .noAccessibilityPermission:
                confirmation = "enable Accessibility to type directly."
                print("⚠️ Direct dictate blocked: Accessibility permission not granted")
            case .noFocusedElement:
                confirmation = "click into a text field first so i can type there."
                print("⚠️ Direct dictate: no focused external element")
            case .failed:
                confirmation = "i couldn't type into that field."
                print("⚠️ Direct dictate failed")
            }
        } else {
            confirmation = "i didn't catch what you wanted me to type."
        }

        await finishVoiceWritingTurn(
            transcript: transcript,
            confirmation: confirmation,
            routeLabel: "Dictate",
            fromLiveCompanion: fromLiveCompanion,
            speakAloud: speakAloud,
            inputSource: inputSource
        )
    }

    /// Rewrites currently highlighted text in place using the active text chat
    /// backend (0 images; full parity across Studio Broker, T3 Pi, and T3 Maple)
    /// and strict secure-field refusal.
    private func handleRewriteSelection(
        transcript: String,
        preCapturedSelection: SelectedTextSnapshot? = nil,
        fromLiveCompanion: Bool = false,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        guard WindowPositionManager.hasAccessibilityPermission() else {
            await finishVoiceWritingTurn(
                transcript: transcript,
                confirmation: "enable Accessibility to read and rewrite selected text.",
                routeLabel: "Rewrite",
                fromLiveCompanion: fromLiveCompanion,
                speakAloud: speakAloud,
                inputSource: inputSource
            )
            return
        }

        if SelectedTextReader.isFocusedElementSecure() {
            print("🔒 Rewrite selection refused: focused element is a secure text field")
            await finishVoiceWritingTurn(
                transcript: transcript,
                confirmation: "can't rewrite text in a password field.",
                routeLabel: "Rewrite",
                fromLiveCompanion: fromLiveCompanion,
                speakAloud: speakAloud,
                inputSource: inputSource
            )
            return
        }

        let liveSelection = await SelectedTextReader.readFrontmostSelection()
        let selection = liveSelection ?? preCapturedSelection
        let selected = selection?.text.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !selected.isEmpty else {
            await finishVoiceWritingTurn(
                transcript: transcript,
                confirmation: "select some text first so i can rewrite it.",
                routeLabel: "Rewrite",
                fromLiveCompanion: fromLiveCompanion,
                speakAloud: speakAloud,
                inputSource: inputSource
            )
            return
        }

        let instruction: String
        if case let .rewriteSelection(parsedInstruction) = VoiceWritingIntent.detect(
            transcript: transcript,
            hasSelectedText: true
        ), !parsedInstruction.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            instruction = parsedInstruction
        } else {
            instruction = transcript
        }

        voiceState = .processing
        defer { setActivityStatus(nil) }

        let startedAt = Date()
        var turnBackend = roleBackend(for: .chat)
        var turnModelId = selectedIdentifier(for: .chat, backend: turnBackend) ?? turnBackend.shortName
        var turnLatencyMs: Int?
        var rewritten = ""
        var failureMessage: String?

        let rewriteMessages = VoiceWritingIntent.buildRewriteMessages(
            selectedText: selected,
            instruction: instruction,
            preferredLanguage: spokenLanguageMode
        )

        do {
            let target = try await resolveTargetForTurn(role: .chat, requiresVision: false)
            turnBackend = target.backend
            turnModelId = target.modelId
            setActivityStatus(
                .thinking(
                    backendShortName: target.backend.shortName,
                    contextNote: "Rewriting"
                )
            )
            let (rawReply, metrics) = try await streamInferenceTurn(
                target: target,
                role: .chat,
                messages: rewriteMessages,
                temperature: 0.2,
                maxTokens: max(384, min(2048, selected.count)),
                thinkingLevel: .off,
                resetSession: true,
                turnHeader: nil,
                onAccumulated: { _ in }
            )
            turnBackend = metrics.backend
            turnModelId = metrics.modelId
            turnLatencyMs = Int(metrics.totalMs.rounded())
            recordRecentTurn(label: "Rewrite", metrics: metrics, succeeded: true)
            let withoutThinking = SpokenTextSanitizer.stripThinkingBlocks(rawReply)
            rewritten = VoiceWritingIntent.cleanRewrittenOutput(withoutThinking)
        } catch InferenceError.cancelled, is CancellationError {
            return
        } catch let error as InferenceError {
            recordFailedTurn(label: "Rewrite", backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ Rewrite selection error: \(error.localizedDescription)")
            if error.isProviderOrModelIssue { refreshProviders() }
            failureMessage = speakableInferenceError(error, backend: turnBackend)
        } catch {
            recordFailedTurn(label: "Rewrite", backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ Rewrite selection error: \(error)")
            refreshProviders()
        }

        guard !rewritten.isEmpty else {
            await finishVoiceWritingTurn(
                transcript: transcript,
                confirmation: failureMessage ?? "i couldn't rewrite that selection. try again.",
                routeLabel: "Rewrite",
                backendShortName: turnBackend.shortName,
                modelName: turnModelId,
                latencyMs: turnLatencyMs,
                fromLiveCompanion: fromLiveCompanion,
                speakAloud: speakAloud,
                inputSource: inputSource
            )
            return
        }

        let outcome = await SelectedTextReader.insertOrReplaceFocusedText(rewritten)
        let confirmation: String
        switch outcome {
        case .appliedDirectAX, .appliedClipboardPaste:
            confirmation = "updated."
            lastSpokenAnswer = rewritten
            print("✍️ Rewrite selection (\(outcome)): replaced with \(rewritten.count) chars")
        case .refusedSecureField:
            confirmation = "can't rewrite text in a password field."
            print("🔒 Rewrite selection refused on write: focused element is a secure text field")
        case .noAccessibilityPermission:
            confirmation = "enable Accessibility to type directly."
        case .noFocusedElement:
            confirmation = "i lost focus on the text field — try again while it's selected."
        case .failed:
            confirmation = "i couldn't replace the selected text."
        }

        await finishVoiceWritingTurn(
            transcript: transcript,
            confirmation: confirmation,
            routeLabel: "Rewrite",
            backendShortName: turnBackend.shortName,
            modelName: turnModelId,
            latencyMs: turnLatencyMs,
            fromLiveCompanion: fromLiveCompanion,
            speakAloud: speakAloud,
            inputSource: inputSource
        )
    }

    private func finishVoiceWritingTurn(
        transcript: String,
        confirmation: String,
        routeLabel: String,
        backendShortName: String? = nil,
        modelName: String? = nil,
        latencyMs: Int? = nil,
        fromLiveCompanion: Bool = false,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        recordConversationExchange(
            user: transcript,
            assistant: confirmation,
            routeLabel: routeLabel,
            backendShortName: backendShortName,
            modelName: modelName,
            latencyMs: latencyMs,
            isLiveCompanion: fromLiveCompanion,
            inputSource: inputSource
        )
        previousTurnUsedScreen = false

        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(confirmation) }
        catch { print("⚠️ TTS error during \(routeLabel.lowercased()): \(error)") }
        if fromLiveCompanion {
            await drainLiveCompanionSpeechIfNeeded()
            liveCompanionEchoGate.recordSpeechEnded()
        }
    }

    /// Executes a deterministic zero-LLM desktop command (tab switching, browser
    /// back/forward, zoom, scroll + repeat, cursor double/right click, or copying
    /// a screenshot to the clipboard).
    private func handleDesktopCommand(
        transcript: String,
        fromLiveCompanion: Bool = false,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let now = Date().timeIntervalSinceReferenceDate
        guard let command = DesktopCommandPlanner.plan(
            transcript: transcript,
            lastScroll: lastDesktopScroll,
            now: now
        ) else {
            let fallback = "i didn't catch which desktop command you wanted."
            recordConversationExchange(
                user: transcript,
                assistant: fallback,
                routeLabel: "Desktop",
                isLiveCompanion: fromLiveCompanion,
                inputSource: inputSource
            )
            previousTurnUsedScreen = false
            await speakOnly(fallback, speakAloud: speakAloud)
            if fromLiveCompanion && speakAloud {
                await drainLiveCompanionSpeechIfNeeded()
                liveCompanionEchoGate.recordSpeechEnded()
            }
            return
        }

        let summary: String
        switch command {
        case .nextTab, .previousTab, .selectTab, .goBack, .goForward, .zoomIn, .zoomOut, .resetZoom, .undo, .redo:
            if !WindowPositionManager.hasAccessibilityPermission() {
                summary = "i need accessibility permission to send shortcuts. enable localclicky in system settings."
            } else if let combo = command.keyCombo {
                let keyCombo = KeyCombo(combo)
                let pressed = await Task.detached(priority: .userInitiated) {
                    DriveInputExecutor.press(keyCombo)
                }.value
                summary = pressed ? command.spokenConfirmation : "i couldn't send that shortcut."
            } else {
                summary = "i couldn't map that shortcut."
            }

        case .scroll(let direction, let amount):
            if !WindowPositionManager.hasAccessibilityPermission() {
                summary = "i need accessibility permission to scroll. enable localclicky in system settings."
            } else {
                let cgPoint = ClickActionExecutor.cgGlobalPoint(fromAppKitGlobalPoint: NSEvent.mouseLocation)
                await Task.detached(priority: .userInitiated) {
                    DriveInputExecutor.scroll(direction, amount: amount, atCGGlobalPoint: cgPoint)
                }.value
                lastDesktopScroll = DesktopScrollRepeatState(
                    direction: direction,
                    amount: amount,
                    recordedAt: Date().timeIntervalSinceReferenceDate
                )
                summary = command.spokenConfirmation
            }

        case .doubleClickAtCursor:
            if !WindowPositionManager.hasAccessibilityPermission() {
                summary = "i need accessibility permission to click. enable localclicky in system settings."
            } else {
                let cgPoint = ClickActionExecutor.cgGlobalPoint(fromAppKitGlobalPoint: NSEvent.mouseLocation)
                await Task.detached(priority: .userInitiated) {
                    DriveInputExecutor.doubleClick(atCGGlobalPoint: cgPoint)
                }.value
                summary = command.spokenConfirmation
            }

        case .rightClickAtCursor:
            if !WindowPositionManager.hasAccessibilityPermission() {
                summary = "i need accessibility permission to right-click. enable localclicky in system settings."
            } else {
                let cgPoint = ClickActionExecutor.cgGlobalPoint(fromAppKitGlobalPoint: NSEvent.mouseLocation)
                await Task.detached(priority: .userInitiated) {
                    DriveInputExecutor.rightClick(atCGGlobalPoint: cgPoint)
                }.value
                summary = command.spokenConfirmation
            }

        case .copyScreenshot:
            if !hasScreenRecordingPermission {
                summary = "i need screen recording permission to copy a screenshot."
            } else {
                do {
                    let captured = try await CompanionScreenCaptureUtility.captureCursorScreenCGImage()
                    let nsImage = NSImage(cgImage: captured.cgImage, size: captured.pointSize)
                    let pasteboard = NSPasteboard.general
                    pasteboard.clearContents()
                    let wrote = pasteboard.writeObjects([nsImage])
                    summary = wrote ? command.spokenConfirmation : "i couldn't copy the screenshot to your clipboard."
                } catch {
                    print("⚠️ Desktop screenshot copy failed: \(error)")
                    summary = "i couldn't capture the screen right now."
                }
            }
        }

        recordConversationExchange(
            user: transcript,
            assistant: summary,
            routeLabel: "Desktop",
            isLiveCompanion: fromLiveCompanion,
            inputSource: inputSource
        )
        previousTurnUsedScreen = false

        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(summary) }
        catch { print("⚠️ TTS error during desktop command: \(error)") }
        if fromLiveCompanion {
            await drainLiveCompanionSpeechIfNeeded()
            liveCompanionEchoGate.recordSpeechEnded()
        }
    }

    /// Handles a spoken browser command by planning concrete URLs and opening
    /// them in the default browser, then speaking a short confirmation. Every
    /// action is plain navigation (reversible, nothing destructive), so it runs
    /// without a confirmation prompt — the executor can't do anything riskier.
    private func handleBrowserCommand(
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let plan = BrowserCommandPlanner.plan(for: transcript, customSites: ModelPreferences.customSites)
        if plan.isUnderstood {
            let opened = BrowserActionExecutor.execute(plan)
            print("🌐 Browser: opened \(opened)/\(plan.actions.count) — \(plan.actions.map { $0.label }.joined(separator: ", "))")
        }

        recordConversationExchange(
            user: transcript,
            assistant: plan.spokenSummary,
            routeLabel: "Browser",
            inputSource: inputSource
        )
        previousTurnUsedScreen = false

        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(plan.spokenSummary) }
        catch { print("⚠️ TTS error during browser command: \(error)") }
    }

    /// What the app draws for a sketch turn, or nil when the chat model should draw it
    /// (a figure with no template, with SketchLimits.freeformEnabled on).
    /// With that path off the plan is the spoken list of what the app can draw.
    /// A template is placed where the words said and sized as they said (SketchRequest).
    private func sketchPlan(for transcript: String, in mapping: ScreenMapping) -> SketchPlan? {
        let request = SketchIntent.parse(transcript)
        if let request, let plan = SketchTemplate.plan(request.figure, imageWidth: mapping.screenshotWidthInPixels,
                                                       imageHeight: mapping.screenshotHeightInPixels,
                                                       anchor: request.anchor, size: request.size, board: request.board) {
            return plan
        }
        if SketchLimits.freeformEnabled { return nil }
        return SketchPlan(drawings: [], spokenSentence: SketchTemplate.unsupportedSentence)
    }

    /// Draws a template sketch and speaks its one sentence. Every mark closes before the
    /// sentence is queued, so all of them show when that clip starts (SpeechMarkScheduler);
    /// the figure then holds SketchTiming.holdSeconds after the speech, or stays when the words kept it.
    private func showSketch(
        _ plan: SketchPlan,
        transcript: String,
        mapping: ScreenMapping,
        timer: TurnTimer?,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let scheduler = SpeechMarkSchedulerBox<ScheduledSketchItem>(firstClipID: nextClipIDBase)
        nextClipIDBase += 100_000
        let request = SketchIntent.parse(transcript)
        let keep = request?.keep == true
        // The record first (a template sketch is a sketch: "keep it" and "describe the sketch" work on it).
        if !plan.drawings.isEmpty {
            clearKeptLayer()
            let tags = plan.drawings.compactMap { drawing -> ShapeTag? in
                if case .shape(let tag) = drawing { return tag } else { return nil }
            }
            sketchCanvas.begin(SketchCanvas.group(steps: [plan.spokenSentence], pixelTags: tags,
                                                  imageWidth: mapping.screenshotWidthInPixels,
                                                  imageHeight: mapping.screenshotHeightInPixels),
                               kept: keep, imageWidth: mapping.screenshotWidthInPixels, imageHeight: mapping.screenshotHeightInPixels)
            sketchMapping = mapping
            sketchShowsBackdropPlate = false
        }
        startMarkDriver(scheduler, mapping: mapping, timer: timer, showsLabels: false, toKeptLayer: keep, showsBackdropPlate: false)
        if !keep { overlaySceneCoordinator.marksHoldSeconds = SketchTiming.holdSeconds }
        for drawing in plan.drawings { scheduler.markClosed(.drawing(drawing)) }
        let clipID = scheduler.sentenceQueued()
        scheduler.finishInput()
        timer?.setMarks(scheduler.closedCount)

        // The history holds a neutral note, not the sentence: a later chat turn recites a sentence it finds there
        // for a drawing that is gone. lastSpokenAnswer keeps the real sentence for "copy your answer".
        let note = plan.drawings.isEmpty ? "(could not draw that)" : SketchHistory.note(for: request?.figure ?? .freeform("something"))
        recordConversationExchange(user: transcript, assistant: note, routeLabel: "Sketch", inputSource: inputSource)
        lastSpokenAnswer = plan.spokenSentence
        previousTurnUsedScreen = false

        if speakAloud {
            voiceState = .responding
            do { try await speechSynthesizer.speakText(plan.spokenSentence, clipID: clipID) }
            catch { print("⚠️ TTS error during sketch: \(error)") }
        } else {
            scheduler.clipStarted(id: clipID)
        }
    }

    // MARK: - The sketch record (SketchCanvas): keep, undo, describe, clear

    /// The routes that are about the sketch. Any other turn forgets an unkept sketch a key press took off.
    private static let sketchRoutes: Set<ConversationRoute> = [.screenSketch, .keepSketch, .undoSketch, .describeSketch,
                                                                .extendSketch, .clearMarks]

    /// Speaks one sentence and nothing else.
    private func speakOnly(_ sentence: String, speakAloud: Bool = true) async {
        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(sentence) }
        catch { print("⚠️ TTS error: \(error)") }
    }

    /// The kept marks and their windows go; the record stays (the caller decides about it).
    private func clearKeptLayer() {
        overlaySceneCoordinator.clearKeptLayer()
    }

    /// Everything about the sketch is gone: kept marks, record, pending fade.
    private func clearSketchCanvas() {
        sketchExpiryTask?.cancel()
        sketchExpiryTask = nil
        clearKeptLayer()
        sketchCanvas.clear()
        sketchMapping = nil
        sketchShowsBackdropPlate = false
    }

    /// An unkept sketch is over (a key press took it off the screen and the turn is about something else,
    /// or its fade ended). A kept one stays.
    private func discardUnkeptSketch() {
        guard !sketchCanvas.kept else { return }
        guard !overlaySceneCoordinator.assistantMarks.isShowing else { return }
        sketchExpiryTask?.cancel()
        sketchExpiryTask = nil
        sketchCanvas.clear()
        sketchMapping = nil
        sketchShowsBackdropPlate = false
    }

    /// The unkept sketch fades `delay` seconds from now; its record goes with it.
    private func scheduleSketchExpiry(after delay: Double) {
        guard !sketchCanvas.isEmpty, !sketchCanvas.kept else { return }
        sketchExpiryTask?.cancel()
        sketchExpiryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.discardUnkeptSketch()
        }
    }

    /// Draws the whole record into the kept layer at once (no speech, no scheduler).
    private func redrawKeptLayer() {
        keptMarks.clearNow()
        guard let mapping = sketchMapping, !sketchCanvas.isEmpty else { keptSketchWindows.hide(); return }
        let reduceMotion = InkDisplayOptions.current().reduceMotion
        for index in sketchCanvas.groups.indices {
            for drawing in sketchCanvas.drawings(inGroup: index) {
                addMark(
                    drawing,
                    mapping: mapping,
                    showsLabels: true,
                    toKeptLayer: true,
                    reduceMotion: reduceMotion,
                    showsBackdropPlate: sketchShowsBackdropPlate
                )
            }
            for motion in sketchCanvas.motions(inGroup: index) {
                overlaySceneCoordinator.addMotion(motion, mapping: mapping, toKeptLayer: true)
            }
        }
    }

    private func keepCurrentSketch() {
        if sketchCanvas.isEmpty {
            if currentResponseTask != nil {
                pendingKeepFromPill = true
                overlaySceneCoordinator.sketchControlsPill.hide()
            }
            return
        }
        guard !sketchCanvas.kept else { return }
        sketchCanvas.keep()
        sketchExpiryTask?.cancel()
        sketchExpiryTask = nil
        overlaySceneCoordinator.cancelScheduledMarksClear()
        cancelPendingMarks()
        overlaySceneCoordinator.clearAssistantMarksNow()
        redrawKeptLayer()
    }

    private func clearCurrentSketch() {
        pendingKeepFromPill = false
        currentResponseTask?.cancel()
        currentResponseTask = nil
        currentResponseIdentifier = nil
        speechSynthesizer.stopPlayback()
        cancelPendingMarks()
        overlaySceneCoordinator.cancelScheduledMarksClear()
        overlaySceneCoordinator.clearAssistantMarksNow()
        clearSketchCanvas()
        if !buddyDictationManager.isDictationInProgress {
            voiceState = .idle
            scheduleTransientHideIfNeeded()
        }
    }

    private func handleSketchPauseToggled() {
        if overlaySceneCoordinator.assistantMarks.isPaused {
            sketchExpiryTask?.cancel()
            sketchExpiryTask = nil
        } else if !sketchCanvas.kept && !sketchCanvas.isEmpty {
            scheduleSketchExpiry(after: SketchTiming.holdSeconds + 1.0)
        }
    }

    private func handleSketchReplayed() {
        if !sketchCanvas.kept && !sketchCanvas.isEmpty {
            scheduleSketchExpiry(after: SketchTiming.holdSeconds + 1.0)
        }
    }

    /// "keep it", "undo that", "describe the sketch": answered from the record with no model call.
    private func handleSketchCanvasCommand(
        _ route: ConversationRoute,
        transcript: String? = nil,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let sentence: String
        switch route {
        case .keepSketch:
            if sketchCanvas.isEmpty {
                sentence = SketchLimits.nothingDrawnSentence
            } else if sketchCanvas.kept {
                sentence = "it is already kept. say clear to remove it."
            } else {
                // The key press took the sketch off the screen; the kept copy is drawn from the record.
                sketchCanvas.keep()
                sketchExpiryTask?.cancel()
                sketchExpiryTask = nil
                overlaySceneCoordinator.cancelScheduledMarksClear()
                cancelPendingMarks()
                overlaySceneCoordinator.clearAssistantMarksNow()
                redrawKeptLayer()
                sentence = "kept. say clear to remove it."
            }
        case .undoSketch:
            switch sketchCanvas.undo() {
            case .nothing:
                sentence = SketchLimits.nothingDrawnSentence
            case .cleared:
                clearSketchCanvas()
                sentence = "cleared."
            case .removedLast:
                redrawKeptLayer()
                sentence = "undone."
            }
        default:
            sentence = sketchCanvas.describe() ?? SketchLimits.nothingDrawnSentence
        }
        if let transcript, !speakAloud {
            recordConversationExchange(user: transcript, assistant: sentence, routeLabel: "Sketch", inputSource: inputSource)
        }
        await speakOnly(sentence, speakAloud: speakAloud)
    }

    /// "clear that": takes down what the assistant drew and says so. A key press already
    /// clears the marks, so this is the spoken confirmation of that. `drawnAtPress` says
    /// there were marks when the key went down. With nothing drawn (the sketch's 20 s hold
    /// already ended) it says so, and the turn does not fall through to chat. A kept sketch
    /// goes too: this is how it is removed.
    private func handleClearMarks(
        drawnAtPress: Bool,
        transcript: String? = nil,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let cleared = drawnAtPress || assistantMarks.isShowing || markScheduler?.hasPending == true
            || keptMarks.isShowing || !sketchCanvas.isEmpty || visualStageWindowManager.isShowing
        overlaySceneCoordinator.cancelScheduledMarksClear()
        cancelPendingMarks()
        overlaySceneCoordinator.clearAssistantMarksNow()
        clearSketchCanvas()
        visualStageWindowManager.hide()
        let confirmation = cleared ? "cleared." : SketchLimits.nothingDrawnSentence
        if let transcript, !speakAloud {
            recordConversationExchange(user: transcript, assistant: confirmation, routeLabel: "Sketch", inputSource: inputSource)
        }
        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(confirmation) }
        catch { print("⚠️ TTS error during clear: \(error)") }
    }

    /// Renders a Phase 2 offline SVG/CSS/Canvas2D interactive visual explanation on the chat role
    /// so Studio Broker, T3 Pi, and text-only T3 Maple all behave identically.
    private func handleVisualStage(
        transcript: String,
        responseIdentifier: UUID,
        timer: TurnTimer?,
        startedAt: Date,
        responseLanguage: SpokenLanguage = .english,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let stageTitle = VisualStageIntent.title(from: transcript)
        let is3D = VisualStageIntent.wants3D(transcript)
        let mouse = NSEvent.mouseLocation
        let activeScreen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let stageLabel = TurnPromptPlanner.baseTurnLabel(
            wantsPointing: false,
            performClick: false,
            wantsDrawing: false,
            wantsSketch: false,
            wantsVisualStage: true,
            useScreen: false
        )

        activeVisualStageResponseIdentifier = responseIdentifier
        defer {
            if activeVisualStageResponseIdentifier == responseIdentifier {
                activeVisualStageResponseIdentifier = nil
                setActivityStatus(nil)
            }
        }

        let onClose: @MainActor () -> Void = { [weak self] in
            self?.closeVisualStage()
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if is3D {
            visualStageWindowManager.showLiveStreaming3D(
                title: stageTitle,
                reduceMotion: reduceMotion,
                screen: activeScreen,
                onClose: onClose
            )
        } else {
            visualStageWindowManager.showLoading(
                title: stageTitle,
                is3D: false,
                screen: activeScreen,
                onClose: onClose
            )
        }

        var turnBackend = roleBackend(for: .chat)
        var turnModelId = selectedIdentifier(for: .chat, backend: turnBackend) ?? turnBackend.shortName

        let (speechStream, speechContinuation) = AsyncStream<String>.makeStream()
        let speakingTask = Task { @MainActor [weak self] in
            for await line in speechStream {
                if Task.isCancelled { break }
                guard let self else { break }
                self.setActivityStatus(nil)
                guard speakAloud else { continue }
                self.voiceState = .responding
                do {
                    try await self.speechSynthesizer.speakText(line)
                    timer?.mark(.firstAudio)
                } catch is CancellationError {
                    break
                } catch {
                    print("⚠️ TTS error during visual stage: \(error)")
                }
            }
        }
        defer {
            speechContinuation.finish()
            speakingTask.cancel()
        }

        do {
            setActivityStatus(.buildingVisualStage(is3D: is3D))
            let target = try await resolveTargetForTurn(role: .chat, requiresVision: false)
            turnBackend = target.backend
            turnModelId = target.modelId
            timer?.setModel(target.modelId)
            timer?.mark(.requestSent)

            var stageMessages: [InferenceChatMessage] = [
                .system(VisualStagePrompts.systemPrompt(is3D: is3D, responseLanguage: responseLanguage)),
            ]
            if SketchIntent.isConversationalReference(transcript) {
                for exchange in conversationHistory.suffix(2) {
                    stageMessages.append(.user(exchange.userTranscript))
                    stageMessages.append(.assistant(exchange.assistantResponse))
                }
            }
            let stageUserMessage = SpokenLanguageDetector.appendingUserTurnLanguageReminder(
                to: transcript,
                for: responseLanguage
            )
            stageMessages.append(.user(stageUserMessage))

            let earlySpeechFlag = OneShotFlag()
            let live3DStreamState = Live3DStreamState(minScanInterval: 0.12)
            let (responseText, turnMetrics) = try await streamInferenceTurn(
                target: target,
                role: .chat,
                messages: stageMessages,
                temperature: 0.35,
                maxTokens: is3D ? 3600 : 2400,
                thinkingLevel: .off,
                resetSession: true,
                turnHeader: nil,
                onAccumulated: { [weak self] accumulated in
                    timer?.mark(.firstToken)
                    if let earlyNarration = VisualStageParser.extractEarlyNarration(from: accumulated),
                       earlySpeechFlag.trip() {
                        speechContinuation.yield(earlyNarration)
                    }
                    if is3D {
                        let newPrimitives = live3DStreamState.extractNewPrimitivesIfDue(from: accumulated)
                        if !newPrimitives.isEmpty {
                            Task { @MainActor [weak self] in
                                guard let self,
                                      self.activeVisualStageResponseIdentifier == responseIdentifier else { return }
                                self.visualStageWindowManager.appendLive3DPrimitives(newPrimitives)
                            }
                        }
                    }
                }
            )
            recordRecentTurn(label: stageLabel, metrics: turnMetrics, succeeded: true)

            guard !Task.isCancelled else {
                visualStageWindowManager.hide()
                speechContinuation.finish()
                speakingTask.cancel()
                return
            }

            var parsedNarration = ""
            if let parsed = VisualStageParser.parse(responseText) {
                parsedNarration = parsed.narration
                let streamedCount = is3D ? live3DStreamState.dispatchedCount : 0
                visualStageWindowManager.render(
                    title: stageTitle,
                    htmlBody: parsed.htmlBody,
                    reduceMotion: reduceMotion,
                    is3D: is3D,
                    progressiveBuild3D: streamedCount < 3,
                    screen: activeScreen,
                    onClose: onClose
                )
                if earlySpeechFlag.trip(), !parsed.narration.isEmpty {
                    speechContinuation.yield(parsed.narration)
                }
                let stageHistoryText = parsed.narration.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "(showed interactive visual: \(stageTitle))"
                    : parsed.narration
                recordConversationExchange(
                    user: transcript,
                    assistant: stageHistoryText,
                    routeLabel: stageLabel,
                    backendShortName: turnMetrics.backend.shortName,
                    modelName: turnMetrics.modelId,
                    latencyMs: Int(turnMetrics.totalMs.rounded()),
                    inputSource: inputSource
                )
                if !parsed.narration.isEmpty {
                    lastSpokenAnswer = parsed.narration
                }
                previousTurnUsedScreen = false
                lastResponseLatencyDescription = formatLatencyBadge(metrics: turnMetrics)
            } else {
                visualStageWindowManager.hide()
                if earlySpeechFlag.isTripped {
                    speechSynthesizer.stopPlayback()
                }
                previousTurnUsedScreen = false
                let failureLine = "i could not build that animation right now."
                if !speakAloud {
                    recordConversationExchange(
                        user: transcript,
                        assistant: failureLine,
                        routeLabel: stageLabel,
                        backendShortName: turnBackend.shortName,
                        modelName: turnModelId,
                        inputSource: inputSource
                    )
                }
                speechContinuation.yield(failureLine)
            }
            speechContinuation.finish()
            await speakingTask.value
            if speakAloud && !Task.isCancelled && !parsedNarration.isEmpty {
                presentBengaliVoiceFallbackTextIfNeeded(
                    spokenText: parsedNarration,
                    responseLanguage: responseLanguage
                )
            }
        } catch InferenceError.cancelled, is CancellationError {
            visualStageWindowManager.hide()
            speechContinuation.finish()
            speakingTask.cancel()
            if !buddyDictationManager.isDictationInProgress {
                voiceState = .idle
                scheduleTransientHideIfNeeded()
            }
        } catch let error as InferenceError {
            visualStageWindowManager.hide()
            speechContinuation.finish()
            speakingTask.cancel()
            recordFailedTurn(label: stageLabel, backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ Visual stage error: \(error.localizedDescription)")
            if error.isProviderOrModelIssue { refreshProviders() }
            let reason = speakableInferenceError(error, backend: turnBackend)
            if !speakAloud {
                recordConversationExchange(
                    user: transcript,
                    assistant: reason,
                    routeLabel: stageLabel,
                    backendShortName: turnBackend.shortName,
                    modelName: turnModelId,
                    inputSource: inputSource
                )
            }
            streamSideText(reason, holdSeconds: 6, autoDismiss: true)
            speakErrorFallback(reason: reason, backend: turnBackend, speakAloud: speakAloud)
        } catch {
            visualStageWindowManager.hide()
            speechContinuation.finish()
            speakingTask.cancel()
            recordFailedTurn(label: stageLabel, backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ Visual stage error: \(error)")
            if !speakAloud {
                recordConversationExchange(
                    user: transcript,
                    assistant: "\(turnBackend.displayName) hiccuped. give it another try.",
                    routeLabel: stageLabel,
                    backendShortName: turnBackend.shortName,
                    modelName: turnModelId,
                    inputSource: inputSource
                )
            }
            speakErrorFallback(backend: turnBackend, speakAloud: speakAloud)
        }
    }

    private func closeVisualStage() {
        visualStageWindowManager.hide()
        if let activeId = activeVisualStageResponseIdentifier, activeId == currentResponseIdentifier {
            activeVisualStageResponseIdentifier = nil
            currentResponseTask?.cancel()
            currentResponseTask = nil
            currentResponseIdentifier = nil
            speechSynthesizer.stopPlayback()
            setActivityStatus(nil)
            if !buddyDictationManager.isDictationInProgress {
                voiceState = .idle
                scheduleTransientHideIfNeeded()
            }
        }
    }

    /// Returns the companion to idle after a deterministic action (browser, app
    /// launch, clipboard), matching the rest of the pipeline. Kept in one place so
    /// every action route settles the same way.
    private func settleAfterAction() {
        if !Task.isCancelled {
            setActivityStatus(nil)
            voiceState = .idle
            scheduleTransientHideIfNeeded()
        }
    }

    /// Opens a local macOS application by name ("launch spotify", "open the notes
    /// app"). Resolves the spoken name to an app that's actually installed; if
    /// nothing matches it gracefully falls back to a browser navigation for the
    /// same words (so "launch youtube", which has no app, still opens the site),
    /// and only then says it couldn't find it. Launching an installed app is as
    /// safe as double-clicking it in Finder.
    private func handleOpenAppCommand(
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let spokenName = AppCommandPlanner.appLaunchName(from: transcript) ?? transcript
        let summary: String

        if let launchedName = LocalAppLauncher.launchApp(named: spokenName) {
            summary = "opening \(launchedName.lowercased()) for you."
            print("🚀 App: launched \(launchedName)")
        } else {
            // No installed app matched — try the same words as a web destination
            // before giving up, so we still do something useful when we can.
            let browserPlan = BrowserCommandPlanner.plan(for: transcript, customSites: ModelPreferences.customSites)
            if browserPlan.isUnderstood {
                BrowserActionExecutor.execute(browserPlan)
                summary = browserPlan.spokenSummary
                print("🌐 App not found; opened web fallback for \(spokenName)")
            } else {
                summary = "i couldn't find an app called \(spokenName) on your mac."
                print("🚫 App: no match for \(spokenName)")
            }
        }

        recordConversationExchange(user: transcript, assistant: summary, routeLabel: "App", inputSource: inputSource)
        previousTurnUsedScreen = false

        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(summary) }
        catch { print("⚠️ TTS error during app command: \(error)") }
    }

    /// Copies the companion's last real spoken answer to the system clipboard.
    /// Useful right after asking it to write, translate, or summarize something.
    private func handleCopyLastAnswer(
        transcript: String? = nil,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        let summary: String
        if let answer = lastSpokenAnswer, !answer.isEmpty {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(answer, forType: .string)
            summary = "copied that to your clipboard."
            print("📋 Clipboard: copied \(answer.count) chars")
        } else {
            summary = "i don't have an answer to copy yet. ask me something first."
        }

        if let transcript, !speakAloud {
            recordConversationExchange(user: transcript, assistant: summary, routeLabel: "Clipboard", inputSource: inputSource)
        }
        previousTurnUsedScreen = false
        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(summary) }
        catch { print("⚠️ TTS error during clipboard command: \(error)") }
    }

    /// Answers a "give me X in text" command: a concise, honest answer rendered
    /// in the blue side-text beside the cursor (and spoken). Uses the fast text
    /// model; the conciseText prompt forces brevity and forbids made-up facts.
    private func handleShowTextCommand(
        transcript: String,
        selectedText: SelectedTextSnapshot? = nil,
        responseLanguage: SpokenLanguage = .english,
        inputSource: ChatInputSource = .voice
    ) async {
        voiceState = .processing
        defer { setActivityStatus(nil) }
        var answer = ""
        var failureMessage: String?
        let startedAt = Date()
        var turnBackend = roleBackend(for: .chat)
        var turnModelId = selectedIdentifier(for: .chat, backend: turnBackend) ?? turnBackend.shortName
        var turnLatencyMs: Int?
        let baseUserMessage = selectedText.map { "\(transcript)\n\n\(SelectionContext.promptBlock(for: $0))" } ?? transcript
        let userMessage = SpokenLanguageDetector.appendingUserTurnLanguageReminder(
            to: baseUserMessage,
            for: responseLanguage
        )
        let systemPrompt = SpokenLanguageDetector.appendingResponseLanguageInstruction(
            to: LocalPrompts.conciseText,
            for: responseLanguage
        )
        do {
            let target = try await resolveTargetForTurn(role: .chat, requiresVision: false)
            turnBackend = target.backend
            turnModelId = target.modelId
            setActivityStatus(
                .thinking(
                    backendShortName: target.backend.shortName,
                    contextNote: responseLanguage == .bengali ? "বাংলা" : nil
                )
            )
            let (text, metrics) = try await streamInferenceTurn(
                target: target,
                role: .chat,
                messages: [.system(systemPrompt), .user(userMessage)],
                temperature: 0.2,
                maxTokens: responseLanguage == .bengali ? 160 : 64,
                thinkingLevel: .off,
                resetSession: true,
                turnHeader: nil,
                onAccumulated: { _ in }
            )
            turnBackend = metrics.backend
            turnModelId = metrics.modelId
            turnLatencyMs = Int(metrics.totalMs.rounded())
            recordRecentTurn(label: "Text", metrics: metrics, succeeded: true)
            answer = SpokenTextSanitizer.stripThinkingBlocks(text).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch InferenceError.cancelled, is CancellationError {
            return
        } catch let error as InferenceError {
            recordFailedTurn(label: "Text", backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ give-text error: \(error.localizedDescription)")
            if error.isProviderOrModelIssue { refreshProviders() }
            failureMessage = speakableInferenceError(error, backend: turnBackend)
        } catch {
            recordFailedTurn(label: "Text", backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ give-text error: \(error)")
            refreshProviders()
        }

        previousTurnUsedScreen = false

        guard !answer.isEmpty else {
            streamSideText(failureMessage ?? "hmm, i couldn't get that one. try asking again.", holdSeconds: 5, autoDismiss: true)
            return
        }
        recordConversationExchange(
            user: transcript,
            assistant: answer,
            routeLabel: "Text",
            backendShortName: turnBackend.shortName,
            modelName: turnModelId,
            latencyMs: turnLatencyMs,
            inputSource: inputSource
        )
        lastSpokenAnswer = answer
        // The user explicitly asked for the answer *in text*, so this turn is
        // text-only: render it in the blue side-text and do NOT speak it. (Every
        // other route is voice-first; this is the one the user opts into for a
        // silent, readable answer.)
        streamSideText(answer, characterInterval: 0.02, holdSeconds: 12, autoDismiss: true)
        voiceState = .idle
    }

    // MARK: - Live activity status & browser page context (on-device Accessibility DOM read)

    private struct BrowserTargetApp {
        let pid: pid_t
        let bundleIdentifier: String
        let localizedName: String
        let isFrontmost: Bool
    }

    private func setActivityStatus(_ status: TurnActivityStatus?) {
        liveActivityStatus = status
    }

    private func recordConversationExchange(
        user: String,
        assistant: String,
        routeLabel: String = "Chat",
        backendShortName: String? = nil,
        modelName: String? = nil,
        latencyMs: Int? = nil,
        isLiveCompanion: Bool = false,
        inputSource: ChatInputSource? = nil
    ) {
        _ = chatHistoryStore.appendCompletedTurn(
            userText: user,
            assistantText: assistant,
            routeLabel: routeLabel,
            backendShortName: backendShortName,
            modelName: modelName,
            latencyMs: latencyMs,
            isLiveCompanion: isLiveCompanion,
            inputSource: inputSource
        )
        syncChatHistoryNotchEntries()
    }

    private func resolveTargetBrowserApplication(
        transcript: String,
        allowVisibleFallback: Bool
    ) -> BrowserTargetApp? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let frontApp = NSWorkspace.shared.frontmostApplication

        func visibleNormalLayerWindows() -> [(pid: pid_t, app: NSRunningApplication, bundleId: String)] {
            guard let windowList = CGWindowListCopyWindowInfo(
                [.optionOnScreenOnly, .excludeDesktopElements],
                kCGNullWindowID
            ) as? [[String: Any]] else {
                return []
            }
            var results: [(pid: pid_t, app: NSRunningApplication, bundleId: String)] = []
            for entry in windowList {
                guard (entry[kCGWindowLayer as String] as? Int) == 0,
                      let pidNumber = entry[kCGWindowOwnerPID as String] as? NSNumber else {
                    continue
                }
                let ownerPID = pid_t(pidNumber.int32Value)
                guard ownerPID != selfPID else { continue }
                guard let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                      let bounds = CGRect(dictionaryRepresentation: boundsDict),
                      bounds.width >= 280, bounds.height >= 180 else {
                    continue
                }
                guard let runningApp = NSRunningApplication(processIdentifier: ownerPID),
                      let bundleId = runningApp.bundleIdentifier,
                      !bundleId.isEmpty else {
                    continue
                }
                results.append((pid: ownerPID, app: runningApp, bundleId: bundleId))
            }
            return results
        }

        // a) Check if the user named a specific browser (e.g., "Safari", "Chrome").
        if let namedPrefix = BrowserPageIntent.namedBrowserBundlePrefix(transcript) {
            if let frontApp,
               frontApp.processIdentifier != selfPID,
               let frontBundleId = frontApp.bundleIdentifier,
               frontBundleId.lowercased().hasPrefix(namedPrefix) {
                return BrowserTargetApp(
                    pid: frontApp.processIdentifier,
                    bundleIdentifier: frontBundleId,
                    localizedName: frontApp.localizedName ?? "Browser",
                    isFrontmost: true
                )
            }
            for candidate in visibleNormalLayerWindows() {
                if candidate.bundleId.lowercased().hasPrefix(namedPrefix) {
                    return BrowserTargetApp(
                        pid: candidate.pid,
                        bundleIdentifier: candidate.bundleId,
                        localizedName: candidate.app.localizedName ?? "Browser",
                        isFrontmost: false
                    )
                }
            }
        }

        // b) Check the frontmost application (or immediately behind LocalClicky's panel / visible fallback).
        if let frontApp,
           frontApp.processIdentifier != selfPID,
           let frontBundleId = frontApp.bundleIdentifier,
           BrowserPageContext.isSupportedBrowser(bundleIdentifier: frontBundleId) {
            return BrowserTargetApp(
                pid: frontApp.processIdentifier,
                bundleIdentifier: frontBundleId,
                localizedName: frontApp.localizedName ?? "Browser",
                isFrontmost: true
            )
        }

        let frontIsSelf = (frontApp?.processIdentifier == selfPID)
        if frontIsSelf || allowVisibleFallback {
            let windows = visibleNormalLayerWindows()
            if frontIsSelf, let topmost = windows.first {
                if BrowserPageContext.isSupportedBrowser(bundleIdentifier: topmost.bundleId) {
                    return BrowserTargetApp(
                        pid: topmost.pid,
                        bundleIdentifier: topmost.bundleId,
                        localizedName: topmost.app.localizedName ?? "Browser",
                        isFrontmost: true
                    )
                }
                if !allowVisibleFallback {
                    return nil
                }
            }
            if allowVisibleFallback {
                for candidate in windows {
                    if BrowserPageContext.isSupportedBrowser(bundleIdentifier: candidate.bundleId) {
                        return BrowserTargetApp(
                            pid: candidate.pid,
                            bundleIdentifier: candidate.bundleId,
                            localizedName: candidate.app.localizedName ?? "Browser",
                            isFrontmost: false
                        )
                    }
                }
            }
        }

        // c) No matching browser found.
        return nil
    }

    private func readFrontBrowserPageIfApplicable(
        transcript: String,
        route: ConversationRoute,
        requireRelevanceOverlap: Bool = false
    ) async -> BrowserPageSnapshot? {
        let explicitRef = BrowserPageIntent.explicitlyReferencesWebPage(transcript)
        guard let target = resolveTargetBrowserApplication(
            transcript: transcript,
            allowVisibleFallback: explicitRef
        ) else {
            return nil
        }
        // Ambient checks ONLY inspect the frontmost/immediately-behind-panel browser,
        // never a buried background browser window.
        if requireRelevanceOverlap && !explicitRef && !target.isFrontmost {
            return nil
        }

        setActivityStatus(.readingBrowserPage(appName: target.localizedName))
        let doc = await ActionBackends.current().readWebPage(
            pid: target.pid,
            bundleIdentifier: target.bundleIdentifier,
            budget: 1.6
        )
        guard !Task.isCancelled else { return nil }

        guard let doc,
              doc.text.trimmingCharacters(in: .whitespacesAndNewlines).count >= 40 else {
            if explicitRef {
                setActivityStatus(.browserPageUnavailable(appName: target.localizedName))
            } else {
                setActivityStatus(nil)
            }
            return nil
        }

        let snapshot = BrowserPageSnapshot(
            appName: target.localizedName,
            bundleIdentifier: target.bundleIdentifier,
            title: doc.title,
            url: doc.url,
            fullText: doc.text,
            wasTruncated: doc.wasTruncated
        )

        if requireRelevanceOverlap && !explicitRef {
            guard BrowserPageContext.hasRelevantOverlap(question: transcript, page: snapshot) else {
                setActivityStatus(nil)
                return nil
            }
        }

        let host = BrowserPageContext.normalizedHost(from: doc.url)
        setActivityStatus(
            .browserPageReady(
                appName: target.localizedName,
                characterCount: snapshot.fullText.count,
                host: host,
                backendLabel: nil
            )
        )
        return snapshot
    }

    // MARK: - Web reach (the one opt-in internet feature)

    /// Answers an internet-needing question: fetches web results via WebReachTool
    /// (Jina Reader — the one documented cloud call), then has the local text
    /// model synthesize a spoken answer grounded only in what was fetched (and,
    /// when present, the open browser webpage). Shows a live amber web-activity
    /// pill first, since this is the single feature that leaves the no-cloud
    /// guarantee.
    private func handleWebReachCommand(
        transcript: String,
        selectedText: SelectedTextSnapshot? = nil,
        inkPackage: InkTurnPackage? = nil,
        browserPage: BrowserPageSnapshot? = nil,
        responseLanguage: SpokenLanguage? = nil,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        voiceState = .processing

        // Weather goes to a dedicated, accurate source (general search results
        // don't carry live conditions).
        if selectedText == nil, inkPackage == nil, browserPage == nil, WebReachTool.isWeatherQuery(transcript) {
            setActivityStatus(.checkingWeather())
            if let report = await WebReachTool.weatherReport(forQuery: transcript) {
                guard !Task.isCancelled else { setActivityStatus(nil); dismissSideText(); return }
                await synthesizeAndSpeakWebAnswer(
                    transcript: transcript,
                    results: report,
                    responseLanguage: responseLanguage,
                    speakAloud: speakAloud,
                    inputSource: inputSource
                )
                return
            }
            // Fall through to a normal web search if the weather source failed.
        }

        var searchQuery = transcript
        var extraContext: String? = nil
        var hasNarrowerQuery = false

        if let selectedText {
            searchQuery = SelectionContext.webSearchQuery(transcript: transcript, selectedText: selectedText)
            extraContext = SelectionContext.promptBlock(for: selectedText)
            hasNarrowerQuery = true
        } else if let inkPackage {
            var extractedFromVision = false
            if let visionTarget = try? await resolveTargetForTurn(role: .vision, requiresVision: true) {
                setActivityStatus(.readingScreen(isCircledInk: true))
                let focusedImages: [Data]
                if let markedCrop = inkPackage.markedCropImageData {
                    if inkPackage.markKind == .scribble, let cleanCrop = inkPackage.cropImageData {
                        focusedImages = [markedCrop, cleanCrop]
                    } else {
                        focusedImages = [markedCrop]
                    }
                } else {
                    focusedImages = [inkPackage.cropImageData ?? inkPackage.capture.imageData]
                }
                if let (extracted, metrics) = try? await streamInferenceTurn(
                    target: visionTarget,
                    role: .vision,
                    messages: [.user(SelectionContext.inkWebExtractionPrompt(transcript: transcript), images: focusedImages)],
                    temperature: 0.1,
                    maxTokens: 48,
                    thinkingLevel: .off,
                    resetSession: true,
                    turnHeader: nil,
                    onAccumulated: { _ in }
                ) {
                    recordRecentTurn(label: "Vision→Web", metrics: metrics, succeeded: true)
                    let trimSet = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"'`"))
                    let strippedExtracted = SpokenTextSanitizer.stripThinkingBlocks(extracted)
                    let firstLine = strippedExtracted
                        .split(whereSeparator: \.isNewline)
                        .map { $0.trimmingCharacters(in: trimSet) }
                        .first { !$0.isEmpty } ?? ""
                    if firstLine.count >= 3 {
                        let cleaned = String(firstLine.prefix(220)).trimmingCharacters(in: .whitespacesAndNewlines)
                        searchQuery = cleaned
                        extraContext = "Marked screen topic: \(cleaned)"
                        extractedFromVision = true
                        hasNarrowerQuery = true
                    }
                }
            }
            if !extractedFromVision {
                let trimmedOCR = inkPackage.ocrText.trimmingCharacters(in: .whitespacesAndNewlines)
                let trimmedAX = inkPackage.accessibilityBlock.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmedOCR.count >= 2, let ocrSnapshot = SelectionContext.clipped(trimmedOCR) {
                    // Fallback across all 3 backends: derive web search query from on-device OCR under the circle.
                    searchQuery = SelectionContext.webSearchQuery(transcript: transcript, selectedText: ocrSnapshot)
                    extraContext = SelectionContext.promptBlock(for: ocrSnapshot)
                    hasNarrowerQuery = true
                } else if trimmedAX.count >= 24, let axSnapshot = SelectionContext.clipped(trimmedAX) {
                    // Secondary fallback: local AX labels under the circle when OCR text is unavailable.
                    searchQuery = SelectionContext.webSearchQuery(transcript: transcript, selectedText: axSnapshot)
                    extraContext = SelectionContext.promptBlock(for: axSnapshot)
                    hasNarrowerQuery = true
                }
            }
            guard !Task.isCancelled else { setActivityStatus(nil); dismissSideText(); return }
        }

        if let browserPage, !hasNarrowerQuery {
            searchQuery = BrowserPageContext.webSearchQuery(transcript: transcript, page: browserPage)
        }

        setActivityStatus(.searchingWeb(alsoHasPage: browserPage != nil, appName: browserPage?.appName))

        let results = await WebReachTool.search(searchQuery)
        guard !Task.isCancelled else { setActivityStatus(nil); dismissSideText(); return }

        let trimmedResults = results?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedResults.isEmpty {
            if let browserPage {
                // Web search failed, but we have the open browser page — answer cleanly from it.
                await synthesizeAndSpeakWebAnswer(
                    transcript: transcript,
                    results: nil,
                    extraContext: extraContext,
                    browserPage: browserPage,
                    responseLanguage: responseLanguage,
                    speakAloud: speakAloud,
                    inputSource: inputSource
                )
                return
            }
            setActivityStatus(nil)
            dismissSideText()
            previousTurnUsedScreen = false
            let message = "i couldn't reach the web just now — check your connection and try again."
            if !speakAloud {
                recordConversationExchange(user: transcript, assistant: message, routeLabel: "Web", inputSource: inputSource)
                return
            }
            voiceState = .responding
            do { try await speechSynthesizer.speakText(message) }
            catch { print("⚠️ TTS error during web-reach: \(error)") }
            return
        }

        await synthesizeAndSpeakWebAnswer(
            transcript: transcript,
            results: trimmedResults,
            extraContext: extraContext,
            browserPage: browserPage,
            responseLanguage: responseLanguage,
            speakAloud: speakAloud,
            inputSource: inputSource
        )
    }

    /// Has the local text model synthesize a spoken answer grounded only in the
    /// fetched web/weather results (and, when present, the open browser webpage),
    /// then speaks it (when `speakAloud` is true). Shared by the weather, general-search, and page+web paths.
    private func synthesizeAndSpeakWebAnswer(
        transcript: String,
        results: String?,
        extraContext: String? = nil,
        browserPage: BrowserPageSnapshot? = nil,
        responseLanguage: SpokenLanguage? = nil,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        defer { setActivityStatus(nil) }
        var answer = ""
        var failureMessage: String?
        let startedAt = Date()
        var turnBackend = roleBackend(for: .chat)
        var turnModelId = selectedIdentifier(for: .chat, backend: turnBackend) ?? turnBackend.shortName
        var turnLatencyMs: Int?
        let responseLanguage = responseLanguage ?? effectiveResponseLanguage(for: transcript)
        var systemPrompt: String
        let turnLabel: String
        var userMessage: String
        let hasWebResults = results.map { !$0.isEmpty } ?? false
        if let browserPage {
            let pageBlock = BrowserPageContext.promptBlock(
                for: browserPage,
                question: transcript,
                maxCharacters: 7_000
            )
            var sections: [String] = ["question: \(transcript)"]
            if let extraContext, !extraContext.isEmpty {
                sections.append(extraContext)
            }
            sections.append(pageBlock)
            if let results, !results.isEmpty {
                systemPrompt = BrowserPageContext.pageAndWebSystemPrompt
                turnLabel = "Page+Web"
                sections.append("fetched web content (live supplemental results):\n\(results)")
            } else {
                systemPrompt = BrowserPageContext.pageQuestionSystemPrompt
                turnLabel = "Page"
            }
            userMessage = sections.joined(separator: "\n\n")
        } else {
            systemPrompt = LocalPrompts.webAnswer
            turnLabel = "Web"
            if let extraContext, !extraContext.isEmpty {
                userMessage = "question: \(transcript)\n\n\(extraContext)\n\nfetched web content (source of truth):\n\(results ?? "")"
            } else {
                userMessage = "question: \(transcript)\n\nfetched web content (source of truth):\n\(results ?? "")"
            }
        }
        systemPrompt = SpokenLanguageDetector.appendingResponseLanguageInstruction(
            to: systemPrompt,
            for: responseLanguage
        )
        userMessage = SpokenLanguageDetector.appendingUserTurnLanguageReminder(
            to: userMessage,
            for: responseLanguage
        )
        do {
            let target = try await resolveTargetForTurn(role: .chat, requiresVision: false)
            turnBackend = target.backend
            turnModelId = target.modelId
            let baseContextNote: String
            if let browserPage {
                baseContextNote = hasWebResults ? "Page + Web" : "Read \(browserPage.appName)"
            } else {
                baseContextNote = "Web results"
            }
            let contextNote = responseLanguage == .bengali ? "\(baseContextNote) · বাংলা" : baseContextNote
            setActivityStatus(.thinking(backendShortName: turnBackend.shortName, contextNote: contextNote))
            let (text, metrics) = try await streamInferenceTurn(
                target: target,
                role: .chat,
                messages: [.system(systemPrompt),
                           .user(userMessage)],
                temperature: 0.0,
                maxTokens: responseLanguage == .bengali ? 480 : 320,
                thinkingLevel: .off,
                resetSession: true,
                turnHeader: nil,
                onAccumulated: { _ in }
            )
            turnBackend = metrics.backend
            turnModelId = metrics.modelId
            turnLatencyMs = Int(metrics.totalMs.rounded())
            recordRecentTurn(label: turnLabel, metrics: metrics, succeeded: true)
            answer = SpokenTextSanitizer.stripThinkingBlocks(text).trimmingCharacters(in: .whitespacesAndNewlines)
        } catch InferenceError.cancelled, is CancellationError {
            setActivityStatus(nil)
            dismissSideText(); return
        } catch let error as InferenceError {
            recordFailedTurn(label: turnLabel, backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ web-reach synthesis error: \(error.localizedDescription)")
            if error.isProviderOrModelIssue { refreshProviders() }
            failureMessage = speakableInferenceError(error, backend: turnBackend)
        } catch {
            recordFailedTurn(label: turnLabel, backend: turnBackend, modelId: turnModelId, startedAt: startedAt)
            print("⚠️ web-reach synthesis error: \(error)")
            refreshProviders()
        }

        setActivityStatus(nil)
        dismissSideText()
        previousTurnUsedScreen = false

        guard !answer.isEmpty else {
            let fallbackEmpty = (browserPage != nil && !hasWebResults)
                ? "i couldn't pull an answer from that page."
                : "i found some pages but couldn't pull an answer out of them."
            let message = failureMessage ?? fallbackEmpty
            if !speakAloud {
                recordConversationExchange(
                    user: transcript,
                    assistant: message,
                    routeLabel: turnLabel,
                    backendShortName: turnBackend.shortName,
                    modelName: turnModelId,
                    latencyMs: turnLatencyMs,
                    inputSource: inputSource
                )
                return
            }
            voiceState = .responding
            do { try await speechSynthesizer.speakText(message) }
            catch { print("⚠️ TTS error during web-reach: \(error)") }
            return
        }
        recordConversationExchange(
            user: transcript,
            assistant: answer,
            routeLabel: turnLabel,
            backendShortName: turnBackend.shortName,
            modelName: turnModelId,
            latencyMs: turnLatencyMs,
            inputSource: inputSource
        )
        lastSpokenAnswer = answer
        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(answer) }
        catch { print("⚠️ TTS error during web-reach: \(error)") }
        if !Task.isCancelled {
            presentBengaliVoiceFallbackTextIfNeeded(
                spokenText: answer,
                responseLanguage: responseLanguage
            )
        }
    }

    // MARK: - Computer use (timer + Spotify)

    /// Starts an in-app countdown timer and confirms it out loud. The timer
    /// announces itself when it finishes (see `timerService.onTimerFinished`).
    private func handleSetTimer(
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        previousTurnUsedScreen = false
        guard let request = ComputerActionPlanner.timerRequest(from: transcript) else {
            let message = "tell me how long, like set a timer for five minutes."
            if !speakAloud {
                recordConversationExchange(user: transcript, assistant: message, routeLabel: "Timer", inputSource: inputSource)
                return
            }
            voiceState = .responding
            do { try await speechSynthesizer.speakText(message) } catch {}
            return
        }
        timerService.startTimer(seconds: request.seconds, spokenDuration: request.spokenDuration)
        print("⏲️ Timer: set for \(request.seconds)s (\(request.spokenDuration))")
        let message = "okay, timer set for \(request.spokenDuration). i'll let you know when it's done."
        recordConversationExchange(user: transcript, assistant: message, routeLabel: "Timer", inputSource: inputSource)
        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(message) }
        catch { print("⚠️ TTS error during timer: \(error)") }
    }

    /// Starts a "go to youtube and play X" run and returns at once: the run lives on its own task
    /// and adds its own history entry when it ends.
    private func handlePlayMedia(
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        previousTurnUsedScreen = false
        guard let intent = AgentTaskPlanner.mediaIntent(from: transcript) else { return }
        switch intent {
        case .needsQuery:
            let message = AgentNarration.needsQueryLine
            recordConversationExchange(user: transcript, assistant: message, routeLabel: "Media", inputSource: inputSource)
            guard speakAloud else { return }
            voiceState = .responding
            do { try await speechSynthesizer.speakText(message) }
            catch { print("⚠️ TTS error during play-media: \(error)") }
        case .play(let request):
            mediaAgentRun?.interrupt(.pushToTalk)
            mediaAgentRun?.dismiss()
            let run = MediaAgentRun(
                request: request,
                keyDowns: voiceSessionController.keyDownPublisher,
                speak: { [weak self] line in
                    guard speakAloud else { return }
                    do { try await self?.speechSynthesizer.speakText(line) }
                    catch { print("⚠️ TTS error during play-media run: \(error)") }
                })
            mediaAgentRun = run
            run.start { [weak self] finalState in
                guard let self else { return }
                let line = AgentNarration.line(for: finalState, query: request.query)
                self.recordConversationExchange(user: transcript, assistant: line, routeLabel: "Media", inputSource: inputSource)
                self.lastSpokenAnswer = line
            }
        }
    }

    /// Speaks one fixed reply (when `speakAloud` is true) and records the turn.
    private func speakReply(
        _ message: String,
        for transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        previousTurnUsedScreen = false
        recordConversationExchange(user: transcript, assistant: message, inputSource: inputSource)
        lastSpokenAnswer = message
        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(message) }
        catch { print("⚠️ TTS error during reply: \(error)") }
    }

    /// "draft an email to X in gmail ...": opens a draft in the background, never sends. With no service
    /// named it asks which and keeps the request for the next turn.
    private func handleDraftEmail(
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        previousTurnUsedScreen = false
        guard let request = EmailDraftPlanner.request(from: transcript) else { return }
        guard request.service != nil else {
            pendingDraftRequest = request
            await speakReply(
                DraftNarration.line(for: .handoff(.needsService)),
                for: transcript,
                speakAloud: speakAloud,
                inputSource: inputSource
            )
            return
        }
        await startDraftRun(request, transcript: transcript, speakAloud: speakAloud, inputSource: inputSource)
    }

    private func startDraftRun(
        _ request: EmailDraftRequest,
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        previousTurnUsedScreen = false
        draftAgentRun?.interrupt()
        draftAgentRun?.dismiss()

        let resolvedDraftTarget = try? await resolveTargetForTurn(role: .chat, requiresVision: false)
        guard !Task.isCancelled else { return }
        let draftBackend = resolvedDraftTarget?.backend ?? roleBackend(for: .chat)
        if resolvedDraftTarget == nil {
            _ = await ensureProviderStatus(for: draftBackend)
            guard !Task.isCancelled else { return }
        }
        let draftTarget = resolvedDraftTarget ?? (try? resolvedStaticTarget(for: .chat, backend: draftBackend))
        let draftModelId = draftTarget?.modelId ?? ModelPreferences.selectedModel(for: draftBackend, role: .chat) ?? ""
        let ctx = contextWindow(for: .chat)
        let run = DraftAgentRun(
            request: request,
            inferenceProvider: provider(for: draftBackend),
            backend: draftBackend,
            providerName: draftTarget?.providerName,
            model: draftModelId,
            contextWindow: ctx,
            speak: { [weak self] line in
                guard speakAloud else { return }
                do { try await self?.speechSynthesizer.speakText(line) }
                catch { print("⚠️ TTS error during draft run: \(error)") }
            },
            onTurnMetrics: { [weak self] metrics in
                self?.recordRecentTurn(label: "Draft", metrics: metrics, succeeded: true)
            })
        draftAgentRun = run
        run.start { [weak self] finalState in
            guard let self else { return }
            let line = DraftNarration.line(for: finalState)
            self.recordConversationExchange(
                user: transcript,
                assistant: line,
                routeLabel: "Draft",
                backendShortName: draftBackend.shortName,
                modelName: draftModelId.isEmpty ? nil : draftModelId,
                inputSource: inputSource
            )
            self.lastSpokenAnswer = line
            if draftBackend == .piT3 || draftBackend == .piMaple {
                self.refreshWorkerStates()
            }
        }
    }

    // MARK: - Silent Real-Time Conversational Advocate

    private func configureAdvocateOverlayCallbacks() {
        advocateOverlayModel.onStopRequested = { [weak self] in
            self?.stopAdvocateMode()
        }
        advocateOverlayModel.onDismissCallout = { [weak self] id in
            guard let self else { return }
            self.advocateState.dismissCallout(id: id)
            self.advocateOverlayModel.callouts = self.advocateState.activeCallouts
        }
        advocateOverlayModel.onClearAll = { [weak self] in
            self?.clearAdvocateSession()
        }
        advocateOverlayModel.onSelectMode = { [weak self] mode in
            self?.setAdvocateMode(mode)
        }
        advocateOverlayModel.onSelectSpeakerMode = { [weak self] mode in
            self?.setAdvocateSpeakerMode(mode)
        }
    }

    private func syncAdvocateSpeakerOverlayState() {
        advocateOverlayModel.speakerMode = advocateBrief.speakerMode
        advocateOverlayModel.hasEnrolledUserVoice = advocateSpeakerTracker.hasEnrolledUserVoice
        advocateOverlayModel.hasSavedVoiceprint = !enrolledAllyVoiceprints.isEmpty
        advocateOverlayModel.enrolledAllyCount = enrolledAllyVoiceprints.count
        advocateOverlayModel.enrolledAllyNames = enrolledAllyVoiceprints.map(\.name)
        advocateOverlayModel.isSystemAudioActive = isAdvocateSystemAudioActive
        advocateOverlayModel.hasNeuralVoiceprint = hasTrainedNeuralVoiceprint
    }

    func setAdvocateCaptureSystemAudio(_ enabled: Bool) {
        if advocateBrief.captureSystemAudio != enabled {
            var updated = advocateBrief
            updated.captureSystemAudio = enabled
            setAdvocateBrief(updated)
        }
        guard isAdvocateActive else { return }
        if enabled {
            if hasScreenRecordingPermission {
                startAdvocateSystemAudioCapture()
            } else {
                stopAdvocateSystemAudioCapture()
                advocateOverlayModel.statusMessage = "Call audio requires Screen Recording permission — using Mic only"
            }
        } else {
            stopAdvocateSystemAudioCapture()
        }
    }

    private func startAdvocateSystemAudioCapture() {
        advocateSystemAudioStartTask?.cancel()
        advocateSystemAudioStartTask = Task { @MainActor [weak self] in
            guard let self, self.isAdvocateActive, !Task.isCancelled else { return }
            let started = await self.systemAudioListener.start(
                onSegmentReady: { [weak self] segment in
                    self?.handleAdvocateAudioSegment(segment)
                },
                onError: { [weak self] message in
                    guard let self, self.isAdvocateActive else { return }
                    self.isAdvocateSystemAudioActive = false
                    self.advocateSpeakerTracker.isSystemAudioActive = false
                    self.syncAdvocateSpeakerOverlayState()
                    self.advocateOverlayModel.statusMessage = message
                }
            )
            guard self.isAdvocateActive, !Task.isCancelled else {
                if started {
                    self.systemAudioListener.stop()
                }
                return
            }
            self.isAdvocateSystemAudioActive = started
            self.advocateSpeakerTracker.isSystemAudioActive = started
            self.syncAdvocateSpeakerOverlayState()
        }
    }

    private func stopAdvocateSystemAudioCapture() {
        advocateSystemAudioStartTask?.cancel()
        advocateSystemAudioStartTask = nil
        systemAudioListener.stop()
        callEchoDeduplicator.reset()
        isAdvocateSystemAudioActive = false
        advocateSpeakerTracker.isSystemAudioActive = false
        syncAdvocateSpeakerOverlayState()
    }

    private func formattedAdvocateBriefTitle(for brief: AdvocateBrief) -> String {
        let counterparty = brief.counterparty.trimmingCharacters(in: .whitespacesAndNewlines)
        if !counterparty.isEmpty {
            return counterparty
        }
        switch brief.mode {
        case .answerCue:
            return "Answer Cue · \(brief.preset.displayName)"
        case .hybrid:
            return "Advocate + Cue · \(brief.preset.displayName)"
        case .coach:
            return "Advocate · \(brief.preset.displayName)"
        }
    }

    func setPersonalQuickFacts(_ text: String) {
        guard text != personalQuickFacts else { return }
        personalQuickFacts = text
        ModelPreferences.personalQuickFacts = text
    }

    func setAdvocateMode(_ mode: AdvocateMode) {
        guard advocateBrief.mode != mode else { return }
        var updated = advocateBrief
        updated.mode = mode
        setAdvocateBrief(updated)
        advocateOverlayModel.mode = mode
        advocateOverlayModel.briefTitle = formattedAdvocateBriefTitle(for: updated)
        if mode == .coach {
            advocateAnswerCueStreamGeneration &+= 1
            advocateOverlayModel.streamingAnswerCue = nil
        } else if mode == .answerCue {
            advocateCoachStreamGeneration &+= 1
            advocateOverlayModel.streamingCoachCallout = nil
        }
    }

    func setAdvocateSpeakerMode(_ mode: SpeakerAttributionMode) {
        guard advocateBrief.speakerMode != mode else { return }
        var updated = advocateBrief
        updated.speakerMode = mode
        setAdvocateBrief(updated)
        advocateSpeakerTracker.mode = mode
        syncAdvocateSpeakerOverlayState()
        if isAdvocateActive {
            if mode == .alwaysCounterparty {
                advocateOverlayModel.statusMessage = "Speaker ID: Solo test (All = Them)"
            } else if isAdvocateSystemAudioActive {
                advocateOverlayModel.statusMessage = "Speaker ID: Mic (You) + Call Audio (Them)"
            } else if hasTrainedNeuralVoiceprint {
                let count = enrolledAllyVoiceprints.count
                advocateOverlayModel.statusMessage = count > 1
                    ? "Speaker ID: Neural voice recognition (\(count) Our Side voices)"
                    : "Speaker ID: Neural voice recognition active"
            } else if !enrolledAllyVoiceprints.isEmpty {
                let count = enrolledAllyVoiceprints.count
                advocateOverlayModel.statusMessage = count > 1
                    ? "Speaker ID: Recognizing \(count) Our Side voices"
                    : "Speaker ID: Recognizing your trained voice"
            } else {
                advocateOverlayModel.statusMessage = "Speaker ID: Automatic speaker separation"
            }
        }
    }

    // MARK: - User & Ally Voice Enrollment (100% Local)

    func startUserVoiceEnrollment() {
        startAllyVoiceEnrollment(
            name: "Me",
            isPrimaryUser: true,
            replacingID: enrolledAllyVoiceprints.first(where: \.isPrimaryUser)?.id
        )
    }

    func startAllyVoiceEnrollment(
        name: String,
        isPrimaryUser: Bool = false,
        replacingID: UUID? = nil
    ) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedName = trimmed.isEmpty ? (isPrimaryUser ? "Me" : "Ally") : trimmed

        let matchesExisting = replacingID != nil
            || (isPrimaryUser && enrolledAllyVoiceprints.contains(where: \.isPrimaryUser))
            || enrolledAllyVoiceprints.contains(where: { $0.name.compare(cleanedName, options: .caseInsensitive) == .orderedSame })

        if !matchesExisting && enrolledAllyVoiceprints.count >= SpeakerVoiceTracker.maxEnrolledAllies {
            voiceEnrollmentStatus = "Maximum of \(SpeakerVoiceTracker.maxEnrolledAllies) saved voices reached — remove one first."
            return
        }

        // Mutual exclusion: all three share `advocateAudioListener`.
        if isAdvocateActive {
            stopAdvocateMode()
        }
        if isLiveCompanionActive {
            stopLiveCompanionMode()
        }
        if buddyDictationManager.isDictationInProgress {
            buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        }

        if SherpaSpeakerEmbeddingProvider.isModelInstalled {
            SherpaSpeakerEmbeddingProvider.shared.warmUp()
        }

        voiceEnrollmentGeneration &+= 1
        enrollingVoiceName = cleanedName
        enrollingIsPrimaryUser = isPrimaryUser
        enrollingTargetAllyID = replacingID
        let prompts = SpeakerVoiceTracker.enrollmentPrompts(for: cleanedName, isPrimaryUser: isPrimaryUser)
        let total = max(1, prompts.count)
        voiceEnrollmentSamples = []
        voiceEnrollmentStep = 0
        voiceEnrollmentAudioLevel = 0
        voiceEnrollmentStatus = isPrimaryUser
            ? "Read phrase 1 of \(total) out loud."
            : "Have \(cleanedName) read phrase 1 of \(total) out loud."

        voiceEnrollmentLevelCancellable?.cancel()
        voiceEnrollmentLevelCancellable = advocateAudioListener.$currentLevel
            .receive(on: RunLoop.main)
            .sink { [weak self] level in
                self?.voiceEnrollmentAudioLevel = level
            }

        do {
            try advocateAudioListener.start(
                onSegmentReady: { [weak self] segment in
                    self?.handleVoiceEnrollmentSegment(segment)
                },
                onError: { [weak self] message in
                    guard let self else { return }
                    self.voiceEnrollmentGeneration &+= 1
                    self.voiceEnrollmentLevelCancellable?.cancel()
                    self.voiceEnrollmentLevelCancellable = nil
                    self.voiceEnrollmentSamples.removeAll()
                    self.enrollingTargetAllyID = nil
                    self.isEnrollingUserVoice = false
                    self.voiceEnrollmentStep = 0
                    self.voiceEnrollmentAudioLevel = 0
                    self.voiceEnrollmentStatus = message
                }
            )
            isEnrollingUserVoice = true
        } catch {
            voiceEnrollmentGeneration &+= 1
            voiceEnrollmentLevelCancellable?.cancel()
            voiceEnrollmentLevelCancellable = nil
            voiceEnrollmentSamples.removeAll()
            enrollingTargetAllyID = nil
            isEnrollingUserVoice = false
            voiceEnrollmentStep = 0
            voiceEnrollmentAudioLevel = 0
            voiceEnrollmentStatus = error.localizedDescription
        }
    }

    private func handleVoiceEnrollmentSegment(_ segment: AdvocateAudioSegment) {
        guard isEnrollingUserVoice else { return }
        let generation = voiceEnrollmentGeneration

        Task { @MainActor [weak self] in
            guard let self, self.isEnrollingUserVoice, self.voiceEnrollmentGeneration == generation else { return }

            let neuralResult: (embedding: [Float], modelName: String)?
            if SherpaSpeakerEmbeddingProvider.isModelInstalled {
                neuralResult = await SherpaSpeakerEmbeddingProvider.shared.extractEmbedding(
                    from: segment.floatSamples,
                    sampleRate: 16_000
                )
            } else {
                neuralResult = nil
            }

            guard self.isEnrollingUserVoice, self.voiceEnrollmentGeneration == generation else { return }

            guard let profile = SpeakerVoiceProfile.withNeuralEmbedding(
                from: segment.floatSamples,
                sampleRate: 16_000,
                neuralEmbedding: neuralResult?.embedding,
                neuralModelName: neuralResult?.modelName
            ) else {
                self.voiceEnrollmentStatus = "Too quiet or short — speak normally for ~2 seconds."
                return
            }

            self.voiceEnrollmentSamples.append(profile)
            self.voiceEnrollmentStep = self.voiceEnrollmentSamples.count

            let prompts = SpeakerVoiceTracker.enrollmentPrompts(
                for: self.enrollingVoiceName,
                isPrimaryUser: self.enrollingIsPrimaryUser
            )
            let total = max(1, prompts.count)
            if self.voiceEnrollmentSamples.count < total {
                self.voiceEnrollmentStatus = "Got phrase \(self.voiceEnrollmentSamples.count) of \(total). Now read phrase \(self.voiceEnrollmentSamples.count + 1)."
                return
            }

            guard let merged = SpeakerVoiceProfile.merge(self.voiceEnrollmentSamples) else {
                self.advocateAudioListener.stop()
                self.voiceEnrollmentLevelCancellable?.cancel()
                self.voiceEnrollmentLevelCancellable = nil
                self.voiceEnrollmentSamples.removeAll()
                self.enrollingTargetAllyID = nil
                self.isEnrollingUserVoice = false
                self.voiceEnrollmentStep = 0
                self.voiceEnrollmentAudioLevel = 0
                self.voiceEnrollmentStatus = "Could not build voice profile — please try again."
                return
            }

            let targetID = self.enrollingTargetAllyID
            let cleanedName = self.enrollingVoiceName
            let isPrimary = self.enrollingIsPrimaryUser
            let ally = EnrolledAllyVoiceprint(
                id: targetID ?? UUID(),
                name: cleanedName,
                profile: merged,
                sampleCount: self.voiceEnrollmentSamples.count,
                enrolledAt: Date(),
                version: 1,
                isPrimaryUser: isPrimary
            )

            var updated = self.enrolledAllyVoiceprints
            if let targetID, let existingIdx = updated.firstIndex(where: { $0.id == targetID }) {
                updated[existingIdx] = ally
            } else if isPrimary, let primaryIdx = updated.firstIndex(where: \.isPrimaryUser) {
                updated[primaryIdx] = ally
            } else if let nameIdx = updated.firstIndex(where: {
                $0.name.compare(cleanedName, options: .caseInsensitive) == .orderedSame
            }) {
                updated[nameIdx] = ally
            } else if updated.count < SpeakerVoiceTracker.maxEnrolledAllies {
                if isPrimary {
                    updated.insert(ally, at: 0)
                } else {
                    updated.append(ally)
                }
            }

            ModelPreferences.enrolledAllyVoiceprints = updated
            self.enrolledAllyVoiceprints = updated
            self.enrolledUserVoiceprint = ModelPreferences.enrolledUserVoiceprint
            self.advocateSpeakerTracker.loadEnrolledAllies(updated)
            self.syncAdvocateSpeakerOverlayState()

            self.advocateAudioListener.stop()
            self.voiceEnrollmentLevelCancellable?.cancel()
            self.voiceEnrollmentLevelCancellable = nil
            self.voiceEnrollmentSamples.removeAll()
            self.enrollingTargetAllyID = nil
            self.isEnrollingUserVoice = false
            self.voiceEnrollmentAudioLevel = 0
            let modeLabel = merged.hasNeuralEmbedding ? "Neural" : "Acoustic"
            self.voiceEnrollmentStatus = "\(cleanedName) voice trained (\(ally.sampleCount) samples · \(modeLabel))"
        }
    }

    func cancelUserVoiceEnrollment() {
        guard isEnrollingUserVoice else { return }
        voiceEnrollmentGeneration &+= 1
        if !isAdvocateActive && !isLiveCompanionActive {
            advocateAudioListener.stop()
        }
        voiceEnrollmentLevelCancellable?.cancel()
        voiceEnrollmentLevelCancellable = nil
        voiceEnrollmentSamples.removeAll()
        enrollingTargetAllyID = nil
        isEnrollingUserVoice = false
        voiceEnrollmentStep = 0
        voiceEnrollmentAudioLevel = 0
        voiceEnrollmentStatus = nil
    }

    func removeEnrolledAllyVoiceprint(id: UUID) {
        if isEnrollingUserVoice && enrollingTargetAllyID == id {
            cancelUserVoiceEnrollment()
        }
        var updated = enrolledAllyVoiceprints
        updated.removeAll { $0.id == id }
        ModelPreferences.enrolledAllyVoiceprints = updated
        enrolledAllyVoiceprints = updated
        enrolledUserVoiceprint = ModelPreferences.enrolledUserVoiceprint
        advocateSpeakerTracker.loadEnrolledAllies(updated)
        voiceEnrollmentStatus = nil
        syncAdvocateSpeakerOverlayState()
    }

    func clearEnrolledUserVoiceprint() {
        if isEnrollingUserVoice {
            cancelUserVoiceEnrollment()
        }
        ModelPreferences.enrolledAllyVoiceprints = []
        enrolledAllyVoiceprints = []
        enrolledUserVoiceprint = nil
        advocateSpeakerTracker.loadEnrolledAllies([])
        voiceEnrollmentStatus = nil
        syncAdvocateSpeakerOverlayState()
    }

    func setAdvocateBrief(_ brief: AdvocateBrief) {
        guard brief != advocateBrief else { return }
        advocateBrief = brief
        ModelPreferences.advocateBrief = brief
        advocateSpeakerTracker.mode = brief.speakerMode
        if isAdvocateActive {
            advocateState.brief = brief
            advocateOverlayModel.mode = brief.mode
            advocateOverlayModel.briefTitle = formattedAdvocateBriefTitle(for: brief)
            syncAdvocateSpeakerOverlayState()
        }
    }

    func applyAdvocatePreset(_ preset: AdvocatePreset) {
        var updated = advocateBrief
        let trimmedGoal = updated.goal.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchesOtherPresetGoal = AdvocatePreset.allCases.contains {
            !$0.exampleGoal.isEmpty && $0.exampleGoal == trimmedGoal
        }
        updated.preset = preset
        if trimmedGoal.isEmpty || matchesOtherPresetGoal {
            updated.goal = preset.exampleGoal
        }
        setAdvocateBrief(updated)
    }

    func setAdvocateBackendOverride(_ backend: InferenceBackend?) {
        guard backend != advocateBackendOverride else { return }
        advocateBackendOverride = backend
        ModelPreferences.advocateBackendOverride = backend
        if let backend, providerCatalog.status(for: backend)?.ready != true {
            refreshProviders()
        }
        prewarmActiveHarnesses()
    }

    func setAdvocateShortcut(_ option: BuddyPushToTalkShortcut.ShortcutOption) {
        guard option != advocateShortcut else { return }
        advocateShortcut = option
        ModelPreferences.advocateShortcut = option
        globalPushToTalkShortcutMonitor.advocateShortcutOption = option
    }

    func toggleAdvocateMode() {
        if isAdvocateActive {
            stopAdvocateMode()
        } else {
            startAdvocateMode()
        }
    }

    func startAdvocateMode() {
        // Mutual exclusion with Live Companion & voice enrollment: all share `advocateAudioListener`.
        if isEnrollingUserVoice {
            cancelUserVoiceEnrollment()
        }
        if isLiveCompanionActive {
            stopLiveCompanionMode()
        }

        // Guarantee 100% silent startup: stop any active speech and cancel any
        // in-flight push-to-talk response before opening the Advocate listener.
        speechSynthesizer.stopPlayback()
        currentResponseTask?.cancel()
        currentResponseTask = nil
        currentResponseIdentifier = nil
        if buddyDictationManager.isDictationInProgress {
            buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        }
        if voiceState != .idle {
            voiceState = .idle
        }

        advocateEvaluationTask?.cancel()
        advocateEvaluationTask = nil
        advocateCoalesceFlushTask?.cancel()
        advocateCoalesceFlushTask = nil
        advocatePendingCoalescedText = nil
        advocateLastEvaluationAt = nil
        advocatePendingSegments.removeAll()

        if SherpaWhisperTranscriptionProvider.isModelInstalled {
            SherpaWhisperTranscriptionProvider.shared.warmUp()
        }
        if SherpaSpeakerEmbeddingProvider.isModelInstalled {
            SherpaSpeakerEmbeddingProvider.shared.warmUp()
        }
        prewarmActiveHarnesses()

        advocateSystemAudioStartTask?.cancel()
        advocateSystemAudioStartTask = nil
        systemAudioListener.stop()
        callEchoDeduplicator.reset()
        isAdvocateSystemAudioActive = false

        advocateState = AdvocateSessionState(brief: advocateBrief)
        advocateClaimsLedger = []
        advocateSpeakerTracker.mode = advocateBrief.speakerMode
        advocateSpeakerTracker.loadEnrolledAllies(enrolledAllyVoiceprints)
        advocateSpeakerTracker.reset()
        advocateSpeakerTracker.isSystemAudioActive = false
        lastAdvocateEvaluatedSpeaker = .counterparty
        lastAdvocateEvaluatedSpeakerLabel = SpeakerRole.counterparty.promptTag

        advocateAnswerCueStreamGeneration &+= 1
        advocateCoachStreamGeneration &+= 1
        advocateOverlayModel.isListening = true
        advocateOverlayModel.isEvaluating = false
        advocateOverlayModel.audioLevel = 0
        advocateOverlayModel.mode = advocateBrief.mode
        advocateOverlayModel.briefTitle = formattedAdvocateBriefTitle(for: advocateBrief)
        advocateOverlayModel.streamingAnswerCue = nil
        advocateOverlayModel.streamingCoachCallout = nil
        advocateOverlayModel.callouts = []
        advocateOverlayModel.claimsTrackedCount = 0
        advocateOverlayModel.callsUsed = 0
        advocateOverlayModel.statusMessage = nil
        syncAdvocateSpeakerOverlayState()
        advocateOverlayModel.onSelectMode = { [weak self] mode in
            self?.setAdvocateMode(mode)
        }
        advocateOverlayModel.onSelectSpeakerMode = { [weak self] mode in
            self?.setAdvocateSpeakerMode(mode)
        }

        advocateOverlayController.show(model: advocateOverlayModel)

        advocateLevelCancellable?.cancel()
        advocateLevelCancellable = Publishers.CombineLatest(
            advocateAudioListener.$currentLevel,
            systemAudioListener.$currentLevel
        )
        .map { max($0, $1) }
        .receive(on: DispatchQueue.main)
        .sink { [weak self] level in
            self?.advocateOverlayModel.audioLevel = level
        }

        advocateExpiryTimer?.invalidate()
        advocateExpiryTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isAdvocateActive else { return }
                let previous = self.advocateState.activeCallouts
                self.advocateState.pruneExpiredCallouts()
                if self.advocateState.activeCallouts != previous {
                    self.advocateOverlayModel.callouts = self.advocateState.activeCallouts
                }
            }
        }

        do {
            try advocateAudioListener.start(
                onSegmentReady: { [weak self] segment in
                    self?.handleAdvocateAudioSegment(segment)
                },
                onError: { [weak self] message in
                    guard let self else { return }
                    self.stopAdvocateSystemAudioCapture()
                    self.advocateAnswerCueStreamGeneration &+= 1
                    self.advocateCoachStreamGeneration &+= 1
                    self.advocateOverlayModel.isListening = false
                    self.advocateOverlayModel.isEvaluating = false
                    self.advocateOverlayModel.streamingAnswerCue = nil
                    self.advocateOverlayModel.streamingCoachCallout = nil
                    self.advocateOverlayModel.statusMessage = message
                    self.advocateExpiryTimer?.invalidate()
                    self.advocateExpiryTimer = nil
                    self.advocateLevelCancellable?.cancel()
                    self.advocateLevelCancellable = nil
                    self.advocateCoalesceFlushTask?.cancel()
                    self.advocateCoalesceFlushTask = nil
                    self.advocatePendingCoalescedText = nil
                    self.isAdvocateActive = false
                }
            )
            isAdvocateActive = true
            if advocateBrief.captureSystemAudio && hasScreenRecordingPermission {
                startAdvocateSystemAudioCapture()
            }
        } catch {
            stopAdvocateSystemAudioCapture()
            advocateOverlayModel.isListening = false
            advocateOverlayModel.isEvaluating = false
            advocateOverlayModel.statusMessage = error.localizedDescription
            advocateExpiryTimer?.invalidate()
            advocateExpiryTimer = nil
            advocateLevelCancellable?.cancel()
            advocateLevelCancellable = nil
            advocateCoalesceFlushTask?.cancel()
            advocateCoalesceFlushTask = nil
            advocatePendingCoalescedText = nil
            isAdvocateActive = false
        }
    }

    func stopAdvocateMode() {
        if !isLiveCompanionActive && !isEnrollingUserVoice {
            advocateAudioListener.stop()
        }
        advocateSystemAudioStartTask?.cancel()
        advocateSystemAudioStartTask = nil
        systemAudioListener.stop()
        callEchoDeduplicator.reset()
        isAdvocateSystemAudioActive = false

        advocateEvaluationTask?.cancel()
        advocateEvaluationTask = nil
        advocateCoalesceFlushTask?.cancel()
        advocateCoalesceFlushTask = nil
        advocatePendingCoalescedText = nil
        advocateLastEvaluationAt = nil
        advocatePendingSegments.removeAll()
        advocateExpiryTimer?.invalidate()
        advocateExpiryTimer = nil
        advocateLevelCancellable?.cancel()
        advocateLevelCancellable = nil
        advocateAnswerCueStreamGeneration &+= 1
        advocateCoachStreamGeneration &+= 1
        advocateSpeakerTracker.reset()
        advocateSpeakerTracker.isSystemAudioActive = false
        lastAdvocateEvaluatedSpeaker = .counterparty
        lastAdvocateEvaluatedSpeakerLabel = SpeakerRole.counterparty.promptTag
        advocateOverlayController.hide()
        advocateOverlayModel.isListening = false
        advocateOverlayModel.isEvaluating = false
        advocateOverlayModel.audioLevel = 0
        advocateOverlayModel.streamingAnswerCue = nil
        advocateOverlayModel.streamingCoachCallout = nil
        syncAdvocateSpeakerOverlayState()
        isAdvocateActive = false
    }

    func clearAdvocateSession() {
        advocateCoalesceFlushTask?.cancel()
        advocateCoalesceFlushTask = nil
        advocatePendingCoalescedText = nil
        callEchoDeduplicator.reset()
        advocateAnswerCueStreamGeneration &+= 1
        advocateCoachStreamGeneration &+= 1
        advocateSpeakerTracker.mode = advocateBrief.speakerMode
        advocateSpeakerTracker.loadEnrolledAllies(enrolledAllyVoiceprints)
        advocateSpeakerTracker.reset()
        advocateSpeakerTracker.isSystemAudioActive = isAdvocateSystemAudioActive
        lastAdvocateEvaluatedSpeaker = .counterparty
        lastAdvocateEvaluatedSpeakerLabel = SpeakerRole.counterparty.promptTag
        advocateState = AdvocateSessionState(brief: advocateBrief)
        advocateClaimsLedger = []
        advocateOverlayModel.streamingAnswerCue = nil
        advocateOverlayModel.streamingCoachCallout = nil
        advocateOverlayModel.callouts = []
        advocateOverlayModel.claimsTrackedCount = 0
        advocateOverlayModel.callsUsed = 0
        advocateOverlayModel.statusMessage = nil
        syncAdvocateSpeakerOverlayState()
    }

    private func handleAdvocateAudioSegment(_ segment: AdvocateAudioSegment) {
        guard isAdvocateActive else { return }
        // Keep a bounded FIFO queue so evaluations serialize cleanly without
        // racing ledger writes or falling far behind live speech.
        if advocatePendingSegments.count >= 4 {
            advocatePendingSegments.removeFirst()
        }
        advocatePendingSegments.append(segment)

        startAdvocateQueueDrainIfNeeded()
    }

    private func startAdvocateQueueDrainIfNeeded() {
        guard isAdvocateActive, advocateEvaluationTask == nil else { return }
        advocateEvaluationTask = Task { @MainActor [weak self] in
            await self?.drainAdvocateSegmentQueue()
        }
    }

    private func scheduleAdvocateCoalesceFlush(delay: TimeInterval) {
        advocateCoalesceFlushTask?.cancel()
        let clampedDelay = max(0.05, delay)
        advocateCoalesceFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(clampedDelay * 1_000_000_000))
            guard let self, self.isAdvocateActive, !Task.isCancelled else { return }
            self.advocateCoalesceFlushTask = nil
            self.startAdvocateQueueDrainIfNeeded()
        }
    }

    private func isAnswerCueTurn(for transcript: String, forceAnswerCue: Bool = false) -> Bool {
        switch advocateBrief.mode {
        case .answerCue:
            return true
        case .hybrid:
            return forceAnswerCue || AdvocateNoiseGate.looksLikeQuestion(transcript)
        case .coach:
            return false
        }
    }

    private func drainAdvocateSegmentQueue() async {
        defer { advocateEvaluationTask = nil }
        while isAdvocateActive && !Task.isCancelled {
            if !advocatePendingSegments.isEmpty {
                let nextSegment = advocatePendingSegments.removeFirst()
                await processAdvocateAudioSegment(nextSegment)
            } else if let pending = advocatePendingCoalescedText, !pending.isEmpty {
                let minInterval = isAnswerCueTurn(for: pending)
                    ? Self.advocateFastCueIntervalSeconds
                    : Self.advocateMinEvaluationIntervalSeconds
                let elapsed = advocateLastEvaluationAt.map { Date().timeIntervalSince($0) } ?? .infinity
                if elapsed < minInterval {
                    scheduleAdvocateCoalesceFlush(delay: minInterval - elapsed)
                    break
                }
                advocateCoalesceFlushTask?.cancel()
                advocateCoalesceFlushTask = nil
                advocatePendingCoalescedText = nil
                let advocateBackend = advocateBackendOverride ?? roleBackend(for: .chat)
                await evaluateAdvocateTranscript(
                    pending,
                    advocateBackend: advocateBackend,
                    speakerRole: lastAdvocateEvaluatedSpeaker,
                    speakerLabel: lastAdvocateEvaluatedSpeakerLabel
                )
            } else {
                break
            }
        }
    }

    private func processAdvocateAudioSegment(_ segment: AdvocateAudioSegment) async {
        guard isAdvocateActive, !Task.isCancelled else { return }

        let advocateBackend = advocateBackendOverride ?? roleBackend(for: .chat)
        let languageHint: String = {
            let calloutHint = advocateBrief.calloutLanguage.whisperLanguageHint
            if !calloutHint.isEmpty { return calloutHint }
            return spokenLanguageMode.whisperLanguageHint
        }()

        // Run Whisper transcription and CAM++ neural speaker embedding in parallel
        // so speaker verification adds zero sequential latency to the live path.
        let shouldExtractNeural = SherpaSpeakerEmbeddingProvider.isModelInstalled
            && advocateBrief.speakerMode != .alwaysCounterparty
        let samplesForEmbedding = segment.floatSamples

        async let transcriptTask = transcribeAudioSegment(
            segment,
            effectiveBackend: advocateBackend,
            languageHint: languageHint
        )
        async let neuralTask: (embedding: [Float], modelName: String)? = shouldExtractNeural
            ? SherpaSpeakerEmbeddingProvider.shared.extractEmbedding(
                from: samplesForEmbedding,
                sampleRate: 16_000
            )
            : nil

        let (rawTranscript, neuralResult) = await (transcriptTask, neuralTask)
        guard isAdvocateActive, !Task.isCancelled else { return }
        guard let rawTranscript else { return }

        let transcript = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !transcript.isEmpty else { return }

        // Deduplicate laptop speakerphone echo bleed when system call audio is active.
        if segment.source == .systemAudio {
            callEchoDeduplicator.recordSystemAudioUtterance(transcript, at: segment.capturedAt)
        } else if segment.source == .microphone && isAdvocateSystemAudioActive {
            if callEchoDeduplicator.isLikelySystemAudioEcho(transcript, at: segment.capturedAt) {
                return
            }
        }

        // Dual-world speaker attribution: hardware-separates Mic vs Call Audio
        // and uses neural + acoustic speaker diarization for real-world rooms.
        let speakerResult = advocateSpeakerTracker.classify(
            source: segment.source,
            samples: segment.floatSamples,
            sampleRate: 16_000,
            neuralEmbedding: neuralResult?.embedding,
            neuralModelName: neuralResult?.modelName
        )
        syncAdvocateSpeakerOverlayState()

        if speakerResult.role == .user {
            let allyPromptLabel = speakerResult.matchedAllyPromptLabel ?? SpeakerRole.user.promptTag
            let allyShortLabel = speakerResult.matchedAllyShortLabel ?? SpeakerRole.user.shortDisplayLabel
            advocateState.appendTurn(
                AdvocateTranscriptTurn(
                    speakerLabel: allyPromptLabel,
                    text: transcript,
                    speakerRole: .user
                )
            )
            advocateOverlayModel.statusMessage = "\(allyShortLabel): \(String(transcript.prefix(110)))"
            return
        }

        let displayPrefix = segment.source == .systemAudio
            ? "Call"
            : (speakerResult.clusterLabel ?? speakerResult.role.shortDisplayLabel)
        let speakerLabel = speakerResult.clusterLabel ?? speakerResult.role.promptTag

        advocateOverlayModel.statusMessage = "\(displayPrefix): \(String(transcript.prefix(110)))"
        lastAdvocateEvaluatedSpeaker = speakerResult.role
        lastAdvocateEvaluatedSpeakerLabel = speakerLabel

        // Deterministic noise gate: 0 LLM calls on backchannels, filler, or repeats.
        guard AdvocateNoiseGate.shouldEvaluate(
            transcript,
            previousEvaluatedText: advocateState.lastEvaluatedTranscript,
            mode: advocateBrief.mode
        ) else {
            return
        }

        let answerCueTurn = isAnswerCueTurn(for: transcript)
        let minInterval = answerCueTurn
            ? Self.advocateFastCueIntervalSeconds
            : Self.advocateMinEvaluationIntervalSeconds

        // Low-latency turn coalescing: enforce a 0.25 s fast floor for Answer Cue
        // questions and a 1.2 s coalesce window for Coach claims.
        let combined: String
        if let existing = advocatePendingCoalescedText, !existing.isEmpty {
            combined = "\(existing) \(transcript)"
        } else {
            combined = transcript
        }

        if let lastEval = advocateLastEvaluationAt {
            let elapsed = Date().timeIntervalSince(lastEval)
            if elapsed < minInterval {
                advocatePendingCoalescedText = combined
                scheduleAdvocateCoalesceFlush(delay: minInterval - elapsed)
                return
            }
        }

        advocateCoalesceFlushTask?.cancel()
        advocateCoalesceFlushTask = nil
        advocatePendingCoalescedText = nil
        await evaluateAdvocateTranscript(
            combined,
            advocateBackend: advocateBackend,
            speakerRole: speakerResult.role,
            speakerLabel: speakerLabel,
            forceAnswerCue: answerCueTurn
        )
    }

    private func evaluateAdvocateTranscript(
        _ transcript: String,
        advocateBackend primaryBackend: InferenceBackend,
        speakerRole: SpeakerRole = .counterparty,
        speakerLabel: String? = nil,
        forceAnswerCue: Bool = false,
        appendTurn: Bool = true
    ) async {
        guard isAdvocateActive, !Task.isCancelled else { return }

        let answerCueTurn = isAnswerCueTurn(for: transcript, forceAnswerCue: forceAnswerCue)
        let turnLabel = answerCueTurn ? "Answer Cue" : "Advocate"

        if appendTurn {
            advocateState.appendTurn(
                AdvocateTranscriptTurn(
                    speakerLabel: speakerLabel ?? speakerRole.promptTag,
                    text: transcript,
                    speakerRole: speakerRole
                )
            )
        }
        advocateState.lastEvaluatedTranscript = transcript
        advocateLastEvaluationAt = Date()

        advocateOverlayModel.isEvaluating = true
        defer { advocateOverlayModel.isEvaluating = false }

        let startedAt = Date()
        let fallbackModelId = selectedIdentifier(for: .chat, backend: primaryBackend) ?? primaryBackend.shortName
        let resolvedTarget: ResolvedRoleTarget
        do {
            resolvedTarget = try await resolveTarget(role: .chat, backend: primaryBackend, requiresVision: false)
        } catch let error as InferenceError {
            if StudioFailoverPolicy.shouldFailoverToMaple(
                error: error,
                backend: primaryBackend,
                enabled: ModelPreferences.autoFailoverToMaple,
                receivedAnyToken: false
            ), let mapleTarget = try? await resolveTarget(role: .chat, backend: .piMaple, requiresVision: false) {
                resolvedTarget = mapleTarget
            } else {
                recordFailedTurn(
                    label: turnLabel,
                    backend: primaryBackend,
                    modelId: fallbackModelId,
                    startedAt: startedAt
                )
                advocateOverlayModel.statusMessage = "\(turnLabel) engine unavailable"
                return
            }
        } catch {
            recordFailedTurn(
                label: turnLabel,
                backend: primaryBackend,
                modelId: fallbackModelId,
                startedAt: startedAt
            )
            advocateOverlayModel.statusMessage = "\(turnLabel) engine unavailable"
            return
        }

        guard isAdvocateActive, !Task.isCancelled else { return }

        let resolvedSpeakerLabel = speakerLabel ?? speakerRole.promptTag

        if answerCueTurn {
            let messages = AdvocatePromptBuilder.buildAnswerCueMessages(
                state: advocateState,
                latestUtterance: transcript,
                personalFacts: personalQuickFacts,
                latestSpeaker: speakerRole,
                latestSpeakerLabel: resolvedSpeakerLabel
            )

            advocateOverlayModel.callsUsed += 1
            advocateAnswerCueStreamGeneration &+= 1
            let streamGen = advocateAnswerCueStreamGeneration
            advocateOverlayModel.streamingAnswerCue = nil
            defer {
                advocateAnswerCueStreamGeneration &+= 1
                advocateOverlayModel.streamingAnswerCue = nil
            }

            do {
                let (rawReply, metrics) = try await streamInferenceTurn(
                    target: resolvedTarget,
                    role: .chat,
                    messages: messages,
                    temperature: 0.2,
                    maxTokens: 240,
                    thinkingLevel: .off,
                    resetSession: true,
                    turnHeader: "answer-cue",
                    onFailoverNotice: { [weak self] notice in
                        self?.advocateOverlayModel.statusMessage = notice
                    },
                    onAccumulated: { [weak self] accumulated in
                        let parsed = AnswerCueStreamParser.parsePartial(accumulated)
                        Task { @MainActor [weak self] in
                            guard let self,
                                  self.isAdvocateActive,
                                  self.advocateAnswerCueStreamGeneration == streamGen else { return }
                            if let parsed {
                                self.advocateOverlayModel.streamingAnswerCue = parsed.isNoop ? nil : parsed
                            }
                        }
                    }
                )
                guard isAdvocateActive, !Task.isCancelled else { return }
                advocateAnswerCueStreamGeneration &+= 1
                advocateOverlayModel.streamingAnswerCue = nil
                recordRecentTurn(label: "Answer Cue", metrics: metrics, succeeded: true)

                if let evaluation = AnswerCueStreamParser.finalize(rawReply) {
                    advocateState.apply(evaluation)
                    advocateClaimsLedger = advocateState.claimsLedger
                    advocateOverlayModel.claimsTrackedCount = advocateState.claimsLedger.count
                    advocateOverlayModel.callouts = advocateState.activeCallouts
                }
            } catch InferenceError.cancelled, is CancellationError {
                return
            } catch {
                guard isAdvocateActive else { return }
                recordFailedTurn(
                    label: "Answer Cue",
                    backend: resolvedTarget.backend,
                    modelId: resolvedTarget.modelId,
                    startedAt: startedAt
                )
                advocateOverlayModel.statusMessage = "Answer cue failed"
            }
            return
        }

        let messages = AdvocatePromptBuilder.buildMessages(
            state: advocateState,
            latestUtterance: transcript,
            personalFacts: personalQuickFacts,
            latestSpeaker: speakerRole,
            latestSpeakerLabel: resolvedSpeakerLabel
        )

        advocateOverlayModel.callsUsed += 1
        advocateCoachStreamGeneration &+= 1
        let coachStreamGen = advocateCoachStreamGeneration
        advocateOverlayModel.streamingCoachCallout = nil
        defer {
            advocateCoachStreamGeneration &+= 1
            advocateOverlayModel.streamingCoachCallout = nil
        }

        do {
            let (rawReply, metrics) = try await streamInferenceTurn(
                target: resolvedTarget,
                role: .chat,
                messages: messages,
                temperature: 0.2,
                maxTokens: 300,
                thinkingLevel: .off,
                resetSession: true,
                turnHeader: "advocate-eval",
                onFailoverNotice: { [weak self] notice in
                    self?.advocateOverlayModel.statusMessage = notice
                },
                onAccumulated: { [weak self] accumulated in
                    let parsed = AdvocateCoachStreamParser.parsePartial(accumulated)
                    Task { @MainActor [weak self] in
                        guard let self,
                              self.isAdvocateActive,
                              self.advocateCoachStreamGeneration == coachStreamGen else { return }
                        if let parsed {
                            self.advocateOverlayModel.streamingCoachCallout = parsed.isNoop ? nil : parsed
                        }
                    }
                }
            )
            guard isAdvocateActive, !Task.isCancelled else { return }
            advocateCoachStreamGeneration &+= 1
            advocateOverlayModel.streamingCoachCallout = nil
            recordRecentTurn(label: "Advocate", metrics: metrics, succeeded: true)

            if let evaluation = AdvocateResponseParser.parse(rawReply) {
                advocateState.apply(evaluation)
                advocateClaimsLedger = advocateState.claimsLedger
                advocateOverlayModel.claimsTrackedCount = advocateState.claimsLedger.count
                advocateOverlayModel.callouts = advocateState.activeCallouts
            }
        } catch InferenceError.cancelled, is CancellationError {
            return
        } catch {
            guard isAdvocateActive else { return }
            recordFailedTurn(
                label: "Advocate",
                backend: resolvedTarget.backend,
                modelId: resolvedTarget.modelId,
                startedAt: startedAt
            )
            advocateOverlayModel.statusMessage = "Evaluation failed"
        }
    }

    // MARK: - Continuous Live Companion (Hands-Free Voice + Screen Watching)

    private func configureLiveCompanionOverlayCallbacks() {
        liveCompanionOverlayModel.onToggleWatchScreen = { [weak self] in
            guard let self else { return }
            self.setLiveCompanionWatchScreen(!self.liveCompanionWatchScreen)
        }
        liveCompanionOverlayModel.onStopRequested = { [weak self] in
            self?.stopLiveCompanionMode()
        }
    }

    func setLiveCompanionWatchScreen(_ enabled: Bool) {
        guard enabled != liveCompanionWatchScreen else { return }
        liveCompanionWatchScreen = enabled
        ModelPreferences.liveCompanionWatchScreen = enabled
        liveCompanionOverlayModel.watchScreen = enabled
    }

    func setLiveCompanionShortcut(_ option: BuddyPushToTalkShortcut.ShortcutOption) {
        guard option != liveCompanionShortcut else { return }
        liveCompanionShortcut = option
        ModelPreferences.liveCompanionShortcut = option
        voiceSessionController.setLiveCompanionShortcut(option)
    }

    func toggleLiveCompanionMode() {
        if isLiveCompanionActive {
            stopLiveCompanionMode()
        } else {
            startLiveCompanionMode()
        }
    }

    func startLiveCompanionMode() {
        // Mutual exclusion with Silent Advocate & voice enrollment: all share `advocateAudioListener`.
        if isEnrollingUserVoice {
            cancelUserVoiceEnrollment()
        }
        if isAdvocateActive {
            stopAdvocateMode()
        }

        if buddyDictationManager.isDictationInProgress {
            buddyDictationManager.cancelCurrentDictation(preserveDraftText: false)
        }

        liveCompanionTurnTask?.cancel()
        liveCompanionTurnTask = nil
        liveCompanionBargeInTask?.cancel()
        liveCompanionBargeInTask = nil
        liveCompanionBargeInActiveForUtterance = false
        liveCompanionSpeechDrainTask?.cancel()
        liveCompanionSpeechDrainTask = nil
        liveCompanionEchoGate.reset()
        lastLiveCompanionUtterance = nil
        liveCompanionCallsUsed = 0

        let chatBackend = roleBackend(for: .chat)
        liveCompanionOverlayModel.isListening = true
        liveCompanionOverlayModel.isThinking = false
        liveCompanionOverlayModel.isSpeaking = false
        liveCompanionOverlayModel.isFullDuplex = fullDuplexVoiceBargeIn
        liveCompanionOverlayModel.isAECActive = false
        liveCompanionOverlayModel.watchScreen = liveCompanionWatchScreen
        liveCompanionOverlayModel.audioLevel = 0
        liveCompanionOverlayModel.callsUsed = 0
        liveCompanionOverlayModel.lastHeardPreview = nil
        liveCompanionOverlayModel.backendLabel = chatBackend.shortName

        liveCompanionOverlayController.show(model: liveCompanionOverlayModel)
        prewarmActiveHarnesses()

        liveCompanionLevelCancellable?.cancel()
        liveCompanionLevelCancellable = advocateAudioListener.$currentLevel
            .receive(on: DispatchQueue.main)
            .sink { [weak self] level in
                self?.liveCompanionOverlayModel.audioLevel = level
            }

        do {
            try advocateAudioListener.start(
                enableVoiceProcessingAEC: fullDuplexVoiceBargeIn,
                onSpeechOnset: { [weak self] rms, duration in
                    self?.handleLiveCompanionSpeechOnset(rms: rms, sustainedDuration: duration)
                },
                onSegmentReady: { [weak self] segment in
                    self?.handleLiveCompanionAudioSegment(segment)
                },
                onError: { [weak self] message in
                    guard let self else { return }
                    self.liveCompanionOverlayModel.isListening = false
                    self.liveCompanionOverlayModel.isThinking = false
                    self.liveCompanionOverlayModel.isSpeaking = false
                    self.liveCompanionOverlayModel.isAECActive = false
                    self.liveCompanionOverlayModel.lastHeardPreview = message
                    self.liveCompanionLevelCancellable?.cancel()
                    self.liveCompanionLevelCancellable = nil
                    self.isLiveCompanionActive = false
                }
            )
            liveCompanionOverlayModel.isAECActive = advocateAudioListener.isVoiceProcessingActive
            isLiveCompanionActive = true
        } catch {
            liveCompanionOverlayModel.isListening = false
            liveCompanionOverlayModel.isThinking = false
            liveCompanionOverlayModel.isSpeaking = false
            liveCompanionOverlayModel.isAECActive = false
            liveCompanionOverlayModel.lastHeardPreview = error.localizedDescription
            liveCompanionLevelCancellable?.cancel()
            liveCompanionLevelCancellable = nil
            isLiveCompanionActive = false
        }
    }

    func stopLiveCompanionMode() {
        liveCompanionTurnTask?.cancel()
        liveCompanionTurnTask = nil
        liveCompanionBargeInTask?.cancel()
        liveCompanionBargeInTask = nil
        liveCompanionBargeInActiveForUtterance = false
        liveCompanionSpeechDrainTask?.cancel()
        liveCompanionSpeechDrainTask = nil
        if !isAdvocateActive && !isEnrollingUserVoice {
            advocateAudioListener.stop()
        }
        liveCompanionLevelCancellable?.cancel()
        liveCompanionLevelCancellable = nil
        liveCompanionOverlayController.hide()
        liveCompanionOverlayModel.isListening = false
        liveCompanionOverlayModel.isThinking = false
        liveCompanionOverlayModel.isSpeaking = false
        liveCompanionOverlayModel.isAECActive = false
        liveCompanionOverlayModel.audioLevel = 0
        liveCompanionEchoGate.reset()
        isLiveCompanionActive = false
    }

    /// Full-duplex speech-onset handler: after ~220 ms of sustained user voice,
    /// immediately flushes queued TTS audio and (when not driving) cancels the
    /// in-flight LLM reply so the user can interrupt naturally mid-sentence.
    private func handleLiveCompanionSpeechOnset(rms: Float, sustainedDuration: TimeInterval) {
        guard isLiveCompanionActive else { return }
        let isSpeaking = speechSynthesizer.isPlaying || voiceState == .responding
        let isActivelyDriving = isDriving && (driveAgentRun?.isActive == true)
        let isBusy = isSpeaking || currentResponseTask != nil || isActivelyDriving
        guard FullDuplexPolicy.shouldTriggerBargeInOnSpeechOnset(
            fullDuplexEnabled: fullDuplexVoiceBargeIn,
            isAssistantBusy: isBusy,
            rmsLevel: rms,
            sustainedSpeechSeconds: sustainedDuration,
            voiceProcessingAECActive: advocateAudioListener.isVoiceProcessingActive
        ) else {
            return
        }

        liveCompanionBargeInActiveForUtterance = true
        if isSpeaking {
            speechSynthesizer.stopPlayback()
            liveCompanionSpeechDrainTask?.cancel()
            liveCompanionSpeechDrainTask = nil
            liveCompanionEchoGate.reset()
            liveCompanionOverlayModel.isSpeaking = false
            if !isActivelyDriving {
                voiceState = .idle
            }
        }
        if !isActivelyDriving, currentResponseTask != nil {
            currentResponseTask?.cancel()
            currentResponseTask = nil
            let activeChatBackend = roleBackend(for: .chat)
            let activeProvider = provider(for: activeChatBackend)
            Task {
                await activeProvider.abortActiveRequest()
            }
            liveCompanionOverlayModel.isThinking = false
        }
        liveCompanionOverlayModel.lastHeardPreview = isActivelyDriving
            ? "Listening to steer…"
            : "Interrupted · Listening…"
        syncChatHistoryNotchStatus()
    }

    private func handleLiveCompanionAudioSegment(_ segment: AdvocateAudioSegment) {
        guard isLiveCompanionActive else { return }
        let segmentStart = Date().addingTimeInterval(-segment.durationSeconds)
        let wasAssistantSpeaking = speechSynthesizer.isPlaying || voiceState == .responding
        let hadBargeIn = liveCompanionBargeInActiveForUtterance
        liveCompanionBargeInActiveForUtterance = false

        let isActivelyDriving = isDriving && (driveAgentRun?.isActive == true)
        let isBusy = wasAssistantSpeaking || currentResponseTask != nil || isActivelyDriving

        if fullDuplexVoiceBargeIn && isBusy {
            // Full-duplex concurrent path: accept speech during TTS, streaming replies,
            // or active Drive runs, relying on hardware Voice Processing AEC + echo filter.
            let chatBackend = roleBackend(for: .chat)
            let languageHint = spokenLanguageMode.whisperLanguageHint
            liveCompanionBargeInTask?.cancel()
            liveCompanionBargeInTask = Task { @MainActor [weak self] in
                guard let self else { return }
                defer { self.liveCompanionBargeInTask = nil }

                guard let rawTranscript = await self.transcribeAudioSegment(
                    segment,
                    effectiveBackend: chatBackend,
                    languageHint: languageHint
                ) else {
                    return
                }
                guard self.isLiveCompanionActive, !Task.isCancelled else { return }

                let stillDriving = self.isDriving && (self.driveAgentRun?.isActive == true)
                let action = FullDuplexPolicy.classifyInterruption(
                    transcript: rawTranscript,
                    isDriving: stillDriving,
                    isDrivePaused: self.driveAgentRun?.isPaused ?? false,
                    isAwaitingConsent: self.driveAgentRun?.isAwaitingConsent ?? false,
                    recentAssistantUtterance: self.lastSpokenAnswer,
                    capturedDuringAssistantSpeech: wasAssistantSpeaking || hadBargeIn
                )
                await self.dispatchFullDuplexAction(action, chatBackend: chatBackend)
            }
            return
        }

        guard liveCompanionEchoGate.shouldAcceptAudioSegment(
            isAssistantSpeaking: wasAssistantSpeaking,
            segmentStartedAt: segmentStart
        ) else {
            return
        }
        guard currentResponseTask == nil, liveCompanionTurnTask == nil else {
            return
        }

        let chatBackend = roleBackend(for: .chat)
        let languageHint = spokenLanguageMode.whisperLanguageHint
        liveCompanionTurnTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.liveCompanionTurnTask = nil }

            guard let rawTranscript = await self.transcribeAudioSegment(
                segment,
                effectiveBackend: chatBackend,
                languageHint: languageHint
            ) else {
                return
            }
            guard self.isLiveCompanionActive, !Task.isCancelled else { return }
            if !self.fullDuplexVoiceBargeIn {
                guard self.liveCompanionEchoGate.shouldAcceptAudioSegment(
                    isAssistantSpeaking: self.speechSynthesizer.isPlaying || self.voiceState == .responding,
                    segmentStartedAt: segmentStart
                ) else {
                    return
                }
                guard self.currentResponseTask == nil else { return }
            }

            let stillDriving = self.isDriving && (self.driveAgentRun?.isActive == true)
            if stillDriving {
                let action = FullDuplexPolicy.classifyInterruption(
                    transcript: rawTranscript,
                    isDriving: true,
                    isDrivePaused: self.driveAgentRun?.isPaused ?? false,
                    isAwaitingConsent: self.driveAgentRun?.isAwaitingConsent ?? false,
                    recentAssistantUtterance: self.lastSpokenAnswer,
                    capturedDuringAssistantSpeech: wasAssistantSpeaking || hadBargeIn
                )
                await self.dispatchFullDuplexAction(action, chatBackend: chatBackend)
                return
            }

            let transcript = rawTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
            if LiveCompanionPolicy.wantsStopLiveCompanion(transcript) {
                await self.handleLiveCompanionStopCommand(transcript)
                return
            }

            guard LiveCompanionPolicy.shouldProcessUtterance(
                transcript,
                previousUserUtterance: self.lastLiveCompanionUtterance
            ) else {
                return
            }

            self.lastLiveCompanionUtterance = transcript
            self.lastTranscript = transcript
            self.liveCompanionOverlayModel.lastHeardPreview = String(transcript.prefix(64))
            self.liveCompanionOverlayModel.backendLabel = chatBackend.shortName
            self.liveCompanionCallsUsed += 1
            self.liveCompanionOverlayModel.callsUsed = self.liveCompanionCallsUsed
            self.liveCompanionOverlayModel.isThinking = true
            self.liveCompanionOverlayModel.isSpeaking = false
            self.syncChatHistoryNotchStatus()
            self.sendTranscriptToLocalModel(transcript: transcript, fromLiveCompanion: true)
        }
    }

    private func dispatchFullDuplexAction(
        _ action: FullDuplexAction,
        chatBackend: InferenceBackend
    ) async {
        switch action {
        case .ignore:
            return
        case .deliverConsent(let answer):
            liveCompanionOverlayModel.lastHeardPreview = "Consent: \(answer == .no ? "No" : "Yes")"
            driveAgentRun?.deliverSpokenConsent(answer)
        case .stopDrive:
            liveCompanionOverlayModel.lastHeardPreview = "Stopped Drive"
            driveAgentRun?.stop(byTalkPress: true)
            speechSynthesizer.stopPlayback()
        case .pauseDrive:
            liveCompanionOverlayModel.lastHeardPreview = "Paused Drive"
            driveAgentRun?.pause()
        case .resumeDrive:
            liveCompanionOverlayModel.lastHeardPreview = "Resumed Drive"
            driveAgentRun?.resume()
        case .undoLastStep:
            liveCompanionOverlayModel.lastHeardPreview = "Undoing last step…"
            driveAgentRun?.requestUndoLastStep()
        case .steerDrive(let instruction):
            let snapshot = driveAgentRun?.liveStatusSnapshot()
            let disposition = DualSystemDispatcher.classify(
                transcript: instruction,
                activeTask: snapshot
            )
            switch disposition {
            case .stopBackground:
                liveCompanionOverlayModel.lastHeardPreview = "Stopped Drive"
                driveAgentRun?.stop(byTalkPress: true)
                speechSynthesizer.stopPlayback()
            case .statusCheck:
                let statusLine = snapshot?.spokenStatusLine ?? "working on your task right now."
                liveCompanionOverlayModel.lastHeardPreview = "Status: \(String(statusLine.prefix(52)))"
                recordConversationExchange(
                    user: instruction,
                    assistant: statusLine,
                    routeLabel: "Background Status",
                    isLiveCompanion: true,
                    inputSource: .voice
                )
                await speakOnly(statusLine, speakAloud: true)
                await drainLiveCompanionSpeechIfNeeded()
                liveCompanionEchoGate.recordSpeechEnded()
            case .steerBackground(let directive, let requiresFreshReGround):
                liveCompanionOverlayModel.lastHeardPreview = "Steer: \(String(directive.prefix(56)))"
                driveAgentRun?.steer(directive, requiresFreshReGround: requiresFreshReGround)
            case .foregroundConversation(let query):
                liveCompanionOverlayModel.lastHeardPreview = "Chat: \(String(query.prefix(56)))"
                handleForegroundConversationDuringDrive(
                    query: query,
                    speakAloud: true,
                    fromLiveCompanion: true,
                    inputSource: .voice
                )
            }
        case .bargeInNewTurn(let transcript):
            if LiveCompanionPolicy.wantsStopLiveCompanion(transcript) {
                await handleLiveCompanionStopCommand(transcript)
                return
            }
            speechSynthesizer.stopPlayback()
            liveCompanionSpeechDrainTask?.cancel()
            liveCompanionSpeechDrainTask = nil
            if currentResponseTask != nil {
                currentResponseTask?.cancel()
                currentResponseTask = nil
                let activeProvider = provider(for: chatBackend)
                Task {
                    await activeProvider.abortActiveRequest()
                }
            }
            lastLiveCompanionUtterance = transcript
            lastTranscript = transcript
            liveCompanionOverlayModel.lastHeardPreview = String(transcript.prefix(64))
            liveCompanionOverlayModel.backendLabel = chatBackend.shortName
            liveCompanionCallsUsed += 1
            liveCompanionOverlayModel.callsUsed = liveCompanionCallsUsed
            liveCompanionOverlayModel.isThinking = true
            liveCompanionOverlayModel.isSpeaking = false
            syncChatHistoryNotchStatus()
            sendTranscriptToLocalModel(transcript: transcript, fromLiveCompanion: true)
        }
    }

    /// Answers a standalone conversational question concurrently in the foreground while a
    /// background Drive task continues running undisturbed (`DualSystemDispatcher`).
    private func handleForegroundConversationDuringDrive(
        query: String,
        speakAloud: Bool,
        fromLiveCompanion: Bool,
        inputSource: ChatInputSource
    ) {
        foregroundDuringDriveTask?.cancel()
        foregroundDuringDriveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { self.foregroundDuringDriveTask = nil }

            let chatBackend = self.roleBackend(for: .chat)
            let responseLanguage = self.effectiveResponseLanguage(for: query)
            let baseSystem = responseLanguage == .bengali
                ? "তুমি একজন সংক্ষিপ্ত, সহায়ক ম্যাক সহকারী। ব্যবহারকারীর ব্যাকগ্রাউন্ড কাজ চলমান অবস্থায় এই প্রশ্নের ১–২ বাক্যে সরাসরি বাংলায় উত্তর দাও।"
                : "You are a concise, helpful Mac assistant. A background desktop task is running simultaneously; answer this standalone foreground question directly in 1–2 brief spoken sentences without mentioning or altering the background task."
            let messages: [InferenceChatMessage] = [
                InferenceChatMessage(role: "system", content: baseSystem),
                InferenceChatMessage(role: "user", content: query),
            ]
            do {
                let target = try await self.resolveTarget(
                    role: .chat,
                    backend: chatBackend,
                    requiresVision: false
                )
                let accumulator = AccumulatedTextBox()
                let result = try await self.streamOnce(
                    target: target,
                    role: .chat,
                    messages: messages,
                    temperature: 0.4,
                    maxTokens: 240,
                    thinkingLevel: .off,
                    resetSession: true,
                    turnHeader: "foreground-during-drive",
                    accumulator: accumulator,
                    onAccumulated: { _ in }
                )
                guard !Task.isCancelled else { return }
                let reply = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !reply.isEmpty else { return }
                self.recordConversationExchange(
                    user: query,
                    assistant: reply,
                    routeLabel: "Foreground Chat",
                    isLiveCompanion: fromLiveCompanion,
                    inputSource: inputSource
                )
                self.lastSpokenAnswer = reply
                if speakAloud {
                    await self.speakOnly(reply, speakAloud: true)
                    if fromLiveCompanion {
                        await self.drainLiveCompanionSpeechIfNeeded()
                        self.liveCompanionEchoGate.recordSpeechEnded()
                    }
                }
            } catch is CancellationError {
                return
            } catch {
                print("⚠️ Foreground chat during Drive failed: \(error)")
            }
        }
    }

    private func handleLiveCompanionStopCommand(_ transcript: String) async {
        let stopResponseLanguage: SpokenLanguage =
            (spokenLanguageMode == .bengali || SpokenLanguageDetector.containsBengaliScript(transcript))
            ? .bengali
            : .english
        let stopMessage = (stopResponseLanguage == .bengali)
            ? "লাইভ মোড থামানো হলো।"
            : "live mode paused."
        stopLiveCompanionMode()
        await speakOnly(stopMessage)
        presentBengaliVoiceFallbackTextIfNeeded(
            spokenText: stopMessage,
            responseLanguage: stopResponseLanguage
        )
        if !buddyDictationManager.isDictationInProgress {
            voiceState = .idle
        }
    }

    private func drainLiveCompanionSpeechIfNeeded() async {
        guard isLiveCompanionActive else { return }
        liveCompanionOverlayModel.isThinking = false
        if speechSynthesizer.isPlaying {
            liveCompanionOverlayModel.isSpeaking = true
            syncChatHistoryNotchStatus()
            let deadline = Date().addingTimeInterval(45)
            while speechSynthesizer.isPlaying && isLiveCompanionActive && !Task.isCancelled && Date() < deadline {
                try? await Task.sleep(nanoseconds: 60_000_000)
            }
            liveCompanionEchoGate.recordSpeechEnded()
        }
        liveCompanionOverlayModel.isSpeaking = false
        syncChatHistoryNotchStatus()
    }

    private func scheduleLiveCompanionSpeechDrain() {
        liveCompanionSpeechDrainTask?.cancel()
        liveCompanionSpeechDrainTask = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.drainLiveCompanionSpeechIfNeeded()
        }
    }

    // MARK: - Self-Introspection Runtime Snapshot

    func currentRuntimeCapabilities() -> LocalClickyRuntimeCapabilities {
        let chatBackend = roleBackend(for: .chat)
        let visionBackend = roleBackend(for: .vision)
        let groundingBackend = roleBackend(for: .grounding)
        let driveBackend = ModelPreferences.driveBackend
        let advocateBackend = advocateBackendOverride ?? chatBackend

        let hasVisionModel: Bool = {
            if let profile = resolvedProfile(for: .vision, backend: visionBackend) {
                return profile.supportsVision
            }
            return !providerCatalog.models(for: visionBackend, role: .vision).isEmpty
                || customProfiles.contains { $0.backend == visionBackend && $0.roles.contains(.vision) && $0.supportsVision }
        }()

        let hasGroundingModel: Bool = {
            if let profile = resolvedProfile(for: .grounding, backend: groundingBackend) {
                return profile.supportsVision
            }
            return !providerCatalog.models(for: groundingBackend, role: .grounding).isEmpty
                || !providerCatalog.models(for: groundingBackend, role: .vision).isEmpty
                || customProfiles.contains { $0.backend == groundingBackend && $0.roles.contains(.grounding) && $0.supportsVision }
        }()

        return LocalClickyRuntimeCapabilities(
            activeBackend: activeBackend,
            chatBackend: chatBackend,
            visionBackend: visionBackend,
            groundingBackend: groundingBackend,
            driveBackend: driveBackend,
            advocateBackend: advocateBackend,
            hasVisionModel: hasVisionModel,
            hasGroundingModel: hasGroundingModel,
            talkShortcut: BuddyPushToTalkShortcut.pushToTalkDisplayText,
            dictationTriggerModeName: dictationTriggerMode.displayName,
            driveShortcut: nil,
            advocateShortcut: advocateShortcut.displayText,
            liveCompanionShortcut: liveCompanionShortcut.displayText,
            isAdvocateActive: isAdvocateActive,
            isLiveCompanionActive: isLiveCompanionActive,
            liveCompanionWatchScreen: liveCompanionWatchScreen,
            spokenLanguageMode: spokenLanguageMode,
            sttPreference: voiceSTTPreference,
            ttsPreference: voiceTTSPreference,
            isBengaliSTTInstalled: isBengaliSTTInstalled,
            isBengaliTTSAvailable: isBengaliTTSAvailable,
            drawingEnabled: drawingEnabled,
            autoWebSearchOnPageGap: ModelPreferences.autoWebSearchOnPageGap
        )
    }

    // MARK: - Shared Continuous Audio Segment Transcription

    private func transcribeAudioSegment(
        _ segment: AdvocateAudioSegment,
        effectiveBackend: InferenceBackend,
        languageHint: String
    ) async -> String? {
        let effectiveSTT = voiceSTTPreference.effectivePreference(activeBackend: effectiveBackend)

        // 0. Fast English-only ANE path (0% Studio GPU / 0% CPU Whisper wait) when
        // Auto STT is active in English mode and Apple Speech is already authorized.
        if voiceSTTPreference == .auto && spokenLanguageMode == .english && languageHint == "en" {
            if let appleText = await Self.transcribeWAVWithOnDeviceAppleSpeech(wavData: segment.wavData) {
                let cleaned = appleText.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }

        // 1. Optional loopback Speech Server (only when allowed for `effectiveBackend` & healthy).
        if voiceSTTPreference.effectiveAllowsStudioSpeechServer(activeBackend: effectiveBackend) && isSpeechServerHealthy {
            if let serverResult = await LocalSpeechServerTranscriptionProvider.transcribeViaServer(
                wavData: segment.wavData,
                languageHint: languageHint,
                serverURL: ModelPreferences.resolvedSpeechServerURL
            ) {
                let cleaned = serverResult.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleaned.isEmpty {
                    return cleaned
                }
            }
        }

        // 2. Shared warm resident on-device CPU Whisper (sherpa-onnx) — zero Studio GPU load.
        if effectiveSTT != .appleBuiltIn && SherpaWhisperTranscriptionProvider.isModelInstalled {
            if let text = await SherpaWhisperTranscriptionProvider.shared.transcribeSamples(
                segment.floatSamples,
                sampleRate: 16_000,
                languageHint: languageHint
            ) {
                return text
            }
        }

        // 3. On-device Apple Speech fallback (strictly requiresOnDeviceRecognition = true).
        return await Self.transcribeWAVWithOnDeviceAppleSpeech(wavData: segment.wavData)
    }

    private static func transcribeWAVWithOnDeviceAppleSpeech(wavData: Data) async -> String? {
        guard !wavData.isEmpty,
              SFSpeechRecognizer.authorizationStatus() == .authorized else {
            return nil
        }

        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US")) ?? SFSpeechRecognizer()
        guard let recognizer, recognizer.isAvailable, recognizer.supportsOnDeviceRecognition else {
            return nil
        }

        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("localclicky-advocate-\(UUID().uuidString).wav")
        do {
            try wavData.write(to: tempURL, options: .atomic)
        } catch {
            return nil
        }
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let request = SFSpeechURLRecognitionRequest(url: tempURL)
        request.requiresOnDeviceRecognition = true
        request.shouldReportPartialResults = false
        request.taskHint = .dictation
        request.addsPunctuation = true

        final class RecognitionBox: @unchecked Sendable {
            private let lock = NSLock()
            private var finished = false
            private var task: SFSpeechRecognitionTask?
            private var continuation: CheckedContinuation<String?, Never>?

            func start(
                recognizer: SFSpeechRecognizer,
                request: SFSpeechURLRecognitionRequest,
                continuation: CheckedContinuation<String?, Never>
            ) {
                lock.lock()
                if finished {
                    lock.unlock()
                    continuation.resume(returning: nil)
                    return
                }
                self.continuation = continuation
                let recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    guard let self else { return }
                    if let result, result.isFinal {
                        let text = result.bestTranscription.formattedString
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        self.finish(with: text.isEmpty ? nil : text)
                    } else if error != nil {
                        self.finish(with: nil)
                    }
                }
                self.task = recognitionTask
                lock.unlock()
            }

            func cancel() {
                finish(with: nil)
            }

            private func finish(with value: String?) {
                lock.lock()
                guard !finished else {
                    lock.unlock()
                    return
                }
                finished = true
                let activeTask = task
                task = nil
                let activeContinuation = continuation
                continuation = nil
                lock.unlock()

                activeTask?.cancel()
                activeContinuation?.resume(returning: value)
            }
        }

        let box = RecognitionBox()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.start(recognizer: recognizer, request: request, continuation: continuation)
            }
        } onCancel: {
            box.cancel()
        }
    }

    // MARK: - Drive mode

    func stopDriveRun() {
        pendingDriveFollowUp = nil
        driveAgentRun?.stop()
        isDriving = false
    }

    private func handleDriveTranscript(
        _ transcript: String,
        fromLiveCompanion: Bool = false,
        speakAloud: Bool = true,
        inputSource: ChatInputSource? = nil,
        prefetchedAXTask: Task<DriveInitialPrefetch?, Never>? = nil,
        prefetchedPressCapture: PressCapture? = nil,
        prefetchedSpeculativeIntent: SpeculativeIntentSnapshot? = nil
    ) async {
        var handedOffPrefetch = false
        defer {
            if !handedOffPrefetch {
                prefetchedAXTask?.cancel()
                prefetchedPressCapture?.task.cancel()
            }
        }
        let resolvedInputSource = inputSource ?? (fromLiveCompanion ? .liveCompanion : .voice)
        let trimmed = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            settleAfterAction()
            return
        }
        if let run = driveAgentRun, run.isAwaitingConsent {
            run.deliverSpokenConsent(ConsentAnswer.parse(trimmed) ?? .no)
            settleAfterAction()
            return
        }

        let task: String
        if let pending = pendingDriveFollowUp {
            pendingDriveFollowUp = nil
            task = DriveTask.continued(task: pending.task, question: pending.question, answer: trimmed)
        } else {
            task = trimmed
        }

        pendingKeepFromPill = false
        let startedAt = Date()
        let driveBackend = ModelPreferences.driveBackend
        let driveProfile = ModelPreferences.selectedDriveProfileID(backend: driveBackend)
            .flatMap { id in customProfiles.first(where: { $0.id == id && $0.backend == driveBackend }) }

        let status = await ensureProviderStatus(for: driveBackend)
        guard !Task.isCancelled else { return }
        if !status.ready {
            recordFailedTurn(
                label: "Drive",
                backend: driveBackend,
                modelId: driveProfile?.baseModelId ?? driveBackend.shortName,
                startedAt: startedAt
            )
            let msg = "\(driveBackend.displayName) isn't ready: \(status.reason ?? "unavailable")"
            streamSideText(msg, holdSeconds: 6, autoDismiss: true)
            await speakReply(msg, for: trimmed, speakAloud: speakAloud, inputSource: resolvedInputSource)
            if fromLiveCompanion {
                liveCompanionEchoGate.recordSpeechEnded()
            }
            settleAfterAction()
            return
        }

        let resolvedDriveModel = resolvedDriveModelId(backend: driveBackend, profile: driveProfile)
        let isVisionCapable = isDriveModelVisionCapable(
            modelId: resolvedDriveModel,
            backend: driveBackend,
            profile: driveProfile
        )
        let accessibilityAvailable = hasAccessibilityPermission
        guard let executionMode = DriveModelGuard.executionMode(
            model: resolvedDriveModel,
            backend: driveBackend,
            profile: driveProfile,
            isVisionCapable: isVisionCapable,
            accessibilityAvailable: accessibilityAvailable
        ) else {
            recordFailedTurn(
                label: "Drive",
                backend: driveBackend,
                modelId: resolvedDriveModel.isEmpty ? driveBackend.shortName : resolvedDriveModel,
                startedAt: startedAt
            )
            let hasModels = !status.models.isEmpty || customProfiles.contains { $0.backend == driveBackend }
            let reason = DriveModelGuard.computerUseRefusalReason(
                for: driveBackend,
                hasModels: hasModels,
                accessibilityAvailable: accessibilityAvailable
            )
            streamSideText(reason, holdSeconds: 6, autoDismiss: true)
            await speakReply(reason, for: trimmed, speakAloud: speakAloud, inputSource: resolvedInputSource)
            if fromLiveCompanion {
                liveCompanionEchoGate.recordSpeechEnded()
            }
            settleAfterAction()
            return
        }

        handedOffPrefetch = true
        await startDriveRun(
            task: task,
            originalTranscript: trimmed,
            backend: driveBackend,
            profile: driveProfile,
            model: resolvedDriveModel,
            isVisionCapable: isVisionCapable,
            executionMode: executionMode,
            accessibilityAvailable: accessibilityAvailable,
            fromLiveCompanion: fromLiveCompanion,
            speakAloud: speakAloud,
            inputSource: resolvedInputSource,
            prefetchedAXTask: prefetchedAXTask,
            prefetchedPressCapture: prefetchedPressCapture,
            prefetchedSpeculativeIntent: prefetchedSpeculativeIntent
        )
    }

    private func startDriveRun(
        task: String,
        originalTranscript: String,
        backend driveBackend: InferenceBackend,
        profile driveProfile: ModelProfile?,
        model: String,
        isVisionCapable: Bool,
        executionMode: DriveExecutionMode,
        accessibilityAvailable: Bool,
        fromLiveCompanion: Bool = false,
        speakAloud: Bool = true,
        inputSource: ChatInputSource? = nil,
        prefetchedAXTask: Task<DriveInitialPrefetch?, Never>? = nil,
        prefetchedPressCapture: PressCapture? = nil,
        prefetchedSpeculativeIntent: SpeculativeIntentSnapshot? = nil
    ) async {
        let resolvedInputSource = inputSource ?? (fromLiveCompanion ? .liveCompanion : .voice)
        previousTurnUsedScreen = false
        mediaAgentRun?.interrupt(.pushToTalk)
        mediaAgentRun?.dismiss()
        draftAgentRun?.interrupt()
        draftAgentRun?.dismiss()
        driveAgentRun?.dismiss()

        let edgeCap = driveProfile?.maxScreenshotEdge ?? ModelPreferences.maxScreenshotEdge
        var initialPrefetch = await prefetchedAXTask?.value
        guard !Task.isCancelled else {
            prefetchedPressCapture?.task.cancel()
            return
        }
        if executionMode == .accessibilityOnly {
            prefetchedPressCapture?.task.cancel()
        } else if let pressCapture = prefetchedPressCapture {
            let captureAge = Double(DispatchTime.now().uptimeNanoseconds &- pressCapture.startedAtNanoseconds) / 1_000_000_000.0
            if captureAge >= 0,
               captureAge <= SpeculativePrefetchPolicy.maxReuseAgeSeconds,
               let basePrefetch = initialPrefetch,
               let rawCapture = await pressCapture.task.value {
                guard !Task.isCancelled else { return }
                let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
                let matchesDisplay: Bool = {
                    guard let windowFrame = basePrefetch.windowFrame else { return true }
                    let focusAppKitPoint = CGPoint(x: windowFrame.midX, y: primaryHeight - windowFrame.midY)
                    return rawCapture.displayFrame.contains(focusAppKitPoint)
                }()
                if matchesDisplay {
                    let fittedCapture: CompanionScreenCapture?
                    if edgeCap == pressCapture.maxLongEdge {
                        fittedCapture = rawCapture
                    } else if edgeCap > 0,
                              (pressCapture.maxLongEdge == nil && edgeCap <= 1152)
                                || pressCapture.maxLongEdge == 0
                                || (pressCapture.maxLongEdge ?? 0) > edgeCap {
                        fittedCapture = await Task.detached(priority: .userInitiated) {
                            CompanionScreenCaptureUtility.capped(rawCapture, maxLongEdge: edgeCap)
                        }.value
                        guard !Task.isCancelled else { return }
                    } else {
                        fittedCapture = nil
                    }
                    if let fittedCapture {
                        initialPrefetch = basePrefetch.withCapture(
                            fittedCapture,
                            capturedAtNanoseconds: pressCapture.startedAtNanoseconds
                        )
                    }
                }
            } else {
                pressCapture.task.cancel()
            }
        }
        if let prefetchedSpeculativeIntent {
            initialPrefetch = initialPrefetch?.withSpeculativeIntent(prefetchedSpeculativeIntent)
        }
        let driveContextWindow = (executionMode == .accessibilityOnly)
            ? LocalModels.textContextWindow
            : LocalModels.visionContextWindow

        let driveStartedAt = Date()
        var recordedDriveStepMetrics = false
        let resolvedProviderName = driveProfile?.provider
            ?? providerCatalog.status(for: driveBackend)?
                .models
                .first(where: { $0.id == model || $0.name == model })?
                .provider

        let run = DriveAgentRun(
            inferenceProvider: provider(for: driveBackend),
            backend: driveBackend,
            profile: driveProfile,
            providerName: resolvedProviderName,
            model: model,
            isVisionCapable: isVisionCapable,
            executionMode: executionMode,
            accessibilityAvailable: accessibilityAvailable,
            maxScreenshotEdge: edgeCap,
            contextWindow: driveContextWindow,
            timeoutChoice: ModelPreferences.driveCardTimeout,
            dryRun: ModelPreferences.driveDryRun,
            interlockSensitivity: ModelPreferences.interlockSensitivity,
            keyDowns: voiceSessionController.keyDownFlagsPublisher,
            speak: { [weak self] line in
                guard speakAloud else { return }
                do { try await self?.speechSynthesizer.speakText(line) }
                catch { print("⚠️ TTS error during drive run: \(error)") }
                if fromLiveCompanion || self?.isLiveCompanionActive == true {
                    self?.liveCompanionEchoGate.recordSpeechEnded()
                }
            },
            onAXWalkMeasured: { [weak self] ms in
                self?.lastAXWalkMs = ms
            },
            onTurnMetrics: { [weak self] metrics in
                recordedDriveStepMetrics = true
                self?.recordRecentTurn(label: "Drive", metrics: metrics, succeeded: true)
            }
        )
        driveAgentRun = run
        isDriving = true
        let foreground = DriveTask.wantsForeground(task)
        let taskHost = DriveTask.host(in: task)
        run.start(task: task, foreground: foreground, taskHost: taskHost, initialPrefetch: initialPrefetch) { [weak self] end in
            guard let self, self.driveAgentRun === run else { return }
            self.isDriving = false
            switch end {
            case .unreadable, .refused:
                self.recordFailedTurn(label: "Drive", backend: driveBackend, modelId: model, startedAt: driveStartedAt)
            case .capped where !recordedDriveStepMetrics:
                self.recordFailedTurn(label: "Drive", backend: driveBackend, modelId: model, startedAt: driveStartedAt)
            default:
                break
            }
            if case .askedUser(let question) = end {
                self.pendingDriveFollowUp = (task: task, question: question)
            } else {
                self.pendingDriveFollowUp = nil
            }
            let endBody = DriveNarration.endCard(end, driveKey: BuddyPushToTalkShortcut.currentShortcutOption.displayText).body
            self.recordConversationExchange(
                user: originalTranscript,
                assistant: endBody,
                routeLabel: "Drive",
                backendShortName: driveBackend.shortName,
                modelName: model,
                latencyMs: Int((Date().timeIntervalSince(driveStartedAt) * 1000).rounded()),
                isLiveCompanion: fromLiveCompanion,
                inputSource: resolvedInputSource
            )
            self.lastSpokenAnswer = endBody
            self.refreshWorkerStates()
            if fromLiveCompanion || self.isLiveCompanionActive {
                self.liveCompanionEchoGate.recordSpeechEnded()
                self.liveCompanionOverlayModel.isThinking = false
                self.liveCompanionOverlayModel.isSpeaking = false
            }
            self.settleAfterAction()
        }
    }

    /// "write a note in bear: ...": opens Bear's own link in the background and says so.
    private func handleBearNote(
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        guard let request = BearNotePlanner.request(from: transcript) else { return }
        if request.text.isEmpty {
            await speakReply(BearNotePlanner.askTextLine, for: transcript, speakAloud: speakAloud, inputSource: inputSource)
            return
        }
        let opened = await BrowserActionExecutor.openInApp(
            url: BearNotePlanner.url(for: request), bundleIdentifier: BearNotePlanner.bundleIdentifier, activates: false)
        let message = opened ? BearNotePlanner.addedLine : BearNotePlanner.failedLine
        await speakReply(message, for: transcript, speakAloud: speakAloud, inputSource: inputSource)
    }

    /// Controls the Spotify desktop app for an explicit "… on spotify" command.
    private func handleSpotifyCommand(
        transcript: String,
        speakAloud: Bool = true,
        inputSource: ChatInputSource = .voice
    ) async {
        previousTurnUsedScreen = false
        guard let action = ComputerActionPlanner.spotifyAction(from: transcript) else { return }

        let outcome = SpotifyController.perform(action)
        let message: String
        switch outcome {
        case .notInstalled:
            message = "i don't see spotify installed on your mac."
        case .permissionDenied:
            message = "i need permission to control spotify — allow it under privacy and security, automation."
        case .failed:
            message = "i couldn't get spotify to do that just now."
        case .ok:
            switch action {
            case .play: message = "playing on spotify."
            case .pause: message = "paused spotify."
            case .next: message = "skipping to the next track."
            case .previous: message = "going back a track."
            case .playQuery(let query): message = "pulling up \(query) on spotify."
            }
        }
        print("🎵 Spotify: \(action) → \(outcome)")
        recordConversationExchange(user: transcript, assistant: message, routeLabel: "Spotify", inputSource: inputSource)
        guard speakAloud else { return }
        voiceState = .responding
        do { try await speechSynthesizer.speakText(message) }
        catch { print("⚠️ TTS error during spotify: \(error)") }
    }

    // MARK: - First-run intro (blue side-text) + screen-aware joke

    /// First launch only: streams a short self-intro in the blue side-text while,
    /// in parallel, grabbing the screen; when the intro finishes, drops a
    /// screen-aware joke into the same blue text (and speaks it).
    func playFirstRunIntro() {
        // Capture + joke generation start immediately, in parallel with the intro
        // streaming — so the joke is usually ready by the time the intro ends.
        let jokeTask = Task<String?, Never> { [weak self] in
            guard let self else { return nil }
            return await self.generateScreenJoke()
        }

        let intro = "hey, i'm localclicky — your on-device mac buddy. hold control and option to talk to me, and i'll answer out loud and fly my blue cursor to things on your screen. everything runs locally on your mac, no cloud. one sec, let me see what you're up to…"
        streamSideText(intro, characterInterval: 0.026, autoDismiss: false) { [weak self] in
            guard let self else { return }
            Task { @MainActor in
                let joke = await jokeTask.value
                // If the user already started talking (side text cleared), don't barge in.
                guard self.companionSideText != nil else { return }
                if let joke, !joke.isEmpty {
                    self.streamSideText(joke, characterInterval: 0.03, holdSeconds: 9, autoDismiss: true)
                    self.voiceState = .responding
                    do { try await self.speechSynthesizer.speakText(joke) }
                    catch { /* a missing voice shouldn't break the intro */ }
                    self.voiceState = .idle
                } else {
                    self.dismissSideText()
                }
            }
        }
    }

    /// Captures the screen and produces a one-line, screen-aware joke via a
    /// two-step pipeline: the vision model glances (a simple describe it can
    /// actually do), then the wittier text model turns that into the joke.
    /// Returns nil if the screen isn't available or both steps fail.
    private func generateScreenJoke() async -> String? {
        guard hasScreenRecordingPermission else { return nil }
        guard let visionTarget = try? await resolveTargetForTurn(role: .vision, requiresVision: true),
              let chatTarget = try? await resolveTargetForTurn(role: .chat, requiresVision: false),
              let capture = try? await CompanionScreenCaptureUtility.captureCursorScreenAsJPEG(
                maxLongEdge: effectiveCaptureMaxLongEdge(profile: visionTarget.profile)
              ) else {
            return nil
        }

        // Step 1 — vision model glance.
        let glance = try? await streamInferenceTurn(
            target: visionTarget,
            role: .vision,
            messages: [
                .system(LocalPrompts.screenGlanceSystem),
                .user(LocalPrompts.screenGlanceUser, images: [capture.imageData]),
            ],
            temperature: 0.3,
            maxTokens: 60,
            thinkingLevel: .off,
            resetSession: true,
            turnHeader: nil,
            onAccumulated: { _ in }
        )
        var description = SpokenTextSanitizer.stripThinkingBlocks(glance?.text ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // The small vision model occasionally returns empty/garbage; fall back to
        // a generic-but-still-screen-aware description so the joke still lands.
        if description.count < 8 { description = "their computer screen with a few things open" }

        // Step 2 — text model turns the description into a witty one-liner.
        let joke = try? await streamInferenceTurn(
            target: chatTarget,
            role: .chat,
            messages: [
                .system(LocalPrompts.screenJokeFromDescription),
                .user("the user is looking at: \(description). make the joke."),
            ],
            temperature: 0.9,
            maxTokens: 50,
            thinkingLevel: .off,
            resetSession: true,
            turnHeader: nil,
            onAccumulated: { _ in }
        )
        guard let rawJoke = joke?.text else { return nil }
        let cleanedJoke = SpokenTextSanitizer.stripThinkingBlocks(rawJoke)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return cleanedJoke.isEmpty ? nil : cleanedJoke
    }

    /// Converts a point in the screenshot's pixel space (top-left origin) to a
    /// global AppKit screen coordinate (bottom-left origin) on the captured
    /// display. This is the same mapping the original used for cloud coords.
    private func globalScreenLocation(forImagePoint point: CGPoint, in capture: CompanionScreenCapture) -> CGPoint {
        let screenshotWidth = CGFloat(capture.screenshotWidthInPixels)
        let screenshotHeight = CGFloat(capture.screenshotHeightInPixels)
        let displayWidth = CGFloat(capture.displayWidthInPoints)
        let displayHeight = CGFloat(capture.displayHeightInPoints)
        let displayFrame = capture.displayFrame

        let clampedX = max(0, min(point.x, screenshotWidth))
        let clampedY = max(0, min(point.y, screenshotHeight))

        let displayLocalX = clampedX * (displayWidth / screenshotWidth)
        let displayLocalY = clampedY * (displayHeight / screenshotHeight)
        let appKitY = displayHeight - displayLocalY

        return CGPoint(
            x: displayLocalX + displayFrame.origin.x,
            y: appKitY + displayFrame.origin.y
        )
    }

    /// Shows each mark when its sentence is being spoken. The scheduler decides
    /// when a mark is due (SpeechMarkScheduler); this task polls it every 25 ms
    /// and hands due marks to the overlay, and ends when nothing is waiting and
    /// the stream is done, or at a barge-in (`cancelPendingMarks`).
    private func startMarkDriver(_ scheduler: SpeechMarkSchedulerBox<ScheduledSketchItem>,
                                 mapping: ScreenMapping,
                                 timer: TurnTimer?,
                                 showsLabels: Bool = false,
                                 toKeptLayer: Bool = false,
                                 showsBackdropPlate: Bool = false) {
        cancelPendingMarks()
        markScheduler = scheduler
        speechSynthesizer.onClipStart = { [weak scheduler] start in
            scheduler?.clipStarted(id: start.id, audibleIn: start.audibleIn)
        }
        markDriverTask = Task { [weak self] in
            // Hold mode (a step sketch): the marks wait for their clips. If every sentence has been handed to
            // the speech client and nothing has played for SketchTiming.flushGraceSeconds (speech failed, or a
            // clip never announced itself), the wait ends and what is left shows.
            var silentSince: Double?
            while !Task.isCancelled {
                if scheduler.isHolding, scheduler.isSpeechQueued, scheduler.hasPending {
                    let now = ProcessInfo.processInfo.systemUptime
                    if self?.speechSynthesizer.isPlaying == true {
                        silentSince = nil
                    } else {
                        silentSince = silentSince ?? now
                        if now - (silentSince ?? now) >= SketchTiming.flushGraceSeconds { scheduler.flush() }
                    }
                }
                let due = scheduler.release()
                if !due.isEmpty {
                    self?.showMarks(
                        due,
                        mapping: mapping,
                        timer: timer,
                        showsLabels: showsLabels,
                        toKeptLayer: toKeptLayer,
                        showsBackdropPlate: showsBackdropPlate
                    )
                }
                if scheduler.isDone { break }
                try? await Task.sleep(nanoseconds: 25_000_000)
            }
        }
    }

    /// Barge-in or a new press: marks still waiting for their sentence are
    /// dropped and never shown.
    private func cancelPendingMarks() {
        overlaySceneCoordinator.marksHoldSeconds = nil
        markDriverTask?.cancel()
        markDriverTask = nil
        markScheduler?.cancel()
        markScheduler = nil
        speechSynthesizer.onClipStart = nil
    }

    private func screenMapping(for capture: CompanionScreenCapture) -> ScreenMapping {
        ScreenMapping(displayFrame: capture.displayFrame,
                      displayWidthInPoints: capture.displayWidthInPoints,
                      displayHeightInPoints: capture.displayHeightInPoints,
                      screenshotWidthInPixels: capture.screenshotWidthInPixels,
                      screenshotHeightInPixels: capture.screenshotHeightInPixels)
    }

    nonisolated private static func fetchInteractiveElements(
        pid: pid_t,
        budget: TimeInterval
    ) async -> [ScreenElement] {
        guard pid != 0 else { return [] }
        return await AXBackend().interactiveElements(pid: pid, budget: budget)
    }

    private func activeDisplayScreenMapping() -> ScreenMapping {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) })
            ?? NSScreen.main
            ?? NSScreen.screens.first
        let frame = screen?.frame ?? CGRect(x: 0, y: 0, width: 1440, height: 900)
        let width = max(1, Int(frame.width.rounded()))
        let height = max(1, Int(frame.height.rounded()))
        return ScreenMapping(
            displayFrame: frame,
            displayWidthInPoints: width,
            displayHeightInPoints: height,
            screenshotWidthInPixels: width,
            screenshotHeightInPixels: height
        )
    }

    /// The Accessibility frame of the control under a point of the screenshot, in
    /// display-local points, or nil when there is none (no permission, no answer
    /// within the harvester's budget, no frame). PointThenDraw sizes the ring from it.
    private func controlFrameInDisplayPoints(atImagePoint point: CGPoint, in capture: CompanionScreenCapture) async -> CGRect? {
        let mapping = screenMapping(for: capture)
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let cgPoint = mapping.cgGlobalPoint(forDisplayLocalPoint: mapping.displayLocalPoint(forImagePoint: point),
                                            primaryScreenHeight: primaryHeight)
        guard let frame = await AccessibilityHarvester.frameOfElement(atCGPoint: cgPoint) else { return nil }
        return mapping.displayLocalRect(forCGGlobalRect: frame, primaryScreenHeight: primaryHeight)
    }

    /// Hands marks and motions to the overlay of the display the screenshot was taken of, or to the kept layer for a kept
    /// sketch. first_mark is recorded here, at the moment of display.
    private func showMarks(_ items: [ScheduledSketchItem], mapping: ScreenMapping, timer: TurnTimer?,
                           showsLabels: Bool = false, toKeptLayer: Bool = false, showsBackdropPlate: Bool = false) {
        let reduceMotion = InkDisplayOptions.current().reduceMotion
        for item in items {
            switch item {
            case .drawing(let drawing):
                if addMark(
                    drawing,
                    mapping: mapping,
                    showsLabels: showsLabels,
                    toKeptLayer: toKeptLayer,
                    reduceMotion: reduceMotion,
                    showsBackdropPlate: showsBackdropPlate
                ) {
                    timer?.mark(.firstMark)
                }
            case .motion(let motion):
                overlaySceneCoordinator.addMotion(motion, mapping: mapping, toKeptLayer: toKeptLayer)
            }
        }
    }

    /// One mark onto the overlay's model or the kept one. False when it has nothing to stroke.
    @discardableResult
    private func addMark(_ drawing: InkDrawing, mapping: ScreenMapping, showsLabels: Bool, toKeptLayer: Bool,
                         reduceMotion: Bool, showsBackdropPlate: Bool = false) -> Bool {
        overlaySceneCoordinator.addMark(
            drawing,
            mapping: mapping,
            showsLabels: showsLabels,
            toKeptLayer: toKeptLayer,
            reduceMotion: reduceMotion,
            showsBackdropPlate: showsBackdropPlate
        )
    }

    /// Waits for the speech to finish, then starts the marks' hold and fade.
    /// A new key press cancels it and clears the marks at once.
    private func scheduleMarksClearAfterSpeech() {
        overlaySceneCoordinator.scheduleMarksClearAfterSpeech(
            hasPendingMarks: { [weak self] in self?.markScheduler?.hasPending == true },
            isSpeaking: { [weak self] in self?.speechSynthesizer.isPlaying == true },
            onScheduleFade: { [weak self] totalDelay in
                self?.scheduleSketchExpiry(after: totalDelay)
            }
        )
    }

    /// The model's point moved onto the window (a window request) or the control (anything else) it named, in
    /// screenshot pixels; the model's own point when nothing matches (PointSnap, PointSnapper). Waits at most
    /// about PointSnap.budgetSeconds.
    private func snappedImageOutcome(_ point: CGPoint, label: String?, info: PointingTurnInfo,
                                     in capture: CompanionScreenCapture) async -> SnappedPointOutcome {
        // Read here, on the main actor; the snap itself runs off it.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? NSScreen.main?.frame.height ?? 0
        let snapStart = ProcessInfo.processInfo.systemUptime
        let outcome = await PointSnapper.snap(imagePoint: point, label: label, object: info.object, namesWindow: info.namesWindow,
                                              mapping: screenMapping(for: capture), primaryHeight: primaryHeight)
        if !info.namesWindow {
            lastAXWalkMs = (ProcessInfo.processInfo.systemUptime - snapStart) * 1000
        }
        print("📍 Snap: \(outcome.result.kind.rawValue) (\(Int(point.x)), \(Int(point.y))) px → (\(Int(outcome.imagePoint.x)), \(Int(outcome.imagePoint.y))) px")
        return SnappedPointOutcome(
            imagePoint: outcome.imagePoint,
            snapKind: outcome.result.kind.rawValue,
            matchedLabel: outcome.result.matchedLabel
        )
    }

    /// Conditional Pass-2 crop-zoom refinement for `.screenPoint` / `.screenClick` vision turns
    /// when Pass-1 `PointSnap` returned `.none`. Crops around the Pass-1 point with `CropZoomGeometry`,
    /// re-queries the grounding model at `temperature: 0.0`, parses with `PointingTagParser.parse`,
    /// and remaps back to full screenshot pixels. Always fail-safe (returns `nil` on any failure).
    private func refinePointWithCropZoom(
        pass1ImagePoint: CGPoint,
        label: String?,
        userQuestion: String,
        capture: CompanionScreenCapture,
        target: ResolvedRoleTarget,
        role: ModelRole,
        activeModelId: String
    ) async -> CGPoint? {
        let width = CGFloat(capture.screenshotWidthInPixels)
        let height = CGFloat(capture.screenshotHeightInPixels)
        guard width > 0, height > 0 else { return nil }

        let pass1Normalized = CGPoint(
            x: min(max((pass1ImagePoint.x / width) * 1000.0, 0), 1000),
            y: min(max((pass1ImagePoint.y / height) * 1000.0, 0), 1000)
        )
        guard let crop = CompanionScreenCaptureUtility.makeCropZoomJPEG(
            from: capture.imageData,
            aroundNormalizedPoint: pass1Normalized,
            minLongEdge: 640
        ) else {
            return nil
        }

        let usesNorm1000 = LocalModels.usesNormalized1000PointingCoordinates(activeModelId)
        let cropSystem: String
        if usesNorm1000 {
            cropSystem = "you are localclicky. this is a zoomed-in crop (\(crop.cropWidthInPixels)x\(crop.cropHeightInPixels) px) of the user's screen. reply with ONLY one pointing tag: [POINT:x,y:label] where x,y are integer coordinates on a 0 to 1000 grid inside THIS zoomed crop (0,0 top-left, 1000,1000 bottom-right) marking the exact center of the target element. if the target is not visible in this crop, reply [POINT:none]."
        } else {
            cropSystem = "you are localclicky. this is a zoomed-in crop (\(crop.cropWidthInPixels)x\(crop.cropHeightInPixels) px) of the user's screen. reply with ONLY one pointing tag: [POINT:x,y:label] where x,y are integer pixel coordinates inside THIS \(crop.cropWidthInPixels)x\(crop.cropHeightInPixels) crop (0,0 top-left, x right, y down) marking the exact center of the target element. if the target is not visible in this crop, reply [POINT:none]."
        }

        let cleanedLabel = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cropUser: String
        if !cleanedLabel.isEmpty {
            cropUser = "Locate the exact center of \"\(cleanedLabel)\" for the request: \(userQuestion)"
        } else {
            cropUser = "Locate the exact center of the requested element: \(userQuestion)"
        }

        do {
            let cropReply: String
            let cropMetrics: InferenceTurnMetrics
            let cropMessages: [InferenceChatMessage] = [
                .system(cropSystem),
                .user(cropUser, images: [crop.jpegData]),
            ]
            if target.backend == .studioBroker {
                let brokerClient = (provider(for: .studioBroker) as? OpenAICompatClient) ?? studioBrokerClient
                let request = InferenceChatRequest(
                    backend: target.backend,
                    provider: target.providerName,
                    modelId: target.modelId,
                    messages: cropMessages,
                    thinkingLevel: .off,
                    numCtx: contextWindow(for: role),
                    temperature: 0.0,
                    maxTokens: 96,
                    resetSession: true,
                    turn: nil
                )
                let result = try await brokerClient.streamChatEarlyAbort(
                    request,
                    shouldAbort: { GroundingEarlyStopParser.shouldAbortSingleTargetStream($0) }
                )
                cropReply = result.text
                cropMetrics = result.metrics
            } else {
                (cropReply, cropMetrics) = try await streamInferenceTurn(
                    target: target,
                    role: role,
                    messages: cropMessages,
                    temperature: 0.0,
                    maxTokens: 96,
                    thinkingLevel: .off,
                    resetSession: true,
                    turnHeader: nil,
                    allowFailover: false,
                    onAccumulated: { _ in }
                )
            }
            guard !Task.isCancelled else { return nil }
            let parsed = PointingTagParser.parse(from: cropReply)
            guard let rawCenter = parsed.centerInImagePixels else { return nil }

            let remapped: (pixelPoint: CGPoint, normalizedPoint: CGPoint)
            let effectiveModelId = cropMetrics.modelId.isEmpty ? activeModelId : cropMetrics.modelId
            if LocalModels.usesNormalized1000PointingCoordinates(effectiveModelId) {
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

            print("🔍 Crop-zoom Pass-2 refined point: (\(Int(pass1ImagePoint.x)), \(Int(pass1ImagePoint.y))) px → (\(Int(remapped.pixelPoint.x.rounded())), \(Int(remapped.pixelPoint.y.rounded()))) px")
            return remapped.pixelPoint
        } catch {
            print("⚠️ Crop-zoom Pass-2 skipped (\(error.localizedDescription)); keeping Pass-1 point.")
            return nil
        }
    }

    private static func extractPointTagExcerpt(from responseText: String) -> String {
        guard let range = responseText.range(
            of: #"\[POINT\b[^\]]*\]"#,
            options: [.regularExpression, .caseInsensitive, .backwards]
        ) else {
            return "(no tag)"
        }
        let trimmed = String(responseText[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "(no tag)" }
        if trimmed.count <= 64 { return trimmed }
        return String(trimmed.prefix(63)) + "…"
    }

    /// Sends the blue cursor to a point in the screenshot's pixel space and
    /// returns the global AppKit location it maps to. Switches to idle BEFORE
    /// setting the location so the triangle is visible and can fly to the target.
    @discardableResult
    private func dispatchPointerFlight(
        toImagePoint center: CGPoint,
        label: String?,
        in capture: CompanionScreenCapture
    ) -> CGPoint {
        voiceState = .idle
        clickGate.targetChanged()
        let globalLocation = globalScreenLocation(forImagePoint: center, in: capture)
        // Set bubble text and display frame BEFORE screenLocation so SwiftUI's
        // .onChange(of: detectedElementScreenLocation) always reads the matching
        // displayFrame on the first tick.
        detectedElementBubbleText = PointingLabel.bubbleText(from: label)
        detectedElementDisplayFrame = capture.displayFrame
        detectedElementScreenLocation = globalLocation
        print("🎯 Pointing at \"\(label ?? "element")\" → (\(Int(center.x)), \(Int(center.y))) px")
        return globalLocation
    }

    /// A short present-tense line describing the real-world context (current
    /// date, weekday, and local time) appended to conversational system prompts so
    /// the model can answer "what time is it / what's today's date / what day is
    /// it" — it has no clock of its own and otherwise guesses or refuses.
    static func currentEnvironmentContext() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US")
        formatter.dateFormat = "EEEE, MMMM d, yyyy 'at' h:mm a"
        let stamp = formatter.string(from: Date())
        return "for reference, the user's current local date and time is \(stamp). if they ask what time/day/date it is, answer from this naturally and spoken-style; otherwise ignore it."
    }

    /// Performs a real click at the grounded element once the blue cursor has
    /// visibly landed there, so the click is clearly telegraphed. Only ever
    /// called on an explicit click turn (route `.screenClick`) and only after
    /// the final parse confirmed the point. A click is the only action it can
    /// take. If the overlay never reports arrival, a fallback fires it after
    /// `ClickGate.fallbackTimeoutSeconds`. Pressing the key again cancels it.
    private func scheduleRealClick(atGlobalAppKitPoint appKitPoint: CGPoint) {
        pendingClickCGPoint = ClickActionExecutor.cgGlobalPoint(fromAppKitGlobalPoint: appKitPoint)
        if clickGate.requestClick() {
            firePendingClick()
            return
        }
        clickFallbackTask?.cancel()
        clickFallbackTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(ClickGate.fallbackTimeoutSeconds * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            if self.clickGate.noteTimeout() { self.firePendingClick() }
        }
    }

    private func firePendingClick() {
        clickFallbackTask?.cancel()
        clickFallbackTask = nil
        guard let cgPoint = pendingClickCGPoint else { return }
        pendingClickCGPoint = nil
        print("🖱️ Click: at CG (\(Int(cgPoint.x)), \(Int(cgPoint.y)))")
        ClickActionExecutor.click(atCGGlobalPoint: cgPoint)
    }

    /// Drops a click that has not fired yet and starts a fresh gate for the
    /// next turn (a new key press interrupts the old turn).
    private func cancelPendingClick() {
        clickFallbackTask?.cancel()
        clickFallbackTask = nil
        pendingClickCGPoint = nil
        clickGate.reset()
    }

    private func formatLatencyBadge(metrics: InferenceTurnMetrics) -> String? {
        let label = metrics.backend.shortName.lowercased()
        let seconds: Double
        if let ttftMs = metrics.ttftMs {
            seconds = ttftMs / 1000.0
        } else if metrics.totalMs > 0 {
            seconds = metrics.totalMs / 1000.0
        } else {
            return nil
        }
        var description = String(format: "%@ · %.1fs", label, seconds)
        if let tokensPerSecond = metrics.tokensPerSecond {
            description += String(format: " · %.0f tok/s", tokensPerSecond)
        }
        return description
    }

    /// If the cursor is in transient mode, waits for TTS + any pointing
    /// animation to finish, then fades the overlay out after a 1s pause.
    private func scheduleTransientHideIfNeeded() {
        overlaySceneCoordinator.scheduleTransientHideIfNeeded(
            isClickyCursorEnabled: isClickyCursorEnabled,
            isOverlayVisible: isOverlayVisible,
            shouldKeepVisible: { [weak self] in
                guard let self else { return false }
                return self.speechSynthesizer.isPlaying
                    || self.detectedElementScreenLocation != nil
                    || self.assistantMarks.isShowing
                    || self.markScheduler?.hasPending == true
            },
            onHidden: { [weak self] in
                self?.isOverlayVisible = false
            }
        )
    }

    /// Speaks a short on-device error line when an engine can't answer (when `speakAloud` is true).
    /// `reason` is the real cause when the backend reported one.
    private func speakErrorFallback(
        reason: String? = nil,
        backend: InferenceBackend? = nil,
        speakAloud: Bool = true
    ) {
        guard speakAloud else { return }
        let targetBackend = backend ?? activeBackend
        let utterance: String
        if let reason {
            utterance = reason
        } else if let status = providerCatalog.status(for: targetBackend), !status.ready {
            let detail = status.reason?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let detail, !detail.isEmpty {
                utterance = "\(targetBackend.displayName) isn't ready: \(detail)"
            } else {
                utterance = "\(targetBackend.displayName) isn't ready right now."
            }
        } else {
            utterance = "\(targetBackend.displayName) hiccuped. give it another try."
        }
        voiceState = .responding
        Task { try? await speechSynthesizer.speakText(utterance) }
    }

    // MARK: - Multi-backend resolution & streaming dispatch

    private typealias ResolvedRoleTarget = PlannedRoleTarget

    private func resolvedProfile(for role: ModelRole, backend: InferenceBackend) -> ModelProfile? {
        guard let profileID = ModelPreferences.selectedProfileID(for: role, backend: backend) else { return nil }
        return customProfiles.first { $0.id == profileID && $0.backend == backend }
    }

    private func ensureProviderStatus(for backend: InferenceBackend) async -> ProviderStatus {
        if let existing = providerCatalog.status(for: backend), existing.ready {
            return existing
        }
        let probed = await provider(for: backend).probe()
        providerCatalog.statuses[backend] = probed
        if backend == .piT3 || backend == .piMaple {
            refreshWorkerStates()
        }
        return probed
    }

    private func resolvedStaticTarget(for role: ModelRole, backend: InferenceBackend) throws -> ResolvedRoleTarget {
        guard let status = providerCatalog.status(for: backend) else {
            throw InferenceError.providerNotReady(backend, "Provider has not been probed yet")
        }
        return try TurnTargetPlanner.resolveStaticTarget(
            role: role,
            backend: backend,
            status: status,
            catalog: providerCatalog,
            selectedModelId: ModelPreferences.selectedModel(for: backend, role: role),
            selectedProfile: resolvedProfile(for: role, backend: backend)
        )
    }

    private func resolveTargetForTurn(role: ModelRole, requiresVision: Bool) async throws -> ResolvedRoleTarget {
        let primaryBackend = roleBackend(for: role)
        do {
            return try await resolveTarget(role: role, backend: primaryBackend, requiresVision: requiresVision)
        } catch let error as InferenceError where error.isVisionUnsupported {
            // Strict Maple isolation: when Maple is selected, NEVER silently route to
            // Studio Broker or T3 Pi. Only allow vision fallback when a non-Maple engine
            // has no vision-capable model.
            guard requiresVision,
                  StudioFailoverPolicy.allowsCrossBackendVisionFallback(from: primaryBackend) else {
                throw error
            }
            for fallback in [InferenceBackend.studioBroker, .piT3] where fallback != primaryBackend {
                if let resolved = try? await resolveTarget(role: role, backend: fallback, requiresVision: true) {
                    print("👁️ \(primaryBackend.displayName) has no vision model; using \(fallback.displayName) (\(resolved.modelId)) for \(role.displayName).")
                    return resolved
                }
            }
            throw error
        } catch let error as InferenceError {
            if StudioFailoverPolicy.shouldFailoverToMaple(
                error: error,
                backend: primaryBackend,
                enabled: ModelPreferences.autoFailoverToMaple,
                receivedAnyToken: false
            ), let mapleTarget = try? await resolveTarget(role: role, backend: .piMaple, requiresVision: requiresVision) {
                print("⚡ \(primaryBackend.displayName) unavailable (\(error.localizedDescription)); failing over \(role.displayName) to T3 Maple (\(mapleTarget.modelId)).")
                if companionSideText == nil {
                    streamSideText("\(primaryBackend.shortName.lowercased()) busy — using maple", holdSeconds: 2.5, autoDismiss: true)
                }
                return mapleTarget
            }
            throw error
        }
    }

    private func resolveTarget(role: ModelRole, backend: InferenceBackend, requiresVision: Bool) async throws -> ResolvedRoleTarget {
        let status = await ensureProviderStatus(for: backend)
        return try TurnTargetPlanner.resolveVisionAwareTarget(
            role: role,
            backend: backend,
            requiresVision: requiresVision,
            status: status,
            catalog: providerCatalog,
            selectedModelId: ModelPreferences.selectedModel(for: backend, role: role),
            selectedProfile: resolvedProfile(for: role, backend: backend)
        )
    }

    func resolvedDriveModelId(backend: InferenceBackend, profile: ModelProfile?) -> String {
        if let profile { return profile.baseModelId }
        if let stored = ModelPreferences.selectedDriveModel(for: backend), !stored.isEmpty {
            return stored
        }
        let visionModels = providerCatalog.models(for: backend, role: .vision)
        if let preferredVision = SelectionContext.preferredModel(for: .grounding, in: visionModels, backend: backend)?.id
            ?? visionModels.first?.id {
            return preferredVision
        }
        let chatModels = providerCatalog.models(for: backend, role: .chat)
        if let preferredChat = SelectionContext.preferredModel(for: .chat, in: chatModels, backend: backend)?.id
            ?? chatModels.first?.id {
            return preferredChat
        }
        let status = providerCatalog.status(for: backend)
        return status?.defaultModel
            ?? status?.models.first?.id
            ?? ""
    }

    private func isDriveModelVisionCapable(
        modelId: String,
        backend: InferenceBackend,
        profile: ModelProfile?
    ) -> Bool {
        if let profile { return profile.backend == backend && profile.supportsVision }
        return providerCatalog.status(for: backend)?
            .models
            .first(where: { $0.id == modelId || $0.name == modelId })?
            .supportsVision ?? false
    }

    private func streamInferenceTurn(
        target: ResolvedRoleTarget,
        role: ModelRole,
        messages: [InferenceChatMessage],
        temperature: Double,
        maxTokens: Int,
        thinkingLevel: ThinkingLevel,
        resetSession: Bool,
        turnHeader: String?,
        allowFailover: Bool = true,
        onFailoverNotice: (@MainActor (String) -> Void)? = nil,
        onAccumulated: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, metrics: InferenceTurnMetrics) {
        let failoverEnabled = allowFailover
            && (target.backend == .studioBroker || target.backend == .piT3)
            && ModelPreferences.autoFailoverToMaple

        let accumulator = AccumulatedTextBox()
        let watchdogTriggered = OneShotFlag()
        let activeProvider = provider(for: target.backend)

        let watchdogTask: Task<Void, Never>? = failoverEnabled ? Task {
            let timeout = StudioFailoverPolicy.busyTimeoutSeconds(for: role)
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            guard !Task.isCancelled, !accumulator.hasTokens else { return }
            if watchdogTriggered.trip() {
                await activeProvider.abortActiveRequest()
            }
        } : nil

        do {
            let result = try await streamOnce(
                target: target,
                role: role,
                messages: messages,
                temperature: temperature,
                maxTokens: maxTokens,
                thinkingLevel: thinkingLevel,
                resetSession: resetSession,
                turnHeader: turnHeader,
                accumulator: accumulator,
                onAccumulated: { accumulated in
                    watchdogTask?.cancel()
                    onAccumulated(accumulated)
                }
            )
            watchdogTask?.cancel()
            return result
        } catch let error as InferenceError {
            watchdogTask?.cancel()
            guard !Task.isCancelled else { throw InferenceError.cancelled }

            let effectiveError: InferenceError = watchdogTriggered.isTripped
                ? .transportFailure("\(target.backend.displayName) timed out before first token (busy)")
                : error

            guard StudioFailoverPolicy.shouldFailoverToMaple(
                error: effectiveError,
                backend: target.backend,
                enabled: failoverEnabled,
                receivedAnyToken: accumulator.hasTokens
            ) else {
                throw effectiveError
            }

            let needsVision = messages.contains { !$0.images.isEmpty }
            let mapleTarget: ResolvedRoleTarget
            let retryMessages: [InferenceChatMessage]
            let notice: String

            if let directMaple = try? await resolveTarget(role: role, backend: .piMaple, requiresVision: needsVision) {
                mapleTarget = directMaple
                retryMessages = messages
                notice = "\(target.backend.shortName.lowercased()) busy — using maple"
            } else if needsVision,
                      role != .grounding || turnHeader == InferenceTurnHeader.inkExplain,
                      TurnPromptPlanner.supportsTextOnlyBusyFailover(messages: messages),
                      let textMaple = try? await resolveTarget(role: .chat, backend: .piMaple, requiresVision: false) {
                // Local vision engine is saturated and Maple is text-only, but we
                // already have local AX/OCR/webpage/highlighted text — answer from that via Maple.
                mapleTarget = textMaple
                retryMessages = TurnPromptPlanner.retargetingForTextOnlyFailover(messages)
                notice = "\(target.backend.shortName.lowercased()) busy — answering from text via maple"
            } else {
                throw effectiveError
            }

            print("⚡ \(target.backend.displayName) busy/unavailable (\(effectiveError.localizedDescription)); failing over \(role.displayName) to T3 Maple (\(mapleTarget.modelId)).")
            if let onFailoverNotice {
                onFailoverNotice(notice)
            } else if companionSideText == nil {
                streamSideText(notice, holdSeconds: 2.5, autoDismiss: true)
            }
            let retryAccumulator = AccumulatedTextBox()
            return try await streamOnce(
                target: mapleTarget,
                role: mapleTarget.supportsVision ? role : .chat,
                messages: retryMessages,
                temperature: temperature,
                maxTokens: maxTokens,
                thinkingLevel: .off,
                resetSession: resetSession,
                turnHeader: turnHeader,
                accumulator: retryAccumulator,
                onAccumulated: onAccumulated
            )
        } catch {
            watchdogTask?.cancel()
            throw error
        }
    }

    private func streamOnce(
        target: ResolvedRoleTarget,
        role: ModelRole,
        messages: [InferenceChatMessage],
        temperature: Double,
        maxTokens: Int,
        thinkingLevel: ThinkingLevel,
        resetSession: Bool,
        turnHeader: String?,
        accumulator: AccumulatedTextBox,
        onAccumulated: @escaping @Sendable (String) -> Void
    ) async throws -> (text: String, metrics: InferenceTurnMetrics) {
        let activeProvider = provider(for: target.backend)
        let request = InferenceChatRequest(
            backend: target.backend,
            provider: target.providerName,
            modelId: target.modelId,
            messages: messages,
            thinkingLevel: thinkingLevel,
            numCtx: contextWindow(for: role),
            temperature: temperature,
            maxTokens: maxTokens,
            resetSession: resetSession,
            turn: turnHeader
        )
        defer {
            if target.backend == .piT3 || target.backend == .piMaple {
                refreshWorkerStates()
            }
        }
        return try await activeProvider.streamChat(request) { delta in
            let accumulated = accumulator.append(delta)
            onAccumulated(accumulated)
        }
    }

    private func recordRecentTurn(
        label: String,
        metrics: InferenceTurnMetrics,
        succeeded: Bool = true
    ) {
        lastTurnMetrics = metrics
        appendRecentTurn(
            RecentTurnSummary(
                label: label,
                backend: metrics.backend,
                modelId: metrics.modelId,
                ttftMs: metrics.ttftMs,
                totalMs: metrics.totalMs,
                tokensPerSecond: metrics.tokensPerSecond,
                succeeded: succeeded
            )
        )
    }

    private func recordFailedTurn(
        label: String,
        backend: InferenceBackend,
        modelId: String,
        startedAt: Date
    ) {
        appendRecentTurn(
            RecentTurnSummary(
                label: label,
                backend: backend,
                modelId: modelId,
                ttftMs: nil,
                totalMs: max(0, Date().timeIntervalSince(startedAt) * 1000),
                tokensPerSecond: nil,
                succeeded: false
            )
        )
    }

    private func appendRecentTurn(_ summary: RecentTurnSummary) {
        recentTurns.insert(summary, at: 0)
        if recentTurns.count > 6 {
            recentTurns.removeLast(recentTurns.count - 6)
        }
    }

    private static func recentTurnLabel(
        wantsPointing: Bool,
        performClick: Bool,
        wantsDrawing: Bool,
        wantsSketch: Bool,
        useScreen: Bool
    ) -> String {
        TurnPromptPlanner.baseTurnLabel(
            wantsPointing: wantsPointing,
            performClick: performClick,
            wantsDrawing: wantsDrawing,
            wantsSketch: wantsSketch,
            useScreen: useScreen
        )
    }

    private func speakableGatewayDetail(_ detail: String) -> String? {
        if let direct = GatewayErrorSpeech.speakable(fromBody: detail) {
            return direct
        }
        if let braceIndex = detail.firstIndex(of: "{") {
            return GatewayErrorSpeech.speakable(fromBody: String(detail[braceIndex...]))
        }
        return nil
    }

    private func speakableInferenceError(_ error: InferenceError, backend: InferenceBackend) -> String {
        switch error {
        case .providerNotReady(let providerBackend, let reason):
            return speakableGatewayDetail(reason) ?? "\(providerBackend.displayName) isn't ready: \(reason)"
        case .modelNotFound(let providerBackend, let modelId):
            return "model \(modelId) wasn't found on \(providerBackend.displayName)."
        case .visionUnsupported(let detail):
            return "vision isn't supported: \(detail)"
        case .transportFailure(let detail):
            return speakableGatewayDetail(detail) ?? "\(backend.displayName) failed: \(detail)"
        case .securityViolation(let detail):
            return "blocked by security policy: \(detail)"
        case .cancelled:
            return ""
        }
    }

}

private final class AccumulatedTextBox: @unchecked Sendable {
    private let lock = NSLock()
    private var text = ""

    var hasTokens: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !text.isEmpty
    }

    func append(_ delta: String) -> String {
        lock.lock()
        defer { lock.unlock() }
        text += delta
        return text
    }
}

private extension InferenceError {
    var isVisionUnsupported: Bool {
        if case .visionUnsupported = self { return true }
        return false
    }

    var isProviderOrModelIssue: Bool {
        switch self {
        case .providerNotReady, .modelNotFound, .transportFailure:
            return true
        case .visionUnsupported, .cancelled, .securityViolation:
            return false
        }
    }
}

/// True once, for the first caller: "is this the first step of the stream".
private final class OneShotFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var tripped = false

    var isTripped: Bool {
        lock.lock(); defer { lock.unlock() }
        return tripped
    }

    func trip() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if tripped { return false }
        tripped = true
        return true
    }
}

/// Thread-safe throttle and monotonic cursor for incremental 3D primitive
/// extraction during a streaming `[STAGE]` response.
private final class Live3DStreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var dispatched = 0
    private var lastScanUptime: TimeInterval = 0
    private let minScanInterval: TimeInterval

    init(minScanInterval: TimeInterval = 0.12) {
        self.minScanInterval = minScanInterval
    }

    var dispatchedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return dispatched
    }

    func extractNewPrimitivesIfDue(from accumulated: String) -> [Streamed3DPrimitive] {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if lastScanUptime > 0, (now - lastScanUptime) < minScanInterval {
            lock.unlock()
            return []
        }
        lastScanUptime = now
        lock.unlock()

        let extracted = VisualStage3DStreamExtractor.extractPrimitives(from: accumulated)
        lock.lock()
        defer { lock.unlock() }
        guard extracted.count > dispatched else { return [] }
        let newSlice = Array(extracted[dispatched...])
        dispatched = extracted.count
        return newSlice
    }
}

/// Thread-safe interval throttle for live token-to-HUD updates in the Chat History notch.
private final class NotchStreamThrottle: @unchecked Sendable {
    private let lock = NSLock()
    private var lastEmitUptime: TimeInterval = 0
    private let minInterval: TimeInterval

    init(minInterval: TimeInterval = 0.08) {
        self.minInterval = minInterval
    }

    func shouldEmit() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        defer { lock.unlock() }
        if lastEmitUptime > 0, (now - lastEmitUptime) < minInterval {
            return false
        }
        lastEmitUptime = now
        return true
    }
}
