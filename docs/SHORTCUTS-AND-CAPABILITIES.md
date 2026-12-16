# LocalClicky — Shortcuts, Modes, Capabilities & Engine Limitations

A quick, complete reference for every keyboard shortcut, voice trigger, operating mode, and per-engine capability across **Studio Broker**, **T3 Pi**, and **T3 Maple**.

> **Interactive Offline Docs (No Server Required):** [`features.html`](features.html) (Interactive Feature & Usage Atlas, searchable catalog & live route simulator) · [`index.html`](index.html) (Visual Hub) · [`architecture.html`](architecture.html) (Architecture & Benchmarks) · [`course.html`](course.html) (5-Module Course)

---

## 1. Keyboard Shortcuts & Configuration

LocalClicky listens through a listen-only global `CGEvent` tap (requires macOS **Accessibility** permission), so every shortcut works from any app without stealing focus. There are **3 unified shortcuts (+ `Escape` / `Esc × 2` kill switch)** — **Computer Use / Drive** is built directly into Talk and Continuous Live Companion with no separate Drive shortcut required.

| Shortcut (Default) | Mode / Action | Trigger Style | Where to Configure |
|---|---|---|---|
| `Control + Option` | **Talk / Dictation** — voice Q&A, screen & webpage reading, pointing, 2D/3D visuals, quick actions, and **Computer Use / Drive** (triggered automatically on natural voice requests) | **Hold to talk** *(default)* or **Press to start / stop** (tap-toggle) | Menu-bar panel → **Voice & Language** → Dictation trigger mode |
| `Shift + Control + Space` | **Continuous Live Companion** — hands-free two-way conversation + optional live screen watching, automatic echo gating, and **Computer Use / Drive** (triggered automatically on natural voice requests) | **Toggle** (press once to start, press again or speak a stop command to stop) | Menu-bar panel → **Live Companion** shortcut picker (`localClicky.liveCompanionShortcut`) |
| `Option + Shift + Space` | **Silent Conversational Advocate & Answer Cue** — 3 silent audio-only modes (**Coach** \| **Answer Cue** \| **Both**) in one screen-share-invisible (`sharingType = .none`), zero-audio (`tts_enabled = false`) HUD with 1-click mode switching in the panel or floating pill | **Toggle** (press once to start, press again or click **Stop** on the pill to stop) | Menu-bar panel → **Silent Advocate & Answer Cue** drawer (`localClicky.advocateShortcut`) |
| `Escape` *(single tap, no modifiers)* | **Universal Cancel / Dismiss** — cancels active dictation or in-flight response, stops speech immediately, clears transient on-screen marks/sketches, closes the Visual Stage, restores frontmost-app focus from the Chat History notch composer, and answers **No** on active consent cards | **Tap** (ignored when LocalClicky is completely idle and silent) | Built-in (non-remappable; ignores synthetic agent key events) |
| `Esc × 2` *(press `Escape` twice within `1.0 s`)* | **Global Panic Kill Switch (`DoubleEscapeKillSwitch`)** — emergency abort across both **background** and **foreground** **Drive**, **Draft**, and **Media** runs; immediately halts execution and calls `DriveInputExecutor.releaseAllHeldInputs()` to roll any in-flight drag back to its starting point before `.leftMouseUp` | **Double-tap** (always armed during active Drive, Draft, and Media runs, even when foreground interlocks are inactive or paused) | Built-in (non-remappable; ignores synthetic agent key events) |

> **Screen-Share Privacy & Collapsible Panel Drawers:** Both the `348 pt` menu-bar popover (`MenuBarPanelManager`) and `CompanionResponseOverlay` set `sharingType = .none`, giving full screen-share invisibility parity across the popover and every floating HUD/overlay. Secondary settings (**Voice & Language**, **Silent Advocate & Answer Cue**, **Computer Use (Drive)**, and **Overlay & Web**) live in `@AppStorage`-persisted collapsible drawers with live status chips, consistent `.controlSize(.mini)` switches, `· Grounder` badges, a 1-line **App Skills** row with **Open Folder**, and WCAG AA `DS.Colors.textTertiary`. `ModelCreatorSheet` also exposes the **Drive** role toggle alongside Chat, Vision, and Grounding.

### Configuring Talk / Dictation Mode (`Control + Option`)

Open the LocalClicky menu-bar panel → **Voice & Language** and choose between:

- **Hold to talk** *(default)* — Hold `Control + Option` while speaking, release to send.
- **Press to start / stop** *(tap-toggle)* — Tap `Control + Option` once to start listening, tap it again to stop and send (ideal for longer questions or Bengali dictation).

### Configurable Shortcut Presets & Conflict Rules

The two remappable toggle shortcuts (**Continuous Live Companion** and **Conversational Advocate**) can each be assigned any of LocalClicky's built-in shortcut options:

- **Modifier-only:** `Control + Option`, `Shift + Function`, `Shift + Control`
- **Modifier + Space:** `Control + Option + Space`, `Shift + Control + Space`, `Option + Shift + Space`

#### Why Conflict Checking Exists (and Why the Defaults Never Collide)

Two shortcuts conflict (`BuddyPushToTalkShortcut.ShortcutOption.conflicts(with:)`) if:

1. **They are identical**, **or**
2. **A modifier + Space shortcut's modifiers are a superset of a modifier-only shortcut.** For example, `Control + Option + Space` conflicts with modifier-only `Control + Option` because pressing `Control + Option` triggers Talk immediately before `Space` is pressed.

The three default shortcuts are strictly conflict-free by construction:

