---
id: TASK-58
title: >-
  Add persistent User Voice Enrollment / Training setup + fix 'email <address>'
  routing and Piper TTS email/long-chunk blabber
status: Done
assignee: []
created_date: '2026-12-13T05:12:16Z'
updated_date: '2026-12-13T05:18:48Z'
labels:
  - feature
  - bug
  - voice
  - email
  - testing
dependencies: []
priority: high
ordinal: 58000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Three coordinated upgrades: (1) Persistent on-device User Voice Enrollment / Training setup (capture a short 3-phrase / ~5s voice calibration in the panel, merge into a multi-sample SpeakerVoiceProfile persisted locally in UserDefaults so Silent Advocate & Answer Cue recognize You from second zero even if the counterparty speaks first, with 1-click Retrain and Clear); (2) Fix EmailDraftPlanner so natural 'hey, email <address/name> ...' and 'send an email to <address/name> ...' route cleanly into .draftEmail (opening Gmail/Fastmail draft while strictly preserving SendGuard never-auto-send); (3) Harden SpokenTextSanitizer & PiperSpeechSynthesisClient so email addresses (bob@example.com -> 'bob at example dot com'), domains, mixed-script ratios, shorter 150-char chunks, and tighter Piper VITS noise_scale_w prevent second-half TTS blabber.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SpeakerVoiceProfile supports Codable + multi-sample merge(_:) and ModelPreferences persists enrolledUserVoiceprint locally with Enroll/Retrain/Clear UI in CompanionPanelView
- [x] #2 SpeakerVoiceTracker pre-loads the enrolled user voiceprint on start so a counterparty speaking first is immediately classified as [Counterparty]
- [x] #3 EmailDraftPlanner accepts natural 'email <address/name> ...' and 'send an email to <address/name> ...' (preserving bare 'email' -> nil and SendGuard never-auto-send)
- [x] #4 SpokenTextSanitizer speaks email addresses cleanly ('at' / 'dot'), caps Piper chunks at 150 chars, and PiperSpeechSynthesisClient uses tighter stochastic variance to eliminate second-half blabber
- [x] #5 Full offline build, swift test, --selftest, --drive-sim, and docs pass with zero regressions and zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented persistent 3-phrase local User Voice Enrollment (EnrolledUserVoiceprint + SpeakerVoiceProfile.merge + ModelPreferences + CompanionPanelView training card + HUD My Voice Trained indicator), fixed natural 'email <address/name>' and 'send an email to ...' routing in EmailDraftPlanner while preserving SendGuard, and hardened SpokenTextSanitizer (email/domain expansion, 150-char chunks, >=25% Bengali speech-language guard) + PiperSpeechSynthesisClient (0.45/0.45 variance + collapsed-clip guard). Verified offline: 1,291/1,291 tests, --selftest, --drive-sim.
<!-- SECTION:NOTES:END -->
