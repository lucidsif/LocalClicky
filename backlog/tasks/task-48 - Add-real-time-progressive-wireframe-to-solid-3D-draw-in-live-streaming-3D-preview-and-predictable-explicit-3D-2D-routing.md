---
id: TASK-48
title: >-
  Add real-time progressive wireframe-to-solid 3D draw-in, live streaming 3D
  preview, and predictable explicit 3D/2D routing
status: Done
assignee: []
created_date: '2026-12-13T02:55:12Z'
updated_date: '2026-12-13T03:09:19Z'
labels:
  - feature
  - 3d
  - ux
dependencies: []
priority: high
ordinal: 48000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Make 3D visualizations draw and assemble progressively in real time like 2D hand-drawn sketching: (1) built-in progressiveBuild wireframe-to-solid + curve-tracing assembly inside window.LC3D synced to virtual time (Pause/Replay/0.5x/1x/2x), (2) live streaming 3D studio stage that opens immediately and draws extracted add* primitives in real time as tokens arrive from Studio Broker, T3 Pi, or T3 Maple, and (3) predictable explicit 3D/2D routing so any explicit '3D' visual request always routes to 3D and 'in 2D' stays 2D
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 window.LC3D progressively draws 3D primitives sequentially (blueprint wireframe -> solid PBR materialize, tip-to-tail curves/vectors, staggered labels) synced to virtual time without breaking onFrame animations
- [x] #2 VisualStage3DStreamExtractor parses completed add* primitive calls from partial streaming [STAGE] JS and VisualStagePanel draws them live on an orbiting 3D canvas while the model is still generating
- [x] #3 Explicit 3D requests for any object ('show me a 3D house', 'sketch a 3D guitar') always route to 3D, explicit 'in 2D' stays 2D, and all offline unit tests pass
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified: full offline swift test suite passed (including JavaScriptCore runtime check of progressiveBuild, VisualStage3DStreamExtractor, live3DStreamingHTML, and explicit 3D/2D routing), --selftest passed, --drive-sim passed.
<!-- SECTION:NOTES:END -->
