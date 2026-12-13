---
id: TASK-47
title: >-
  Build silent real-time Conversational Advocate mode with toggle hotkey, VAD
  listener, claims ledger, and hand-drawn visual coaching overlay
status: Done
assignee: []
created_date: '2026-12-13T02:31:45Z'
updated_date: '2026-12-13T02:52:17Z'
labels:
  - feature
  - advocate
  - overlay
dependencies: []
priority: high
ordinal: 47000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Implement pure ConversationalAdvocate core in LocalBrainKit (AdvocateBrief, EN/BN noise gate, 12-turn rolling window, 24-fact claims ledger, locked JSON contract, 5s cooldown with high-severity bypass), continuous VAD AdvocateAudioListener, universal start/stop toggle keyboard shortcut, silent Rough-style hand-drawn AdvocateOverlayWindow (checks, red warning boxes, wavy underlines, Pause & ask callouts, zero TTS output), and pre-brief UI in CompanionPanelView across Studio Broker, T3 Pi, and T3 Maple
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Pure ConversationalAdvocate core passes unit tests covering EN/BN noise gate, claims ledger contradictions, Ayurvedic leech-therapy caution and rare-case update, cooldown, and 3-backend prompt parity
- [x] #2 Universal start/stop toggle shortcut starts and stops silent continuous Advocate listening without interfering with push-to-talk or Drive shortcuts
- [x] #3 AdvocateOverlayWindow renders silent hand-drawn visual marks and Pause & ask callouts with zero audio output and pre-brief goal setup in CompanionPanelView
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented ConversationalAdvocate core, AdvocateAudioListener VAD, AdvocateOverlayWindow silent hand-drawn HUD (sharingType = .none), option+shift+space toggle shortcut, and panel pre-brief UI across Studio Broker, T3 Pi, and T3 Maple.
<!-- SECTION:NOTES:END -->
