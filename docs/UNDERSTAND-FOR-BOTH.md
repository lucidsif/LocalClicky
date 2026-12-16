# Understand for Both — Human Course & LLM Repo Map

LocalClicky ships two synchronized views of the codebase — one designed for **humans** (four interactive offline HTML visualizations: a visual docs hub, feature atlas, architecture & benchmarks explorer, and 5-module course) and one designed for **LLMs** (a zero-token deterministic knowledge graph). Both work locally without running a web server.

## Open the Human Visualizations & Docs Hub (No Server Required)

```bash
open docs/index.html         # Visual Docs Hub (or double-click in Finder)
open docs/features.html      # Interactive Feature & Usage Atlas (shortcuts, voice phrases, live route simulator)
open docs/architecture.html  # Interactive Visual Architecture & Benchmarks Explorer (6-layer SVG, 5 flows, 13/13 E2E charts)
open docs/course.html        # Interactive 5-module Codebase Course + 15 quizzes
```

Everything in `docs/index.html`, `docs/features.html`, `docs/architecture.html`, and `docs/course.html` is self-contained (inline CSS/JS, zero external CDNs or network requests) and opens directly from `file://`.

## Refresh the LLM Repo Map (0 Tokens, <100ms)

```bash
node scripts/repo-map/build-graph.mjs
```

This regenerates `.understand-anything/knowledge-graph.json` (`300` nodes, `872` edges, `6` layers, `5` tour steps) deterministically from the repository's Swift targets, files, symbols, routes, and scripts in under 100 ms using zero LLM tokens.

## Optional: Install the Full Understand-Anything Interactive Dashboard & `/understand-diff`

```bash
curl -fsSL https://raw.githubusercontent.com/Egonex-AI/Understand-Anything/main/install.sh | bash -s antigravity
```

*(Replace `antigravity` with `codex`, `gemini`, `vscode`, etc. for other platforms.)*

## When to Refresh

- **Repo map (`.understand-anything/knowledge-graph.json`):** Re-run `node scripts/repo-map/build-graph.mjs` after adding or removing Swift files, conversation routes, inference providers, or scripts.
- **Interactive visualizations (`docs/features.html`, `docs/architecture.html`, `docs/course.html`, `docs/index.html`):** Update after major architectural milestones (new vertical slices, provider integrations, benchmark runs, or pipeline changes).

## LocalClicky's 5 Vertical Slices

1. **Voice, Capture & Overlay** — Global push-to-talk hotkey (`GlobalPushToTalkShortcutMonitor`), speculative PTT AX + screenshot prefetch (`SpeculativePrefetchPolicy`, `DriveInitialPrefetch`), on-device Whisper/Apple Speech STT (`BuddyDictationManager`, `SherpaWhisperTranscriptionProvider`, `AppleSpeechTranscriptionProvider`), ScreenCaptureKit screenshots (`CompanionScreenCaptureUtility`), multi-monitor blue cursor, dead-flush top-edge Chat History notch & live ink overlays (`OverlayWindow`, `ChatHistoryNotchWindow`, `BlueCursorView`, `InkTrailModel`, `OverlaySceneCoordinator`), and streaming neural Piper/Kokoro/Bengali VITS TTS (`PiperSpeechSynthesisClient`, `SpeechSynthesizing`).
2. **Routing & Local Inference Providers** — Deterministic turn routing (`ConversationRouter`) and local backends behind `InferenceProvider`: Ollama (`OllamaClient`), warm `pi-t3` / `pi-maple` JSON-RPC harnesses (`PiHarnessClient`, `PiProcessTransport`, LaunchServices `PATH` + `isAllowedMapleWorkingDirectory`), Studio Broker loopback OpenAI-compatible client (`OpenAICompatClient`), hardware/RAM advisor (`HardwareAdvisor`), and local profiles (`ModelProfileStore`).
3. **Visual Grounding, Ink & Sketch Canvas** — Screen pointing (`PointingTagParser`, `PointSnap`, `PointSnapper`, `PointingFollowUp`), ink naming vs. explanation (`InkTurnPolicy`, `InkTurn`, `InkAccessibilityGrid`), deterministic & step-streamed sketches (`SketchIntent`, `SketchTemplate`, `SketchStepStream`, `SketchCanvas`), real-time 2D/3D WebGL stage (`VisualStageIntent`, `VisualStageSandbox`, `VisualStage3DEngine`), circle/arrow point-then-draw (`PointThenDraw`), and speech-synchronized mark playback (`SpeechMarkScheduler`).
4. **Deterministic Actions & Drafts** — App launching (`AppCommandPlanner`, `LocalAppLauncher`), URL navigation (`BrowserCommandPlanner`, `BrowserActionExecutor`, `CustomSites`), zero-LLM desktop commands (`DesktopCommandPlanner`), voice writing (`VoiceWritingIntent`), clipboard copy, opt-in web lookup (`WebReachTool`), Bear notes (`BearNotePlanner`), and Gmail/Fastmail draft composition (`EmailDraftPlanner`, `DraftWriter`, `DraftRunDriver`, `DraftAgentRun`, `SendGuard`).
5. **Computer Use & Drive Mode** — Fixed-plan YouTube media playback (`AgentTaskPlanner`, `MediaRunMachine`, `MediaRunDriver`, `MediaAgentRun`, `YouTubeDirectSearch`), background Accessibility inspection & `AXPress` (`ActionBackend`, `AXBackend`, `WebContentAccess`), and model-driven Drive Mode (`AgentLoop`, `DriveAgentRun`, `ActionAdapter`, `StreamingActionLineParser`, `SystemOneDecisionClient`, `DriveFastChoiceSelector` with Top-32 shortlist, `RiskGate`, `SendGuard`, `DriveTrustPolicy`, `ClickActionExecutor`, `DriveInputExecutor`, `DoubleEscapeKillSwitch`, `InputInterlock`).

## What `.understand-anything/knowledge-graph.json` Contains

- **Target & Slice Topology:** `300` nodes and `872` edges across `6` layers and `5` tour steps spanning `LocalBrainKit`, `LocalClickyActions`, `CSherpaOnnx`, `LocalClicky`, `localbrain-harness`, `LocalBrainKitTests`, `LocalClickyActionsTests` (`1,450 / 1,450` offline unit tests; `--cua-bench` Suites 1–6 `33 / 33` PASS; `--live-e2e` `13 / 13` PASS), and `scripts/`.
- **File & Symbol Index:** Source files, key types/functions, and structural boundaries so coding agents can locate relevant files before reading code.
- **Routing & Dependency Edges:** Connections between `ConversationRouter` routes, `InferenceProvider` implementations, Accessibility action layers, and UI/panel coordinators.