- **Talk (`Control + Option`)** is modifier-only on `{Control, Option}` (and triggers Computer Use / Drive automatically on natural voice requests).
- **Live Companion (`Shift + Control + Space`)** uses `{Shift, Control} + Space` — does not contain `Option`, so it never trips Talk, uses a distinct modifier pair from Advocate (`Option + Shift + Space`), avoids macOS Finder's built-in "Searching This Mac" shortcut, and also triggers Computer Use / Drive automatically.
- **Advocate (`Option + Shift + Space`)** uses `{Option, Shift} + Space` — does not contain `Control`, so it never trips Talk.
- The two `+ Space` toggle shortcuts have distinct modifier pairs (`{Shift, Control}` vs. `{Option, Shift}`) so neither can trigger the other, and neither collides with `Control + Option` Talk or macOS Finder.

If you reassign a shortcut to one that collides with another active shortcut, LocalClicky disables the colliding trigger rather than double-firing two modes at once.

---

## 2. Capabilities & Limitations Matrix by Engine

LocalClicky supports three 100% local inference engines — **Studio Broker** (`http://127.0.0.1:8895/v1`, default), **T3 Pi** (`~/.local/bin/pi-t3`), and **T3 Maple** (`~/.local/bin/pi-maple`) — and lets you mix engines independently per role (**Chat**, **Vision**, **Grounding**, **Drive**, and optional **Advocate** override).

### How Text-Only Backends (Including T3 Maple) Handle Vision (`On-device OCR + Page AX`) and Pointing (`AX + On-device OCR`)

`pi-maple` (and any text-only model on Studio Broker or T3 Pi) advertises text-only input (`input: ["text"]`), so it does not accept raw image attachments. Rather than disabling screen awareness or cursor pointing, LocalClicky automatically grounds every screen, ink, webpage, pointing, clicking, marking, and Drive workflow using 100% on-device macOS APIs (`0` images sent to the model):

- **General screen questions (`Screen→OCR`)** — On-device Apple Vision OCR (`VNRecognizeTextRequest`) extracts screen text + frontmost app context (`0` images sent).
- **Circled / underlined screen ink (`Ink→OCR`)** — On-device Apple Vision OCR reads the tight crop around your ink mark plus nearby context (`0` images sent), even for short terms like `"headless node"`.
- **Safari & Chromium browser webpages (`Page`)** — Accessibility (`AXWebArea`) reads the full webpage text in document order, including sections scrolled below the viewport (`0` images sent).
- **Cursor Pointing, Clicking & Point-Then-Draw (`Point→AX+OCR` / `Click→AX+OCR` / `Draw→AX+OCR`)** — Combines Accessibility interactive controls (`AXBackend.interactiveElements`, mapped from Core Graphics global points into screenshot pixels via `ScreenMapping`) with deduplicated on-device Apple Vision OCR text boxes (`ScreenTextRecognizer.recognizeTextBoxes`) via `TextGroundingContext` (`0` images sent). The blue cursor, `[POINT]` parser, `PointSnapper`, real-click confirmation, and point-then-draw marks all work identically across all 3 engines.
- **Computer Use / Drive (`AX-only`)** — Runs `AgentLoop` using reading-ordered `[e1]..[eN]` interactive Accessibility refs (up to `3,600` chars per step) plus app/URL/key/scroll actions (`0` images sent).

In the menu-bar **Models** picker, Vision and Pointing list vision-capable models whenever a backend has them (automatically using native multimodal vision). When a backend only has text models (e.g. T3 Maple today, or text-only Studio Broker / T3 Pi), Vision displays **`On-device OCR + Page AX`** and Pointing displays **`AX + On-device OCR`**, with a working dropdown offering **`Auto`** plus every discovered text model on that backend (labeled `· OCR + AX` / `· AX + OCR`). You can still assign a vision-capable **Studio Broker** or **T3 Pi** model to Vision or Grounding anytime you want native image understanding for photos, colors, or unlabeled icons.

### Full Engine Capability Matrix

