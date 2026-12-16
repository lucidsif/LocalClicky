---
id: TASK-84
title: Fix YouTube Background Playback Detection Across Windows, Tab Audio Indicators & AX Re-Nudge
status: Done
assignee: []
created_date: '2026-12-16T02:27:00Z'
updated_date: '2026-12-16T02:35:00Z'
labels:
  - media
  - youtube
  - accessibility
  - bugfix
dependencies: []
priority: high
ordinal: 84000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix background YouTube playback verification ("play X in youtube in background" reporting "i can't tell whether it started"):
1. Match the target `videoID` across all Chrome windows instead of returning only the first `youtube.com` window.
2. Detect Chrome's shallow window-level tab-strip audio-playing indicator (`Mute tab` / `Audio playing` / `Tab is playing audio`) alongside YouTube's `Pause` button inside `AXWebArea` so background-throttled tabs and pre-roll ads still confirm playback.
3. Re-nudge `beginWebContentAccess` during `verify` if `pageURL()` returns `nil`.
4. Extend background direct-open verify window to `10.0 s` while preserving all `SendGuardTests` static invariants in `LocalClickyActions`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AXBackend matches target videoID across Chrome windows and reads shallow tab-strip audio labels without violating SendGuardTests invariants
- [x] #2 MediaPlaybackCheck confirms playback on Pause button OR Chrome tab audio-playing indicator without false positives on unmute/muted tabs
- [x] #3 MediaAgentRun re-nudges web content access on nil pageURL during verify and background verify uses 10s window with unit tests passing
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate across `MediaPlaybackCheck.swift`, `ActionBackend.swift`, `AccessibilityActions.swift`, `MediaRunDriver.swift`, `MediaAgentRun.swift`, `MediaPlaybackCheckTests.swift`, and `MediaRunDriverTests.swift` (`66/66` media+SendGuard tests PASS, `0` forbidden tokens in `Sources/LocalClickyActions/`).
