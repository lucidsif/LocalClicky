---
id: TASK-40
title: >-
  Harden Safari AX full-page reader, visible-window browser fallback, ambient
  page-relevance matching, and --probe-browser-page CLI
status: Done
assignee: []
created_date: '2026-12-13T01:51:56Z'
updated_date: '2026-12-13T02:04:01Z'
labels:
  - bug
  - safari
  - browser-qa
dependencies: []
priority: high
ordinal: 40000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix Safari AXWebArea discovery (skip toolbar/tabbar chrome, raise node/depth/budget caps, check fallback windows), avoid redundant kAXSubroleAttribute IPC on non-input nodes, add CGWindowList visible-browser fallback when LocalClicky panel has focus or user names Safari, expand natural page phrases + ambient keyword-overlap matching for frontmost browsers, and add zero-model localbrain-harness --probe-browser-page diagnostic
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AXBackend.readWebPage skips browser chrome during findWebArea, checks fallback windows, avoids redundant subrole IPC on non-input nodes, and uses generous Safari-ready node/depth/char limits
- [x] #2 BrowserPageIntent catches natural Safari/browser phrasing and ambient relevance overlap without hijacking unrelated chat questions
- [x] #3 localbrain-harness --probe-browser-page inspects running Safari/browser AX reading locally with zero LLM calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified: 1,206/1,206 swift test passes, --selftest passed, --drive-sim passed, --probe-browser-page smoke-tested with zero LLM calls.
<!-- SECTION:NOTES:END -->
