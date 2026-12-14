//
//  LocalClickySelfGuide.swift
//  LocalBrainKit
//
//  On-demand self-introspection intent detector and live runtime self-knowledge
//  prompt block across Studio Broker, T3 Pi, and T3 Maple (zero token overhead
//  on normal turns). Pure Swift, no AppKit, no network calls.
//

import Foundation

/// Live runtime snapshot of LocalClicky's active engines, shortcuts, modes,
/// voice configuration, and feature toggles for grounded self-introspection.
public struct LocalClickyRuntimeCapabilities: Equatable, Sendable {
    public let activeBackend: InferenceBackend
    public let chatBackend: InferenceBackend
    public let visionBackend: InferenceBackend
    public let groundingBackend: InferenceBackend
    public let driveBackend: InferenceBackend
    public let advocateBackend: InferenceBackend
    public let hasVisionModel: Bool
    public let hasGroundingModel: Bool
    public let talkShortcut: String
    public let dictationTriggerModeName: String
    public let driveShortcut: String?
    public let advocateShortcut: String
    public let liveCompanionShortcut: String
    public let isAdvocateActive: Bool
    public let isLiveCompanionActive: Bool
    public let liveCompanionWatchScreen: Bool
    public let spokenLanguageMode: SpokenLanguageMode
    public let sttPreference: VoiceSTTPreference
    public let ttsPreference: VoiceTTSPreference
    public let isBengaliSTTInstalled: Bool
    public let isBengaliTTSAvailable: Bool
    public let drawingEnabled: Bool
    public let autoWebSearchOnPageGap: Bool

    public init(
        activeBackend: InferenceBackend = .studioBroker,
        chatBackend: InferenceBackend = .studioBroker,
        visionBackend: InferenceBackend = .studioBroker,
        groundingBackend: InferenceBackend = .studioBroker,
        driveBackend: InferenceBackend = .studioBroker,
        advocateBackend: InferenceBackend = .studioBroker,
        hasVisionModel: Bool = true,
        hasGroundingModel: Bool = true,
        talkShortcut: String = "ctrl + option",
        dictationTriggerModeName: String = "Hold to talk",
        driveShortcut: String? = nil,
        advocateShortcut: String = "option + shift + space",
        liveCompanionShortcut: String = "shift + control + space",
        isAdvocateActive: Bool = false,
        isLiveCompanionActive: Bool = false,
        liveCompanionWatchScreen: Bool = false,
        spokenLanguageMode: SpokenLanguageMode = .auto,
        sttPreference: VoiceSTTPreference = .auto,
        ttsPreference: VoiceTTSPreference = .auto,
        isBengaliSTTInstalled: Bool = false,
        isBengaliTTSAvailable: Bool = false,
        drawingEnabled: Bool = true,
        autoWebSearchOnPageGap: Bool = false
    ) {
        self.activeBackend = activeBackend
        self.chatBackend = chatBackend
        self.visionBackend = visionBackend
        self.groundingBackend = groundingBackend
        self.driveBackend = driveBackend
        self.advocateBackend = advocateBackend
        self.hasVisionModel = hasVisionModel
        self.hasGroundingModel = hasGroundingModel
        self.talkShortcut = talkShortcut
        self.dictationTriggerModeName = dictationTriggerModeName
        self.driveShortcut = driveShortcut
        self.advocateShortcut = advocateShortcut
        self.liveCompanionShortcut = liveCompanionShortcut
        self.isAdvocateActive = isAdvocateActive
        self.isLiveCompanionActive = isLiveCompanionActive
        self.liveCompanionWatchScreen = liveCompanionWatchScreen
        self.spokenLanguageMode = spokenLanguageMode
        self.sttPreference = sttPreference
        self.ttsPreference = ttsPreference
        self.isBengaliSTTInstalled = isBengaliSTTInstalled
        self.isBengaliTTSAvailable = isBengaliTTSAvailable
        self.drawingEnabled = drawingEnabled
        self.autoWebSearchOnPageGap = autoWebSearchOnPageGap
    }
}

