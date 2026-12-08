---
id: TASK-3
title: Piper TTS sanitization, runaway-babble guard, and Escape stop-talking
status: Done
assignee: []
created_date: '2026-12-08T05:42:00Z'
updated_date: '2026-12-08T05:42:12Z'
labels:
  - voice
  - ux
dependencies: []
priority: high
ordinal: 3000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Sanitize and chunk LLM output before Piper VITS synthesis, tighten VITS variance, reject runaway-duration babble clips with Apple TTS fallback, and allow tapping plain Escape to stop talking immediately
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Markdown, think blocks, URLs, emojis, and punctuation-only fragments sanitized before Piper
- [x] #2 Plain Escape stops TTS and cancels in-flight response without swallowing Escape in other apps
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Shipped in commits e7b8ff8 and 761b0c0
<!-- SECTION:NOTES:END -->
