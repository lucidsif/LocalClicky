# LocalClicky

**A fully local, no-cloud rebuild of [Clicky](https://github.com/farzaa/clicky).**

Credit to [Farza](https://github.com/farzaa) for open-sourcing Clicky and
[Shrey Patel](https://github.com/ShreyPatel4) for the initial
[local-mode PR](https://github.com/farzaa/clicky/pull/115).

Clicky is an AI buddy that lives next to your cursor: you hold a hotkey and talk
to it, it sees your screen, answers out loud, and a little blue cursor flies over
to point at the thing you asked about. The original sends your voice, your
screenshots, and your conversations to cloud services (Claude, AssemblyAI,
ElevenLabs) through a Cloudflare Worker.

**LocalClicky does all of it on your Mac. No cloud, no API keys, no account, no
analytics. Nothing you say, see, or ask ever leaves the machine.** Inference runs
locally through **Studio Broker** (`http://127.0.0.1:8895/v1`, default), **T3 Pi**
(`~/.local/bin/pi-t3`), or **T3 Maple** (`~/.local/bin/pi-maple`), plus the named
exceptions under "Is it safe?" below.

---

## ⬇️ Download

<p align="center">
  <a href="https://github.com/tanavc1/LocalClicky/releases/latest/download/LocalClicky.dmg">
    <img src="https://img.shields.io/badge/Download-LocalClicky.dmg-2563EB?style=for-the-badge&logo=apple&logoColor=white" alt="Download LocalClicky.dmg">
  </a>
</p>

**[Download LocalClicky.dmg →](https://github.com/tanavc1/LocalClicky/releases/latest/download/LocalClicky.dmg)** Open it, drag **LocalClicky** to **Applications**, and launch it. *(Apple-silicon Mac, macOS 14.2+.)*

Or do the whole thing — download, install, launch — in **one line** (and skip the Gatekeeper prompt):

```bash
curl -fsSL https://raw.githubusercontent.com/tanavc1/LocalClicky/main/scripts/web-install.sh | bash
```

> **First open from the DMG:** the app is signed with a local certificate (not notarized by Apple), so the first launch of the *downloaded* copy needs one click of approval — right-click **LocalClicky** in Applications → **Open** → **Open** (on macOS 15, instead use **System Settings → Privacy & Security → Open Anyway**). The one-line installer above does this for you. After that, click the menu-bar icon, grant the 3 permissions, pick your local engine (**Studio Broker**, **T3 Pi**, or **T3 Maple**) in the panel, and hold **Control + Option** to talk.

---

## Documentation Hub & Interactive Visualizations

**No server required** — open any of the **4 self-contained offline HTML visualizations** directly from disk (`file://`), or refresh the 0-token LLM repo map:

| Visualization / Doc | What it gives you | Open command |
|---|---|---|
| [**Visual Docs Hub**](docs/index.html) | Quick-start launcher, architecture overview, and copyable commands | `open docs/index.html` |
| [**Feature & Usage Atlas**](docs/features.html) | Searchable feature catalog, shortcuts, voice phrase copier, live route simulator | `open docs/features.html` |
| [**Architecture & Benchmarks**](docs/architecture.html) | Interactive 6-layer SVG diagram, 5 data flows, live `13/13` E2E benchmark charts | `open docs/architecture.html` |
| [**Interactive Codebase Course**](docs/course.html) | 5-module interactive walkthrough + 15 comprehension quizzes | `open docs/course.html` |

```bash
node scripts/repo-map/build-graph.mjs   # Refresh 0-token LLM repo map (300 nodes, 872 edges, <100ms)
```

See [`docs/UNDERSTAND-FOR-BOTH.md`](docs/UNDERSTAND-FOR-BOTH.md) for the vertical-slice guide and Understand-Anything integration, plus:
- [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) — full technical pipeline, Grounding, Visual Stage, Drive, Voice, and Advocate architecture.
- [`docs/SHORTCUTS-AND-CAPABILITIES.md`](docs/SHORTCUTS-AND-CAPABILITIES.md) — all keyboard shortcuts, conflict rules, per-engine capability & limitation matrix, voice triggers, and built-in self-introspection.
- [`docs/VOICE-AND-ADVOCATE.md`](docs/VOICE-AND-ADVOCATE.md) — bilingual English + Bengali (বাংলা) voice, configurable local STT/TTS stack, Maple-mode `0%` Studio default, and Silent Conversational Advocate & Answer Cue.

---

| Capability | Original Clicky | LocalClicky |
|---|---|---|
| Speech-to-text (push-to-talk) | AssemblyAI (cloud) | **configurable local STT: Studio Speech Server (`127.0.0.1:8301`, `whisper-large-v3-turbo`), on-device CPU Whisper (`sherpa-onnx`), or Apple Speech (`Auto` defaults to on-device CPU in Maple mode)** |
| Multilingual voice (EN + বাংলা) | English only | **end-to-end Bengali (বাংলা) + English voice (`Auto (EN + বাংলা)` / `English` / `বাংলা`), Bengali dari (`।`) streaming, `./scripts/fetch-bengali-voice.sh`** |
| Answering / reasoning | Claude (cloud) | **local model via Studio Broker, T3 Pi, or T3 Maple** |
| Seeing your screen (vision) | Claude vision (cloud) | **local vision model + 100% on-device Apple Vision OCR fallback across Studio Broker, T3 Pi, and T3 Maple** |
| Full-page browser Q&A | viewport screenshot only | **reads the full open webpage below the fold locally via Accessibility (Safari, Chrome, Brave, Edge, Arc, Orion, Firefox, Dia) with zero scrolling** |
| Pointing the blue cursor | Claude `[POINT]` coords | **first-class `Holo-3.1` / Qwen-VL / UI-TARS / OS-Atlas / UGround / ShowUI / Aria-UI / GTA1 (`[0, 1000]` norm, `0.0` temp, conditional 2-pass crop-zoom) or zero-image `AX + On-device OCR` `[POINT]` across Studio Broker, T3 Pi, and T3 Maple → same overlay** |
| Animated sketches & visual stage | — | **smooth hand-drawn 120 FPS sketches + 100% offline 2D/3D interactive SVG/WebGL1/Canvas2D stage (`window.LCInk` & `window.LC3D`)** |
| Text-to-speech | ElevenLabs (cloud) | **configurable local TTS: Studio Speech Server (`svara-tts`), on-device CPU neural (`Kokoro-82M` / Piper / `vits-coqui-bn-custom_female`), or Apple Voice (`Auto` defaults to on-device CPU in Maple mode)** |
| Silent Advocate & Answer Cue | — | **toggleable (`Option + Shift + Space`) 3-mode silent overlay (`Coach` \| `Answer Cue` \| `Both`): Claims Ledger coaching, live-streaming talking points with 6 tactical moves (`ANSWER`, `STAY SILENT`, `PAUSE`, `SLOW DOWN`, `ASK BACK`, `REFRAME`), 1-click Copy + selectable text + dismiss `×`, VoiceOver high-severity alerts, local Personal Facts, non-overlapping multi-monitor HUD stacking, 100% silent & screen-share-invisible across all 3 backends** |
| Top-center Chat History notch (text + voice) | — | **slim dark-glass pull-down notch (`176 × 24` pt) dead-flush with `screen.frame.maxY` (`y = 0` top bezel, `.mainMenuWindow + 3`, `safeAreaRegions = []`): hover for a 50-turn live-streaming transcript (`Copy`, `Copy All`, `Pin`, 2-tap `Clear?` confirm, `You` / `You · Typed` / `You · Live` & emerald `⚡ Local · 0 LLM` badges) or click to type in a multiline `1...4`-line composer (`Escape` restores frontmost-app focus) with Mic, silent-by-default Speak Aloud toggle, and Send/Stop (focus-safe `.nonactivatingPanel` & screen-share-invisible)** |
| Per-role routing & profiles | — | **mix engines per role (`chat`, `vision`, `grounding`, `drive`) with `· Grounder` badges, custom `ModelProfile`s (including `Drive` role in `ModelCreatorSheet`), collapsible popover drawers, and screen-share-invisible popover & overlays (`sharingType = .none`)** |
| Open apps / browser / desktop commands / voice writing | — | **instant (`< 15 ms`, `0` LLM calls) deterministic actions: tabs, back/forward, zoom, scroll + `"a little more"` repeat, `"undo that"` / `"redo that"`, double/right click, copy screenshot, apps, URLs, clipboard, direct voice dictation (`"dictate …"` / `"type …"` at `0` LLM calls), plus 0-image in-place selection rewrite (`"make this shorter"`, `"fix grammar"`, `"translate this to Bengali"`)** |
| Computer use & Drive mode | none | **unified `Vision + AX` (Studio Broker / T3 Pi) & text-only `AX-only` (`pi-maple`, 0 screenshots) with speculative PTT AX + screenshot prefetch (`0 ms` Step-1 observe), System-1 fast choice (pure-Swift Top-32 shortlist over `500` AX refs in `~1.1 ms`; optional loopback `/v1/systemone` sidecar or zero-extra-VRAM pinned `oMLX` 1-token `logprobs`, Balanced `0.72/0.20` abstention), streaming line-action execution (`-66.7%` TTFA on 3-action batches, up to 6/turn), multi-field compact form batching (`0` Send clicks) + optional local `personalQuickFacts`, native `AXMenuBar` + `drag` + `hover`, Per-App Trust Policies (`Always in <App>`), mid-flight Pause/Steer/Undo, live Drive telemetry (`System-1 · XX ms`), amber `DRY-RUN · NO CLICKS` badges, global `Esc × 2` kill switch + safe drag rollback, `DriveLoopGuard`, adaptive AX settle polling + fast `60/120 ms` typing settle, and 10 built-in app/site `SKILL.md` hints built directly into Talk & Live Companion** |
| Play a video on YouTube | none | **looks the video up, asks with its title, opens it after your yes, verifies target `videoID` & tab-strip audio in the background (`10 s` window), no model involved** |
| Internet (opt-in) | — | **on request only** — *"what's the latest… online"* (the one cloud exception) |
| Analytics / telemetry | PostHog (full transcript!) | **none** |
| Auto-updater | Sparkle (cloud appcast) | **none** |

Live Retina pointing achieves **`3.6 px` error** (`0.0 px` offline Holo Retina error in `--cua-bench`, **`33/33` PASS** offline Suites 1–6, **`13/13` PASS** live Skydive + Hey Clicky E2E — see [`docs/benchmarks/`](docs/benchmarks) and [`docs/architecture.html`](docs/architecture.html)). Everything stays on your
Mac except the single, clearly-flagged, opt-in web lookup.

---

## Build from source (developers)

> Just want to use it? Use the [**Download**](#️-download) above — you don't need any of this.

You need three things first — all one-time:

1. An **Apple-silicon Mac** (M1/M2/M3/M4), macOS **14.2+**, 16 GB RAM recommended.
2. At least one local inference engine running or installed:
   - **Studio Broker** (default) at `http://127.0.0.1:8895/v1`
   - **T3 Pi** at `~/.local/bin/pi-t3`
   - **T3 Maple** at `~/.local/bin/pi-maple`
3. **Xcode Command Line Tools** — `xcode-select --install`. (Full Xcode is *not* required.)

Then clone and run the one-command setup:

```bash
git clone https://github.com/tanavc1/LocalClicky.git
cd LocalClicky
scripts/setup.sh
```

`setup.sh` is the easy button. It:

1. fetches the neural voice + on-device TTS runtime (one-time ~85 MB; optional —
   skip it and the app uses the built-in Apple voice),
2. probes which local engines (Studio Broker, T3 Pi, T3 Maple) are available,
3. builds the app (`scripts/build-app.sh`), cleanly removes any old copies, installs
   it to **`/Applications/LocalClicky.app`**, and launches it.

The app appears in your **menu bar** (top-right, no Dock icon). Click the icon,
grant the three permissions it asks for, then hold **Control + Option** and talk.

> **Permissions stick.** The build is signed with a persistent, locally-created
> certificate (`scripts/ensure-signing-identity.sh`), so macOS keeps your
> Accessibility / Screen Recording grants across rebuilds. This certificate never
> leaves your Mac — it's not an Apple Developer ID, and everything stays 100%
> local. If permissions ever get into a weird state, just re-run `scripts/setup.sh`.

### Run the steps yourself

```bash
scripts/fetch-tts.sh          # vendor the neural voice + TTS runtime (optional)
scripts/build-app.sh          # build dist/LocalClicky.app (no install)
scripts/install.sh            # build + clean-install to /Applications (resets permissions)
scripts/update.sh             # rebuild + reinstall in place, KEEPING your permissions
scripts/package-dmg.sh        # wrap it into a drag-to-Applications DMG
scripts/release.sh            # build + DMG + publish the GitHub Release (maintainers)
```

> **Updating later?** Use `scripts/update.sh` — it reinstalls the new build with
> the same stable signing identity, so your granted permissions carry over and you
> don't have to re-grant anything. (`install.sh` is the from-scratch path that
> wipes and re-grants.) The first build in a new login session may show a one-time
> keychain prompt for the local signing key — click **Always Allow**.

### Prefer Xcode?

`open Package.swift` — Xcode opens the SwiftPM package directly. Select the
**LocalClicky** scheme to build/run.

## Is it safe? (yes — here's exactly why)

- **It's open source.** Every line that runs is in this repo. The inference, voice,
  vision, and actions are all on-device.
- **No cloud, no telemetry, no account, no API keys.** The *only* outbound traffic
  is: (1) local inference via Studio Broker (`127.0.0.1:8895/v1`) or your local
  `pi-t3` / `pi-maple` subprocesses, (2) the **opt-in** web lookup,
  which only runs when you explicitly ask it to (and says *"checking the web…"*), and (3) when you
  ask it to play something on YouTube, one search request to youtube.com for the words you said (no
  cookies, no account, nothing else sent).
  A `grep` for trackers/keys comes back empty — there's nothing to find.
- **No app can quietly watch you.** The screen is captured *only* while you hold
  the hotkey, and the image goes straight to your local model and nowhere else.
- **Gatekeeper note (unsigned build):** because this is a free, self-built app (not
  yet notarized with an Apple Developer ID), the first open may show *"LocalClicky
  can't be opened because Apple cannot check it for malicious software."* That's
  the standard warning for any app outside the App Store — **right-click the app →
  Open → Open**, once, and macOS remembers it. (If you have an Apple Developer
  cert, set `CODESIGN_IDENTITY=...` before `scripts/build-app.sh` and it'll be
  notarization-ready, removing the warning entirely.)

## How to use it

- **Talk on `Control + Option` (Hold or Tap-to-Toggle):** hold **Control + Option**
  while speaking and release to send — or switch **Voice & Language** to **Press to start
  / stop** (tap-toggle) to tap once to start listening and tap again to send. LocalClicky
  transcribes on-device, screenshots your current screen when relevant, asks your local
  model, speaks the answer, and flies the blue cursor to point when needed.
- **Continuous Live Companion (`Shift + Control + Space`):** press once to start
  hands-free two-way voice conversation (and optionally watch your screen or open Safari
  page on demand, with `0` idle LLM calls while silent) with automatic echo gating and
  EN/BN spoken stop commands (*"stop live mode"*, *"লাইভ মোড বন্ধ করো"*); press again or
  click **Stop** on the floating pill to end. See
  [`docs/SHORTCUTS-AND-CAPABILITIES.md`](docs/SHORTCUTS-AND-CAPABILITIES.md).
- **Ask LocalClicky about itself (built-in self-introspection):** no need to memorize
  hotkeys or engine rules — just ask *"what are your shortcuts?"*, *"what can you do?"*,
  *"which engine and voice stack am I using?"*, or *"how does T3 Maple see my screen and
  point with the cursor?"*. LocalClicky injects its live configured shortcuts, engines,
  and capabilities into the turn across **Studio Broker**, **T3 Pi**, and **T3 Maple**.
- **Speak & respond in Bengali (বাংলা) + configurable local voice stack:** pick
  **Auto (EN + বাংলা)**, **English**, or **বাংলা** in the panel's **Voice & Language**
  section — or switch naturally by voice (*"respond to me in Bangla"*, *"বাংলায় কথা বলো"*,
  *"switch back to English"*), which automatically persists your mode and enforces Bengali
  Unicode replies across all three engines (with Banglish detection, on-device Whisper UTF-8/retry
  hardening, and Bengali VITS digit/punctuation normalization). Run
  `./scripts/fetch-bengali-voice.sh` once to install on-device CPU `whisper-large-v3-turbo`
  STT, `vits-coqui-bn-custom_female` Bengali neural TTS, and CAM++ neural speaker ID
  (pass `--speaker-id-only` to fetch speaker ID alone, or `--kokoro` for optional
  Kokoro English neural TTS). Separate **STT** and **TTS** pickers let you choose **Auto**,
  **Studio Speech Server (`127.0.0.1:8301`)**, **On-Device CPU**, or **Apple Built-In**.
  When **T3 Maple** is your active backend, **Auto** automatically resolves STT and TTS to
  **On-Device CPU** (0% Studio load) while keeping every engine explicitly selectable. See
  [`docs/VOICE-AND-ADVOCATE.md`](docs/VOICE-AND-ADVOCATE.md).
- **Silent Conversational Advocate & Answer Cue (`Option + Shift + Space`):** toggle live,
  100% silent (`tts_enabled = false`), audio-only (`0` screenshots) bilingual (**English**,
  **বাংলা**, or **Auto**) visual coaching and meeting prompting without touching push-to-talk —
  in a non-activating overlay invisible to screen shares (`sharingType = .none`) with full
  3-backend parity (**Studio Broker**, **T3 Pi**, **T3 Maple**, plus an optional per-feature
  backend override). Switch among **3 silent modes** in 1 click in either the panel or the
  floating HUD status pill:
  - **Coach** — pre-brief + presets (**Medical / Practitioner**, **Negotiation / Sales**,
    **Technical / Review**, **Custom**), EN/BN noise gate, `1.2 s` turn coalescing, a 24-item
    Claims Ledger, and live word-by-word streaming Coach cards separating boxed
    `FOR YOU · WHY IT'S A FLAG` explanations from `SAY TO THEM` ask prompts (1-token `NOOP`
    on idle turns, `2.0 s` cooldown bypassed for urgent flags, `60 s` card persistence, up to
    5 active cards).
  - **Answer Cue** — snappy live meeting prompter: detects incoming EN/BN questions, skips the
    `1.2 s` Coach wait (`0.25 s` fast floor), and streams 2–4 crisp talking-point bullets live
    token-by-token directly into the HUD card (staying silent on small talk). Chooses the
    smartest **tactical conversational move** first and color-codes the card immediately:
    `ANSWER CUE` (violet, with optional `Say:` line), `STAY SILENT` (coral, omits `Say:`),
    `PAUSE · TAKE A BEAT` / `SLOW DOWN` (amber), or `ASK BACK` / `REFRAME / DEFER` (sky).
  - **Both** — fast-tracks incoming questions through streaming **Answer Cue** while running
    live streaming **Coach** claim/contradiction checks on statements.
  - **Dual-World Automatic Speaker Diarization & Multi-Member "Our Side" Voices (You + Wife /
    Allies)** — pairs `ScreenCaptureKit` call-audio separation (`Mic = Our Side` vs
    `System Audio = Counterparty` on Zoom/Meet/Teams, with speakerphone echo deduplication)
    and on-device neural `CAM++` speaker ID (`< 15 ms`, DSP fallback) supporting up to **6**
    trained "Our Side" voices (`Me`, `+ Train Wife`, or custom allies via 3-phrase training).
    Anyone matched on your side logs context with `0` LLM calls under the Our-Side Loyalty
    Rule, backed by snappy `0.65 s` VAD and parallel Whisper STT + speaker ID.
  - **Local Personal Facts & HUD Polish** — optional on-device cheat sheet (work history years, health notes,
    meds, bio) stored strictly in local `UserDefaults` (Second Brain–ready). General/technical
    questions answer from model knowledge; personal questions answer **strictly from Personal
    Facts / Background Notes / Recent Turns** and report *"Not in your notes"* instead of
    fabricating missing details. Cards include 1-click **Copy**, selectable text, streaming card
    dismiss `×`, Reduce Motion support, VoiceOver high-severity announcements, and automatic
    non-overlapping multi-monitor stacking (`TopRightHUDRegistry`) alongside Live Companion,
    Drive, Draft, and Agent panels. See [`docs/VOICE-AND-ADVOCATE.md`](docs/VOICE-AND-ADVOCATE.md).
- **Direct voice dictation & in-place selection rewrite (EN + বাংলা):** dictate straight into
  the focused text field with **0 LLM calls** (*"dictate see you at 5"*, *"type npm test"*), or
  highlight any text and transform it in place with **0 images** across **Studio Broker**,
  **T3 Pi**, and **T3 Maple** (*"make this shorter"*, *"fix grammar"*, *"make this more formal"*,
  *"translate this to Bengali"*). Writes directly via `AXSelectedText` (falling back to a
  clipboard-preserving `Cmd+V`) and is strictly blocked on password/secure fields by
  `AXSecureFieldGate`.
- **Ask about your screen:** *"what does this button do?"*, *"where do I click to
  export?"*, *"explain this error."*
- **Ask about an open webpage (below the fold, no scrolling):** with **Safari**,
  **Chrome**, **Brave**, **Edge**, **Arc**, **Orion**, **Firefox**, or **Dia** in
  front (or visible behind LocalClicky's panel / named in your question), ask
  *"based on this webpage, how do I configure X?"*, *"summarize this article"*,
  or *"what does the bottom of this page say about pricing?"*. LocalClicky reads
  the full document text locally through macOS Accessibility without scrolling
  (skipping password fields) and answers primarily from the page plus the model's
  own knowledge across **Studio Broker**, **T3 Pi**, and text-only **T3 Maple**.
  Add explicit web phrasing (*"check online too"*, *"compare this page with the
  web"*) — or turn on the opt-in **Auto web search on page questions** toggle in
  the panel (off by default, 100% local) — to supplement the open page with live
  web search results (falling back cleanly to the page alone if the web lookup
  fails). To troubleshoot Accessibility page reading without invoking any model,
  run `swift run localbrain-harness --probe-browser-page` (optionally pass a
  browser name like `safari` or `chrome`).
- **Live activity status:** while LocalClicky works on a turn, a live status pill
  appears beside the spinning blue cursor and in the menu-bar panel's header +
  activity strip — e.g. `Reading Safari page…`, `Read Safari (8.2k chars) · Thinking…`,
  `Reading circled area…`, or `Searching the web…` — with distinct **LOCAL** (blue)
  vs **WEB** (amber) badges so you always know what it is doing and whether a step
  is on-device or online.
- **Top-center Chat History notch (text + voice chat):** a slim dark-glass pill
  (`176 × 24` pt) sits dead-flush with the top-center display edge (`screen.frame.maxY`,
  `constrainFrameRect` passthrough, `.mainMenuWindow + 3`, `safeAreaRegions = []`, seamless
  `y = 0` bezel). Hover to open a `468 pt`-wide scrollable 50-turn transcript showing live-streaming
  replies (stripped of internal thinking and control tags, with `You` / `You · Typed` /
  `You · Live` source badges, engine/route/latency/timestamp badges, emerald
  **`⚡ Local · 0 LLM`** badges on zero-LLM routes, per-message **Copy**, **Copy All**,
  **Pin**, and 2-tap **`Clear?`** confirmation), or **click the collapsed pill or
  bottom composer bar to type messages directly** alongside `Control + Option` voice
  and Continuous Live Companion. Typed messages run through the **exact same unified
  pipeline** across **Studio Broker**, **T3 Pi**, and **T3 Maple** (Chat, Screen/OCR,
  Safari/Browser Page Q&A, Pointing/Clicking, 2D Sketch, 3D Visual Stage, Web Lookup,
  Computer Use/Drive, Drafts, Bear Notes, Spotify, Timers, Bengali/English, and
  Self-Introspection). The composer bar includes a compact **Mic** button, a multiline
  **`1...4`-line composer** (`Return` sends, `Escape` blurs and restores focus to the
  frontmost app), **Speak Aloud** toggle (**silent by default** when typed so
  meetings/quiet rooms stay quiet, 1-click toggleable), and **Send / Stop**.
  Focus-safe click-to-type (`.nonactivatingPanel`, `canBecomeKey = true`,
  `becomesKeyOnlyIfNeeded = true`, `canBecomeMain = false`) ensures hovering, scrolling,
  or clicking `Copy`/`Pin`/`Clear?` never steals focus from Safari, Xcode, or Zoom;
  auto-collapse pauses while pinned, focused, holding unsent draft text, or streaming.
  Excluded from screen shares (`sharingType = .none`, matching the menu-bar popover and
  every LocalClicky overlay) and toggleable anytime via **Top-center chat history notch**
  in **Overlay & Web** (default **ON** — or ask *"can I type to you?"* / *"how do I see
  my chat history?"*).
- **Ask anything else** (no screenshot needed): *"what's 12 times 8?"*, *"write me
  a haiku about tabs"*, follow-ups like *"now add two to that."*
- **Mark the screen and ask** (hold the keys and draw a circle, a line or a scribble
  on the thing while you speak): *"what is this?"* names it ("that's the ..."), one
  short answer. Any other question about the marked area is read from inside it:
  *"go into detail"*, *"what does this say"*, *"how many lines changed here"* quote
  the exact words and numbers, in two to four sentences. On-device Apple Vision OCR
  (`VNRecognizeTextRequest`, 100% local) also extracts text inside your yellow
  circle/underline and from the active screen, so even text-only models (including
  **T3 Maple** / `pi-maple`) can read what you circled and answer questions about your
  screen alongside **Studio Broker** and **T3 Pi**.
- **Find a window or an app:** *"point out where the chat window is"*, *"find out
  where the chat window is"*, *"point at the mail app"*, *"point out claude window"*
  (the article is optional) fly the cursor to the middle of that window's title bar.
  After the model answers, the app moves the point onto the real thing: for a window
  request, the title bar of the window whose title or app name matches what you asked
  for, else (for a pick on the menu bar) the frontmost window, else the window that holds
  the point, else the nearest one within 60 points; with none of those the point stays,
  so a Dock icon of an app with no window is left alone. For a control request, the
  Accessibility element under the point if its name matches what the model said (never
  a text field's contents, never a container or anything bigger than 400 by 300 points),
  else the best match within 120 points, else the point stays. This adds at most about
  150 ms. *"The chat window bar"* (also box, input, composer, search bar, sidebar) asks
  for the control, not the window; *"the title bar of the chat window"* is a window
  request, while *"the menu bar"* is a control. Each pointing request is its own turn: it does not
  carry earlier answers along, but a follow-up with no object of its own (*"point out
  to me again"*, *"point to it"*, *"show me again"*, or a bare *"again"* or *"that
  one"* right after a pointing turn) reuses the object of the last request.
- **Ask it to draw** (turn on **Let Clicky draw (beta)** in the panel): *"draw tic tac
  toe on the screen"* puts an empty board in the middle of the screen and says so out
  loud. Say the moves to get them drawn (*"with an x in the center and an o in the top
  left"*, *"x top right and o bottom left"*); *"a game in progress"* or *"with some
  moves"* brings back the old demo board. It also draws a box, line, arrow, circle,
  triangle, star, smiley, cross or check mark (*"draw a smiley face"*); anything else is
  drawn by your **Text (chat) model** with no screenshot needed — so it works identically
  across **Studio Broker**, **T3 Pi**, and text-only **T3 Maple** — as an animated step
  sketch: *"draw a house"* is one step, while *"sketch this out"*, *"draw this out"*,
  *"visualize how DNS works under the hood"*, *"map out my morning routine"*, or
  *"illustrate how a heart pumps blood"* take up to six (conversational follow-ups like
  *"sketch that out"* automatically carry your last two chat exchanges). Each step speaks
  one short sentence while its strokes draw sequentially in smooth, organic hand-drawn
  curves with a trailing second ink pass, 5 semantic colors, delayed glass fills/labels,
  120 FPS motion effects (`flow`, `pulse`, `move`, `orbit`), an auto-framed dark-glass
  backdrop, the blue cursor tracing the active pen tip, and a floating controls pill
  (**Pause/Play**, **Replay**, **Keep**, **Esc**). At most 24 shapes and 12 motions in
  all, with short labels (up to four words). Without a drawing word, *"how do i parallel
  park"* and *"show me how to reset my password"* stay ordinary questions. Besides
  draw, sketch, doodle, diagram, illustrate, visualize and map out, the verbs put, place,
  make, show me, give me, add and create work when what follows is just one of those
  named template figures, with at most a board word, a placement, a size or a move
  (*"put a tic tac toe on the bottom left of my screen"*); *"make a note"*, *"add a
  reminder"*, *"show me the box score"* and *"show me the star wars trailer"* are never
  a drawing.
  Placement and size are read from the words: one of nine regions (top left, top, top
  right, left, middle, right, bottom left, bottom, bottom right, with corner, upper,
  lower and centre/center accepted) and small or big, kept fully on screen, and the
  spoken sentence names the real place ("in the bottom left of your screen"). Placement
  and size apply to the app's own figures only; a freeform drawing stays in the middle.
  The figure stays 20 seconds after it finishes speaking. Say *"clear that"*, *"clear
  the tic tac toe"* (any spelling speech to text gives it: *"tictac"*, *"tic-tac-toe"*),
  *"clear the board"* or *"erase the star"* (any figure name) to take it down, or press
  the keys again. A clear after the 20 seconds have passed says *"nothing is drawn right
  now."* and does not turn into a chat question. A drawing turn is recorded in the
  conversation as a short note such as "(drew a star)", never as its spoken sentence,
  so a later chat turn cannot recite a drawing that is gone. Words that point at
  something on the screen (*"draw a box around the error"*, *"circle the save button"*)
  still mark that thing instead.
- **Keep a sketch and grow it** (drawing on): say *"keep it"*, *"keep that"*, *"pin it"*, *"leave it
  on screen"* or *"don't clear it"* within the 20 seconds, or put it in the request (*"sketch and keep
  how to parallel park"*, *"draw a house and keep it"*), and the sketch stays until you say *"clear"*
  (a key press does not clear it; quitting the app does; it is never saved). With a sketch kept,
  *"add the curb"*, *"label the car"*, *"show the next step"* or *"draw the stop line too"* sends the
  kept marks to the model as data and draws only what is new over them (up to six steps and 24 marks
  each time), *"undo that"* or *"undo the last part"* takes the last addition away (the first sketch
  is cleared), and *"describe the sketch"* or *"what did you draw"* reads the steps back from the
  record with no model. The kept marks are in their own click-through window, built to stay out of
  screen sharing and out of the screenshots the model sees (see docs/ARCHITECTURE.md), with a small
  pill under the sketch that reads *"Kept. Say clear to remove."* (it goes with the sketch and is
  not read out; VoiceOver already hears the spoken confirmation). With no sketch kept,
  these words do what they always did, and *"keep it"* says *"nothing is drawn right now."*
- **Interactive 2D & 3D Visual Stage (100% offline)** (drawing on): ask for a dynamic
  simulation, animation, or 3D visualization — *"simulate a double pendulum"*, *"animate
  bubble sort"*, *"visualize easing curves"*, *"visualize a 3D torus"*, *"plot a 3D saddle
  surface"*, *"visualize how a V8 engine looks"*, *"show how a jet turbine works"*,
  *"visualize a human heart cutaway"*, or *"show me how an F-35 hovers in 3D"* — and
  LocalClicky opens a floating, non-activating dark-glass stage window centered on your
  active display (`820×520` for 3D, clamped to the screen's visible frame). **Choosing 3D
  vs 2D:** say **"do a 3d rendering of …"**, **"give me a 3d rendering of …"**, **"in 3D"**,
  or **"3D …"** (e.g., *"do a 3d rendering of a cat"*, *"show me a 3D house"*, *"sketch a 3D
  guitar"*, *"build a 3D model of a chair"*) to render any object in 3D (while plain 3D
  questions stay on `.text`); physical, mechanical, anatomical, and geometric subjects
  automatically use 3D; say **"in 2D"** or **"flat diagram"** (e.g., *"sketch a V8 engine in
  2D"*) to force a 2D hand-drawn sketch instead. Your local **Text model** (working identically across **Studio Broker**, **T3
  Pi**, and text-only **T3 Maple**, with zero screenshots and a `3600`-token budget for
  3D) narrates what is happening out loud while rendering a self-contained
  HTML/SVG/CSS/Canvas2D/WebGL scene inside a zero-network `WKWebView` locked down by
  strict CSP (`default-src 'none'`), static HTML sanitization, content-rule blocking, and
  neutralized network APIs. Just like 2D sketching, **3D scenes stream and assemble
  progressively in real time**: an orbiting 3D blueprint grid appears right away and each
  part sketches in from **blueprint wireframe → solid PBR materialize** as the model
  generates it (and clicking **Replay** always replays the progressive draw-in from 0%).
  Built-in offline helpers include `window.LCInk` (Rough-style 2D hand-drawn SVG) and
  **`window.LC3D`** (zero-dependency hardware-accelerated WebGL1 PBR/Blinn-Phong 3D
  renderer with automatic Canvas2D Painter's Algorithm fallback, GPU depth testing,
  two-pass opaque + translucent cutaway rendering, smooth crease-angle normals,
  metallic/roughness/emissive/Fresnel-rim shading, hierarchical `createGroup` transforms,
  16 primitives including `addBox`/`addGear`/`addCapsule`/`addTube`, Retina HTML 3D
  callout labels, and built-in `addToggle`/`addSlider` HUD controls). Only the header bar
  drags the window, so dragging anywhere on the canvas orbits the 3D scene smoothly; scroll
  to zoom, double-click or click **Reset View** to reset the camera, use the toolbar to
  **Play/Pause**, switch speed (**0.5× / 1× / 2×**), **Replay** from scratch, or press
  **Esc** / say *"close the visual"* to dismiss it (Reduce Motion starts paused).
- **Get an answer as text** beside the cursor: *"give me Martin Luther King's
  birthday in text"*, *"give text."* — a tight, honest answer in the blue bubble.
- **Look something up online** (the one opt-in internet feature): *"what's the
  latest on the mars mission online"*, *"search the web and tell me who won."*
  It shows *"checking the web…"* while it fetches, then answers — see
  [Internet](#internet-the-one-opt-in-online-feature).
- **Tell it to do things** (see [Actions](#actions-what-it-can-do) below):
  *"open a new tab and go to gmail"*, *"launch spotify"*, *"copy your answer."*
- **Mode picker** (in the panel): **Vision** (default — sees your screen and can
  point) or **Text** (faster, no screenshot, for general questions).

On the **very first launch**, LocalClicky introduces itself in the blue text
beside your cursor (how to activate it), then cracks one quick, screen-aware joke
about whatever you're doing — and that's the whole "onboarding." No video, no music.

## Actions (what it can *do*)

Beyond answering, LocalClicky can take a few **deterministic, on-device** actions.
These are intentionally not "let a 3B model click around your screen" — every
action is something safe and reversible that's resolved by exact rules, so it
either does exactly what you asked or tells you it couldn't. Nothing here can
submit a form, send a message, delete, or buy anything.

| Say… | What happens |
|---|---|
| "open a new tab and go to gmail" | opens the URL(s) in your default browser |
| "search for swift concurrency" | opens a web search |
| "search youtube for lofi", "coffee shops on google maps" | opens a scoped site search |
| "open my dashboard" (or any name you add as a custom site, see below) | opens the address you mapped to that name |
| "open gmail and start a draft" | opens a fresh Gmail compose window |
| "draft an email to bob@example.com in gmail saying i will get back to him", "draft a reply to bob in my gmail" | writes the body (the Studio model, `studio:clicky`; with the Studio off, your own words become the body and it says so), then opens the draft in Gmail (Chrome, `/mail/u/0/`) or Fastmail (a mailto link) without bringing the app forward. It never sends: it ends "it is not sent. press send yourself." A spoken address ("bob at example dot com") fills To; a name alone leaves To empty and says so. With no service named it asks "gmail or fastmail?" and takes your next word as the answer. "Use the current draft" fills the compose body already open in Chrome (after a yes on the card when it already has text), and "draft a reply to bob in my gmail" searches Gmail for bob, opens the message, presses Reply and fills the body, written to answer the message (the page text is quoted to the model as data). Both read the page, only after a 4 second check that Gmail's page can be read; when it cannot, you get a new draft and the spoken reason. No message from bob found: it says so and opens nothing. Fastmail replies are not done yet. |
| "write a note in bear: buy milk", "add buy flowers to my groceries note in bear" | creates or appends to a Bear note through Bear's own link, in the background, tagged `clicky`; says "added the note to bear." |
| "click send", "press the send button" | refused out loud, never clicked |
| "launch spotify", "open the notes app", "open terminal" | opens an installed Mac app |
| "next tab", "previous tab", "tab 1..9", "go back", "go forward", "zoom in", "zoom out", "reset zoom" | instant zero-LLM desktop navigation (`< 15 ms`, `0` model calls) |
| "scroll down", "scroll up", then "a little more" (within 15 s); "undo that", "redo that"; "double click", "right click"; "copy screenshot" | instant zero-LLM scrolling (stateful 15 s repeat after a confirmed local scroll), `Cmd+Z` / `Cmd+Shift+Z` undo/redo, pointer actions at cursor, or screenshot-to-clipboard — with strict non-hijack & `SendGuard` safety |
| "dictate see you at 5", "type npm test"; or highlight text + "make this shorter" / "fix grammar" / "translate this to Bengali" | direct dictation writes into the focused field at `0` LLM calls; selection rewrite transforms highlighted text in place at `0` images across all 3 engines (direct `AXSelectedText` + clipboard-preserving `Cmd+V` fallback, blocked on password fields by `AXSecureFieldGate`) |
| "copy your answer", "copy that to my clipboard" | copies the last spoken answer to the clipboard |

**Custom sites.** You can give a site your own spoken name, for example a dashboard on this Mac. It is a setting, empty by default, and nothing personal is built in. The name is what you say, the value is an http or https address; anything else is ignored. A speech-to-text spelling of a name is just another entry. Names are matched longest first, before the built-in sites.

```
defaults write com.localclicky.LocalClicky localClicky.customSites -dict "my dashboard" "http://127.0.0.1:9999/" "my dash board" "http://127.0.0.1:9999/"
```

Then "open my dashboard" opens that address. Use `defaults delete com.localclicky.LocalClicky localClicky.customSites` to clear it.

Browser navigation and app launching are exactly as safe as typing a URL or
double-clicking an app in Finder.

## Computer use (play a video)

Say *"go to youtube and play lucid dreams"* (or *"play lucid dreams on youtube"*) and
LocalClicky does it for you, in Google Chrome. It works in the background by default: Chrome
opens behind your current app and you can keep working. Add **"in the foreground"** (or *"bring it
up"*, *"so I can see it"*) to bring Chrome to the front and watch it happen.

1. It looks up your words on YouTube's search page (a plain request, the one the browser would
   make; nothing is opened yet) and picks the best match.
2. A card appears and asks *"Play this on youtube.com?"*, and it says the title of the video it
   picked out loud. Say **yes** or press **Return**. It asks every time.
3. Only then does Chrome open that video (in the background). If Chrome's page can be read
   (`10 s` background direct-open verify window, re-nudging web access once if `pageURL` is
   `nil`), it matches the target `videoID` across all Chrome windows, checks shallow tab-strip
   audio indicators (`Mute tab` / `Audio playing`, rejecting `Unmute`/`Muted`) alongside
   playback controls, and presses Play once if the page opened but the video did not start. If
   the page cannot be read, it says it opened the video and that it cannot tell whether it
   started. If the lookup fails, it falls back to opening the results page in Chrome and
   pressing the first result (a faint arrow shows where). The card lists each step in words.

To stop it at any point, press a talk key or the card's **Stop** button; in the foreground
you can also move the mouse or press any key. Say **no** or press **Escape** to decline; no
answer for 20 seconds counts as no. The card takes the keyboard only while it asks, and never
brings LocalClicky to the front. It also stops by itself after 45 seconds, or if the page leaves youtube.com. With VoiceOver on,
each step is announced to VoiceOver instead of spoken.

What it never does: no model reads the page (the plan is fixed and the result is chosen by
rules), nothing leaves your Mac except that one search request (only the words you said, no cookies, no account,
no screen or voice data), it never types into or reads a password field, and the page's
text is never read out loud, except the title of the video it asks about. It presses one video link and, if needed, one Play button, and
nothing else.

It needs **Google Chrome** and the **Accessibility** permission (the same one the hotkey uses).
How it works: [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md), "Computer use: play a video".

## Computer use & Drive mode (multi-step)

For multi-step workflows across macOS apps and browser pages, LocalClicky runs one unified
Computer Use pipeline across **Studio Broker**, **T3 Pi**, and text-only **T3 Maple**:

- **Built directly into Talk & Live Companion (no separate shortcut):** just speak naturally
  on Talk (**Control + Option**) or Continuous Live Companion (**Shift + Control + Space**)
  — e.g., *"do this for me"*, *"do that for me"*, *"go ahead and …"*, *"scroll down and fill out
  the contact form at the bottom"*, *"fill out the form at <url>"*, *"fill out …"*,
  *"type … into …"*, *"sign in to …"*, *"download … from …"*, *"upload … to …"*,
  *"drive …"*, or multi-step chains like *"open Safari and search …"* / *"open Notes and
  type …"*. Single-shot deterministic actions (*"open spotify"*, *"open gmail"*,
  *"draft an email..."*, *"play X on youtube"*) are never hijacked.
- **Speculative PTT prefetch & Hybrid `Vision + AX` / `AX-only`:** speculative Push-to-Talk
  AX + browser `pageHost` + screenshot prefetch (`SpeculativePrefetchPolicy` `<= 3.0 s` TTL,
  blocked-app exclusion, `DriveInitialPrefetch`) gives **`0 ms` Step-1 observe** on Drive
  runs, backed by concurrent `async let` `DriveAgentRun.observe()` on subsequent steps. Each
  step harvests an indexed Accessibility table (`[e1]..[eN]` in reading order, skipping password
  fields) via a single-IPC batched `AXSnapshotReadCache` + adaptive `AXSettlePoller` (with fast
  `60 ms / 120 ms` settle on confirmed typing and empty `nil` `kAXValueAttribute` web-input
  support in `AXBackend.type`) so the model can target real controls directly (`click_ref` /
  `type_ref`, native `AXMenuBar` `menu` execution, plus `drag`, `hover`, `double_click`,
  `right_click`, targeted `scrollAt`, and `"submit": true`), pinning `preferredTargetBundleID`
  after background `open_url`. Vision models on **Studio Broker**
  or **T3 Pi** — including first-class **`Holo-3.1-35B-A3B`**, `Qwen3.6` / `Qwen3.5`, `UI-TARS`,
  `OS-Atlas`, `UGround`, `ShowUI`, `Aria-UI`, and `GTA1` (`[0, 1000]` normalized coords, `0.0`
  temperature, XML `<tool_call>` / direct JSON / 4-element bbox support, and conditional 2-pass
  crop-zoom when AX snap misses) — receive both the screenshot and `[e1]..[eN]` refs; text-only
  models like **T3 Maple** skip screenshots (`0` images) and drive macOS apps and browser
  pages cleanly through AX refs, native `AXMenuBar` items, and `open_app`, `open_url`, `key`,
  `scroll`, `wait`, `ask_user`, and `done`.
- **System-1 fast choice (`SystemOneDecisionClient`, `DriveFastChoiceSelector`):** non-typing,
  non-scrolling, non-form click turns run a pure-Swift **Top-32 pre-shortlister**
  (`DriveFastChoiceSelector.shortlistCandidates`: up to `500` AX elements → top `32` in
  `~1.1 ms`, preserving original `[eN]` refs + `"__escalate__"`), then evaluate under the
  Balanced threshold (`confidence >= 0.72`, `margin >= 0.20`) via two zero-cloud local lanes
  (`ModelPreferences.systemOneBackendMode`: `.auto` default, `.sidecarOnly`, `.omlxLogprobs`,
  `.off`), fast-skipping forms and scroll requests:
  - **Lane A (optional loopback sidecar):** `POST /v1/systemone` on `127.0.0.1:8311`
    (`scripts/run-systemone-sidecar.sh` targeting `omlab/VLX-Decide-1.0-2B` by default, with
    opt-in `--model d1-2b --trust-remote-code` for `LiquidAI/d1-2B`, `--model valen` for
    `Valen-Decision-1.5`, plus `Cloudflare/clef-2` / `openjev/OpenJev-2`; rejects non-loopback
    hosts and ports `3773`/`3774`).
  - **Lane B (zero-extra-VRAM pinned `oMLX` 1-token `logprobs`):** queries already-pinned
    Studio `oMLX` `gemma-4-e4b-it-OptiQ-4bit` (`6.39 GB`, `enable_thinking: false`, full top-k
    probability mass normalization, `0` model evictions, `maxNonPinnedResident = 1` intact). Under
    `.auto`, **T3 Maple** (`pi-maple`) clamps to `.sidecarOnly` (`0%` Studio load). Shows a subtle
    `"System-1 · XX ms"` phase badge in `DriveRunPanel` with zero new UI drawers/hotkeys/windows
    and full `RiskGate`/`SendGuard` parity.
- **Streaming line-action execution & multi-field form batching:** `StreamingActionLineParser` +
  `ActionAdapter.parseActionLine` + `AgentWorld.askModelStreaming` execute streamed compact
  one-line actions (`click_ref e3 "Compose"`, `type_ref e4 "text" submit`, `key cmd+f`,
  `menu "File > Export..."`, etc.), NDJSON, and legacy JSON/XML line-by-line during model decode
  (up to **`6` actions/turn**, cutting 3-action batch TTFA by **`-66.7%`** [`352 ms` live E2E
  form-fill TTFA] and LLM round-trips by **60%** on 5-step tasks). `DriveModelInput.userText` +
  `ComputerUsePrompts` enforce compact multi-field form batching (*"no prose"*, *"NEVER click
  Send/Submit -> done"*), optionally inject local `personalQuickFacts` for non-sensitive fields,
  strip `<think>`/`<thought>` tags, halt mid-stream on validation errors (`haltedOnError`), halt on
  consecutive refusals (`refusedChannelTurnsInARow`), and enforce strict per-action `RiskGate`,
  `SendGuard`, foreground, and target-unchanged checks. `DriveLoopGuard` (clock-masked &
  ref-stripped signatures, stuck-repeat / 2- & 3-cycle oscillation detection, empty-scroll reverse
  hints), `historySteps = 6`, specific parse-error feedback, and **10 built-in App/Site `SKILL.md`
  spatial hints** (Xcode, Safari, Chrome, Finder, Mail, Gmail, GitHub, Slack, Figma, Terminal —
  overridable via `~/Library/Application Support/LocalClicky/app-skills/*/SKILL.md`, with a 1-line
  **App Skills** row + **Open Folder** button in the Drive drawer) keep runs fast and accurate
  across all three backends.
- **Per-App Trust Policies, mid-flight Steering/Pause/Undo, Freefall safety & live Drive HUD:**
  every action passes through `RiskGate` and `SendGuard`, never allows shell/AppleScript execution
  or blocked system/password apps, and asks explicit consent on the floating `DriveRunPanel` card
  (**`"Yes (Return)"`** / **`"No (Esc)"`** with a live timeout countdown bar). Soft-ask cards
  offer **`Always in <App>`** (`DriveTrustPolicy`, host-scoped for web pages, revocable as
  chips inside the Drive drawer; `SendGuard`, passwords, payments, delete, and blocked apps
  remain architecturally non-overridable). While a run is active, `DriveRunPanel` shows compact
  active-only telemetry (`Step N / M`, `Batch i/k`, `System-1 · XX ms`,
  `Refining target · crop-zoom…`, `Background AX` / `Foreground` / `Dry-Run`, `Skill: <Name>`)
  alongside live **Pause / Resume**, **Steer**, and **Undo** controls (`AgentDirective`). Global
  **`Drive dry-run (plan only)`** displays unmistakable amber **`DRY-RUN · NO CLICKS`** badges
  across the popover, Drive HUD, and dashed amber `GhostPointerWindow`. Embedded newlines
  (`\n`/`\r`) or tab-then-submit payloads inside `type`/`type_ref` always require explicit
  non-trustable consent (`RiskGate` + `DriveTrustPolicy`), **`DoubleEscapeKillSwitch` (pressing
  `Esc` twice within `1.0 s`)** acts as an always-on panic kill switch across both background and
  foreground Drive, Draft, and Media runs (calling `DriveInputExecutor.releaseAllHeldInputs()` to
  roll any in-flight drag back to its starting point before `.leftMouseUp`), and foreground runs
  also stop immediately on any user key or mouse movement according to your
  **`InterlockSensitivity`** preset (`Sensitive` 5 pt / `Standard` 12 pt / `Drift-tolerant`
  16 pt).

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) ("Unified cross-backend Computer Use &
Drive mode"), [`docs/architecture.html`](docs/architecture.html) (interactive 6-layer architecture &
benchmark explorer), [`docs/benchmarks/live-e2e-studio-baseline.json`](docs/benchmarks/live-e2e-studio-baseline.json),
[`docs/benchmarks/system-one-fast-drive-eval.md`](docs/benchmarks/system-one-fast-drive-eval.md),
[`docs/benchmarks/cua-hybrid-baseline.md`](docs/benchmarks/cua-hybrid-baseline.md),
[`docs/plans/system-one-fast-drive-plan.html`](docs/plans/system-one-fast-drive-plan.html),
and [`docs/plans/computer-use-unified-plan.md`](docs/plans/computer-use-unified-plan.md) for details.

## Internet (the one opt-in online feature)

LocalClicky is local-first, but a few questions genuinely need the live web
("what's the latest on X", current events). When — and **only** when — you ask
with an explicit internet phrasing (*"…online"*, *"what's the latest…"*, *"search
the web and tell me…"*), it fetches results through a web reader, has your **local**
model summarize them, and speaks the answer. While it's fetching, the blue text
reads *"checking the web…"* so it's always obvious this is the single moment
LocalClicky reaches outside your Mac. Every other turn stays 100% local. For
questions about an open browser page, you can also explicitly ask to *"check online
too"* — or enable the opt-in **Auto web search on page questions** toggle (off by
default) in the panel's **Overlay & Web** drawer — to combine the open page with
live web search results (still flagged with *"checking the web…"*). (If you
have the [`agent-reach`](https://github.com/Panniantong/agent-reach) CLI installed,
it's detected; the built-in path needs nothing extra. See
[`docs/agent-reach-spike.md`](docs/agent-reach-spike.md).)

## Use your own models and engines

LocalClicky supports three local engines and lets you assign a different engine
and model (or custom `ModelProfile`) to each role from the menu-bar panel's
**Models** section:

- **Studio Broker** (default, `http://127.0.0.1:8895/v1`) — loopback OpenAI-compatible
  server discovered automatically via `/v1/models`.
- **T3 Pi** (`~/.local/bin/pi-t3`) — warm JSON-RPC worker (LaunchServices-safe `PATH`,
  proactively pre-warmed when actively configured, and caches warm-session model/thinking state
  across turns to avoid Turn-1 spawn lag and redundant RPC round-trips).
- **T3 Maple** (`~/.local/bin/pi-maple`) — warm JSON-RPC worker scoped to your
  configured project directory (`PiHarnessRuntime.resolvedMapleDirectory` validated via
  `isAllowedMapleWorkingDirectory`, LaunchServices-safe GUI `.app` `PATH`, `10 s`/`15 s`
  cold-start timeouts, proactively pre-warmed only when actively configured, with the same
  warm-session RPC caching and full English/Bengali parity including opt-in web search).

Per-role pickers:

- **Text model** — reasoning when the screen isn't needed, plus conceptual sketches
  and the offline Visual Stage (no screenshot required).
- **Vision model** — sees the screen using vision-capable models when available, or
  **`On-device OCR + Page AX`** (`0` images) with selectable text models on text-only
  backends (including **T3 Maple**).
- **Pointing model** — grounds UI elements (`[POINT]`), screen clicks, and point-then-draw
  marks using vision/grounding models (tagged **`· Grounder`** for dedicated grounders) when
  available, or **`AX + On-device OCR`** (`0` images) with selectable text models on text-only
  backends (including **T3 Maple**).
- **Drive model** — powers Drive mode and voice-triggered Computer Use. Supports both
  vision-capable models (`Vision + AX`, screenshot + `[e1]..[eN]` AX refs) and text-only
  models such as **T3 Maple** (`AX-only`, zero screenshots, when Accessibility permission
  is granted).

Secondary settings (`Voice & Language`, `Silent Advocate & Answer Cue`, `Computer Use (Drive)`,
and `Overlay & Web`) live in `@AppStorage`-persisted collapsible drawers with live status chips
inside the screen-share-invisible (`sharingType = .none`) `348 pt` menu-bar popover. Use
**New Profile** (`ModelCreatorSheet`) in the panel to save custom system prompts, thinking
levels, screenshot edge caps, and role assignments (including **`Drive`**) per engine, and
**Reset** to restore defaults.

Inspect discovered engines and models from the terminal:

```bash
swift run localbrain-harness --providers
swift run localbrain-harness --ping studio-broker
```

## Permissions (all local)

| Permission | Why |
|---|---|
| Microphone | hear your push-to-talk voice (transcribed on-device) |
| Accessibility | detect the global Control+Option hotkey |
| Screen Recording | screenshot your screen for the vision model via ScreenCaptureKit |

## Architecture

```
push-to-talk (⌃⌥, CGEvent tap)
  → Apple Speech (on-device STT)
    → ConversationRouter ──► action?  (browser / app / clipboard)        → on-device
                         ├─► give-text                                    → concise answer in blue text
                         ├─► web-reach (opt-in, "…online")                → Jina read → local model summarizes
                         └─► question →
       ScreenCaptureKit screenshot (only if the screen is relevant)
         → InferenceProvider (Studio Broker / T3 Pi / T3 Maple)
                  ├─► describe turn → vision model                       ◄─ local
                  ├─► point turn    → grounding model ([POINT])          ◄─ local
                  └─► text turn     → text model (no screenshot)         ◄─ local
           → PointingTagParser → screen-coordinate mapping
             → blue cursor overlay flies to the element  +  neural voice speaks
```

- **`Sources/LocalBrainKit/`** — the no-UI "brain": `InferenceProvider` clients
  (`OpenAICompatClient` for Studio Broker, `PiHarnessClient` for T3 Pi / T3 Maple),
  the format-robust `[POINT]` parser, the conversation router, the browser/app
  command planners, prompts, `ModelProfileStore`, and `WebReachTool` (the opt-in web
  lookup). Unit-tested and exercisable headless.
- **`Sources/LocalClickyActions/`**: the action layer for computer use: reads a Chrome page
  through Accessibility and presses a link or button in the background.
- **`Sources/LocalClicky/`** — the menu-bar app (SwiftUI/AppKit): blue cursor
  overlay, push-to-talk pipeline, panel UI, screen capture, neural TTS, the app
  launcher, and `CompanionManager` (the state machine that wires it all together).
- **`Sources/localbrain-harness/`** — a CLI that runs the whole local pipeline
  against the configured local engines, so you can verify it works without the GUI.

See [`docs/ARCHITECTURE.md`](docs/ARCHITECTURE.md) for the full pipeline.

## Verify the brain without the GUI

```bash
swift test                                                # 1,450/1,450 offline unit tests (1,414 LocalBrainKitTests + 36 LocalClickyActionsTests)
swift run localbrain-harness --selftest                  # unit checks: parser, router, prompts, safety
swift run localbrain-harness --providers                 # probe Studio Broker, T3 Pi, and T3 Maple
swift run localbrain-harness --ping studio-broker        # live streaming turn against Studio Broker
swift run localbrain-harness --drive-sim                 # headless AgentLoop + DriveModelGuard simulation (Vision+AX & text-only Maple AX-only)
swift run localbrain-harness --cua-bench                 # offline Hybrid CUA & System-1 benchmark (Suites 1-6, 33/33 PASS, 0.0 px Holo Retina, 1.12 ms Top-32 shortlist, -66.7% streaming TTFA)
swift run localbrain-harness --live-e2e --backend studio-broker  # 13/13 PASS live Skydive + Hey Clicky E2E (91 ms/413 ms System-1, 3.6 px Retina pointing, 24-primitive 3D cat, 352 ms TTFA form fill, multi-app, injection, Bengali, Advocate, Answer Cue, rewrite, 0-leak TTS; docs/benchmarks/live-e2e-studio-baseline.json)
./scripts/self-test-loop.sh                              # autonomous offline + live --backend all (Studio Broker + T3 Pi + T3 Maple) self-test & regression diff loop
swift run localbrain-harness --visual-probe studio-broker # live Phase 1 & Phase 2 (2D/3D) visual probes (or pi-maple / pi-t3)
swift run localbrain-harness --probe-browser-page        # zero-model local AX browser page read diagnostic (optional filter: safari|chrome|…)
swift run localbrain-harness --webreach "latest mars news"  # the opt-in web tool, end-to-end
```

## Credit & license

LocalClicky is a local-first remix of Farza's [Clicky](https://github.com/farzaa/clicky),
MIT licensed, same as the original. The blue cursor overlay, menu-bar UX, and
push-to-talk pipeline are derived from that codebase; the inference, voice,
vision, and action layers were rebuilt to run entirely on-device.
