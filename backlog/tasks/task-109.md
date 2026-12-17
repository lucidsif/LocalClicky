---
id: task-109
title: "1-Click Runtime Deployment Mode Switcher (100% Local | 100% Maple | Hybrid)"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - ux
  - backends
  - maple
  - local
priority: high
---

## Description

Provide a first-class 1-click deployment mode (`RuntimeDeploymentMode`: `100% Local`, `100% Maple`, `Hybrid`) in `LocalBrainKit`, `ModelPreferences`, `CompanionManager`, and `CompanionPanelView` so users can cleanly switch between 100% local Studio Broker (zero Maple), 100% T3 Maple (0% Studio GPU/VRAM), and Hybrid (Studio Broker primary + instant Maple failover + System-1 fast choice) without manually hunting through 5 settings.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Pure-Swift `RuntimeDeploymentMode` (`localOnly`, `mapleOnly`, `hybrid`) defines exact backend, failover, System-1, and voice defaults plus state inference from current settings.
- [x] #2 `ModelPreferences` & `CompanionManager.applyDeploymentMode(_:)` atomically configure active backend, per-role overrides, `autoFailoverToMaple`, `systemOneBackendMode`, and refresh providers/voice/prewarm cleanly.
- [x] #3 `CompanionPanelView` shows a crisp 3-segment `100% Local | 100% Maple | Hybrid` mode picker at the top of Engine & Models.
- [x] #4 Unit tests verify all 3 presets, round-trip inference, and zero Studio load in `mapleOnly` / zero Maple failover in `localOnly`.
<!-- AC:END -->
