---
id: TASK-73
title: >-
  Global Text Chat Notch Shortcut, Advocate Accessibility Polish & Multi-Monitor
  Floating HUD Coordinator
status: In Progress
assignee: []
created_date: '2026-12-15T07:41:00Z'
updated_date: '2026-12-15T22:43:00Z'
labels:
  - ui-ux
  - accessibility
  - multi-monitor
dependencies: []
priority: medium
ordinal: 73000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Improve keyboard-first accessibility and multi-monitor resilience across all floating HUDs:
1. Add an optional configurable global keyboard shortcut to expand & focus `ChatHistoryNotchWindow`'s text composer from any app.
2. In `AdvocateOverlayWindow`, add 1-click Copy + `.textSelection(.enabled)` on `AdvocateCalloutCardView`, dismiss `×` on live streaming cards, subtle overflow scroll indicator, `reduceMotion`-gated transitions, and VoiceOver `announcementRequested` for high-severity flags.
3. Add `didChangeScreenParametersNotification` re-clamping to `AdvocateOverlayWindowController` and `LiveCompanionOverlayWindowController`, resolve active cursor screen in `DraftRunPanel` and `AgentRunPanel`, and coordinate occupied top-right rects across concurrent HUDs (`LiveCompanion`, `Advocate`, `DriveRunPanel`) so they stack cleanly instead of overlapping.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Global shortcut opens and focuses ChatHistoryNotchWindow composer and Advocate cards support copy/selection/dismiss/reduceMotion/VoiceOver announcements
- [ ] #2 All floating HUDs react to display hot-plug changes, follow active screen, and avoid overlapping top-right collisions
<!-- AC:END -->
