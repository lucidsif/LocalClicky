---
id: TASK-27
title: >-
  Wire fluid 120 FPS hand-drawn streaming into native overlay and add offline
  Rough-style helper to VisualStageSandbox
status: Done
assignee: []
created_date: '2026-12-11T06:41:08Z'
updated_date: '2026-12-11T06:48:51Z'
labels:
  - feature
  - ui
  - sketch
dependencies: []
priority: high
ordinal: 27000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Update AssistantMarksModel, AssistantMarksLayer, and OverlaySceneCoordinator to render conceptual sketches with smooth quadratic-curve ink paths, sequential length-proportional hand-drawn streaming, trailing Pass 2 echo stroke, pause-safe TimelineView draw-on synced with activeTip, and delayed glass fill/label reveal while keeping quick screen marks snappy. Also inject zero-dependency offline window.LCInk Rough-style SVG/Canvas hand-drawn helper into VisualStageSandbox and document it in VisualStagePrompts.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Conceptual sketches draw sequentially stroke-by-stroke at smooth human pen speed with organic curved strokes, trailing pass-2, and synced cursor tip tracking
- [x] #2 Quick screen marks keep snappy draw-on and Reduce Motion remains instant with fade-in
- [x] #3 VisualStageSandbox embeds zero-dependency offline window.LCInk Rough-style helper with zero external network URLs and passing VisualStageTests
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Subagent completed AssistantMarksModel, AssistantMarksLayer, OverlaySceneCoordinator, VisualStage window.LCInk, and VisualStageTests; awaiting TASK-26 completion for unified test verification.

Verified native 120 FPS fluid hand-drawn streaming in AssistantMarksModel/AssistantMarksLayer/OverlaySceneCoordinator and offline window.LCInk in VisualStageSandbox via swift test, --selftest, and live --visual-probe.
<!-- SECTION:NOTES:END -->
