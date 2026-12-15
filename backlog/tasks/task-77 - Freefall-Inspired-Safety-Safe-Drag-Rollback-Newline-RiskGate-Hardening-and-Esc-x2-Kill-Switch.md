---
id: TASK-77
title: >-
  Freefall-Inspired Safety & Reliability Upgrades: Safe Drag Rollback, Newline /
  Tab-Submit RiskGate Hardening & Global Esc x2 Kill Switch
status: Done
assignee: []
created_date: '2026-12-15T23:50:00Z'
updated_date: '2026-12-15T23:55:00Z'
labels:
  - safety
  - computer-use
  - reliability
dependencies: []
priority: high
ordinal: 77000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Port three surgical, zero-bloat safety and reliability mechanisms inspired by walidboulanouar/freefall into LocalClicky:
1. Safe drag rollback (`DriveInputExecutor`): track active drag `pressedAt` / held mouse state so any abort, interruption, or kill switch drags the held mouse button back to where it went down before posting `mouseUp` (preventing accidental macOS `mouseUp` clicks/drops) and releases held keys.
2. Newline & Tab-then-submit `RiskGate` / `DriveTrustPolicy` hardening: catch `\n`/`\r` embedded in `.type`/`.typeRef` payloads (which can press Return mid-message and accidentally send a chat/email) and `\t` followed by space/newline (`tabThenPress`), raising a non-overridable `.ask` that `DriveTrustPolicy` can never auto-trust.
3. Global `Esc x2` within `1.0 s` panic kill switch (`DoubleEscapeKillSwitch` in `InputInterlock.swift` wired into `AgentInterlockMonitor` / `DriveAgentRun` / `DraftAgentRun` / `MediaAgentRun`): stops any active run immediately — even in background AX mode — and releases held inputs cleanly.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 DoubleEscapeKillSwitch triggers strictly on 2 Escape presses within 1.0 s, resets on timeout or non-Escape, and stops both foreground and background Drive/Draft/Media runs
- [x] #2 RiskGate catches embedded newlines and tab-then-press sequences in type/typeRef as non-trustable SendGuard asks without regressing single-line typing
- [x] #3 DriveInputExecutor tracks active drag state and safely rolls back to pressedAt before mouseUp on abort/kill switch; all unit tests pass
<!-- AC:END -->

## Implementation Notes

- Added `DoubleEscapeKillSwitch` (`InputInterlock.swift`), `RiskGate.containsEmbeddedNewline` & `containsTabThenSubmit` (non-overridable in `DriveTrustPolicy`), `DriveInputExecutor.releaseAllHeldInputs()` safe drag rollback, and always-on global `Esc x2` panic kill switch across `DriveAgentRun`, `DraftAgentRun`, and `MediaAgentRun`.
- Verified `0` build warnings/errors, `1,416/1,416` `swift test` PASS (+11 new tests in `FreefallSafetyHardeningTests.swift`), `--selftest`, `--drive-sim`, and `--cua-bench` 100% PASS.
