---
id: task-110
title: "Zero-LLM Custom Voice Routines (shortcuts.md) & Exact-Host Browser Tab Reuse"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - cua
  - latency
  - routing
  - browser
priority: medium
---

## Description

Add user-authored instant `0 ms` voice routines (`~/Library/Application Support/LocalClicky/shortcuts.md`, zero disk I/O when absent) supporting `open_url`, `open_app`, `key`, and `drive` targets with full `RiskGate` safety, plus exact-host browser tab reuse matching so saying `"open Gmail"` or a custom routine switches to an already-open tab instead of duplicating it.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Pure-Swift `VoiceRoutineRegistry` in `LocalBrainKit` parses Markdown routine lines (`- "phrase" -> open_url|open_app|key|drive ...`), normalizes spoken punctuation/case, rejects unsafe/blocked targets, and performs `0` disk I/O when `shortcuts.md` does not exist.
- [x] #2 Pure-Swift `BrowserTabReuseMatcher` in `LocalBrainKit` matches exact normalized hosts (ignoring `www.` and query/hash noise) cleanly for browser tab reuse.
- [x] #3 `CompanionManager` evaluates `VoiceRoutineRegistry` on voice turns (`< 1 ms`, `0` LLM calls for `open_url` / `open_app` / `key`, or routes cleanly into Drive for `drive` routines).
- [x] #4 Unit tests cover parsing, matching, blocked-app safety, empty/missing file zero-cost path, and exact-host tab reuse matching.
<!-- AC:END -->
