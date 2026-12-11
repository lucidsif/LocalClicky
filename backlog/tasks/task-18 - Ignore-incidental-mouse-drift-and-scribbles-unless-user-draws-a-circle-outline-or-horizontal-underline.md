---
id: TASK-18
title: >-
  Ignore incidental mouse drift and scribbles unless user draws a circle,
  outline, or horizontal underline
status: Done
assignee:
  - '@hydrogen'
created_date: '2026-12-11T05:05:41Z'
updated_date: '2026-12-11T05:11:50Z'
labels:
  - ux
  - ink
  - routing
  - pi-maple
dependencies: []
priority: high
ordinal: 18000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add InkTurnAnalysis hasIntentionalSelectionMark accepting closed circles, nearly-closed outlines, and horizontal underlines while ignoring accidental mouse drift, wandering scribbles, steep slides, and dwells-only; gate InkTurnPreparer on it and add cross-backend regression tests
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Accidental mouse drift, scribbles, steep diagonal slides, and dwells-only never hijack spoken questions into screen mode
- [x] #2 Intentional circles, nearly-closed outlines, and horizontal underlines continue to trigger zoomed ink answers across Studio, T3 Pi, and Maple with zero regressions
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented InkTurnAnalysis hasIntentionalSelectionMark filter in InkTurn and InkTurnPreparer plus cross-backend parity test; verified 1116 XCTests and selftest passing
<!-- SECTION:NOTES:END -->
