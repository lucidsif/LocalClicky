---
id: TASK-52
title: >-
  Replace Live Companion default shortcut Option+Command+Space with
  conflict-free Shift+Control+Space
status: Done
assignee: []
created_date: '2026-12-13T04:09:45Z'
updated_date: '2026-12-13T04:11:53Z'
labels:
  - bug
  - ux
  - shortcuts
dependencies: []
priority: high
ordinal: 52000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Option+Command+Space triggers macOS Finder 'Searching This Mac'. Remove optionCommandSpace from BuddyPushToTalkShortcut.ShortcutOption and switch Continuous Live Companion default to the newly freed Shift+Control+Space (auto-migrating any stored optionCommandSpace preference), updating tests and docs
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 optionCommandSpace removed and Live Companion defaults to shiftControlSpace with zero macOS or app shortcut conflicts
- [x] #2 Full swift build and swift test pass with updated docs
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Removed optionCommandSpace, switched Live Companion default to shiftControlSpace, verified 0 remaining references, swift build 0 errors, and 1,258/1,258 swift test passes.
<!-- SECTION:NOTES:END -->
