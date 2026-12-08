---
id: TASK-9
title: Eliminate deprecated macOS and sherpa-onnx compiler warnings
status: Done
assignee:
  - '@hydrogen'
created_date: '2026-12-08T05:46:11Z'
updated_date: '2026-12-08T05:52:56Z'
labels:
  - cleanup
  - build
dependencies: []
priority: medium
ordinal: 9000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Replace deprecated NSWorkspace fullPath lookup in LocalAppLauncher and deprecated SherpaOnnxOfflineTtsGenerate in PiperSpeechSynthesisClient with modern equivalents for a zero-warning Swift 6 build
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 LocalAppLauncher uses modern application URL lookup with zero deprecation warnings
- [x] #2 PiperSpeechSynthesisClient uses SherpaOnnxOfflineTtsGenerateWithConfig with zero deprecation warnings
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified zero deprecation warnings in LocalAppLauncher and PiperSpeechSynthesisClient with full 1091 XCTest pass
<!-- SECTION:NOTES:END -->
