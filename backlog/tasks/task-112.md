---
id: task-112
title: "Dual-System Foreground/Background Voice & Chat UX (Concurrently Chat While Drive Acts + Interruption Re-Ground)"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - cua
  - full-duplex
  - dual-system
  - ux
  - voice
priority: high
---

## Description

Implement a true dual-system foreground/background architecture (inspired by Doppio & Qwen-Live-Harness, 100% local + Maple + Hybrid) so the user can keep conversing, checking status, or steering in the foreground while a multi-step Drive run executes asynchronously in the background:

1. Pure-Swift `DualSystemDispatcher` & `BackgroundTaskSnapshot` in `LocalBrainKit` classifying mid-Drive spoken/typed input into `.stopBackground`, `.statusCheck` (`0`-LLM instant reply), `.steerBackground(instruction:requiresFreshReGround:)`, or `.foregroundConversation(query:)` (concurrent chat without interrupting Drive).
2. Upgrade `DriveAgentRun.steer(...)` to immediately invalidate `lastStaticScreenKey` / `cachedStaticVisualFused` and escalate the next observation to `1280px` detail (`re-ground`) so mid-task corrections never act on stale refs, and expose `liveStatusSnapshot()`.
3. Wire `CompanionManager` so spoken (Live Companion / push-to-talk) or typed (Chat Notch) turns during an active Drive run dispatch cleanly across all 4 dispositions — running standalone foreground questions concurrently on the Chat backend without cancelling Drive.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `DualSystemDispatcher` deterministically separates `.stopBackground`, `.statusCheck`, `.steerBackground(requiresFreshReGround: true)`, and `.foregroundConversation` across EN and Bengali phrases.
- [x] #2 `BackgroundTaskSnapshot.spokenStatusLine` formats concise, accurate `0`-LLM status updates from live Drive progress.
- [x] #3 `DriveAgentRun.steer` invalidates static-screen cache and triggers fresh `1280px` detail observation on the next step.
- [x] #4 `CompanionManager` executes `.foregroundConversation` concurrently on a dedicated non-Drive task while `DriveAgentRun` continues undisturbed, and handles `.statusCheck` at `0` LLM calls.
- [x] #5 Unit tests cover all 4 dispositions, re-ground invalidation, status formatting, and zero regression across `swift test`, `CUABench`, and live Studio Broker E2E.
<!-- AC:END -->
