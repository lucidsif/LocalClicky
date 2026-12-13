---
id: TASK-54
title: >-
  Add Silent Answer Cue (live audio-only meeting prompter) with streaming
  talking points and local Personal Facts
status: Done
assignee: []
created_date: '2026-12-13T04:34:33Z'
updated_date: '2026-12-13T04:44:35Z'
labels:
  - feature
  - voice
  - ux
  - testing
dependencies: []
priority: high
ordinal: 54000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Extend Silent Conversational Advocate with a snappy, audio-only, zero-audio-output Answer Cue (teleprompter) mode and Hybrid (Both) mode. Listens via the shared AdvocateAudioListener + Whisper pipeline, fast-tracks direct questions with zero 3.5s coalesce delay, streams crisp 2-4 bullet talking points live into the screen-share-invisible HUD card (NOOP on small talk), answers general/technical questions from model knowledge and personal questions strictly from local Personal Facts / Background Notes without fabricating missing personal details, across Studio Broker, T3 Pi, and T3 Maple in English and Bengali.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AdvocateMode (coach, answerCue, hybrid), AdvocateAction.answer, AdvocateVisualMark.answerCard, AdvocateEvaluation.answerBullets, and backward-compatible Codable AdvocateBrief.mode are implemented in LocalBrainKit
- [x] #2 AdvocateNoiseGate detects EN/BN questions cleanly and passes short questions in answerCue/hybrid modes with 0 LLM calls on backchannels/chatter
- [x] #3 AnswerCueStreamParser parses NOOP and live-streamed TITLE / bullet / SAY fields incrementally (stripping <think> blocks) and finalizes to AdvocateEvaluation(.answer)
- [x] #4 AdvocatePromptBuilder builds 0-image EN/BN Answer Cue prompts injecting local Personal Facts with strict anti-hallucination guard for missing personal info
- [x] #5 AdvocateOverlayWindow streams live Answer Cue cards smoothly with hand-drawn spark glyph + mode switcher pill, and CompanionPanelView exposes Mode + local Personal Facts
- [x] #6 Full offline build, swift test, --selftest, --drive-sim, self-guide, and docs pass with zero regressions and zero Studio Broker calls
- [x] #7 AnswerCueMove supports tactical conversational moves (ANSWER, STAY_SILENT, PAUSE, SLOW_DOWN, ASK_BACK, REFRAME) streamed live with color-coded HUD badges
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented Silent Answer Cue (audio-only live meeting prompter) and Hybrid (Both) modes directly on top of the shared Silent Advocate pipeline: AdvocateMode (coach/answerCue/hybrid), AnswerCueMove tactical moves (ANSWER, STAY_SILENT, PAUSE, SLOW_DOWN, ASK_BACK, REFRAME), AdvocateNoiseGate.looksLikeQuestion (EN+BN), zero-3.5s-wait 0.6s fast path with live token-by-token AnswerCueStreamParser/StreamingAnswerCue streaming into color-coded screen-share-invisible (sharingType=.none) HUD cards with 1-click inline mode switching, local UserDefaults Personal Facts with strict anti-hallucination grounding, self-guide & docs updated, and verified offline (1,275/1,275 tests, --selftest, --drive-sim, 0 Studio Broker calls).
<!-- SECTION:NOTES:END -->
