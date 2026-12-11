---
id: TASK-31
title: >-
  Research macOS computer-use patterns and design unified cross-backend
  architecture
status: Done
assignee: []
created_date: '2026-12-11T07:02:44Z'
updated_date: '2026-12-11T07:05:54Z'
labels:
  - research
  - computer-use
  - architecture
dependencies: []
priority: high
ordinal: 31000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Audit LocalClicky's existing Drive Mode (AgentLoop, AgentAction, ActionAdapter, RiskGate, DriveAgentRun, AXBackend) and research best-in-class macOS computer-use approaches (Hey Clicky, Anthropic CUA, AX-first indexed-ref hybrid grounding like browser-use/Playwright MCP, deterministic tool actions). Produce a clean single-source shared architecture supporting Studio Broker, T3 Pi, and text-only T3 Maple.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Existing Drive Mode and deterministic action code is audited for maximum single-source code reuse
- [x] #2 Unified hybrid AX-ref + Vision + deterministic tool architecture is designed in docs/plans/computer-use-unified-plan.md
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Audited existing Drive Mode via research subagent and web research (AX-first hybrid + HeyClicky). Wrote unified single-source cross-backend plan in docs/plans/computer-use-unified-plan.md.
<!-- SECTION:NOTES:END -->