/// Detects when the user is asking LocalClicky about its own shortcuts, modes,
/// capabilities, limitations, active engine, or voice setup — while returning
/// `false` on normal world, code, screen, 3D, or third-party app questions.
public enum SelfIntrospectionIntent {
    private static let localClickyNames: [String] = [
        "localclicky", "local clicky"
    ]

    private static let localClickyMetaCues: [String] = [
        "about", "help", "use", "work", "works", "shortcut", "shortcuts",
        "hotkey", "hotkeys", "keybind", "keybinds", "key binding", "key bindings",
        "capability", "capabilities", "limitation", "limitations", "feature", "features",
        "mode", "modes", "guide", "what is", "what can", "what cant", "what can't",
        "what does", "how do", "how does", "how to"
    ]

    private static let directSelfCapabilityPhrases: [String] = [
        "what can you do",
        "what else can you do",
        "what all can you do",
        "what things can you do",
        "what can't you do",
        "what cant you do",
        "what cannot you do",
        "what are you unable to do",
        "what are your capabilities",
        "your capabilities",
        "what are your limitations",
        "your limitations",
        "what limits do you have",
        "what are your features",
        "what features do you have",
        "what are your modes",
        "what modes do you have",
        "what are you able to do",
        "how do you work",
        "tell me about yourself",
        "who are you",
        "what kind of assistant are you"
    ]

    private static let shortcutTerms: [String] = [
        "keyboard shortcut", "keyboard shortcuts",
        "shortcut", "shortcuts",
        "hotkey", "hotkeys",
        "keybind", "keybinds",
        "key binding", "key bindings"
    ]

    private static let shortcutSelfReferences: [String] = [
        "your shortcut", "your shortcuts",
        "your keyboard shortcut", "your keyboard shortcuts",
        "your hotkey", "your hotkeys",
        "your keybind", "your keybinds",
        "your key binding", "your key bindings",
        "shortcuts do you have", "hotkeys do you have",
        "localclicky", "local clicky"
    ]

    private static let localClickyFeatureTargets: [String] = [
        "conversational advocate", "advocate mode", "advocate", "answer cue",
        "live companion", "live mode", "continuous companion", "continuous live",
        "drive mode", "computer use",
        "dictation", "dictation mode",
        "push to talk", "tap to talk", "hold to talk", "press to start",
        "talking to you", "talk to you", "speak to you",
        "clear marks", "clear sketch",
        "chat history", "conversation history", "see my history", "top notch", "history notch",
        "type a message", "type to you", "text chat", "chat box"
    ]

    private static let howToPrefixes: [String] = [
        "how do i", "how can i", "how to", "how do you", "how does", "where do i"
    ]

    private static let howToYouCues: [String] = [
        "make you", "get you to", "have you", "ask you to", "tell you to",
        "speak to you", "talk to you", "chat with you", "type to you", "use you"
    ]

    private static let howToModeTargets: [String] = [
        "dictation", "tap to talk", "hold to talk", "press to start", "push to talk",
        "live companion", "live mode", "continuous companion",
        "conversational advocate", "advocate mode", "advocate", "answer cue",
        "drive mode", "computer use",
        "maple mode", "pi maple", "t3 maple", "studio broker", "t3 pi", "pi t3",
        "localclicky", "local clicky",
        "draw in 3d", "sketch in 3d", "3d stage", "3d mode", "2d sketch", "keep a sketch",
        "chat history", "conversation history", "see my history", "top notch", "history notch",
        "type a message", "type to you", "text chat", "chat box"
    ]

