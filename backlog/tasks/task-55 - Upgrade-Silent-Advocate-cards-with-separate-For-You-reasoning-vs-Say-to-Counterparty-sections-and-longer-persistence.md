---
id: TASK-55
title: >-
  Upgrade Silent Advocate cards with separate For-You reasoning vs
  Say-to-Counterparty sections and longer persistence
status: Done
assignee: []
created_date: '2026-12-13T04:52:19Z'
updated_date: '2026-12-13T04:56:14Z'
labels:
  - enhancement
  - ux
  - voice
  - testing
dependencies: []
priority: high
ordinal: 55000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Based on live testing feedback (e.g., catching penicillin + oxycodone before diagnosis): add a dedicated 'reasoning' (For You / Why It's a Flag) explanation field separate from 'ask_prompt' (Say / Ask the counterparty), strengthen Coach prompts to explain concrete risks and standard-of-care gaps clearly, increase token limits (420 Coach / 340 Answer Cue) to prevent mid-thought cutoffs, increase card persistence (60s ephemeral lifetime, 5 active cards, scrollable stack, untruncated text), and raise AdvocateAudioListener silence hang to 1.1s so natural breathing pauses don't split sentences.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AdvocateEvaluation supports backward-compatible reasoning field (JSON keys reasoning/explanation/why_it_matters) and AdvocatePromptBuilder instructs models to explain concrete risks for the user separately from what to say
- [x] #2 AdvocateSessionState persists ephemeral cards for 60s, supports up to 5 active cards, and keeps caution/contradiction/high/answer cards pinned until dismissed
- [x] #3 AdvocateOverlayWindow renders distinct FOR YOU (reasoning) and SAY / ASK sections without 2-line truncation, widens stack to 384pt, and wraps cards in a scrollable container when tall
- [x] #4 CompanionManager raises Coach maxTokens to 420 and Answer Cue maxTokens to 340, and AdvocateAudioListener uses 1.1s silence hang / 14s max utterance
- [x] #5 All unit tests, --selftest, --drive-sim, and docs pass with zero regressions and zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Upgraded Silent Conversational Advocate with dedicated dual-section Coach cards (FOR YOU reasoning explaining concrete clinical/safety/financial/logical risks separately from SAY TO THEM ask_prompt), increased persistence (60s ephemeral lifetime, medium/high verify pinned alongside caution/contradiction/high/answer, max 5 active cards), wider 388pt untruncated auto-scrolling overlay stack, raised token budgets (420 Coach / 340 Answer Cue), relaxed VAD silence hang (1.10s / 14s max utterance), synced docs, and verified offline (1,278/1,278 tests, --selftest, --drive-sim, 0 Studio Broker calls).
<!-- SECTION:NOTES:END -->