| Capability | Studio Broker (`127.0.0.1:8895/v1`) | T3 Pi (`pi-t3`) | T3 Maple (`pi-maple`) |
|---|---|---|---|
| **Voice Chat** | Full support (streaming TTS, thinking control, custom profiles) | Full support (warm JSON-RPC worker; proactive pre-warm when active & warm-session model/thinking RPC cache) | Full support (warm JSON-RPC worker, `0%` Studio GPU; proactive pre-warm when active & warm-session model/thinking RPC cache) |
| **Full Safari / Browser Page Q&A** | Full support (`AXWebArea` full-page text, below-the-fold, `0` images; Safari, Chrome, Brave, Edge, Arc, Orion, Firefox, Dia) | Full support (`AXWebArea`, `0` images) | Full support (`AXWebArea`, `0` images) |
| **Screen & Circled-Ink Reading** | Native VLM vision (`supportsVision` models) + **`On-device OCR + Page AX`** (`Screen→OCR` / `Ink→OCR`) when a text-only model is chosen | Native VLM vision (when a vision model is selected) + **`On-device OCR + Page AX`** for text-only models | **`On-device OCR + Page AX`** — automatic `Screen→OCR` + `Ink→OCR` + browser `Page` (`0` images); native vision automatically if image input is enabled |
| **Cursor Pointing (`[POINT:x,y]`), Clicking & Point-Then-Draw** | Full support — native grounding VLM (first-class `Holo-3.1-35B-A3B`, `Qwen3.6`/`3.5`, `UI-TARS`, `OS-Atlas`, `UGround`, `ShowUI`, `Aria-UI`, `GTA1` at `[0, 1000]` norm, `temperature: 0.0`, conditional 2-pass crop-zoom) + AX/titlebar snapping + App/Site `SKILL.md` hints, or **`AX + On-device OCR`** (`0` images) on text-only models | Full support — native grounding/vision model (including dedicated grounders + 2-pass crop-zoom + App/Site `SKILL.md` hints), or **`AX + On-device OCR`** (`0` images) on text-only models | Full support — **`AX + On-device OCR`** (`Point→AX+OCR` / `Click→AX+OCR` / `Draw→AX+OCR`, `0` images) via `TextGroundingContext` + `PointSnapper` + App/Site `SKILL.md` hints; native vision automatically if image input is enabled |
| **Zero-LLM Desktop Commands** | Full support (`< 15 ms`, `0` LLM calls: tabs, back/forward, zoom, scroll + 15 s `"a little more"` repeat, `"undo that"` / `"redo that"` [`cmd+z` / `cmd+shift+z`], bare double/right click, copy screenshot) | Full support (`< 15 ms`, `0` LLM calls) | Full support (`< 15 ms`, `0` LLM calls) |
| **Direct Voice Dictation & In-Place Selection Rewrite** | Full support — `.directDictate` (`"dictate ..."` / `"type ..."`) at `0` LLM calls; `.rewriteSelection` (`"make this shorter"`, `"fix grammar"`, `"translate this to Bengali"`, etc.) at `0` images in EN + বাংলা via `AXSelectedText` + clipboard-preserving `Cmd+V` fallback (`AXSecureFieldGate`-protected) | Full support (`0` LLM calls for dictation; `0` images for rewrite, EN + বাংলা) | Full support (`0` LLM calls for dictation; `0` images for rewrite, EN + বাংলা) |
| **2D Hand-Drawn Sketching** | Full support (`0` images, streaming step-by-step Rough-style strokes, 120 FPS motion, `Keep` / `Add` / `Undo`) | Full support (`0` images, full parity) | Full support (`0` images, full parity) |
| **Real-Time Streaming 3D WebGL Stage** | Full support (`0` images, offline `window.LC3D` WebGL1 PBR renderer, live primitive streaming & progressive draw-in) | Full support (`0` images, full parity) | Full support (`0` images, full parity) |
| **Computer Use / Drive** | Full support — **`Vision + AX`** (screenshot + `[e1]..[eN]` AX refs, speculative PTT AX + `pageHost` + screenshot prefetch for `0 ms` Step-1 observe, System-1 fast choice with pure-Swift Top-32 shortlist [`500 → 32` in `~1.1 ms`] via optional loopback `/v1/systemone` sidecar or zero-extra-VRAM pinned Studio `oMLX` `gemma-4-e4b-it-OptiQ-4bit` 1-token `logprobs` under Balanced `0.72/0.20` abstention, streaming line-action execution at `-66.7%` 3-action TTFA up to 6 actions/turn, multi-field compact form batching + optional `personalQuickFacts`, native `AXMenuBar` `menu` + `drag` + `hover`, `DriveTrustPolicy` `Always in <App>`, mid-flight Pause/Steer/Undo `AgentDirective`, live telemetry & `"System-1 · XX ms"` badge, amber `DRY-RUN · NO CLICKS` badges, global `Esc × 2` kill switch + safe drag rollback + newline/tab-submit `RiskGate` asks, `DriveLoopGuard`, adaptive `AXSettlePoller` + fast `60/120 ms` typing settle, App/Site `SKILL.md` hints, `InterlockSensitivity` presets) or **`AX-only`** for text models | Full support — **`Vision + AX`** or **`AX-only`** depending on selected model (same speculative prefetch, System-1 Top-32 shortlist & fast choice, streaming line-action execution, batching, `AXMenuBar`/`drag`/`hover`, trust policies, mid-flight Pause/Steer/Undo, telemetry, skills, and Freefall/`RiskGate` safety rails) | Full support — **`AX-only`** (`[e1]..[eN]` refs up to `3,600` chars + speculative PTT AX prefetch + System-1 Top-32 shortlist with `.auto` clamped to `.sidecarOnly` at `0%` Studio load + streaming line-action execution + native `AXMenuBar` `menu` + multi-action batching + `DriveTrustPolicy` + Pause/Steer/Undo + `open_app` / `open_url` / `key` / `scroll` + App/Site `SKILL.md` hints + global `Esc × 2` kill switch, `0` images) |
| **Bengali (বাংলা) Voice** | Full support (`Auto` prefers Studio Speech Server `127.0.0.1:8301` → on-device CPU Whisper + Bengali VITS) | Full support (`Auto` prefers Studio Speech Server `127.0.0.1:8301` → on-device CPU Whisper + Bengali VITS) | Full support (`Auto` uses on-device CPU Whisper + Bengali VITS directly; side-text fallback if voice weights are not installed) |
| **Silent Advocate & Answer Cue (`Coach` \| `Answer Cue` \| `Both`)** | Full support (`0` images, `tts_enabled = false`, `sharingType = .none` HUD, EN + বাংলা, Dual-World automatic speaker diarization via `ScreenCaptureKit` call audio + multi-member "Our Side" neural voiceprints up to 6 voices, parallel STT + speaker ID, Claims Ledger, live streaming Coach cards & tactical `AnswerCueMove` cue cards, 1-click Copy + `.textSelection(.enabled)` + dismiss `×` + `reduceMotion` + VoiceOver high-severity alerts, local Personal Facts, `TopRightHUDRegistry` non-overlapping multi-monitor stacking) | Full support (`0` images, full parity across all 3 modes) | Full support (`0` images, full parity across all 3 modes; ideal for `0%` Studio GPU live meeting coaching & prompting) |
| **Continuous Live Companion** | Full support (hands-free VAD, echo gating, optional live screen/page watching) | Full support (hands-free VAD, echo gating, optional live screen/page watching) | Full support (hands-free VAD, echo gating, live `Screen→OCR` + `Page AX` watching) |
| **Top-Center Chat History Notch (Text + Voice)** | Full support (`176 × 24` pt dark-glass pull-down notch dead-flush with `screen.frame.maxY` [`y = 0` top bezel, `safeAreaRegions = []`, `.mainMenuWindow + 3`] → `468 pt` scrollable 50-turn live-streaming drawer with `You` / `You · Typed` / `You · Live` & emerald `⚡ Local · 0 LLM` badges, `Copy` / `Copy All` / `Pin` / 2-tap `Clear?` confirm, `.pointerCursor()`, plus click-to-type multiline `1...4`-line composer bar with `Mic`, `Return`-to-send / `Escape` frontmost-app focus restore, silent-by-default `Speak Aloud` toggle, and `Send`/`Stop` running the unified pipeline; focus-safe `.nonactivatingPanel` + `becomesKeyOnlyIfNeeded = true` & `sharingType = .none`) | Full support (full parity, unified pipeline + engine/route/latency & `⚡ Local · 0 LLM` badges) | Full support (full parity, unified pipeline + engine/route/latency & `⚡ Local · 0 LLM` badges) |
| **Maple-Mode `0%` Studio GPU CPU Voice Default** | `Auto` STT/TTS checks Studio Speech Server (`127.0.0.1:8301`) first, then falls back to on-device CPU | `Auto` STT/TTS checks Studio Speech Server (`127.0.0.1:8301`) first, then falls back to on-device CPU | **`Auto` resolves strictly to On-Device CPU (`0%` Studio GPU / zero calls to `127.0.0.1:8301`)**; Studio Speech Server and Apple Built-In remain explicitly pickable if desired |

