//
//  localbrain-harness
//
//  A command-line harness that exercises LocalClicky's local inference
//  pipeline end-to-end across Studio Broker, T3 Pi, and T3 Maple — no GUI,
//  no mic, no screen permissions needed.
//
//  Usage:
//    localbrain-harness                         # probe Studio Broker, T3 Pi, T3 Maple
//    localbrain-harness --selftest              # pure unit-level checks (no backend needed)
//    localbrain-harness --providers             # probe Studio Broker, T3 Pi, T3 Maple
//    localbrain-harness --ping <backend> [id]   # live streaming turn against a backend
//    localbrain-harness --drive-sim             # headless AgentLoop + DriveModelGuard simulation
//    localbrain-harness --cua-bench             # offline deterministic CUA & grounding benchmark
//    localbrain-harness --live-e2e [options]    # autonomous live E2E self-test (Studio Broker & Maple)
//    localbrain-harness --eval [options]        # run LocalClicky Role Eval Suite (26 tasks)
//    localbrain-harness --eval-dryrun           # render scenes & verify all 26 tasks/graders offline
//    localbrain-harness --visual-probe [modelId] # live Phase 1 & Phase 2 visual probes on Studio Broker
//    localbrain-harness --probe-browser-page    # zero-model local AX browser page read diagnostic
//    localbrain-harness --browser-form-probe [safari|chrome] # live Safari/Chrome AX viewport & form-field probe
//    localbrain-harness --webreach "<query>"    # opt-in web reach end-to-end via Studio Broker
//    localbrain-harness --help                  # print CLI usage
//

import AppKit
import ApplicationServices
import Foundation
import LocalBrainKit
import LocalClickyActions
import CoreGraphics
import ImageIO

