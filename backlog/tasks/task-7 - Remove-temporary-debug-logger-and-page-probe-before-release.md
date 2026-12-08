---
id: TASK-7
title: Remove temporary debug logger and page probe before release
status: To Do
assignee: []
created_date: '2026-12-08T05:42:14Z'
labels:
  - cleanup
  - release
dependencies: []
priority: low
ordinal: 7000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Remove TempAppDebugLog and PageProbeRunner and their references per AGENTS.md once live QA on t3-harnesses is complete
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 TempAppDebugLog and PageProbeRunner removed cleanly with zero compiler warnings
- [ ] #2 Full XCTest suite and localbrain-harness selftest pass after removal
<!-- AC:END -->
