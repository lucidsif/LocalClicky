---
id: TASK-5
title: Support Gemma 4 normalized 0-1000 pointing coordinates in PointingTagParser
status: To Do
assignee: []
created_date: '2026-12-08T05:42:13Z'
labels:
  - grounding
  - vision
dependencies: []
priority: medium
ordinal: 5000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Gemma 4 E4B emits normalized 0 to 1000 POINT coordinates instead of raw screenshot pixels; add optional model-aware or bounds-aware rescaling with unit tests so Gemma 4 can also ground reliably at sub-second latency
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 PointingTag rescaling converts Gemma 4 0-1000 tags into screenshot pixel coordinates without regressing Qwen raw-pixel grounding
- [ ] #2 Gemma 4 E4B pointing score verified on the 6 grounding eval tasks
<!-- AC:END -->
