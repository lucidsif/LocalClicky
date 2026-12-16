---
id: TASK-89
title: Add Top-32 Pure-Swift Pre-Shortlister to DriveFastChoiceSelector for Large Screens
status: Done
assignee: []
created_date: '2026-12-16T06:40:00Z'
updated_date: '2026-12-16T06:45:00Z'
labels:
  - computer-use
  - system-one
  - performance
dependencies: []
priority: high
ordinal: 89000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Remove the `<= 52` element ceiling on System-1 fast choice by adding a `< 1 ms` pure-Swift lexical + token-overlap + interactive-role pre-shortlister (`DriveFastChoiceSelector.shortlistCandidates`) inspired by OpenDive's two-stage routing, with zero extra models or Python dependencies:
1. Raise `DriveFastChoiceSelector.maxEligibleElements` to `500` (while keeping `maxCandidates = 52` and `shortlistLimit = 32` for `> 32` screens).
2. Score non-secure AX elements deterministically against the spoken task (exact normalized label match, whole-phrase match, stopword-filtered token/prefix overlap, interactive role bonus, original-order tie-break) and retain original `[eN]` ref IDs plus `__escalate__`.
3. Add deterministic unit tests in `SystemOneFastDriveTests.swift` (including a 180-element screen verifying `< 2 ms` shortlist, target retention, and original ref resolution) and add a large-screen shortlist check to `CUABench.swift` Suite 6.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 DriveFastChoiceSelector.isEligible supports large screens (2..500 elements) while preserving all typing/form/scroll/visual exclusions
- [x] #2 DriveFastChoiceSelector.shortlistCandidates deterministically shortlists >32 screens to top 32 preserving original [eN] refs and always appending __escalate__ in buildRequest
- [x] #3 SystemOneFastDriveTests and CUABench Suite 6 pass with 180-element large-screen shortlist verification and zero regressions
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate in `DriveFastChoiceSelector.swift`, `SystemOneFastDriveTests.swift`, and `CUABench.swift`: `180` AX elements shortlisted to top `32` in `1.11 ms` with `e147` in top 3 (`18/18` `SystemOneFastDriveTests` PASS, `CUABench` Suite 6 `5/5` PASS).
