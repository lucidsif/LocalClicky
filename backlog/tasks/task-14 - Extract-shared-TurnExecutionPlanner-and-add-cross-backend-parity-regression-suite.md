---
id: TASK-14
title: >-
  Extract shared TurnExecutionPlanner and add cross-backend parity regression
  suite
status: Done
assignee:
  - '@hydrogen'
created_date: '2026-12-08T20:01:46Z'
updated_date: '2026-12-08T20:13:02Z'
labels:
  - architecture
  - testing
  - pi-maple
  - studio
dependencies: []
priority: high
ordinal: 14000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Extract shared pure turn target resolution and visual, ink, highlight, and pointing prompt assembly into LocalBrainKit TurnExecutionPlanner so Studio Broker, T3 Pi, and T3 Maple execute identical tested logic, and add a full 3-backend CrossBackendParityTests matrix
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 TurnExecutionPlanner in LocalBrainKit is shared by CompanionManager across Studio, T3 Pi, and Maple
- [x] #2 CrossBackendParityTests verifies plain questions, circled questions, circled pointing, highlighted text, pointing rescaling, Pi user-echo filtering, and strict Maple isolation across all 3 backends
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Extracted TurnTargetPlanner and TurnPromptPlanner into LocalBrainKit, wired CompanionManager to use them, and added 8-test 3-backend CrossBackendParityTests; all 1105 XCTests, selftest, and live Studio Gemma 4 eval passing with 0 source warnings
<!-- SECTION:NOTES:END -->
