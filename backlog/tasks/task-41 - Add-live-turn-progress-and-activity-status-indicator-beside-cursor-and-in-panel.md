---
id: TASK-41
title: >-
  Add live turn progress and activity status indicator beside cursor and in
  panel
status: Done
assignee: []
created_date: '2026-12-13T01:51:56Z'
updated_date: '2026-12-13T02:04:01Z'
labels:
  - ux
  - overlay
  - panel
dependencies: []
priority: high
ordinal: 41000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Show real-time activity status while reading a browser webpage (including char count or fallback), scanning circled text/screen, making a live internet call, thinking on Studio/Pi/Maple, or building a sketch/3D stage, both as a sleek pill beside the blue cursor spinner and in CompanionPanelView header
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Pure TurnActivityStatus model in LocalBrainKit formats live steps (browser page read/ready/fallback, web search, screen/OCR, thinking, sketch/stage) with unit tests
- [x] #2 BlueCursorView shows a live status pill beside the cursor without colliding with companionSideText, and CompanionPanelView header reflects live step status
- [x] #3 CompanionManager updates liveActivityStatus across browser page read, web reach, screen/ink OCR, inference, sketch, and visual stage, clearing cleanly on speech/idle
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified: TurnActivityStatus unit tests pass in 1,206/1,206 suite; live status pill renders beside blue cursor and in CompanionPanelView header + activity strip.
<!-- SECTION:NOTES:END -->
