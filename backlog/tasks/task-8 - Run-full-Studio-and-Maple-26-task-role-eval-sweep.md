---
id: TASK-8
title: Run full Studio and Maple 26-task role eval sweep
status: To Do
assignee: []
created_date: '2026-12-08T05:42:22Z'
labels:
  - eval
  - models
dependencies: []
priority: high
ordinal: 8000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Run the preregistered 26-task role eval suite across remaining Mac Studio oMLX models and Maple models via the orch-eval sweep lease, then chart TTFT vs accuracy and update SelectionContext defaults
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 All candidate Studio and Maple models scored with 0 harness errors
- [ ] #2 Comparison chart rendered and SelectionContext preferredModel updated with measured winners
<!-- AC:END -->
