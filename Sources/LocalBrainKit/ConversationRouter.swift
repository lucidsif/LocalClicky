//
//  ConversationRouter.swift
//  LocalBrainKit
//
//  Decides, per spoken turn, which pipeline should handle it:
//
//    .screen          — capture a screenshot and use the vision model (the user
//                       is asking about something visible / wants the cursor to
//                       point at something)
//    .text            — use the fast text model with conversation history (a
//                       self-contained question or a follow-up to a previous
//                       answer, like "add two to that")
//    .browserCommand  — the user is telling LocalClicky to *do* something in the
//                       browser ("open a new tab and go to gmail")
//
//  This exists because the app used to screenshot on *every* turn in vision mode,
//  so the screen-grounded prompt hijacked plain follow-ups ("what's 3 times 5" →
//  "15", then "add 2 to that" → it starts describing the screen). Routing is a
//  pure function so it can be unit-tested from the harness with no inference server, no
//  screen, and no GUI. It is deliberately conservative: in vision mode it only
//  pulls *away* from the screen when there's a positive signal the turn is
//  self-contained, so existing screen behavior is preserved.
//

import Foundation

public enum ConversationRoute: Equatable, Sendable {
    /// Capture the screen and *describe/answer* about it (the default vision
    /// model, e.g. Moondream). No coordinates expected.
    case screen
    /// Capture the screen and *point* at a UI element — the user asked where to
    /// click / find something. Routed to the grounding model (e.g. qwen2.5vl)
    /// which returns the pixel coordinates that fly the blue cursor.
    case screenPoint
    /// Capture the screen, ground a UI element, fly the cursor to it, **and
    /// actually click it** — the user told LocalClicky to click/press something
    /// ("click the submit button"), not just to show where it is.
    case screenClick
    /// Capture the screen and *draw* on it: the user asked the assistant to
    /// circle, outline, underline, highlight or mark something. Only produced by
    /// DrawingRouting, and only while the drawing setting is on. Routed to the
    /// grounding model with the shape prompt.
    case screenDraw
    /// Capture the screen and draw a simple figure on it that marks nothing: a
    /// tic tac toe board, a box, a smiley. Only produced by DrawingRouting, and
    /// only while the drawing setting is on.
    case screenSketch
    /// Render an offline interactive SVG/CSS/Canvas2D visual explanation or
    /// simulation in a floating stage window. Only produced by DrawingRouting
    /// when drawing is on.
    case visualStage
    /// Clear what the assistant drew ("clear that"). Only produced by
    /// DrawingRouting, and only while the drawing setting is on.
    case clearMarks
    /// With a sketch on the screen or just taken off it: "keep it" (stays until "clear"), "undo that" (a kept
    /// sketch loses its last group), "describe the sketch" (read back from the record), and "add the curb" (a
    /// kept sketch is extended by the model). Only produced by DrawingRouting, from the canvas status it is given.
    case keepSketch
    case undoSketch
    case describeSketch
    case extendSketch
    case text
    case browserCommand
    /// Open / launch a local macOS application ("launch spotify", "open the
    /// notes app"). Handled by LocalAppLauncher.
    case openApp
    /// Copy the companion's last spoken answer to the clipboard ("copy your
    /// answer", "put that on my clipboard").
    case copyLastAnswer
    /// Show a concise, honest answer in the blue side-text beside the cursor
    /// ("give me X in text", "give text", "show me the text").
    case showText
    /// Answer a question that needs the live internet ("look it up online",
    /// "what's the latest…"). Fetches + synthesizes via WebReachTool. This is the
    /// one route that leaves the no-cloud guarantee, so it's narrowly triggered.
    case webReach
    /// Set + start a countdown timer ("set a timer for 4 minutes"). Handled by an
    /// in-app timer that speaks/notifies when it finishes.
    case setTimer
    /// Control the Spotify desktop app ("play despacito on spotify", "pause
    /// spotify", "next song on spotify"). Handled via the Spotify scripting bridge.
    case spotify
    /// Play a video on YouTube by reading the page ("go to youtube and play lucid
    /// dreams"). Handled by the agent run (MediaRunMachine), with a consent card.
    case playMedia
    /// Open an unsent email draft in Gmail or Fastmail from a spoken request ("open a gmail draft and tell
    /// bob i will get back to him"). Handled by the draft run (DraftRunDriver); it never sends.
    case draftEmail
    /// Write into Bear by its URL scheme ("write a note in bear: ..."). Handled by BearNotePlanner.
    case bearNote
    /// "click send" and the like: answered with SendGuard.refusalLine, never a screen click.
    case refuseSend
    /// Multi-step or explicit computer-use request ("drive ...", "use my computer to ...",
    /// "open safari and search for flights and click the first result"). Handled by the unified
    /// AgentLoop / Drive runner across Studio Broker, T3 Pi, and text-only T3 Maple.
    case computerUse
    /// Deterministic single-shot desktop shortcut, scroll, bare cursor click, or
    /// screenshot-to-clipboard command ("next tab", "tab 3", "go back", "zoom in",
    /// "scroll down a bit", "double click", "right click", "copy screenshot").
    case desktopCommand
    /// Zero-LLM direct voice dictation into the focused cursor ("dictate ...",
    /// "type ...", "type out ...", "insert text ...").
    case directDictate
    /// In-place rewrite of the currently highlighted text selection ("make this shorter",
    /// "fix grammar", "rewrite this ...", "translate this to bengali").
    case rewriteSelection
}

