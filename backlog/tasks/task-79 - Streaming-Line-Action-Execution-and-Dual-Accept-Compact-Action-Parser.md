---
id: TASK-79
title: >-
  Streaming Line-Action Execution & Dual-Accept Compact Action Parser in
  LocalBrainKit
status: Done
assignee: []
created_date: '2026-12-16T00:45:00Z'
updated_date: '2026-12-16T00:51:00Z'
labels:
  - computer-use
  - performance
  - streaming
dependencies: []
priority: high
ordinal: 79000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Cut Time-to-First-Action (TTFA) on batched Drive replies by streaming actions line-by-line as tokens arrive while maintaining 100% backward compatibility with JSON and XML tool-call formats:
1. `StreamingActionLineParser`: incrementally consumes streamed token deltas, handles `<think>...</think>` blocks cleanly, and emits completed `AgentAction` values as newline-delimited compact lines (`click_ref e3 "Compose"`, `type_ref e4 "hello" submit`, `key cmd+f`, `scroll down 3`, `menu "File > Export..."`, `click 512 340 "Save"`, etc.) or newline-delimited JSON objects, capped at `ActionAdapter.maxBatchActions` (6) and aborting immediately on `refusedChannelWords`.
2. `ActionAdapter`: expose compact line parsing and integrate as fallback inside `parseReply(_:)` so single-shot and streamed turns share one canonical parser.
3. `AgentLoop` & `AgentWorld`: add optional `askModelStreaming(system:history:observation:onAction:)` hook (defaulting cleanly to `askModel`) so Action 1 begins executing through full `RiskGate` / `SendGuard` / `DriveTrustPolicy` / directive checks before the remainder of a multi-action batch finishes decoding.
4. `ComputerUsePrompts`: gently document compact one-line actions alongside JSON without breaking existing JSON prompt contracts.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 StreamingActionLineParser emits actions as newlines arrive for both compact lines and NDJSON while stripping think blocks, enforcing 6-action cap, and aborting on refusedChannelWords
- [x] #2 ActionAdapter.parseReply accepts compact lines alongside JSON/XML with zero regressions across existing ActionAdapter tests
- [x] #3 AgentLoop executes streamed actions as they arrive while preserving RiskGate, SendGuard, DriveTrustPolicy, mid-batch directives, and unreadability handling
<!-- AC:END -->

## Implementation Notes

- Implemented by `gemini-4-hydrogen`: `StreamingActionLineParser.swift`, `ActionAdapter.parseActionLine` + fallback in `parseReply`, `AgentWorld.askModelStreaming` + unified `executeParsedAction` in `AgentLoop.swift`, and compact-line support note in `ComputerUsePrompts.systemPrompt`.
- Verified `swift build --target LocalBrainKit` (0 errors, 0 warnings) and `79/79` existing `ActionAdapter|AgentLoop|ComputerUse` tests passing.
