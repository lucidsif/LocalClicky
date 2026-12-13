---
id: TASK-63
title: Build Hey Clicky-style slim top-center hover-dropdown Chat History notch HUD
status: Done
assignee: []
created_date: '2026-12-13T18:22:24Z'
updated_date: '2026-12-13T18:34:12Z'
labels:
  - feature
  - ux
dependencies: []
priority: high
ordinal: 63000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add a pure ChatHistoryStore in LocalBrainKit and a sleek, slim, non-activating top-center flush dark-glass notch HUD (ChatHistoryNotchWindow) positioned directly below the macOS menu bar / notch that expands smoothly on hover into a scrollable Chat History dropdown showing what the user said, LocalClicky's live-streaming and completed replies, engine/route/latency badges, per-message Copy, Copy All, Pin, and Clear controls, toggleable in the menu-bar panel.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 ChatHistoryEntry and ChatHistoryStore in LocalBrainKit track up to 50 rich display turns with live streaming updates, clean spoken-text sanitization, clipboard export, and 10-turn prompt context slicing
- [x] #2 ChatHistoryNotchWindow renders a slim flush top-center pill that smoothly expands on hover (with open intent and close grace delay) into a non-activating, screen-share-invisible Chat History dropdown with Pin, Copy, Copy All, and Clear
- [x] #3 CompanionManager streams live replies and records completed exchanges from Talk, Live Companion, Page, Web, Show Text, Sketch, Visual Stage, Drive, and Drafts into the notch HUD
- [x] #4 ModelPreferences and CompanionPanelView include a toggle for the top-center chat history notch (default on), and LocalClickySelfGuide + docs are synced
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Built ChatHistoryEntry/ChatHistoryStore in LocalBrainKit (50 display turns, live streaming sanitization, 10-turn prompt context slice, clipboard export) and Hey Clicky-style flush top-center hover-dropdown ChatHistoryNotchWindow (176x24pt pill -> 468pt scrollable dark-glass drawer, 70ms open / 340ms grace close, non-activating, sharingType=.none, multi-monitor anchored, Pin/Copy/Copy All/Clear, toggleable via ModelPreferences.showChatHistoryNotch, default on), wired live streaming + all routes in CompanionManager, updated LocalClickySelfGuide and all docs.
<!-- SECTION:NOTES:END -->
