//
//  ModelPreferences.swift
//  LocalClicky
//
//  Persists which local engines (Studio Broker default, T3 Pi, T3 Maple),
//  per-role engine overrides, models, and custom role profiles power
//  LocalClicky's roles (chat, vision, grounding, and drive).
//

import Foundation
import LocalBrainKit
import LocalVoiceKit

enum ModelPreferences {
    private static let drawingKey = "drawingEnabled"
    private static let draftModelKey = "localClicky.draftModelName"
    private static let gmailAccountKey = "localClicky.gmailAccountIndex"
    private static let userNameKey = "localClicky.userDisplayName"
    private static let customSitesKey = "localClicky.customSites"
    // Drive mode. The panel's pickers use the same keys through @AppStorage.
    static let driveBackendKey = "localClicky.driveBackend"
    static let driveCardTimeoutKey = "localClicky.driveCardTimeoutSeconds"
    static let driveSpeakEachStepKey = "localClicky.driveSpeakEachStep"
    static let driveDryRunKey = "localClicky.driveDryRun"
    static let driveTrustPolicyKey = "localClicky.driveTrustPolicy"
    static let interlockSensitivityKey = "localClicky.interlockSensitivity"
    // Multi-backend & capture settings. The panel's pickers use the same keys through @AppStorage.
    static let activeBackendKey = "localClicky.activeBackend"
    static let studioBrokerURLKey = "localClicky.studioBrokerURL"
    static let mapleWorkingDirectoryKey = "localClicky.mapleWorkingDirectory"
    static let maxScreenshotEdgeKey = "localClicky.maxScreenshotEdge"
    static let autoFailoverToMapleKey = "localClicky.autoFailoverToMaple"
    static let autoWebSearchOnPageGapKey = "localClicky.autoWebSearchOnPageGap"
    static let spokenLanguageModeKey = "localClicky.spokenLanguageMode"
    static let voiceSTTPreferenceKey = "localClicky.voiceSTTPreference"
    static let voiceTTSPreferenceKey = "localClicky.voiceTTSPreference"
    static let speechServerURLKey = "localClicky.speechServerURL"
    static let systemOneBackendModeKey = "localClicky.systemOneBackendMode"
    static let systemOneSidecarURLKey = "localClicky.systemOneSidecarURL"
    static let systemOneOMLXModelKey = "localClicky.systemOneOMLXModel"
    static let advocateShortcutKey = "localClicky.advocateShortcut"
    static let advocateBackendKey = "localClicky.advocateBackend"
    static let advocateBriefKey = "localClicky.advocateBrief"
    static let personalQuickFactsKey = "localClicky.personalQuickFacts"
    static let enrolledUserVoiceprintKey = "localClicky.enrolledUserVoiceprint"
    static let enrolledAllyVoiceprintsKey = "localClicky.enrolledAllyVoiceprints"
    static let dictationTriggerModeKey = "localClicky.dictationTriggerMode"
    static let liveCompanionShortcutKey = "localClicky.liveCompanionShortcut"
    static let liveCompanionWatchScreenKey = "localClicky.liveCompanionWatchScreen"
    static let fullDuplexVoiceBargeInKey = "localClicky.fullDuplexVoiceBargeIn"
    static let showChatHistoryNotchKey = "localClicky.showChatHistoryNotch"
    static let speakTextChatRepliesKey = "localClicky.speakTextChatReplies"
    static let defaultMapleWorkingDirectory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("code/LocalClicky", isDirectory: true).path
    static let defaultMaxScreenshotEdge = 1440

    /// Whether Clicky may draw shapes and conceptual sketches on the screen.
    /// Defaults to enabled; an explicit `false` preference stays respected.
    static var drawingEnabled: Bool {
        get {
            UserDefaults.standard.object(forKey: drawingKey) == nil
                ? true
                : UserDefaults.standard.bool(forKey: drawingKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: drawingKey) }
    }

    /// The model that writes email draft bodies, through the chat engine. A config value.
    static var draftModel: String {
        get { UserDefaults.standard.string(forKey: draftModelKey) ?? DraftWriter.defaultModel }
        set { UserDefaults.standard.set(newValue, forKey: draftModelKey) }
    }

    /// Which signed-in Google account a Gmail draft opens in (the /u/N/ of the compose link).
    static var gmailAccountIndex: Int {
        get {
            UserDefaults.standard.object(forKey: gmailAccountKey) == nil
                ? ComposeTarget.defaultGmailAccountIndex : max(0, UserDefaults.standard.integer(forKey: gmailAccountKey))
        }
        set { UserDefaults.standard.set(max(0, newValue), forKey: gmailAccountKey) }
    }

