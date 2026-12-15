---
id: TASK-69
title: >-
  Add Zero-LLM Desktop Command fast-path (<15ms + 15s stateful repeat) and
  Frontmost App/Site SKILL.md spatial hint injection
status: Done
assignee: []
created_date: '2026-12-15T07:04:46Z'
updated_date: '2026-12-15T07:41:00Z'
labels:
  - performance
  - ux
  - parity
dependencies: []
priority: medium
ordinal: 69000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add DesktopCommandPlanner in LocalBrainKit for instant zero-LLM voice/text desktop chords (tabs, back/forward, zoom, scroll + 15s stateful 'a little more' relative scroll, double/right click, screenshot) and AppSkillRegistry for local frontmost-app/site SKILL.md spatial/pointing hints (Xcode, Safari, Chrome, Finder, Mail, Gmail, GitHub, Slack, Figma) injected across Studio Broker, T3 Pi, and T3 Maple.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 DesktopCommandPlanner matches deterministic chords and 15s stateful scroll repeats with 0 LLM calls and strict safety bounds
- [x] #2 AppSkillRegistry matches browser host > bundle ID and injects concise spatial/pointing hints on screen/pointing/Drive turns across all 3 engines
- [x] #3 After-upgrade --cua-bench report documents quantitative BEFORE vs AFTER gains, full swift test + --selftest + --drive-sim pass, docs synced, and committed
<!-- AC:END -->

## Implementation Notes

- Created `DesktopCommandPlanner.swift` & `AppSkillRegistry.swift`; wired `.desktopCommand` into `ConversationRouter`, `LiveCompanion`, and `CompanionManager` (zero-LLM execution + 15 s scroll repeat + lossless clipboard screenshot) and `AppSkillRegistry` into `TurnExecutionPlanner`, `ComputerUsePrompts`, `CompanionManager`, and `DriveAgentRun`.
- Verified `--cua-bench` Suite 4 jumped from **2/10 -> 10/10 PASS**; all 5 suites 100% PASS; recorded full BEFORE vs AFTER comparison in `docs/benchmarks/cua-hybrid-baseline.md`.
