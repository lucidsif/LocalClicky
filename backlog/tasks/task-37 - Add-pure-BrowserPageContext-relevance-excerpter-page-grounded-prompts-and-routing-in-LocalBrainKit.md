---
id: TASK-37
title: >-
  Add pure BrowserPageContext, relevance excerpter, page-grounded prompts, and
  routing in LocalBrainKit
status: Done
assignee: []
created_date: '2026-12-13T01:25:11Z'
updated_date: '2026-12-13T01:32:57Z'
labels:
  - feature
  - browser
  - parity
  - testing
dependencies: []
priority: high
ordinal: 37000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Create BrowserPageContext.swift (BrowserPageSnapshot, supported browser detection including Safari/Chrome/Brave/Edge/Arc/Firefox, keyword-guided relevance excerpt selection for long pages, data-delimited pageQuestionSystemPrompt, BrowserPageIntent for page-grounded vs supplemental web-search routing), wire into ConversationRouter and TurnExecutionPlanner across Studio Broker, T3 Pi, and T3 Maple, and add comprehensive unit + 3-backend parity tests.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 BrowserPageContext.selectExcerpts preserves full pages under budget and selects intro + highest-relevance sections in document order for long pages beyond viewport
- [x] #2 Explicit webpage phrases ('based on this webpage, how do I do Y?', 'summarize this page') route to .screen page-grounded path without being stolen by .webReach unless supplemental web search is requested
- [x] #3 TurnPromptPlanner and TurnTargetPlanner.decideNoVisionFallback ground Studio Broker, T3 Pi, and text-only T3 Maple with full page text (0 images on text-only)
- [x] #4 Unit tests and 3-backend CrossBackendParityTests pass offline
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Verified with 1,200/1,200 swift test passes (including BrowserPageContextTests and CrossBackendParityTests Section 22) and 218/218 localbrain-harness --selftest passes.
<!-- SECTION:NOTES:END -->
