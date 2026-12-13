---
id: TASK-50
title: >-
  Add hands-free Tap-to-Toggle dictation mode and Continuous Conversational +
  Screen-Watching (Live Companion) mode
status: Done
assignee: []
created_date: '2026-12-13T03:30:20Z'
updated_date: '2026-12-13T03:48:40Z'
labels:
  - feature
  - voice
  - ux
  - parity
dependencies: []
priority: high
ordinal: 50000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add DictationTriggerMode (hold vs tapToToggle so pressing Ctrl+Option once starts speaking and pressing again stops without holding), plus Continuous Conversational + Screen-Watching Live Companion mode (Option+Command+Space toggle) reusing AdvocateAudioListener VAD, shared Whisper/SpeechServer STT, AdvocateNoiseGate, echo gating during TTS playback, and live screen/browser-page context across Studio Broker, T3 Pi, and T3 Maple
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Pure LiveCompanion core (DictationTriggerMode, echo-gate policy, screen-watching turn context, noise gating) passes unit tests and CrossBackendParityTests Section 28
- [x] #2 Tap-to-Toggle dictation lets users press the talk shortcut once to start and press again to stop without holding
- [x] #3 Live Companion continuous conversational + screen-watching mode works hands-free with echo gating, floating live HUD, and full 3-backend parity (including Maple 0% Studio CPU default)
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified: LiveCompanionTests, LocalClickySelfGuideTests, and CrossBackendParityTests Section 28 passed; zero regressions across full offline suite.
<!-- SECTION:NOTES:END -->
