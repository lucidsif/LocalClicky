---
id: TASK-12
title: >-
  Fix Maple vision auto-selection, screen-deixis false positives, and text
  fallback
status: Done
assignee:
  - '@neon'
created_date: '2026-12-08T19:33:06Z'
updated_date: '2026-12-08T19:33:06Z'
labels:
  - bug
  - pi-maple
  - routing
dependencies: []
priority: high
ordinal: 12000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Use whole-word matching in ConversationRouter hasScreenDeixis, expand PiRPCModelEntry vision detection and Maple same-backend vision auto-selection, and answer plain questions on Maple chat instead of dropping them
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Plain questions with words like there, where, whether, atmosphere, magnetic field, iconic, or this week route to text
- [x] #2 Same-backend vision auto-selection and Maple chat fallback work with strict Maple isolation and full XCTest pass
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
All 1096 XCTests and localbrain-harness selftest passing with 0 source warnings
<!-- SECTION:NOTES:END -->
