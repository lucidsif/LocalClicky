---
id: TASK-93
title: Build Interactive HTML Feature & Usage Atlas (docs/features.html)
status: Done
assignee: []
created_date: '2026-12-16T07:10:00Z'
updated_date: '2026-12-16T07:15:00Z'
labels:
  - docs
  - html
  - ux
dependencies: []
priority: high
ordinal: 93000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Create a 100%-offline, self-contained, WCAG 2.2 AA interactive HTML Feature & Usage Atlas at `docs/features.html` so the user can discover, search, filter, and copy every single LocalClicky capability, keyboard shortcut, voice command, HUD mode, safety guard, and self-test tool (through `TASK-92`), including an interactive "Try Saying…" route simulator and 3-backend parity matrix (`Studio Broker`, `T3 Pi`, `T3 Maple`).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 docs/features.html covers every current LocalClicky feature, shortcut, voice command, 2D/3D stage, Computer Use/Drive, Silent Advocate/Answer Cue, Bengali/English voice stack, and self-test harness
- [x] #2 Includes live search, category/backend filters, 1-click copy phrase chips, visual keyboard shortcut map, and an interactive route simulator
- [x] #3 100% offline (0 external URLs/CDNs), WCAG 2.2 AA dark/light themes using modern CSS (oklch, logical properties, focus-visible, prefers-reduced-motion), verified with html_preview (0 console errors)
<!-- AC:END -->

## Implementation Notes
- Created `docs/features.html` (`33` features across `7` categories, visual shortcut deck, interactive 13-preset route simulator, 3-backend parity table, 100% offline with 0 external URLs and modern CSS).
