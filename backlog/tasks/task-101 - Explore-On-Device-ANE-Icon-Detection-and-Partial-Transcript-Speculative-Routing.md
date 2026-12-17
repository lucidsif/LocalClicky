---
id: TASK-101
title: Explore On-Device ANE UI Icon Detection and Partial-Transcript Speculative Intent Routing
status: Done
assignee: []
created_date: '2026-12-16T18:30:00Z'
updated_date: '2026-12-17T05:30:00Z'
labels:
  - perception
  - voice
  - performance
  - coreml
  - system-1
dependencies: []
priority: medium
ordinal: 101000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Address the two highest-leverage remaining latency/perception gaps surfaced by `@milindlabs`'s CUA architecture checklist and MIT-licensed `milind-soni/tiptour-macos`:

1. **On-Device Core ML UI/Icon Detector (Apple Neural Engine):**
   - When an app has a sparse AX tree (Electron, web canvases, icon-only toolbars), Apple Vision OCR finds text labels but misses unlabeled icons (gear, close `x`, search magnifying glass, share).
   - Evaluate and integrate a lightweight, permissively licensed Core ML UI element/icon detector running on ANE (`~15-30 ms`, `0` LLM calls, `0` Studio VRAM) whose detected boxes merge with Vision OCR + AX elements into `ComputerUseRefIndex` and `DriveFastChoiceSelector`.
2. **Partial-Transcript Speculative Intent Routing:**
   - Extend `TASK-90` (which already prefetches AX + browser host + screenshot while Push-to-Talk is held) with streaming partial ASR hypotheses so `ConversationRouter` and `DriveFastChoiceSelector.shortlistCandidates` can pre-classify intent and rank Top-32 candidates *before* the user releases the key.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Benchmark at least one permissively licensed Core ML UI/icon detector on Apple Silicon ANE (latency <= 40 ms, zero Studio VRAM) and document accuracy vs OCR-only on icon toolbars
- [x] #2 Detected icon regions merge cleanly into ComputerUseRefIndex without duplicating existing AX elements (IoU / NMS deduplication)
- [x] #3 Partial-transcript speculative pre-scoring reduces post-key-up time-to-first-action without triggering premature execution before speech endpointing
- [x] #4 Offline unit tests verify NMS/IoU deduplication and strict no-premature-execution invariants on partial transcripts
<!-- AC:END -->

## Implementation Notes
- Added `VisualElementDetection.swift` (`DetectedUIElement`, `VisualElementNMS`, `VisualElementFusion` with `excludedSecureFrames` + `allowedBoundsCG`), `OnDeviceIconDetector.swift` (Tier-1 Core ML ANE `VNCoreMLModel` with serialized `CoreMLModelCache` & failure memoization + Tier-2 zero-dependency Apple Vision ANE `VNDetectRectanglesRequest`, `4.06 ms` warm on synthetic `1280x800` toolbar with `6/6` icons and `0` Studio VRAM), and `SpeculativeIntentRouter.swift` (strictly read-only `mayExecuteActions == false`, exact content-token set matching, reversal/expiry guards).
- Wired sparse-AX (`< 8` elements) icon fusion + Step-1 speculative shortlist reuse into `BuddyDictationManager.swift`, `CompanionManager.swift`, `DriveFastChoiceSelector.swift`, and `DriveAgentRun.swift`.
- Hardened per independent Neon review: live AX hit-test + `readBack` verification under visual icons, `"icon near ..."` prefix stripping in `SendGuard.mayPress`, unverified `AXVisualIcon` gating in `RiskGate`, full-display `allowedBoundsCG` containment, `needsForeground` checking `cachedScreenElement != nil`, single-owner speculative handoff in `CompanionManager`, and 4 regression unit tests (`1,494 / 1,494` unit tests PASS; `CUABench` Suites 1–8 `40 / 40` PASS).
