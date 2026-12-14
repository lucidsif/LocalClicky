---
id: TASK-64
title: >-
  Add dual text + voice chat input composer inside the top-center Chat History
  notch HUD
status: Done
assignee: []
created_date: '2026-12-14T01:53:47Z'
updated_date: '2026-12-14T02:06:01Z'
labels:
  - feature
  - ux
  - parity
dependencies: []
priority: high
ordinal: 64000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Allow typing text messages directly into the top-center Chat History notch drawer in addition to voice, sharing the exact unified CompanionManager routing pipeline (Chat, Screen/OCR, Safari/Browser Page Q&A, Pointing/Clicking, 2D Sketch, 3D Visual Stage, Web Lookup, Computer Use/Drive, Drafts, Bengali/English, Self-Introspection) across Studio Broker, T3 Pi, and T3 Maple. Keep hover non-activating while allowing click-to-type via becomesKeyOnlyIfNeeded=true, prevent auto-collapse while typing/focused/streaming, include a silent-by-default Speak Aloud toggle for typed replies (ModelPreferences.speakTextChatReplies), a Mic button, and a Send/Stop button.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 ChatHistoryEntry records ChatInputSource (.voice, .text, .liveCompanion) and ChatHistoryStore.normalizeTypedInput sanitizes typed input cleanly
- [x] #2 ChatHistoryNotchWindow includes a sleek bottom composer bar with TextField, Mic button, Speak-Aloud toggle, and Send/Stop button, supporting click-to-type without stealing focus on hover and preventing auto-collapse while typing or streaming
- [x] #3 CompanionManager.sendTypedChatMessage routes typed messages through the full unified pipeline with silent-by-default (or speak-aloud) replies across Studio Broker, T3 Pi, and T3 Maple
- [x] #4 All unit tests, --selftest, --drive-sim, and docs pass offline with zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Added dual text + voice chat input composer inside the top-center Chat History notch HUD: ChatInputSource (.voice/.text/.liveCompanion) with legacy Codable fallback and ChatHistoryStore.normalizeTypedInput in LocalBrainKit, focus-safe ChatHistoryNotchPanel (canBecomeKey=true, becomesKeyOnlyIfNeeded=true, canBecomeMain=false, .nonactivatingPanel, sharingType=.none), bottom composer bar (Mic button, TextField with Return submit / Escape blur, silent-by-default Speak Aloud toggle persisted in ModelPreferences.speakTextChatReplies, Send/Stop button), smart auto-collapse suppression while pinned/focused/draft/streaming, unified CompanionManager.sendTypedChatMessage pipeline across Studio Broker / T3 Pi / T3 Maple, LocalClickySelfGuide + all 4 docs synced, and verified offline with 1,323/1,323 tests, --selftest, and --drive-sim.
<!-- SECTION:NOTES:END -->