    private static let directRuntimeAndCapabilityPhrases: [String] = [
        // Screen & vision capability / text-only diagnostics
        "can you see my screen",
        "do you see my screen",
        "are you able to see my screen",
        "can you view my screen",
        "can you look at my screen",
        "why does vision say",
        "why is vision",
        "vision say text only",
        "vision says text only",
        "why is pointing unavailable",
        "why can't you point",
        "why cant you point",
        "why cannot you point",
        // Browser page reading capability
        "can you read safari",
        "can you read chrome",
        "can you read arc",
        "can you read brave",
        "can you read edge",
        "can you read firefox",
        "can you read orion",
        "can you read dia",
        "can you read webpages",
        "can you read web pages",
        "can you read browser pages",
        "can you read my browser",
        "do you read safari",
        "do you read chrome",
        "do you read webpages",
        "do you read web pages",
        "which browsers can you read",
        "what browsers can you read",
        "what browsers do you support",
        // Bengali & voice capability
        "can you speak bengali",
        "can you speak bangla",
        "do you speak bengali",
        "do you speak bangla",
        "can you understand bengali",
        "can you understand bangla",
        "do you understand bengali",
        "do you understand bangla",
        "do you support bengali",
        "do you support bangla",
        "is bengali installed",
        "is bengali available",
        "is bengali voice installed",
        "do you have a bengali voice",
        // Dual text chat capability
        "can i type to you",
        "can i type a message to you",
        "can i type a text chat",
        "can i text chat",
        "can i use text chat",
        "do you have text chat",
        "do you have a chat box",
        "do you support text chat",
        // 3D / Drive / SendGuard capability
        "can you draw in 3d",
        "can you sketch in 3d",
        "do you support 3d",
        "can you control my computer",
        "can you send emails",
        "will you send emails",
        // Active engine / backend / voice model
        "what engine are you",
        "which engine are you",
        "what backend are you",
        "which backend are you",
        "what model are you",
        "which model are you",
        "what voice model are you",
        "which voice model are you",
        "what voice are you using",
        "which voice are you using",
        "what stt are you",
        "which stt are you",
        "what tts are you",
        "which tts are you",
        "what speech engine are you",
        "which speech engine are you",
        "what backend is active",
        "which backend is active",
        "what engine is active",
        "which engine is active",
        "are you using studio",
        "are you using maple",
        "are you using t3 pi",
        "are you on maple",
        "are you in maple mode",
        "are you on studio",
        "are you on t3 pi",
        "are you running locally",
        "are you completely local",
        "do you use the cloud",
        "do you send data to the cloud"
    ]

    private static let pointingCapabilityPrefixes: [String] = [
        "can you point", "are you able to point", "do you point"
    ]

    private static let pointingCapabilityQualifiers: [String] = [
        "maple", "studio", "t3 pi", "pi t3", "text only", "offline",
        "at things", "to things", "at stuff", "at elements", "at ui elements",
        "at buttons", "on screen", "on the screen", "at anything"
    ]

