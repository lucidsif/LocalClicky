---
id: TASK-70
title: >-
  UI/UX Quick Wins: Screen-share invisibility parity, unmistakable Dry-run
  badges, Drive consent card polish, CUA badges & Chat Notch ergonomics
status: Done
assignee: []
created_date: '2026-12-15T07:41:00Z'
updated_date: '2026-12-15T22:30:00Z'
labels:
  - ui-ux
  - security
  - computer-use
dependencies: []
priority: high
ordinal: 70000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Land the highest-leverage UI/UX quick wins identified in the UI/UX audit:
1. Close screen-share invisibility leaks (`sharingType = .none`) on `MenuBarPanelManager` (`KeyablePanel`) and `CompanionResponseOverlay`, unify dark-glass HUD palette tokens in `DesignSystem.swift`, and lift `DS.Colors.textTertiary` to WCAG AA >= 4.5:1 contrast.
2. Make `Drive` dry-run mode unmistakable: amber `DRY-RUN · NO CLICKS` badge in `DriveCardView`, `CompanionPanelView.unifiedStatusHealthBar`, `drivingStatusRow`, dashed/amber ring on `GhostPointerWindow`, deduplicate `talkKey == driveKey` in `DriveNarration.stopNote`, and upgrade `DriveCardView` consent cards (`Yes (Return)` / `No (Esc)` + live timeout countdown bar).
3. Surface new CUA capabilities directly in the UI: `Grounder` / `Holo` badge in Pointing & Drive pickers, 1-line `App Skills` row (`10 built-in · N custom` + `Open Folder`) in `driveModeSection`, and emerald `Fast-path · 0 LLM` badge for `.desktopCommand` turns in `ChatHistoryNotchWindow`.
4. Chat History Notch ergonomics: 2-tap Clear confirmation (or 4s Undo), multiline vertical composer (`1...4` lines), restore previously frontmost app on `Escape`, `.pointerCursor()` on all notch controls, and hover discoverability on the collapsed pill.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 MenuBarPanelManager and CompanionResponseOverlay default to `sharingType = .none` and DesignSystem lifts textTertiary to >= 4.5:1
- [x] #2 Drive dry-run displays unmistakable amber badge across HUD/panel/ghost pointer, stop-note deduplicates identical shortcuts, and consent cards show key hints + live countdown
- [x] #3 Popover badges dedicated grounding models (Holo-3.1), shows App Skills count + Open Folder, and Chat Notch badges zero-LLM desktop commands
- [x] #4 Chat History Notch has 2-tap Clear safety, multiline composer (1..4 lines), Escape frontmost-app restore, and pointer hover cursors
<!-- AC:END -->

## Implementation Notes

- Closed screen-share leaks (`sharingType = .none` on `MenuBarPanelManager` & `CompanionResponseOverlay`), lifted `DS.Colors.textTertiary` to `#8C9590`, unified `DS.Colors.hud*` tokens.
- Added amber `DRY-RUN` badges across popover, Drive HUD, and dashed amber `GhostPointerWindow`; deduplicated `DriveNarration.stopNote`; upgraded Drive consent cards with `"Yes (Return)"` / `"No (Esc)"` + live `TimelineView` countdown bar.
- Badged `· Grounder` models, added 1-line `App Skills` row (`Open Folder`), emerald `⚡ Local · 0 LLM` badge in Chat Notch, 2-tap `Clear?`, multiline composer (`1...4`), Escape frontmost-app restore, and `.pointerCursor()`. Verified `1,372/1,372` tests PASS.
