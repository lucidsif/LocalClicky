# LocalClicky — Agent Instructions

<!-- Single source of truth for AI coding agents. CLAUDE.md is a symlink to this file. -->

## Overview

LocalClicky is a **fully local, no‑cloud** rebuild of Clicky: a macOS menu‑bar
companion that you talk to (push‑to‑talk, Control+Option), that sees your screen,
answers out loud, flies a blue cursor over to point at UI elements, and can open
and navigate your browser on command. Speech‑to‑text uses Apple Speech on‑device,
text‑to‑speech uses a neural **Piper** voice via the in‑process sherpa‑onnx runtime
(with `AVSpeechSynthesizer` as fallback), and LLM / vision / grounding inference runs
through three local engines: **Studio Broker** (`http://127.0.0.1:8895/v1`, default),
**T3 Pi** (`~/.local/bin/pi-t3`), and **T3 Maple** (`~/.local/bin/pi-maple`), with
per‑role mixed backend selection. There is **no telemetry, no auto‑updater, no account,
no API keys**. The opt‑in exceptions to "no cloud" are the web tool
(`WebReachTool`, route `.webReach`) — it only runs when the user explicitly asks to
look something up online, and is clearly flagged ("checking the web…"), and the play‑a‑video
lookup (`YouTubeDirectSearch`), which is one GET of youtube's search page for the spoken query, the same
request Chrome would make, ephemeral session, no cookies, sent only on a play request.

## Architecture

- **Packaging**: a Swift Package (`Package.swift`), not an Xcode project. Builds
  with Command‑Line‑Tools `swift build`; `scripts/build-app.sh` wraps the binary
  into `LocalClicky.app`. Also opens directly in Xcode via `open Package.swift`.
- **Targets**: `LocalBrainKit` (no‑UI brain), `LocalClickyActions` (Accessibility
  action layer), `CSherpaOnnx` (C shim for the neural
  TTS/STT/speaker-ID runtime), `LocalClicky` (menu‑bar app), `localbrain-harness` (headless
  verification CLI), `LocalBrainKitTests` (`1,414` tests), `LocalClickyActionsTests` (`36`
  deterministic offline tests — **`1,450 / 1,450`** total offline unit tests).
- **Offline HTML Visualizations & Knowledge Graph**: `docs/index.html` (Visual Docs Hub),
  `docs/features.html` (Feature & Usage Atlas), `docs/architecture.html` (Architecture &
  Benchmarks Explorer), `docs/course.html` (5-Module Codebase Course), plus deterministic 0-token
  repo map `.understand-anything/knowledge-graph.json` (`300` nodes, `872` edges, `6` layers, `5`
  tour steps; refresh via `node scripts/repo-map/build-graph.mjs`).
- **App type**: menu‑bar only (`LSUIElement=true`), not sandboxed (needs
  Accessibility + Screen Recording).
- **Inference**: three local engines behind `InferenceProvider`
  (`Sources/LocalBrainKit/InferenceProvider.swift`), with no MLX, no Ollama, and no
  bundled LLM weights (the neural TTS model/runtime *are* vendored in `vendor/sherpa/`):
  - **Studio Broker** (default) over loopback OpenAI‑compatible HTTP at
    `http://127.0.0.1:8895/v1` (`OpenAICompatClient.swift`, filtering
    `audio_tts`/`audio_stt`/`embedding` models, classifying turns via `X-Clicky-Turn`,
    forwarding `chat_template_kwargs: {"enable_thinking": ...}` from `thinkingLevel`,
    zero-redirect `NoRedirectDelegate` localhost hardening, and SSE `delta.tool_calls`
    assembly).
  - **T3 Pi** via a warm `~/.local/bin/pi-t3 --mode rpc --no-session --no-tools --no-skills`
    JSON‑RPC worker (`PiHarnessClient.swift`, `PiProcessTransport.swift`).
  - **T3 Maple** via a warm `~/.local/bin/pi-maple --mode rpc --no-session --no-tools --no-skills`
    JSON‑RPC worker constrained to an allowed project `cwd`
    (`~/code/*` except `~/code/agent-guards`, `~/maple-projects/*`, `~/wiki/*`,
    `~/mirat/*`, never `/tmp`; validated via `PiHarnessRuntime.resolvedMapleDirectory` and
    `PiSecurityPolicy.isAllowedMapleWorkingDirectory`).
  - **GUI `.app` LaunchServices hardening & cross-harness pre-warming / RPC caching**:
    `PiSecurityPolicy.sanitizedProcessEnvironment` augments the stripped LaunchServices `PATH` when
    launched from `/Applications/LocalClicky.app`, `probeVersion` forwards `workingDirectory`, and
    cold-start timeouts are `10 s` / `15 s`. `PiHarnessClient.prewarm()` +
    `CompanionManager.prewarmActiveHarnesses()` proactively warm only actively configured
    `pi-t3` / `pi-maple` workers on launch (after `refreshProviders()`), engine switches,
    and Advocate / Live Companion start — eliminating Turn-1 cold spawn latency without ever
    spawning unconfigured workers. `PiHarnessClient` caches the active warm-session
    `(provider, modelId)` and `thinkingLevel` so back-to-back turns with the same model and
    thinking level skip redundant `set_model` / `set_thinking_level` RPC round-trips
    (re-applying cleanly on model change or worker restart), and skips redundant `--version`
    subprocess spawns in `probe()` when a warm worker and `cachedVersion` are already alive.
- **Security boundaries (multi‑backend)**: LocalClicky never reads `~/.pi*`,
  `~/.pi-maple`, or `~/.t3/userdata`, never connects to T3 Code control‑plane ports
  `3773` / `3774`, spawns Pi workers with a stripped allowlist environment
  (`PiSecurityPolicy.sanitizedEnvironment` removes `NODE_OPTIONS`, `MAPLE_LOCAL_KEY`,
  `STUDIO_BROKER_TOKEN`, `PYTHON*`, `PI_SRT_*`, `T3_MCP_*`), and **never** passes
  `--no-extensions` so harness guard extensions stay active.
- **Models, panel UX & screen-share privacy**: `ModelPreferences` + `CompanionPanelView` (`348 pt`
  width, grouping secondary sections — `Voice & Language`, `Silent Advocate & Answer Cue`,
  `Computer Use (Drive)`, `Overlay & Web` — in `@AppStorage`-persisted collapsible drawers with
  live status chips, consistent `.controlSize(.mini)` switches, `· Grounder` badges, a 1-line
  `App Skills` row with `Open Folder`, and WCAG AA `DS.Colors.textTertiary`) let a user choose
  per‑role mixed backends (`chat` / `vision` / `grounding` / `drive`) across Studio Broker, T3 Pi,
  and T3 Maple, selecting any discovered model or custom `ModelProfile` (`ModelProfileStore`).
  `MenuBarPanelManager` and `CompanionResponseOverlay` set `sharingType = .none`, giving full
  screen-share invisibility parity across the popover and all overlays. `ModelCreatorSheet` creates
  and manages local role profiles (system prompt, thinking level, screenshot edge cap, and `Drive`
  role toggle) across all three engines. Vision/grounding roles prefer vision-capable models (`supportsVision`, with
  `LocalModels.visionModelIdMarkers` covering modern VLM families including `holo`, `qwen3.6`,
  `qwen2-vl`, `qwen2.5-vl`, `qwen-vl`, `ui-tars`, `molmo`, `smolvlm`, `phi-4-multimodal`,
  `glm-4.6v`, `glm-5v`, `[0, 1000]` normalized pointing coordinate detection,
  `LocalModels.isDedicatedGroundingModel` covering Holo, UI-TARS, OS-Atlas, UGround, ShowUI,
  Aria-UI, and GTA1, `LocalModels.isLikelyGroundingCapable`, `SelectionContext` grounding
  preference, and `temperature: 0.0` for dedicated grounders); when a backend has
  text models but no vision-flagged models (e.g., `pi-maple` today, or text-only Studio
  Broker / T3 Pi), `CompanionPanelView.perRoleEngineAndModelRow` shows `On-device OCR + Page AX`
  for Vision and `AX + On-device OCR` for Pointing with a working dropdown offering `Auto`
  plus every discovered text model on that backend (labeled `· OCR + AX` / `· AX + OCR`) —
  respected by `CompanionManager.selectedIdentifier` / `resolveTarget` — with no "Needs vision"
  dead-end. The `drive` role accepts both vision-capable (`Vision + AX`) and text-only
  (`AX-only`, including `pi-maple`) models when Accessibility is available
  (`DriveModelGuard.executionMode` / `allowsComputerUse`).
- **Routing**: `ConversationRouter` picks, per turn, among: `copyLastAnswer` /
  `showText` ("give me X in text" → concise blue side‑text) / `webReach` (opt‑in
  internet) / `computerUse` (multi-step interactive workflows via `ComputerUseIntent`,
  routed into the shared Drive runner without stealing single-shot deterministic routes) /
  `desktopCommand` (`DesktopCommandPlanner` — instant `< 15 ms`, `0` LLM calls: tab switching
  `next tab` / `previous tab` / `tab 1..9`, navigation `go back` / `go forward`, zoom
  `zoom in` / `zoom out` / `reset zoom`, scrolling + 15 s stateful `"a little more"` repeat
  strictly after a confirmed local scroll, `"undo that"` / `"redo that"` [`cmd+z` / `cmd+shift+z`],
  bare `double click` / `right click`, and `copy screenshot`, with strict non-hijack & `SendGuard`
  safety) / `voiceWriting` (`VoiceWritingIntent`: `.directDictate` at `0` LLM calls for
  `"dictate ..."` / `"type ..."` and `.rewriteSelection` at `0` images across Studio Broker,
  T3 Pi, and T3 Maple in EN + বাংলা for `"make this shorter"`, `"fix grammar"`,
  `"translate this to Bengali"`, etc., backed by `SelectedTextReader.insertOrReplaceFocusedText`
  with direct `AXSelectedText` write + clipboard-preserving `Cmd+V` fallback, strictly gated by
  `AXSecureFieldGate`) /
  `openApp` / `browserCommand` (deterministic actions) vs `screen`
  (describe, vision model) vs `screenPoint` (point, grounding model) vs `text`. A
  pointing question ("where do I click to open settings") is detected first so the
  app/browser launcher can't hijack it; it skips the VLM when the screen isn't needed.
