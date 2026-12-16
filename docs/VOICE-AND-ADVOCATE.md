# Multilingual Voice, Local Voice Stack & Silent Conversational Advocate

LocalClicky keeps all speech recognition (STT), speech synthesis (TTS), and live conversational coaching **100% local on your Mac**—with zero cloud voice APIs, full bilingual **English + Bengali (বাংলা)** support, explicit per-engine voice controls, a **0% Studio GPU** default in Maple mode, and a completely silent visual **Conversational Advocate** HUD.

> **Interactive Offline Docs (No Server Required):** [`index.html`](index.html) (Visual Hub) · [`features.html`](features.html) (Feature & Usage Atlas) · [`architecture.html`](architecture.html) (Architecture & Benchmarks) · [`course.html`](course.html) (5-Module Course)

---

## 1. Multilingual Voice (English + Bengali বাংলা)

### Language Modes & Live Voice Switching

Choose your language mode in the menu-bar panel (`ModelPreferences.spokenLanguageMode` / `SpokenLanguageMode`):

| Mode | Short Label | Whisper Hint | Behavior |
|---|---|---|---|
| **Auto (EN + বাংলা)** *(default)* | `Auto` | `""` (auto-detect) | Detects English, Bengali script, or Romanized Bengali ("Banglish") per turn; preserves a 3-turn sticky Bengali context until you switch back, and auto-retries once with `language="bn"` if Whisper misdetects a 3rd language |
| **English** | `EN` | `"en"` | Prefers English STT/responses unless you explicitly ask for Bengali |
| **বাংলা (Bengali)** | `বাংলা` | `"bn"` | Locks Whisper to Bengali (`"bn"`) and enforces replies in natural spoken Bengali Unicode script |

You can switch languages mid-conversation by voice (`SpokenLanguageDetector.requestedResponseLanguage` + `CompanionManager`):

- **Switch to Bengali:** *"respond to me in Bangla"*, *"reply/answer/speak to me in Bengali"*, *"বাংলায় কথা বলো"*, *"বাংলায় উত্তর দাও"* (plus verb-bound Whisper phonetic slips).
- **Switch back to English:** *"switch to English"*, *"back to English"*, *"ইংরেজিতে বলো"*.
- **Automatic persistence & instant confirmation:** Explicit conversation-language switches automatically update `spokenLanguageMode` (switching to `.bengali` locks Whisper to `"bn"` so follow-up turns stay in Bengali; switching back to English returns to `.auto`). Standalone switch directives confirm immediately in the target language (*"হ্যাঁ, এখন থেকে আমি বাংলায় উত্তর দেব।"* / *"sure, i'll respond in english now."*). One-off translation queries (such as *"translate this to Bengali"*) are kept separate and do not flip your persistent mode.

When `effectiveResponseLanguage(...)` resolves to `.bengali` (including via Romanized Banglish detection or 3-turn sticky Bengali context), LocalClicky enforces strict Bengali Unicode script replies (no English or Romanized Banglish, ending sentences with Bengali dari `।` without markdown) at **both** the system prompt (`SpokenLanguageDetector.responseLanguageInstruction(for: .bengali)`) and the user-turn boundary (`appendingUserTurnLanguageReminder`) across **Studio Broker**, **T3 Pi**, and **T3 Maple** (covering chat, screen/OCR, web/page, show-text, and visual stage narration), while keeping English and pinned `inkDescribe` prompts byte-for-byte unchanged.

### On-Device Whisper Bengali Reliability (`sherpa-onnx` v1.13.3)

`WhisperTokenUTF8Bridge` and `SherpaWhisperTranscriptionProvider` resolve three `sherpa-onnx` v1.13.3 quirks for on-device Bengali Whisper STT:

- **Byte-level BPE UTF-8 bridge (`WhisperTokenUTF8Bridge`):** Escapes raw non-UTF-8 byte-level BPE tokens in Whisper `tokens.txt` into a cached UTF-8-safe PUA shadow file (`U+E100..U+E1FF`) and reassembles decoded tokens back into valid UTF-8 Bengali—bypassing `sherpa-onnx` v1.13.3's per-token `RemoveInvalidUtf8Sequences` wipeout.
- **Trailing-silence padding (`paddedSampleCountForWhisper`):** Pads trailing silence onto non-English/`Auto` audio buffers so `sherpa-onnx`'s `6 tok/s` output cap never truncates multi-token Bengali sentences mid-word.
- **In-place language switch & 3rd-language retry:** Updates Whisper's language in-place via `SherpaOnnxOfflineRecognizerSetConfig` (honored by `sherpa-onnx` v1.13.3) and automatically retries once with `language="bn"` in `Auto (EN + বাংলা)` mode if Whisper misdetects a 3rd language (e.g., Hindi/Devanagari, Gujarati, Urdu, Armenian) or returns empty Bengali.

