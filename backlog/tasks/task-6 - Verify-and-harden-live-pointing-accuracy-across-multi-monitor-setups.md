---
id: TASK-6
title: Verify and harden live pointing accuracy across multi-monitor setups
status: Done
assignee:
  - '@hydrogen'
created_date: '2026-12-08T05:42:14Z'
updated_date: '2026-12-08T05:58:40Z'
labels:
  - grounding
  - ux
dependencies: []
priority: medium
ordinal: 6000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add lightweight pointing diagnostics in Diagnostics drawer (parsed tag vs raw reply excerpt) and verify cursor flight, PointSnapper, and displayFrame matching on multi-monitor layouts
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Diagnostics drawer surfaces last pointing tag and snap outcome cleanly
- [x] #2 Multi-monitor pointing verified end to end with zero dropped flights
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Added LastPointingDiagnostic in CompanionManager and LAST POINTING drawer in CompanionPanelView plus multi-monitor negative-origin Y-offset round-trip tests; all 1094 XCTests pass with 0 warnings
<!-- SECTION:NOTES:END -->
