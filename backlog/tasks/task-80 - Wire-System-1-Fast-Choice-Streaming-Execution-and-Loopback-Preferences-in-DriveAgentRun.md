---
id: TASK-80
title: >-
  Wire System-1 Fast Choice, Streaming Execution & Loopback Preferences in
  DriveAgentRun
status: Done
assignee: []
created_date: '2026-12-16T00:45:00Z'
updated_date: '2026-12-16T00:54:00Z'
labels:
  - computer-use
  - runtime
  - zero-bloat
dependencies:
  - TASK-78
  - TASK-79
priority: high
ordinal: 80000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Connect `SystemOneDecisionClient`, `DriveFastChoiceSelector`, and `StreamingActionLineParser` into the live macOS `LocalClicky` app target with zero UI bloat (no new popover drawers, no new global hotkeys, no new HUD windows):
1. `ModelPreferences`: add UserDefaults keys for `systemOneBackendMode` (default `.auto`), `systemOneSidecarURL` (default `http://127.0.0.1:8311`, validated loopback-only), and `systemOneOMLXModel` (default `"gemma-4-e4b-it-OptiQ-4bit"`).
2. `DriveAgentRun`: attempt `DriveFastChoiceSelector` on eligible turns before invoking the main Drive model (showing subtle `"System-1 · XX ms"` phase status on hit and falling back silently on miss/escalation), and implement `askModelStreaming` using `StreamingActionLineParser` over `inferenceProvider.streamChat` so Action 1 begins executing before later batched actions finish decoding.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 ModelPreferences stores System-1 backend mode and loopback-validated sidecar URL with clean defaults and reset support
- [x] #2 DriveAgentRun runs System-1 fast choice on eligible turns with automatic fallback and streams Drive batches via StreamingActionLineParser with zero UI bloat
- [x] #3 Full Swift build succeeds with 0 errors and 0 warnings
<!-- AC:END -->

## Implementation Notes

- Implemented by `gemini-4-hydrogen`: `ModelPreferences` System-1 keys (`systemOneBackendMode`, `systemOneSidecarURL` + loopback validation, `systemOneOMLXModel`) and `DriveAgentRun` fast-choice hook (Maple-mode `.sidecarOnly` isolation under `.auto`, `"System-1 · XX ms"` phase badge) + `@MainActor` FIFO `AsyncStream<String>` `askModelStreaming` with immediate abort on `!keepGoing`/refusal.
- Verified full `swift build` passed (`Build complete!`, 0 errors, 0 warnings).
