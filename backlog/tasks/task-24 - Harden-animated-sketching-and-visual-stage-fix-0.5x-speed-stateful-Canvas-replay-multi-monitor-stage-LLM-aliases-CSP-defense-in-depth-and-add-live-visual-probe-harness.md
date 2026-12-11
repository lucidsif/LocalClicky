---
id: TASK-24
title: >-
  Harden animated sketching and visual stage: fix 0.5x speed, stateful Canvas
  replay, multi-monitor stage, LLM aliases, CSP defense-in-depth, and add live
  visual-probe harness
status: Done
assignee: []
created_date: '2026-12-11T06:09:15Z'
updated_date: '2026-12-11T06:27:42Z'
labels:
  - bug
  - refactor
  - security
  - testing
dependencies: []
priority: high
ordinal: 24000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix frameCredit 0.25x bug in VisualStageSandbox, reload document on Replay for stateful Canvas2D sims, re-center VisualStagePanel across monitors, add SketchColor and ShapeKind LLM aliases, harden VisualStageSandbox against iframe object embed meta-refresh and fetch, remove dead activeDrawTip, deduplicate parsePoints, add localbrain-harness visual-probe CLI, and add regression tests
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 VisualStageSandbox 0.5x speed advances virtualTime at smooth 60 FPS without double-slowing and Replay reloads stateful Canvas2D scenes cleanly
- [x] #2 ShapeTagParser and SketchMotionParser accept natural color and shape aliases and deduplicate coordinate parsing
- [x] #3 VisualStageSandbox strips iframe object embed meta-refresh and neutralizes fetch XMLHttpRequest WebSocket sendBeacon
- [x] #4 localbrain-harness visual-probe passes live against Studio Broker for both Phase 1 sketch and Phase 2 stage
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Fixed VisualStageSandbox 0.5x frameCredit bug, stateful Canvas2D Replay reload, multi-monitor stage centering, SketchColor/ShapeKind LLM aliases, CSP/iframe/object/embed/meta-refresh/fetch hardening, dead activeDrawTip cleanup, deduplicated coordinate parsing, and wired OpenAICompatClient chat_template_kwargs enable_thinking so thinking models (Qwen4-35B) pass live --visual-probe alongside Gemma 4 E4B. All 1,144 tests + selftest + live visual probes pass.
<!-- SECTION:NOTES:END -->
