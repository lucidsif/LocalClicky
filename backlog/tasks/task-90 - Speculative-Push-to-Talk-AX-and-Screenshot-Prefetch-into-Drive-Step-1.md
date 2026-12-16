---
id: TASK-90
title: Speculative Push-to-Talk AX and Screenshot Prefetch into Drive Step 1
status: Done
assignee: []
created_date: '2026-12-16T06:40:00Z'
updated_date: '2026-12-16T06:46:00Z'
labels:
  - computer-use
  - performance
  - voice
dependencies: []
priority: high
ordinal: 90000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Overlap Drive Step 1 observation latency with push-to-talk speech duration (zero side effects, 100% read-only):
1. Add `Sources/LocalBrainKit/SpeculativePrefetchPolicy.swift` with pure, unit-testable eligibility, TTL (`<= 3.0 s`), blocked-app exclusion (`RiskGate.blockedAppReason`), and PID/bundle/display validation.
2. Extend `CompanionManager.startPressCapture` to run a cancellable read-only background prefetch of frontmost app `windowFrame`, browser `pageHost`, and AX `interactiveElements` alongside the existing key-press screenshot (`pressCapture`).
3. Hand the optional prefetched snapshot (`DriveInitialPrefetch`) into `DriveAgentRun.start(...)` so Step 1 `observe()` consumes it immediately when fresh (`<= 3.0 s`) and matching the current frontmost PID (falling back seamlessly to live `async let` observe whenever stale, mismatched, or unavailable).
4. Add unit tests in `Tests/LocalBrainKitTests/SpeculativePrefetchTests.swift`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SpeculativePrefetchPolicy enforces read-only eligibility, blocked-app exclusion, PID/bundle match, and 3.0s TTL freshness
- [x] #2 CompanionManager prefetches frontmost AX elements + windowFrame + pageHost at key-press and cancels/clears cleanly on discard
- [x] #3 DriveAgentRun Step 1 reuses valid fresh DriveInitialPrefetch (0ms observe) and safely falls back to live observe on mismatch/expiry
- [x] #4 SpeculativePrefetchTests and full swift build/test pass with 0 warnings or regressions
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate in `SpeculativePrefetchPolicy.swift`, `DriveAgentRun.swift`, `CompanionManager.swift`, and `SpeculativePrefetchTests.swift` (`21/21` targeted tests PASS, `LocalClicky` build clean with 0 warnings).
