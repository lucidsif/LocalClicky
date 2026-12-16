---
id: TASK-85
title: Fix Contact Form Filling Routing, Scroll Guidance & Concurrent Drive Observe Latency
status: Done
assignee: []
created_date: '2026-12-16T02:27:00Z'
updated_date: '2026-12-16T02:34:00Z'
labels:
  - computer-use
  - routing
  - performance
  - bugfix
dependencies: []
priority: high
ordinal: 85000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix form-filling failures and Drive step latency:
1. Expand `ComputerUseIntent.wantsComputerUse` so natural form-filling phrasings ("scroll down and fill out the contact form at the bottom", "fill out the form on this page", "complete the contact form", "go to the bottom and fill out...") route cleanly to `.computerUse` instead of falling through to `.screen` describe.
2. Ensure `DriveFastChoiceSelector.isEligible` excludes form-filling / scroll-to-bottom tasks immediately (`0 ms` fast-skip) so Drive never wastes `0.35 s` on a System-1 probe before multi-step form filling.
3. Parallelize `DriveAgentRun.observe()` (`pageState`, screenshot capture, and `interactiveElements` concurrently via `async let`) to cut per-step Drive overhead by `~250-500 ms`.
4. Add a concise off-screen scroll hint in `ComputerUsePrompts.systemPrompt` so the Drive model immediately scrolls down when a requested form ("at the bottom") isn't visible in the current `[e1]..[eN]` list.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Natural form-filling utterances (including scroll-then-fill and mid-sentence "fill out the contact form") route to .computerUse with unit tests
- [x] #2 DriveFastChoiceSelector fast-skips form/scroll/bottom tasks immediately without wasting System-1 round-trips
- [x] #3 DriveAgentRun.observe() runs screenshot capture, pageState, and AX interactiveElements concurrently via async let with 0 warnings/races
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate across `ComputerUseRouting.swift`, `DriveFastChoiceSelector.swift`, `ComputerUseRefIndex.swift`, `DriveAgentRun.swift`, and `ComputerUseUnifiedTests.swift` (`14/14` `ComputerUseUnifiedTests` PASS, `1440/1440` full `swift test` PASS).
