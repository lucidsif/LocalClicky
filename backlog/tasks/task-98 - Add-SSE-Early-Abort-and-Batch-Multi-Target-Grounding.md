---
id: TASK-98
title: Add SSE Early-Abort and Batch Multi-Target Grounding for Studio Broker VLM
status: Done
assignee: []
created_date: '2026-12-16T18:30:00Z'
updated_date: '2026-12-16T20:09:00Z'
labels:
  - grounding
  - performance
  - vision
  - omlx
dependencies: []
priority: high
ordinal: 98000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Adapt the MIT-licensed SSE early-abort and `static_layout` batch multi-target grounding techniques inspected from `Mars-CRM-Agent/OpenSkydive` (`src/vision/provider.js`, `src/vision/grounding.js`) into `LocalBrainKit`:

1. **SSE Early-Abort Grounding:**
   - Stream grounding calls on Studio Broker (`stream: true`) and inspect each delta chunk with a strict predicate (`final: false`) that aborts the `URLSession` stream the instant a labelled coordinate pair closes (`"point_2d": [x, y]`, `"point": [x, y]`, or `"x": x, "y": y`) — never aborting prematurely on bare `[x, y]` inside reasoning prose.
   - Expected win: ~`135–150 ms` (~20%) lower median grounding latency on resident `Qwen4-35B-A3B-oQ8e-mtp` with zero accuracy loss and zero extra VRAM.
2. **Batch Multi-Target Grounding (`locateMany`):**
   - When a Drive plan or multi-target pointing pass needs `>= 2` visual targets on a static frame, send one image prefill with a numbered `1..N` prompt requesting a JSON array (`[{"point_2d": [x, y]}, ...]`, `max_tokens = max(default, 24 * n + 32)`), aborting SSE as soon as `n` valid pairs close.
   - Fall back cleanly to sequential single-target grounding if `< n` pairs are returned or any coordinate fails bounds validation.
3. **Coordinate Convention Support:**
   - Ensure strict bounds validation (`0 <= x < width && 0 <= y < height`) and preserve full parity with dedicated grounders (Holo, UI-TARS, Qwen-VL `norm1000`, Gemini `norm1000yx`, `norm1`, `pixels`).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 OpenAICompatClient supports early-abort SSE completion via a Sendable delta predicate that cleanly cancels the HTTP stream on match
- [x] #2 Grounding parser distinguishes strict labelled pairs (for live early-abort) from fallback bare coordinate parsing (only after stream end)
- [x] #3 Multi-target batch grounding resolves N targets in one image prefill with automatic fallback to sequential grounding on count/bounds mismatch
- [x] #4 Offline unit tests and CUABench benchmark verify SSE early-abort timing, zero premature aborts on reasoning text, batch fallback, and no regression across Studio/Pi/Maple
<!-- AC:END -->

## Implementation Notes
- Added `OpenAICompatClient.streamChatEarlyAbort` (fixing catch guard on `URLError(.cancelled)` / `CancellationError` per Neon review), `VisualGroundingClient.swift` (`GroundingCoordinateConvention`, `GroundingEarlyStopParser`, `BatchGroundingPlanner`, `VisualGroundingRunner`), and wired early-abort into Pass-2 crop-zoom grounding in `DriveAgentRun.swift` and `CompanionManager.swift`.
- Verified with `VisualGroundingTests` (`10/10` PASS) and `CUABench` Suite 7 (`76.3%` simulated SSE early-abort latency savings; `1` HTTP request for 3-target batch vs `4` with out-of-bounds sequential fallback).