> **Automatic Failover & Cross-Harness Consistency:** When **Auto-failover to Maple** (`localClicky.autoFailoverToMaple`, enabled by default) is on, any Studio Broker or T3 Pi turn that is offline, overloaded, or stalls before its first token transparently fails over to T3 Maple for that turn without changing your saved preferences. Actively configured `pi-t3` / `pi-maple` workers pre-warm automatically on launch, engine switches, and Advocate / Live Companion start (never spawning unconfigured workers), reuse cached model/thinking state across turns, and propagate English/Bengali `responseLanguage` identically on opt-in web search (`webReach`) as on chat and Show Text turns.

---

## 3. Voice Triggers Quick Reference

### 3D WebGL Stage vs. 2D Hand-Drawn Sketching

Both run on the **Chat** role with **zero screenshots** (full parity across Studio Broker, T3 Pi, and T3 Maple) while **Drawing** is enabled:

| Goal | What to Say | Routing Result |
|---|---|---|
| **Force 3D for any subject** | *"do a 3d rendering of a cat"*, *"give me a 3d rendering of..."*, *"3d rendering of..."*, *"show me a 3D model of ..."*, *"visualize ... in 3D"*, *"build a three-dimensional ..."*, *"3D cutaway of ..."* | **3D WebGL Stage** (`window.LC3D`, interactive drag-to-orbit, scroll-to-zoom, progressive draw-in, `Play`/`Pause`/`0.5×`/`1×`/`2×`/`Replay`/`Reset View`; plain 3D questions stay on `.text`) |
| **Auto-3D mechanical / math / bio subjects** | *"show how a V8 engine works"*, *"draw a jet turbine cutaway"*, *"animate a solar system orbit"*, *"visualize gradient descent / DNA / human heart"* | **3D WebGL Stage** (built-in 3D domain detection) |
| **Force 2D native sketch** | *"draw ... in 2D"*, *"sketch a flat diagram of ..."*, *"two-dimensional architecture diagram of ..."* | **2D Hand-Drawn Sketch** on screen (unless paired with a simulation verb or explicit `"3D"`) |
| **Conceptual 2D sketch** | *"sketch this out"*, *"draw out how DNS works"*, *"map out this architecture"*, *"diagram what we just discussed"* | **2D Hand-Drawn Sketch** (streams step-by-step with narration; floating `Pause`/`Replay`/`Keep`/`Clear` pill) |
| **Template figures (zero LLM call)** | *"draw tic tac toe"*, *"draw a star"*, *"draw a smiley face"*, *"draw a checkmark"* | Instant deterministic 2D template sketch |
| **Manage an active/kept sketch** | *"keep it"*, *"add a cache layer"*, *"undo that"*, *"describe the sketch"*, *"clear that"* / *"erase the star"* | Persists, extends, undoes, reads back, or clears the sketch |

### Browser Webpage Q&A & Opt-In Web Enrichment

Supported browsers: **Safari** (and Technology Preview), **Chrome / Chromium**, **Brave**, **Edge**, **Arc**, **Orion**, **Firefox**, and **Dia**.

| Goal | What to Say | Behavior |
|---|---|---|
| **Ask about the open webpage** | *"summarize this page"*, *"what does this article say about pricing?"*, *"based on this webpage, what's the deadline?"*, *"in Safari, what are the key takeaways?"* | Reads full `AXWebArea` text locally (including below the fold), no scrolling or focus steal, `0` cloud requests |
| **Ambient page grounding** | Ask a topical question while a relevant webpage is frontmost | Automatically attaches the open page only when its content overlaps your question |
| **Combine open page + live web** | *"based on this page, also check the web for the latest price"*, *"compare this article with current news online"* | Reads open page + runs opt-in `WebReachTool` (`"checking the web…"` indicator, amber `WEB` badge); falls back to page-only if offline |
| **Auto web enrichment on page gaps** | Toggle **Auto web search on page gap** (`localClicky.autoWebSearchOnPageGap`, default **Off**) | Off = 100% local unless you explicitly ask to check online; On = enriches page answers automatically when live/external facts are requested |
| **Standalone opt-in web lookup** | *"look up ... online"*, *"search the web for ..."*, *"what's the latest weather in ..."* | Runs `WebReachTool` and speaks the synthesized answer |

