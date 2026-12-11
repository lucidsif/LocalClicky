---
id: TASK-30
title: Design, build, and test offline 3D visualization engine (LC3D) in VisualStage
status: Done
assignee: []
created_date: '2026-12-11T07:02:43Z'
updated_date: '2026-12-11T07:13:57Z'
labels:
  - feature
  - visual-3d
  - testing
dependencies: []
priority: high
ordinal: 30000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Design and implement a zero-dependency offline 3D visualization engine (window.LC3D) embedded in VisualStageSandbox with interactive drag-to-orbit, scroll-to-zoom, camera reset, depth-sorted shaded & sketchy 3D primitives (cube, sphere, cylinder, cone, torus, plane, axes, vector, grid, 3D curve, parametric surface z=f(x,y), 3D labels), virtual-time Play/Pause/Speed/Replay integration, 3D intent detection (VisualStageIntent.wants3D), 3D-aware prompt guidance, and VisualStagePanel 3D camera controls. Verify with Swift unit tests and headless Node JS runtime verification.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 VisualStageIntent.wants3D accurately detects 3D requests and routes them to .visualStage across all backends including text-only pi-maple
- [x] #2 VisualStageSandbox embeds zero-network window.LC3D engine with orbit/zoom camera, shaded + sketchy primitives, parametric surfaces, axes/vectors/labels, and virtual-time Play/Pause/Speed/Replay
- [x] #3 VisualStagePanel shows subtle 3D orbit hint and Reset View control when a 3D scene is active
- [x] #4 Swift unit tests and headless JS execution tests verify zero runtime errors, real 3D projection/rotation, and strict CSP with zero external URLs
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented zero-dependency offline window.LC3D 3D engine in VisualStage3DEngine.swift + VisualStage.swift + VisualStagePanel.swift + CompanionManager.swift. Verified with 19/19 VisualStageTests passing and headless Node.js runtime execution (358 projected polygons, 1129 strokes, 0 non-finite coords, orbit drag, zoom, resetCamera, virtual-time rAF, strict CSP, zero external URLs).
<!-- SECTION:NOTES:END -->
