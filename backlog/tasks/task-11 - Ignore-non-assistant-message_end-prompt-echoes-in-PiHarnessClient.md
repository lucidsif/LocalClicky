---
id: TASK-11
title: Ignore non-assistant message_end prompt echoes in PiHarnessClient
status: Done
assignee:
  - '@neon'
created_date: '2026-12-08T06:12:46Z'
updated_date: '2026-12-08T06:12:46Z'
labels:
  - bug
  - pi-maple
  - pi-t3
dependencies: []
priority: high
ordinal: 11000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Pi RPC emits a role user message_end echoing the full prompt before the assistant replies; ignore non-assistant message_end frames and refine text-only Maple circled-question framing
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 User message_end echo never streams to TTS or pollutes finalText
- [x] #2 Regression test and full XCTest suite pass
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Fixed PiHarnessClient messageEnd role filter and SelectionContext hasScreenshot text-only Maple framing; 1095 XCTests passing
<!-- SECTION:NOTES:END -->
