---
id: TASK-62
title: >-
  Ensure cross-harness consistency and optimize Pi/Maple/Studio performance
  (pre-warming, RPC caching, probe caching)
status: Done
assignee: []
created_date: '2026-12-13T18:22:24Z'
updated_date: '2026-12-13T18:34:12Z'
labels:
  - performance
  - parity
  - refactor
dependencies: []
priority: high
ordinal: 62000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Harden cross-backend consistency and cut latency across Studio Broker, T3 Pi, and T3 Maple: add PiHarnessClient.prewarm() for active Pi/Maple backends on startup, backend switch, and Advocate/Live Companion start; cache active warm-session model and thinkingLevel to skip redundant set_model/set_thinking_level RPC round-trips on back-to-back turns; avoid spawning redundant --version subprocesses in PiHarnessClient.probe() when warm session and cachedVersion are alive; and audit/align responseLanguage, thinkingLevel, and history recording across all modes.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 PiHarnessClient exposes prewarm() and CompanionManager proactively warms only active Pi/Maple backends without touching unused harnesses
- [x] #2 PiHarnessClient skips redundant set_model and set_thinking_level RPC calls on warm turns when unchanged and skips redundant --version probe when warm session is alive
- [x] #3 All modes (Talk, Live Companion, Page, Web, Show Text, Sketch, Visual Stage, Drive, Draft) record consistently across Studio Broker, T3 Pi, and T3 Maple
- [x] #4 All unit tests, --selftest, and --drive-sim pass offline with zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Added PiHarnessClient.prewarm() and CompanionManager.prewarmActiveHarnesses() (selectively pre-warming active pi-t3/pi-maple workers on startup, engine switches, and Advocate/Live Companion start), cached active warm-session (provider, modelId) and thinkingLevel to skip redundant set_model/set_thinking_level RPC round-trips, reused cachedVersion in probe() when warm worker is alive, propagated responseLanguage in webReach across all 3 engines, and verified offline with 1,319/1,319 Swift tests, --selftest, and --drive-sim.
<!-- SECTION:NOTES:END -->