    /// The name the draft writer signs as ("write as <name>"). Empty by default: the email is then written as
    /// "the user", in the first person. Set it with `defaults write <bundle id> localClicky.userDisplayName <name>`.
    static var userDisplayName: String {
        get { UserDefaults.standard.string(forKey: userNameKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: userNameKey) }
    }

    /// Seconds a drive card waits for an answer; 0 is Off (waits until answered).
    static var driveCardTimeout: Int {
        get {
            UserDefaults.standard.object(forKey: driveCardTimeoutKey) == nil
                ? DriveSettings.defaultTimeoutChoice : UserDefaults.standard.integer(forKey: driveCardTimeoutKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: driveCardTimeoutKey) }
    }

    /// Whether each drive step is announced. Off keeps only the questions, refusals and end states.
    static var driveSpeakEachStep: Bool {
        get { UserDefaults.standard.object(forKey: driveSpeakEachStepKey) == nil ? true : UserDefaults.standard.bool(forKey: driveSpeakEachStepKey) }
        set { UserDefaults.standard.set(newValue, forKey: driveSpeakEachStepKey) }
    }

    /// When enabled, Computer Use / Drive plans and previews steps (ghost pointer + narration)
    /// without firing real OS clicks, key presses, scrolls, or Accessibility actions.
    static var driveDryRun: Bool {
        get { UserDefaults.standard.bool(forKey: driveDryRunKey) }
        set { UserDefaults.standard.set(newValue, forKey: driveDryRunKey) }
    }

