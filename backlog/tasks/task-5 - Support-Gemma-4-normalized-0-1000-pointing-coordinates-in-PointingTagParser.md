---
id: TASK-5
title: Support Gemma 4 normalized 0-1000 pointing coordinates in PointingTagParser
status: Done
assignee:
  - '@hydrogen'
created_date: '2026-12-08T05:42:13Z'
updated_date: '2026-12-08T05:53:29Z'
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
- [x] #1 PointingTag rescaling converts Gemma 4 0-1000 tags into screenshot pixel coordinates without regressing Qwen raw-pixel grounding
- [x] #2 Gemma 4 E4B pointing score verified on the 6 grounding eval tasks
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Live Studio Broker grounding eval on gemma-4-e4b-it-OptiQ-4bit jumped from 0 to 5 of 6 passing at 478ms median TTFT and 146.1 tok per sec; all 1091 XCTests pass
<!-- SECTION:NOTES:END -->
