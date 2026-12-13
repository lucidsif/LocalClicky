---
id: TASK-49
title: >-
  Close cross-harness parity gaps, DRY shared helpers, expand
  CrossBackendParityTests (Sections 23-27), and complete docs
status: Done
assignee: []
created_date: '2026-12-13T03:18:55Z'
updated_date: '2026-12-13T03:48:40Z'
labels:
  - refactor
  - parity
  - testing
  - docs
dependencies: []
priority: high
ordinal: 49000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix all 7 parity gaps surfaced by audit (page/OCR busy failover, stealth Advocate failover + STT backend + shared Whisper singleton, unified single-backend presets + Drive/Advocate override sync, Visual Stage Bengali [SAY] + fallback, Speech Server cooldown + mid-turn fallback, showText live activity, DriveAgentRun browser list), DRY shared helpers (SherpaModelLocator, SequentialWAVAudioPlayer, BuddyAudioConversionSupport, PiSecurityPolicy.isLoopbackURL, normalizedHost, containsWholePhrase, appendingResponseLanguageInstruction, recordConversationExchange), add CrossBackendParityTests Sections 23-27, and add docs/VOICE-AND-ADVOCATE.md + docs/README.md updates
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 All 7 cross-harness parity gaps fixed and verified with zero regressions
- [x] #2 Shared DRY helpers extracted (LocalBrainKit, SherpaModelLocator, SequentialWAVAudioPlayer, BuddyAudioConversionSupport, CompanionManager presets/history)
- [x] #3 CrossBackendParityTests Sections 23-27 pass covering Advocate, Bengali, Maple voice isolation, 3D streaming, and Page+Web/failover across all 3 engines
- [x] #4 All docs synced including new docs/VOICE-AND-ADVOCATE.md and updated docs/README.md
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified: full offline swift test suite passed (including CrossBackendParityTests Sections 23-28 and LocalClickySelfGuideTests), --selftest passed, --drive-sim passed, zero Studio Broker calls.
<!-- SECTION:NOTES:END -->
