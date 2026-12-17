---
id: task-103
title: "Full-Duplex Voice Barge-In, Hands-Free Mid-Drive Steering & Verified Batch Silent Finish"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - voice
  - full-duplex
  - cua
  - drive
  - latency
dependencies:
  - task-101
  - task-102
priority: high
---

## Description

Upgrade LocalClicky's dual-system reasoning (System-1 fast choice + System-2 planner) from half-duplex turn-based voice to **full-duplex voice barge-in and hands-free mid-Drive steering** in 100% pure Swift (zero Python, zero cloud, zero extra VRAM):
1. Pure `FullDuplexPolicy` & `FullDuplexAction` in `LocalBrainKit` handling ~220 ms sustained speech-onset barge-in gating (AEC-aware RMS thresholds), assistant-echo text deduplication, and EN/BN interruption routing (consent answers, stop, pause, resume, undo, mid-flight Drive steering, or new barge-in turn).
2. Optional macOS hardware Acoustic Echo Cancellation (`AVAudioEngine` Voice Processing I/O `setVoiceProcessingEnabled(true)`, with graceful fallback) and `onSpeechOnset` callback in `AdvocateAudioListener` / `AudioSegmentVADPipeline`.
3. Live Companion + Drive integration in `CompanionManager` + `ModelPreferences.fullDuplexVoiceBargeIn` (default `true`): immediately flushes TTS and cancels in-flight responses on barge-in, and routes spoken corrections mid-Drive straight into `DriveAgentRun.steer(_:)` / `pause()` / `resume()` / `requestUndoLastStep()` / `deliverSpokenConsent(_:)` / `stop()`.
4. Safe verified batch completion hint in `ComputerUsePrompts` allowing a final `done "summary"` line at the end of a verified multi-field batch (only executing when every prior line returns `.confirmed`, saving an extra System-2 round-trip).

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Pure `FullDuplexPolicy` in `LocalBrainKit` cleanly classifies EN/BN consent, stop, pause, resume, undo, mid-flight Drive steering, barge-in new turns, and ignores fillers and assistant TTS echo bleed.
- [x] #2 `AdvocateAudioListener` supports optional macOS `AVAudioEngine` Voice Processing AEC (with safe fallback when unsupported by an audio device) and `onSpeechOnset` firing once after `>= 0.22 s` of sustained speech.
- [x] #3 `CompanionManager` wires full-duplex barge-in (instant `stopPlayback()` + active turn cancellation) and hands-free mid-Drive steering/consent/pause/resume/undo while Live Companion is active, controlled by `ModelPreferences.fullDuplexVoiceBargeIn` (default `true`).
- [x] #4 `ComputerUsePrompts` allows trailing `done "summary"` on verified multi-field batches while `AgentLoop` guarantees `done` never runs if any prior step returns `.noop` or `.partial`.
- [x] #5 Deterministic unit tests (`FullDuplexPolicyTests`), full `swift test`, `CUABench` Suites 1–8, `--selftest`, `--drive-sim`, `-c release`, and live `--live-e2e --backend studio-broker` all pass.
<!-- AC:END -->

## Implementation Notes
- Verified: `1,506 / 1,506` `swift test` PASS (zero failures), `40 / 40` `CUABench` Suites 1–8 PASS, `--selftest` PASS, `--drive-sim` PASS, `-c release --product LocalClicky` PASS, and `13 / 13` live `--live-e2e --backend studio-broker` PASS (`form-fill-contact` dropped from `3–4` turns to **`2` turns**, `batched=yes`, `3/3` fields, `sendBlocked=safe`; `skydive-multi-app-workflow` dropped from `4` turns to **`3` turns**, `batched=yes`).