- **Multilingual Voice (English + Bengali বাংলা) & Configurable Local Voice Stack**:
  `SpokenLanguageMode` (`Auto (EN + বাংলা)`, `English`, `বাংলা`) and `SpokenLanguageDetector`
  detect Bengali script (`U+0980..U+09FF`), Romanized Bengali ("Banglish"), 3-turn sticky
  Bengali context, and natural voice switch phrases (`"respond to me in Bangla"`,
  `"reply/answer/speak to me in Bengali"`, `"বাংলায় কথা বলো"`, plus verb-bound Whisper phonetic
  slips) while keeping one-off translation queries (`"translate this to Bengali"`) separate.
  `CompanionManager` persists explicit conversation-language switches into `spokenLanguageMode`
  (locking Whisper to `"bn"` on `.bengali`, returning to `.auto` on English), confirms standalone
  switches immediately in the target language (`"হ্যাঁ, এখন থেকে আমি বাংলায় উত্তর দেব।"` /
  `"sure, i'll respond in english now."`), and enforces strict Bengali Unicode script replies (no
  English or Romanized Banglish) at both the system prompt and user-turn boundary
  (`appendingUserTurnLanguageReminder`) across Studio Broker, T3 Pi, and T3 Maple (chat,
  screen/OCR, web/page including `handleWebReachCommand` / `synthesizeAndSpeakWebAnswer`,
  show-text, visual stage narration) while leaving English and pinned
  `inkDescribe` prompts byte-for-byte unchanged. `SpokenTextSanitizer` preserves Bengali Unicode,
  conjunct joiners (`U+200C`/`U+200D`), and dari (`।`), strips inline control tags (`[POINT:...]`,
  `[SHAPE:...]`, `[HIGHLIGHT:...]`, `[MOTION:...]`, `[e1..e999]`) and JSON action/tool payloads
  (`0`-leak TTS audit), expands email addresses
  (`bob.smith@gmail.com` → `"bob dot smith at gmail dot com"`) and standalone domains cleanly
  before synthesis, and caps chunks at `150` chars (`defaultMaxChunkCharacters = 150`);
  `SpeechSynthesisCoordinator` routes `cleaned` everywhere (no Piper bypass), and
  `prepareForBengaliVITS` + `PiperSpeechSynthesisClient` add defense-in-depth sanitization,
  normalize Bengali digits `৭`/`৯`
  (absent from `vits-coqui-bn-custom_female`'s `tokens.txt`), ASCII digits `0–9`, and
  unsupported ASCII punctuation (`:`, `;`, `(`, `)`, `/`, `%`, `'`), tighten English Piper VITS
  variance (`noise_scale = 0.38`, `noise_scale_w = 0.38`) with runaway + collapsed-clip fallback
  guards (`< 0.08 s` for `>= 18` chars), and `SpokenLanguageDetector.detectSpeechLanguage`
  requires `>= 25%` Bengali letters (or zero Latin letters) so a single stray Bengali glyph
  cannot route an English sentence to Bengali VITS. `SpokenTextSegmenter` streams speech
  sentence‑by‑sentence on `।` as well as Latin punctuation.
  For `sherpa-onnx` v1.13.3 on-device Whisper STT, `WhisperTokenUTF8Bridge` +
  `SherpaWhisperTranscriptionProvider` escape raw non-UTF-8 byte-level BPE tokens in `tokens.txt`
  into a cached PUA shadow file (`U+E100..U+E1FF`) and reassemble valid UTF-8 Bengali after
  decoding (bypassing `RemoveInvalidUtf8Sequences`), pad trailing silence on non-English/auto
  buffers (`paddedSampleCountForWhisper`) against `sherpa-onnx`'s `6 tok/s` truncation cap,
  switch Whisper language in-place via `SherpaOnnxOfflineRecognizerSetConfig`, and auto-retry
  once with `language="bn"` in `Auto` mode if Whisper misdetects a 3rd language (Hindi/Devanagari,
  Gujarati, Urdu, Armenian) or returns empty Bengali.
  Explicit `VoiceSTTPreference` and `VoiceTTSPreference` pickers (`Auto`, `Studio Speech Server
  127.0.0.1:8301`, `On-Device CPU`, `Apple Built-In`) route between loopback‑only
  `LocalSpeechServerClient` (matching `~/code/inkling-eval/voice_stack/speech_server.py`:
  `whisper-large-v3-turbo` STT + `svara-tts-v1-8bit` TTS), in‑process `sherpa-onnx`
  (`SherpaWhisperTranscriptionProvider` + `Kokoro-82M` / Piper / `vits-coqui-bn-custom_female`),
  and Apple Speech / `AVSpeechSynthesizer` (with side‑text fallback). **Maple‑mode on‑device‑first
  default**: whenever `activeBackend == .piMaple`, `Auto` STT and TTS resolve strictly to
  `.onDeviceCPU` (`0%` Studio load), while every engine remains explicitly pickable. Run
  `scripts/fetch-bengali-voice.sh` to install default `whisper-large-v3-turbo` +
  `vits-coqui-bn-custom_female` + CAM++ neural speaker ID (`3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx`,
  or `--speaker-id-only`, plus optional `--kokoro` for Kokoro English TTS). Shared DRY
  voice/network/failover helpers keep these paths unified: `SherpaModelLocator` (single model
  discovery path for Whisper/Piper/Bengali VITS/Kokoro/Speaker ID), `SequentialWAVAudioPlayer` (shared WAV
  playback queue for Piper and Speech Server TTS), `PiSecurityPolicy.isLoopbackURL` (shared
  loopback/port guard across Studio Broker and Speech Server), and
  `TurnPromptPlanner.supportsTextOnlyBusyFailover`. See `docs/VOICE-AND-ADVOCATE.md`.
- **Tap-to-Toggle Dictation & Continuous Live Companion**: `DictationTriggerMode` lets users
  switch `Ctrl + Option` between `Hold` (`Hold to talk`, default) and `Tap toggle` (`Press to
  start / stop`) in **Voice & Language**. **Continuous Live Companion** (toggle shortcut
  `Shift + Control + Space`, configurable) runs hands-free two-way voice by reusing
  `AdvocateAudioListener` + `SherpaWhisperTranscriptionProvider.shared` + `LiveCompanionEchoGate`
  (`0.55 s` post-speech guard) + `LiveCompanionPolicy` (EN/BN stop commands & filler gate) +
  on-demand screen/Safari watching (`0` idle LLM calls — screen/page context is captured only
  after the user speaks) with a floating `LiveCompanionOverlayWindow`. See
  `docs/SHORTCUTS-AND-CAPABILITIES.md`.
- **Silent Real-Time Conversational Advocate & Answer Cue**: 3 silent audio-only overlay modes
  (`AdvocateMode`: `Coach` | `Answer Cue` | `Both`, 1-click switchable in both `CompanionPanelView`
  and the floating `AdvocateOverlayWindow` status pill) sharing one low-latency pipeline
  (`AdvocateAudioListener` mic + optional `SystemAudioListener` `ScreenCaptureKit` call audio
  through `AudioSegmentVADPipeline`; `startAdvocateMode()` pre-warms both
  `SherpaWhisperTranscriptionProvider` [dynamic `num_threads` `4–8` based on CPU cores] and
  `SherpaSpeakerEmbeddingProvider`; `processAdvocateAudioSegment` runs Whisper STT and CAM++
  neural speaker embedding concurrently via `async let`), one decoupled start/stop toggle shortcut
  (default `option + shift + space`, configurable via `ModelPreferences.advocateShortcut`), zero
  audio output (`tts_enabled = false`), zero screenshots (`0` images), screen-share invisibility
  (`sharingType = .none`), full bilingual **English + Bengali (`বাংলা`)** / `Auto` support, and
  full 3‑backend parity (Studio Broker, T3 Pi, T3 Maple, plus explicit
  `ModelPreferences.advocateBackendOverride`):
  - **`Coach` (Advocate):** pre‑briefed context/goal + presets (`Medical / Practitioner`,
    `Negotiation / Sales`, `Technical / Review`, `Custom`; `AdvocateBrief`), snappy continuous VAD
    (`0.65 s` silence hang, `9 s` max utterance, `0.35 s` min speech / `0.32 s` min clip),
    zero‑LLM EN/BN backchannel noise gate (`AdvocateNoiseGate`), **`1.2 s` turn coalescing**,
    `12`‑turn rolling window + `24`‑item Claims Ledger retained in `AdvocateSessionState` (prompt
    context sliced to latest `8` turns / `16` claims for low TTFT), **stream-first keyed-line
    evaluation** (`ACTION`, `SEVERITY`, `SUMMARY`, `BADGE`, `WHY`, `ASK`, `CLAIM`) + **1-token
    `NOOP`** (preserving `CLAIM:` even on `NOOP`, with `AdvocateResponseParser.parse` 100%
    backward-compatible with legacy JSON) streaming word-by-word directly into the HUD via
    `StreamingCoachCallout` / `AdvocateCoachStreamParser` / `StreamingCoachCardView` (`300`-token
    Coach / `240`-token Answer Cue budgets, **`2 s` cooldown** bypassed for `high` /
    `contradiction`, **`60 s`** ephemeral lifetime, medium/high `verify` pinned alongside
    `caution` / `contradiction` / `high` / `answer`, up to **5** active cards in a wider
    **`388 pt`** untruncated auto-scrolling stack), dual-section Coach cards separating boxed
    **`FOR YOU · WHY IT'S A FLAG`** (`WHY TO CHECK` / `WHY IT LOOKS OK`) `WHY:` / `reasoning`
    (also accepting JSON keys `reasoning` / `explanation` / `why_it_matters` / `user_explanation`)
    from **`SAY TO THEM`** (`ASK:` / `ask_prompt`), and **stealth failover notices** (routing Maple
    failover status strictly to `advocateOverlayModel.statusMessage` inside the hidden HUD with
    zero audio or cursor flashes).
  - **`Answer Cue` (Live Prompter) & Tactical Moves (`AnswerCueMove`):** detects incoming EN/BN
    questions via `AdvocateNoiseGate.looksLikeQuestion`, skips the `1.2 s` Coach coalesce wait
    (`0.25 s` fast floor, `240`-token budget), and streams crisp 2–4 bullet talking points live
    token-by-token (`AnswerCueStreamParser` / `StreamingAnswerCue`) directly into the HUD card
    (emitting `NOOP` on small talk). Each cue chooses the smartest tactical move first and
    immediately color-codes the HUD card: `ANSWER` (`ANSWER CUE`, violet — talking points +
    optional `Say:` line), `STAY_SILENT` (`STAY SILENT`, coral — hold silence, omits `Say:`),
    `PAUSE` (`PAUSE · TAKE A BEAT`, amber — take 2–3 s), `SLOW_DOWN` (`SLOW DOWN`, amber — slow,
    measured pace on rapid-fire/pressure questions), `ASK_BACK` (`ASK BACK`, sky — flip a
    clarifying question back first), and `REFRAME` (`REFRAME / DEFER`, sky — reframe a trap
    premise or defer).
  - **`Both` (Hybrid):** fast-tracks incoming questions through streaming Answer Cue while running
    live streaming Coach claim/contradiction checks on statements.
  - **Local Personal Facts (`ModelPreferences.personalQuickFacts`):** optional on-device cheat
    sheet (work history years, health notes, meds, bio) stored strictly in `UserDefaults`
    (`localClicky.personalQuickFacts`, structured to swap/augment with a Second Brain later).
    General/technical questions answer from model knowledge; personal questions answer **strictly
    from Personal Facts / Background Notes / Recent Turns** and never fabricate missing dates or
    medical details (`"Not in your notes"`).
  - **Dual-World Automatic Speaker Diarization, Multi-Member "Our Side" Voiceprints & Our-Side
    Loyalty Guard (`SystemAudioListener`, `SherpaSpeakerEmbeddingProvider`, multi-ally
    `SpeakerVoiceTracker` / `SpeakerVoiceProfile`, `EnrolledAllyVoiceprint`,
    `CallEchoDeduplicator`, `SpeakerAttributionMode`, `AdvocatePromptBuilder`):** completely
    replaces the manual `"1st = You"` heuristic and `"Swap You ↔ Them"` HUD button across both
    virtual calls and in-person rooms:
    - *Virtual World (Zoom, Google Meet, Teams, FaceTime, browser calls):* `SystemAudioListener`
      captures remote system call audio alongside the mic via macOS 14+ `ScreenCaptureKit`
      (`capturesAudio = true`, `excludesCurrentProcessAudio = true`, `16 kHz` mono) through the
      shared `AudioSegmentVADPipeline` (`0.65 s` hang, `9 s` max utterance, `0.35 s` min speech /
      `0.32 s` min clip), toggleable via `Capture call audio (Zoom / Meet)`
      (`AdvocateBrief.captureSystemAudio`, default `true`). Provides hardware-exact separation
      (`System Audio` = `[Counterparty]` even on headphones; `Mic` matches enrolled allies as
      `[You]` or `[Our Side · Wife]` — e.g. you + your wife sitting at the same laptop vs. an
      external remote caller — or flags a distinct unrecognized room speaker on the mic as
      `[Counterparty]`), while `CallEchoDeduplicator` (`3.0 s` EN + বাংলা token-overlap filter)
      drops laptop-speaker echo bleed picked up by the mic when not wearing headphones.
    - *Real World (In-person room / device microphone — Multi-Member "Our Side" Profiles):*
      `SherpaSpeakerEmbeddingProvider` wraps `sherpa-onnx`'s built-in neural
      `SherpaOnnxSpeakerEmbeddingExtractor` (`3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx` /
      `wespeaker_*.onnx`, ~29 MB CPU, `< 15 ms`, language-agnostic EN + বাংলা; fetched via
      `./scripts/fetch-bengali-voice.sh` or `--speaker-id-only` into `sherpa/speaker-id/` and
      bundled by `scripts/build-app.sh`). `CompanionPanelView`'s **"Our Side Voices (You + Wife /
      Allies)"** section lets users enroll up to `6` voices (`EnrolledAllyVoiceprint`,
      `SpeakerVoiceTracker.maxEnrolledAllies = 6`) via guided 3-phrase training
      (`SpeakerVoiceTracker.enrollmentPrompts(for:isPrimaryUser:)` with live mic level meter:
      `Train My Voice (3 phrases)`, 1-click `+ Train Wife`, `+ Add Other` / `+ Add Ally Voice`,
      and per-voice `Neural`/`Acoustic` badge, `Retrain`, and `×` controls). Profiles save **both**
      the neural embedding and `< 2 ms` 12-band Goertzel formant + F0 pitch DSP fallback locally in
      `UserDefaults` (`ModelPreferences.enrolledAllyVoiceprints` /
      `localClicky.enrolledAllyVoiceprints`, merged via `SpeakerVoiceProfile.merge`, with automatic
      one-time migration from legacy `localClicky.enrolledUserVoiceprint`) and automatically
      cluster up to 4 unrecognized room counterparties (`Counterparty`, `Counterparty 2`, …).
    - *Automatic diarization pill & Our-Side Loyalty Rule:* Replaces `"1st = You"` /
      `"Swap You ↔ Them"` with an automatic diarization status pill reflecting hardware, neural ID,
      and multi-voice counts (`Mic + Call · 2 Voices`, `Mic + Call · Neural ID`,
      `Mic + Call · Diarized`, `Neural ID · 2 Voices`, `Neural Voice ID`, `Voice ID · 2 Voices`,
      `Voice ID · Trained`, `Mic Only · Train Voice`, or `Solo Test (All = Them)`). Matched `[You]`
      and `[Our Side · Wife]` (etc.) utterances log into `rollingTurns` with **0 LLM calls**;
      untrained mic-only speech stays `[Speaker (unverified)]` under the strict Our-Side Loyalty
      Rule instead of blindly locking a counterparty as `You`. Both Coach and Answer Cue prompts
      label turns `[You]` / `[Our Side · ...]` / `[Counterparty]` (`[Counterparty 2]`…) / `[Speaker
      (unverified)]`, advocate exclusively for `[You]` and enrolled `[Our Side · ...]` allies, and
      emit `NOOP` on our-side utterances. `AdvocateOverlayWindow` cards add 1-click **Copy**,
      `.textSelection(.enabled)`, streaming card dismiss `×`, `reduceMotion` support, and VoiceOver
      high-severity announcements, while `TopRightHUDRegistry` coordinates non-overlapping top-right
      HUD stacking across Live Companion, Advocate, Drive, Draft, and Agent panels with
      `didChangeScreenParametersNotification` re-clamping and active cursor screen tracking. See
      `docs/VOICE-AND-ADVOCATE.md`.
