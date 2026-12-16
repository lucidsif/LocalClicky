---
id: TASK-96
title: Sync All Markdown Docs (README, ARCHITECTURE, SHORTCUTS, VOICE, UNDERSTAND-FOR-BOTH, AGENTS) Through TASK-92
status: Done
assignee: []
created_date: '2026-12-16T07:10:00Z'
updated_date: '2026-12-16T07:16:00Z'
labels:
  - docs
  - markdown
dependencies: []
priority: high
ordinal: 96000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Sync all Markdown documentation files (`README.md`, `docs/README.md`, `docs/ARCHITECTURE.md`, `docs/SHORTCUTS-AND-CAPABILITIES.md`, `docs/VOICE-AND-ADVOCATE.md`, `docs/UNDERSTAND-FOR-BOTH.md`, and `AGENTS.md`) through `TASK-92` (`0030520`), documenting every new capability and verified metric and linking directly to the interactive HTML visualizations (`docs/index.html`, `docs/features.html`, `docs/architecture.html`, `docs/course.html`).
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 All 7 Markdown files reflect TASK-82..TASK-92 accurately (flush top notch, Piper TTS sanitizer fix, YouTube bg verify, web form batching + personalQuickFacts, T3 Maple/Pi GUI launch fix, Top-32 System-1 shortlist, Speculative PTT AX prefetch, LiquidAI/d1-2B opt-in sidecar, 3D rendering routing, 13-scenario --live-e2e & 3-backend self-test-loop.sh)
- [x] #2 Verified metrics match across all files: 1,450/1,450 unit tests, 33/33 CUA Bench Suites 1-6, 13/13 Live Studio E2E, 300 nodes / 872 edges knowledge graph
- [x] #3 Prominent links added to all 4 offline HTML visualizations (docs/index.html, docs/features.html, docs/architecture.html, docs/course.html)
<!-- AC:END -->

## Implementation Notes
- Synced `README.md`, `docs/README.md`, `docs/UNDERSTAND-FOR-BOTH.md`, `docs/ARCHITECTURE.md`, `docs/SHORTCUTS-AND-CAPABILITIES.md`, `docs/VOICE-AND-ADVOCATE.md`, and `AGENTS.md` through `TASK-92` (`0` stale counts, all 4 HTML visualizations cross-linked).
