---
id: TASK-72
title: >-
  Live DriveRunPanel Telemetry (batch 2/4 progress, 2-pass crop-zoom phase,
  active SKILL.md & Background/Foreground badge)
status: Done
assignee: []
created_date: '2026-12-15T07:41:00Z'
updated_date: '2026-12-15T22:30:00Z'
labels:
  - ui-ux
  - computer-use
dependencies: []
priority: medium
ordinal: 72000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Surface live execution telemetry in `DriveCardModel` / `DriveCardView` (`DriveRunPanel.swift`, `DriveAgentRun.swift`): visual step counter (`Step 3 / 20`), batched action progress (`Batch 2/4`), conditional 2-pass Crop-Zoom phase indicator (`Refining target · crop-zoom…`), `Background AX` vs `Foreground Input` vs `Dry-Run` execution badge, and active `App/Site SKILL.md` pill (`Skill: Gmail`).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 DriveCardView renders step count, active batch progress, 2-pass crop-zoom phase, execution mode badge, and loaded App Skill name
<!-- AC:END -->

## Implementation Notes

- Extended `DriveCardModel` / `DriveCardView` and wired `DriveAgentRun` to surface `executionModeBadge` (`Dry-Run` / `Background AX` / `Foreground`), `stepCountLabel`, `batchProgressLabel`, `activeSkillName`, and `phaseStatus` (`Refining target · crop-zoom…`) live during Drive runs.