public enum ConversationRouter {

    /// Everything the router needs that isn't in the transcript itself.
    public struct Context: Sendable {
        /// The user's manual mode toggle is on "vision" (can use the screen).
        public let visionModeSelected: Bool
        /// Screen-content permission is granted (we can actually capture).
        public let screenAvailable: Bool
        /// The immediately-preceding answered turn used the screen. Lets us read
        /// pronouns correctly: "add 2 to that" after a *text* turn refers to the
        /// last answer, not to anything on screen.
        public let previousTurnUsedScreen: Bool
        /// There's at least one prior exchange this session.
        public let hasConversationHistory: Bool
        /// The immediately-preceding turn pointed at or clicked something. Lets a bare
        /// follow-up ("again", "that one", "show me again") be a pointing turn
        /// (PointingFollowUp); without it those words are not about the screen.
        public let previousTurnWasPointing: Bool
        /// The user's own spoken site names (CustomSites); a name in the words makes "open <name>" a browser open.
        public let customSites: [String: String]
        /// True when a desktop scroll command succeeded recently (within `DesktopScrollRepeatState.ttlSeconds`),
        /// allowing bare repeat phrases like "a little more" to route to `.desktopCommand`.
        public var hasRecentDesktopScroll: Bool
        /// True when the user currently has highlighted text selected in the frontmost app,
        /// enabling in-place `.rewriteSelection` routing for natural writing-edit imperatives.
        public var hasSelectedText: Bool

        public init(visionModeSelected: Bool,
                    screenAvailable: Bool,
                    previousTurnUsedScreen: Bool,
                    hasConversationHistory: Bool,
                    previousTurnWasPointing: Bool = false,
                    customSites: [String: String] = [:],
                    hasRecentDesktopScroll: Bool = false,
                    hasSelectedText: Bool = false) {
            self.visionModeSelected = visionModeSelected
            self.screenAvailable = screenAvailable
            self.previousTurnUsedScreen = previousTurnUsedScreen
            self.hasConversationHistory = hasConversationHistory
            self.previousTurnWasPointing = previousTurnWasPointing
            self.customSites = customSites
            self.hasRecentDesktopScroll = hasRecentDesktopScroll
            self.hasSelectedText = hasSelectedText
        }
    }

    public static func route(transcript: String, context: Context) -> ConversationRoute {
        let text = transcript.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)

        // A "where do I click…/point at…" question — or an imperative "click the
        // X" — is about the screen, even when it mentions "open settings" or a
        // site name. Detect both first so the app/browser launcher can't hijack
        // them (e.g. "where do i click to open settings" must point, not launch
        // Settings; "click the new tab button" must click on screen, not open a
        // browser tab).
        // 0) A draft or a Bear note is a command that starts with its own verb, so it is tested before
        //    every keyword route below: words inside the message ("tell bob the weather is nice", "play",
        //    "youtube", "in text") must not turn it into a web answer, a video or a search. Questions and
        //    fragments are not commands and fall through unchanged.
        if EmailDraftPlanner.request(from: transcript) != nil { return .draftEmail }
        if BearNotePlanner.request(from: transcript) != nil { return .bearNote }

