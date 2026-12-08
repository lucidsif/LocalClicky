---
id: TASK-15
title: >-
  Filter Maple non-chat utility models, rank gemma4 and kimi-k3, and clarify
  pi-maple text-only notice
status: Done
assignee:
  - '@neon'
created_date: '2026-12-08T20:36:04Z'
updated_date: '2026-12-08T20:36:04Z'
labels:
  - pi-maple
  - ux
dependencies: []
priority: high
ordinal: 15000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Filter whisper, voxtral, nomic-embed, and TTS models from PiHarnessClient discovery, add gemma4, kimi-k3, and glm-5 to Maple role rankings, and point fallback notices directly at pi-maple text-only model metadata
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Non-chat audio and embedding models are excluded from PiHarnessClient discovery
- [x] #2 gemma4-31b and kimi-k3-1-pro rank properly for Maple vision, grounding, and chat with all 1106 XCTests passing
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
All 1106 XCTests passing with 0 source warnings
<!-- SECTION:NOTES:END -->
