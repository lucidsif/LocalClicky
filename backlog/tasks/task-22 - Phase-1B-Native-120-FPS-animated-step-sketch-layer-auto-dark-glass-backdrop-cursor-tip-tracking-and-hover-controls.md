---
id: TASK-22
title: >-
  Phase 1B: Native 120 FPS animated step-sketch layer, auto dark glass backdrop,
  cursor tip tracking, and hover controls
status: In Progress
assignee: []
created_date: '2026-12-11T05:21:12Z'
updated_date: '2026-12-11T05:31:02Z'
labels:
  - sketch
  - ui
  - animation
dependencies:
  - TASK-21
priority: high
ordinal: 22000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Upgrade AssistantMarksModel, AssistantMarksLayer, KeptSketchWindows, and OverlayWindow for semantic colors, filled box cards, 120 FPS TimelineView motion loops with Reduce Motion support, auto-framed dark glass backdrop plate, cursor-traces-stroke-tip, and Pause Replay Keep Esc hover controls
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 AssistantMarksLayer renders 5 semantic colors, filled glass box nodes, and auto-framed dark glass backdrop plate
- [ ] #2 TimelineView animates flow, pulse, move, and orbit motion tags smoothly and honors Reduce Motion
- [ ] #3 Blue cursor tracks active stroke tip during draw-on and Escape clears unkept or paused sketches cleanly
<!-- AC:END -->
