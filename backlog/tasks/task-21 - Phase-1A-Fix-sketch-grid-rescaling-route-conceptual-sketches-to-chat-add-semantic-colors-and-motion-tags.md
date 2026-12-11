---
id: TASK-21
title: >-
  Phase 1A: Fix sketch grid rescaling, route conceptual sketches to chat, add
  semantic colors and motion tags
status: Done
assignee: []
created_date: '2026-12-11T05:21:12Z'
updated_date: '2026-12-11T05:31:02Z'
labels:
  - sketch
  - core
  - animation
dependencies: []
priority: high
ordinal: 21000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix 0 to 1000 sketch scaling in emitSketchStep and sketchCanvas, route conceptual sketches to chat with zero images across Studio T3 Pi and Maple, default drawingEnabled true, add explicit visual verbs, and extend ShapeTag plus SketchMotion in LocalBrainKit
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 emitSketchStep and sketchCanvas rescale 0 to 1000 grid tags accurately without double-shrinking on keep or extend
- [x] #2 Conceptual sketches route to chat with zero images and work identically on Studio, T3 Pi, and text-only Maple
- [x] #3 ShapeTag supports box kind plus 5 semantic colors and SketchMotion parses flow, pulse, move, and orbit tags with backward compatibility
- [x] #4 Expanded explicit visual verbs visualize, animate, map out, explain visually trigger sketches while plain questions stay text
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Completed Phase 1A via Hydrogen: SketchMotion, ShapeTag box plus colors, MarkGeometry box, SketchSteps motions, SketchCanvas groupFromGrid, DrawingRouting vision-free conceptual sketches, CompanionManager chat routing plus activeDisplayScreenMapping plus rescaling fix, ModelPreferences drawingEnabled default true, AnimatedSketchTests; 1125 XCTests and selftest passing
<!-- SECTION:NOTES:END -->