### Bengali (বাংলা) Voice & Local Speech Setup

| Goal | What to Say |
|---|---|
| **Switch replies to Bengali** | *"respond in Bengali"*, *"speak in Bangla"*, *"বাংলায় বলো"*, *"বাংলায় উত্তর দাও"* |
| **Switch replies back to English** | *"switch to English"*, *"back to English"*, *"ইংরেজিতে বলো"* |
| **Sticky bilingual mode (`Auto`)** | Speak directly in Bengali or English — `Auto (EN + বাংলা)` detects the script per turn and stays in Bengali until you switch back |

#### Required Setup for Bengali Voice (`./scripts/fetch-bengali-voice.sh`)

```bash
# Install offline Whisper large-v3-turbo (STT) + Bengali neural voice (vits-coqui-bn-custom_female)
# + Neural Speaker ID (3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx, ~29 MB)
./scripts/fetch-bengali-voice.sh

# Install only the neural speaker ID model (3D-Speaker CAM++, ~29 MB)
./scripts/fetch-bengali-voice.sh --speaker-id-only

# Optional: also install Kokoro-82M English neural TTS upgrade
./scripts/fetch-bengali-voice.sh --kokoro
```

> **Why macOS Apple Speech alone cannot hear Bengali:** `AppleSpeechTranscriptionProvider` uses macOS `SFSpeechRecognizer` bound to the system / `en-US` locale and does not provide on-device Bengali dictation. Likewise, `AVSpeechSynthesizer` silently drops Bengali Unicode if no macOS `bn-BD` / `bn-IN` voice is installed. Running `./scripts/fetch-bengali-voice.sh` installs in-process `sherpa-onnx` Whisper CPU (for hearing Bengali and English offline) and `vits-coqui-bn-custom_female` (for speaking Bengali offline) — or you can use the loopback Studio Speech Server at `http://127.0.0.1:8301`. If no Bengali TTS voice is installed yet, LocalClicky displays the Bengali reply as visible side-text beside the blue cursor instead of going silent.

### Continuous Live Companion Spoken Stop Commands

While **Continuous Live Companion** (`Shift + Control + Space`) is active, automatic echo gating blocks LocalClicky's own voice (plus a `0.55 s` post-speech tail) and filters fillers (`"um"`, `"uh"`, `"hmm"`, `"হুঁ"`). Stop it hands-free by saying any of:

- **English:** *"stop live mode"*, *"stop live companion"*, *"stop listening"*, *"pause listening"*, *"exit live mode"*, *"turn off live mode"*, *"disable live mode"*, *"end live mode"*, *"leave live mode"*, *"pause live mode"*, *"quit live mode"*
- **Bengali:** *"লাইভ মোড বন্ধ করো"*, *"লাইভ মোড বন্ধ করুন"*, *"লাইভ মোড থামাও"*, *"শোনা বন্ধ করো"*, *"শোনা বন্ধ করুন"*, *"লাইভ কম্প্যানিয়ন বন্ধ করো"*

### Silent Overlay Modes (`Option + Shift + Space`)

Toggle with `Option + Shift + Space` (configurable) and switch among **3 silent audio-only modes** (`AdvocateMode`) in 1 click inside either `CompanionPanelView` or the floating `AdvocateOverlayWindow` status pill — always `tts_enabled = false`, `0` screenshots, `sharingType = .none` (screen-share-invisible), EN + বাংলা, and full 3-backend parity:

- **`Coach` (Advocate):** Watches for questionable claims, pressure tactics, and contradictions against the 24-item Claims Ledger (`1.2 s` utterance coalescing, `2 s` cooldown, `300`-token budget) and streams Coach cards (`FOR YOU` + `SAY TO THEM`) live word-by-word (`StreamingCoachCallout` / `AdvocateCoachStreamParser` / `StreamingCoachCardView`) with 1-token `NOOP` on idle turns.
- **`Answer Cue` (Live Prompter):** Detects incoming EN/BN questions (`AdvocateNoiseGate.looksLikeQuestion`), skips the `1.2 s` Coach coalesce wait (`0.25 s` fast floor, `240`-token budget), and streams 2–4 crisp talking-point bullets live token-by-token (`AnswerCueStreamParser` / `StreamingAnswerCue`) directly into the HUD card (`NOOP` on small talk).
- **`Both` (Hybrid):** Fast-tracks incoming questions through streaming **Answer Cue** while running live streaming **Coach** claim/contradiction checks on statements.

**Tactical Conversational Moves (`AnswerCueMove`):** Each live Answer Cue selects the smartest move first and color-codes the HUD card immediately:

- `ANSWER` (`ANSWER CUE`, **violet**) — direct talking points + optional `Say:` line
- `STAY_SILENT` (`STAY SILENT`, **coral**) — hold silence / do not respond (omits `Say:`)
- `PAUSE` (`PAUSE · TAKE A BEAT`, **amber**) — take 2–3 seconds before replying
- `SLOW_DOWN` (`SLOW DOWN`, **amber**) — slow, measured pace on rapid-fire/pressure questions
- `ASK_BACK` (`ASK BACK`, **sky**) — flip a clarifying question back first
- `REFRAME` (`REFRAME / DEFER`, **sky**) — reframe a trap premise or defer cleanly

