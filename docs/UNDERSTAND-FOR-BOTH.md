# Understand for Both — Human Course & LLM Repo Map

LocalClicky ships two synchronized views of the codebase — one designed for **humans** (an interactive offline course and visual docs hub) and one designed for **LLMs** (a zero-token deterministic knowledge graph). Both work locally without running a web server.

## Open the Human Course & Docs Hub (No Server Required)

```bash
open docs/index.html      # Visual Docs Hub (or double-click in Finder)
open docs/course.html     # Interactive 5-module Codebase Course + 15 quizzes
```

Everything in `docs/index.html` and `docs/course.html` is self-contained (inline CSS/JS, zero external CDNs or network requests) and opens directly from `file://`.

## Refresh the LLM Repo Map (0 Tokens, <100ms)

```bash
node scripts/repo-map/build-graph.mjs
```

This regenerates `.understand-anything/knowledge-graph.json` (`296` nodes, `857` edges, `6` layers, `5` tour steps) deterministically from the repository's Swift targets, files, symbols, routes, and scripts in under 100 ms using zero LLM tokens.

## Optional: Install the Full Understand-Anything Interactive Dashboard & `/understand-diff`

```bash
curl -fsSL https://raw.githubusercontent.com/Egonex-AI/Understand-Anything/main/install.sh | bash -s antigravity
```

*(Replace `antigravity` with `codex`, `gemini`, `vscode`, etc. for other platforms.)*

## When to Refresh

- **Repo map (`.understand-anything/knowledge-graph.json`):** Re-run `node scripts/repo-map/build-graph.mjs` after adding or removing Swift files, conversation routes, inference providers, or scripts.
- **Interactive course (`docs/course.html`):** Update after major architectural milestones (new vertical slices, provider integrations, or pipeline changes).

## LocalClicky's 5 Vertical Slices

1. **Voice, Capture & Overlay** — Global push-to-talk hotkey (`GlobalPushToTalkShortcutMonitor`), on-device Apple Speech STT (`BuddyDictationManager`, `AppleSpeechTranscriptionProvider`), ScreenCaptureKit screenshots (`CompanionScreenCaptureUtility`), multi-monitor blue cursor & live ink overlay (`OverlayWindow`, `BlueCursorView`, `InkTrailModel`, `OverlaySceneCoordinator`), and streaming neural Piper TTS (`PiperSpeechSynthesisClient`, `SpeechSynthesizing`).
2. **Routing & Local Inference Providers** — Deterministic turn routing (`ConversationRouter`) and local backends behind `InferenceProvider`: Ollama (`OllamaClient`), warm `pi-t3` / `pi-maple` JSON-RPC harnesses (`PiHarnessClient`, `PiProcessTransport`), Studio Broker loopback OpenAI-compatible client (`OpenAICompatClient`), hardware/RAM advisor (`HardwareAdvisor`), and local profiles (`ModelProfileStore`).
3. **Visual Grounding, Ink & Sketch Canvas** — Screen pointing (`PointingTagParser`, `PointSnap`, `PointSnapper`, `PointingFollowUp`), ink naming vs. explanation (`InkTurnPolicy`, `InkTurn`, `InkAccessibilityGrid`), deterministic & step-streamed sketches (`SketchIntent`, `SketchTemplate`, `SketchStepStream`, `SketchCanvas`), circle/arrow point-then-draw (`PointThenDraw`), and speech-synchronized mark playback (`SpeechMarkScheduler`).
4. **Deterministic Actions & Drafts** — App launching (`AppCommandPlanner`, `LocalAppLauncher`), URL navigation (`BrowserCommandPlanner`, `BrowserActionExecutor`, `CustomSites`), clipboard copy, opt-in web lookup (`WebReachTool`), Bear notes (`BearNotePlanner`), and Gmail/Fastmail draft composition (`EmailDraftPlanner`, `DraftWriter`, `DraftRunDriver`, `DraftAgentRun`, `SendGuard`).
5. **Computer Use & Drive Mode** — Fixed-plan YouTube media playback (`AgentTaskPlanner`, `MediaRunMachine`, `MediaRunDriver`, `MediaAgentRun`, `YouTubeDirectSearch`), background Accessibility inspection & `AXPress` (`ActionBackend`, `AXBackend`, `WebContentAccess`), and model-driven Drive Mode (`AgentLoop`, `DriveAgentRun`, `ActionAdapter`, `StreamingActionLineParser`, `SystemOneDecisionClient`, `DriveFastChoiceSelector`, `RiskGate`, `SendGuard`, `DriveTrustPolicy`, `ClickActionExecutor`, `DriveInputExecutor`, `DoubleEscapeKillSwitch`, `InputInterlock`).

## What `.understand-anything/knowledge-graph.json` Contains

- **Target & Slice Topology:** `296` nodes and `857` edges across `6` layers and `5` tour steps spanning `LocalBrainKit`, `LocalClickyActions`, `CSherpaOnnx`, `LocalClicky`, `localbrain-harness`, `LocalBrainKitTests`, `LocalClickyActionsTests` (`1,433 / 1,433` offline unit tests; `--cua-bench` Suites 1–6 `32 / 32` PASS), and `scripts/`.
- **File & Symbol Index:** Source files, key types/functions, and structural boundaries so coding agents can locate relevant files before reading code.
- **Routing & Dependency Edges:** Connections between `ConversationRouter` routes, `InferenceProvider` implementations, Accessibility action layers, and UI/panel coordinators.
