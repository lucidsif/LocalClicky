//
//  ModelPreferences.swift
//  LocalClicky
//
//  Persists which installed Ollama models power LocalClicky's two roles — the
//  text/reasoning model and the screen-vision model. Out of the box these are
//  the bundled defaults (llama3.2:3b and qwen2.5vl:3b), tuned for a 16 GB
//  Apple-silicon Mac. Users on different hardware can point either role at any
//  model in their own Ollama: someone with more memory might pick qwen3-vl:8b for
//  sharper screen grounding; someone on a smaller machine might choose a 1B text
//  model. The vision role is still validated to actually accept images (see
//  CompanionManager.refreshInstalledModels), so a text-only model can't be
//  chosen for a job it can't do.
//

import Foundation
import LocalBrainKit

enum ModelPreferences {
    private static let chatKey = "localClicky.chatModelName"
    private static let visionKey = "localClicky.visionModelName"
    private static let groundingKey = "localClicky.groundingModelName"
    private static let drawingKey = "drawingEnabled"
    private static let draftModelKey = "localClicky.draftModelName"
    private static let gmailAccountKey = "localClicky.gmailAccountIndex"
    private static let userNameKey = "localClicky.userDisplayName"
    private static let customSitesKey = "localClicky.customSites"
    // Drive mode. The panel's pickers use the same keys through @AppStorage.
    static let driveModelKey = "localClicky.driveModelName"
    static let driveBackendKey = "localClicky.driveBackend"
    static let driveCardTimeoutKey = "localClicky.driveCardTimeoutSeconds"
    static let driveSpeakEachStepKey = "localClicky.driveSpeakEachStep"
    static let driveShortcutKey = "localClicky.driveShortcut"
    // Multi-backend & capture settings. The panel's pickers use the same keys through @AppStorage.
    static let activeBackendKey = "localClicky.activeBackend"
    static let studioBrokerURLKey = "localClicky.studioBrokerURL"
    static let mapleWorkingDirectoryKey = "localClicky.mapleWorkingDirectory"
    static let maxScreenshotEdgeKey = "localClicky.maxScreenshotEdge"
    static let defaultMapleWorkingDirectory = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
        .appendingPathComponent("code/LocalClicky", isDirectory: true).path
    static let defaultMaxScreenshotEdge = 1440

    static var chatModel: String {
        get { UserDefaults.standard.string(forKey: chatKey) ?? LocalModels.defaultChatModel }
        set { UserDefaults.standard.set(newValue, forKey: chatKey) }
    }

    static var visionModel: String {
        get { UserDefaults.standard.string(forKey: visionKey) ?? LocalModels.defaultVisionModel }
        set { UserDefaults.standard.set(newValue, forKey: visionKey) }
    }

    /// The grounding model used for pointing turns (the blue cursor's coordinates).
    /// Defaults to qwen2.5vl; the default vision model (Moondream) can't ground.
    static var groundingModel: String {
        get { UserDefaults.standard.string(forKey: groundingKey) ?? LocalModels.defaultGroundingModel }
        set { UserDefaults.standard.set(newValue, forKey: groundingKey) }
    }

    /// Whether Clicky may draw shapes on the screen (circle, outline, highlight).
    /// A beta: off until the shape evaluation passes, so a fresh install never
    /// changes how a turn routes.
    static var drawingEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: drawingKey) }
        set { UserDefaults.standard.set(newValue, forKey: drawingKey) }
    }

    /// The model that writes email draft bodies, through the same gateway as chat. A config value.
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

    /// The model a drive turn uses. Anything not starting with `drive:` is refused by the app and the gateway.
    static var driveModel: String {
        get { UserDefaults.standard.string(forKey: driveModelKey) ?? DriveModelGuard.defaultModel }
        set { UserDefaults.standard.set(newValue, forKey: driveModelKey) }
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

    /// The talk key that starts a drive turn. Default shift + control + space: it needs the space bar, and
    /// the normal ctrl + option key does not contain it, so neither starts the other.
    static var driveShortcut: BuddyPushToTalkShortcut.ShortcutOption {
        get {
            UserDefaults.standard.string(forKey: driveShortcutKey).flatMap(BuddyPushToTalkShortcut.ShortcutOption.init(rawValue:))
                ?? .shiftControlSpace
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: driveShortcutKey) }
    }

    static var activeBackend: InferenceBackend {
        get {
            UserDefaults.standard.string(forKey: activeBackendKey)
                .flatMap(InferenceBackend.init(rawValue:)) ?? .ollama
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

    static var driveBackend: InferenceBackend {
        get {
            UserDefaults.standard.string(forKey: driveBackendKey)
                .flatMap(InferenceBackend.init(rawValue:)) ?? .ollama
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

    static func model(for role: ModelRole) -> String {
        switch role {
        case .chat: return chatModel
        case .vision: return visionModel
        case .grounding: return groundingModel
        }
    }

    static func setModel(_ name: String, for role: ModelRole) {
        switch role {
        case .chat: chatModel = name
        case .vision: visionModel = name
        case .grounding: groundingModel = name
        }
    }

    private static func backendModelKey(for backend: InferenceBackend, role: ModelRole) -> String {
        "localClicky.model.\(backend.rawValue).\(role.rawValue)"
    }

    private static func profileIDKey(for backend: InferenceBackend, role: ModelRole) -> String {
        "localClicky.profileID.\(backend.rawValue).\(role.rawValue)"
    }

    private static func driveModelKey(for backend: InferenceBackend) -> String {
        backend == .ollama ? driveModelKey : "localClicky.driveModel.\(backend.rawValue)"
    }

    private static func driveProfileIDKey(for backend: InferenceBackend) -> String {
        "localClicky.driveProfileID.\(backend.rawValue)"
    }

    static func isProfileIdentifier(_ identifier: String) -> Bool {
        identifier.hasPrefix("profile:")
    }

    static func selectedModel(for backend: InferenceBackend, role: ModelRole) -> String? {
        if let stored = UserDefaults.standard.string(forKey: backendModelKey(for: backend, role: role)),
           !stored.isEmpty {
            return stored
        }
        if backend == .ollama {
            return model(for: role)
        }
        return nil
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
            if backend == .ollama {
                setModel(name, for: role)
            }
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
        if backend == .ollama {
            return driveModel
        }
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

    /// Restore all roles to LocalClicky's defaults.
    static func resetToDefaults() {
        UserDefaults.standard.removeObject(forKey: chatKey)
        UserDefaults.standard.removeObject(forKey: visionKey)
        UserDefaults.standard.removeObject(forKey: groundingKey)
        for role in ModelRole.allCases {
            UserDefaults.standard.removeObject(forKey: backendModelKey(for: .ollama, role: role))
            UserDefaults.standard.removeObject(forKey: profileIDKey(for: .ollama, role: role))
        }
    }
}