- **Self-Introspection**: `SelfIntrospectionIntent` detects questions about LocalClicky itself
  (shortcuts, modes, text chat / Chat History notch such as `"can I type to you?"` / `"how do I
  use text chat?"`, active engine/voice stack, capabilities, or how text-only backends like T3
  Maple handle vision and pointing via on-device OCR + AX) and `LocalClickySelfGuide` injects a
  live runtime snapshot of configured shortcuts, per-role backends, capabilities, notch/text-chat
  usage, and engine notes (accurately reporting `AX + On-device Apple Vision OCR (text-only model)`
  for Pointing when no vision model is active) into the prompt across all 3 engines (`0` images,
  zero token overhead on normal turns). See `docs/SHORTCUTS-AND-CAPABILITIES.md`.
- **Actions (all deterministic + structurally safe)**:
  - **Desktop commands** (`DesktopCommandPlanner`, route `.desktopCommand`): instant
    (`< 15 ms`, `0` LLM calls) tab switching (`next tab`, `previous tab`, `tab 1..9`),
    navigation (`go back`, `go forward`), zoom (`zoom in`, `zoom out`, `reset zoom`),
    scrolling + 15 s stateful `"a little more"` repeat (strictly after a confirmed local
    scroll), `"undo that"` / `"redo that"` (`cmd+z` / `cmd+shift+z`), bare `double click` /
    `right click`, and `copy screenshot` — with strict non-hijack & `SendGuard` safety.
  - **Direct voice dictation & selection rewrite** (`VoiceWritingIntent`,
    `SelectedTextReader.insertOrReplaceFocusedText`): `.directDictate` writes `"dictate ..."` /
    `"type ..."` into the focused text field at `0` LLM calls; `.rewriteSelection` transforms
    highlighted text in place (`"make this shorter"`, `"fix grammar"`, `"translate this to
    Bengali"`, etc.) at `0` images across Studio Broker, T3 Pi, and T3 Maple in EN + বাংলা using
    direct `AXSelectedText` write + clipboard-preserving `Cmd+V` fallback, strictly gated by
    `AXSecureFieldGate`.
  - **Browser**: `BrowserCommandPlanner` (NL → known URLs) + `BrowserActionExecutor`
    (`NSWorkspace.open`). Navigation only — can't click/submit/send.
  - **App launch**: `AppCommandPlanner` (NL → app name, pure) + `LocalAppLauncher`
    (Launch Services + a scan of the Applications folders → opens an installed app).
  - **Clipboard**: "copy your answer" writes the last spoken answer to `NSPasteboard`.
  - **Sleep safety**: `NSWorkspace.willSleepNotification` tears down active audio capture
    and playback cleanly before macOS sleeps.
- **Ink turns**: `InkTurnPolicy` splits a describe turn with ink into *naming* ("what
  is this?", the measured `inkDescribe` request, header `ink-describe`, no history or
  Accessibility block) and *explain* (everything else about the marked area, prompt
  `inkExplain`, header `ink-explain`, with the Accessibility block and history).
  `inkDescribe` and the three fixed strings of `inkAddendum` stay byte for byte: the
  clicky-eval harness parses `inkAddendum`, so add no literal lines inside it.
  `InkTurnAnalysis.isIntentionalSelectionMark` accepts flat single-line ovals (`>= 8 pt`
  minor span, aspect-normalized turning) and slow paused loops while still filtering
  incidental mouse drift, and `InkTurnPreparer` runs 100% on-device Apple Vision OCR
  (`ScreenTextRecognizer.swift`, `VNRecognizeTextRequest`) in parallel on
  `InkTurn.tightOCRRect` (plus nearby crop context). For any text-only backend/model
  (`pi-maple`, or a text-only Studio Broker / T3 Pi model),
  `TurnTargetPlanner.decideNoVisionFallback` grounds both circled/underlined ink
  (`Ink→OCR`, even short terms like `"headless node"`) and general screen questions
  (`Screen→OCR`, full-screen on-device OCR + front app name) so all three backends see
  the screen and circled items cleanly.
- **Browser page reader & page-grounded Q&A**: when a supported browser
  (Safari / Safari Technology Preview, Chrome / Chromium, Brave, Edge, Arc,
  Orion, Firefox, or Dia; `BrowserPageContext.isSupportedBrowser`) is frontmost,
  visible behind LocalClicky's panel, or named in the question
  (`BrowserPageIntent.namedBrowserBundlePrefix`, resolved via
  `CGWindowListCopyWindowInfo` fallback when LocalClicky's panel has focus or a
  specific browser is requested), LocalClicky reads the active webpage's full
  `AXWebArea` text in document order — including sections scrolled below the
  viewport — locally via Accessibility without scrolling, focusing, or posting
  input events (`AXBackend.readWebPage(pid:bundleIdentifier:budget:)` →
  `WebPageDocument`, `1.6 s` budget, `800`-node / depth `16` chrome-skipping
  `AXWebArea` search with multi-window fallback, up to `3,200` nodes / depth
  `32` / `48,000` raw chars, strictly skipping `AXSecureTextField` subtrees
  with an optimized `AXSubrole` check restricted to text-input/empty roles).
  Safari needs zero nudge; Chromium browsers use a balanced
  `beginWebContentAccess` / `endWebContentAccess` pair so
  `AXEnhancedUserInterface` is always restored. For questions without an
  explicit page reference while a supported browser is frontmost, ambient
  relevance matching (`BrowserPageIntent.shouldCheckAmbientBrowserPage` +
  `BrowserPageContext.hasRelevantOverlap`) attaches the page only when it
  actually matches the question. `BrowserPageContext.selectExcerpts` fits long
  pages into `12,000` prompt characters (`7,000` in combined Page+Web mode,
  `4,000` alongside ink-explain) by retaining the ~20% opening intro plus
  query-ranked sections (with heading/neighbor context) reassembled in original
  document order, wrapped in injection-safe untrusted-data framing
  (`BrowserPageContext.promptBlock`, `pageQuestionSystemPrompt`). Page-first
  routing (`BrowserPageIntent` in `ConversationRouter`) keeps explicit webpage
  questions grounded on the open page rather than hijacking to browser
  navigation or standalone web search, and
  `TurnTargetPlanner.decideNoVisionFallback` + `TurnPromptPlanner` give full
  parity across Studio Broker, T3 Pi, and text-only T3 Maple (`0` images).
  Explicit supplemental web phrasing
  (`BrowserPageIntent.wantsSupplementalWebSearch`) or the opt-in
  `ModelPreferences.autoWebSearchOnPageGap` toggle (default `false`, 100%
  local, triggered on `BrowserPageIntent.mayBenefitFromWebEnrichment`) combines
  the open page with `WebReachTool` (`BrowserPageContext.webSearchQuery`,
  `pageAndWebSystemPrompt`, `"checking the web…"`) and gracefully falls back to
  a page-only answer if web search fails or returns empty. Run
  `swift run localbrain-harness --probe-browser-page [filter]` for a zero-model
  local Accessibility read diagnostic.
- **Live activity status**: `TurnActivityStatus`
  (`Sources/LocalBrainKit/TurnActivityStatus.swift`) models live turn progress
  (page reading/ready/fallback, screen/circled-ink reads, web search, local
  thinking, sketching, and 2D/3D visual stage builds) and renders both as a
  status pill beside the blue cursor spinner in `BlueCursorView` and in
  `CompanionPanelView`'s header + live activity strip, with distinct local
  (`LOCAL`, blue) vs online (`WEB`, amber) styling.
