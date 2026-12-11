---
id: TASK-35
title: >-
  Add on-device Apple Vision OCR for circled ink and accept single-line flat
  ovals
status: Done
assignee: []
created_date: '2026-12-11T19:07:30Z'
updated_date: '2026-12-11T19:17:55Z'
labels:
  - bug
  - ink
  - parity
  - testing
dependencies: []
priority: high
ordinal: 35000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix generic responses when circling a short phrase (e.g. 'headless node') on text-only pi-maple or vision backends: (1) relax InkTurnAnalysis.isIntentionalSelectionMark so flat single-line ovals around 1-line text (height 10..23pt) and slow paused circles are not silently dropped; (2) run 100% on-device macOS Vision VNRecognizeTextRequest (~30ms, zero network) on the tight clean crop inside the user's yellow circle/underline in InkTurnPreparer; (3) pass ocrText through TurnInkInput -> TurnTargetPlanner (even for short terms < 24 chars like 'headless node' or 'API') -> SelectionContext.inkQuestionUserPrompt across Studio Broker, T3 Pi, and T3 Maple.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Flat single-line hand-drawn ovals (e.g. 110x16pt around a single line of text) pass InkTurnAnalysis.hasIntentionalSelectionMark while incidental mouse drift/twitches stay rejected
- [x] #2 InkTurnPreparer runs on-device Apple Vision OCR on the tight clean ink crop (skipping secure fields/no-permission cleanly) and populates ocrText
- [x] #3 Short circled terms (<24 chars like 'headless node') succeed on text-only backends (pi-maple, text-only Studio/Pi) using the exact OCR text rather than falling back to a generic chat reply or refusing
- [x] #4 Unit tests cover flat ovals, OCR text prompt assembly, and short-term no-vision fallback across all 3 backends
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented aspect-normalized flat single-line oval & slow paused circle acceptance + InkTurn.tightOCRRect, on-device Apple Vision ScreenTextRecognizer.swift, parallel InkTurnPreparer OCR extraction, and InkTurnTests coverage.

Verified flat single-line ovals (110x16pt), slow paused circles, tight InkTurn.tightOCRRect, on-device Apple Vision ScreenTextRecognizer, InkTurnPreparer parallel OCR, short-term circled OCR ('headless node', 'CI'), and full-screen OCR fallback across Studio Broker, T3 Pi, and T3 Maple in InkTurnTests and CrossBackendParityTests.
<!-- SECTION:NOTES:END -->