**Local Personal Facts (`ModelPreferences.personalQuickFacts`):** Optional on-device cheat sheet (work history years, health notes, meds, bio) stored strictly in local `UserDefaults` (ready to swap/augment with a Second Brain later). General/technical questions answer from model knowledge; personal questions answer **strictly from Personal Facts / Background Notes / Recent Turns** and never fabricate missing dates or medical details (`"Not in your notes"`).

**Dual-World Automatic Speaker Diarization, Multi-Member "Our Side" Voiceprints & Our-Side Loyalty:** Completely replaces the earlier manual `"1st = You"` lock and `"Swap You ↔ Them"` HUD button with automatic separation across both remote calls and in-person rooms (pre-warming Whisper with dynamic `4–8` threads + CAM++ speaker ID on start, and running STT + speaker embedding in parallel via `async let`):

- **Virtual World (Zoom, Google Meet, Teams, FaceTime, browser calls):** `SystemAudioListener` captures remote call audio alongside the mic via macOS 14+ `ScreenCaptureKit` (`capturesAudio = true`, `excludesCurrentProcessAudio = true`, `16 kHz` mono) through the shared `AudioSegmentVADPipeline` (`0.65 s` hang, `9 s` max utterance, `0.35 s` min speech / `0.32 s` min clip), toggleable via **`Capture call audio (Zoom / Meet)`** (`AdvocateBrief.captureSystemAudio`, default `true`). `System Audio` is hardware-separated as `[Counterparty]` (even on headphones) while `Mic` matches enrolled allies as `[You]` or `[Our Side · Wife]` (e.g. you + your wife at the same laptop vs. an external agent on the call, or flags an unrecognized room speaker on the mic as `[Counterparty]`), and `CallEchoDeduplicator` (`3.0 s` EN + বাংলা token-overlap filter) drops laptop-speaker echo bleed when not wearing headphones.
- **Real World (In-person room / device mic):** `SherpaSpeakerEmbeddingProvider` wraps `sherpa-onnx`'s built-in neural `SherpaOnnxSpeakerEmbeddingExtractor` (`3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx` / `wespeaker_*.onnx`, ~29 MB CPU, `< 15 ms`, language-agnostic EN + বাংলা; installed into `sherpa/speaker-id/` via `./scripts/fetch-bengali-voice.sh` or `--speaker-id-only` and bundled by `scripts/build-app.sh`). In the Silent Advocate panel's **"Our Side Voices (You + Wife / Allies)"** section, enroll up to **6** voices (`EnrolledAllyVoiceprint`, `SpeakerVoiceTracker.maxEnrolledAllies = 6`) via guided **3-phrase voice training** (`Train My Voice (3 phrases)`, 1-click **`+ Train Wife`**, and **`+ Add Other`** / **`+ Add Ally Voice`** for custom names, with live mic level meter plus per-voice `Neural`/`Acoustic` badges, `Retrain`, and `×` remove controls). Profiles save **both** the neural embedding and DSP fallback locally in `UserDefaults` (`ModelPreferences.enrolledAllyVoiceprints` / `localClicky.enrolledAllyVoiceprints`, auto-migrated once from legacy `localClicky.enrolledUserVoiceprint`) and automatically cluster up to 4 unrecognized room counterparties (`Counterparty`, `Counterparty 2`, …).
- **Automatic diarization status pill, card accessibility & multi-monitor HUD stacking:** The floating HUD pill shows active diarization state and multi-voice counts—**`Mic + Call · 2 Voices`**, **`Mic + Call · Neural ID`**, **`Mic + Call · Diarized`**, **`Neural ID · 2 Voices`**, **`Neural Voice ID`**, **`Voice ID · 2 Voices`**, **`Voice ID · Trained`**, **`Mic Only · Train Voice`**, or **`Solo Test (All = Them)`**—and toggles Solo Test with 1 click. Matched `[You]` and `[Our Side · ...]` utterances log context with **0 LLM calls**, untrained mic-only speech stays `[Speaker (unverified)]` under the strict Our-Side Loyalty Rule instead of blindly locking a counterparty as `You`, and prompts advocate exclusively for `[You]` and enrolled `[Our Side · ...]` allies. Cards on `AdvocateOverlayWindow` support **1-click Copy**, **`.textSelection(.enabled)`**, streaming card **dismiss `×`**, **`reduceMotion`**, and **VoiceOver high-severity announcements**, while **`TopRightHUDRegistry`** coordinates non-overlapping vertical stacking across Live Companion, Advocate, Drive, Draft, and Agent panels (tracking the active cursor screen and re-clamping on `didChangeScreenParametersNotification`). See [`docs/VOICE-AND-ADVOCATE.md`](VOICE-AND-ADVOCATE.md).

### Top-Center Chat History Notch (Text + Voice Chat)

A slim dark-glass pull-down pill (`176 × 24` pt) sits dead-flush with the top-center display edge (`screen.frame.maxY`, `constrainFrameRect` passthrough, `.mainMenuWindow + 3` window level, `safeAreaRegions = []`, seamless `y = 0` bezel), combining a live conversation drawer with direct text input:

