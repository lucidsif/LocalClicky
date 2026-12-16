# System-One Fast Drive & Streaming Line-Action Execution — Before vs. After Evaluation

**Date:** 2026-12-15  
**Base Commit (Before):** `82aa618`  
**Tasks:** `TASK-78`, `TASK-79`, `TASK-80`, `TASK-81`  
**Verification Scope:** 100% deterministic offline (`0` cloud calls, `0` Studio VRAM evictions, `0` unrequested live Studio inference runs)

## 1. Quantitative Before vs. After Comparison

| Metric | Before (`82aa618`) | After (`TASK-78`–`TASK-81`) | Delta / Outcome |
|---|---:|---:|---|
| Full `swift test` suite | `1,416 / 1,416` | **`1,433 / 1,433`** | **`+17` new tests, `0` regressions** |
| Compiler warnings / errors | `0 / 0` | **`0 / 0`** | Clean full package build |
| `localbrain-harness --selftest` | PASS | **PASS** | No regressions |
| `localbrain-harness --drive-sim` | PASS | **PASS** | No regressions |
| `--cua-bench` Suites 1–5 | `28 / 28` PASS | **`28 / 28` PASS** | `0.0 px` Holo Retina error, `10/10` zero-LLM desktop commands, `0/4` AX false diffs |
| `--cua-bench` Suite 6 (System-1 & Streaming) | N/A | **`4 / 4` PASS** | New offline System-1 + TTFA benchmark |
| 3-Action Batch Time-to-First-Action (TTFA) | `0.30 s` (wait for full JSON) | **`0.10 s`** (line 1 executes during decode) | **`-66.7%` TTFA** |
| Bounded AX click turns (`2..52` refs) | Full Drive LLM turn (`~1.0–2.5 s`) | **1-pass System-1 pick (`~35–150 ms`)** | Skips heavy Drive LLM when `conf >= 0.72` & `margin >= 0.20` |
| Extra Studio VRAM required (`.auto` default) | `0 GB` | **`0 GB`** | Reuses already-pinned `gemma-4-e4b-it-OptiQ-4bit` (`6.39 GB`) or optional loopback `/v1/systemone` sidecar; `maxNonPinnedResident = 1` intact |
| Maple-mode Studio load under `.auto` | `0%` | **`0%`** | `.auto` clamps to `.sidecarOnly` when `inferenceBackend == .piMaple` |
| New UI drawers / hotkeys / HUD windows | `0` | **`0`** | Zero UI bloat (reuses subtle `"System-1 · XX ms"` phase badge in `DriveRunPanel`) |

## 2. Suite 6 Breakdown (`--cua-bench`)

- **Check 1 — Pinned `oMLX` 1-token `logprobs` softmax & margin (`A..Z` + `0` escalate):** PASS (`options=27`, `conf=0.685`, `margin=0.399`, `0 -> __escalate__`, duplicate whitespace-prefixed token summation `" A" + "A"`, full top-k mass denominator preventing non-compliant token inflation).
- **Check 2 — `DriveFastChoiceSelector` eligibility & Balanced (`0.72 / 0.20`) abstention:** PASS (`eligible=true`, `typingBlocked=true`, `tightMarginAbstain=true`, `lowConfAbstain=true`).
- **Check 3 — `RiskGate` / `SendGuard` safety parity on System-1 `.clickRef`:** PASS (`deleteRefused=true`, `payRefused=true`, `sendAskParity=true`, `loopEnd=declined`).
- **Check 4 — `StreamingActionLineParser` + `AgentLoop` TTFA reduction & 6-action cap:** PASS (`ttfa=0.10s vs full=0.30s` = `66.7%` faster, `cap=6/6`, `refuseHalt=true`).

## 3. Independent `gemini-4-hydrogen` Code & Security Review Findings (All Resolved)

1. **P1 (`AgentLoop.swift`):** Mid-stream `refusedChannel` after a leading allowed action now tracks `refusedChannelTurnsInARow` across turns (never reset mid-turn by a leading `.allow`), logs/announces the refusal, appends `modelFeedback`, and halts as `.refused` after 2 consecutive attempts.
2. **P2 #1 (`DriveAgentRun.swift`):** Converted `lastMapping?.displayFrame` from AppKit Y-up coordinates into Core Graphics Y-down coordinates (`Self.cgRect(forAppKitRect:primaryHeight:)`) before computing `norm1000` candidate bboxes on multi-monitor layouts.
3. **P2 #2 (`DriveAgentRun.swift`):** Added post-System-1 `!interrupted()` guard before invoking the main Drive model and tracked/cancelled `activeStreamProducerTask` inside `stop()` and `finishRunCleanup()`.
4. **P2 #3 (`StreamingActionLineParser.swift`):** Recorded `haltedOnError` on mid-stream validation failures (e.g., `coordinateOutOfRange`) so trailing `done` lines cannot execute after an invalid line.
5. **P2 #4 (`SystemOneDecisionClient.swift`):** Normalized `scoreFromTopLogprobs` across all finite top-k tokens so dominant non-option tokens lower confidence and trigger escalation cleanly.
