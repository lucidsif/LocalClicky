---
id: TASK-71
title: >-
  Menu-Bar Popover Progressive Disclosure & Information Architecture Overhaul
status: Done
assignee: []
created_date: '2026-12-15T07:41:00Z'
updated_date: '2026-12-15T22:30:00Z'
labels:
  - ui-ux
  - popover
dependencies: []
priority: medium
ordinal: 71000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Eliminate scroll fatigue in the narrow 320x680 menu-bar popover (`CompanionPanelView.swift`, `MenuBarPanelManager.swift`): replace 8 flat stacked sections with a compact Quick Control header + collapsible `@AppStorage`-persisted drawers (or 3-tab switcher: `Home`, `Voice & Advocate`, `Models & Drive`), clarify `Default Engine` vs `Quick` buttons, standardize all toggle switch sizes to `.controlSize(.mini)`, widen popover slightly (344-360 pt), and add the missing `Drive` role toggle in `ModelCreatorSheet.swift`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 CompanionPanelView groups secondary settings into persisted collapsible drawers or clean 3-tab view so Drive and Models are 1 click away
- [x] #2 All switches use consistent `.controlSize(.mini)` styling and ModelCreatorSheet includes the Drive role toggle
<!-- AC:END -->

## Implementation Notes

- De-bloated `CompanionPanelView` with `@AppStorage`-persisted collapsible `DisclosureGroup` drawers (`Voice & Language`, `Silent Advocate & Answer Cue`, `Computer Use (Drive)`, `Overlay & Web`) with right-aligned live summary chips and auto-expand when active; widened popover cleanly to `348 pt`; standardized all switches to `.controlSize(.mini)`; added `Drive` role toggle to `ModelCreatorSheet`.
