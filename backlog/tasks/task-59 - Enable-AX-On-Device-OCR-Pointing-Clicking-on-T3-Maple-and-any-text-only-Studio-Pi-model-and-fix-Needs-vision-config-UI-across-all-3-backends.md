---
id: TASK-59
title: >-
  Enable AX + On-Device OCR Pointing/Clicking on T3 Maple and any text-only
  Studio/Pi model and fix 'Needs vision' config UI across all 3 backends
status: Done
assignee: []
created_date: '2026-12-13T05:22:39Z'
updated_date: '2026-12-13T05:42:17Z'
labels:
  - feature
  - parity
  - ux
  - testing
dependencies: []
priority: high
ordinal: 59000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Eliminate the 'Needs vision (Studio/Pi)' dead-end in the Pointing config picker across T3 Maple, Studio Broker, and T3 Pi. When a backend has no vision model (e.g. T3 Maple or text-only Studio/Pi), ground pointing (.screenPoint) and clicking (.screenClick) turns using Accessibility interactive element coordinates (AXBackend.captureInteractiveSnapshot) + on-device Apple Vision OCR bounding boxes (VNRecognizeTextRequest) sent as text coordinates to the active model (0 images), emitting standard [POINT:x,y:label] tags for the blue cursor. Update CompanionPanelView's Vision and Pointing role menus across all 3 backends to show 'On-device OCR + Page AX' and 'AX + On-device OCR' cleanly instead of 'Needs vision' / 'No compatible models'.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 ScreenTextRecognizer extracts pixel-space OCR bounding boxes (OCRTextBox) and TextGroundingContext formats AX interactive controls + OCR boxes into a compact 0-image coordinate prompt
- [x] #2 TurnTargetPlanner.decideNoVisionFallback and TurnPromptPlanner support text-only AX+OCR grounding (.screenPoint and .screenClick) across T3 Maple, Studio Broker, and T3 Pi with 0 images
- [x] #3 CompanionManager executes AX+OCR pointing/clicking seamlessly when no vision model is available on the selected backend, flying the blue cursor and clicking accurately
- [x] #4 CompanionPanelView removes 'Needs vision (Studio/Pi)' and 'No compatible models' dead-ends across Studio Broker, T3 Pi, and T3 Maple, showing 'AX + On-device OCR' and 'On-device OCR + Page AX' cleanly
- [x] #5 LocalClickySelfGuide, regression tests, --selftest, --drive-sim, and docs pass with zero regressions and zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented zero-image AX + On-Device OCR coordinate grounding (TextGroundingContext, OCRTextBox, TextGroundingAXElement, ScreenTextRecognizer.recognizeTextBoxes, AXBackend.interactiveElements + ScreenMapping) across Studio Broker, T3 Pi, and T3 Maple so .screenPoint, .screenClick, and point-then-draw work seamlessly on text-only models. Removed 'Needs vision (Studio/Pi)' and 'No compatible models' dead-ends from CompanionPanelView across all 3 engines (showing 'On-device OCR + Page AX' and 'AX + On-device OCR' with Auto + selectable text models), expanded LocalModels.visionModelIdMarkers, updated LocalClickySelfGuide, added TextGroundingTests, and synced docs. Verified offline: swift build, swift test (1,302/1,302 passed), --selftest, and --drive-sim with zero Studio Broker calls.
<!-- SECTION:NOTES:END -->