/// A flat-grey JPEG for the ink-image self-test checks.
func inkJPEG(width: Int, height: Int) -> Data? {
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
    context.setFillColor(CGColor(gray: 0.5, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    guard let image = context.makeImage() else { return nil }
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
}

/// Dependency-free assertion runner so the pointing-tag parser can be verified
/// on a Command-Line-Tools-only machine (XCTest needs full Xcode).
func runSelfTest() -> Never {
    var failures = 0
    func check(_ name: String, _ condition: Bool) {
        print((condition ? "✅ " : "❌ ") + name)
        if !condition { failures += 1 }
    }

    let t1 = PointingTagParser.parse(from: "you'll want the color inspector. [POINT:1100,42:color inspector]")
    check("classic [POINT:x,y:label]", t1.centerInImagePixels == CGPoint(x: 1100, y: 42)
          && t1.label == "color inspector" && t1.spokenText == "you'll want the color inspector.")

    let t2 = PointingTagParser.parse(from: "that's on your other monitor. [POINT:400,300:terminal:screen2]")
    check("screen number suffix", t2.centerInImagePixels == CGPoint(x: 400, y: 300)
          && t2.label == "terminal" && t2.screenNumber == 2)

    let t3 = PointingTagParser.parse(from: "html is the skeleton. [POINT:none]")
    check("[POINT:none] → no point", !t3.hasPoint && t3.spokenText == "html is the skeleton.")

    let t4 = PointingTagParser.parse(from: "click record. [POINT:932,415,978,436:rec]")
    check("box inside POINT → center", t4.centerInImagePixels == CGPoint(x: 955, y: 425.5) && t4.label == "rec")

    let t5 = PointingTagParser.parse(from: "here it is [589,714,692,750:Export]")
    check("bare box fallback → center", t5.centerInImagePixels == CGPoint(x: 640.5, y: 732)
          && t5.label == "Export" && t5.spokenText == "here it is")

    let t6 = PointingTagParser.parse(from: "just a normal answer with no pointing")
    check("no tag → whole text", !t6.hasPoint && t6.spokenText == "just a normal answer with no pointing")

    let t7 = PointingTagParser.parse(from: "look here [POINT:10,20:a] and final [POINT:30,40:b]")
    check("multiple tags: last wins, all stripped", t7.centerInImagePixels == CGPoint(x: 30, y: 40)
          && !t7.spokenText.contains("POINT"))

    // qwen2.5-vl's actual attribute output format.
    let t8 = PointingTagParser.parse(from: "the gear icon, top right. [POINT x=\"736\" y=\"45\"]")
    check("attribute [POINT x=.. y=..] form", t8.centerInImagePixels == CGPoint(x: 736, y: 45)
          && t8.spokenText == "the gear icon, top right.")
    let t9 = PointingTagParser.parse(from: "here it is [POINT x1=\"10\" y1=\"20\" x2=\"30\" y2=\"40\" label=\"save\"]")
    check("attribute box form → center + label", t9.centerInImagePixels == CGPoint(x: 20, y: 30) && t9.label == "save")
    let t10 = PointingTagParser.parse(from: "no good target here [POINT:none]")
    check("attribute parser still honors none", !t10.hasPoint)

    // --- ConversationRouter ---
    // Default daily context: vision mode on, screen available.
    func ctx(prevScreen: Bool = false, history: Bool = false,
             vision: Bool = true, screen: Bool = true) -> ConversationRouter.Context {
        .init(visionModeSelected: vision, screenAvailable: screen,
              previousTurnUsedScreen: prevScreen, hasConversationHistory: history)
    }
    func route(_ s: String, _ c: ConversationRouter.Context) -> ConversationRoute {
        ConversationRouter.route(transcript: s, context: c)
    }
    check("math → text", route("what's 3 times 5", ctx()) == .text)
    check("math follow-up → text", route("add 2 to that", ctx(prevScreen: false, history: true)) == .text)
    check("general knowledge → text", route("what's the capital of france", ctx()) == .text)
    // Pointing intent → screenPoint (grounding model); describing → screen (Moondream).
    check("'where do i click' → screenPoint", route("where do i click to start recording", ctx()) == .screenPoint)
    check("'point at the search bar' → screenPoint", route("point at the search bar", ctx()) == .screenPoint)
    check("'which button do i press' → screenPoint", route("which button do i press to save", ctx()) == .screenPoint)
    check("'show me where to type' → screenPoint", route("show me where to type my password", ctx()) == .screenPoint)
    // A pointing question that mentions "open settings" must point, not launch the app.
    check("'where do i click to open settings' → screenPoint (not openApp)",
          route("where do i click to open settings", ctx()) == .screenPoint)
    check("'point at the gmail tab' → screenPoint (not browser)",
          route("point at the gmail tab", ctx()) == .screenPoint)
    check("plain 'open settings' still → openApp", route("open the settings app", ctx()) == .openApp)
    check("screen 'this button' → screen (describe)", route("what does this button do", ctx()) == .screen)
    check("screen 'explain this error' → screen", route("explain this error", ctx()) == .screen)
    check("screen 'what's on my screen' → screen", route("what's on my screen right now", ctx()) == .screen)
    check("browser new tab → browserCommand", route("open a new tab and go to gmail", ctx()) == .browserCommand)
    check("browser gmail draft → browserCommand", route("go to my gmail and open up a draft", ctx()) == .browserCommand)
    check("draft request → draftEmail", route("draft a reply to bob in my gmail", ctx()) == .draftEmail)
    check("open my gmail in the browser stays browserCommand", route("open up, my gmail in the browser", ctx()) == .browserCommand)
    check("'john in the email' is not a draft", route("john in the email", ctx(vision: false)) == .text)
    check("click send is refused", route("click send", ctx()) == .refuseSend)
    check("bear note → bearNote", route("write a note in bear: buy milk", ctx()) == .bearNote)
    check("browser works in text mode", route("open youtube", ctx(vision: false)) == .browserCommand)
    check("'open the file menu' is NOT browser", route("open the file menu", ctx()) == .screen)
    check("text mode never screens", route("what's on my screen", ctx(vision: false)) == .text)
    check("no screen permission falls back to text", route("where do i click", ctx(screen: false)) == .text)
    // Default is the text assistant — a plain question must NOT screenshot/describe.
    check("'tell me a joke' → text (not screen)", route("tell me a joke", ctx()) == .text)
    check("'what time is it' → text (not screen)", route("what time is it", ctx()) == .text)
    check("'explain quantum computing' → text (not screen)", route("explain quantum computing", ctx()) == .text)
    // Imperative "click X" actually clicks; "where do i click" only points.
    check("'click the submit button' → screenClick", route("click the submit button", ctx()) == .screenClick)
    check("'press the play button' → screenClick", route("press the play button", ctx()) == .screenClick)
    check("'go ahead and click the link' → screenClick", route("go ahead and click the link", ctx()) == .screenClick)
    check("'where do i click' stays screenPoint (not click)", route("where do i click to save", ctx()) == .screenPoint)
    check("click with no screen → text", route("click the submit button", ctx(screen: false)) == .text)

    // --- SpokenTextSegmenter (streaming TTS) ---
    check("speakablePrefix cuts at pointing tag",
          SpokenTextSegmenter.speakablePrefix("you'll want the toolbar. [POINT:10,20:x]") == "you'll want the toolbar. ")
    check("speakablePrefix passes plain text",
          SpokenTextSegmenter.speakablePrefix("just a normal answer") == "just a normal answer")
    let seg1 = SpokenTextSegmenter.nextCompleteSentences(speakable: "you'll find it up top. it's blue", alreadySpoken: 0)
    check("first complete sentence emitted", seg1?.text == "you'll find it up top.")
    check("partial trailing sentence withheld",
          SpokenTextSegmenter.nextCompleteSentences(speakable: "it's blue", alreadySpoken: 0) == nil)
    check("decimal not split mid-stream",
          SpokenTextSegmenter.nextCompleteSentences(speakable: "the answer is 3.5 meters", alreadySpoken: 0) == nil)
    let seg2 = SpokenTextSegmenter.nextCompleteSentences(speakable: "the answer is 3.5 meters. ", alreadySpoken: 0)
    check("decimal intact when sentence completes", seg2?.text == "the answer is 3.5 meters.")
    check("remainder returns final sentence",
          SpokenTextSegmenter.remainder(speakable: "all done now", alreadySpoken: 0) == "all done now")

    // --- BrowserCommandPlanner ---
    let bp1 = BrowserCommandPlanner.plan(for: "open a new tab, go to my gmail, and open up a draft")
    check("gmail draft → compose url", bp1.actions.count == 1 && bp1.actions[0].url.contains("view=cm"))
    let bp2 = BrowserCommandPlanner.plan(for: "open gmail")
    check("open gmail → inbox url", bp2.actions.first?.url == "https://mail.google.com/mail/u/0/")
    let bp3 = BrowserCommandPlanner.plan(for: "search for swift concurrency")
    check("search → google query", bp3.actions.first?.url.contains("search?q=swift") == true)
    let bp4 = BrowserCommandPlanner.plan(for: "open youtube and reddit")
    check("two sites → two actions", bp4.actions.count == 2)
    let bp5 = BrowserCommandPlanner.plan(for: "go to youtube and go to david dobriks channel")
    check("youtube channel request → youtube channel search",
          bp5.actions.count == 1
          && bp5.actions[0].url.contains("youtube.com/results")
          && bp5.actions[0].url.contains("david"))
    let bp6 = BrowserCommandPlanner.plan(for: "search for coffee shops on google maps")
    check("maps scoped search → maps search url",
          bp6.actions.first?.url.contains("google.com/maps/search") == true
          && bp6.actions.first?.url.contains("coffee") == true)
    let bp7 = BrowserCommandPlanner.plan(for: "open github and search for localclicky")
    check("github scoped search → github search url",
          bp7.actions.first?.url.contains("github.com/search") == true
          && bp7.actions.first?.url.contains("localclicky") == true)
    check("unknown command not understood",
          BrowserCommandPlanner.plan(for: "open the file menu").isUnderstood == false)

    // --- AppCommandPlanner (open/launch local apps) ---
    check("'launch spotify' → app name spotify",
          AppCommandPlanner.appLaunchName(from: "launch spotify") == "spotify")
    check("'open the notes app' → notes",
          AppCommandPlanner.appLaunchName(from: "open the notes app") == "notes")
    check("'open notes and write a list' → notes",
          AppCommandPlanner.appLaunchName(from: "open notes and write a list") == "notes")
    check("'open the activity monitor app' → activity monitor",
          AppCommandPlanner.appLaunchName(from: "open the activity monitor app") == "activity monitor")
    check("'launch visual studio code' → full name",
          AppCommandPlanner.appLaunchName(from: "launch visual studio code") == "visual studio code")
    check("bare 'open notes' (known app) → notes",
          AppCommandPlanner.appLaunchName(from: "open notes") == "notes")
    check("'open the file menu' is NOT an app launch",
          !AppCommandPlanner.isAppLaunch("open the file menu"))
    check("'open gmail' is NOT an app launch (stays browser)",
          !AppCommandPlanner.isAppLaunch("open gmail"))
    check("'open up a draft' is NOT an app launch",
          !AppCommandPlanner.isAppLaunch("open up a draft"))

    // --- New routes ---
    check("'launch spotify' → openApp", route("launch spotify", ctx()) == .openApp)
    check("'open the terminal app' → openApp", route("open the terminal app", ctx()) == .openApp)
    check("'open notes' → openApp", route("open notes", ctx()) == .openApp)
    check("app launch wins over browser for explicit phrasing",
          route("launch chrome", ctx()) == .openApp)
    check("'copy your answer' → copyLastAnswer", route("copy your answer", ctx()) == .copyLastAnswer)
    check("'copy that to my clipboard' → copyLastAnswer",
          route("copy that to my clipboard", ctx()) == .copyLastAnswer)
    check("'copy what you just said' → copyLastAnswer",
          route("copy what you just said", ctx()) == .copyLastAnswer)
    check("plain 'copy this file' is NOT clipboard route",
          route("how do i copy this file", ctx()) != .copyLastAnswer)

    // --- "give text" (blue side-text answers) ---
    check("'give me X in text' → showText",
          route("give me martin luther king's birthday in text", ctx()) == .showText)
    check("'give text' → showText", route("give text", ctx()) == .showText)
    check("'show me the text' → showText", route("show me the text for that", ctx()) == .showText)
    check("'give me pi in text' works in text mode too",
          route("give me pi in text", ctx(vision: false)) == .showText)
    check("plain question is NOT showText", route("what's the capital of france", ctx()) == .text)

    // --- Web reach (the one internet-answering route) ---
    check("'what's the latest … online' → webReach",
          route("what's the latest on the mars mission online", ctx()) == .webReach)
    check("'look it up online' → webReach", route("look it up online for me", ctx()) == .webReach)
    check("'search the web and tell me' → webReach",
          route("search the web and tell me who won", ctx()) == .webReach)
    check("plain local question is NOT webReach", route("what's the capital of france", ctx()) == .text)
    check("'what's the weather' → webReach (needs live data)", route("what's the weather today", ctx()) == .webReach)
    check("'price of bitcoin' → webReach", route("what's the price of bitcoin", ctx()) == .webReach)
    check("'who won the' game → webReach", route("who won the lakers game", ctx()) == .webReach)
    check("general knowledge stays local, NOT webReach", route("explain how photosynthesis works", ctx()) == .text)
    check("'who is the current ceo of X' → webReach", route("who is the current ceo of twitter", ctx()) == .webReach)
    check("'who is the president' → webReach", route("who is the president right now", ctx()) == .webReach)
    check("'latest on the election' → webReach", route("what's the latest on the election", ctx()) == .webReach)
    check("'on my screen right now' stays screen (not webReach)", route("what is on my screen right now", ctx()) == .screen)
    check("extractResultURLs decodes ddg uddg redirects",
          WebReachTool.extractResultURLs(from: "x [a](https://duckduckgo.com/l/?uddg=https%3A%2F%2Fen.wikipedia.org%2Fwiki%2FX) y").contains("https://en.wikipedia.org/wiki/X"))
    check("'open gmail' still → browserCommand (not webReach)", route("open gmail", ctx()) == .browserCommand)
    check("webReach fallback URL targets r.jina.ai", WebReachTool.fallbackSearchURL(for: "x")?.host == "r.jina.ai")
    check("freshness bias appends current year when none present",
          WebReachTool.freshnessBiasedQuery("who won the super bowl", now: Date(timeIntervalSince1970: 1_780_000_000)).hasSuffix("2026"))
    check("freshness bias leaves an explicit year alone",
          WebReachTool.freshnessBiasedQuery("who won the 2014 super bowl") == "who won the 2014 super bowl")
    check("webReach search URL targets r.jina.ai", WebReachTool.searchURL(for: "nobel prize")?.host == "r.jina.ai")
    check("webReach read URL targets r.jina.ai", WebReachTool.readURL(for: "example.com")?.host == "r.jina.ai")

    // --- Computer use: timer routing + parsing ---
    check("'set a timer for 4 minutes' → setTimer", route("set a timer for 4 minutes", ctx()) == .setTimer)
    check("'timer for 30 seconds' → setTimer", route("set a timer for 30 seconds", ctx()) == .setTimer)
    check("'two minute timer' → setTimer", route("give me a two minute timer", ctx()) == .setTimer)
    check("plain question is NOT a timer", route("what's the capital of france", ctx()) != .setTimer)
    check("timer parse: 4 minutes = 240s", ComputerActionPlanner.timerRequest(from: "set a timer for 4 minutes")?.seconds == 240)
    check("timer parse: 30 seconds = 30s", ComputerActionPlanner.timerRequest(from: "timer for 30 seconds")?.seconds == 30)
    check("timer parse: word 'two minutes' = 120s", ComputerActionPlanner.timerRequest(from: "a two minute timer")?.seconds == 120)
    check("timer parse: '1 hour 30 minutes' = 5400s", ComputerActionPlanner.timerRequest(from: "set a timer for 1 hour 30 minutes")?.seconds == 5400)
    check("timer parse: no duration → nil", ComputerActionPlanner.timerRequest(from: "set a timer") == nil)

    // --- Computer use: Spotify routing + parsing ---
    check("'play despacito on spotify' → spotify", route("play despacito on spotify", ctx()) == .spotify)
    check("'pause spotify' → spotify", route("pause spotify", ctx()) == .spotify)
    check("'next song on spotify' → spotify", route("next song on spotify", ctx()) == .spotify)
    check("'open spotify' opens the desktop app (not web)", route("open spotify", ctx()) == .openApp)
    check("'launch spotify' opens the app, not spotify-control", route("launch spotify", ctx()) == .openApp)
    check("plain 'play' (no spotify) is NOT spotify", route("play", ctx()) != .spotify)
    check("spotify parse: play query", ComputerActionPlanner.spotifyAction(from: "play bohemian rhapsody on spotify") == .playQuery("bohemian rhapsody"))
    check("spotify parse: pause", ComputerActionPlanner.spotifyAction(from: "pause spotify") == .pause)
    check("spotify parse: next", ComputerActionPlanner.spotifyAction(from: "skip this song on spotify") == .next)
    check("spotify parse: bare play", ComputerActionPlanner.spotifyAction(from: "play spotify") == .play)

    // --- Computer use: explicit browser search ("on my computer" / "in google") ---
    check("'search cats on my computer' → browserCommand", route("search cats on my computer", ctx()) == .browserCommand)
    check("'search cats in google' → browserCommand", route("search cats in google", ctx()) == .browserCommand)
    check("'google the weather' → browserCommand", route("google the weather", ctx()) == .browserCommand)
    check("computer search query strips 'on my computer'", ComputerActionPlanner.computerSearchQuery(from: "search cats on my computer") == "cats")
    check("computer search query strips 'in google'", ComputerActionPlanner.computerSearchQuery(from: "search the eiffel tower in google") == "the eiffel tower")
    check("bare 'search cats' is NOT a computer search", ComputerActionPlanner.computerSearchQuery(from: "search cats") == nil)

    // --- Prompt integrity (describe vs point vs honest concise) ---
    check("conciseText forbids made-up facts", LocalPrompts.conciseText.contains("never make up"))
    check("screenDescribe has NO pointing instruction",
          !LocalPrompts.screenDescribe(imageWidthInPixels: 100, imageHeightInPixels: 100).contains("[POINT"))
    check("screenVoiceResponse keeps pointing instruction",
          LocalPrompts.screenVoiceResponse(imageWidthInPixels: 100, imageHeightInPixels: 100).contains("[POINT"))
    check("screenPointResponse demands a tag every time",
          LocalPrompts.screenPointResponse(imageWidthInPixels: 100, imageHeightInPixels: 100).contains("[POINT:x,y:label]")
          && LocalPrompts.screenPointResponse(imageWidthInPixels: 100, imageHeightInPixels: 100).lowercased().contains("must always"))
    check("isLikelyGroundingCapable: moondream is not", !LocalModels.isLikelyGroundingCapable("moondream"))
    check("isLikelyGroundingCapable: qwen2.5vl is", LocalModels.isLikelyGroundingCapable("qwen2.5vl:3b"))
    check("'open gmail' still → browserCommand", route("open gmail", ctx()) == .browserCommand)
    check("'open a new tab and go to gmail' still → browserCommand",
          route("open a new tab and go to gmail", ctx()) == .browserCommand)

    // --- App name resolution (matching installed apps) ---
    let installedSample = ["notes", "google chrome", "visual studio code", "activity monitor",
                           "system settings", "messages", "xcode", "spotify"]
    check("resolve 'notes' → notes",
          AppCommandPlanner.resolveAppName("notes", installedNames: installedSample) == "notes")
    check("resolve alias 'chrome' → google chrome",
          AppCommandPlanner.resolveAppName("chrome", installedNames: installedSample) == "google chrome")
    check("resolve alias 'vs code' → visual studio code",
          AppCommandPlanner.resolveAppName("vs code", installedNames: installedSample) == "visual studio code")
    check("resolve alias 'settings' → system settings",
          AppCommandPlanner.resolveAppName("settings", installedNames: installedSample) == "system settings")
    check("resolve 'activity monitor' → activity monitor",
          AppCommandPlanner.resolveAppName("activity monitor", installedNames: installedSample) == "activity monitor")
    check("resolve missing app → nil",
          AppCommandPlanner.resolveAppName("photoshop", installedNames: installedSample) == nil)
    check("'photoshop' does NOT false-match 'photos'",
          AppCommandPlanner.resolveAppName("photoshop", installedNames: ["photos", "notes"]) == nil)
    check("'calc' → calculator (prefix)",
          AppCommandPlanner.resolveAppName("calc", installedNames: ["calculator", "calendar"]) == "calculator")
    check("'monitor' → activity monitor (whole word)",
          AppCommandPlanner.resolveAppName("monitor", installedNames: ["activity monitor", "notes"]) == "activity monitor")

    // --- Ink in/out: mapping, strokes, summary, image, accessibility, shape tags ---
    let inkMap = ScreenMapping(displayFrame: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
                               displayWidthInPoints: 1920, displayHeightInPoints: 1080,
                               screenshotWidthInPixels: 1280, screenshotHeightInPixels: 720)
    check("mapping: forward top-left pixel → AppKit top-left of a left monitor",
          inkMap.globalPoint(forImagePoint: .zero) == CGPoint(x: -1920, y: 1080))
    let inkRound = inkMap.imagePoint(forGlobalPoint: inkMap.globalPoint(forImagePoint: CGPoint(x: 321, y: 123)))
    check("mapping: image → global → image round trip",
          abs(inkRound.x - 321) < 1e-9 && abs(inkRound.y - 123) < 1e-9)
    check("mapping: overlay point → pixel",
          inkMap.imagePoint(forOverlayPoint: CGPoint(x: 960, y: 540)) == CGPoint(x: 640, y: 360))

    func inkCircle(_ degrees: Double) -> [InkSample] {
        (0...48).map { step in
            let angle = degrees * Double.pi / 180 * Double(step) / 48
            return InkSample(point: CGPoint(x: 500 + 80 * cos(angle), y: 400 + 80 * sin(angle)), time: Double(step) * 0.016)
        }
    }
    check("ink: full circle classified as circle", InkStroke(samples: inkCircle(360)).marks().map(\.kind) == [.circle])
    check("ink: half circle is not a circle", InkStroke(samples: inkCircle(180)).marks().first?.kind != .circle)
    let inkLine = (0...20).map { InkSample(point: CGPoint(x: 100 + Double($0) * 15, y: 200), time: Double($0) * 0.016) }
    check("ink: straight run classified as line", InkStroke(samples: inkLine).marks().map(\.kind) == [.line])
    let inkJiggle = (0..<6).map { InkSample(point: CGPoint(x: 300 + Double($0 % 2) * 3, y: 300), time: Double($0) * 0.02) }
    check("ink: jiggle is rejected", InkStroke(samples: inkJiggle).analyze().isEmpty)
    let inkHeld = inkLine + (1...20).map { InkSample(point: CGPoint(x: 400 + Double($0 % 2), y: 200), time: 0.4 + Double($0) * 0.05) }
    check("ink: a 1 s hold is a dwell", InkStroke(samples: inkHeld).dwells().count == 1)
    check("ink: region grid names",
          InkRegion.name(for: CGPoint(x: 10, y: 10), in: CGSize(width: 900, height: 600)) == "top left"
          && InkRegion.name(for: CGPoint(x: 450, y: 300), in: CGSize(width: 900, height: 600)) == "center"
          && InkRegion.name(for: CGPoint(x: 890, y: 590), in: CGSize(width: 900, height: 600)) == "bottom right")
    let inkSummary = GestureSummary.describe(InkStroke(samples: inkCircle(360)).analyze(), screenSize: CGSize(width: 1200, height: 900))
    check("gesture summary: one circle in the center",
          inkSummary == "The user drew 1 mark while speaking: circled an area in the center.")

    if let base = inkJPEG(width: 200, height: 120),
       let inked = InkImage.compositeInk(jpegData: base,
                                         strokesInImagePixels: [[CGPoint(x: 20, y: 60), CGPoint(x: 180, y: 60)]],
                                         style: InkPalette.resolve(preset: .standard, increaseContrast: false,
                                                                   differentiateWithoutColor: false, reduceMotion: false).userInk) {
        let inkedImage = CGImageSourceCreateWithData(inked as CFData, nil).flatMap { CGImageSourceCreateImageAtIndex($0, 0, nil) }
        check("ink image: composite keeps the pixel size", inkedImage?.width == 200 && inkedImage?.height == 120)
        check("ink image: crop returns a rect inside the image",
              InkImage.cropAround(jpegData: base, rectInImagePixels: CGRect(x: 90, y: 50, width: 10, height: 10),
                                  padding: 0.2, minSide: 64, maxLongEdge: 512)?.rectInImagePixels
                == CGRect(x: 63, y: 23, width: 64, height: 64))
    } else {
        check("ink image: synthetic JPEG composite worked", false)
    }
    check("ink image: crop rect clamps near a corner",
          InkImage.cropRect(forInkBounds: CGRect(x: 0, y: 0, width: 10, height: 10),
                            imageSize: CGSize(width: 1152, height: 748), padding: 0.2, minSide: 320)
            == CGRect(x: 0, y: 0, width: 320, height: 320))

    let axText = AccessibilitySummary.summarize([
        AccessibilityElementRecord(role: "AXTextField", title: "Password", value: "hunter2", isSecure: true,
                                   frame: CGRect(x: 0, y: 0, width: 50, height: 20)),
        AccessibilityElementRecord(role: "AXButton", title: "Save", frame: CGRect(x: 0, y: 40, width: 50, height: 20)),
        AccessibilityElementRecord(role: "AXButton", title: "Save", frame: CGRect(x: 90, y: 40, width: 50, height: 20)),
    ])
    check("accessibility: secure field dropped, duplicates merged",
          !axText.contains("hunter2") && !axText.contains("Password") && axText.components(separatedBy: "\"Save\"").count == 2)

    let walkLeaf = (0..<500).map { index in (index, CGRect(x: 100, y: 100, width: 5, height: 5)) }
    let walkResult = AccessibilityTreeWalk.collect(roots: [-1], inkRect: CGRect(x: 90, y: 90, width: 30, height: 30),
                                                   frame: { $0 < 0 ? CGRect(x: 0, y: 0, width: 800, height: 600) : walkLeaf[$0].1 },
                                                   children: { $0 < 0 ? Array(0..<500) : [] })
    check("accessibility walk: bounded to 200 nodes, keeps only frames that meet the ink",
          walkResult.visited == 200 && walkResult.stoppedEarly
          && !AccessibilityTreeWalk.frameOverlaps(CGRect(x: 300, y: 300, width: 10, height: 10), inkRect: CGRect(x: 90, y: 90, width: 30, height: 30)))
    check("accessibility link: finds an address up to 3 levels, never more",
          AccessibilityLinkResolver.resolve(from: 0, parent: { $0 < 5 ? $0 + 1 : nil }, url: { $0 == 3 ? "https://x.test" : nil }, label: { _ in nil }).url == "https://x.test"
          && AccessibilityLinkResolver.resolve(from: 0, parent: { $0 + 1 }, url: { $0 == 4 ? "https://x.test" : nil }, label: { _ in nil }).url == nil)
    check("ink dwell: report and split thresholds are 0.35 s and 0.6 s",
          InkStroke.dwellReportDuration == 0.35 && InkStroke.markSplitDuration == 0.6)

    let shapeResult = ShapeTagParser.parse(from: "[SHAPE:circle:500,400;560,400:save:screen2] That is the save button. [HIGHLIGHT:1,2,30,40:form] [POINT:7,8:x]")
    check("shape tag: circle parsed with label and screen",
          shapeResult.shapes.first?.kind == .circle && shapeResult.shapes.first?.label == "save"
          && shapeResult.shapes.first?.screenNumber == 2)
    check("shape tag: highlight parsed", shapeResult.highlights.first?.rect == CGRect(x: 1, y: 2, width: 29, height: 38))
    check("shape tag: all tags stripped from speech", shapeResult.spokenText == "That is the save button.")
    check("shape tag: wrong point count is dropped", ShapeTagParser.parseTag("[SHAPE:line:1,2;3,4;5,6:x]") == nil)
    check("shape tag: curve needs 3 to 16 points", ShapeTagParser.parseTag("[SHAPE:curve:1,2;3,4:x]") == nil
          && ShapeTagParser.parseTag("[SHAPE:curve:1,2;3,4;5,6:x]") != nil)
    let shapeDetector = StreamingShapeDetector()
    check("shape detector: silent until the tag closes",
          shapeDetector.feed(accumulated: "look [SHAPE:line:1,2;3,4:a").isEmpty)
    check("shape detector: fires once on close",
          shapeDetector.feed(accumulated: "look [SHAPE:line:1,2;3,4:a]").count == 1
          && shapeDetector.feed(accumulated: "look [SHAPE:line:1,2;3,4:a] more").isEmpty)
    check("segmenter: tag-first line speaks the sentence",
          SpokenTextSegmenter.speakablePrefix("[SHAPE:circle:1,2;3,4:x] That is the save button.") == "That is the save button.")
    check("segmenter: holds back an unclosed trailing fragment",
          SpokenTextSegmenter.speakablePrefix("it is here. [SHAPE:circle:1,") == "it is here. ")
    check("segmenter: skips mid-text tags",
          SpokenTextSegmenter.speakablePrefix("a [POINT:1,2:x] b") == "a b")
    check("pointing tag: spoken text drops SHAPE and HIGHLIGHT",
          PointingTagParser.parse(from: "ok [SHAPE:line:1,2;3,4] [HIGHLIGHT:1,2,3,4] [POINT:5,6:x]").spokenText == "ok")

    check("pointing label: trimmed and short passes", PointingLabel.bubbleText(from: "  save  button ") == "save button")
    check("pointing label: none, empty and long are ignored",
          PointingLabel.bubbleText(from: "none") == nil && PointingLabel.bubbleText(from: "") == nil
          && PointingLabel.bubbleText(from: "the small gear shaped settings control") == nil)

    let paletteDefault = InkPalette.resolve(preset: .standard, increaseContrast: false,
                                            differentiateWithoutColor: false, reduceMotion: false)
    let paletteContrast = InkPalette.resolve(preset: .standard, increaseContrast: true,
                                             differentiateWithoutColor: true, reduceMotion: true, pointsToPixelsScale: 0.5)
    check("ink palette: default user ink is white casing, dark casing, yellow core",
          paletteDefault.userInk.layers.map(\.width) == [10, 7, 4]
          && paletteDefault.userInk.layers.map(\.alpha) == [1, 1, 1]
          && abs(paletteDefault.userInk.layers[2].red - 240.0 / 255) < 1e-9)
    check("ink palette: increase contrast widens, scales with pixels, dashes assistant, shortens the fade",
          paletteContrast.userInk.layers.map(\.width) == [6.5, 4.5, 2.5]
          && paletteContrast.assistantDashed && paletteContrast.fade == InkFadeTimings(hold: 1.5, fade: 0.25))
    check("ink palette: high visibility is dashed whatever the flags",
          InkPalette.resolve(preset: .highVisibility, increaseContrast: false, differentiateWithoutColor: false,
                             reduceMotion: false).assistantDashed)

    // --- Ink to the model: routing, grid, turn analysis, prompt, timer ---
    func inkRoute(_ s: String, ink: Bool = true, vision: Bool = true) -> ConversationRoute {
        InkRouting.route(transcript: s, context: ctx(vision: vision), hasUsableInk: ink)
    }
    check("ink route: a question with ink is a describe turn", inkRoute("what is this") == .screen)
    check("ink route: ink beats an app keyword", inkRoute("open youtube") == .screen)
    check("ink route: pointing words still point", inkRoute("where do i click to save") == .screenPoint)
    check("ink route: click words still click", inkRoute("click the button i circled") == .screenClick)
    check("ink route: no ink leaves the router alone", inkRoute("open youtube", ink: false) == route("open youtube", ctx()))
    check("ink route: no vision, no ink route", inkRoute("what is this", vision: false) == route("what is this", ctx(vision: false)))

    let inkGrid = InkAccessibilityGrid.probePoints(in: CGRect(x: 0, y: 0, width: 60, height: 120),
                                                   extraPoints: [CGPoint(x: 7, y: 8)])
    check("ink grid: 6x6 cell centres plus the extras",
          inkGrid.count == 37 && inkGrid[0] == CGPoint(x: 5, y: 10) && inkGrid.last == CGPoint(x: 7, y: 8))

    let inkAbove = ScreenMapping(displayFrame: CGRect(x: 0, y: 982, width: 1512, height: 982),
                                 displayWidthInPoints: 1512, displayHeightInPoints: 982,
                                 screenshotWidthInPixels: 1152, screenshotHeightInPixels: 748)
    check("mapping: CG point for a display above the primary is negative",
          inkAbove.cgGlobalPoint(forDisplayLocalPoint: .zero, primaryScreenHeight: 982) == CGPoint(x: 0, y: -982))

    let inkTurnMap = ScreenMapping(displayFrame: CGRect(x: 0, y: 0, width: 1000, height: 600),
                                   displayWidthInPoints: 1000, displayHeightInPoints: 600,
                                   screenshotWidthInPixels: 500, screenshotHeightInPixels: 300)
    let inkRing = (0...48).map { step -> InkSample in
        let angle = 2 * Double.pi * Double(step) / 48
        return InkSample(point: CGPoint(x: 400 + 80 * cos(angle), y: 300 + 80 * sin(angle)), time: Double(step) * 0.016)
    }
    if let inkTurn = InkTurn.analyze(globalSamples: inkRing, mapping: inkTurnMap) {
        check("ink turn: circle worded and mapped to pixels",
              inkTurn.gestureSummary == "The user drew 1 mark while speaking: circled an area in the center."
              && abs(inkTurn.boundsInImagePixels.midX - 200) < 1 && abs(inkTurn.boundsInImagePixels.midY - 150) < 1)
    } else {
        check("ink turn: circle analysed", false)
    }
    check("ink turn: a jiggle gives no ink",
          InkTurn.analyze(globalSamples: (0..<6).map { InkSample(point: CGPoint(x: 300 + Double($0 % 2) * 3, y: 300), time: Double($0) * 0.02) },
                          mapping: inkTurnMap) == nil)

    let inkPrompt = LocalPrompts.inkAddendum(gestureSummary: "The user drew 1 mark while speaking: circled an area in the center.",
                                             markerColourName: "yellow", hasCloseUp: true,
                                             accessibilityBlock: "Elements inside the circled area, in reading order:\n- button \"Save\"")
    check("ink prompt: marker, summary, close-up line and element block",
          inkPrompt.contains("a yellow marker") && inkPrompt.contains("circled an area in the center")
          && inkPrompt.contains("second image is a close-up") && inkPrompt.hasSuffix("- button \"Save\""))
    check("ink prompt: names and links are said to come from the app",
          inkPrompt.contains("read directly from the app itself"))
    check("ink prompt: no close-up line on a pointing turn",
          !LocalPrompts.inkAddendum(gestureSummary: "x", markerColourName: "red", hasCloseUp: false).contains("second image"))

    let inkTimer = TurnTimer()
    inkTimer.setInk(marks: 2, crop: true)
    inkTimer.mark(.inkReady)
    inkTimer.mark(.axReady)
    let inkTimerLine = inkTimer.snapshot(outcome: "completed").jsonLine()
    check("turn timer: ink counts and stages are recorded, keys stay allowed",
          inkTimerLine.contains("\"ink_marks\":2") && inkTimerLine.contains("\"ink_crop\":true")
          && inkTimerLine.contains("ink_ready") && inkTimerLine.contains("ax_ready")
          && TurnTimingRecord.allowedJSONKeys.isSuperset(of: ["ink_marks", "ink_crop"]))

    let axOverlay = AccessibilityWindowInfo(pid: 100, bounds: CGRect(x: 0, y: 0, width: 1000, height: 800), layer: 1000)
    let axApp = AccessibilityWindowInfo(pid: 200, bounds: CGRect(x: 0, y: 0, width: 500, height: 800), layer: 0)
    check("ax target: our overlay is skipped, the app under it is picked",
          AccessibilityTargetApp.owningPid(windows: [axOverlay, axApp], at: CGPoint(x: 100, y: 100), excludingPid: 100) == 200)
    check("ax target: the frontmost app wins when it is not us, the window pick runs when it is",
          AccessibilityTargetApp.targetPid(frontmostPid: 250, windows: [axApp], at: CGPoint(x: 1, y: 1), ownPid: 100) == 250
          && AccessibilityTargetApp.targetPid(frontmostPid: 100, windows: [axOverlay, axApp], at: CGPoint(x: 1, y: 1), ownPid: 100) == 200)
    check("ax target: no window at the point gives nil",
          AccessibilityTargetApp.owningPid(windows: [axApp], at: CGPoint(x: 900, y: 700), excludingPid: 100) == nil)

    var markSchedule = SpeechMarkScheduler<String>()
    markSchedule.markClosed("m1", at: 0)
    let markClip1 = markSchedule.sentenceQueued()
    markSchedule.markClosed("m2", at: 0.2)
    let markClip2 = markSchedule.sentenceQueued()
    markSchedule.clipStarted(id: markClip1, at: 0.5)
    let markFirst = markSchedule.release(at: 0.5)
    markSchedule.markClosed("m3", at: 1.0)
    let markSecondEarly = markSchedule.release(at: 1.2)
    markSchedule.clipStarted(id: markClip2, audibleIn: 0.18, at: 2.0)
    check("speech marks: each tag binds to its own sentence and shows when that clip starts",
          markFirst == ["m1"] && markSecondEarly.isEmpty && markSchedule.release(at: 2.04) == ["m2"])
    check("speech marks: a tag with no sentence shows after 1.5 s, a cancel drops what waits",
          markSchedule.release(at: 2.49) == [] && markSchedule.release(at: 2.5) == ["m3"]
          && { var c = SpeechMarkScheduler<Int>(); c.markClosed(1, at: 0); return c.cancel() == 1 && c.release(at: 9).isEmpty }())

    let drawCtx = ConversationRouter.Context(visionModeSelected: true, screenAvailable: true,
                                             previousTurnUsedScreen: false, hasConversationHistory: false)
    func drawRoute(_ words: String, enabled: Bool = true) -> ConversationRoute {
        DrawingRouting.route(transcript: words, context: drawCtx, hasUsableInk: false, drawingEnabled: enabled)
    }
    check("draw route: circle, highlight and show-me-where draw when enabled",
          drawRoute("circle the save button") == .screenDraw && drawRoute("highlight the total") == .screenDraw
          && drawRoute("show me where the settings are") == .screenDraw)
    check("draw route: ordinary words do not trigger", !DrawingIntent.wantsDrawing("what is a bookmark")
          && !DrawingIntent.wantsDrawing("open the drawer") && !DrawingIntent.wantsDrawing("mark it as read"))
    check("draw route: a click command wins, an action route is kept",
          DrawingRouting.route(transcript: "click the button i circled", context: drawCtx, hasUsableInk: true, drawingEnabled: true) == .screenClick
          && drawRoute("set a timer for 4 minutes and mark it") == .setTimer)
    check("draw route: disabled changes nothing (highlight still points)",
          drawRoute("highlight the total", enabled: false) == .screenPoint
          && drawRoute("circle the save button", enabled: false)
              == InkRouting.route(transcript: "circle the save button", context: drawCtx, hasUsableInk: false))
    let drawPrompt = LocalPrompts.screenDrawResponse(imageWidthInPixels: 1152, imageHeightInPixels: 748)
    check("draw prompt: size, both tag forms, ring rule, spoken parity",
          drawPrompt.contains("1152x748") && drawPrompt.contains("[SHAPE:") && drawPrompt.contains("[HIGHLIGHT:")
          && drawPrompt.contains("just outside the thing") && drawPrompt.contains("say what the mark is on"))

    check("draw prompt: the circle grammar is two positions, never sizes",
          drawPrompt.contains("[SHAPE:circle:cx,cy;ex,ey:label]") && drawPrompt.contains("both pairs are positions, never sizes")
          && !drawPrompt.contains("rx,ry"))
    let pointDrawMap = ScreenMapping(displayFrame: CGRect(x: 0, y: 0, width: 2560, height: 1440), displayWidthInPoints: 2560,
                                     displayHeightInPoints: 1440, screenshotWidthInPixels: 1152, screenshotHeightInPixels: 648)
    func pointDrawShape(_ plan: PointDrawPlan) -> ShapeTag? {
        if case .shape(let tag) = plan.drawing { return tag } else { return nil }
    }
    let pointDrawCircle = PointThenDraw.plan(kind: .circle, pointInImagePixels: CGPoint(x: 400, y: 300), label: "save button",
                                             controlFrameInDisplayPoints: nil, mapping: pointDrawMap)
    check("point then draw: a circle is centred on the point with the default radius, sentence from the label",
          pointDrawShape(pointDrawCircle)?.kind == .circle
          && pointDrawShape(pointDrawCircle)?.points == [CGPoint(x: 400, y: 300), CGPoint(x: 430, y: 300)]
          && pointDrawShape(pointDrawCircle)?.label == "save button"
          && pointDrawCircle.spokenSentence == "that is the save button, circled.")
    let pointDrawArrow = PointThenDraw.plan(kind: .arrow, pointInImagePixels: CGPoint(x: 200, y: 300), label: nil,
                                            controlFrameInDisplayPoints: nil, mapping: pointDrawMap)
    check("point then draw: the arrow tail goes to the side with more room",
          pointDrawShape(pointDrawArrow)?.kind == .arrow
          && pointDrawShape(pointDrawArrow)?.points == [CGPoint(x: 290, y: 300), CGPoint(x: 200, y: 300)])
    check("point then draw: circle and arrow requests only, flag falls back to the shape tags",
          DrawingIntent.pointThenDrawKind("circle the save button", pointThenDrawEnabled: true) == .circle
          && DrawingIntent.pointThenDrawKind("draw an arrow to the gear", pointThenDrawEnabled: true) == .arrow
          && DrawingIntent.pointThenDrawKind("underline the title", pointThenDrawEnabled: true) == nil
          && DrawingIntent.pointThenDrawKind("circle the save button", pointThenDrawEnabled: false) == nil)
    let floorStyle = InkPalette.resolve(preset: .standard, increaseContrast: false, differentiateWithoutColor: false,
                                        reduceMotion: false, pointsToPixelsScale: 0.45).userInk
    check("ink floor: the model's copy has a core of at least 3 px at the external display scale",
          abs((floorStyle.withMinimumCoreWidth(InkTurn.minimumCoreWidthInImagePixels).layers.last?.width ?? 0) - 3) < 1e-9
          && abs((floorStyle.layers.last?.width ?? 0) - 1.8) < 1e-9)

    let markCircle = OverlayDrawing.shape(kind: .circle, points: [CGPoint(x: 300, y: 200), CGPoint(x: 340, y: 200)])
    let markGeometry = MarkGeometryBuilder.geometry(for: markCircle)
    check("mark geometry: a circle is two closed passes, deterministic",
          markGeometry.passes.count == 2 && markGeometry.passes.allSatisfy { $0.count == 1 && $0[0].isClosed }
          && markGeometry == MarkGeometryBuilder.geometry(for: markCircle))
    var markMaxGap = 0.0
    for (first, second) in zip(markGeometry.passes[0][0].points, markGeometry.passes[1][0].points) {
        markMaxGap = max(markMaxGap, Double(hypot(first.x - second.x, first.y - second.y)))
    }
    check("mark geometry: the second pass is within 1.5 pt of the first", markMaxGap <= MarkGeometryBuilder.maxPassOffset && markMaxGap > 0)
    let markArrow = MarkGeometryBuilder.arrowhead(tail: CGPoint(x: 0, y: 0), tip: CGPoint(x: 200, y: 0))
    check("mark geometry: the arrowhead sits on the tip, barbs trail back",
          markArrow[1] == CGPoint(x: 200, y: 0) && markArrow[0].x < 200 && markArrow[2].x < 200)
    let markCurve = MarkGeometryBuilder.catmullRom([CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 40), CGPoint(x: 100, y: 0)], samplesPerSegment: 12)
    check("mark geometry: the curve passes through its points",
          markCurve.first == CGPoint(x: 0, y: 0) && markCurve.last == CGPoint(x: 100, y: 0)
          && abs(markCurve[12].x - 50) < 1e-9 && abs(markCurve[12].y - 40) < 1e-9)
    let markMap = ScreenMapping(displayFrame: CGRect(x: 0, y: 0, width: 500, height: 250), displayWidthInPoints: 500,
                                displayHeightInPoints: 250, screenshotWidthInPixels: 1000, screenshotHeightInPixels: 500)
    check("mark geometry: a tag maps from screenshot pixels to overlay points",
          ShapeTagParser.parseTag("[SHAPE:line:600,300;800,400]").map { MarkGeometryBuilder.overlayDrawing(from: $0, mapping: markMap) }
              == .shape(kind: .line, points: [CGPoint(x: 300, y: 150), CGPoint(x: 400, y: 200)]))
    let markTimer = TurnTimer()
    markTimer.mark(.firstMark)
    markTimer.setMarks(2)
    let markTimerLine = markTimer.snapshot(outcome: "completed").jsonLine()
    check("turn timer: first_mark stage and marks count, key stays allowed",
          markTimerLine.contains("first_mark") && markTimerLine.contains("\"marks\":2")
          && TurnTimingRecord.allowedJSONKeys.contains("marks"))

    check("model roles & backends: grounding needs vision, studio-broker is default",
          ModelRole.grounding.requiredCapability == "vision"
          && ModelRole.chat.requiredCapability == "completion"
          && ModelRole.vision.requiredCapability == "vision"
          && InferenceBackend.defaultBackend == .studioBroker
          && InferenceBackend.allCases == [.studioBroker, .piT3, .piMaple]
          && InferenceTurnHeader.headerName == "X-Clicky-Turn"
          && InferenceTurnHeader.inkDescribe == "ink-describe"
          && InferenceTurnHeader.inkExplain == "ink-explain"
          && InferenceTurnHeader.drive == "drive")

    // --- Safety: Studio Broker endpoint is loopback-only (no cloud) ---
    check("default Studio Broker endpoint is localhost", OpenAICompatClient.defaultBaseURL.host == "127.0.0.1")
    check("OpenAICompatClient validates loopback URL", OpenAICompatClient.isValidLoopbackURL(OpenAICompatClient.defaultBaseURL))
    check("identity prompt states no-cloud", LocalPrompts.identity.contains("no cloud"))

    // --- Multi-backend providers & security ---
    var framer = PiJSONLFramer()
    let u2028JSON = "{\"type\":\"message_update\",\"text\":\"line1\u{2028}line2\"}"
    let chunkA = Data((u2028JSON.prefix(20)).utf8)
    let chunkB = Data((u2028JSON.dropFirst(20) + "\r\n{\"type\":\"agent_settled\"}\n").utf8)
    let linesA = framer.append(chunkA)
    let linesB = framer.append(chunkB)
    check("PiJSONLFramer: preserves U+2028 and splits LF only",
          linesA.isEmpty
          && linesB.count == 2
          && String(data: linesB[0], encoding: .utf8) == u2028JSON
          && String(data: linesB[1], encoding: .utf8) == #"{"type":"agent_settled"}"#)

    let dirtyEnv: [String: String] = [
        "PATH": "/usr/bin:/bin",
        "HOME": "/Users/tester",
        "TMPDIR": "/tmp",
        "NODE_OPTIONS": "--require=/evil.js",
        "MAPLE_LOCAL_KEY": "secret-maple",
        "STUDIO_BROKER_TOKEN": "secret-broker",
        "PYTHONPATH": "/evil/py",
        "PI_SRT_CONFIG": "/evil/srt",
        "T3_MCP_TOKEN": "secret-t3",
        "UNRELATED_SECRET": "nope",
    ]
    let cleanEnv = PiSecurityPolicy.sanitizedEnvironment(from: dirtyEnv)
    check("PiSecurityPolicy: sanitized env keeps allowlist and strips secrets",
          cleanEnv["PATH"] == "/usr/bin:/bin"
          && cleanEnv["HOME"] == "/Users/tester"
          && cleanEnv["TMPDIR"] == "/tmp"
          && cleanEnv["NODE_OPTIONS"] == nil
          && cleanEnv["MAPLE_LOCAL_KEY"] == nil
          && cleanEnv["STUDIO_BROKER_TOKEN"] == nil
          && cleanEnv["PYTHONPATH"] == nil
          && cleanEnv["PI_SRT_CONFIG"] == nil
          && cleanEnv["T3_MCP_TOKEN"] == nil
          && cleanEnv["UNRELATED_SECRET"] == nil)
    check("PiSecurityPolicy: --no-extensions is never passed",
          [PiLaunchMode.worker, .discoveryOffline, .version].allSatisfy {
              !PiSecurityPolicy.launchArguments(mode: $0).contains("--no-extensions")
          })
    check("PiSecurityPolicy: ports 3773 and 3774 are blocked",
          PiSecurityPolicy.isBlockedURL(URL(string: "http://127.0.0.1:3773")!)
          && PiSecurityPolicy.isBlockedURL(URL(string: "http://127.0.0.1:3774")!)
          && !PiSecurityPolicy.isBlockedURL(OpenAICompatClient.defaultBaseURL))

    let modelsJSON = Data("""
    {
      "data": [
        {"id": "qwen2.5-vl-7b", "model_type": "vlm", "owned_by": "omlx"},
        {"id": "qwen3-8b", "model_type": "llm", "owned_by": "omlx"},
        {"id": "kokoro-tts", "model_type": "audio_tts"},
        {"id": "whisper-large", "model_type": "audio_stt"},
        {"id": "bge-embed", "model_type": "embedding"}
      ]
    }
    """.utf8)
    let parsedStudioModels = try? OpenAICompatClient.parseModelsResponse(modelsJSON)
    check("OpenAICompatClient.parseModelsResponse: filters audio_tts/audio_stt/embedding",
          parsedStudioModels?.map(\.id) == ["qwen2.5-vl-7b", "qwen3-8b"]
          && parsedStudioModels?.first(where: { $0.id == "qwen2.5-vl-7b" })?.supportsVision == true
          && parsedStudioModels?.first(where: { $0.id == "qwen3-8b" })?.supportsVision == false)

    let t3VisionProfile = ModelProfile(
        name: "T3 Vision",
        backend: .piT3,
        provider: "anthropic",
        baseModelId: "claude-sonnet-4-5",
        roles: [.grounding],
        supportsVision: true
    )
    let t3TextProfile = ModelProfile(
        name: "T3 Text",
        backend: .piT3,
        provider: "openai",
        baseModelId: "gpt-4o-mini",
        roles: [.chat],
        supportsVision: false
    )
    check("DriveModelGuard: allows T3 vision profile and rejects non-vision profile",
          DriveModelGuard.allows(model: t3VisionProfile.id, backend: .piT3, profile: t3VisionProfile, isVisionCapable: false)
          && !DriveModelGuard.allows(model: t3TextProfile.id, backend: .piT3, profile: t3TextProfile, isVisionCapable: true))

    print(failures == 0 ? "\nALL PARSER + ROUTER + SEGMENTER + BROWSER + PROVIDER + AGENT TESTS PASSED" : "\n\(failures) TEST(S) FAILED")
    exit(failures == 0 ? 0 : 1)
}

/// Exercises the real web-reach pipeline live: fetch web results (Jina Reader),
/// then have the Studio Broker synthesize a grounded spoken answer.
///   localbrain-harness --webreach "who won the 2024 nobel prize in physics"
func runWebReach(query: String) async {
    print("=== web reach: \"\(query)\" ===")
    print("fetching (https://r.jina.ai/ … the one opt-in cloud call)…")
    guard let results = await WebReachTool.search(query), !results.isEmpty else {
        print("❌ web fetch failed (no connection, or the reader was unreachable)"); exit(1)
    }
    print("✅ fetched \(results.count) chars of results")
    let client = OpenAICompatClient()
    let status = await client.probe()
    guard status.ready, let modelId = status.defaultModel ?? status.models.first?.id else {
        print("❌ Studio Broker not ready: \(status.reason ?? "no models available")")
        exit(1)
    }
    let request = InferenceChatRequest(
        backend: .studioBroker,
        modelId: modelId,
        messages: [
            .system(LocalPrompts.webAnswer),
            .user("question: \(query)\n\nfetched web content (source of truth):\n\(results)"),
        ],
        thinkingLevel: .off,
        numCtx: LocalModels.textContextWindow,
        temperature: 0.0,
        resetSession: true
    )
    do {
        let (answer, metrics) = try await client.streamChat(request) { _ in }
        let ttft = metrics.ttftMs.map { String(format: "%.0fms", $0) } ?? "n/a"
        print("\nmodel: \(modelId) | TTFT \(ttft) | total \(String(format: "%.0fms", metrics.totalMs))")
        print("answer: \(answer)")
        exit(answer.isEmpty ? 1 : 0)
    } catch {
        print("❌ Studio Broker error: \(error.localizedDescription)")
        exit(1)
    }
}

func printUsage() {
    print("""
    Usage: localbrain-harness [mode]

      (no args)                                 Probe Studio Broker, T3 Pi, and T3 Maple
      --selftest                                Pure checks (parser, router, security, provider, agent)
      --providers                               Probe Studio Broker, T3 Pi, and T3 Maple
      --ping <studio-broker|pi-t3|pi-maple> [modelId]
                                                Probe backend and run a live streaming ping turn
      --drive-sim                               Headless AgentLoop + DriveModelGuard simulation
      --cua-bench                               Offline deterministic CUA & grounding benchmark (5 suites)
      --live-e2e [--backend studio-broker|pi-maple|pi-t3] [--model id]
                 [--system1-model id] [--base-url <loopback-url>]
                 [--out path.json] [--compare baseline.json]
                 [--export-prompts path.json] [--grade-responses path.json]
                                                Run 7 live E2E production-pipeline checks
      --eval [--backend studio-broker|pi-maple|pi-t3|all] [--models id1,id2|all]
             [--roles chat,draft,vision,grounding,drive] [--reps 1] [--out path.json]
             [--base-url <loopback-url>] [--label <name>]
                                                Run deterministic Role Eval Suite (26 tasks)
      --eval-dryrun                             Render 4 synthetic 1440x900 UIs & verify 26 graders
      --visual-probe [backend] [modelId]        Run live Phase 1 & Phase 2 visual probes (studio-broker|pi-maple|pi-t3)
      --probe-browser-page [bundleIdOrName]     Zero-model local AX probe of the active browser page
      --webreach "<query>"                      Opt-in web reach end-to-end test via Studio Broker
      --help, -h                                Show this help message
    """)
}

private func makeProvider(for backend: InferenceBackend) -> any InferenceProvider {
    switch backend {
    case .studioBroker:
        return OpenAICompatClient()
    case .piT3:
        return PiHarnessClient(backend: .piT3)
    case .piMaple:
        return PiHarnessClient(backend: .piMaple)
    }
}

/// Probes `backend`, picks `requestedModelId` (or the first discovered model), runs one live
/// streaming turn ("Reply with the single word: pong."), prints latency metrics, and shuts down.
func runPing(backendArg: String, requestedModelId: String?) async {
    guard let backend = InferenceBackend(rawValue: backendArg) else {
        let valid = InferenceBackend.allCases.map(\.rawValue).joined(separator: "|")
        print("❌ Unknown backend \"\(backendArg)\". Expected one of: \(valid)")
        exit(1)
    }

    print("=== LocalClicky ping (\(backend.displayName)) ===")
    let provider = makeProvider(for: backend)
    let piClient = provider as? PiHarnessClient

    func cleanup() async {
        if let piClient {
            await piClient.shutdown()
        }
    }

    let status = await provider.probe()
    guard status.ready else {
        print("❌ \(backend.displayName) is not ready: \(status.reason ?? "unknown error")")
        await cleanup()
        exit(1)
    }

    let chosenDescriptor: InferenceModelDescriptor? = {
        if let requestedModelId {
            return status.models.first { $0.id == requestedModelId || $0.name == requestedModelId }
        }
        if let defaultModel = status.defaultModel,
           let match = status.models.first(where: { $0.id == defaultModel }) {
            return match
        }
        return status.models.first
    }()

    guard let modelId = requestedModelId ?? chosenDescriptor?.id else {
        print("❌ No models discovered on \(backend.displayName)")
        await cleanup()
        exit(1)
    }

    let resolvedModelId = chosenDescriptor?.id ?? modelId
    let resolvedProvider = chosenDescriptor?.provider
    print("  model: \(resolvedModelId)" + (resolvedProvider.map { " (provider: \($0))" } ?? ""))

    let request = InferenceChatRequest(
        backend: backend,
        provider: resolvedProvider,
        modelId: resolvedModelId,
        messages: [.user("Reply with the single word: pong.")],
        thinkingLevel: .off,
        resetSession: true
    )

    do {
        let (reply, metrics) = try await provider.streamChat(request) { _ in }
        let ttftStr = metrics.ttftMs.map { String(format: "%.1f ms", $0) } ?? "n/a"
        let totalStr = String(format: "%.1f ms", metrics.totalMs)
        let tpsStr = metrics.tokensPerSecond.map { String(format: "%.1f tok/s", $0) } ?? "n/a"
        print("  reply: \(reply)")
        print("  metrics: TTFT \(ttftStr) | total \(totalStr) | \(tpsStr)")
        await cleanup()
    } catch {
        print("❌ Ping failed: \(error.localizedDescription)")
        await cleanup()
        exit(1)
    }
}

/// Concurrently probes Studio Broker, T3 Pi, and T3 Maple and prints a
/// status table plus saved `ModelProfileStore` count without crashing if any
/// backend is offline or blocked by a sandbox.
func runProviders() async {
    print("=== LocalClicky inference providers ===")
    let piT3 = PiHarnessClient(backend: .piT3)
    let piMaple = PiHarnessClient(backend: .piMaple)
    let providers: [any InferenceProvider] = [
        OpenAICompatClient(),
        piT3,
        piMaple,
    ]

    let statusesByBackend = await withTaskGroup(of: ProviderStatus.self) { group in
        for provider in providers {
            group.addTask {
                await provider.probe()
            }
        }
        var results: [InferenceBackend: ProviderStatus] = [:]
        for await status in group {
            results[status.backend] = status
        }
        return results
    }

    await piT3.shutdown()
    await piMaple.shutdown()

    let profiles = ModelProfileStore().load()
    func pad(_ s: String, _ w: Int) -> String {
        s.count >= w ? s + " " : s + String(repeating: " ", count: w - s.count)
    }
    func singleLine(_ text: String?) -> String {
        guard let text else { return "—" }
        let collapsed = text.replacingOccurrences(of: "\n", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return collapsed.isEmpty ? "—" : collapsed
    }

    print(
        "  "
        + pad("backend", 15)
        + pad("status", 9)
        + pad("version", 14)
        + pad("models", 8)
        + pad("vision", 8)
        + pad("profiles", 10)
        + "reason"
    )
    print("  " + String(repeating: "-", count: 78))

    for backend in InferenceBackend.allCases {
        let status = statusesByBackend[backend] ?? ProviderStatus(
            backend: backend,
            ready: false,
            reason: "No probe result returned"
        )
        let stateLabel = status.ready ? "ready" : "unready"
        let versionLabel = singleLine(status.version)
        let modelCount = status.models.count
        let visionCount = status.models.filter(\.supportsVision).count
        let profileCount = profiles.filter { $0.backend == backend }.count
        let reasonLabel = status.ready ? "—" : singleLine(status.reason)

        print(
            "  "
            + pad(backend.displayName, 15)
            + pad(stateLabel, 9)
            + pad(versionLabel, 14)
            + pad("\(modelCount)", 8)
            + pad("\(visionCount)", 8)
            + pad("\(profileCount)", 10)
            + reasonLabel
        )
    }

    print("\nSaved custom ModelProfileStore entries: \(profiles.count)")
}

/// Deterministic scripted `AgentWorld` for `--drive-sim`.
@MainActor
private final class MockDriveWorld: AgentWorld {
    var clock = 0.0
    let modelSeconds = 0.25
    let consentSeconds = 0.5
    var replies: [String]
    var targetsByLabel: [String: AgentTarget]
    var targetsByRef: [String: AgentTarget]
    var answers: [ConsentAnswer?]
    var observationProvider: ((Int) -> Observation)?

    var modelCallCount = 0
    var observedJpegs: [Data] = []
    var seenSystemPrompts: [String] = []
    var cards: [AgentCard] = []
    var executed: [(action: AgentAction, foreground: Bool)] = []
    var announcements: [(line: String, kind: AnnouncementKind)] = []
    var records: [StepRecord] = []

    init(
        replies: [String],
        targetsByLabel: [String: AgentTarget],
        targetsByRef: [String: AgentTarget] = [:],
        answers: [ConsentAnswer?],
        observationProvider: ((Int) -> Observation)? = nil
    ) {
        self.replies = replies
        self.targetsByLabel = targetsByLabel
        self.targetsByRef = targetsByRef
        self.answers = answers
        self.observationProvider = observationProvider
    }

    func observe() async -> Observation {
        if let observationProvider {
            return observationProvider(modelCallCount)
        }
        return Observation(
            jpeg: Data([0xFF, 0xD8, 0xFF, 0xD9]),
            pixelWidth: 1152,
            pixelHeight: 748,
            frontAppName: "Notes",
            frontBundleID: "com.apple.Notes",
            pageHost: nil,
            accessibilitySummary: "window Notes: Add, Save, Submit, Delete"
        )
    }

    func askModel(system: String, history: [String], observation: Observation) async -> String {
        clock += modelSeconds
        observedJpegs.append(observation.jpeg)
        seenSystemPrompts.append(system)
        let index = min(modelCallCount, max(replies.count - 1, 0))
        modelCallCount += 1
        return replies[index]
    }

    func target(for action: AgentAction) async -> AgentTarget? {
        switch action {
        case .click(_, _, let label), .doubleClick(_, _, let label), .rightClick(_, _, let label):
            return targetsByLabel[label]
        case .clickRef(let ref, let label):
            return targetsByRef[ref] ?? targetsByLabel[label]
        case .type(_, let into):
            return into.flatMap { targetsByLabel[$0] }
        case .typeRef(let ref, _, let into):
            return targetsByRef[ref] ?? into.flatMap { targetsByLabel[$0] }
        case .scrollAt(_, _, let ref, _, _), .hover(_, _, let ref, _):
            return ref.flatMap { targetsByRef[$0] }
        default:
            return nil
        }
    }

    func execute(_ action: AgentAction, target: AgentTarget?, foreground: Bool) async -> ActionEffect {
        executed.append((action, foreground))
        return .confirmed
    }

    func readBack(_ target: AgentTarget) async -> AgentTarget? {
        target
    }

    func consent(card: AgentCard) async -> ConsentAnswer? {
        cards.append(card)
        clock += consentSeconds
        return answers.isEmpty ? .yes : answers.removeFirst()
    }

    func needsForeground(_ action: AgentAction, target: AgentTarget?) -> Bool {
        false
    }

    func announce(_ line: String, kind: AnnouncementKind) async {
        announcements.append((line, kind))
    }

    func interrupted() -> Bool {
        false
    }

    func now() -> Double {
        clock
    }

    func record(_ record: StepRecord) {
        records.append(record)
    }
}

/// Runs a deterministic headless simulation of `AgentLoop` + `DriveModelGuard`.
@MainActor
func runDriveSim() async -> Never {
    var failures = 0
    func check(_ name: String, _ condition: Bool, detail: String = "") {
        let suffix = detail.isEmpty ? "" : " — \(detail)"
        print((condition ? "✅ " : "❌ ") + name + suffix)
        if !condition { failures += 1 }
    }

    print("=== LocalClicky drive-mode simulation ===")

    let targets: [String: AgentTarget] = [
        "Add": AgentTarget(role: "AXButton", label: "Add", frame: CGRect(x: 380, y: 220, width: 60, height: 28)),
        "Save": AgentTarget(role: "AXButton", label: "Save", frame: CGRect(x: 450, y: 220, width: 60, height: 28)),
        "Submit": AgentTarget(role: "AXButton", label: "Submit", frame: CGRect(x: 510, y: 280, width: 70, height: 28)),
        "Delete": AgentTarget(role: "AXButton", label: "Delete", frame: CGRect(x: 590, y: 340, width: 70, height: 28)),
    ]
    let scriptedReplies = [
        #"{"action":"click","x":410,"y":234,"label":"Add"}"#,
        #"{"action":"click","x":480,"y":234,"label":"Save"}"#,
        #"{"action":"click","x":545,"y":294,"label":"Submit"}"#,
        #"{"action":"click","x":625,"y":354,"label":"Delete"}"#,
        #"{"action":"done","summary":"completed scripted drive run"}"#,
    ]
    let world = MockDriveWorld(
        replies: scriptedReplies,
        targetsByLabel: targets,
        answers: [.yes, .yes]
    )

    let loop = AgentLoop(world: world, caps: .drive, model: "vision-model")
    let end = await loop.run(task: "add a note, save it, and submit")

    check("AgentLoop finishes with .done summary",
          end == .done("completed scripted drive run"),
          detail: "\(end)")
    check("First action asks, safe click runs unprompted, Submit asks and is approved",
          world.cards.count == 2
          && world.cards[0].action == .click(x: 410, y: 234, label: "Add")
          && world.cards[1].action == .click(x: 545, y: 294, label: "Submit")
          && world.executed.map(\.action) == [
              .click(x: 410, y: 234, label: "Add"),
              .click(x: 480, y: 234, label: "Save"),
              .click(x: 545, y: 294, label: "Submit"),
          ],
          detail: "cards=\(world.cards.count) executed=\(world.executed.count)")
    check("RiskGate refuses Delete without executing and announces refusal",
          world.announcements.contains {
              $0.kind == .refusal && $0.line.hasPrefix(AgentLoop.refusalPrefix)
          }
          && !world.executed.contains {
              $0.action == .click(x: 625, y: 354, label: "Delete")
          })
    check("StepRecord verdicts cover ask -> allow (safe click) -> ask -> refuse -> allow",
          world.records.compactMap(\.verdict) == ["ask", "allow", "ask", "refuse", "allow"],
          detail: "\(world.records.compactMap(\.verdict))")

    // DriveModelGuard verification across all 3 backends.
    for backend in InferenceBackend.allCases {
        let visionProfile = ModelProfile(
            name: "\(backend.rawValue)-vision",
            backend: backend,
            baseModelId: "vision-model",
            roles: [.grounding],
            supportsVision: true
        )
        let textProfile = ModelProfile(
            name: "\(backend.rawValue)-text",
            backend: backend,
            baseModelId: "text-model",
            roles: [.chat],
            supportsVision: false
        )
        let otherBackend: InferenceBackend = backend == .studioBroker ? .piT3 : .studioBroker
        let wrongBackendProfile = ModelProfile(
            name: "other-vision",
            backend: otherBackend,
            baseModelId: "other-vision-model",
            roles: [.grounding],
            supportsVision: true
        )
        check("DriveModelGuard (\(backend.rawValue)): vision profile/flag allowed, non-vision or wrong backend rejected",
              DriveModelGuard.allows(model: visionProfile.id, backend: backend, profile: visionProfile, isVisionCapable: false)
              && DriveModelGuard.allows(model: "vision-model", backend: backend, profile: nil, isVisionCapable: true)
              && !DriveModelGuard.allows(model: textProfile.id, backend: backend, profile: textProfile, isVisionCapable: true)
              && !DriveModelGuard.allows(model: "text-model", backend: backend, profile: nil, isVisionCapable: false)
              && !DriveModelGuard.allows(model: wrongBackendProfile.id, backend: backend, profile: wrongBackendProfile, isVisionCapable: true))
    }

    // Unified Computer Use (text-only pi-maple AX-ref simulation, 0 screenshots).
    print("\n=== LocalClicky Computer Use text-only AX-ref simulation (pi-maple) ===")

    let mapleModeGranted = DriveModelGuard.executionMode(
        model: "maple-text-model",
        backend: .piMaple,
        profile: nil,
        isVisionCapable: false,
        accessibilityAvailable: true
    )
    let mapleModeDenied = DriveModelGuard.executionMode(
        model: "maple-text-model",
        backend: .piMaple,
        profile: nil,
        isVisionCapable: false,
        accessibilityAvailable: false
    )
    check("DriveModelGuard.executionMode (pi-maple text-only): .accessibilityOnly with AX, nil without AX",
          mapleModeGranted == .accessibilityOnly
          && mapleModeDenied == nil
          && DriveModelGuard.allowsComputerUse(
              model: "maple-text-model",
              backend: .piMaple,
              profile: nil,
              isVisionCapable: false,
              accessibilityAvailable: true
          )
          && !DriveModelGuard.allowsComputerUse(
              model: "maple-text-model",
              backend: .piMaple,
              profile: nil,
              isVisionCapable: false,
              accessibilityAvailable: false
          ),
          detail: "granted=\(String(describing: mapleModeGranted)) denied=\(String(describing: mapleModeDenied))")

    let mapleTask = "open mail.google.com, compose an email to alex@example.com in the To field, and send it"
    let mapleSystemPrompt = ComputerUsePrompts.systemPrompt(task: mapleTask, mode: .accessibilityOnly)
    let axSummary = """
    [e1] button "Compose"
    [e2] text field "To"
    [e5] button "Send"
    """
    let mapleTargetsByRef: [String: AgentTarget] = [
        "e1": AgentTarget(role: "AXButton", label: "Compose", frame: CGRect(x: 40, y: 120, width: 110, height: 36)),
        "e2": AgentTarget(role: "AXTextField", label: "To", frame: CGRect(x: 520, y: 310, width: 280, height: 28)),
        "e5": AgentTarget(role: "AXButton", label: "Send", frame: CGRect(x: 520, y: 640, width: 84, height: 34)),
    ]
    let mapleReplies = [
        #"{"action":"open_url","url":"https://mail.google.com"}"#,
        #"{"action":"click_ref","ref":"e1","label":"Compose"}"#,
        #"{"action":"type_ref","ref":"e2","text":"alex@example.com","into":"To"}"#,
        #"{"action":"click_ref","ref":"e5","label":"Send"}"#,
        #"{"action":"done","summary":"draft ready"}"#,
    ]
    let mapleWorld = MockDriveWorld(
        replies: mapleReplies,
        targetsByLabel: [:],
        targetsByRef: mapleTargetsByRef,
        answers: [.yes],
        observationProvider: { step in
            if step == 0 {
                return Observation(
                    jpeg: Data(),
                    pixelWidth: 0,
                    pixelHeight: 0,
                    frontAppName: "Finder",
                    frontBundleID: "com.apple.finder",
                    pageHost: nil,
                    accessibilitySummary: ""
                )
            }
            return Observation(
                jpeg: Data(),
                pixelWidth: 0,
                pixelHeight: 0,
                frontAppName: "Google Chrome",
                frontBundleID: "com.google.Chrome",
                pageHost: "mail.google.com",
                accessibilitySummary: axSummary
            )
        }
    )

    let mapleLoop = AgentLoop(world: mapleWorld, caps: .drive, model: "maple-text-model")
    let mapleEnd = await mapleLoop.run(
        task: mapleTask,
        foreground: false,
        taskHost: DriveTask.host(in: mapleTask),
        systemPrompt: mapleSystemPrompt
    )

    check("AX-only AgentLoop finishes with .done(\"draft ready\")",
          mapleEnd == .done("draft ready"),
          detail: "\(mapleEnd)")
    check("AX-only simulation sends zero screenshots across every turn",
          mapleWorld.observedJpegs.count == 5
          && mapleWorld.observedJpegs.allSatisfy(\.isEmpty)
          && mapleWorld.seenSystemPrompts.allSatisfy { $0.contains("there is no screenshot this turn") },
          detail: "turns=\(mapleWorld.observedJpegs.count) nonEmpty=\(mapleWorld.observedJpegs.filter { !$0.isEmpty }.count)")
    check("AX-only workflow executes open_url -> click_ref -> type_ref -> SendGuard click_ref",
          mapleWorld.executed.map(\.action) == [
              .openURL("https://mail.google.com"),
              .clickRef(ref: "e1", label: "Compose"),
              .typeRef(ref: "e2", text: "alex@example.com", into: "To"),
              .clickRef(ref: "e5", label: "Send"),
          ],
          detail: "executed=\(mapleWorld.executed.map(\.action.caseName))")
    check("RiskGate fires SendGuard consent card on click_ref(\"e5\", \"Send\")",
          mapleWorld.cards.count == 1
          && mapleWorld.cards[0].kind == .risk
          && mapleWorld.cards[0].action == .clickRef(ref: "e5", label: "Send")
          && mapleWorld.cards[0].reason == "that could send or discard something.",
          detail: "cards=\(mapleWorld.cards.map { "\($0.action.caseName):\($0.reason)" })")

    print(failures == 0 ? "\nDRIVE SIMULATION PASSED" : "\n\(failures) DRIVE SIMULATION CHECK(S) FAILED")
    exit(failures == 0 ? 0 : 1)
}

/// Runs live Phase 1 Step Sketch and Phase 2 Visual Stage streaming probes against a local backend.
func runVisualProbe(backend: InferenceBackend = .studioBroker, requestedModelId: String?) async {
    print("=== LocalClicky visual probe (\(backend.displayName)) ===")
    let provider = makeProvider(for: backend)
    let piClient = provider as? PiHarnessClient
    func cleanup() async {
        if let piClient { await piClient.shutdown() }
    }
    let status = await provider.probe()
    guard status.ready else {
        print("❌ \(backend.displayName) is not ready: \(status.reason ?? "unknown error")")
        await cleanup()
        exit(1)
    }

    let chosenDescriptor: InferenceModelDescriptor? = {
        if let requestedModelId {
            return status.models.first { $0.id == requestedModelId || $0.name == requestedModelId }
        }
        if let preferred = SelectionContext.preferredModel(for: .chat, in: status.models, backend: backend) {
            return preferred
        }
        if let defaultModel = status.defaultModel,
           let match = status.models.first(where: { $0.id == defaultModel }) {
            return match
        }
        return status.models.first
    }()

    guard let modelId = requestedModelId ?? chosenDescriptor?.id else {
        print("❌ No models discovered on \(backend.displayName)")
        await cleanup()
        exit(1)
    }
    let resolvedModelId = chosenDescriptor?.id ?? modelId
    let resolvedProvider = chosenDescriptor?.provider
    print("  model: \(resolvedModelId)" + (resolvedProvider.map { " (provider: \($0))" } ?? ""))

    var probe1Passed = false
    var probe2Passed = false

    print("\n--- Probe 1: Phase 1 Step Sketch ---")
    let sketchRequest = InferenceChatRequest(
        backend: backend,
        provider: resolvedProvider,
        modelId: resolvedModelId,
        messages: [
            .system(SketchPrompts.stepSketch),
            .user("visualize how a TLS handshake works"),
        ],
        thinkingLevel: .off,
        numCtx: LocalModels.textContextWindow,
        temperature: 0.35,
        maxTokens: 1600,
        resetSession: true
    )
    do {
        let (rawReply, metrics) = try await provider.streamChat(sketchRequest) { _ in }
        let reply = SketchStepParser.parse(rawReply)
        let scaledShapes = SketchCanvas.pixelTags(
            from: reply.steps.flatMap(\.shapes),
            imageWidth: 1440,
            imageHeight: 900
        )
        let ttftStr = metrics.ttftMs.map { String(format: "%.1f ms", $0) } ?? "n/a"
        let firstSentence = reply.steps.first?.sentence ?? "(none)"
        print("  TTFT: \(ttftStr) | total: \(String(format: "%.1f ms", metrics.totalMs))")
        print("  steps: \(reply.steps.count) | shapes: \(reply.tagCount) (scaled 1440x900: \(scaledShapes.count)) | motions: \(reply.motionCount) | dropped: \(reply.droppedTags)")
        print("  first step sentence: \(firstSentence)")

        if reply.tagCount > 0 && scaledShapes.count == reply.tagCount {
            probe1Passed = true
            print("  ✅ Probe 1 passed")
        } else {
            print("  ❌ Probe 1 failed: tagCount=\(reply.tagCount) scaledShapes=\(scaledShapes.count)")
            print("  --- Raw Probe 1 Dump ---\n\(rawReply)\n  --- End Dump ---")
        }
    } catch {
        print("  ❌ Probe 1 request failed: \(error.localizedDescription)")
    }

    print("\n--- Probe 2: Phase 2 Visual Stage ---")
    let stageRequest = InferenceChatRequest(
        backend: backend,
        provider: resolvedProvider,
        modelId: resolvedModelId,
        messages: [
            .system(VisualStagePrompts.systemPrompt),
            .user("animate spring physics vs ease-in-out"),
        ],
        thinkingLevel: .off,
        numCtx: LocalModels.textContextWindow,
        temperature: 0.35,
        maxTokens: 2400,
        resetSession: true
    )
    do {
        let (rawReply, metrics) = try await provider.streamChat(stageRequest) { _ in }
        let ttftStr = metrics.ttftMs.map { String(format: "%.1f ms", $0) } ?? "n/a"
        if let parsed = VisualStageParser.parse(rawReply) {
            let wrapped = VisualStageSandbox.wrapOfflineDocument(body: parsed.htmlBody)
            let hasCSP = wrapped.contains(VisualStageSandbox.cspHeader)
            let hasHTTP = wrapped.range(of: "https?://", options: [.regularExpression, .caseInsensitive]) != nil
            print("  TTFT: \(ttftStr) | total: \(String(format: "%.1f ms", metrics.totalMs))")
            print("  narration: \(parsed.narration.isEmpty ? "(empty)" : parsed.narration)")
            print("  html length: \(parsed.htmlBody.count) chars (wrapped: \(wrapped.count) chars)")
            print("  csp present: \(hasCSP) | zero http(s)://: \(!hasHTTP)")

            if hasCSP && !hasHTTP {
                probe2Passed = true
                print("  ✅ Probe 2 passed")
            } else {
                print("  ❌ Probe 2 failed: hasCSP=\(hasCSP) hasHTTP=\(hasHTTP)")
                print("  --- Wrapped Probe 2 Dump ---\n\(wrapped)\n  --- End Dump ---")
            }
        } else {
            print("  TTFT: \(ttftStr) | total: \(String(format: "%.1f ms", metrics.totalMs))")
            print("  ❌ Probe 2 failed: VisualStageParser.parse returned nil")
            print("  --- Raw Probe 2 Dump ---\n\(rawReply)\n  --- End Dump ---")
        }
    } catch {
        print("  ❌ Probe 2 request failed: \(error.localizedDescription)")
    }

    let bothPassed = probe1Passed && probe2Passed
    print(bothPassed ? "\nVISUAL PROBE PASSED" : "\nVISUAL PROBE FAILED")
    await cleanup()
    exit(bothPassed ? 0 : 1)
}

/// Zero-model local Accessibility diagnostic for reading the active page of a running supported browser.
func runProbeBrowserPage(filter: String? = nil) async {
    print("=== LocalClicky browser page probe (zero-model local AX) ===")
    let trusted = AXIsProcessTrusted()
    print("  AXIsProcessTrusted: \(trusted)")

    let frontmost = NSWorkspace.shared.frontmostApplication
    let runningBrowsers = NSWorkspace.shared.runningApplications.filter {
        BrowserPageContext.isSupportedBrowser(bundleIdentifier: $0.bundleIdentifier)
    }

    if runningBrowsers.isEmpty {
        print("  running supported browsers: (none)")
        exit(1)
    }

    print("  running supported browsers (\(runningBrowsers.count)):")
    for app in runningBrowsers {
        let name = app.localizedName ?? "(unknown)"
        let bundle = app.bundleIdentifier ?? "(nil)"
        let isFront = (frontmost?.processIdentifier == app.processIdentifier)
        print("    - \(name) [\(bundle)] pid=\(app.processIdentifier)\(isFront ? " (frontmost)" : "")")
    }

    guard trusted else {
        print("❌ Accessibility permission is not granted for this process; cannot read AXWebArea.")
        exit(1)
    }

    let target: NSRunningApplication?
    if let rawFilter = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !rawFilter.isEmpty {
        let needle = rawFilter.lowercased()
        target = runningBrowsers.first {
            ($0.bundleIdentifier?.lowercased().contains(needle) ?? false)
                || ($0.localizedName?.lowercased().contains(needle) ?? false)
        }
        if target == nil {
            print("❌ No running supported browser matched filter \"\(rawFilter)\".")
            exit(1)
        }
    } else if let frontmost,
              BrowserPageContext.isSupportedBrowser(bundleIdentifier: frontmost.bundleIdentifier) {
        target = frontmost
    } else {
        let preferredOrder = [
            "com.apple.safari",
            "com.apple.safaritechnologypreview",
            "com.google.chrome",
            "company.thebrowser.browser",
        ]
        target = preferredOrder.compactMap { preferred in
            runningBrowsers.first { $0.bundleIdentifier?.lowercased() == preferred }
        }.first ?? runningBrowsers.first
    }

    guard let target else {
        print("❌ Could not select a target browser.")
        exit(1)
    }

    let targetName = target.localizedName ?? "(unknown)"
    let targetBundle = target.bundleIdentifier ?? "(nil)"
    print("\n  target: \(targetName) [\(targetBundle)] pid=\(target.processIdentifier)")

    let start = CFAbsoluteTimeGetCurrent()
    let doc = await AXBackend().readWebPage(
        pid: target.processIdentifier,
        bundleIdentifier: target.bundleIdentifier,
        budget: 1.6
    )
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    print("  elapsed: \(String(format: "%.1f", elapsedMs)) ms")

    guard let doc else {
        print("❌ readWebPage returned nil (no readable AXWebArea found within budget).")
        exit(1)
    }

    func previewText(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: "\\n")
    }

    let head = String(doc.text.prefix(200))
    let tail = String(doc.text.suffix(200))
    print("  title: \(doc.title ?? "(nil)")")
    print("  url: \(doc.url ?? "(nil)")")
    print("  chars: \(doc.text.count)")
    print("  wasTruncated: \(doc.wasTruncated)")
    print("  first 200 chars: \(head.isEmpty ? "(empty)" : previewText(head))")
    print("  last 200 chars:  \(tail.isEmpty ? "(empty)" : previewText(tail))")
}

/// Live local AX probe for Safari / Chrome Drive observations: verifies viewport-first
/// interactive element discovery, `<label>` resolution, timing, and editable input visibility
/// without posting any synthetic events.
func runBrowserFormProbe(filter: String?) async {
    let trusted = AXIsProcessTrusted()
    print("=== Browser Form AX Probe (Safari / Chrome) ===")
    print("  AXIsProcessTrusted: \(trusted)")
    guard trusted else {
        print("❌ Accessibility permission is not granted for this process.")
        exit(1)
    }

    let runningBrowsers = NSWorkspace.shared.runningApplications.filter {
        !$0.isTerminated && BrowserPageContext.isSupportedBrowser(bundleIdentifier: $0.bundleIdentifier)
    }
    guard !runningBrowsers.isEmpty else {
        print("❌ No supported browser (Safari, Chrome, Arc, etc.) is running.")
        exit(1)
    }

    let target: NSRunningApplication?
    if let rawFilter = filter?.trimmingCharacters(in: .whitespacesAndNewlines), !rawFilter.isEmpty {
        let needle = rawFilter.lowercased()
        target = runningBrowsers.first {
            ($0.bundleIdentifier?.lowercased().contains(needle) ?? false)
                || ($0.localizedName?.lowercased().contains(needle) ?? false)
        }
    } else {
        let preferred = ["com.apple.safari", "com.apple.safaritechnologypreview", "com.google.chrome"]
        target = preferred.compactMap { b in
            runningBrowsers.first { $0.bundleIdentifier?.lowercased() == b }
        }.first ?? runningBrowsers.first
    }

    guard let target else {
        print("❌ No running browser matched filter \"\(filter ?? "")\".")
        exit(1)
    }

    let bundleID = target.bundleIdentifier ?? ""
    let appName = target.localizedName ?? "Browser"
    let pid = target.processIdentifier
    print("  target: \(appName) [\(bundleID)] pid=\(pid)")

    let backend = AXBackend()
    let start = CFAbsoluteTimeGetCurrent()
    if WebPageReading.needsAssistiveClientNudge(bundleIdentifier: bundleID) {
        _ = await backend.beginWebContentAccess(pid: pid, budget: 0.6)
    }
    let windowFrame = await backend.focusedWindowFrame(pid: pid)
    let elements = await backend.interactiveElements(pid: pid, budget: 0.35)
    let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000.0
    if WebPageReading.needsAssistiveClientNudge(bundleIdentifier: bundleID) {
        _ = backend.endWebContentAccess(pid: pid)
    }

    let rawItems = elements.map { el in
        (
            role: el.role,
            label: el.label,
            value: el.value,
            frame: el.frame,
            canPress: !el.canSetValue,
            canSetValue: el.canSetValue,
            isSecure: el.isSecure
        )
    }
    let indexed = ComputerUseRefFormatter.buildIndex(from: rawItems)
    let editableInputs = indexed.filter { $0.canSetValue || $0.role == "AXTextField" || $0.role == "AXTextArea" }
    let labeledEditable = editableInputs.filter { !$0.label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    print("  elapsed: \(String(format: "%.1f", elapsedMs)) ms")
    print("  windowFrame: \(windowFrame.map { "\($0)" } ?? "(nil)")")
    print("  indexed elements: \(indexed.count) (editable inputs: \(editableInputs.count), labeled editable: \(labeledEditable.count))")
    print("  foreground typing enforced: \(DriveForeground.needs(.typeRef(ref: "e1", text: "test", into: nil), hasTarget: true, canSetValue: true, canPress: true, isBrowser: BackgroundDrivePolicy.isBrowser(bundleID: bundleID)))")
    for el in indexed.prefix(20) {
        let kind = el.canSetValue ? "editable" : "action"
        let valNote = el.value.map { " value=\"\($0)\"" } ?? ""
        print("    [\(el.ref)] \(el.role) (\(kind)) \"\(el.label)\"\(valNote) frame=(\(Int(el.frame.minX)),\(Int(el.frame.minY)),\(Int(el.frame.width))x\(Int(el.frame.height)))")
    }
    if editableInputs.isEmpty {
        print("⚠️ No visible editable form inputs detected in current viewport. Scroll the form into view and re-run.")
        exit(2)
    }
}

func runHarness() async {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments.first == "--help" || arguments.first == "-h" {
        printUsage()
        return
    }
    if arguments.first == "--selftest" { runSelfTest() }
    if arguments.first == "--providers" || arguments.isEmpty {
        await runProviders()
        return
    }
    if arguments.first == "--ping" {
        guard arguments.count >= 2 else {
            let valid = InferenceBackend.allCases.map(\.rawValue).joined(separator: "|")
            print("usage: localbrain-harness --ping <\(valid)> [modelId]")
            exit(1)
        }
        let requestedModel = arguments.count >= 3 ? arguments[2] : nil
        await runPing(backendArg: arguments[1], requestedModelId: requestedModel)
        return
    }
    if arguments.first == "--drive-sim" {
        await runDriveSim()
    }
    if arguments.first == "--cua-bench" {
        await CUABench.run()
        exit(0)
    }
    if arguments.first == "--live-e2e" {
        let code = await LiveSelfTest.run(arguments: arguments)
        exit(code)
    }
    if arguments.first == "--eval" || arguments.first == "--eval-dryrun" {
        do {
            let options = try EvalOptions.parse(arguments: arguments)
            let code = await EvalRunner.run(options: options)
            exit(code)
        } catch {
            print("❌ \(error.localizedDescription)\n")
            printUsage()
            exit(1)
        }
    }
    if arguments.first == "--visual-probe" {
        if arguments.count >= 2, let explicitBackend = InferenceBackend(rawValue: arguments[1]) {
            let requestedModel = arguments.count >= 3 ? arguments[2] : nil
            await runVisualProbe(backend: explicitBackend, requestedModelId: requestedModel)
        } else {
            let requestedModel = arguments.count >= 2 ? arguments[1] : nil
            await runVisualProbe(backend: .studioBroker, requestedModelId: requestedModel)
        }
        return
    }
    if arguments.first == "--probe-browser-page" {
        let filter = arguments.count >= 2 ? arguments[1] : nil
        await runProbeBrowserPage(filter: filter)
        return
    }
    if arguments.first == "--browser-form-probe" {
        let filter = arguments.count >= 2 ? arguments[1] : nil
        await runBrowserFormProbe(filter: filter)
        return
    }
    if arguments.first == "--webreach" {
        guard arguments.count >= 2 else { print("usage: localbrain-harness --webreach \"<query>\""); exit(1) }
        await runWebReach(query: arguments[1])
        return
    }
    print("Unknown arguments: \(arguments.joined(separator: " "))\n")
    printUsage()
    exit(1)
}

await runHarness()
