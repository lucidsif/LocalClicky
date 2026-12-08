---
id: TASK-16
title: >-
  Proactively harden reasoning-tag streaming, drafts, web-reach, sketches, and
  expand cross-backend parity suite
status: Done
assignee:
  - '@hydrogen'
created_date: '2026-12-08T20:47:45Z'
updated_date: '2026-12-08T20:55:04Z'
labels:
  - reliability
  - testing
  - pi-maple
  - studio
dependencies: []
priority: high
ordinal: 16000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add shared SpokenTextSanitizer stripThinkingBlocks and wire it across SpokenTextSegmenter, PointingTagParser, StreamingPointDetector, ShapeTagParser, SketchStepStream, DraftWriter, showText, and webReach, plus add 6 adversarial cross-backend parity tests covering reasoning streams, sketches, drafts, drive mode, failover, and multi-monitor pointing follow-ups
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Reasoning think blocks never leak into streaming TTS, early pointing flights, shapes, sketches, email drafts, show-text, or web-reach queries
- [x] #2 All 14 cross-backend parity tests pass across Studio Broker, T3 Pi, and T3 Maple with zero warnings
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Added shared SpokenTextSanitizer stripThinkingBlocks across streaming TTS, pointing, shapes, sketches, drafts, showText, and webReach plus 6 adversarial cross-backend tests; all 1112 XCTests and selftest passing with 0 source warnings
<!-- SECTION:NOTES:END -->
