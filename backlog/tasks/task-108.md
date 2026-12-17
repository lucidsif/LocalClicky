---
id: task-108
title: "Adaptive 1024px/1280px Drive Capture Resolution & Static-Screen Observation Cache"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - cua
  - latency
  - vision
  - performance
priority: high
---

## Description

Cut local VLM vision prefill latency (~2× fewer vision tokens on routine Drive turns) without sacrificing fine-UI accuracy by introducing `AdaptiveCapturePolicy` (`1024px` routine AX-backed turns, automatic `1280px` escalation on low-AX screens, retries, or pointing/detail turns) and reusing cached ANE icon detections when `FrameDiffHash` FNV-1a + AX signature confirm the screen has not changed.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Pure-Swift `AdaptiveCapturePolicy` in `LocalBrainKit` computes `1024px` for routine AX-indexed Drive steps and escalates to `1280px` (bounded by user cap) on low-AX screens (`< 3` elements), retries/unchanged steps, or detail/pointing turns.
- [x] #2 `DriveAgentRun` applies `AdaptiveCapturePolicy` per step and reuses cached visual icon detections when `(pid, bundleID, frameHash, axSignature)` match the previous observation.
- [x] #3 `CompanionPanelView` exposes `1024 px (Fast)` in the screenshot edge choices alongside `1280`, `1440`, `1600`, and `Original`.
- [x] #4 Unit tests verify routine vs escalation resolution choices and static-screen cache hit/invalidation rules.
<!-- AC:END -->
