---
id: TASK-13
title: >-
  Unify circled ink and highlighted text behavior across Studio, T3 Pi, and
  Maple
status: Done
assignee:
  - '@neon'
created_date: '2026-12-08T19:59:06Z'
updated_date: '2026-12-08T19:59:06Z'
labels:
  - bug
  - pi-maple
  - ux
dependencies: []
priority: high
ordinal: 13000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Structure PiHarnessClient prompt payloads to override workspace agent prompts and isolate the current circled request, share selectedTextQuestionSystemPrompt across all backends, stop silently dropping circled screenshots on trivial AX text, and show image count in Diagnostics
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 PiHarnessClient cleanly separates instructions, prior history, and current circled request with images
- [x] #2 Highlighted text and Maple ink fallback share unified question prompts and surface clear turn diagnostics
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
All 1097 XCTests and localbrain-harness selftest passing with 0 source warnings
<!-- SECTION:NOTES:END -->
