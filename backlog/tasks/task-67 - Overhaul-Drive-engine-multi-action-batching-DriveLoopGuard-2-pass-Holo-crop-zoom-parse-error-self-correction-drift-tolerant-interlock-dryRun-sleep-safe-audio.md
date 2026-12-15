---
id: TASK-67
title: >-
  Overhaul Drive engine: multi-action batching, DriveLoopGuard, 2-pass Holo
  crop-zoom, parse-error self-correction, drift-tolerant interlock, dryRun &
  sleep-safe audio
status: In Progress
assignee: []
created_date: '2026-12-15T07:04:45Z'
updated_date: '2026-12-15T07:12:00Z'
labels:
  - performance
  - computer-use
  - reliability
dependencies: []
priority: high
ordinal: 67000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Upgrade AgentLoop, ActionAdapter, ComputerUsePrompts, DriveAgentRun, and CompanionManager with: safe multi-action batching (up to 6 actions/turn with per-step RiskGate/SendGuard/targetUnchanged/interlock checks), DriveLoopGuard (clock-masked/ref-stripped signatures, stuck/3-cycle/empty-scroll detection), specific ParseError feedback + historySteps=6, conditional 2-pass CropZoomGeometry localization (32px stride for Holo/Qwen3.5) when AX hit/snap misses, drift-tolerant InputInterlock presets, global Drive dryRun toggle, and NSWorkspace.willSleepNotification audio teardown.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 ActionAdapter.parseBatch + AgentLoop execute 1-6 batched actions per turn while preserving strict per-action RiskGate, SendGuard, and takeover checks
- [ ] #2 DriveLoopGuard detects stuck actions, 3-cycle circling, and empty scroll boundaries with clock/ref-masked signatures
- [ ] #3 CropZoomGeometry + DriveAgentRun/CompanionManager perform conditional 2-pass crop-zoom when AX snap/hit misses
- [ ] #4 Drift-tolerant InputInterlock presets, Drive dryRun toggle, and sleep-safe audio teardown are wired and tested
<!-- AC:END -->