### Bengali Script Sanitization, VITS Normalization & Streaming Segmentation

Neural TTS models (Piper / VITS / Kokoro) have strict phoneme/character vocabularies and can glitch on markdown, code fences, unsupported digits/punctuation, or raw `<think>` tags. Pure helpers in `LocalBrainKit` plus `PiperSpeechSynthesisClient` keep both English and Bengali speech clean and low-latency:

- **`SpokenTextSanitizer`** (`Sources/LocalBrainKit/SpokenTextSanitizer.swift`) & **`SpokenLanguageDetector.detectSpeechLanguage`**:
  - Strips complete, stray, and unclosed `<think>` / `<thought>` blocks, fenced code blocks, URLs, markdown markers, inline control tags (`[POINT:...]`, `[SHAPE:...]`, `[HIGHLIGHT:...]`, `[MOTION:...]`, `[e1..e999]`), and leaked JSON action/tool payloads (`0`-leak TTS audit).
  - Routed everywhere in `SpeechSynthesisCoordinator` (`cleaned` text passed to Speech Server, Piper/Kokoro, and Apple TTS with no sanitizer bypass) plus defense-in-depth `SpokenTextSanitizer.sanitize` inside `PiperSpeechSynthesisClient`.
  - Expands email addresses (`bob.smith@gmail.com` → `"bob dot smith at gmail dot com"`) and standalone domains cleanly into speakable words before synthesis so `espeak-ng` / Piper never trip on `@` or `.com`.
  - Preserves ASCII text alongside the full **Bengali Unicode block (`U+0980..U+09FF`)**, **Bengali dari (`।`, `U+0964`)** (normalizing double dari `॥` → `।`), and **conjunct joiners (`ZWNJ U+200C` / `ZWJ U+200D`)** when Bengali script is present.
  - **Bengali VITS normalization (`prepareForBengaliVITS` + `PiperSpeechSynthesisClient`):** Normalizes Bengali digits `৭`/`৯` (absent from `vits-coqui-bn-custom_female`'s `tokens.txt`), ASCII digits `0–9`, and unsupported ASCII punctuation (`:`, `;`, `(`, `)`, `/`, `%`, `'`) so numbers and punctuation are spoken cleanly instead of silently skipped.
  - **Anti-blabber hardening:** Caps synthesis chunks at `150` characters (`defaultMaxChunkCharacters = 150`), runs English Piper VITS with tighter stochastic variance (`noise_scale = 0.38`, `noise_scale_w = 0.38`) plus both runaway (`maxPlausibleAudioDurationSeconds`) and collapsed-clip (`< 0.08 s` for `>= 18` chars) fallback guards in `PiperSpeechSynthesisClient`, and requires **`>= 25%` Bengali letters** (or zero Latin letters) in `SpokenLanguageDetector.detectSpeechLanguage` so a single stray Bengali glyph can never route an English sentence to Bengali VITS.
- **`SpokenTextSegmenter`** (`Sources/LocalBrainKit/SpokenTextSegmenter.swift`):
  - Streams speech **sentence-by-sentence while the LLM is still generating**, skipping complete `[POINT:...]`, `[SHAPE:...]`, and `[HIGHLIGHT:...]` tags and holding back unclosed tags or `<think` prefixes.
  - Detects complete sentence boundaries on **Bengali dari (`।`)** as well as `.`, `!`, `?` followed by whitespace (and newlines), then flushes the final sentence on stream end.

### One-Command Local Model Setup

Run the bundled download script to install 100% offline `sherpa-onnx` models from official `k2-fsa/sherpa-onnx` GitHub Releases:

```bash
# Default: Whisper large-v3-turbo (lean int8) + Bengali neural TTS (vits-coqui-bn-custom_female)
#          + Neural Speaker ID (3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx, ~29 MB)
./scripts/fetch-bengali-voice.sh

# Install only the neural speaker ID model (3D-Speaker CAM++, ~29 MB)
./scripts/fetch-bengali-voice.sh --speaker-id-only

# Also install Kokoro-82M English neural TTS upgrade (kokoro-en-v0_19)
./scripts/fetch-bengali-voice.sh --kokoro

# Other common options
./scripts/fetch-bengali-voice.sh --whisper=small          # or medium, turbo, base
./scripts/fetch-bengali-voice.sh --tts-only               # Bengali VITS TTS only
./scripts/fetch-bengali-voice.sh --stt-only --whisper=medium
./scripts/fetch-bengali-voice.sh --kokoro-only            # Kokoro-82M English TTS only
```

The script installs models into **both** locations and strips macOS quarantine attributes automatically:

1. `vendor/sherpa/{voice-bn,asr-whisper,speaker-id,voice-kokoro}` — picked up by `swift run` and bundled by `scripts/build-app.sh`.
2. `~/Library/Application Support/LocalClicky/sherpa/{voice-bn,asr-whisper,speaker-id,voice-kokoro}` — picked up immediately by an already-installed `/Applications/LocalClicky.app` with no rebuild required (`SpeechSynthesisCoordinator.reloadOptionalVoices()`).

### Graceful Bengali Text Fallback

If a turn resolves to Bengali and no local Bengali TTS voice is available yet (no running Speech Server, no `sherpa/voice-bn`, and no macOS Bengali system voice), `SpeechSynthesisCoordinator` fires `onMissingVoiceForLanguage(.bengali, text)` instead of going silent. `CompanionManager` displays the Bengali reply visibly beside the blue cursor and logs a one-time hint to run `./scripts/fetch-bengali-voice.sh`.

---

## 2. Configurable Local Voice Stack & Maple-Mode 0% Studio Default

### Explicit STT & TTS Engine Pickers

Both speech directions are independently configurable in the panel (`ModelPreferences.voiceSTTPreference` / `voiceTTSPreference`):

| Picker Option | STT Resolution (`VoiceSTTPreference`) | TTS Resolution (`VoiceTTSPreference`) |
|---|---|---|
| **Auto (Best Available)** | On **Studio Broker / T3 Pi**: Studio Speech Server (`127.0.0.1:8301`) → on-device Whisper CPU (for `Auto`/`বাংলা`) or Apple Speech. On **T3 Maple**: resolves strictly to **On-Device CPU** (`0%` Studio load). | On **Studio Broker / T3 Pi**: Studio Speech Server (`svara-tts`) → Kokoro-82M (EN) / Piper Ryan (EN) / Bengali VITS (BN) → Apple Voice. On **T3 Maple**: resolves strictly to **On-Device CPU** (`0%` Studio load). |
| **Studio Speech Server (`127.0.0.1:8301`)** | Prefers loopback Speech Server (`<= 350 ms` `/health` check on press), falling back to local Whisper/Apple if offline. | Prefers loopback Speech Server (`svara-tts`), falling back to local neural CPU / Apple Voice if offline. |
| **On-Device CPU** | In-process `sherpa-onnx` Whisper CPU (`SherpaWhisperTranscriptionProvider`), falling back to Apple Speech if Whisper weights are not installed. Never contacts `127.0.0.1:8301`. | In-process `sherpa-onnx` CPU neural voices (`Kokoro-82M` → `Piper en_US-ryan-medium` for EN; `vits-coqui-bn-custom_female` for BN) → Apple Voice. Never contacts `127.0.0.1:8301`. |
| **Apple Built-In** | On-device macOS Speech (`AppleSpeechTranscriptionProvider`, `en-US`). | macOS `AVSpeechSynthesizer` (`AppleSpeechSynthesisClient`), plus cursor side-text fallback if Bengali voice is absent. |

### Maple-Mode 0% Studio Guarantee

When `activeBackend == .piMaple` (including via **Use T3 Maple**, `CompanionManager.applyMapleOnlyPreset()`):

1. `VoiceSTTPreference.auto.effectivePreference(activeBackend: .piMaple)` and `VoiceTTSPreference.auto.effectivePreference(activeBackend: .piMaple)` resolve strictly to **`.onDeviceCPU`**.
2. Neither `LocalSpeechServerClient` nor `127.0.0.1:8301` is probed or called (`effectiveAllowsStudioSpeechServer == false`), guaranteeing **0% Mac Studio GPU / speech-server load**.
3. Every inference role (`chat`, `vision`, `grounding`, `drive`) defaults to **T3 Maple** and `advocateBackendOverride` is cleared to follow `chat`.
4. **Every engine remains individually overridable**—you can still explicitly pick `Studio Speech Server (8301)` or `Apple Built-In` for STT/TTS, or pin a specific role backend, whenever you want a hybrid setup.

### Shared Loopback Speech Sidecar Contract (`127.0.0.1:8301`)

`LocalSpeechServerClient` (`Sources/LocalBrainKit/LocalSpeechServerClient.swift`) talks exclusively to loopback hosts (`127.0.0.1`, `localhost`, `::1`, never T3 control-plane ports `3773`/`3774`) over an ephemeral, cookie-free `URLSession`, matching `~/code/inkling-eval/voice_stack/speech_server.py`:

| Endpoint | Method | Contract |
|---|---|---|
| `/health` | `GET` | Fast probe (`0.35 s` on PTT press, `0.5 s`–`0.8 s` refresh). Returns `{ "ok": true, "dual_worker": ..., "stt_backend": ..., "tts_backend": ..., "sample_rate": ... }`. |
| `/v1/audio/transcriptions` | `POST` (`multipart/form-data`) | Sends `file` (`audio.wav`, 16 kHz mono PCM16 WAV) and optional `language` (`"en"` / `"bn"`). Decodes `{ "text": "..." }` plus optional diagnostics (`lang`, `bengali_chars`, `devanagari_chars`, `devanagari_bleed_rate`, `bengali_ratio`). Backed by `whisper-large-v3-turbo`. |
| `/v1/audio/speech` | `POST` (`application/json`) | Sends `{ "input": "...", "voice": "English (Female)" \| "Bengali (Female)", "response_format": "wav" }`. Returns raw WAV audio synthesized by `svara-tts-v1-8bit`. |

### Why Voice Never Loads Inside oMLX (`127.0.0.1:8895`)

The Mac Studio oMLX server behind Studio Broker (`127.0.0.1:8895`) runs with `maxNonPinnedResident: 1` to protect unified memory for large chat/vision models, and `OpenAICompatClient` explicitly filters out `audio_tts`, `audio_stt`, and `embedding` models. Loading Whisper or TTS inside oMLX would evict the active LLM/VLM on every turn and cause severe reload thrashing. Keeping speech isolated in either the dedicated loopback sidecar (`127.0.0.1:8301`) or in-process CPU `sherpa-onnx` keeps both chat/VLM inference and voice latency fast and contention-free.

---

## 3. Silent Real-Time Conversational Advocate & Answer Cue

The silent overlay listens passively to live conversations (calls, interviews, medical visits, vendor negotiations, technical reviews) in **both English and Bengali (`বাংলা`)** (as well as bilingual `Auto`) and surfaces **glanceable, 100% silent visual coaching or live answer cue cards** without ever speaking out loud (`tts_enabled = false`), taking screenshots (`0` images), or appearing on screen shares (`sharingType = .none`). It runs on the same fixed `sherpa-onnx` Whisper STT pipeline (`WhisperTokenUTF8Bridge` + trailing-silence padding + in-place language switching / `bn` auto-retry), pairs it with the deterministic EN/BN `AdvocateNoiseGate`, and lets you choose output language via the `Auto` / `EN` / `বাংলা` callout language selector.

### 3 Silent Overlay Modes (`AdvocateMode`)

All three modes share the same audio-only pipeline (`AdvocateAudioListener` mic + optional `SystemAudioListener` `ScreenCaptureKit` call audio through the shared `AudioSegmentVADPipeline` + Whisper STT), toggle shortcut (`Option + Shift + Space`, configurable), zero audio output, zero screenshots, screen-share invisibility, EN + বাংলা support, and full 3-backend parity. Switch modes with **1 click** either in `CompanionPanelView` or directly inside the floating `AdvocateOverlayWindow` status pill:

| Mode (`AdvocateMode`) | Pill Label | Purpose |
|---|---|---|
| **Coach** (`.coach`) | `Coach` | Classic Advocate: batches rapid speech (`1.2 s` coalescing), watches for questionable claims, pressure tactics, and contradictions against the 24-item Claims Ledger, and streams Coach cards (`FOR YOU` + `SAY TO THEM`) live word-by-word (`StreamingCoachCallout` / `AdvocateCoachStreamParser` / `StreamingCoachCardView`) with 1-token `NOOP` on idle turns. |
| **Answer Cue** (`.answerCue`) | `Answer` | Snappy live meeting/conversation prompter: detects incoming EN/BN questions via `AdvocateNoiseGate.looksLikeQuestion`, skips the `1.2 s` Coach coalesce wait (`0.25 s` fast floor), and streams crisp 2–4 bullet talking points live token-by-token (`AnswerCueStreamParser` / `StreamingAnswerCue`) directly into the HUD card (emitting `NOOP` on small talk). |
| **Both** (`.hybrid`) | `Both` | Hybrid mode: fast-tracks incoming questions through streaming **Answer Cue** while running live streaming **Coach** claim/contradiction checks on statements. |

### Universal Toggle Shortcut & Decoupled Shortcuts

| Mode | Default Shortcut | Preference Key | Behavior |
|---|---|---|---|
| **Push-to-Talk** | `Control + Option` (hold or tap-toggle) | Push-to-talk monitor | Normal voice Q&A, screen describe, pointing, sketching, and voice-triggered Computer Use |
| **Continuous Live Companion** | `Shift + Control + Space` (toggle) | `localClicky.liveCompanionShortcut` | Hands-free two-way conversation + optional on-demand screen/page watching |
| **Silent Overlay (Coach / Answer Cue / Both)** | `Option + Shift + Space` (toggle) | `localClicky.advocateShortcut` | Press once to start silent live listening; press again (or click **Stop** on the pill) to stop |

The silent overlay uses its own independent `AVAudioEngine` (`AdvocateAudioListener`) plus optional macOS 14+ `ScreenCaptureKit` system audio capture (`SystemAudioListener`), completely separate from push-to-talk dictation (`BuddyDictationManager`).

### Pre-Brief Setup, Presets & Local Personal Facts

Before (or while) toggling the overlay on, configure an `AdvocateBrief` in the menu-bar panel:

- **Mode (`AdvocateMode`):** `Coach`, `Answer Cue`, or `Both` (also switchable live in 1 click on the floating HUD pill).
- **Presets (`AdvocatePreset`):**
  - `Medical / Practitioner` — flags unusual/unsupported recommendations made without diagnosis or context; suggests calm clarifying questions.
  - `Negotiation / Sales` — spots pressure tactics, hidden fees, vague promises, and contradictions against earlier numbers.
  - `Technical / Review` — catches unstated assumptions, architectural trade-offs, security risks, and contradictions.
  - `Custom` — blank brief tailored to any meeting.
- **Brief fields:** Counterparty (*who you're speaking with*), Goal (*what you want protected or verified*), Background Notes (*context, budget, constraints, history*), Callout Language (`Auto (EN + বাংলা)`, `English`, or `বাংলা`), and **`Capture call audio (Zoom / Meet)`** (`AdvocateBrief.captureSystemAudio`, default `true`, capturing remote call audio via `ScreenCaptureKit` alongside the mic).
- **Local Personal Facts (`ModelPreferences.personalQuickFacts`):** Optional on-device cheat sheet (e.g., work history years, health notes, medications, bio, key dates) stored strictly in local `UserDefaults` (`localClicky.personalQuickFacts`)—never sent to any cloud and structured cleanly to swap or augment with a local Second Brain later.
  - **Strict grounding rule:** General and technical questions are answered from model knowledge; personal questions are answered **strictly from Personal Facts, Background Notes, and Recent Turns** and never fabricate missing dates, work history, or medical details (reporting `"Not in your notes"` when absent).

### Live Answer Cue Streaming & Tactical Conversational Moves (`AnswerCueMove`)

Not every question in a high-stakes meeting deserves an immediate direct answer. On an incoming question (`AdvocateNoiseGate.looksLikeQuestion`, EN + বাংলা), **Answer Cue** (and **Both**) bypasses the `1.2 s` Coach coalesce wait (using a `0.25 s` fast floor) and streams a structured cue card token-by-token (`AnswerCueStreamParser` → `StreamingAnswerCue`) directly into `AdvocateOverlayWindow`. Small talk emits `NOOP` so the HUD stays quiet.

Every live Answer Cue picks the smartest tactical conversational move first and immediately color-codes the HUD card badge:

| Move (`AnswerCueMove`) | HUD Badge | Color | Guidance & Card Behavior |
|---|---|---|---|
| `ANSWER` (`.answer`) | `ANSWER CUE` | Violet | Direct, crisp 2–4 bullet talking points + optional `Say:` opening line |
| `STAY_SILENT` (`.staySilent`) | `STAY SILENT` | Coral | Hold silence / do not respond (explicitly omits the `Say:` line) |
| `PAUSE` (`.pause`) | `PAUSE · TAKE A BEAT` | Amber | Take 2–3 seconds before replying so you don't rush or over-commit |
| `SLOW_DOWN` (`.slowDown`) | `SLOW DOWN` | Amber | Use a slow, measured pace on rapid-fire or pressure questions |
| `ASK_BACK` (`.askBack`) | `ASK BACK` | Sky | Flip a clarifying question back before answering |
| `REFRAME` (`.reframe`) | `REFRAME / DEFER` | Sky | Reframe a trap premise or defer cleanly without getting boxed in |

### Dual-World Automatic Speaker Diarization, Multi-Member "Our Side" Voiceprints & Our-Side Loyalty Guard

To ensure the silent overlay only critiques or answers the **other side**—never you, your spouse/partner, or teammates on your side—across both remote calls and in-person rooms, LocalClicky runs **Dual-World Automatic Speaker Diarization** (`SystemAudioListener`, `SherpaSpeakerEmbeddingProvider`, multi-ally `SpeakerVoiceTracker`, and `CallEchoDeduplicator`), completely replacing the earlier manual `"1st = You"` lock and `"Swap You ↔ Them"` button:

#### 1. Virtual World (Zoom, Google Meet, Teams, FaceTime, Browser Calls) — `SystemAudioListener` (`ScreenCaptureKit`)

- **Dual-channel capture:** Alongside the microphone (`AdvocateAudioListener`), `SystemAudioListener` (`Sources/LocalClicky/Voice/SystemAudioListener.swift`) captures remote call audio via macOS 14+ **`ScreenCaptureKit`** (`capturesAudio = true`, `excludesCurrentProcessAudio = true`, `16 kHz` mono) through the shared **`AudioSegmentVADPipeline`** (`0.65 s` silence hang, `9 s` max utterance, `0.35 s` min speech / `0.32 s` min clip). Toggleable via **`Capture call audio (Zoom / Meet)`** (`AdvocateBrief.captureSystemAudio`, default `true`).
- **Hardware-exact separation (including shared-laptop allies):** `System Audio` (`.systemAudio`) is classified directly as **`[Counterparty]`** (even when wearing headphones where the mic never hears the remote side), while `Mic` (`.microphone`) matches enrolled allies as **`[You]`** or **`[Our Side · Wife]`** (e.g., you + your wife sitting at the same laptop on a Zoom/Meet call against an external agent)—or flags a distinct unrecognized physical room speaker on the mic as `[Counterparty]`.
- **Speakerphone echo deduplication (`CallEchoDeduplicator`):** When you aren't wearing headphones and remote call audio bleeds out of your laptop speakers into the mic, `CallEchoDeduplicator` (`3.0 s` EN + বাংলা token-overlap filter) automatically drops the duplicate mic bleed before it can pollute our-side turns or trigger double evaluations.

#### 2. Real World (In-Person Room / Device Microphone) — Multi-Member "Our Side" Voice Profiles (`EnrolledAllyVoiceprint`)

- **On-device neural speaker embeddings (`SherpaSpeakerEmbeddingProvider`):** Wraps `sherpa-onnx`'s built-in `SherpaOnnxSpeakerEmbeddingExtractor` (`3dspeaker_speech_campplus_sv_en_voxceleb_16k.onnx` / `wespeaker_*.onnx`, ~29 MB CPU, `< 15 ms`, language-agnostic EN + বাংলা). Installed into `sherpa/speaker-id/` by `./scripts/fetch-bengali-voice.sh` (or `./scripts/fetch-bengali-voice.sh --speaker-id-only`) and bundled automatically by `scripts/build-app.sh`.
- **Multi-Member "Our Side" Enrollment (`EnrolledAllyVoiceprint`, up to `maxEnrolledAllies = 6`):** Inside the Silent Advocate panel's **"Our Side Voices (You + Wife / Allies)"** section, enroll up to **6** voices on your side (`"Me"`, `"Wife"` / `"Partner"`, or teammates) via the guided 3-phrase neural `CAM++` + DSP calibration (`SpeakerVoiceTracker.enrollmentPrompts(for:isPrimaryUser:)`) with a live mic level meter:
  - **`Train My Voice (3 phrases)`** for your primary voice (`"Me"`), 1-click **`+ Train Wife`**, and **`+ Add Other`** / **`+ Add Ally Voice`** for any custom ally name.
  - Each enrolled voice row displays its `Neural` or `Acoustic` badge alongside 1-click **`Retrain`** and **`×`** remove controls.
  - Merged enrollments (`SpeakerVoiceProfile.merge`) save **both** the L2-normalized neural embedding and the `< 2 ms` 12-band Goertzel formant + F0 pitch DSP fallback 100% locally in `UserDefaults` (`ModelPreferences.enrolledAllyVoiceprints` / `localClicky.enrolledAllyVoiceprints`, with automatic one-time migration from legacy `localClicky.enrolledUserVoiceprint`)—never sent to any cloud.
- **Zero-LLM our-side logging & multi-speaker room clustering:** Any matched enrolled voice logs cleanly into `rollingTurns` as **`[You]`** or **`[Our Side · Wife]`** (etc.) with **0 LLM calls**, while unrecognized room speakers cluster automatically as **`[Counterparty]`**, **`[Counterparty 2]`**, … (up to **4** counterparties).

#### 3. Automatic Diarization Modes, HUD Pill & Our-Side Loyalty Rule

- **Two attribution modes (`SpeakerAttributionMode`, switchable in both `CompanionPanelView` and the floating `AdvocateOverlayWindow` status pill):**
  - **`Automatic Diarization`** *(default)*: Combines `ScreenCaptureKit` call-channel separation with your enrolled neural/DSP "Our Side" voiceprints—with **no blind `"1st = You"` lock and no `"Swap You ↔ Them"` button**. Matched `[You]` and `[Our Side · ...]` utterances log context with **0 LLM calls**; distinct unrecognized voices classify as `[Counterparty]` / `[Counterparty 2]`…. If no voiceprint is enrolled yet on mic-only audio, speech stays tagged **`[Speaker (unverified)]`** under the strict Our-Side Loyalty Rule rather than mistakenly locking a counterparty as `You`.
  - **`Solo Test (All = Them)`**: Treats all incoming speech as the counterparty for desk role-play testing or noisy single-speaker environments.
- **Live diarization status pill:** Automatically reflects active hardware, voiceprint engine, and enrolled ally count—**`Mic + Call · 2 Voices`** (or `N Voices`), **`Mic + Call · Neural ID`**, **`Mic + Call · Diarized`**, **`Neural ID · 2 Voices`**, **`Neural Voice ID`**, **`Voice ID · 2 Voices`**, **`Voice ID · Trained`**, **`Mic Only · Train Voice`**, or **`Solo Test (All = Them)`**.
- **Our-Side Loyalty Rule (`AdvocatePromptBuilder`):** Both Coach and Answer Cue prompts explicitly tag turns **`[You]`** / **`[Our Side · Wife]`** (etc.) / **`[Counterparty]`** (`[Counterparty 2]`…) / **`[Speaker (unverified)]`** and enforce strict loyalty to our side—advocating exclusively for `[You]` and enrolled `[Our Side · ...]` allies, never critiquing or arguing against them, and emitting `NOOP` on our-side utterances.

### 4-Stage Low-Latency Real-Time Pipeline

On session start, `startAdvocateMode()` **pre-warms** both `SherpaWhisperTranscriptionProvider` (with dynamic `num_threads` scaling `4–8` based on CPU cores) and `SherpaSpeakerEmbeddingProvider` so the first spoken turn incurs no cold-load spike. On each flushed speech clip, `processAdvocateAudioSegment` executes Whisper STT and CAM++ neural speaker embedding **in parallel via `async let`**:

```
Live Mic (16 kHz mono, AdvocateAudioListener)
  + Optional System Call Audio (16 kHz mono, SystemAudioListener / ScreenCaptureKit)
  │
  ▼  Stage 1: Shared VAD + Parallel Local STT & Dual-World Speaker Diarization
     (AudioSegmentVADPipeline + async let Whisper STT [4–8 threads] || CAM++ Speaker ID)
     RMS hysteresis (start 0.018 / continue 0.010), 250 ms pre-roll,
     350 ms min speech (320 ms min clip), 0.65 s silence hang, 9 s max forced flush;
     Hardware channel (.systemAudio = [Counterparty], .microphone = Our Side / room) +
     < 15 ms CAM++ neural embeddings (DSP fallback) match up to 6 Our Side voices
     ([You], [Our Side · Wife], …) & cluster up to 4 room counterparties;
     CallEchoDeduplicator (3.0 s EN + বাংলা token-overlap) drops speakerphone echo bleed
  │
  ▼  Stage 2: Deterministic EN/BN Noise Gate & Question Detector (AdvocateNoiseGate)
     Zero-LLM filter: strips Whisper tags ([BLANK_AUDIO], etc.), drops
     EN/BN backchannels/fillers & >=90% near-duplicates; detects EN/BN
     questions via looksLikeQuestion for Answer Cue / Both fast-track
  │
  ▼  Stage 3: Bounded Session State & Claims Ledger (AdvocateSessionState)
     Retains 12 speaker-labeled rolling turns + 24 deduplicated Claims Ledger items
     (slices prompt context to latest 8 turns + 16 claims for low TTFT; [You] and
     [Our Side · ...] turns log context with 0 LLM calls; logs CLAIM: even on NOOP)
  │
  ▼  Stage 4: Dual-Path Streaming Evaluator (0 images, EN + বাংলা, Our-Side Loyalty, 3-backend parity)
     ├─ Answer Cue / Both (question, 240 max tokens): skips 1.2 s wait
     │  (0.25 s fast floor), streams AnswerCueMove + 2–4 bullets token-by-token
     │  (AnswerCueStreamParser / StreamingAnswerCue) or NOOP on small talk / Our Side
     └─ Coach / Both (statement, 300 max tokens): 1.2 s coalescing → stream-first
        keyed-line evaluator (AdvocatePromptBuilder / AdvocateCoachStreamParser /
        StreamingCoachCallout / StreamingCoachCardView; 1-token NOOP, JSON-compatible
        fallback in AdvocateResponseParser, ~75% NOOP silence bias, 2 s cooldown
        bypassed for high/contradiction, max 5 cards)
```

#### Stream-First Keyed Coach Format & Live Dual-Section Coach Cards

To cut time-to-first-visible-card without sacrificing detailed EN/BN reasoning, Coach mode uses a **stream-first keyed-line format** (lean **`300`-token** Coach budget / **`240`-token** Answer Cue budget, slicing prompt context to **`8` recent turns** and **`16` claims** while retaining `12` / `24` in `AdvocateSessionState`). Idle turns finish in **1 token (`NOOP`)** while still allowing an optional `CLAIM:` line to silently record facts into the Claims Ledger:

```text
# Idle turn (1 token, optional silent ledger note):
NOOP
CLAIM: <1-line factual note, optional>

# Flag turn (streams live word-by-word into StreamingCoachCardView):
ACTION: support|verify|caution|contradiction
SEVERITY: low|medium|high
SUMMARY: <short glanceable summary>
BADGE: <2-4 word verdict badge>
WHY: <1-3 concrete sentences for you>
ASK: <Pause & ask: ... or none>
CLAIM: <1-line factual note for Claims Ledger, or none>
```

- **Live word-by-word Coach streaming (`AdvocateCoachStreamParser` → `StreamingCoachCallout` → `StreamingCoachCardView`):** As tokens arrive, the floating HUD immediately opens and updates a live Coach card separating the boxed **`FOR YOU · WHY IT'S A FLAG`** (or **`WHY TO CHECK`** / **`WHY IT LOOKS OK`**) `WHY:` explanation from the **`SAY TO THEM`** (`ASK:`) line.
- **100% JSON backward compatibility (`AdvocateResponseParser.parse`):** If any model responds with legacy JSON (including `<think>` blocks, markdown fences, or `reasoning` / `explanation` / `why_it_matters` / `user_explanation` keys), `AdvocateResponseParser.parse` parses it cleanly into the exact same `AdvocateEvaluation`.

#### Anti-Spam Throttling, Persistence, Pinning & Eviction (`AdvocateSessionState`)

- **Silence bias:** Prompt targets ~75% `NOOP` on routine conversation so cards only appear when genuinely useful.
- **Visual cooldown:** `2.0 s` (`visualCooldownSeconds`) between non-urgent callouts; **`high` severity** and **`contradiction`** immediately bypass cooldown.
- **Pinning vs. expiry:** **`caution`**, **`contradiction`**, **`high`**, **medium/high `verify`**, and **`answer`** cards stay **pinned** until manually dismissed; lower-severity ephemeral cards (`support` / low `verify`) auto-expire after **`60.0 s`** (`ephemeralCalloutLifetimeSeconds`).
- **Max 5 cards (`maxActiveCallouts = 5`):** When a sixth card arrives, eviction drops the oldest unpinned card first, then lower-severity pinned cards, preserving urgent alerts.

### 100% Silent, Screen-Share-Invisible Visual HUD

`AdvocateOverlayWindow` (`Sources/LocalClicky/Overlay/AdvocateOverlayWindow.swift`) enforces strict operational safety during live meetings:

- **100% silent (`tts_enabled = false`):** Advocate never invokes TTS or plays audio—coaching is purely visual.
- **Non-activating:** Floating panel never steals keyboard focus from Zoom, Google Meet, browsers, or notes.
- **Invisible on screen shares:** Sets `window.sharingType = .none`, keeping the status pill and coaching cards hidden from screen sharing and screen capture tools.
- **Hand-drawn visual grammar, wider readable stack & live pill:** Renders a compact dark-glass status pill (listening indicator, live audio level, 1-click `Coach` / `Answer` / `Both` mode switcher, automatic diarization status & Solo Test toggle pill showing `Mic + Call · 2 Voices`, `Mic + Call · Neural ID`, `Mic + Call · Diarized`, `Neural ID · 2 Voices`, `Neural Voice ID`, `Voice ID · 2 Voices`, `Voice ID · Trained`, `Mic Only · Train Voice`, or `Solo Test (All = Them)`, claims count, Stop/Clear controls) and up to **5** callout, live streaming Coach (`StreamingCoachCardView`), or streaming Answer Cue cards inside a **`388 pt`** untruncated stack that auto-scrolls when cards exceed screen height, featuring Rough/Excalidraw-style double-pass animated ink glyphs (`checkmark`, `warning_box`, `underline`, `question_callout`, `answer_card`), boxed `FOR YOU` reasoning + `SAY TO THEM` sections, tactical `AnswerCueMove` color badges, and wavy ask-prompt underlines (`Respects Reduce Motion`).

### Full 3-Backend Parity

Because both Coach and Answer Cue prompts send **0 images** (pure text brief + local Personal Facts + Claims Ledger + rolling turns + latest utterance), all three silent modes (`Coach`, `Answer Cue`, `Both`) run with identical quality and behavior across:

- **Studio Broker** (`127.0.0.1:8895/v1`)
- **T3 Pi** (`pi-t3`)
- **T3 Maple** (`pi-maple`)

By default Advocate follows your `chat` role engine (`advocateBackendOverride == nil`), or you can pin a dedicated **Advocate engine** override (`ModelPreferences.advocateBackendOverride`) directly in the panel—for example, running live Advocate on T3 Maple with on-device CPU Whisper (`0%` Mac Studio load) while keeping Studio Broker free for other work.