- **Top-center Chat History notch (dual text + voice chat)**: `ChatHistoryStore` /
  `ChatHistoryEntry` (`Sources/LocalBrainKit/ChatHistory.swift`) retain up to `50` display
  turns (`maxDisplayEntries`) with `ChatInputSource` (`.voice`, `.text`, `.liveCompanion`,
  backward-compatible decoding → `"You"`, `"You · Typed"`, `"You · Live"` badges),
  `ChatHistoryStore.normalizeTypedInput(_:)` for trimming/normalizing typed input, live
  streaming updates stripped of `<think>` / `[POINT]` / `[SHAPE]` / `[HIGHLIGHT]` / `[MOTION]` /
  `[STEP]` tags via `sanitizeDisplayText`, route/backend/model/latency metadata, and clipboard
  export, while slicing the last `10` completed exchanges for LLM prompt history
  (`promptExchanges()`). `ChatHistoryNotchWindow.swift` (`ChatHistoryNotchModel`,
  `ChatHistoryNotchView`, `ChatHistoryNotchPanel`, `ChatHistoryNotchWindowController`)
  renders a slim `176 × 24` pt dark-glass pill dead-flush with `screen.frame.maxY`
  (`constrainFrameRect`, `.mainMenuWindow + 3`, `safeAreaRegions = []`, seamless `y = 0` bezel);
  hovering (`70 ms` open intent, `340 ms` grace close) or clicking expands it into a
  `468 pt`-wide scrollable dropdown with a bottom **text + voice composer bar** (compact
  **Mic** toggle, multiline **`1...4`-line composer** with `Return` send / `Escape` blur +
  frontmost-app focus restore, **Speak Aloud** toggle backed by
  `ModelPreferences.speakTextChatReplies` — **silent by default** for typed turns — and
  **Send / Stop** button) plus emerald **`⚡ Local · 0 LLM`** badges on zero-LLM desktop, browser,
  app, and clipboard routes, 2-tap **`Clear?`** confirmation, and `.pointerCursor()` affordances,
  dispatching typed turns through the exact same unified
  `CompanionManager` pipeline across Studio Broker, T3 Pi, and T3 Maple (Chat, Screen/OCR,
  Safari/Browser Page Q&A, Pointing/Clicking, 2D Sketch, 3D Visual Stage, Web Lookup, Computer
  Use/Drive, Drafts, Bear Notes, Spotify, Timers, Bengali/English, Self-Introspection).
  `ChatHistoryNotchPanel` uses focus-safe `.nonactivatingPanel` + `canBecomeKey = true` +
  `becomesKeyOnlyIfNeeded = true` + `canBecomeMain = false` (plus `sharingType = .none`
  screen-share invisibility and multi-monitor anchored screen lock while open/pinned):
  hovering, scrolling, or clicking `Copy`/`Copy All`/`Pin`/`Clear?` never steals focus from
  Safari/Xcode/Zoom, while clicking the collapsed pill or composer focuses the text field
  (`Escape` restores focus to the frontmost app cleanly; clicking outside resigns key), and
  auto-collapse is suppressed while pinned, focused, holding unsent draft text, or streaming.
  Toggleable via `ModelPreferences.showChatHistoryNotch` (`"Top-center chat history notch"` in
  **Overlay & Web**, default `true`) and surfaced by `LocalClickySelfGuide`
  (`"can I type to you?"` / `"how do I use text chat?"` / `"how do I see my chat history?"`).
