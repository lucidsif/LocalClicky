---
id: TASK-57
title: >-
  Add ScreenCaptureKit system-audio hardware diarization (Mic=You vs
  System=Them) for Zoom/Meet/Teams calls in Silent Advocate & Answer Cue
status: To Do
assignee: []
created_date: '2026-12-13T05:12:15Z'
labels:
  - feature
  - voice
  - audio
  - advocate
dependencies: []
priority: medium
ordinal: 57000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Optional Phase 2 speaker-identification upgrade for video/phone calls (Zoom, Meet, Teams, FaceTime, headphones): capture system audio alongside the microphone via macOS ScreenCaptureKit so Mic is hardware-guaranteed to be [You] and System Audio is hardware-guaranteed to be [Counterparty] with zero acoustic overlap or speaker ambiguity.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Optional ScreenCaptureKit system-audio stream toggle in Silent Advocate & Answer Cue settings
- [ ] #2 Hardware channel routing tags Mic segments as [You] and System Audio segments as [Counterparty] cleanly
- [ ] #3 Graceful fallback to on-device acoustic SpeakerVoiceTracker when Screen Recording / system audio is unavailable or for in-person conversations
<!-- AC:END -->
