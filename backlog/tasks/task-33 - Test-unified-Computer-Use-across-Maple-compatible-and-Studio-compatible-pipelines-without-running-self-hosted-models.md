---
id: TASK-33
title: >-
  Test unified Computer Use across Maple-compatible and Studio-compatible
  pipelines without running self-hosted models
status: Done
assignee: []
created_date: '2026-12-11T07:02:44Z'
updated_date: '2026-12-11T07:24:28Z'
labels:
  - testing
  - computer-use
dependencies: []
priority: high
ordinal: 33000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Write comprehensive unit, parity, and scripted end-to-end tests covering AX-ref indexing, hybrid vision vs text-only Maple computer use, multi-step browser/email/app workflows, RiskGate/SendGuard refusals, and --drive-sim verification. Strictly do NOT invoke self-hosted Studio Broker models.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 All LocalBrainKitTests and localbrain-harness --selftest and --drive-sim pass with zero Studio Broker calls
- [x] #2 Docs (README, AGENTS.md, ARCHITECTURE.md) and knowledge graph updated and committed
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
All 1,176 LocalBrainKitTests, 218/218 localbrain-harness --selftest checks, and 12/12 --drive-sim checks (Vision+AX + text-only pi-maple AX-only) passed with zero Studio Broker calls.

Updated README.md, AGENTS.md, docs/ARCHITECTURE.md, and .understand-anything/knowledge-graph.json (244 nodes, 638 edges). Committed cleanly on main.
<!-- SECTION:NOTES:END -->
