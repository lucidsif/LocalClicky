---
id: TASK-34
title: >-
  Audit and enforce full 3-backend parity (Studio Broker, T3 Pi, T3 Maple)
  across sketching, 2D/3D visualizing, explaining, Q&A, drafts, web reach, and
  Computer Use
status: Done
assignee: []
created_date: '2026-12-11T19:04:45Z'
updated_date: '2026-12-11T19:17:55Z'
labels:
  - parity
  - refactor
  - testing
dependencies: []
priority: high
ordinal: 34000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Systematically audit every backend branch (.studioBroker, .piT3, .piMaple) across LocalBrainKit and LocalClicky to ensure sketching (hand-drawn + step sketches + conversational follow-ups + keep/extend), 2D/3D VisualStage, screen/ink explaining, highlighted-text Q&A, plain chat Q&A, email drafts, web reach, and unified Computer Use (both Vision+AX and AX-only fallback when a Studio or Pi model is text-only) behave identically across Studio Broker, T3 Pi, and T3 Maple. Fix every asymmetry and expand CrossBackendParityTests to lock all 3 backends across every feature.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 All 3 backends (Studio Broker, T3 Pi, T3 Maple) share identical behavior for chat Q&A, screen/ink explain, text-only AX fallback, hand-drawn sketches, 2D/3D VisualStage, email drafts, web reach, and Computer Use (Vision+AX and AX-only)
- [x] #2 No backend-only special cases leave Studio Broker or T3 Pi missing capabilities that work on Maple (such as text-only explain/ink fallback, Drive preset selection, AX-only Computer Use, or streaming reasoning stripping)
- [x] #3 CrossBackendParityTests covers all 3 backends across all features and passes offline with zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
App-layer parity + screen/ink OCR integration finished in CompanionManager, CompanionPanelView, DriveAgentRun, and PiProcessTransport.

Fixed all audited asymmetries across Studio Broker, T3 Pi, and T3 Maple: generalized text-only screen & circled-ink OCR fallback across all 3 backends, unified ActionAdapter <thought>/<THINK> stripping, Pi session-reset & thinking-level parity, preset & Strict Maple driveBackend sync, PiProcessTransport pi-t3 cwd isolation, DriveAgentRun providerName/maxTokens, OpenAICompatClient vision-400 classification, and expanded CrossBackendParityTests. Full offline swift test, --selftest (218/218), and --drive-sim (12/12) passed with zero Studio calls.
<!-- SECTION:NOTES:END -->
