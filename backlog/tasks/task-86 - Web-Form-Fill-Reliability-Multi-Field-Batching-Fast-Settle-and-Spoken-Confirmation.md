---
id: TASK-86
title: Web Form-Fill Reliability, Multi-Field Batching, Fast Settle & Spoken Confirmation
status: Done
assignee: []
created_date: '2026-12-16T02:35:00Z'
updated_date: '2026-12-16T02:39:00Z'
labels:
  - computer-use
  - forms
  - performance
  - reliability
dependencies:
  - TASK-83
  - TASK-84
  - TASK-85
priority: high
ordinal: 86000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Make end-to-end web form filling (e.g., "fill out the form at https://perenniala11y.com/" or "fill out the contact form at the bottom") fast, accurate, and cleanly announced aloud:
1. Fix `AXBackend.type(_:into:)` (`Sources/LocalClickyActions/AccessibilityActions.swift`) so empty web `<input>`/`<textarea>` elements whose `kAXValueAttribute` returns `nil` are treated as `""` instead of immediately failing with `.noop`.
2. Update `DriveModelInput.userText` (`Sources/LocalBrainKit/DriveMode.swift`) so the per-turn footer reinforces compact multi-action streaming lines (`1–6` safe steps per turn) rather than contradicting `ComputerUsePrompts` with `"reply with one json object."`.
3. Enhance `ComputerUsePrompts.systemPrompt(...)` (`Sources/LocalBrainKit/ComputerUseRefIndex.swift`) + `DriveAgentRun` (`Sources/LocalClicky/Agent/DriveAgentRun.swift`) to:
   - Inject optional non-secret `ModelPreferences.personalQuickFacts` as user profile facts for non-sensitive contact form fields (Name/Email/etc.) when the user didn't dictate them inline (never passwords/payments).
   - Jump straight to the bottom (`key cmd+down` or larger scroll) in 1 step when a form is "at the bottom", batch all visible `type_ref` fields in 1 turn, respect `SendGuard`/`RiskGate` on Send/Submit, and finish with a crisp spoken `done` summary confirming what was filled.
   - Use a snappy settle budget (`stabilityMs: 60, noChangeFastExitMs: 120, maxWaitMs: 350`) for confirmed `.type`/`.typeRef` actions and activate/target the opened browser cleanly when `.openURL` navigates to a task's website while another app was frontmost.
4. Add deterministic offline unit tests covering empty-AXValue typing expectations, multi-action `DriveModelInput.userText`, personal facts prompt injection, and form-fill batching.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AXBackend.type treats nil kAXValueAttribute on empty writable web inputs as "" instead of returning .noop (preserving all SendGuardTests static invariants)
- [x] #2 DriveModelInput.userText invites compact streaming action lines / multi-step batching rather than forcing a single JSON object per turn
- [x] #3 ComputerUsePrompts & DriveAgentRun support optional local personalQuickFacts (non-sensitive fields only), fast jump-to-bottom + multi-field batching, fast type settle, and browser targeting after openURL
- [x] #4 Unit tests pass with 0 regressions across LocalBrainKitTests, LocalClickyActionsTests, and CUABench Suites 1-6
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate across `AccessibilityActions.swift`, `DriveMode.swift`, `ComputerUseRefIndex.swift`, `DriveAgentRun.swift`, and `ComputerUseUnifiedTests.swift` (`38/38` targeted tests PASS, `0` forbidden tokens in `Sources/LocalClickyActions/`, `swift build` clean).
