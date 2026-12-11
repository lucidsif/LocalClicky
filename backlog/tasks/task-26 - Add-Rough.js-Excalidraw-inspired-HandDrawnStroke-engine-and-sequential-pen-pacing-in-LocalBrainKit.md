---
id: TASK-26
title: >-
  Add Rough.js/Excalidraw-inspired HandDrawnStroke engine and sequential pen
  pacing in LocalBrainKit
status: Done
assignee: []
created_date: '2026-12-11T06:41:08Z'
updated_date: '2026-12-11T06:48:50Z'
labels:
  - feature
  - sketch
  - testing
dependencies: []
priority: high
ordinal: 26000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Create Sources/LocalBrainKit/HandDrawnStroke.swift with deterministic organic bowed Bezier/spline strokes (HandDrawnStrokeBuilder), natural length-proportional sequential pacing (SketchDrawPacing), human pen easing, Pass 2 trailing echo progress, and smooth fill/label reveal curves without breaking existing MarkGeometryBuilder API or tests. Add unit tests in Tests/LocalBrainKitTests/HandDrawnStrokeTests.swift.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 HandDrawnStrokeBuilder generates smooth bowed organic two-pass subpaths for line, arrow, box, circle, curve, polygon, and highlight deterministically
- [x] #2 SketchDrawPacing computes length-proportional durations, sequential queue start delays with backlog compression, human pen ease-in-out, trailing pass-2 progress, and delayed fill/label opacity
- [x] #3 All existing MarkGeometryTests and new HandDrawnStrokeTests pass
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified HandDrawnStrokeBuilder and SketchDrawPacing with full swift test suite passing (0 failures).
<!-- SECTION:NOTES:END -->
