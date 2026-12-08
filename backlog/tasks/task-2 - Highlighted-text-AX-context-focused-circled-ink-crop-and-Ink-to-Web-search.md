---
id: TASK-2
title: Highlighted-text AX context, focused circled-ink crop, and Ink-to-Web search
status: Done
assignee: []
created_date: '2026-12-08T05:41:59Z'
updated_date: '2026-12-08T05:42:12Z'
labels:
  - vision
  - ux
dependencies: []
priority: high
ordinal: 2000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Read highlighted text via read-only AXSelectedText under 80ms, send a zoomed marked close-up crop on circled turns, route circled explain questions to the 35B grounding model with direct-answer prompting, and preserve webReach with live ink
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AXSelectedText injects highlighted text into text, screen, showText, and webReach turns
- [x] #2 Circled questions focus strictly on the marked crop and directly answer the user question
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Shipped in commits 18c5a43, 6db6c1a, and e7b8ff8
<!-- SECTION:NOTES:END -->