    /// Persisted per-app and per-host Drive trust policy ("Always in <App>").
    /// JSON-encoded in `UserDefaults`; defaults to an empty `DriveTrustPolicy()`.
    static var driveTrustPolicy: DriveTrustPolicy {
        get {
            guard let data = UserDefaults.standard.data(forKey: driveTrustPolicyKey),
                  let decoded = try? JSONDecoder().decode(DriveTrustPolicy.self, from: data) else {
                return DriveTrustPolicy()
            }
            return decoded
        }
        set {
            if newValue.isEmpty {
                UserDefaults.standard.removeObject(forKey: driveTrustPolicyKey)
            } else if let encoded = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(encoded, forKey: driveTrustPolicyKey)
            }
        }
    }

    /// Mouse takeover sensitivity during foreground Drive / Media agent runs.
    static var interlockSensitivity: InterlockSensitivity {
        get {
            UserDefaults.standard.string(forKey: interlockSensitivityKey)
                .flatMap(InterlockSensitivity.init(rawValue:)) ?? .standard
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: interlockSensitivityKey) }
    }

    static var activeBackend: InferenceBackend {
        get {
            UserDefaults.standard.string(forKey: activeBackendKey)
                .flatMap(InferenceBackend.init(rawValue:)) ?? .studioBroker
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: activeBackendKey) }
    }

    static var studioBrokerURL: String {
        get {
            let stored = UserDefaults.standard.string(forKey: studioBrokerURLKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty { return stored }
            return OpenAICompatClient.defaultBaseURL.absoluteString
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: studioBrokerURLKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: studioBrokerURLKey)
            }
        }
    }

    static var resolvedStudioBrokerURL: URL {
        URL(string: studioBrokerURL) ?? OpenAICompatClient.defaultBaseURL
    }

    static var mapleWorkingDirectory: String {
        get {
            let stored = UserDefaults.standard.string(forKey: mapleWorkingDirectoryKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty { return stored }
            return defaultMapleWorkingDirectory
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: mapleWorkingDirectoryKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: mapleWorkingDirectoryKey)
            }
        }
    }

    /// Maximum long-edge pixels for screenshots (`0` = unscaled). Defaults to `1440`.
    static var maxScreenshotEdge: Int {
        get {
            UserDefaults.standard.object(forKey: maxScreenshotEdgeKey) == nil
                ? defaultMaxScreenshotEdge : max(0, UserDefaults.standard.integer(forKey: maxScreenshotEdgeKey))
        }
        set { UserDefaults.standard.set(max(0, newValue), forKey: maxScreenshotEdgeKey) }
    }

    /// When enabled (default `true`), a Studio Broker or T3 Pi turn that is offline,
    /// returns an overload/transport error, or stalls before its first token
    /// transparently fails over to T3 Maple for that turn without changing saved defaults.
    static var autoFailoverToMaple: Bool {
        get {
            UserDefaults.standard.object(forKey: autoFailoverToMapleKey) == nil
                ? true : UserDefaults.standard.bool(forKey: autoFailoverToMapleKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: autoFailoverToMapleKey) }
    }

    /// When true, page-grounded browser questions that ask for live/external facts
    /// automatically enrich the open webpage with WebReachTool search results.
    /// Defaults to false (100% local unless the user explicitly asks to check the web).
    static var autoWebSearchOnPageGap: Bool {
        get { UserDefaults.standard.bool(forKey: autoWebSearchOnPageGapKey) }
        set { UserDefaults.standard.set(newValue, forKey: autoWebSearchOnPageGapKey) }
    }

    /// Preferred spoken & response language mode (`english`, `auto`, or `bengali`).
    /// Defaults to `.english` for streaming Apple Neural Engine STT latency;
    /// Bengali remains available on demand via UI config or voice switching
    /// ("speak in Bengali" / "বাংলায় কথা বলো").
    static var spokenLanguageMode: SpokenLanguageMode {
        get {
            UserDefaults.standard.string(forKey: spokenLanguageModeKey)
                .flatMap(SpokenLanguageMode.init(rawValue:)) ?? .english
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: spokenLanguageModeKey) }
    }

    /// Preferred speech-to-text engine (`auto`, `speechServer`, `onDeviceCPU`, `appleBuiltIn`).
    static var voiceSTTPreference: VoiceSTTPreference {
        get {
            UserDefaults.standard.string(forKey: voiceSTTPreferenceKey)
                .flatMap(VoiceSTTPreference.init(rawValue:)) ?? .auto
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: voiceSTTPreferenceKey) }
    }

    /// Preferred text-to-speech engine (`auto`, `speechServer`, `onDeviceCPU`, `appleBuiltIn`).
    static var voiceTTSPreference: VoiceTTSPreference {
        get {
            UserDefaults.standard.string(forKey: voiceTTSPreferenceKey)
                .flatMap(VoiceTTSPreference.init(rawValue:)) ?? .auto
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: voiceTTSPreferenceKey) }
    }

    /// Loopback URL for the optional local Mac Studio speech sidecar (default `http://127.0.0.1:8301`).
    static var speechServerURL: String {
        get {
            let stored = UserDefaults.standard.string(forKey: speechServerURLKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty { return stored }
            return LocalSpeechServerClient.defaultBaseURL.absoluteString
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: speechServerURLKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: speechServerURLKey)
            }
        }
    }

    /// Validated loopback-only URL for the speech sidecar. Falls back to `defaultBaseURL`
    /// if the stored URL is invalid or targets a non-loopback host.
    static var resolvedSpeechServerURL: URL {
        guard let url = URL(string: speechServerURL),
              LocalSpeechServerClient.isLoopbackURL(url) else {
            return LocalSpeechServerClient.defaultBaseURL
        }
        return url
    }

    /// Execution backend mode for System-1 fast UI choice selection (`auto`, `sidecarOnly`, `omlxLogprobs`, `off`).
    static var systemOneBackendMode: SystemOneBackendMode {
        get {
            UserDefaults.standard.string(forKey: systemOneBackendModeKey)
                .flatMap(SystemOneBackendMode.init(rawValue:)) ?? .auto
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: systemOneBackendModeKey) }
    }

    /// Loopback URL for the optional local VLX-Decide / System-1 sidecar (default `http://127.0.0.1:8311`).
    static var systemOneSidecarURL: String {
        get {
            let stored = UserDefaults.standard.string(forKey: systemOneSidecarURLKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty { return stored }
            return SystemOneDecisionClient.defaultSidecarURL.absoluteString
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: systemOneSidecarURLKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: systemOneSidecarURLKey)
            }
        }
    }

    /// Validated loopback-only URL for the System-1 sidecar. Falls back to `defaultSidecarURL`
    /// if the stored URL is invalid or targets a non-loopback host.
    static var resolvedSystemOneSidecarURL: URL {
        guard let url = URL(string: systemOneSidecarURL),
              SystemOneDecisionClient.isValidLoopbackURL(url) else {
            return SystemOneDecisionClient.defaultSidecarURL
        }
        return url
    }

    /// Pinned Studio Broker model ID used for 1-token oMLX logprobs System-1 fast choice selection.
    static var systemOneOMLXModel: String {
        get {
            let stored = UserDefaults.standard.string(forKey: systemOneOMLXModelKey)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let stored, !stored.isEmpty { return stored }
            return SystemOneDecisionClient.defaultPinnedOMLXModel
        }
        set {
            let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: systemOneOMLXModelKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: systemOneOMLXModelKey)
            }
        }
    }

    /// Universal toggle hotkey for Silent Conversational Advocate. Defaults to `option + shift + space`.
    static var advocateShortcut: BuddyPushToTalkShortcut.ShortcutOption {
        get {
            UserDefaults.standard.string(forKey: advocateShortcutKey)
                .flatMap(BuddyPushToTalkShortcut.ShortcutOption.init(rawValue:))
                ?? .optionShiftSpace
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: advocateShortcutKey) }
    }

    /// Optional backend override for Conversational Advocate evaluations (`nil` = Follow Chat).
    static var advocateBackendOverride: InferenceBackend? {
        get {
            UserDefaults.standard.string(forKey: advocateBackendKey)
                .flatMap(InferenceBackend.init(rawValue:))
        }
        set {
            if let newValue {
                UserDefaults.standard.set(newValue.rawValue, forKey: advocateBackendKey)
            } else {
                UserDefaults.standard.removeObject(forKey: advocateBackendKey)
            }
        }
    }

    /// Persisted user context brief for Conversational Advocate mode.
    static var advocateBrief: AdvocateBrief {
        get {
            if let data = UserDefaults.standard.data(forKey: advocateBriefKey),
               let decoded = try? JSONDecoder().decode(AdvocateBrief.self, from: data) {
                return decoded
            }
            return AdvocateBrief(
                goal: AdvocatePreset.medical.exampleGoal,
                preset: .medical
            )
        }
        set {
            if let encoded = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(encoded, forKey: advocateBriefKey)
            }
        }
    }

    /// Optional local personal facts (work history, allergies, medications, etc.)
    /// used silently for personal Q&A in Advocate / Answer Cue mode. Never leaves this Mac.
    static var personalQuickFacts: String {
        get { UserDefaults.standard.string(forKey: personalQuickFactsKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: personalQuickFactsKey) }
    }

    /// Optional persistent on-device voiceprint trained by the user (3 short phrases)
    /// so Silent Advocate & Answer Cue recognize `You` immediately even if the counterparty speaks first.
    static var enrolledUserVoiceprint: EnrolledUserVoiceprint? {
        get {
            guard let data = UserDefaults.standard.data(forKey: enrolledUserVoiceprintKey) else {
                return nil
            }
            return try? JSONDecoder().decode(EnrolledUserVoiceprint.self, from: data)
        }
        set {
            if let newValue, let encoded = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(encoded, forKey: enrolledUserVoiceprintKey)
            } else {
                UserDefaults.standard.removeObject(forKey: enrolledUserVoiceprintKey)
            }
        }
    }

    /// Persistent on-device "Our Side" voiceprints (primary user + wife / allies, up to 6).
    /// Automatically migrates a legacy `enrolledUserVoiceprint` on first read and keeps
    /// the legacy key synced to the primary user for backward compatibility.
    static var enrolledAllyVoiceprints: [EnrolledAllyVoiceprint] {
        get {
            if let data = UserDefaults.standard.data(forKey: enrolledAllyVoiceprintsKey),
               let decoded = try? JSONDecoder().decode([EnrolledAllyVoiceprint].self, from: data) {
                return decoded
            }
            if UserDefaults.standard.object(forKey: enrolledAllyVoiceprintsKey) == nil,
               let legacy = enrolledUserVoiceprint {
                let migrated = [legacy.toAllyVoiceprint(name: "Me", isPrimaryUser: true)]
                if let encoded = try? JSONEncoder().encode(migrated) {
                    UserDefaults.standard.set(encoded, forKey: enrolledAllyVoiceprintsKey)
                }
                return migrated
            }
            return []
        }
        set {
            if let encoded = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(encoded, forKey: enrolledAllyVoiceprintsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: enrolledAllyVoiceprintsKey)
            }
            if let primary = newValue.first(where: \.isPrimaryUser) {
                enrolledUserVoiceprint = EnrolledUserVoiceprint(
                    profile: primary.profile,
                    sampleCount: primary.sampleCount,
                    enrolledAt: primary.enrolledAt,
                    version: primary.version
                )
            } else {
                enrolledUserVoiceprint = nil
            }
        }
    }

    /// How push-to-talk dictation activates: hold-to-talk (default) or tap-to-toggle.
    static var dictationTriggerMode: DictationTriggerMode {
        get {
            UserDefaults.standard.string(forKey: dictationTriggerModeKey)
                .flatMap(DictationTriggerMode.init(rawValue:)) ?? .hold
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: dictationTriggerModeKey) }
    }

    /// Universal toggle hotkey for Continuous Live Companion. Defaults to `shift + control + space`.
    static var liveCompanionShortcut: BuddyPushToTalkShortcut.ShortcutOption {
        get {
            UserDefaults.standard.string(forKey: liveCompanionShortcutKey)
                .flatMap(BuddyPushToTalkShortcut.ShortcutOption.init(rawValue:))
                ?? .shiftControlSpace
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: liveCompanionShortcutKey) }
    }

    /// Whether Continuous Live Companion attaches open browser/screen context on each spoken question.
    /// Defaults to `true` (0 model calls while silent).
    static var liveCompanionWatchScreen: Bool {
        get {
            UserDefaults.standard.object(forKey: liveCompanionWatchScreenKey) == nil
                ? true
                : UserDefaults.standard.bool(forKey: liveCompanionWatchScreenKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: liveCompanionWatchScreenKey) }
    }

    /// Whether Continuous Live Companion enables full-duplex macOS Voice Processing AEC,
    /// instant TTS barge-in on speech onset, and hands-free mid-Drive voice steering.
    /// Defaults to `true`.
    static var fullDuplexVoiceBargeIn: Bool {
        get {
            UserDefaults.standard.object(forKey: fullDuplexVoiceBargeInKey) == nil
                ? true
                : UserDefaults.standard.bool(forKey: fullDuplexVoiceBargeInKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: fullDuplexVoiceBargeInKey) }
    }

    /// Whether the slim top-center Chat History notch HUD is displayed below the menu bar.
    /// Defaults to `true`.
    static var showChatHistoryNotch: Bool {
        get {
            UserDefaults.standard.object(forKey: showChatHistoryNotchKey) == nil
                ? true
                : UserDefaults.standard.bool(forKey: showChatHistoryNotchKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: showChatHistoryNotchKey) }
    }

    /// Whether replies to messages typed in the Chat History notch are spoken aloud via TTS.
    /// Defaults to `false` so typing in a meeting or quiet room never plays audio unexpectedly.
    static var speakTextChatReplies: Bool {
        get {
            UserDefaults.standard.object(forKey: speakTextChatRepliesKey) == nil
                ? false
                : UserDefaults.standard.bool(forKey: speakTextChatRepliesKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: speakTextChatRepliesKey) }
    }

    static var driveBackend: InferenceBackend {
        get {
            UserDefaults.standard.string(forKey: driveBackendKey)
                .flatMap(InferenceBackend.init(rawValue:)) ?? activeBackend
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: driveBackendKey) }
    }

    /// The user's own spoken site names, name -> address (http or https), empty by default. "open <name>" then opens
    /// the address in the browser. Set with `defaults write com.localclicky.LocalClicky localClicky.customSites -dict
    /// "my dashboard" "http://127.0.0.1:9999/"`; a speech-to-text spelling of a name is just another key.
    static var customSites: [String: String] {
        get { UserDefaults.standard.dictionary(forKey: customSitesKey) as? [String: String] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: customSitesKey) }
    }

    // MARK: - Per-role backend overrides

    private static func roleBackendKey(for role: ModelRole) -> String {
        "localClicky.roleBackend.\(role.rawValue)"
    }

    static func roleBackendOverride(for role: ModelRole) -> InferenceBackend? {
        UserDefaults.standard.string(forKey: roleBackendKey(for: role))
            .flatMap(InferenceBackend.init(rawValue:))
    }

    static func backend(for role: ModelRole) -> InferenceBackend {
        roleBackendOverride(for: role) ?? activeBackend
    }

    static func setBackend(_ backend: InferenceBackend?, for role: ModelRole) {
        let key = roleBackendKey(for: role)
        if let backend {
            UserDefaults.standard.set(backend.rawValue, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func clearAllRoleBackendOverrides() {
        for role in ModelRole.allCases {
            UserDefaults.standard.removeObject(forKey: roleBackendKey(for: role))
        }
    }

    // MARK: - Per-backend model & profile selections

    private static func backendModelKey(for backend: InferenceBackend, role: ModelRole) -> String {
        "localClicky.model.\(backend.rawValue).\(role.rawValue)"
    }

    private static func profileIDKey(for backend: InferenceBackend, role: ModelRole) -> String {
        "localClicky.profileID.\(backend.rawValue).\(role.rawValue)"
    }

    private static func driveModelKey(for backend: InferenceBackend) -> String {
        "localClicky.driveModel.\(backend.rawValue)"
    }

    private static func driveProfileIDKey(for backend: InferenceBackend) -> String {
        "localClicky.driveProfileID.\(backend.rawValue)"
    }

    static func isProfileIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix("profile:")
    }

    static func selectedModel(for backend: InferenceBackend, role: ModelRole) -> String? {
        guard let stored = UserDefaults.standard.string(forKey: backendModelKey(for: backend, role: role)),
              !stored.isEmpty else {
            return nil
        }
        return stored
    }

    static func setSelectedModel(_ name: String?, for backend: InferenceBackend, role: ModelRole) {
        let key = backendModelKey(for: backend, role: role)
        if let name, !name.isEmpty {
            if isProfileIdentifier(name) {
                setSelectedProfileID(name, for: role, backend: backend)
                return
            }
            setSelectedProfileID(nil, for: role, backend: backend)
            UserDefaults.standard.set(name, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func selectedProfileID(for role: ModelRole, backend: InferenceBackend = activeBackend) -> String? {
        guard let stored = UserDefaults.standard.string(forKey: profileIDKey(for: backend, role: role)),
              !stored.isEmpty else {
            return nil
        }
        return stored
    }

    static func setSelectedProfileID(_ profileID: String?, for role: ModelRole, backend: InferenceBackend = activeBackend) {
        let key = profileIDKey(for: backend, role: role)
        if let profileID, !profileID.isEmpty {
            UserDefaults.standard.set(profileID, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    static func selectedDriveModel(for backend: InferenceBackend) -> String? {
        let stored = UserDefaults.standard.string(forKey: driveModelKey(for: backend))
        return (stored?.isEmpty == false) ? stored : nil
    }

    static func setSelectedDriveModel(_ model: String?, for backend: InferenceBackend) {
        if let model, !model.isEmpty {
            if isProfileIdentifier(model) {
                setSelectedDriveProfileID(model, backend: backend)
                return
            }
            setSelectedDriveProfileID(nil, backend: backend)
            UserDefaults.standard.set(model, forKey: driveModelKey(for: backend))
        } else {
            UserDefaults.standard.removeObject(forKey: driveModelKey(for: backend))
        }
    }

    static func selectedDriveProfileID(backend: InferenceBackend = driveBackend) -> String? {
        let stored = UserDefaults.standard.string(forKey: driveProfileIDKey(for: backend))
        return (stored?.isEmpty == false) ? stored : nil
    }

    static func setSelectedDriveProfileID(_ profileID: String?, backend: InferenceBackend = driveBackend) {
        let key = driveProfileIDKey(for: backend)
        if let profileID, !profileID.isEmpty {
            UserDefaults.standard.set(profileID, forKey: key)
        } else {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Clear per-role backend overrides and per-backend model/profile selections.
    static func resetToDefaults() {
        clearAllRoleBackendOverrides()
        UserDefaults.standard.removeObject(forKey: advocateBackendKey)
        UserDefaults.standard.removeObject(forKey: driveBackendKey)
        UserDefaults.standard.removeObject(forKey: systemOneBackendModeKey)
        UserDefaults.standard.removeObject(forKey: systemOneOMLXModelKey)
        for backend in InferenceBackend.allCases {
            for role in ModelRole.allCases {
                UserDefaults.standard.removeObject(forKey: backendModelKey(for: backend, role: role))
                UserDefaults.standard.removeObject(forKey: profileIDKey(for: backend, role: role))
            }
            UserDefaults.standard.removeObject(forKey: driveModelKey(for: backend))
            UserDefaults.standard.removeObject(forKey: driveProfileIDKey(for: backend))
        }
    }
}

extension BuddyTranscriptionProviderFactory {
    /// Selects the local speech-to-text backend for `mode` using persisted `ModelPreferences`.
    static func makeProvider(for mode: SpokenLanguageMode) -> any BuddyTranscriptionProvider {
        makeProvider(for: mode, sttPreference: .auto, activeBackend: ModelPreferences.activeBackend)
    }

    static func makeDefaultProvider() -> any BuddyTranscriptionProvider {
        makeProvider(
            for: ModelPreferences.spokenLanguageMode,
            sttPreference: ModelPreferences.voiceSTTPreference,
            activeBackend: ModelPreferences.activeBackend,
            speechServerURL: ModelPreferences.resolvedSpeechServerURL
        )
    }
}