    private static let bengaliSelfPhrases: [String] = [
        "তুমি কি করতে পারো",
        "তুমি কী করতে পারো",
        "তুমি কি কি করতে পারো",
        "তুমি কী কী করতে পারো",
        "তোমার কাজ কি",
        "তোমার কাজ কী",
        "তোমার সীমাবদ্ধতা",
        "তুমি কিভাবে কাজ করো",
        "তুমি কীভাবে কাজ করো",
        "বাংলায় কিভাবে কথা বলব",
        "বাংলায় কীভাবে কথা বলব",
        "বাংলাতে কিভাবে কথা বলব",
        "বাংলাতে কীভাবে কথা বলব",
        "বাংলায় কথা বলব কিভাবে",
        "বাংলায় কথা বলব কীভাবে",
        "তুমি কি বাংলা বলতে পারো",
        "তুমি কি বাংলা বোঝো",
        "বাংলা বলতে পারো",
        "বাংলা বুঝতে পারো",
        "তুমি কি আমার স্ক্রিন দেখতে পাও",
        "আমার স্ক্রিন দেখতে পাও",
        "তুমি কোন মডেল",
        "তুমি কোন ইঞ্জিন",
        "তুমি কোন ব্যাকএন্ড",
        "লোকালক্লিকি"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let bengaliShortcutPhrases: [String] = [
        "শর্টকাট কি",
        "শর্টকাট কী",
        "শর্টকাটগুলো",
        "কীবোর্ড শর্টকাট",
        "কি শর্টকাট",
        "কী শর্টকাট"
    ].map(\.precomposedStringWithCanonicalMapping)

    private static let thirdPartyAppsForBengaliShortcutGuard: [String] = [
        "vscode", "vs code", "xcode", "vim", "neovim", "tmux",
        "figma", "photoshop", "excel", "slack", "notion", "ভিসকোড", "ভিসকোডে"
    ].map(\.precomposedStringWithCanonicalMapping)

    /// Returns `true` when `transcript` asks LocalClicky about its own capabilities,
    /// limitations, keyboard shortcuts, modes, active engine, or voice setup.
    public static func isAskingAboutLocalClicky(_ transcript: String) -> Bool {
        let normalized = normalize(transcript)
        guard !normalized.isEmpty else { return false }

        // 1. Direct Bengali self-questions.
        if containsAnyPhrase(bengaliSelfPhrases, in: normalized) {
            return true
        }
        if containsAnyPhrase(bengaliShortcutPhrases, in: normalized)
            && !containsAnyPhrase(thirdPartyAppsForBengaliShortcutGuard, in: normalized) {
            return true
        }

        // 2. Explicit LocalClicky self-identity / help / guide mentions.
        if containsAnyPhrase(localClickyNames, in: normalized)
            && containsAnyPhrase(localClickyMetaCues, in: normalized) {
            return true
        }

        // 3. Direct "what can you do / capabilities / limitations" phrasing.
        if containsAnyPhrase(directSelfCapabilityPhrases, in: normalized) {
            return true
        }

        // 4. Direct runtime, vision, browser-reader, Bengali, 3D, or engine questions.
        if containsAnyPhrase(directRuntimeAndCapabilityPhrases, in: normalized) {
            return true
        }

        // 5. Pointing capability questions (without capturing specific UI-target pointing requests).
        if containsAnyPhrase(pointingCapabilityPrefixes, in: normalized) {
            if containsAnyPhrase(pointingCapabilityQualifiers, in: normalized)
                || normalized == "can you point"
                || normalized == "do you point" {
                return true
            }
        }

        // 6. Keyboard shortcut / hotkey questions scoped to LocalClicky or its modes.
        if containsAnyPhrase(shortcutTerms, in: normalized) {
            if containsAnyPhrase(shortcutSelfReferences, in: normalized)
                || containsAnyPhrase(localClickyFeatureTargets, in: normalized) {
                return true
            }
        }

        // 7. "How do I ..." usage/setup questions for LocalClicky modes or directing "you".
        if containsAnyPhrase(howToPrefixes, in: normalized) {
            if containsAnyPhrase(howToYouCues, in: normalized)
                || containsAnyPhrase(howToModeTargets, in: normalized) {
                return true
            }
            if (containsWholePhrase("bengali", in: normalized) || containsWholePhrase("bangla", in: normalized))
                && containsAnyPhrase(["voice", "speech", "stt", "tts", "whisper", "talk", "speak", "install", "enable", "setup", "set up"], in: normalized) {
                return true
            }
        }

        return false
    }

    // MARK: - Private normalization & boundary matching

    private static func normalize(_ transcript: String) -> String {
        var text = transcript.precomposedStringWithCanonicalMapping.lowercased()
        let replacements: [(String, String)] = [
            ("\u{2018}", "'"), ("\u{2019}", "'"),
            ("\u{201C}", "\""), ("\u{201D}", "\""),
            ("-", " "), ("/", " ")
        ]
        for (source, target) in replacements {
            text = text.replacingOccurrences(of: source, with: target)
        }

        var result = String()
        result.reserveCapacity(text.count)
        var lastWasSpace = true
        for scalar in text.unicodeScalars {
            if isWordScalar(scalar) || scalar == "'" {
                result.unicodeScalars.append(scalar)
                lastWasSpace = false
            } else if !lastWasSpace {
                result.append(" ")
                lastWasSpace = true
            }
        }
        while result.last == " " {
            result.removeLast()
        }
        return result
    }

    private static func containsAnyPhrase(_ phrases: [String], in normalized: String) -> Bool {
        for phrase in phrases {
            if containsWholePhrase(phrase, in: normalized) {
                return true
            }
        }
        return false
    }

    private static func containsWholePhrase(_ phrase: String, in normalized: String) -> Bool {
        guard !phrase.isEmpty else { return false }
        var searchStart = normalized.startIndex
        while searchStart < normalized.endIndex,
              let range = normalized.range(of: phrase, range: searchStart..<normalized.endIndex) {
            if hasWordBoundaries(range: range, in: normalized) {
                return true
            }
            searchStart = range.upperBound
        }
        return false
    }

    private static func hasWordBoundaries(range: Range<String.Index>, in text: String) -> Bool {
        let scalars = text.unicodeScalars
        if range.lowerBound > scalars.startIndex {
            let prev = scalars[scalars.index(before: range.lowerBound)]
            if isWordScalar(prev) { return false }
        }
        if range.upperBound < scalars.endIndex {
            let next = scalars[range.upperBound]
            if isWordScalar(next) { return false }
        }
        return true
    }

    private static func isWordScalar(_ scalar: UnicodeScalar) -> Bool {
        let v = scalar.value
        if v >= 0x0980 && v <= 0x09FF { return true }
        return CharacterSet.alphanumerics.contains(scalar)
            || CharacterSet.nonBaseCharacters.contains(scalar)
    }
}

/// Builds a concise, live-accurate self-knowledge reference block injected ONLY
/// when `SelfIntrospectionIntent.isAskingAboutLocalClicky(_:)` returns `true`.
public enum LocalClickySelfGuide {
    public static func promptBlock(for state: LocalClickyRuntimeCapabilities) -> String {
        let liveStatus = state.isLiveCompanionActive ? "active" : "inactive"
        let liveScreen = state.liveCompanionWatchScreen ? "on" : "off"
        let advocateStatus = state.isAdvocateActive ? "active" : "inactive"

        let visionDescription: String = state.hasVisionModel
            ? state.visionBackend.shortName
            : "On-device Apple Vision OCR + Browser Page AX (text-only model)"

        let pointingDescription: String = state.hasGroundingModel
            ? state.groundingBackend.shortName
            : "AX + On-device Apple Vision OCR (text-only model)"

        let driveUsesVision = state.driveBackend != .piMaple
            && (state.driveBackend == state.visionBackend ? state.hasVisionModel : true)
        let driveModeLabel = driveUsesVision ? "Vision + AX" : "AX-only"

        let sttDescription = formatSTT(state.sttPreference, activeBackend: state.activeBackend)
        let ttsDescription = formatTTS(state.ttsPreference, activeBackend: state.activeBackend)

        let bnSTT = state.isBengaliSTTInstalled ? "yes" : "no"
        let bnTTS = state.isBengaliTTSAvailable ? "yes" : "no"
        let bengaliHint = (!state.isBengaliSTTInstalled || !state.isBengaliTTSAvailable)
            ? " (install via ./scripts/fetch-bengali-voice.sh)"
            : ""

        let drawingStatus = state.drawingEnabled ? "on" : "off"
        let autoWebStatus = state.autoWebSearchOnPageGap ? "on" : "off"

        let driveShortcutLine: String
        if let driveKey = state.driveShortcut?.trimmingCharacters(in: .whitespacesAndNewlines),
           !driveKey.isEmpty {
            driveShortcutLine = "- Drive: \(driveKey) | Cancel / Clear: Escape"
        } else {
            driveShortcutLine = """
            - Computer Use / Drive: built directly into Talk (\(state.talkShortcut)) and Continuous Live Companion (\(state.liveCompanionShortcut)) — no separate shortcut needed; just say 'do this for me', 'go ahead and …', or 'open Safari and …'.
            - Cancel / Clear: Escape
            """
        }

        return """
        LOCALCLICKY SELF-GUIDE (LIVE STATE — ANSWER FACTUALLY):
        Identity: 100% local macOS menu-bar companion (no cloud except opt-in web lookup and one-shot YouTube search).

        Live Shortcuts Right Now:
        - Talk / Dictation: \(state.talkShortcut) (\(state.dictationTriggerModeName); Hold to talk or Press to start / stop in Voice & Language)
        - Live Companion: \(state.liveCompanionShortcut) (\(liveStatus), screen watch \(liveScreen))
        - Silent Advocate: \(state.advocateShortcut) (\(advocateStatus))
        \(driveShortcutLine)

        Active Engines & Voice Right Now:
        - Default: \(state.activeBackend.displayName) | Chat: \(state.chatBackend.shortName) | Advocate: \(state.advocateBackend.shortName)
        - Vision: \(visionDescription)
        - Pointing: \(pointingDescription)
        - Drive: \(state.driveBackend.shortName) (\(driveModeLabel)) | Drawing: \(drawingStatus) | Auto web on page gap: \(autoWebStatus)
        - Language: \(state.spokenLanguageMode.displayName) | STT: \(sttDescription) | TTS: \(ttsDescription)
        - Bengali: STT installed \(bnSTT), TTS available \(bnTTS)\(bengaliHint)

        Capabilities & Triggers:
        - Screen, ink & pointing ([POINT:x,y]): all 3 engines (Vision, or OCR + Browser AX + Accessibility coordinate grounding on text-only).
        - Browser pages: full Safari/Chrome/Arc/Brave/Edge/Firefox/Orion/Dia AX text (no scroll); opt-in web.
        - 2D sketch: "sketch ..." / "draw ..." (force 2D: "in 2D" / "flat diagram").
        - 3D WebGL stage: offline streaming 3D ("in 3D" / "3D model of ..."; auto for mechanical/anatomical/geometric).
        - Drive / Computer Use: multi-step (Vision+AX on Studio/Pi; AX-only on Maple); SendGuard blocks Send/Delete.
        - Silent Advocate: audio-only, sharingType=.none HUD; Coach (Claims Ledger), Answer Cue (Personal Facts), Both.
        - Live Companion: hands-free voice + screen watching with echo gating.
        - Chat history notch: hover or click the top-center notch below the menu bar to view chat or type text messages directly (Pin, Copy, Clear, Speak toggle).
        - Docs: docs/SHORTCUTS-AND-CAPABILITIES.md, docs/VOICE-AND-ADVOCATE.md.

        Honest Limitations:
        - Freehand [SHAPE] on non-text graphics works best with Vision; AX+OCR pointing covers controls & text on text-only.
        - Bengali STT needs on-device Whisper (./scripts/fetch-bengali-voice.sh) or local Speech Server (127.0.0.1:8301); Apple Speech has no Bengali locale.
        - Never sends emails or clicks Send/Delete (SendGuard).
        """
    }

    private static func formatSTT(
        _ pref: VoiceSTTPreference,
        activeBackend: InferenceBackend
    ) -> String {
        if activeBackend == .piMaple && pref == .auto {
            let effective = pref.effectivePreference(activeBackend: activeBackend)
            return "\(pref.displayName) -> \(effective.displayName) (Maple 0% Studio CPU)"
        }
        return pref.displayName
    }

    private static func formatTTS(
        _ pref: VoiceTTSPreference,
        activeBackend: InferenceBackend
    ) -> String {
        if activeBackend == .piMaple && pref == .auto {
            let effective = pref.effectivePreference(activeBackend: activeBackend)
            return "\(pref.displayName) -> \(effective.displayName) (Maple 0% Studio CPU)"
        }
        return pref.displayName
    }
}
