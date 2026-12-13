---
id: TASK-51
title: >-
  Unify Computer Use / Drive directly into Talk/Dictation and Live Companion
  (remove separate Drive shortcut)
status: Done
assignee: []
created_date: '2026-12-13T03:52:10Z'
updated_date: '2026-12-13T04:01:20Z'
labels:
  - ux
  - computer-use
  - refactor
dependencies: []
priority: high
ordinal: 51000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Remove separate Shift+Control+Space Drive keyboard shortcut so Computer Use runs naturally from Talk/Dictation (Hold or Tap-Toggle) and Continuous Live Companion on spoken action phrases ('do this for me', 'do that for me', 'go ahead and ...', 'fill out ...', 'type ... into ...', 'open X and click Y'), update LocalClickySelfGuide and CompanionPanelView, and add regression tests
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 ComputerUseIntent triggers cleanly on natural action phrases ('do this for me', 'go ahead and ...', 'fill out ...', 'type ... into ...') without hijacking questions, drafts, or single-shot clicks
- [x] #2 Separate Drive shortcut removed cleanly from GlobalPushToTalkShortcutMonitor, VoiceSessionController, ModelPreferences, CompanionManager, DriveAgentRun, and CompanionPanelView
- [x] #3 LocalClickySelfGuide and docs reflect the 3 unified shortcuts and all offline regression tests pass
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Removed separate Drive shortcut, expanded natural Computer Use triggers in ComputerUseIntent, synced Drive follow-ups and echo gating into Talk and Live Companion, updated LocalClickySelfGuide and docs; full offline regression suite passed.
<!-- SECTION:NOTES:END -->
