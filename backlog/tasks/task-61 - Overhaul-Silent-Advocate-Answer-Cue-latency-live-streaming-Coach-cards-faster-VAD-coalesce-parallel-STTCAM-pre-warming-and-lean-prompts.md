---
id: TASK-61
title: >-
  Overhaul Silent Advocate & Answer Cue latency: live streaming Coach cards,
  faster VAD/coalesce, parallel STT+CAM++, pre-warming, and lean prompts
status: Done
assignee: []
created_date: '2026-12-13T06:50:35Z'
updated_date: '2026-12-13T07:00:42Z'
labels:
  - performance
  - advocate
  - ux
dependencies: []
priority: high
ordinal: 61000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Cut 3-6 seconds of end-to-end latency in Silent Advocate & Answer Cue across Studio Broker, T3 Pi, and T3 Maple: add stream-first keyed Coach output + AdvocateCoachStreamParser + live StreamingCoachCardView (with 1-token NOOP and full JSON backward compatibility), tighten VAD silence hang (1.10s->0.65s) and max utterance (14s->9s), cut coalesce wait (3.5s->1.2s Coach, 0.6s->0.25s Answer Cue) and cooldown (5s->2s), parallelize Whisper STT + CAM++ neural embedding via async let, pre-warm Whisper + CAM++ on startAdvocateMode, scale Whisper CPU threads dynamically, and tighten Advocate prompts & maxTokens.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AdvocateCoachStreamParser streams ACTION/SEVERITY/SUMMARY/BADGE/WHY/ASK/CLAIM live token-by-token with 1-token NOOP while AdvocateResponseParser stays 100% backward compatible with JSON
- [x] #2 AdvocateOverlayWindow renders live StreamingCoachCardView immediately as tokens arrive in Coach/Both modes
- [x] #3 VAD silence hang is 0.65s (max 9.0s), coalesce intervals are 1.2s/0.25s, visual cooldown is 2.0s, and STT + CAM++ run in parallel with pre-warming on Advocate start
- [x] #4 All unit tests, --selftest, --drive-sim, and docs pass offline with zero regressions and zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Overhauled Silent Advocate & Answer Cue latency across Studio Broker, T3 Pi, and T3 Maple: added stream-first keyed Coach format + AdvocateCoachStreamParser + live StreamingCoachCardView (with 1-token NOOP and 100% JSON backward compatibility), tightened VAD (0.65s hang / 9s max / 0.35s min speech / 0.32s min clip), cut coalesce (1.2s Coach / 0.25s Answer Cue) and cooldown (2.0s), parallelized Whisper STT + CAM++ via async let, pre-warmed both ONNX models on Advocate start, scaled Whisper CPU threads (4-8), tightened prompts & token budgets (300/240, 8 turns / 16 claims in prompt), and verified offline with swift build (0 warnings), swift test, --selftest, and --drive-sim.
<!-- SECTION:NOTES:END -->
