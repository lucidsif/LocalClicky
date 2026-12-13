---
id: TASK-60
title: >-
  Add multi-member Our Side voice profiles (You + Wife / Allies) for dual-world
  Silent Advocate diarization
status: Done
assignee: []
created_date: '2026-12-13T06:50:35Z'
updated_date: '2026-12-13T07:00:42Z'
labels:
  - feature
  - voice
  - advocate
dependencies: []
priority: high
ordinal: 60000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Allow enrolling multiple Our-Side ally voices (e.g. Me + Wife/Partner, up to 6 allies) using the 3-phrase neural CAM++ + DSP voice training flow, persisted in UserDefaults with automatic migration from legacy single enrolledUserVoiceprint. Recognize any enrolled ally on the mic as Our Side ([You] / [Our Side · Wife]) with 0 LLM calls in both in-person rooms and Zoom/Meet calls, while clustering external agents as [Counterparty]. Update AdvocatePromptBuilder Loyalty Rule to protect [You] and all [Our Side · ...] allies.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 EnrolledAllyVoiceprint + multi-ally SpeakerVoiceTracker match any enrolled ally (Me, Wife, etc.) as .user with matchedAllyName in both room and call modes while clustering un-enrolled speakers as Counterparty
- [x] #2 Backward-compatible migration from ModelPreferences.enrolledUserVoiceprint into enrolledAllyVoiceprints preserves existing trained voice
- [x] #3 CompanionPanelView displays Our Side Voices list with 1-click Train My Voice, + Train Wife / Partner, custom name, Retrain, and Remove
- [x] #4 AdvocatePromptBuilder protects [You] and [Our Side · <Name>] allies in both Coach and Answer Cue prompts
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented EnrolledAllyVoiceprint and multi-ally SpeakerVoiceTracker (up to 6 Our-Side voices, auto-migrating legacy enrolledUserVoiceprint as Me), added Our Side Voices (You + Wife / Allies) UI in CompanionPanelView with 1-click + Train Wife and custom ally names, multi-voice HUD status pills, 0-LLM-call context logging for all Our-Side voices in both rooms and Zoom/Meet calls, Our-Side Loyalty Rule in AdvocatePromptBuilder, unit tests, and docs.
<!-- SECTION:NOTES:END -->
