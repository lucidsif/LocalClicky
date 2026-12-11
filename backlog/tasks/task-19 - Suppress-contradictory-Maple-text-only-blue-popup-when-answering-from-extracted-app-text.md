---
id: TASK-19
title: >-
  Suppress contradictory Maple text-only blue popup when answering from
  extracted app text
status: Done
assignee: []
created_date: '2026-12-11T05:16:20Z'
updated_date: '2026-12-11T05:16:20Z'
labels:
  - ux
  - pi-maple
dependencies: []
priority: high
ordinal: 19000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Stop flashing the pi-maple lists text-only blue popup when TurnTargetPlanner decideMapleNoVisionFallback succeeds in answering from extracted AX or highlighted text; keep the blue popup strictly aligned with spoken announcements on refusal
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Successful Maple answers from AX or highlighted text never flash a contradictory text-only blue popup
- [x] #2 Refusals still show the exact same message in both the blue popup and spoken voice
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Updated TurnTargetPlanner decideMapleNoVisionFallback to return showAppTextNotice false on answerAsText and updated CrossBackendParityTests; 18 of 18 CrossBackendParityTests passing
<!-- SECTION:NOTES:END -->
