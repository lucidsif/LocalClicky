---
id: TASK-23
title: >-
  Phase 2: Offline zero-dependency SVG CSS Canvas2D interactive stage window for
  simulations
status: In Progress
assignee: []
created_date: '2026-12-11T05:21:12Z'
updated_date: '2026-12-11T05:38:23Z'
labels:
  - stage
  - animation
  - security
dependencies:
  - TASK-22
priority: high
ordinal: 23000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add visualStage route, VisualStagePrompts, strict zero-network VisualStageSandbox CSP plus WKContentRuleList, floating draggable VisualStagePanel with speed Pause Replay Esc toolbar, and cross-backend parity tests
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Explicit simulation requests route to visualStage on chat role across Studio, T3 Pi, and text-only Maple
- [ ] #2 VisualStageSandbox enforces default-src none CSP and WKContentRuleList blocking all external URLs while stripping thinking blocks and markdown fences
- [ ] #3 VisualStagePanel renders interactive zero-dependency SVG CSS Canvas2D simulations with playback controls and Escape dismiss
<!-- AC:END -->
