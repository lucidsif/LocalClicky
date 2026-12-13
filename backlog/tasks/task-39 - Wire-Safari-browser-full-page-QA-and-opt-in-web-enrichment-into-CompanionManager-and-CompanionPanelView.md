---
id: TASK-39
title: >-
  Wire Safari/browser full-page Q&A and opt-in web enrichment into
  CompanionManager and CompanionPanelView
status: Done
assignee: []
created_date: '2026-12-13T01:25:11Z'
updated_date: '2026-12-13T01:32:57Z'
labels:
  - feature
  - browser
  - ui
dependencies: []
priority: high
ordinal: 39000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Read the active Safari/browser page automatically on screen/page questions in CompanionManager, attach it across Studio Broker, T3 Pi, and T3 Maple, combine page + WebReachTool when supplemental web search is requested (or when the opt-in 'Auto web search for page questions' toggle is enabled), update docs and knowledge graph, and verify offline without calling Studio Broker.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Frontmost Safari/browser page is read automatically on page/screen turns and passed to TurnPromptPlanner across all 3 backends
- [x] #2 Opt-in ModelPreferences.autoWebSearchOnPageGap toggle (default false) and explicit page+web queries combine open page context with WebReachTool search
- [x] #3 Full offline swift test, --selftest, --drive-sim, docs, and knowledge graph pass and commit cleanly on main
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Wired readFrontBrowserPageIfApplicable, ModelPreferences.autoWebSearchOnPageGap (default false), page+web synthesis fallback, and CompanionPanelView toggle across CompanionManager, ModelPreferences, and CompanionPanelView.

Full offline verification passed: swift test 1,200/1,200, localbrain-harness --selftest 218/218, --drive-sim 12/12, knowledge graph refreshed (247 nodes, 647 edges). Docs updated in AGENTS.md, README.md, docs/ARCHITECTURE.md.
<!-- SECTION:NOTES:END -->