        let isClickCommand = wantsClick(text)
        //    Clicking Send is never done for the user, with or without the screen.
        if isClickCommand, SendGuard.clickTargetsSend(text) { return .refuseSend }
        let isPointingQuestion = isClickCommand || wantsPointing(text)
            || (context.previousTurnWasPointing && PointingFollowUp.isBareFollowUp(text))

        // 1) Deterministic action requests win over questions, in order of how
        //    unambiguous they are — but never over a pointing/click request.
        //    a) "copy your answer to the clipboard" — refers to what we just said.
        if wantsCopyLastAnswer(text) { return .copyLastAnswer }
        //    a2) "give me X in text" / "give text" — answer in the blue side-text.
        if wantsShowText(text) { return .showText }
        let isComputerUse = ComputerUseIntent.wantsComputerUse(text)
        let referencesWebPage = BrowserPageIntent.explicitlyReferencesWebPage(text)
        let wantsPageWithWeb = referencesWebPage && BrowserPageIntent.wantsSupplementalWebSearch(text)
        let isDesktopCommand = DesktopCommandPlanner.plan(
            transcript: transcript,
            lastScroll: context.hasRecentDesktopScroll
                ? DesktopScrollRepeatState(direction: .down, amount: 3, recordedAt: 0)
                : nil,
            now: 0
        ) != nil
        if !isPointingQuestion || isComputerUse {
            //    a3) "search X on my computer" / "google X" — search in the browser.
            //        Checked before web-reach so an explicit "google the weather"
            //        opens the browser instead of being read aloud.
            if !isPointingQuestion, ComputerActionPlanner.computerSearchQuery(from: text) != nil { return .browserCommand }
            //    a4) "look it up online" / "what's the weather" — fetch from the web
            //        and answer aloud. After the explicit-browser check above so
            //        "google X" wins, but before app/browser so "search the web and
            //        tell me" gets an answer instead of just opening a tab.
            //        When the user explicitly asks about the open webpage ("based on
            //        this webpage, what is the latest version?"), keep it grounded on
            //        the open page UNLESS they explicitly also asked to check online.
            if !isPointingQuestion {
                if wantsPageWithWeb { return .webReach }
                if !referencesWebPage, !isComputerUse, wantsWebReach(text) { return .webReach }
            }
            //    a5) "set a timer for 4 minutes" — start a countdown.
            if !isPointingQuestion, ComputerActionPlanner.timerRequest(from: text) != nil { return .setTimer }
            //    a6) "play despacito on spotify" / "pause spotify" — control Spotify.
            //        Checked before openApp so "play X on spotify" controls the app
            //        instead of just launching it. ("open spotify" has no playback
            //        verb, so it still falls through to openApp.)
            if !isPointingQuestion, ComputerActionPlanner.spotifyAction(from: text) != nil { return .spotify }
            //    a7) "go to youtube and play X": a play verb plus youtube. After Spotify
            //        and before openApp/browser so it is not read as a plain site open.
            if !isPointingQuestion, AgentTaskPlanner.mediaIntent(from: text) != nil { return .playMedia }
            //    a8) Multi-step or explicit computer use ("drive ...", "use my computer to ...",
            //        "open safari and search for flights and click the first result").
            if isComputerUse { return .computerUse }
            //    b) "launch spotify" / "open the notes app" — open an installed app.
            //       Checked before the browser so explicit app phrasing isn't read
            //       as a website (e.g. "launch spotify" opens the app, not the site).
            if AppCommandPlanner.isAppLaunch(text) { return .openApp }
            //    b2) Single-shot desktop shortcut / scroll / screenshot commands
            //        ("next tab", "tab 3", "go back", "zoom in", "scroll down a bit",
            //        "copy screenshot"). Checked before `isBrowserCommand` so "go to tab 3"
            //        is not misread as a web open, while "new tab" / "open a new tab" return
            //        `nil` from `DesktopCommandPlanner` and stay `.browserCommand`.
            if isDesktopCommand { return .desktopCommand }
            //    c) "open a new tab and go to gmail" — navigate the browser.
            if !referencesWebPage, isBrowserCommand(text, customSites: context.customSites) { return .browserCommand }
        }
        // Bare cursor commands ("double click", "double click here", "right click",
        // "right click here") and "select the third tab" set `isClickCommand` above;
        // `SendGuard` already refused any Send target, and named targets return `nil`
        // from `DesktopCommandPlanner`, so safe bare cursor actions route here before
        // falling into `.screenClick` or `.text`.
        if isDesktopCommand { return .desktopCommand }

