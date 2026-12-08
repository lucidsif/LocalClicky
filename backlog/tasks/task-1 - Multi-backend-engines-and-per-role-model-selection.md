---
id: TASK-1
title: Multi-backend engines and per-role model selection
status: Done
assignee: []
created_date: '2026-12-08T05:41:59Z'
updated_date: '2026-12-08T05:42:12Z'
labels:
  - engines
  - ux
dependencies: []
priority: high
ordinal: 1000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Replace Ollama with Studio Broker, T3 Pi, and T3 Maple behind InferenceProvider, with independent per-role backend selection and custom ModelProfile support
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Studio Broker, T3 Pi, and T3 Maple probed and selectable per role
- [x] #2 All Ollama code removed and unit tests passing
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Shipped on branch t3-harnesses (commits 3a0c6e9 through fe7b173)
<!-- SECTION:NOTES:END -->
