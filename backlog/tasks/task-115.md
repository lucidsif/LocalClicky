---
id: task-115
title: "Smart Clause-Aware Live Turn-End, Window-Move Re-Check & Exact-Host Safari/Chrome Tab Reuse"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - performance
  - accuracy
  - voice
  - browser
  - cua
priority: high
---

## Description

Close the remaining latency and task-completion gaps across voice, Drive, and browser execution:
1. Pure-Swift `SmartTurnEndPolicy` in `LocalBrainKit` computing adaptive silence hang (`~0.30 s` on complete short commands, `0.65 s` standard, `0.85 s` on trailing mid-sentence connectors) so Live Companion responds ~350 ms faster without mid-sentence cutoffs.
2. Window-move / focus-shift coordinate re-projection in `DriveAgentRun` (`WindowMoveDeltaReprojector` in `LocalBrainKit`) so clicking a pixel point after a window shifted re-projects by `(newOrigin - oldOrigin)` instead of clicking stale coordinates.
3. Exact-host Safari & Chrome tab reuse in `BrowserActionExecutor` using `BrowserTabReuseMatcher`, so opening an already-open site switches straight to the matching tab in `< 40 ms` instead of duplicating tabs.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `SmartTurnEndPolicy` returns short (`0.30 s`), standard (`0.65 s`), or extended (`0.85 s`) silence hangs cleanly across EN + Bengali utterances (preserving Unicode combining marks `\p{M}`).
- [x] #2 `WindowMoveDeltaReprojector` accurately shifts target CG points when a window moved between `observe()` and `execute()` and refuses clicks when the window collapsed/vanished.
- [x] #3 `BrowserTabReuseMatcher` provides permission-free exact-host matching cleanly decoupled from AppleScript Automation prompts.
- [x] #4 Unit tests verify `SmartTurnEndPolicy`, `WindowMoveDeltaReprojector`, and exact-host tab matching with zero regressions across all 1,524 tests + live E2E.
<!-- AC:END -->
