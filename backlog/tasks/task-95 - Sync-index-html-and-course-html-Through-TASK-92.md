---
id: TASK-95
title: Sync docs/index.html and docs/course.html Through TASK-92 and Cross-Link All HTML Visualizations
status: Done
assignee: []
created_date: '2026-12-16T07:10:00Z'
updated_date: '2026-12-16T07:16:00Z'
labels:
  - docs
  - html
  - course
dependencies: []
priority: high
ordinal: 95000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Update `docs/index.html` (unified visual Docs Hub) and `docs/course.html` (interactive Codebase Course) to reflect every capability and verified metric through `TASK-92` (`1,450` unit tests = `1,414` `LocalBrainKitTests` + `36` `LocalClickyActionsTests`, `300` nodes / `872` edges in `knowledge-graph.json`, `33/33` CUA Bench Suites 1–6, `13/13` Live E2E Studio + all-3-backends `self-test-loop.sh`, Top-32 System-1 shortlister, Speculative PTT AX prefetch, flush top-edge Chat Notch, Piper TTS sanitizer fix, YouTube multi-window/tab-audio verify, web form batching + `personalQuickFacts`, T3 Maple/Pi GUI launch fix, `LiquidAI/d1-2B` opt-in sidecar, and 3D rendering routing fix), with unified cross-links to `index.html`, `features.html`, `architecture.html`, and `course.html`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 docs/index.html showcases all 4 interactive HTML visualizations (Hub, Feature Atlas, Architecture & Benchmarks, Codebase Course) plus verified metrics through TASK-92
- [x] #2 docs/course.html modules, architecture diagrams, quizzes, and citations are synced through TASK-92 (1,450 tests, 33/33 CUA Bench, 13/13 Live E2E, all 3 backends)
- [x] #3 Both pages remain 100% offline (0 external URLs/CDNs) and pass html_preview checks cleanly
<!-- AC:END -->

## Implementation Notes
- Updated `docs/index.html` and `docs/course.html` through `TASK-92` with unified `.cross-nav` bar, shared `localclicky-docs-theme` persistence, `1,450` tests / `33/33` CUA Bench / `13/13` Live E2E / `300` nodes / `872` edges, `0` external URLs, `0` `vh` units, `0` console errors across light & dark `html_preview`.