- **Hover to view history:** hovering over the pill (`70 ms` open intent) smoothly expands it into a **`468 pt`-wide** scrollable conversation dropdown showing up to **50** recent turns (`You`, `You · Typed`, `You · Live`, and `LocalClicky` bubbles with live-streaming replies stripped of `<think>` and control tags, plus engine/route/latency/timestamp badges and an emerald **`⚡ Local · 0 LLM`** badge on zero-LLM desktop, browser, app, and clipboard routes).
- **Click to type directly (unified pipeline):** clicking the collapsed top-center pill or clicking into the bottom composer bar focuses the text field immediately so you can type messages alongside `Control + Option` voice and Continuous Live Companion. Typed turns run through the **exact same unified pipeline** across **Studio Broker**, **T3 Pi**, and **T3 Maple** — Chat, Screen/OCR, Safari/Browser Page Q&A, Pointing/Clicking, 2D Sketch, 3D Visual Stage, Web Lookup, Computer Use/Drive, Drafts, Bear Notes, Spotify, Timers, Bengali/English, and Self-Introspection.
- **Composer bar controls:**
  - **Mic:** start/stop voice dictation right from the notch.
  - **Multiline `1...4`-line composer:** type short or multi-line prompts (`Return` sends, `Escape` blurs and restores focus to the frontmost app cleanly).
  - **Speak Aloud toggle (`ModelPreferences.speakTextChatReplies`):** **silent by default** for typed messages so typing in a meeting or quiet room never plays unexpected audio; toggle on with 1 click whenever you want typed replies spoken aloud.
  - **Send / Stop:** sends the typed turn or stops an in-flight streaming response.
- **History controls & smart auto-collapse:** per-message **Copy**, **Copy All**, **Pin** (keeps the drawer open on its anchored display across multi-monitor setups), and **2-tap `Clear?` confirm** (prevents accidental transcript wipes), with `.pointerCursor()` hover affordances on interactive controls. Moving away collapses after a `340 ms` grace delay, automatically suppressed while pinned, focused, holding unsent draft text, or streaming a response.
- **Focus-safe & private:** `ChatHistoryNotchPanel` uses `.nonactivatingPanel`, `canBecomeKey = true`, `becomesKeyOnlyIfNeeded = true`, and `canBecomeMain = false` — so hovering, scrolling, or clicking `Copy`/`Pin`/`Clear?` never steals focus from Safari, Xcode, or Zoom (`Escape` restores frontmost-app focus cleanly) — and is excluded from screen shares and screenshots (`sharingType = .none`).
- **Toggle:** Menu-bar panel → **Overlay & Web** drawer → **Top-center chat history notch** (`ModelPreferences.showChatHistoryNotch`, default **ON**).

### Productivity, Media, Computer Use & Utility Commands

