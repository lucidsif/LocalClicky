---
id: TASK-99
title: Add Inline Local Wait Predicates and Fast FNV-1a Window Diffing to Drive Batches
status: Done
assignee: []
created_date: '2026-12-16T18:30:00Z'
updated_date: '2026-12-16T20:09:00Z'
labels:
  - computer-use
  - drive
  - performance
  - agent-loop
dependencies: []
priority: high
ordinal: 99000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Eliminate unnecessary VLM round-trips across modal dialogs, sheets, and page transitions by adding local inline `wait` predicates to `ActionAdapter` / `StreamingActionLineParser` / `AgentLoop` / `DriveAgentRun` (inspired by `Mars-CRM-Agent/OpenSkydive` `src/engine.js` & `FrameCapture.swift`, MIT):

1. **Compact Action Line & JSON Support:**
   - `wait_ax_contains "<substring>" [timeout_ms]` — polls target AX tree (`250 ms` cadence, default `8000 ms`, capped safely) until text appears; caches the winning AX snapshot so the next observe step avoids a duplicate AX walk.
   - `wait_ax_absent "<substring>" [timeout_ms]` — polls until a spinner/dialog/label disappears.
   - `wait_screen_changed [timeout_ms]` — captures a fast baseline **FNV-1a 32-bit hash** over `scale = 1` window pixels before the preceding action(s) and polls until the hash diverges.
2. **Immediate Cancellation & Safety:**
   - Every wait loop checks `Task.isCancelled` and `DoubleEscapeKillSwitch` every tick so `Esc x 2` or user abort interrupts within `<= 250 ms`.
   - Zero impact on `RiskGate` / `SendGuard` / `AXSecureFieldGate` (wait actions are read-only and never bypass gates on subsequent actions).
3. **Optional `AXObserver` Wakeup Enhancement:**
   - Where available, complement the `250 ms` polling fallback with `AXObserver` focus/window/value notifications for sub-50 ms wakeup on native apps.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 ActionAdapter and StreamingActionLineParser parse wait_ax_contains, wait_ax_absent, and wait_screen_changed (both compact line and JSON forms) with bounded timeouts
- [x] #2 AgentLoop and DriveAgentRun execute local wait predicates inside a 1-6 step batch without burning an extra LLM round-trip, reusing the final AX dump when a batch ends on an AX wait
- [x] #3 Pure-Swift FNV-1a 32-bit pixel/buffer hash helper drives wait_screen_changed cleanly and cancels immediately on Esc x 2 or task cancellation
- [x] #4 Offline unit tests and CUABench Suite verify multi-step modal transitions in 1 LLM turn instead of 2+, timeout handling, and zero safety regressions
<!-- AC:END -->

## Implementation Notes
- Added `FrameDiffHash.swift` (FNV-1a 32-bit `Data` / `CGImage`), `WaitCondition` + `AgentAction.waitUntil`, compact DSL + JSON parsing in `ActionAdapter.swift` / `StreamingActionLineParser.swift`, `AgentLoop` single-turn modal execution (including `.unverifiable` click → `.waitUntil` continuation while preserving batch-break between consecutive mutating actions), and `DriveAgentRun.waitForCondition` combining `interactiveElements` + `visibleWindowTextSnapshot` (static text, window titles, busy/progress indicators) with matched single-window diff scale.
- Verified with `InlineWaitPredicateTests` (`13/13` PASS) and `CUABench` Suite 7 (`1`-turn modal workflow, FNV-1a `640x400` diffing).
