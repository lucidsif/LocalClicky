---
id: TASK-4
title: Studio and T3 Pi busy failover to Maple plus strict Maple-only mode
status: Done
assignee: []
created_date: '2026-12-08T05:42:00Z'
updated_date: '2026-12-08T05:42:12Z'
labels:
  - engines
  - reliability
dependencies: []
priority: high
ordinal: 4000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Automatically fail over a single turn from Studio Broker or T3 Pi to T3 Maple when local inference is offline, errors, or stalls past 6s text or 9s vision; provide strict Maple-only Quick mode that never calls Studio or T3 Pi
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Auto-fallback to Maple toggle active by default for Studio and T3 Pi without altering saved defaults
- [x] #2 Strict Maple mode never invokes Studio Broker or T3 Pi
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Shipped in commits 8d6c269, e10efd8, and 9419136 (1,087 passing tests)
<!-- SECTION:NOTES:END -->
