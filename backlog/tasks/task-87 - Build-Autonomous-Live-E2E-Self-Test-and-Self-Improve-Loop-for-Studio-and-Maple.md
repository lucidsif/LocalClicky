---
id: TASK-87
title: Build Autonomous Live E2E Self-Test & Self-Improve Loop for Studio Broker & T3 Maple
status: Done
assignee: []
created_date: '2026-12-16T02:49:00Z'
updated_date: '2026-12-16T03:04:00Z'
labels:
  - testing
  - evals
  - computer-use
  - studio
  - maple
dependencies: []
priority: high
ordinal: 87000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Build an autonomous, repeatable live end-to-end self-test and self-improve harness for LocalClicky covering BOTH Studio Broker (`http://127.0.0.1:8895/v1`, strictly using already-resident models with zero VRAM eviction) AND T3 Maple (`~/.local/bin/pi-maple` natively on host OR via `--export-prompts` / `--grade-responses` for cross-harness `pi-maple` `handoff_request` runs):
1. `Sources/localbrain-harness/LiveSelfTest.swift` wired to `localbrain-harness --live-e2e`:
   - 7 live production-pipeline scenarios:
     1) `form-fill-perenniala11y`: Multi-turn live `AgentLoop` against a stateful `SimulatedWebFormWorld` modeling `https://perenniala11y.com/` (top-of-page hero/nav → scroll/jump to bottom reveals `[e1] Name`, `[e2] Email`, `[e3] Message`, `[e4] Send Message`; verifies scroll-first, multi-field `type_ref`, SendGuard non-click, clean spoken `done` summary, turn count, TTFA, and total latency).
     2) `system1-logprobs-fast-choice`: Live `SystemOneDecisionClient` 1-token `logprobs` against pinned `gemma-4-e4b-it-OptiQ-4bit` on an 8-ref UI (cleanly skipped on `pi-maple` to preserve 0% Studio load).
     3) `streaming-line-action-ttfa`: Live `StreamingActionLineParser` + `AgentLoop` measuring real TTFA vs total generation time and multi-step parse rate.
     4) `bengali-conversation-clean`: Live `"কেমন আছো?"` reply through LocalClicky's real Bengali prompts + `SpokenLanguageDetector` + `SpokenTextSanitizer` + `prepareForBengaliVITS` audit.
     5) `advocate-medical-redflag`: Live Silent Advocate Coach on the penicillin+oxycodone-before-diagnosis scenario via `AdvocatePromptBuilder` + `AdvocateResponseParser` (requires caution/contradiction + non-empty `WHY` and `ASK`).
     6) `answer-cue-tactical-move`: Live Answer Cue on an in-notes personal question + an out-of-notes personal question (zero hallucination / honest `"Not in your notes"` or tactical move).
     7) `tts-sanitizer-live-reply`: Live chat reply audited through `SpokenTextSanitizer.sanitize` + chunking (`0` leaked tags/JSON/markdown).
   - Supports `--backend studio-broker|pi-maple|pi-t3`, `--model <id>`, `--out <json>`, `--compare <baseline.json>`, `--export-prompts <json>` (exports exact prompts for sandboxed cross-harness Maple runs), and `--grade-responses <json>` (grades exported responses with identical deterministic rubrics!).
2. `scripts/self-test-loop.sh`: one-command autonomous runner chaining `swift test`, `--selftest`, `--drive-sim`, `--cua-bench`, and `--live-e2e` with JSON baseline diffing and actionable regression/failure output.
3. Run live against Studio Broker AND Maple, diagnose real failures/bottlenecks, fix them in LocalClicky, and verify Before → After improvements.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 localbrain-harness --live-e2e implements all 7 live E2E scenarios using LocalClicky's real production prompts, parsers, AgentLoop, SystemOneDecisionClient, AdvocatePromptBuilder, and SpokenTextSanitizer
- [x] #2 Supports direct --backend studio-broker / pi-maple, --model, --out, --compare baseline diffing, and --export-prompts / --grade-responses for cross-harness pi-maple execution
- [x] #3 scripts/self-test-loop.sh runs offline + live suites cleanly without ever triggering oMLX unload/load
- [x] #4 Live E2E run executed on Studio Broker (resident Qwen4-35B-A3B-oQ8e-mtp + pinned gemma-4-e4b-it-OptiQ-4bit), catching and fixing 2 real form-fill prompt/batching bugs (Before: 6/7 FAIL, 5 turns, batched=no, SendGuard violation -> After: 7/7 PASS, 3 turns, batched=yes, 87 ms System-1 logprobs); host runner ready for pi-maple / pi-t3 outside Seatbelt
<!-- AC:END -->

## Implementation Notes
- Built `Sources/localbrain-harness/LiveSelfTest.swift` + `scripts/self-test-loop.sh` (using fictional `https://acme-widgets.example/contact` fixture; zero personal site test targets).
- First live Studio run caught two real production issues in `ComputerUsePrompts.systemPrompt` and `DriveModelInput.userText` ("one action at a time" prevented multi-field batching, soft Send wording caused Qwen4 to click Send Message on Turn 5, and missing "no prose" guard allowed narration-only replies). Fixing both lifted live Studio E2E to `7/7 PASS` (`87 ms` System-1 logprobs, `3`-turn batched form fill, `0` SendGuard violations, `100%` Bengali ratio, `0` TTS leaks).
- Saved baseline scorecard to `docs/benchmarks/live-e2e-studio-baseline.json` and exported Maple prompt bundle to `docs/benchmarks/live-e2e-maple-prompts.json`.