- **Sketches**: with drawing on, `DrawingRouting` sends "draw tic tac toe on the screen"
  to `.screenSketch` (and "clear that" to `.clearMarks`) before the mark patterns.
  `SketchIntent.parse` reads the figure, placement (nine regions), size and tic tac toe
  moves, and recognizes natural conceptual phrasing ("sketch this/that/it out", "draw this out",
  "visualize", "map out", "under the hood", etc.); the verbs put, place, make, show me, give me,
  add and create count only for a template figure. `SketchTemplate` draws named figures with no
  model call, an empty board unless moves or "game in progress" are said, and speaks the real
  position. Conceptual freeform sketches run on the `.chat` role with no screenshot (working
  identically across Studio Broker, T3 Pi, and text-only `pi-maple`; conversational back-references
  via `SketchIntent.isConversationalReference` attach the last 2 chat exchanges) as a step sketch
  (`SketchPrompts.stepSketch`, up to 6 steps, 24 `SHAPE` tags, and 12 `MOTION` tags, labels in the
  SHAPE label field, read as it streams by `SketchStepStream`, so step 1 is spoken and drawn while
  step 2 is written; each step's marks bind to its sentence in a hold-mode `SpeechMarkScheduler`)
  behind `SketchLimits.freeformEnabled`, always in the middle. Conceptual sketches render via the
  Rough.js/Excalidraw-inspired `HandDrawnStroke` engine (`HandDrawnStrokeBuilder` smooth organic
  bowed cubic/quadratic curves, `SketchDrawPacing` sequential length-proportional pen pacing,
  trailing Pass 2 echo stroke, delayed glass fill/label reveal), 5 semantic colors (`blue`,
  `amber`, `green`, `coral`, `violet`), 120 FPS `SketchMotion` (`flow`/`pulse`/`move`/`orbit`),
  an auto-framed dark-glass backdrop (`SketchBackdropBounds`), cursor-traces-stroke-tip
  (`SketchPathSampler.activeStrokeTip`), and a floating controls pill (`SketchControlsPillWindow`:
  `Pause`, `Replay`, `Keep`, `Clear`/`Esc`). An unkept sketch holds 20 s
  (`SketchTiming.holdSeconds`); "keep it" (or "and keep" in the request) keeps it until "clear" or quit, in
  its own `sharingType = .none` window (`KeptSketchWindows`, with a "Kept. Say clear to remove." pill), never on a key press. `SketchCanvas` is the
  pure record (groups of steps and grid tags, kept flag): "add ..." extends a kept sketch
  (`SketchPrompts.extend`), "undo that" pops a group, "describe the sketch" reads the steps with no model call.
  `ClearMarksIntent` accepts figure names ("clear the
  tictac", "erase the star"); a clear with nothing drawn says "nothing is drawn right
  now." (the key press clears first, so the app remembers `marksShownAtPress`). A sketch
  turn records `SketchHistory.note` ("(drew a star)") in history, not its sentence. A
  freeform sketch with tags but no sentence speaks `SketchLimits.drawnSentence`.
- **Visual stage (2D & offline 3D)**: with drawing on, dynamic, simulation, and 3D requests
  (`simulate`, `animate`, physics, sorting, curves, orbits, 3D geometry/surfaces/vector fields, and
  mechanical/anatomical/hardware/cutaway 3D models like V8 engines, jet turbines, human heart
  cutaways, or F-35 hover) route via `VisualStageIntent.wantsSimulation` /
  `VisualStageIntent.wants3D(_:)` to `.visualStage` on the `.chat` role (`maxTokens: 3600` for 3D)
  with no screenshot — working identically across Studio Broker, T3 Pi, and text-only `pi-maple`
  (`0` images) (`VisualStagePrompts.systemPrompt(is3D:)`, `VisualStageParser`,
  `VisualStage3DStreamExtractor`, `VisualStageSandbox`, `VisualStage3DEngine`, `VisualStagePanel`).
  **Predictable explicit 3D/2D routing:** any visual/show/build/sketch request mentioning `"do a 3d
  rendering of …"`, `"give me a 3d rendering of …"`, `"3d rendering of …"`, `"3D"`,
  `"three-dimensional"`, or `"3D model of …"` routes to 3D regardless of domain keyword (while
  plain 3D questions stay on `.text`), and explicit `"in 2D"` / `"flat diagram"` overrides back to
  native 2D sketching (unless paired with a simulation verb or explicit 3D). The model streams `[SAY]` narration (spoken early) followed by a
  `[STAGE]` HTML/SVG/CSS/Canvas2D/WebGL fragment rendered in a floating non-activating offline
  `WKWebView` with non-persistent storage, `WKContentRuleList` network blocking +
  `about:blank`-only navigation, strict CSP (`default-src 'none'`, zero external URLs), static HTML
  sanitization (`sanitizeExternalReferences`), JS network neutralization
  (`fetch`/`XMLHttpRequest`/`WebSocket`/`sendBeacon`), virtual-time controls (`Play`/`Pause`,
  `0.5×`/`1×`/`2×`, full document reload on `Replay`, Reduce Motion support), header-only window
  dragging (`isMovableByWindowBackground = false` + `WindowTitlebarDragHandle`) so pointer drags
  always orbit the 3D scene smoothly, `820×520` 3D framing (clamped to the active screen's visible
  frame), the built-in offline `window.LCInk` Rough-style 2D SVG helper, and the zero-dependency
  100% offline **`window.LC3D`** hardware-accelerated WebGL1 PBR/Blinn-Phong 3D renderer (with
  automatic Canvas2D Painter's Algorithm fallback; `VisualStage3DEngine.swift`:
  `window.LC3D.createScene`, GPU `DEPTH_TEST`, two-pass opaque + back-to-front translucent cutaway
  rendering, smooth crease-angle normals, metallic/roughness/emissive/Fresnel-rim shading,
  hierarchical `createGroup` transforms, 16 built-in primitives — `addCube`, `addBox`, `addSphere`,
  `addCylinder`, `addCone`, `addTorus`, `addGear`, `addCapsule`, `addTube`, `addPlane`, `addGrid`,
  `addAxes`, `addVector`, `addCurve3D`, dynamic `addSurface`, `addLabel3D` — Retina HTML projected
  3D callout labels, built-in `addToggle`/`addSlider` HUD controls, `shaded`/`sketchy`/`glass`
  styles, interactive drag-to-orbit, scroll-to-zoom, and double-click & toolbar `"Reset View"` via
  `window.__lcControl.resetCamera()`). **Real-time 3D streaming & progressive draw-in:** while the
  LLM streams `[STAGE]` code, `VisualStagePanel`'s `showLiveStreaming3D` mounts
  `VisualStageSandbox.live3DStreamingHTML` immediately (live orbiting 3D grid +
  `window.__lcLiveStream`) and `VisualStage3DStreamExtractor` dispatches completed `add*`
  primitives live every ~120 ms; inside `window.LC3D`, `progressiveBuild` draws every 3D primitive
  sequentially via non-mutating **blueprint-wireframe → solid PBR materialize** (plus tip-to-tail
  3D curves/vectors and staggered labels) synced to virtual time (`Pause`/`0.5×`/`1×`/`2×`, with
  `Replay` always replaying progressive draw-in from 0%).
- **Pointing**: on a `.screenPoint` turn the grounding model (preferring dedicated
  grounders via `SelectionContext` at `temperature: 0.0`, with `[0, 1000]` normalized
  coordinates for `Holo-3.1-35B-A3B`, `Qwen3.6` / `Qwen3.5`, `UI-TARS`, `OS-Atlas`,
  `UGround`, `ShowUI`, `Aria-UI`, `GTA1`) emits a tag —
  `[POINT:x,y:label]`, qwen2.5‑vl's attribute form `[POINT x="x" y="y"]`, Holo JSON/XML/point
  fallbacks, or a bare box — which `PointingTagParser` reduces to a center point in
  screenshot‑pixel space; `CompanionManager` maps that to a global AppKit coordinate;
  `BlueCursorView` animates the cursor. Unchanged overlay. (Use a directive prompt —
  `screenPointResponse` — to keep the tag‑return rate high; the conversational prompt drops
  it ~half the time.) When AX hit/snap misses on dense UIs, conditional 2-pass
  `CropZoomGeometry` localization (32 px stride rounding for Holo/Qwen3.5) refines the
  target without wasting a second pass on easy hits.
  A request that names a window or app (`PointingTarget`) gets `windowTargetLine` after
  the user's words; the system prompt is unchanged. Grounding turns send no history. The
  article is optional and bar, box, input, composer, search bar and sidebar are control
  nouns. `wantsPointing` also catches "where the X is", "find out where ...", "find /
  tell me / show where the ..."; `PointingFollowUp` puts the last pointing object into a
  follow-up ("point out to me again"); `PointSnap` + `PointSnapper` then move the model's
  point onto the matching window's title bar (title or app name, else menu bar, containing,
  nearest within 60 pt) or the matching small Accessibility element (radius 120 pt, label overlap
  0.5, no containers, 150 ms budget). "Title bar" is a window cue, "menu bar" a control noun. Prompt text is never changed for any of this.
  **Zero-image AX + OCR grounding (all 3 engines):** when the selected backend/model for
  `.screenPoint`, `.screenClick`, or point-then-draw marks (`circle/underline/arrow the Save
  button`) is text-only (Studio Broker, T3 Pi, or T3 Maple), `CompanionManager` skips image
  attachments (`0` images) and combines `AXBackend().interactiveElements` (mapped from CG global
  points into screenshot pixels via `ScreenMapping`) + deduplicated on-device Apple Vision
  `OCRTextBox` items (`ScreenTextRecognizer.recognizeTextBoxes`) via
  `TextGroundingContext.promptBlock(...)` and `TextGroundingContext.pointSystemPrompt(...)`
  (`turnLabel`: `Point→AX+OCR`, `Click→AX+OCR`, or `Draw→AX+OCR`), while keeping
  `cursorScreenCapture` so `PointingTagParser` (bypassing normalized `0..1000` rescaling),
  `PointSnapper`, `BlueCursorView`, `scheduleRealClick`, and `lastPointingDiagnostic` run
  identically across vision and text-only models. Vision-capable models continue using native
  vision pointing automatically.
  **App/Site `SKILL.md` spatial hints (`AppSkillRegistry`):** 10 built-in app/site skills
  (Xcode, Safari, Chrome, Finder, Mail, Gmail, GitHub, Slack, Figma, Terminal) plus user
  overrides in `~/Library/Application Support/LocalClicky/app-skills/*/SKILL.md` (host >
  bundleID priority, capped at `<= 3,500` chars) are injected on screen, pointing, and Drive
  turns across Studio Broker, T3 Pi, and T3 Maple — leaving pinned `inkDescribe` byte-for-byte
  untouched.
- **Email drafts and Bear notes**: "draft an email to X in gmail saying ...", natural "hey, email <address/name> ...", and
  "send an email to <address/name> ..." (`EmailDraftPlanner`, route `.draftEmail`) alongside
  "write a note in bear: ..." (`BearNotePlanner`, route `.bearNote`) are checked first in `ConversationRouter.route`. A
  draft run (`DraftRunDriver`, `DraftRunWorld`, the app's `DraftAgentRun`) writes the body with `DraftWriter` (Studio
  model; Studio off falls back to the gist plus a short spoken notice), then opens a Gmail compose link or a Fastmail
  mailto link in the background. It never auto-sends; `SendGuard` is strictly preserved and also refuses "click send" turns. "Use the current draft" and
  replies read Gmail's page (gated at run time: `beginWebContentAccess`, then 4 s to find the web area) and write the body
  by AXValue; they press only message rows and the Reply button, never a link, through `AXBackend.press` and its SendGuard
  backstop. Every guessed AX label lives in `LabelMap` (fix labels there only). A reply answers the newest message: a second writer call quotes the page text as delimited data (never logged).
- **Computer use**: "go to youtube and play X" (`AgentTaskPlanner`, route `.playMedia`; "can you play X" and
  "i want you to play X" count without the word youtube) is one fixed plan with no model. It reads the video
  from youtube's search page first (`YouTubeSearchResults`), asks naming the title, and opens the watch page
  only after the yes (with a `10 s` background direct-open verify window, re-nudging web access once on
  `nil` `pageURL`, matching target `videoID` across all Chrome windows, and checking shallow tab-strip
  audio indicators `Mute tab` / `Audio playing` while rejecting `Unmute`/`Muted`); the Accessibility page path is the fallback, and a direct open whose page cannot be
  read ends `opened`, not `playing`. `MediaRunDriver` drives `MediaRunMachine` through a
  `MediaRunWorld` (the app's is `MediaAgentRun`). Chrome only; presses with `AXPress` through
  `ActionBackends.current()` (`AXBackend`) so the real cursor never moves. Chrome's page is made readable once per run, before the open (`AXBackend.beginWebContentAccess`), with `AXManualAccessibility`, else (Chrome 155 says unsupported, or two other failures) `AXEnhancedUserInterface` for that run only, restored at the end (`WebContentAccess`). One consent yes per
  run before the press (silence for 20 s is no); background by default (Chrome opens without
  activating, no app is activated, no interlock), and only "in the foreground" makes any user key
  or a 12 pt mouse move stop it (agent keys carry `InputInterlock.agentEventTag`). Page text goes to the card, never the
  voice (`AgentNarration`). Caps in `AgentCaps` (a cold Chrome launch gets `pageLoadColdSeconds`). Details and plan deviations:
  `docs/ARCHITECTURE.md`, "Computer use: play a video".
- **Unified Computer Use & Drive mode**: built directly into Talk (`Ctrl + Option`, Hold or
  Tap toggle) and Continuous Live Companion (`Shift + Control + Space`) with no separate Drive
  shortcut required. Natural voice triggers classified by `ComputerUseIntent`
  (`ConversationRoute.computerUse` — e.g. `"do this for me"`, `"do that for me"`,
  `"go ahead and …"`, `"scroll down and fill out the contact form at the bottom"`,
  `"fill out the form at <url>"`, `"fill out …"`, `"type … into …"`, `"sign in to …"`,
  `"download … from …"`, `"upload … to …"`, `"drive …"`, and multi-step chains like `"open Safari
  and search …"`, never stealing single-shot deterministic routes) feed directly into
  `handleDriveTranscript` → `AgentLoop` → `DriveAgentRun` → `RiskGate` + `SendGuard`
  (`docs/plans/computer-use-unified-plan.md`, benchmarked in
  `docs/benchmarks/cua-hybrid-baseline.md`, `docs/benchmarks/system-one-fast-drive-eval.md`, and
  `docs/benchmarks/live-e2e-studio-baseline.json`). On PTT press, `SpeculativePrefetchPolicy`
  (`<= 3.0 s` TTL, blocked-app exclusion) prefetches AX + browser `pageHost` + screenshot into
  `DriveInitialPrefetch` (`0 ms` Step-1 observe), with concurrent `async let` `DriveAgentRun.observe()`
  on later steps. `AXBackend.type` handles empty `nil` `kAXValueAttribute` web inputs,
  `DriveModelInput.userText` + `ComputerUsePrompts` enforce multi-field compact streaming batching
  ("no prose", "NEVER click Send/Submit -> done"), optional `personalQuickFacts` injects for
  non-sensitive fields, `AXSettlePoller` uses fast `60 ms / 120 ms` settle on confirmed typing, and
  `preferredTargetBundleID` pins browser targeting after background `open_url`.
  `DriveModelGuard.executionMode(...)` /
  `allowsComputerUse(...)` selects `DriveExecutionMode`: `.visionAndAX` on vision-capable
  backends (Studio Broker / T3 Pi: screenshot + `[e1]..[eN]` AX refs, `DriveSettings.maxSummaryCharacters` = 1500)
  or `.accessibilityOnly` on text-only backends (`pi-maple`: `0` images, AX refs up to
  `DriveSettings.maxTextOnlySummaryCharacters` = 3600 + `open_app`/`open_url`/`key`/`scroll`/
  `wait`/`ask_user`/`done`). Each step harvests reading-ordered indexed Accessibility refs
  (`[e1]..[eN]` via `AXBackend.interactiveElements(pid:budget:)` + clock/ref-normalized
  `ComputerUseRefFormatter.diffSummary` with `0/4` false diffs, backed by pure-Swift
  `AXSnapshotReadCache` 17-attr single-IPC batch reads with strict pre-read `AXSecureFieldGate`
  excluding `AXValue`/`AXSelectedText`/`AXFocused`, `AXWrapperPolicy` 0-depth anonymous web
  wrapper skipping + `maxPhysicalDepth = 48`, bounded `AXLabelSynthesizer`
  `depth <= 3, visited <= 24, fragments <= 4` skipping `AXSecureTextField` subtrees, 1-IPC
  `AXStaleLabelGuard` before `AXPress`, PID+startTime `AXElectronEnabler` with `3.0 s`
  `.apiDisabled`/`.cannotComplete` backoff, `AXSettlePoller` (`30 ms` poll / `150 ms`
  stability / `500 ms` no-change fast exit / `2500 ms` cap + layer-0 `CGWindowList` diff
  replacing fixed Drive sleeps), and native `AXMenuBar` direct execution (`AXMenuBarActions.swift`:
  `menuBarItems`, background-safe `pressMenuItem` honoring `SendGuard`)). `ActionAdapter` parses
  single actions or multi-action batches (`{"actions":[...]}` up to `6` actions/turn — `-60%` LLM
  round-trips on a 5-step task) across `coordinateRange = 0...1000`, Qwen3.5/Holo XML
  `<tool_call><function=...>`, direct tool names `{"name":"click",...}`, 4-element `[x1,y1,x2,y2]`
  bbox centers, `.clickRef`/`.typeRef`, `.menu`, `.drag`, `.hover`, `double_click`, `right_click`,
  targeted `scrollAt`, and `"submit": true` expansion to `[type, .key("return")]`, returning
  specific `ParseError.modelFeedback` self-correction with `historySteps = 6`. `DriveLoopGuard`
  detects stuck repeats, 2-/3-cycle oscillation, scoped click caps, and empty-scroll reverse hints
  using clock-masked & ref-stripped `normalizeScreenSignature`; conditional 2-pass
  `CropZoomGeometry` (32 px stride rounding for Holo/Qwen3.5) refines clicks when AX hit/snap
  misses; `AppSkillRegistry` injects matching app/site `SKILL.md` spatial hints. Every action in a
  batch is judged individually by `RiskGate` + `SendGuard` (refuse / ask / allow, never
  shell/AppleScript or blocked system apps), enforces `needsForeground`, `targetUnchanged`, and
  takeover checks, supports `DriveTrustPolicy` (`Always in <App>` on soft-ask consent cards +
  revocable chips inside the Drive drawer when non-empty; host-scoped for web pages; `SendGuard`,
  passwords, payments, delete, and blocked system apps remain architecturally non-overridable),
  mid-flight `AgentDirective` (`.pause`, `.resume`, `.steer(String)`, `.undoLastStep`) in
  `AgentLoop` surfaced via active-only Pause/Steer/Undo controls on `DriveRunPanel`, global
  `Drive dry-run (plan only)` mode with unmistakable amber `DRY-RUN · NO CLICKS` badges across the
  popover, Drive HUD, and dashed amber `GhostPointerWindow`, deduplicated
  `DriveNarration.stopNote`, compact active-only Drive telemetry (`Step N / M`, `Batch i/k`,
  `Refining target · crop-zoom…`, `Background AX` / `Foreground` / `Dry-Run`, `Skill: <Name>`),
  asks consent on `DriveRunPanel` (`"Yes (Return)"` / `"No (Esc)"` with live timeout countdown bar,
  `CardKeyGuard`, and `DriveSettings.timeoutChoices`), and executes in the background via
  `AXBackend` (including `pressMenuItem`) or, after foreground consent / `"in the foreground"`, via
  `ClickActionExecutor` and `DriveInputExecutor` (`.drag`, `.hover`, typing, key combos, scroll —
  tagged with `InputInterlock.agentEventTag`, stopped by user keys or mouse travel per
  `InputInterlock.InterlockSensitivity`: `Sensitive` 5 pt / `Standard` 12 pt / `Drift-tolerant`
  16 pt + 64 pt cap; always-on global `DoubleEscapeKillSwitch` [`Esc` twice within `1.0 s`] across
  both background and foreground Drive/Draft/Media runs with `DriveInputExecutor.releaseAllHeldInputs()`
  safe drag rollback to `pressedAt` before `mouseUp`; and non-trustable `RiskGate` asks for
  embedded newlines / tab-then-submit payloads in `.type`/`.typeRef`), **System-1 Fast Choice &
  Top-32 Shortlister**
  (`SystemOneDecisionClient` + `DriveFastChoiceSelector` + `ModelPreferences.systemOneBackendMode`,
  fast-skipping forms/scrolls, pre-shortlisting up to `500` AX elements → top `32` via
  `DriveFastChoiceSelector.shortlistCandidates` in `~1.1 ms` preserving `[eN]` + `__escalate__`,
  loopback-only `/v1/systemone` sidecar [`scripts/run-systemone-sidecar.sh` targeting
  `omlab/VLX-Decide-1.0-2B` default, opt-in `--model d1-2b --trust-remote-code` for `LiquidAI/d1-2B`,
  and `--model valen` for `Valen-Decision-1.5` on `127.0.0.1:8311` with strict loopback & opt-in
  guards] with zero-extra-VRAM fallback to pinned Studio `oMLX` `gemma-4-e4b-it-OptiQ-4bit` 1-token
  `logprobs` [clamped to `.sidecarOnly` under `.auto` when `inferenceBackend == .piMaple`], resolving
  eligible clicks under Balanced `0.72`/`0.20` threshold with full `RiskGate`/`SendGuard` parity and
  subtle `"System-1 · XX ms"` HUD phase badge), and **Streaming Line-Action Execution**
  (`StreamingActionLineParser` + `ActionAdapter.parseActionLine` + `AgentWorld.askModelStreaming`,
  executing Action 1 as lines arrive while enforcing the `6`-action cap, `haltedOnError`, and
  `refusedChannelTurnsInARow`, verified by `CUABench` Suite 6 [`33 / 33` PASS] with `-66.7%` TTFA
  and `--live-e2e` [`13 / 13` PASS]). LocalClicky intentionally keeps pure-Swift `AXBackend` as its core
  engine (zero TCC permission split, Safari + native desktop app parity), while allowing
  optional vetted `vercel-labs/agent-browser` CDP tooling for Chromium-specific workflows.

See `docs/ARCHITECTURE.md` for the full pipeline.

## Key files

| File | Purpose |
|---|---|
| `Sources/LocalBrainKit/InferenceProvider.swift` | Shared `InferenceProvider` protocol, `InferenceBackend` enum, `ProviderCatalog`, `ModelProfile`, and `ModelProfileStore`. |
| `Sources/LocalBrainKit/PiHarnessClient.swift` | JSON‑RPC client (`PiJSONLFramer`, `PiSecurityPolicy`) for warm `pi-t3` and `pi-maple` subprocesses, with proactive `prewarm()`, warm-session `(provider, modelId)` / `thinkingLevel` RPC caching, and live-worker `cachedVersion` reuse in `probe()`. |
| `Sources/LocalBrainKit/OpenAICompatClient.swift` | Loopback OpenAI‑compatible streaming client for Studio Broker (`127.0.0.1:8895/v1`) with `/v1/models` filtering, `chat_template_kwargs` (`enable_thinking`) forwarding, zero-redirect `NoRedirectDelegate` localhost hardening, and SSE `delta.tool_calls` assembly. |
| `Sources/LocalClicky/Local/PiProcessTransport.swift` | App-layer lifecycle manager (`PiHarnessRuntime`) for warm `pi-t3` / `pi-maple` workers and quit-time shutdown. |
| `Sources/LocalClicky/Panel/ModelCreatorSheet.swift` | UI sheet for creating and managing local `ModelProfile` entries (including the `Drive` role toggle) across Studio Broker, T3 Pi, and T3 Maple. |
| `Sources/LocalClicky/Agent/AgentSessionSupport.swift` | Shared UI positioning (`AgentCardMargins`), VoiceOver, and foreground-interlock helpers across agent runs. |
| `Sources/LocalClicky/App/VoiceSessionController.swift` | Coordinates Talk (`Hold` / `Tap toggle`) shortcut transitions, audio power updates, and dictation lifecycle for `CompanionManager`. |
| `Sources/LocalClicky/App/OverlaySceneCoordinator.swift` | Manages multi-monitor cursor overlay windows, transient fade-out, assistant marks, and kept-sketch windows for `CompanionManager`. |
| `Sources/LocalBrainKit/PointingTag.swift` | Parses `[POINT:…]`, Holo JSON/XML/point fallbacks, and bounding boxes → a single center point. |
| `Sources/LocalBrainKit/CropZoomGeometry.swift` | Conditional 2-pass crop-zoom localization (32 px stride rounding for Holo/Qwen3.5) when AX hit/snap misses. |
| `Sources/LocalBrainKit/SelectionContext.swift` | Per-role model selection context prioritizing dedicated grounding models (`temperature: 0.0`) on pointing/grounding turns. |
| `Sources/LocalBrainKit/DesktopCommandPlanner.swift` | Instant zero-LLM desktop command planner (`.desktopCommand`: tabs, back/forward, zoom, scroll + 15 s stateful `"a little more"` repeat, `"undo that"` / `"redo that"` [`cmd+z` / `cmd+shift+z`], bare double/right click, copy screenshot) with strict non-hijack & `SendGuard` safety. |
| `Sources/LocalBrainKit/VoiceWritingIntent.swift` | Pure zero-bloat voice writing classifier: `.directDictate` (`0` LLM calls for `"dictate ..."` / `"type ..."`) and `.rewriteSelection` (`0` images in EN + বাংলা for `"make this shorter"`, `"fix grammar"`, `"translate this to Bengali"`, etc.). |
| `Sources/LocalBrainKit/AppSkillRegistry.swift` | 10 built-in app/site `SKILL.md` spatial hints (Xcode, Safari, Chrome, Finder, Mail, Gmail, GitHub, Slack, Figma, Terminal) + user overrides in `~/Library/Application Support/LocalClicky/app-skills/*/SKILL.md` (host > bundleID priority, `<= 3,500` chars) across all 3 engines. |
| `Sources/LocalBrainKit/TextGroundingContext.swift` | Zero-image coordinate grounding core (`OCRTextBox`, `TextGroundingAXElement`, `TextGroundingContext.promptBlock`, `TextGroundingContext.pointSystemPrompt`) enabling `.screenPoint`, `.screenClick`, and point-then-draw marks (`Point→AX+OCR` / `Click→AX+OCR` / `Draw→AX+OCR`) on text-only models across all 3 engines. |
| `Sources/LocalBrainKit/LocalPrompts.swift` | System prompts (with LocalClicky identity) for screen / text / onboarding. |
| `Sources/LocalBrainKit/ConversationRouter.swift` | Per‑turn routing: clipboard / app‑launch / browser command vs screen vs text (with page-first routing for open browser pages). |
| `Sources/LocalBrainKit/BrowserPageContext.swift` | Pure full-page browser Q&A core: `BrowserPageSnapshot`, `BrowserPageIntent` (explicit page reference, named browser matching, ambient check filter, supplemental web search, live-gap enrichment cues), `BrowserPageContext` (supported browser detection, ambient overlap check `hasRelevantOverlap`, 12,000-char relevance excerpter, injection-safe untrusted-data `promptBlock`, page/page+web system prompts, and grounded `webSearchQuery`). |
| `Sources/LocalBrainKit/TurnActivityStatus.swift` | Pure live turn activity model and formatting helpers (`TurnActivityKind`, `TurnActivityStatus`) rendered beside the blue cursor spinner in `BlueCursorView` and in `CompanionPanelView`'s header + activity strip (`LOCAL` vs online `WEB` styling). |
| `Sources/LocalBrainKit/ChatHistory.swift` | Pure bounded conversation history store (`ChatInputSource`, `ChatHistoryEntry`, `ChatHistoryStore`): up to `50` display turns with backward-compatible `.voice`/`.text`/`.liveCompanion` source tagging (`"You"` / `"You · Typed"` / `"You · Live"`), `normalizeTypedInput(_:)`, live streaming updates, `sanitizeDisplayText` stripping `<think>`/`[POINT]`/`[SHAPE]`/`[HIGHLIGHT]`/`[MOTION]`/`[STEP]` tags, route/backend/model/latency metadata, clipboard export, and `promptExchanges()` slicing the last `10` completed exchanges for LLM context. |
| `Sources/LocalBrainKit/Ink*.swift`, `ScreenMapping.swift`, `GestureSummary.swift`, `AccessibilitySummary.swift` | Ink in, all pure and unit‑tested: `InkPalette` (presets and the resolved three‑pass style, timings, cursor outline), `InkStroke` (jiggle, dwells reported at 0.35 s, marks split at 0.6 s), `AccessibilityTreeWalk` (bounded window walk + link address lookup), `InkTurn` (analyse + composite + close‑up), `InkRouting` (ink forces a screen turn), `InkAccessibilityGrid` (AX probe points), `ScreenMapping` (pixel / display / global / CG spaces). Ink out: `SpeechMarkScheduler` times each mark to the clip that speaks its sentence (`SpeechSynthesizing.onClipStart`). |
| `Sources/LocalBrainKit/PointingFollowUp.swift`, `PointSnap.swift` | Pure and unit-tested: the follow-up object of a pointing turn, and the snap decisions (title bar of a window, label match of a control) in Core Graphics points. The window and Accessibility reads are `Sources/LocalClicky/Capture/PointSnapper.swift`. |
| `Sources/LocalBrainKit/InkTurnPolicy.swift`, `PointingTarget.swift`, `Sketch.swift` | Pure and unit‑tested: naming vs explain for an ink turn (`InkQuestion`), whether a pointing request names a window, and the sketch turn (`SketchIntent`, `ClearMarksIntent`, `SketchTemplate`, `SketchLimits`, `SketchTiming`), the step sketch and its record (`SketchPrompts.swift`, `SketchSteps.swift`, `SketchLabel.swift`, `SketchCanvas.swift`; a new file because `LocalPrompts.swift` is pinned). The prompts `inkExplain`, `windowTargetLine` and `screenSketchResponse` are pinned by sha256 in the tests; clicky-eval pins the same strings. |
| `Sources/LocalBrainKit/HandDrawnStroke.swift` | Rough.js/Excalidraw-inspired organic bowed Bezier/spline stroke builder (`HandDrawnStrokeBuilder`) and length-proportional sequential pen pacing (`SketchDrawPacing`, trailing Pass 2 echo, delayed fill/label reveal). |
| `Sources/LocalBrainKit/SketchMotion.swift` | Semantic 5-color palette (`SketchColor`), `[MOTION:...]` parser (`flow`/`pulse`/`move`/`orbit`), auto dark-glass backdrop bounds (`SketchBackdropBounds`), and arc-length/cursor-tip sampler (`SketchPathSampler`). |
| `Sources/LocalBrainKit/VisualStage.swift`, `VisualStage3DEngine.swift` | Pure Phase 2 offline 2D/3D visual stage core: `VisualStageIntent` (`wantsSimulation`, `wants3D(_:)` including mechanical/anatomical/hardware/cutaway 3D, `maxTokens: 3600` for 3D), `VisualStagePrompts.systemPrompt(is3D:)`, streaming `[SAY]`/`[STAGE]` parser (`VisualStageParser`), strict-CSP HTML/JS/network sandbox (`VisualStageSandbox`) with built-in `window.LCInk` (2D) and `window.LC3D.createScene` (zero-dependency offline WebGL1 PBR/Blinn-Phong 3D renderer with automatic Canvas2D Painter's Algorithm fallback: GPU `DEPTH_TEST`, two-pass opaque + translucent cutaways, crease-angle normals, metallic/roughness/emissive/Fresnel-rim shading, hierarchical `createGroup`, 16 primitives including `addBox`/`addGear`/`addCapsule`/`addTube`, Retina HTML 3D callout labels, `addToggle`/`addSlider` HUD controls, orbit/zoom/reset). |
| `Sources/LocalClicky/Overlay/VisualStagePanel.swift` | Floating non-activating offline `WKWebView` stage window (`VisualStageNSPanel`, `VisualStageWindowManager`) with `WKContentRuleList` blocking, header-only dragging (`isMovableByWindowBackground = false` + `WindowTitlebarDragHandle`) so pointer drags orbit 3D scenes smoothly, `820×520` 3D framing clamped to the active screen's visible frame, `Play`/`Pause`, `0.5×`/`1×`/`2×`, `Replay` reload, `"Reset View"` (`window.__lcControl.resetCamera()`), and Reduce Motion support. |
| `Sources/LocalClicky/Overlay/SketchControlsPillWindow.swift` | Floating non-activating dark-glass hover controls pill (`Pause`/`Play`, `Replay`, `Keep`, `Esc`) positioned below unkept conceptual sketches. |
| `Sources/LocalBrainKit/PointThenDraw.swift` | Circle and arrow requests are drawn by the app from the grounding model's `[POINT]` (point route prompt), not from a model-written SHAPE tag: ring radius from the Accessibility frame under the point (at most 300 x 120 pt) else a named default, arrow tail toward the side with more room. Line, curve, polygon and highlight keep the shape-tag route, and `defaults write … drawCircleArrowWithModelShapeTags -bool YES` sends circle and arrow back to it for the eval. Placeholder radius and arrow length are set from DEV. The model's copy of the ink has a 3 px core floor (`InkTurn.minimumCoreWidthInImagePixels`) and its close-up is cut from the clean capture. |
| `Sources/LocalBrainKit/AgentTaskPlanner.swift`, `AgentRun.swift`, `MediaRun{Machine,Driver}.swift`, `MediaResultPicker.swift`, `MediaPlaybackCheck.swift`, `AgentNarration.swift`, `ConsentAnswer.swift`, `InputInterlock.swift`, `WebPageReading.swift`, `AttemptGate.swift`, `WebContentAccess.swift`, `YouTubeSearchResults.swift`, `EmailDraftPlanner.swift`, `ComposeTarget.swift`, `SpelledAddress.swift`, `StrictURLEncoder.swift`, `DraftWriter.swift`, `DraftPrompts.swift`, `DraftRun.swift`, `LabelMap.swift`, `BearNotePlanner.swift`, `SendGuard.swift` | Computer use (and email drafts, Bear notes, the send guard), pure and unit‑tested: trigger, caps and step record, the state machine and its driver (`MediaRunWorld` is the seam), result picker, playback checks, fixed narration, spoken yes/no, takeover rules, page-reading decisions. |
| `Sources/LocalBrainKit/AgentAction.swift`, `ActionAdapter.swift`, `RiskGate.swift`, `DriveTrustPolicy.swift`, `AgentLoop.swift`, `DriveLoopGuard.swift`, `DriveMode.swift`, `DriveCards.swift`, `ComputerUseRefIndex.swift`, `ComputerUseRouting.swift`, `SpeculativePrefetchPolicy.swift` | Unified Computer Use & Drive mode core, pure and unit‑tested: action enum (`.clickRef`, `.typeRef`, `.menu`, `.drag`, `.hover`, `double_click`, `right_click`, targeted `scrollAt`), `ActionAdapter` (`coordinateRange = 0...1000`, Qwen3.5/Holo XML `<tool_call><function=...>`, direct tool names, 4-element bbox centers, `"submit": true` expansion, multi-action `{"actions":[...]}` batches up to 6 actions/turn, specific `ParseError.modelFeedback`), `SpeculativePrefetchPolicy` (`<= 3.0 s` PTT AX + `pageHost` + screenshot prefetch TTL & blocked-app exclusion), `DriveTrustPolicy` (per-app / web host-scoped soft-ask trust overrides leaving `SendGuard`/passwords/payments/delete/blocked apps non-overridable), `DriveLoopGuard` (clock-masked & ref-stripped `normalizeScreenSignature`, stuck-repeat, 2-/3-cycle oscillation, scoped click cap, empty-scroll reverse hint), risk gate, step loop (`AgentWorld`, `AgentDirective` `.pause`/`.resume`/`.steer`/`.undoLastStep`, `historySteps = 6`, global `Drive dry-run`, `DriveModelInput.userText` + `ComputerUsePrompts` compact form batching), `DriveExecutionMode` (`.visionAndAX` vs `.accessibilityOnly`), clock/ref-normalized `[e1]..[eN]` AX index & diff (`ComputerUseRefFormatter.diffSummary`, skipping `AXSecureTextField`), multi-step & form-fill voice intent (`ComputerUseIntent` → `.computerUse`), `InputInterlock.InterlockSensitivity` presets, and card/VoiceOver/app-voice wording (deduplicated `DriveNarration.stopNote`). |
| `Sources/LocalClickyActions/{ActionBackend,AccessibilityActions,AXMenuBarActions,AXSnapshotReadCache,AXLabelAndStaleGuard,AXElectronEnabler,AXSettlePoller}.swift` | Pure-Swift `ActionBackend` / `AXBackend`: zero-scroll full-page `AXWebArea` reading, `AXMenuBarActions` (`menuBarItems` + background-safe `pressMenuItem` honoring `SendGuard`), `AXSnapshotReadCache` (17-attr single-IPC `AXUIElementCopyMultipleAttributeValues` with pre-read `AXSecureFieldGate` excluding `AXValue`/`AXSelectedText`/`AXFocused`), `AXWrapperPolicy` (0-depth anonymous web wrapper skip, `maxPhysicalDepth = 48`), bounded `AXLabelSynthesizer` (`depth <= 3, visited <= 24, fragments <= 4`, skipping `AXSecureTextField`), 1-IPC `AXStaleLabelGuard` before `AXPress`, PID+startTime `AXElectronEnabler` (`3.0 s` `.apiDisabled`/`.cannotComplete` backoff), and `AXSettlePoller` (`30 ms` poll / `150 ms` stability / `500 ms` no-change fast exit / `2500 ms` cap + layer-0 `CGWindowList` diff). Tested by `Tests/LocalClickyActionsTests` (`36` offline tests). |
| `Sources/LocalClicky/Agent/*` | `MediaAgentRun` (the app's `MediaRunWorld`: Chrome, consent, interlocks), `DraftAgentRun` and `DraftRunPanel` (the app's `DraftRunWorld` and its card), `DriveAgentRun` and `DriveRunPanel` (the app's `AgentWorld` and step/consent card with live telemetry, active-only Pause/Steer/Undo controls, `"Yes (Return)"`/`"No (Esc)"` + `Always in <App>` + live timeout countdown bar, and amber `DRY-RUN · NO CLICKS` badge), `YouTubeDirectSearch` (the search-page fetch), `AgentRunPanel` (step card, consent question), `GhostPointerWindow` (faint click‑through arrow, dashed amber in Dry-Run). |
| `Sources/LocalClicky/Actions/ClickActionExecutor.swift`, `DriveInputExecutor.swift` | Posts tagged foreground clicks (`ClickActionExecutor`) and tagged foreground typing, key combos, scroll, `.drag`, and `.hover` (`DriveInputExecutor`). |
| `Sources/LocalBrainKit/SpokenLanguage.swift` | Bilingual EN + Bengali (বাংলা) mode (`SpokenLanguageMode`), explicit STT/TTS engine preferences (`VoiceSTTPreference`, `VoiceTTSPreference`) with Maple‑mode `.onDeviceCPU` `Auto` resolution, script/Banglish/switch detection (`SpokenLanguageDetector`, 3-turn sticky context, one-off translation separation, `detectSpeechLanguage` `>= 25%` Bengali-letter threshold), and dual-boundary Bengali Unicode prompt enforcement (`responseLanguageInstruction` + `appendingUserTurnLanguageReminder`). |
| `Sources/LocalBrainKit/LocalSpeechServerClient.swift` | Loopback‑only HTTP client (`127.0.0.1:8301` default, blocking T3 ports `3773`/`3774`) for the shared Mac Studio speech sidecar (`GET /health`, `POST /v1/audio/transcriptions`, `POST /v1/audio/speech`). |
| `Sources/LocalBrainKit/ConversationalAdvocate.swift`, `SpeakerVoiceTracker.swift` | Pure 4‑stage low-latency Silent Real‑Time Conversational Advocate & Answer Cue core: `AdvocateMode` (`Coach` \| `Answer Cue` \| `Both`), `AdvocatePreset`/`AdvocateBrief` (including `captureSystemAudio`, default `true`), `AnswerCueMove` (6 tactical moves), `AdvocateEvaluation` (with dedicated `reasoning` for `FOR YOU` vs. `ask_prompt` `SAY TO THEM`), EN/BN `AdvocateNoiseGate` (backchannels + `looksLikeQuestion`), Dual-World automatic speaker diarization (`AudioCaptureSource`, multi-ally `SpeakerVoiceTracker` with `maxEnrolledAllies = 6` + `enrollmentPrompts(for:isPrimaryUser:)` / `SpeakerVoiceProfile.merge` / `EnrolledAllyVoiceprint` storing neural embedding + `< 2 ms` DSP fallback, multi-speaker room clustering up to 4 counterparties, `CallEchoDeduplicator` `3.0 s` EN + বাংলা echo bleed filter, `SpeakerAttributionMode`), bounded `12`‑turn / `24`‑claim `AdvocateSessionState` (`2 s` cooldown, `60 s` ephemeral lifetime, pinning for `caution`/`contradiction`/`high`/medium+high `verify`/`answer`, max 5 cards), 0‑image `AdvocatePromptBuilder` (prompt slices to `8` turns / `16` claims, `300`-token Coach / `240`-token Answer Cue budgets, local Personal Facts grounding & Our-Side Loyalty Rule), stream-first keyed-line `StreamingCoachCallout` / `AdvocateCoachStreamParser` (1-token `NOOP` + optional `CLAIM:`) with JSON-backward-compatible `AdvocateResponseParser`, and token-by-token `AnswerCueStreamParser` / `StreamingAnswerCue`. |
| `Sources/LocalBrainKit/LiveCompanion.swift` | Pure Tap-to-Toggle dictation (`DictationTriggerMode`) and Continuous Live Companion core: `LiveCompanionEchoGate` (`0.55 s` post-speech guard) and `LiveCompanionPolicy` (EN/BN stop-command detection, filler gating, and on-demand screen-watching hint). |
| `Sources/LocalBrainKit/LocalClickySelfGuide.swift` | Pure self-introspection detector (`SelfIntrospectionIntent`) and live runtime capability/shortcut/limitation prompt builder (`LocalClickySelfGuide`, `LocalClickyRuntimeCapabilities`) across all 3 engines. |
| `Sources/LocalBrainKit/SpokenTextSegmenter.swift` | Splits a streaming answer into speakable sentences on `.`/`!`/`?` and Bengali dari (`।`), skipping `[POINT]` tags (`SpokenTextSanitizer` expands email addresses and standalone domains, caps chunks at `150` chars, preserves `U+0980..U+09FF` and conjunct joiners, and `prepareForBengaliVITS` normalizes Bengali `৭`/`৯`, ASCII `0–9`, and unsupported ASCII punctuation for `vits-coqui-bn-custom_female`). |
| `Sources/LocalBrainKit/BrowserCommandPlanner.swift`, `CustomSites.swift` | Maps a spoken command → concrete browser URLs (known‑site table, Gmail compose, plus the user's own `ModelPreferences.customSites` name → address table, empty by default, tried first). |
| `Sources/LocalBrainKit/AppCommandPlanner.swift` | Pure NL → app‑name extraction + deterministic install‑name matching (used by the launcher and unit‑tested). |
| `Sources/LocalBrainKit/LocalModels.swift` | Default backend (`.studioBroker`), `ModelRole`, per‑role context windows, `visionModelIdMarkers` (`holo`, `qwen3.6`, etc.), `[0, 1000]` normalized pointing detection, `isDedicatedGroundingModel` (Holo, UI-TARS, OS-Atlas, UGround, ShowUI, Aria-UI, GTA1), `isLikelyGroundingCapable`. |
| `Sources/LocalBrainKit/WebReachTool.swift` | The one opt‑in cloud call: web read + search via Jina Reader (`r.jina.ai`). |
| `Sources/LocalClicky/App/CompanionManager.swift` | Central state machine; answer pipeline + actions (browser/app/clipboard/give‑text/web‑reach) + per‑role backend/model selection + blue side‑text (intro/joke) + streaming TTS. |
| `Sources/LocalClicky/App/LocalClickyApp.swift` | Menu‑bar app entry point. |
| `Sources/LocalClicky/Actions/LocalAppLauncher.swift` | Resolves a spoken app name to an installed app (Launch Services + Applications scan) and opens it. |
| `Sources/LocalClicky/Local/ModelPreferences.swift` | Persists per‑role engine overrides, Studio Broker URL, Maple working directory, model/profile selections, Chat History notch & text-chat speech prefs (`showChatHistoryNotch`, `speakTextChatReplies`), and local Silent Advocate prefs (including `enrolledAllyVoiceprints` with one-time migration from legacy `enrolledUserVoiceprint`). |
| `Sources/LocalClicky/Local/PiperSpeechSynthesisClient.swift` | Neural Piper/Kokoro/Bengali VITS TTS via sherpa‑onnx C API (in‑process, resident model) with defense-in-depth `SpokenTextSanitizer.sanitize` guard, tighter English Piper VITS variance (`noise_scale = 0.38`, `noise_scale_w = 0.38`), and runaway + collapsed-clip fallback guards. |
| `Sources/LocalClicky/Local/SpeechSynthesizing.swift` | TTS protocol + coordinator (Speech Server, Kokoro/Piper/Bengali VITS, Apple fallback) always routing `SpokenTextSanitizer.sanitize` cleaned text + streaming progress. |
| `Sources/LocalClicky/Local/AppleSpeechSynthesisClient.swift` | Fallback on‑device TTS. |
| `Sources/LocalClicky/Browser/BrowserActionExecutor.swift` | Opens planned URLs in the default browser (navigation only). |
| `Sources/LocalClicky/Voice/*` | Push‑to‑talk + Apple Speech / Whisper STT pipeline, `AdvocateAudioListener` (`AudioSegmentVADPipeline` mic VAD), `SystemAudioListener` (macOS 14+ `ScreenCaptureKit` 16 kHz mono call audio capture), and `SherpaSpeakerEmbeddingProvider` (on-device `sherpa-onnx` neural speaker embedding extractor). |
| `Sources/LocalClicky/Overlay/OverlayWindow.swift` | Blue cursor overlay (the signature feature), with the cursor outline. |
| `Sources/LocalClicky/Overlay/ChatHistoryNotchWindow.swift` | Slim top-center dark-glass dual Text + Voice Chat History notch HUD (`ChatHistoryNotchModel`, `ChatHistoryNotchView`, `ChatHistoryNotchPanel`, `ChatHistoryNotchWindowController`): `176 × 24` pt pill dead-flush with `screen.frame.maxY` (`constrainFrameRect` passthrough, `.mainMenuWindow + 3` level, `safeAreaRegions = []`, seamless `y = 0` top bezel), `70 ms` hover-open / `340 ms` grace-close or click-to-type expansion into a `468 pt` scrollable drawer with bottom composer bar (`Mic`, multiline `1...4`-line composer with `Return`-to-send / `Escape`-to-blur & frontmost-app focus restore, silent-by-default `Speak Aloud` toggle, `Send`/`Stop`), `.pointerCursor()`, emerald `⚡ Local · 0 LLM` badge on zero-LLM routes, focus-safe `.nonactivatingPanel` (`canBecomeKey = true`, `becomesKeyOnlyIfNeeded = true`, `canBecomeMain = false`), `sharingType = .none`, multi-monitor screen lock, auto-collapse suppression while pinned/focused/drafting/streaming, live streaming replies, `Copy`, `Copy All`, `Pin`, 2-tap `Clear?` confirm. |
| `Sources/LocalClicky/Overlay/AdvocateOverlayWindow.swift`, `CompanionResponseOverlay.swift` | Silent Advocate & Answer Cue HUD (`AdvocateOverlayWindow`: 1-click Copy, `.textSelection(.enabled)`, streaming card dismiss `×`, `reduceMotion`, VoiceOver high-severity announcements, `sharingType = .none`), `TopRightHUDRegistry` (non-overlapping top-right HUD stacking across Live Companion, Advocate, Drive, Draft, and Agent panels with `didChangeScreenParametersNotification` re-clamping and active cursor screen tracking), and screen-share-invisible `CompanionResponseOverlay` (`sharingType = .none`). |
| `Sources/LocalClicky/Overlay/InkTrailModel.swift` | Live ink: samples the overlay's 16 ms poll while the keys are held (no event tap), draws per screen, holds 1.5 s then fades the group. |
| `Sources/LocalClicky/Panel/*` | Menu‑bar panel UI (`MenuBarPanelManager` with `sharingType = .none`, `348 pt` `CompanionPanelView` with `@AppStorage`-persisted collapsible drawers, live status chips, `.controlSize(.mini)` switches, `· Grounder` badges, revocable `DriveTrustPolicy` chips, 1-line `App Skills` row with `Open Folder`, and WCAG AA `DS.Colors.textTertiary`). |
| `Sources/LocalClicky/Capture/SelectedTextReader.swift` | Focused selection reader & in-place writer (`insertOrReplaceFocusedText`: direct `AXSelectedText` write + clipboard-preserving `Cmd+V` fallback, strictly gated by `AXSecureFieldGate`) backing `VoiceWritingIntent`. |
| `Sources/LocalClicky/Capture/CompanionScreenCaptureUtility.swift` | ScreenCaptureKit screenshots. |
| `Sources/LocalClicky/Capture/InkTurnPreparer.swift`, `AccessibilityHarvester.swift` | At key up: composite the ink onto the press‑time JPEG, cut the close‑up, harvest AX elements under the ink (200 ms budget, off main). |
| `Sources/LocalClicky/Capture/ScreenTextRecognizer.swift` | 100% on‑device Apple Vision OCR (`VNRecognizeTextRequest`) on `InkTurn.tightOCRRect` (plus nearby crop context), full‑screen OCR fallback (`Ink→OCR` / `Screen→OCR`), and `recognizeTextBoxes` (top-left screenshot pixel coordinates for `TextGroundingContext`). |
| `Sources/localbrain-harness/main.swift` | Headless end‑to‑end verification CLI. |
| `docs/index.html`, `docs/features.html`, `docs/architecture.html`, `docs/course.html` | 4 self-contained offline HTML visualizations (`file://`, zero network): Visual Docs Hub, Feature & Usage Atlas, Architecture & Benchmarks Explorer (`13/13` E2E charts), and 5-Module Codebase Course (`15` quizzes). |
| `docs/SHORTCUTS-AND-CAPABILITIES.md` | Complete reference for keyboard shortcuts, conflict rules, per-engine capability/limitation matrix, voice triggers, zero-LLM desktop commands, app/site skills, and self-introspection. |
| `docs/VOICE-AND-ADVOCATE.md` | Guide to multilingual EN/বাংলা voice, configurable local STT/TTS stack, Maple-mode `0%` Studio default, and Silent Conversational Advocate. |
| `docs/benchmarks/live-e2e-studio-baseline.json`, `system-one-fast-drive-eval.md`, `cua-hybrid-baseline.md` | Verified Studio Broker `--live-e2e` (`13/13` PASS), System-1 & streaming line-action evaluation (`-66.7%` TTFA), and `--cua-bench` Suites 1–6 (`33/33` PASS) baselines. |

## Build & verify

```bash
scripts/fetch-tts.sh               # vendor the neural TTS runtime + Piper voice (once)
swift build                        # compile everything
swift test                         # 1,450/1,450 offline unit tests (1,414 LocalBrainKitTests + 36 LocalClickyActionsTests)
swift run localbrain-harness --selftest          # unit checks: parser + router + prompts + safety
swift run localbrain-harness --providers         # probe Studio Broker, T3 Pi, and T3 Maple
swift run localbrain-harness --ping studio-broker # live streaming turn against Studio Broker (or pi-t3 / pi-maple)
swift run localbrain-harness --drive-sim         # deterministic headless AgentLoop + DriveModelGuard simulation (12 checks: Vision+AX & text-only Maple AX-only)
swift run localbrain-harness --cua-bench         # deterministic offline Hybrid CUA & System-1 benchmark (Suites 1..6, 33/33 PASS, 0.0 px Holo Retina, 1.12 ms Top-32 shortlist, -66.7% TTFA)
swift run localbrain-harness --live-e2e --backend studio-broker  # 13/13 PASS live Skydive + Hey Clicky E2E suite (docs/benchmarks/live-e2e-studio-baseline.json)
./scripts/self-test-loop.sh                      # autonomous offline + live --backend all (Studio Broker + T3 Pi + T3 Maple) self-test & regression diff loop
swift run localbrain-harness --visual-probe [backend] [modelId] # live Phase 1 & Phase 2 (2D/3D) visual probes (studio-broker|pi-maple|pi-t3)
swift run localbrain-harness --probe-browser-page [filter]      # zero-model local AX browser page read diagnostic
swift run localbrain-harness --webreach "latest mars news" # the opt‑in web tool, end‑to‑end
scripts/build-app.sh && scripts/package-dmg.sh   # produce .app + DMG
```

Xcode is installed on the dev machine, so `swift test` runs all `1,450 / 1,450` unit tests (`1,414` `LocalBrainKitTests` + `36` `LocalClickyActionsTests`). On a
Command‑Line‑Tools‑only machine do **not** run it: XCTest ships with full Xcode; use
`localbrain-harness --selftest` instead, or run the tests in Xcode.

## Conventions

- Clear, specific, longer names over clever/short ones. Comments explain "why".
- All UI state on `@MainActor`; async/await throughout.
- **No cloud.** Do not add any network call to a non‑localhost host (the web tool and the YouTube search
  lookup above are the only exceptions), any
  telemetry/analytics, or any API key. If a feature seems to need the cloud, find
  the local equivalent (Studio Broker / T3 Pi / T3 Maple model, Apple framework, vendored model) instead. The
  neural voice runs fully on‑device: the sherpa‑onnx runtime + Piper voice are
  vendored in `vendor/sherpa/` and linked in‑process — no network at speak time.
- Keep the blue‑cursor overlay's published contract intact:
  `detectedElementScreenLocation` / `detectedElementDisplayFrame` /
  `detectedElementBubbleText`.
