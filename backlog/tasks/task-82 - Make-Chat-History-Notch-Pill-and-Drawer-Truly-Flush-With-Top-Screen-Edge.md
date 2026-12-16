---
id: TASK-82
title: Make Chat History Notch Pill & Drawer Truly Flush With Top Screen Edge
status: Done
assignee: []
created_date: '2026-12-16T02:27:00Z'
updated_date: '2026-12-16T02:30:00Z'
labels:
  - ui
  - overlay
  - notch
dependencies: []
priority: high
ordinal: 82000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix `ChatHistoryNotchWindow.swift` so the top-center Chat History Notch pill and expanded drawer sit dead-flush (`0 pt` gap) against the physical top edge of the active screen (instead of floating below the macOS menu bar with a top border seam and `4 pt` collapsed height mismatch).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 ChatHistoryNotchPanel overrides constrainFrameRect to return frameRect unchanged and sits above the menu bar layer
- [x] #2 computedPanelFrame anchors y = round(screen.frame.maxY - height) with collapsedWindowHeight matching collapsedHeight (24 pt) and zero SwiftUI top safe-area inset
- [x] #3 Top border stroke is omitted/clipped on y = 0 so the pill and drawer meet the top edge cleanly with zero hairline seam
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate in `Sources/LocalClicky/Overlay/ChatHistoryNotchWindow.swift`: raised panel level to `.mainMenuWindow + 3`, overrode `constrainFrameRect`, set `collapsedWindowHeight = ChatHistoryNotchView.collapsedHeight` (`24`), cleared `hosting.safeAreaRegions = []` + `.ignoresSafeArea(.all)`, anchored `computedPanelFrame` to `screen.frame.maxY`, and clipped out the top `y = 0` border seam in `notchBackground(...)`.
