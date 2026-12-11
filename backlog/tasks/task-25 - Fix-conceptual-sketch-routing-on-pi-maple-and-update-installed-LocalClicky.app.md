---
id: TASK-25
title: Fix conceptual sketch routing on pi-maple and update installed LocalClicky.app
status: Done
assignee: []
created_date: '2026-12-11T06:21:28Z'
updated_date: '2026-12-11T06:27:42Z'
labels:
  - bug
  - routing
  - testing
dependencies: []
priority: high
ordinal: 25000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Prevent conceptual sketch and diagram phrasing (sketch this/that/it out, draw this out, under the hood, around the sun, arrows to the database, error handling) from being rejected by SketchIntent targetCues or VisualStageIntent screenMarkingCues and falling through to screenDraw (which triggers the pi-maple text-only refusal). Pass conversation history for conceptual sketch follow-ups, add regression tests, verify live probes, and rebuild/update /Applications/LocalClicky.app (which is still on the pre-Phase-1A Dec 10 22:58 binary).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Conceptual sketch phrases with natural prepositions or pronouns (sketch this out, draw this out, sketch how DNS works under the hood, draw a diagram with arrows to the database, draw a diagram of the earth going around the sun) route to .screenSketch or .visualStage and never fall through to .screenDraw
- [x] #2 Existing screen-marking phrases (draw a box around the error, draw an arrow to the menu, draw it, draw that, draw on this, draw a circle around this button) remain .screenDraw
- [x] #3 Unit tests and localbrain-harness selftest/visual-probe pass
- [x] #4 LocalClicky.app is freshly built with the fix
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Identified two causes: (1) /Applications/LocalClicky.app was still on the pre-Phase-1A Dec 10 22:58 binary (agent sandbox cannot write /Applications), and (2) SketchIntent targetCues and VisualStageIntent screenMarkingCues rejected natural conceptual sketch phrasing (sketch/draw this/that/it out, under the hood, around the sun, arrows to the database, error handling) causing fallback to .screenDraw and pi-maple text-only refusal. Fixed both parsers, attached recent 2-turn chat history for conversational sketch follow-ups, added regression tests, verified all 1,144 tests + live probes, and rebuilt release binary.
<!-- SECTION:NOTES:END -->