| Category | Example Voice Commands | Safety / Behavior |
|---|---|---|
| **Email Drafts** | *"hey, email bob@example.com saying I'll send the deck tonight"*, *"send an email to Bob saying I'm running 5 minutes late"*, *"draft an email to Bob in Gmail saying I'll send the deck tonight"*, *"reply to this email saying sounds good"* | Routes directly into `.draftEmail`, writes the draft body locally, and opens Gmail compose / Fastmail `mailto:` (or fills active Gmail draft via AX). **Never auto-sends** — *"click send"* is always refused by `SendGuard`. |
| **Bear Notes** | *"write a note in Bear: groceries milk eggs coffee"* | Appends/creates via Bear's URL scheme deterministically. |
| **Spotify** | *"play Despacito on Spotify"*, *"pause Spotify"*, *"next song on Spotify"* | Controls the local Spotify desktop app via AppleScript/scripting bridge. |
| **YouTube Playback** | *"go to YouTube and play lo-fi beats"*, *"can you play ..."* | Fetches top match, asks for confirmation naming the video title, opens & plays in Chrome via `AXPress` without moving your cursor; background verification (`10 s` direct-open window) matches target `videoID` across all Chrome windows, checks shallow tab-strip audio indicators (`Mute tab` / `Audio playing`, rejecting `Unmute`/`Muted`), and re-nudges web access once on `nil` `pageURL`. |
| **Timers** | *"set a timer for 4 minutes"*, *"set a 30 second timer"* | In-app countdown timer that speaks/notifies on completion. |
| **Clipboard** | *"copy your answer"*, *"put that on my clipboard"* | Copies the last spoken answer to `NSPasteboard`. |
| **Side-Text Display** | *"give me that in text"*, *"give me the regex in text"*, *"show me the text"* | Renders concise copyable text beside the blue cursor. |
| **Zero-LLM Desktop Commands** | *"next tab"*, *"previous tab"*, *"tab 3"*, *"go back"*, *"go forward"*, *"zoom in"*, *"zoom out"*, *"reset zoom"*, *"scroll down"* → *"a little more"*, *"undo that"*, *"redo that"*, *"double click"*, *"right click"*, *"copy screenshot"* | Instant deterministic execution (`< 15 ms`, `0` LLM calls) via `DesktopCommandPlanner` (`.desktopCommand`), tagged with an emerald `⚡ Local · 0 LLM` badge in the Chat History notch. `"a little more"` stays armed for `15 s` strictly after a confirmed local scroll; `"undo that"` / `"redo that"` dispatch `cmd+z` / `cmd+shift+z`; strict non-hijack and `SendGuard` safety apply. |
| **Direct Dictation & Selection Rewrite** | *"dictate see you at 5"*, *"type npm test"*; or select text + *"make this shorter"*, *"fix grammar"*, *"make this more formal"*, *"translate this to Bengali"* | `VoiceWritingIntent`: `.directDictate` writes into the focused field at `0` LLM calls; `.rewriteSelection` transforms highlighted text in place at `0` images across Studio Broker, T3 Pi, and T3 Maple in EN + বাংলা via `SelectedTextReader.insertOrReplaceFocusedText` (direct `AXSelectedText` write + clipboard-preserving `Cmd+V` fallback, strictly blocked on password/secure fields by `AXSecureFieldGate`). |
| **Apps & Browser** | *"open Notes"*, *"launch Calendar"*, *"open a new tab and go to GitHub"*, *"google Swift concurrency"* | Deterministic app launch (`LocalAppLauncher`) or URL navigation (`NSWorkspace.open`, never clicks/submits). |
| **Pointing, Clicking & Point-Then-Draw** | *"where is the Settings button?"*, *"point at the search bar"*, *"click the Save button"*, *"circle the Save button"*, *"point out to me again"* | Flies the blue cursor to (or clicks / marks) the target element across **all 3 engines** — uses native vision grounding (including first-class `Holo-3.1-35B-A3B` / `Qwen3.6` / dedicated grounders tagged `· Grounder` at `0.0` temp + conditional 2-pass crop-zoom) when a vision model is active, or zero-image **`AX + On-device OCR`** (`Point→AX+OCR` / `Click→AX+OCR` / `Draw→AX+OCR`) on text-only models including T3 Maple, augmented with **10 built-in App/Site `SKILL.md` spatial hints** (overridable via `~/Library/Application Support/LocalClicky/app-skills/*/SKILL.md` with an `Open Folder` button in the Drive drawer). |
| **Computer Use / Drive** | Speak via Talk (`Control + Option`) or Live Companion (`Shift + Control + Space`): *"do this for me"*, *"do that for me"*, *"go ahead and …"*, *"scroll down and fill out the contact form at the bottom"*, *"fill out the form at <url>"*, *"fill out …"*, *"type … into …"*, *"sign in to …"*, *"download … from …"*, *"upload … to …"*, *"drive …"*, or multi-step chains like *"open Safari and search …"* | No separate shortcut required — runs the shared `AgentLoop` (`Vision + AX` or `AX-only`) with speculative PTT AX + `pageHost` + screenshot prefetch (`SpeculativePrefetchPolicy` `<= 3.0 s` TTL, `0 ms` Step-1 observe), System-1 fast choice (`SystemOneDecisionClient` / `DriveFastChoiceSelector`: pure-Swift Top-32 shortlist over up to `500` AX refs in `~1.1 ms`, Balanced `0.72/0.20` abstention, skipped fast on forms/scrolls; optional loopback `/v1/systemone` sidecar [`VLX-Decide-1.0-2B` default, opt-in `LiquidAI/d1-2B --trust-remote-code` or `Valen-Decision-1.5`] or zero-extra-VRAM pinned `oMLX` `gemma-4-e4b-it-OptiQ-4bit` 1-token `logprobs`; Maple `.auto` clamps to `.sidecarOnly` at `0%` Studio load; subtle `"System-1 · XX ms"` badge), streaming line-action execution (`StreamingActionLineParser`, `-66.7%` 3-action TTFA), multi-field compact form batching (never clicking Send/Submit) + optional local `personalQuickFacts` for non-sensitive fields + `preferredTargetBundleID` browser targeting, native `AXMenuBar` execution (`menu`), `drag` & `hover`, multi-action batching (up to 6 actions/turn), `DriveLoopGuard`, adaptive `AXSettlePoller` + fast `60/120 ms` typing settle, App/Site `SKILL.md` spatial hints, live active-only Drive telemetry (`Step N / M`, `Batch i/k`, `System-1 · XX ms`, `Refining target · crop-zoom…`, `Background AX`/`Foreground`/`Dry-Run`, `Skill: <Name>`), active-only **Pause / Steer / Undo** (`AgentDirective`), **`DriveTrustPolicy`** (`Always in <App>` on soft-ask cards + revocable drawer chips, with `SendGuard`, passwords, payments, delete, embedded newlines/tab-then-submit, and blocked apps non-overridable), global **`Drive dry-run (plan only)`** (amber `DRY-RUN · NO CLICKS` badges + dashed amber `GhostPointerWindow`), global **`Esc × 2` within `1.0 s`** panic kill switch (`DoubleEscapeKillSwitch` across background & foreground runs with safe drag rollback via `DriveInputExecutor.releaseAllHeldInputs()`), tunable **`InterlockSensitivity`** (`Sensitive` 5 pt / `Standard` 12 pt / `Drift-tolerant` 16 pt), and `"Yes (Return)"` / `"No (Esc)"` consent cards with a live timeout countdown bar. |

---

## 4. Built-In Self-Introspection (`LocalClickySelfGuide`)

You never have to memorize this document. Whenever you ask LocalClicky about **itself** — its keyboard shortcuts, current active engine, per-role model assignments, voice/STT/TTS stack, Bengali setup, or how text-only models like T3 Maple handle vision and pointing via on-device OCR + AX — LocalClicky automatically injects live runtime self-knowledge via **`LocalClickySelfGuide`** into the turn prompt (accurately reporting `AX + On-device Apple Vision OCR (text-only model)` for Pointing when no vision model is active).

- **Works identically across all 3 engines** (Studio Broker, T3 Pi, and T3 Maple — `0` images required).
- **Reflects your live configuration** (your currently bound shortcuts, active Talk trigger mode, selected engines per role, active STT/TTS stack, and language mode — not just static defaults).
- **Try asking directly by voice or text:**
  - *"What are your keyboard shortcuts?"*
  - *"Which engine and voice stack am I using right now?"*
  - *"How does T3 Maple see my screen and point with the cursor without images?"*
  - *"How do I turn on Continuous Live Companion or Silent Advocate mode?"*
  - *"Can I type to you?"* / *"How do I use text chat?"* / *"How do I see my chat history?"*
  - *"How do I switch you to Bengali?"*
