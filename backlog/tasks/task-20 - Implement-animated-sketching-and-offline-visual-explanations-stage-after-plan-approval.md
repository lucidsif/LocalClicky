---
id: TASK-20
title: >-
  Implement animated sketching and offline visual explanations stage after plan
  approval
status: In Progress
assignee: []
created_date: '2026-12-11T05:16:58Z'
updated_date: '2026-12-11T05:21:12Z'
labels:
  - feature
  - sketch
  - ux
  - animation
dependencies: []
priority: high
ordinal: 20000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Execute approved decisions from animated-sketching-plan html-plan covering Phase 1 coordinate rescaling fix plus chat routing plus 120 FPS native motion and optional Phase 2 offline WKWebView SVG Canvas stage
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Freeform sketches rescale 0 to 1000 tags properly and run on chat role across Studio, T3 Pi, and Maple
- [ ] #2 Native SwiftUI TimelineView animates colored nodes, flow dots, pulses, and cursor-traces-tip with Reduce Motion support
- [ ] #3 Cross-backend parity tests cover routing, scaling, and motion with zero regressions
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Approved all 4 html-plan defaults: auto dark glass backdrop, explicit visual verbs, hybrid native SwiftUI plus offline SVG Canvas2D stage, zero-dependency plain SVG CSS Canvas2D
<!-- SECTION:NOTES:END -->
