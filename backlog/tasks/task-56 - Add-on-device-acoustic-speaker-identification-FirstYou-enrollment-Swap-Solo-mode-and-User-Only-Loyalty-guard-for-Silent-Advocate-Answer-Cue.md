---
id: TASK-56
title: >-
  Add on-device acoustic speaker identification (First=You enrollment, Swap,
  Solo mode) and User-Only Loyalty guard for Silent Advocate & Answer Cue
status: Done
assignee: []
created_date: '2026-12-13T05:03:24Z'
updated_date: '2026-12-13T05:09:23Z'
labels:
  - feature
  - voice
  - ux
  - testing
dependencies: []
priority: high
ordinal: 56000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Prevent Silent Advocate and Answer Cue from ever advocating for the counterparty or evaluating the user's own speech as the counterparty. Add a zero-dependency on-device acoustic voiceprint matcher (12-band log-mel vocal timbre + autocorrelation pitch F0, <2ms CPU) that enrolls the first speaker as You (Auto: 1st = You), classifies subsequent utterances as You / Counterparty / Unknown, skips redundant LLM calls on You's turns while logging [You] into rollingTurns for context, enforces a strict User-Only Loyalty Rule in Coach and Answer Cue prompts, and exposes a 1-click Swap You/Them button and Auto vs All=Them toggle in the floating HUD pill and panel.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SpeakerRole, SpeakerAttributionMode, SpeakerVoiceProfile (12-band vocal timbre + F0 pitch DSP), and SpeakerVoiceTracker (Auto first-is-user enrollment, EMA updates, Swap, AlwaysCounterparty) are implemented in LocalBrainKit
- [x] #2 AdvocateTranscriptTurn carries SpeakerRole and AdvocatePromptBuilder formats [You] vs [Counterparty] labels with an explicit User-Only Loyalty Rule in both Coach and Answer Cue prompts (EN and BN)
- [x] #3 CompanionManager classifies each AdvocateAudioSegment acoustically, logs [You] into rollingTurns with 0 LLM calls, evaluates [Counterparty]/[Unknown], and supports 1-click Swap You/Them (re-evaluating the swapped last turn) and Auto vs All=Them toggle
- [x] #4 AdvocateOverlayWindow and CompanionPanelView display speaker status, Swap You/Them action, and Speaker ID mode toggle cleanly
- [x] #5 All unit tests (including synthetic multi-speaker DSP separation tests), --selftest, --drive-sim, and docs pass with zero regressions and zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented zero-dependency on-device acoustic speaker identification (SpeakerVoiceTracker / SpeakerVoiceProfile: 12-band Goertzel formant timbre + normalized autocorrelation F0 pitch, <2ms CPU, language-agnostic EN+BN) with Auto (1st = You) enrollment, 0-LLM-call [You] turn logging into rollingTurns, [Counterparty] / [Speaker (unverified)] labeling, User-Only Loyalty Rule across Coach and Answer Cue prompts, 1-click Swap You/Them (flipping voiceprints + recorded turn labels + immediate evaluation of any just-skipped first utterance), and All = Them (Solo test) toggle in both AdvocateOverlayWindow and CompanionPanelView. Synced docs and verified offline (1,285/1,285 tests, --selftest, --drive-sim, 0 Studio Broker calls).
<!-- SECTION:NOTES:END -->