        // 2) Direct screen interactions when vision mode & screen are available:
        //    click an element, or point at one.
        if context.visionModeSelected, context.screenAvailable {
            if isClickCommand { return .screenClick }
            if isPointingQuestion { return .screenPoint }
        }

        // 2b) Zero-bloat direct voice dictation and in-place selection rewrite.
        //     Runs after all explicit action / pointing routes and works in both
        //     vision and text-only modes without requiring screenshots.
        if let writingCommand = VoiceWritingIntent.detect(
            transcript: transcript,
            hasSelectedText: context.hasSelectedText
        ) {
            switch writingCommand {
            case .directDictate: return .directDictate
            case .rewriteSelection: return .rewriteSelection
            }
        }

        // 3) No screen this turn (text-only mode, or no permission) → text path.
        guard context.visionModeSelected, context.screenAvailable else { return .text }

        // 4) Be a normal assistant by DEFAULT, and only look at the screen when the
        //    user is actually referring to it ("this", "on screen", a highlighted
        //    selection, a UI element, "what am i looking at"). This is the key fix
        //    for "it just describes my screen on every question" — a plain question
        //    the user could ask any assistant ("what's the time", "tell me a joke")
        //    no longer triggers a screenshot + screen-grounded answer.
        if referencesScreen(text) { return .screen }
        return .text
    }

    // MARK: - Pointing / clicking / describing

    /// True when the user is telling LocalClicky to actually *click* (or press /
    /// tap / hit / select) something on screen — an imperative action, not a
    /// question about where something is. "where do i click" / "show me where"
    /// stay pointing (the user wants to be shown, not have it clicked for them).
    static func wantsClick(_ text: String) -> Bool {
        // Asking *where* / *how* is a pointing question, never an action.
        if text.contains("where") || text.contains("show me")
            || text.hasPrefix("how do i") || text.hasPrefix("how can i") {
            return false
        }
        let actionPhrases = [
            " click the", " click on", "click it", "click that", "click here",
            "press the", "press on", "tap the", "tap on", "hit the",
            "double click", "double-click", "go ahead and click", "can you click",
            "please click", "select the", "choose the",
        ]
        if actionPhrases.contains(where: text.contains) { return true }
        // Bare imperative at the very start: "click ...", "press ...", "tap ...".
        for verb in ["click ", "press ", "tap ", "hit "] where text.hasPrefix(verb) {
            return true
        }
        return false
    }

    /// True when the user wants the blue cursor to *point* at something on screen
    /// (where to click, find a button, etc.) rather than just hear it described.
    /// Tightly phrased so "what does this button do" stays a describe turn.
    static func wantsPointing(_ text: String) -> Bool {
        let pointingPhrases = [
            "point at", "point to", "point me", "point out", "point the",
            "point it out", "point on ", "point over", "point toward", "point right at",
            "point your cursor", "move your cursor to", "move the cursor to",
            "can you point", "could you point", "please point",
            "show me where", "show me how to get to",
            "where do i", "where should i", "where can i", "where to click",
            "where is the", "where's the", "where is it", "where's it", "where are the",
            "how do i get to", "how do i find",
            "which button", "which one", "which icon", "which tab", "which option", "which menu",
            "highlight the", "highlight ",
        ]
        if pointingPhrases.contains(where: text.contains) { return true }
        // Imperative "click ..." that targets a UI element.
        if text.hasPrefix("click ") || text.contains(" click the") || text.contains(" click on")
            || text.contains("where do i click") {
            return true
        }
        // A UI noun paired with a find/locate/where cue.
        let uiNouns = [" button", " menu", " icon", " toolbar", " field", " checkbox",
                       " dropdown", " text box", " text field", " slider", " tab", " link", " option"]
        let locateCue = text.contains("find ") || text.contains("locate ") || text.contains("where")
        if locateCue && uiNouns.contains(where: text.contains) { return true }
        return wantsWhereObjectIs(text)
    }

    /// "where the chat window is", "find out where the send button is", "tell me where my files are": the
    /// object sits between "where" and "is/are", so the "where is the" phrases miss it. The "find out / find /
    /// tell me / show where the" forms need an article after "where"; the bare form needs the question to end
    /// on "is/are". Questions about a place in the world ("where the nearest coffee shop is") and live-data questions are left alone.
    /// A hit still skips the web, timer, app and browser routes, as every pointing question does; route()
    /// only acts on it with vision mode on and the screen available.
    static func wantsWhereObjectIs(_ text: String) -> Bool {
        let outsideWorld = ["nearest", "closest", "nearby", "near me", "in the world", "in town", "in the city", "open now"]
        guard !outsideWorld.contains(where: text.contains), !wantsWebReach(text) else { return false }
        if text.range(of: #"\b(?:find out|find|tell me|show) where\s+(?:the|my|that|this|those|these|it|they)\b"#,
                      options: .regularExpression) != nil { return true }
        return text.range(of: #"\bwhere\s+(?:the|my|that|this)\s+[a-z' -]{1,40}?\s+(?:is|are)(?:\s+(?:located|right now|now|here|on (?:my|the) screen))?[\s.?!]*$"#,
                          options: .regularExpression) != nil
    }

    /// True when the user is actually referring to what's on their screen — so we
    /// should look at it — rather than asking a self-contained question. This is
    /// what keeps LocalClicky from screenshotting + describing on every turn: the
    /// screen is used only on a positive reference to it.
    static func referencesScreen(_ text: String) -> Bool {
        if BrowserPageIntent.explicitlyReferencesWebPage(text) { return true }
        if hasScreenDeixis(text) { return true }
        let screenIntents = [
            "what am i looking at", "what's on my", "whats on my", "what is on my",
            "on this page", "on the page", "this page", "this article", "this code",
            "this text", "this image", "this diagram", "this error", "this line",
            "this paragraph", "this selection", "my selection", "the highlighted",
            "what i'm reading", "what im reading", "summarize this", "explain this",
            "what is this", "what does this say", "translate this", "read this",
        ]
        return screenIntents.contains(where: text.contains)
    }

    // MARK: - Clipboard

    /// True when the user is asking to copy the companion's previous answer to the
    /// clipboard. Tightly phrased (it must reference the answer or name the
    /// clipboard) so an on-screen "copy this file" never triggers it.
    static func wantsCopyLastAnswer(_ text: String) -> Bool {
        // "... clipboard" paired with a copy/save verb — except explicit screenshot copies.
        if text.contains("clipboard"), !text.contains("screenshot"), !text.contains("copy screen"),
           text.contains("copy") || text.contains("put ") || text.contains("save")
            || text.contains("stick ") || text.contains("add ") {
            return true
        }
        // Phrases that explicitly reference the assistant's answer.
        let answerPhrases = [
            "copy your answer", "copy the answer", "copy that answer",
            "copy your response", "copy that response", "copy your reply",
            "copy your last answer", "copy your message", "copy your last message",
            "copy what you said", "copy what you just said", "copy that down",
        ]
        return answerPhrases.contains(where: text.contains)
    }

    // MARK: - "Give text" (answer in the blue side-text)

    /// True when the user wants the answer shown as text beside the cursor rather
    /// than (only) spoken: "give me X in text", "give text", "show me the text".
    static func wantsShowText(_ text: String) -> Bool {
        if text == "give text" || text.hasPrefix("give text ") || text.hasPrefix("give me text") { return true }
        let phrases = [
            " in text", " as text", " in writing", " on text",
            "show me the text", "show it in text", "put it in text", "type it out",
            "write it out", "give me the text", "text it to me", "text me the",
        ]
        return phrases.contains(where: text.contains)
    }

    // MARK: - Web reach (the one internet-answering route)

    /// True when the user clearly wants info *from the live internet* answered
    /// back to them (not just a site opened). Conservative on purpose — this is
    /// the only route that leaves the no-cloud guarantee, so it must require an
    /// explicit internet marker, never fire on a plain local question.
    static func wantsWebReach(_ text: String) -> Bool {
        // Explicit "use the internet" phrasing.
        let explicitMarkers = [
            "online", "on the internet", "on the web", "from the web", "from the internet",
            "the latest", "latest news", "what's new with", "whats new with",
            "what does the internet say", "search the internet", "search the web and",
            "look it up online", "look that up online", "look this up online",
            "check the web", "check online", "google it and tell", "according to the internet",
        ]
        if explicitMarkers.contains(where: text.contains) { return true }

        // "Needs live/current data" questions — things that change over time and
        // that a static local model can't reliably know. Deliberately uses
        // specific phrases (not bare "now"/"today"/"this") so it never steals an
        // on-screen question like "what's on my screen right now".
        let liveDataMarkers = [
            // weather
            "weather", "forecast", "temperature outside", "how hot is it", "how cold is it",
            // money / markets
            "stock price", "share price", "stock market", "price of ", "how much is ",
            "how much does ", "how much are ", " cost right now", "exchange rate",
            "net worth", "market cap", "worth right now", "how much money does",
            // sports / scores
            "who won the", "what was the score", "the final score", "the score of",
            "who is winning", "who's winning", "world cup", "super bowl", "playoffs",
            // news / current events
            "headlines", "in the news", "news about", "news on", "latest on", "what happened to",
            // people in changing roles / current facts
            "current president", "current ceo", "current prime minister", "current pope",
            "current king", "current queen", "current champion", "current leader",
            "current governor", "current mayor", "currently the",
            "who is the president", "who's the president", "who is the ceo", "who's the ceo",
            "who is the current", "who's the current", "who runs ", "who owns ",
            "as of today", "as of now", "up to date", "most recent", "this year's",
            "release date", "when does it come out", "when is it coming out",
            "how old is", "how many people live", "population of",
        ]
        return liveDataMarkers.contains(where: text.contains)
    }

    // MARK: - Browser commands

    /// Imperative verb aimed at the web/browser. Tightly gated so on-screen
    /// requests like "open the file menu" or "click the settings button" do NOT
    /// get mistaken for browser navigation.
    static func isBrowserCommand(_ text: String, customSites: [String: String] = [:]) -> Bool {
        // A new browser tab is unambiguous.
        if text.contains("new tab") || text.contains("open a tab") || text.contains("open another tab") {
            return true
        }
        // Web searches.
        if text.contains("search the web") || text.contains("search google")
            || text.contains("google search") || text.contains("search for ")
            || text.contains("look up ") && (text.contains(" online") || text.contains(" on the web"))
            || text.hasPrefix("google ") {
            return true
        }
        // Compose / draft an email used to be a browser action here (an empty Gmail compose). A spoken
        // draft command now has its own route, tested first in route(); what is left is the old rule for
        // words the draft planner does not take as a command ("open my email").
        let composeVerb = ["compose", "draft", "write", "start", "open", "new"].contains { text.contains($0) }
        if composeVerb && (text.contains("email") || text.contains("e-mail") || text.contains("draft")) {
            return true
        }

        // Navigation verb + a web target (site name, url, "tab", "website"...).
        let navVerbs = ["open ", "go to ", "goto ", "navigate to ", "navigate ", "pull up ",
                        "bring up ", "take me to ", "visit ", "head to ", "jump to "]
        let hasNavVerb = navVerbs.contains { text.contains($0) }
        guard hasNavVerb else { return false }

        if hasWebTarget(text, customSites: customSites) { return true }
        return false
    }

    /// True if the text names something clearly on the web: a known site, a URL,
    /// or a generic web noun.
    static func hasWebTarget(_ text: String, customSites: [String: String] = [:]) -> Bool {
        if text.contains("http://") || text.contains("https://") || text.contains("www.")
            || text.contains(".com") || text.contains(".org") || text.contains(".net")
            || text.contains(".io") || text.contains(".dev") || text.contains(".gov") {
            return true
        }
        let webNouns = ["website", "web site", "web page", "webpage", "browser", "tab",
                        "my email", "my inbox", "my mail", "the internet"]
        if webNouns.contains(where: { BrowserPageIntent.containsWholePhrase($0, in: text) }) { return true }
        if CustomSites.entries(from: customSites).contains(where: { BrowserPageIntent.containsWholePhrase($0.keyword, in: text) }) { return true }
        return knownSites.contains { BrowserPageIntent.containsWholePhrase($0, in: text) }
    }

    /// Site keywords the planner also knows how to turn into URLs. Kept in sync
    /// (loosely) with BrowserCommandPlanner's site map.
    static let knownSites: [String] = [
        "gmail", "google", "youtube", "calendar", "google maps", "maps",
        "google drive", "drive", "google docs", "docs", "sheets", "slides",
        "github", "twitter", "reddit", "amazon", "wikipedia",
        "stack overflow", "stackoverflow", "linkedin", "notion", "spotify",
        "netflix", "outlook", "yahoo", "chatgpt", "claude", "perplexity",
    ]

    // MARK: - Text vs screen

    /// Positive signals that a turn doesn't need the screen.
    static func isClearlyTextOnly(_ text: String, context: Context) -> Bool {
        // If they're pointing at the screen ("this", "here", "click", a UI noun),
        // keep the screen — even if other signals also fire.
        if hasScreenDeixis(text) { return false }
        if isMath(text) { return true }
        if isFollowUpToText(text, context: context) { return true }
        if isGeneralKnowledge(text) { return true }
        return false
    }

    /// Words that mean "look at what's on my screen" or "point at it".
    /// Uses whole-word matching so words like "there", "where", "whether",
    /// "atmosphere", "iconic", or "magnetic field" never hijack plain text
    /// questions into the screen pipeline.
    static func hasScreenDeixis(_ text: String) -> Bool {
        // Mask out common non-screen temporal/idiomatic phrases containing
        // "this" or "here" before checking bare deictic words.
        var masked = text
        let nonScreenPhrases = [
            "this morning", "this afternoon", "this evening", "this night",
            "this week", "this weekend", "this month", "this year", "this season",
            "this century", "this decade", "this country", "this world",
            "this city", "this state", "this planet", "this time",
            "here's a", "here is a",
        ]
        for phrase in nonScreenPhrases {
            masked = masked.replacingOccurrences(of: phrase, with: " ")
        }

        let deictic = [
            "this", "here", "on screen", "on my screen", "on the screen",
            "where do i", "where should i", "where is the", "where's the", "where can i",
            "click", "highlight", "point at", "point to", "show me where",
            "what does this", "what's this", "read this", "this page",
            "screenshot", "cursor", "selected", "which button", "which one",
        ]
        // UI nouns strongly imply the screen ("the settings button", "that menu").
        // Use specific field phrases so "magnetic field" / "field of study" stay text.
        let uiNouns = [
            "button", "menu", "icon", "toolbar", "checkbox",
            "dropdown", "text box", "text field", "input field",
            "search field", "form field", "slider", "the screen",
        ]
        if deictic.contains(where: { BrowserPageIntent.containsWholePhrase($0, in: masked) }) { return true }
        if uiNouns.contains(where: { BrowserPageIntent.containsWholePhrase($0, in: masked) }) { return true }
        return false
    }

    /// Arithmetic, including follow-ups that operate on the last answer
    /// ("add two to that", "times that by ten").
    static func isMath(_ text: String) -> Bool {
        let hasDigit = text.contains(where: { $0.isNumber })
        // Symbolic operators between things (rare from speech, but cheap to check).
        if hasDigit && (text.contains(" + ") || text.contains(" * ")
                        || text.contains(" / ") || text.contains(" = ")) {
            return true
        }
        let mathWords = ["plus", "minus", "times", "multiplied", "divided", "divide",
                         "subtract", "add ", "sum of", "square root", "squared",
                         "percent", "percentage", "modulo", "to the power"]
        let hasMathWord = mathWords.contains(where: text.contains)
        if hasMathWord && (hasDigit || text.contains("that") || text.contains(" it")) {
            return true
        }
        return false
    }

    /// A short reference back to the previous answer, when that answer was a text
    /// turn (so "that"/"it" can't mean an on-screen element).
    static func isFollowUpToText(_ text: String, context: Context) -> Bool {
        guard context.hasConversationHistory, !context.previousTurnUsedScreen else { return false }
        let starters = ["and ", "also ", "what about", "how about", "then ", "ok ", "okay ",
                        "no ", "actually", "wait", "so ", "but ", "why", "and then"]
        if starters.contains(where: { text.hasPrefix($0) || text == $0.trimmingCharacters(in: .whitespaces) }) {
            return true
        }
        let backref = ["that", " it", "the last", "your answer", "previous", "again",
                       "the first one", "the second one"]
        if backref.contains(where: text.contains) { return true }
        return false
    }

    /// General-knowledge / creative questions that stand on their own.
    static func isGeneralKnowledge(_ text: String) -> Bool {
        let starters = ["what is ", "what's ", "whats ", "who is ", "who's ", "who was",
                        "when ", "why ", "how do ", "how does ", "how can ", "how to ",
                        "define ", "explain ", "tell me about", "what are ", "what does ",
                        "give me ", "write me", "write a ", "translate ", "summarize the",
                        "what's the difference", "can you explain", "help me understand",
                        "brainstorm", "suggest ", "recommend "]
        return starters.contains { text.hasPrefix($0) || text.contains($0) }
    }
}
