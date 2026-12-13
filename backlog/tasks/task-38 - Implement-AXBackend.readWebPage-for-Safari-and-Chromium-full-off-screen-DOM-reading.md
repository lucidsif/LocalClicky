---
id: TASK-38
title: >-
  Implement AXBackend.readWebPage for Safari and Chromium full off-screen DOM
  reading
status: Done
assignee: []
created_date: '2026-12-13T01:25:11Z'
updated_date: '2026-12-13T01:29:03Z'
labels:
  - feature
  - accessibility
  - safari
dependencies: []
priority: high
ordinal: 38000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add WebPageDocument and ActionBackend.readWebPage(pid:bundleIdentifier:budget:) implemented in AXBackend to walk Safari's AXWebArea (and Chromium browsers via beginWebContentAccess) in document order beyond the visible viewport, reading title, URL, headings, paragraphs, links, and code blocks while strictly skipping AXSecureTextField subtrees.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AXBackend.readWebPage extracts AXTitle, AXURL, and full document-order text beyond the visible viewport in Safari and Chromium browsers within a hard time/node budget
- [x] #2 AXSecureTextField subtrees are strictly skipped and duplicate adjacent AX text is deduplicated
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented WebPageDocument and AXBackend.readWebPage(pid:bundleIdentifier:budget:) in ActionBackend.swift and AccessibilityActions.swift (Safari zero-nudge + Chromium balanced access, iterative document-order DFS up to 36k chars/1800 nodes, strict AXSecureTextField skip, heading/block structure, consecutive deduplication).
<!-- SECTION:NOTES:END -->
