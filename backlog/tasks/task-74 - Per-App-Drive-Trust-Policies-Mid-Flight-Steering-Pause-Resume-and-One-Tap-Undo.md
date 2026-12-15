---
id: TASK-74
title: >-
  Per-App Drive Trust Policies ("Always in <App>") + Mid-Flight Drive Steering,
  Pause/Resume & One-Tap Undo
status: Done
assignee: []
created_date: '2026-12-15T22:20:00Z'
updated_date: '2026-12-15T22:43:00Z'
labels:
  - computer-use
  - ux
  - safety
dependencies: []
priority: high
ordinal: 74000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Eliminate approval fatigue and runaway-restart friction in Drive mode with zero UI bloat:
1. `DriveTrustPolicy` in `LocalBrainKit`: soft-allow rules (`thisRun` or persisted per-bundleID/host) that auto-approve benign `.ask` prompts (`isFirstActionInApp`, `taskNamesField`, benign `openApp`, trusted foreground handoff) while keeping `RiskGate` refusals (payments, passwords, `AXSecureTextField`, delete/trash, blocked system apps) and `SendGuard` (`send`, `submit`, `publish`, `discard`) architecturally non-overridable. Exposed only as a 3rd button (`Always in <App>`) on soft-ask consent cards + compact revocable chips inside the Drive drawer when rules exist.
2. Mid-flight steering, pause/resume & undo: `AgentDirective` (`.pause`, `.resume`, `.steer(String)`, `.undoLastStep`) polled cleanly between actions/batches in `AgentLoop.swift`; compact Pause/Resume, Steer input, and Undo button on `DriveRunPanel.swift` (active only during a run); plus zero-LLM `"undo that"` / `"redo that"` (`cmd+z` / `cmd+shift+z`) in `DesktopCommandPlanner.swift`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 DriveTrustPolicy auto-approves soft asks for trusted apps while NEVER overriding SendGuard, delete/payment/password refusals, or blocked system apps
- [x] #2 AgentLoop supports pause/resume, mid-flight steer injection into history without restarting, and one-tap undo checkpoint rollback
- [x] #3 DesktopCommandPlanner handles zero-LLM "undo that" / "redo that" cleanly with safety guards, and all unit tests pass
<!-- AC:END -->

## Implementation Notes

- Added `DriveTrustPolicy.swift`, `ConsentAnswer.alwaysForApp`, `AgentDirective` (`.pause`, `.resume`, `.steer`, `.undoLastStep`), `AgentLoop` mid-flight steering/pause/undo/trust handling, and `DesktopCommand.undo`/`.redo`.
- Wired active-only Pause/Steer/Undo + `Always in <App>` into `DriveRunPanel` / `DriveAgentRun` / `ModelPreferences` and conditional revocable chips into `CompanionPanelView`. Verified `1,394/1,394` tests PASS.
