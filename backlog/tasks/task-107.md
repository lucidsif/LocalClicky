---
id: task-107
title: "English-First Fast ANE Voice Default with On-Demand Bengali (UI + Voice Switch)"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - voice
  - latency
  - stt
  - bengali
priority: high
---

## Description

Default `spokenLanguageMode` to `.english` so English users get streaming on-device Apple Neural Engine STT (`AppleSpeechTranscriptionProvider`) with live partial transcripts (`SpeculativeIntentRouter`) and `0 ms` post-release CPU Whisper decode wait across 100% Local, 100% Maple, and Hybrid modes, while preserving full on-demand Bengali (`বাংলা`) via either the UI language picker or voice switching (`"speak to me in Bengali"` / `"বাংলায় কথা বলো"`).

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `ModelPreferences.spokenLanguageMode` defaults to `.english`; switching to `.bengali` via voice prompt or UI immediately activates Whisper/Speech Server + Bengali VITS, and switching back to English returns to `.english` (fast ANE Apple Speech).
- [x] #2 `BuddyTranscriptionProviderFactory.makeProvider` routes `.auto` STT + `.english` mode to `AppleSpeechTranscriptionProvider` across all backends (100% Local, 100% Maple, Hybrid) while honoring explicit `.speechServer` / `.onDeviceCPU` picks and keeping `.auto` / `.bengali` on Whisper / Speech Server.
- [x] #3 `AppleSpeechTranscriptionProvider` forwards contextual keyterms (including `"Bengali"`, `"Bangla"`, active app names) to `recognitionRequest.contextualStrings` and tightens `finalTranscriptFallbackDelaySeconds` from `1.8 s` to `0.55 s`.
- [x] #4 `CompanionManager.transcribeAudioSegment` prefers on-device Apple Speech first for `.english` + `.auto` STT when authorized (accelerating Live Companion & Advocate with 0% Studio GPU / CPU Whisper load).
<!-- AC:END -->
