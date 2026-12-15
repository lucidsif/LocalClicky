---
id: TASK-66
title: >-
  Add first-class Holo-3.1-35B-A3B & modern grounding model support
  (LocalModels, PointingTag, ActionAdapter, ScreenMapping, SelectionContext,
  OpenAICompatClient)
status: Done
assignee: []
created_date: '2026-12-15T07:04:45Z'
updated_date: '2026-12-15T07:29:00Z'
labels:
  - feature
  - grounding
  - computer-use
dependencies: []
priority: high
ordinal: 66000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix Holo-3.1-35B-A3B vision detection and [0,1000] coordinate scaling (already downloaded on Studio), expand AgentAction.coordinateRange to 0...1000, parse Holo/Qwen3.5 XML tool_calls, direct tool names, 4-element bounding boxes, and Holo JSON/point fallbacks, add double_click/right_click/targeted scroll/submit type actions, add OpenAICompatClient SSE tool_calls + no-redirect localhost hardening, and update SelectionContext grounding preferences.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Holo-3.1-35B-A3B recognized as vision + norm-1000 dedicated grounding model in LocalModels and SelectionContext
- [x] #2 ActionAdapter parses XML <tool_call><function=...>, direct tool names, 4-element boxes, coord 1000, and new actions (double_click, right_click, targeted scroll, submit type)
- [x] #3 PointingTagParser parses Holo JSON/XML/point fallbacks and LocalPrompts requests 0..1000 coords for norm-1000 models
- [x] #4 OpenAICompatClient disables HTTP redirects and handles SSE delta.tool_calls cleanly
<!-- AC:END -->

## Implementation Notes

- Updated `LocalModels`, `SelectionContext`, `LocalPrompts`, `TurnExecutionPlanner`, `PointingTag`, `AgentAction`, `ScreenMapping`, `ActionAdapter`, and `OpenAICompatClient`.
- Verified via `--cua-bench` Suite 1 (**8/8 PASS**, `0.0 px` Retina error vs. `1489.5 px` before) & Suite 5 (**4/4 PASS**), plus `CUAGroundingAndResilienceTests` and full `swift test` (**1,338/1,338 PASS**).
