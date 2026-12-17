---
id: task-116
title: "Fix Off-Screen Online Workflow Routing, WebReach Bot-Gate Fallback & Clean Drive CAPTCHA User Handoff"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - cua
  - routing
  - web-reach
  - ux
  - real-world
priority: high
---

## Description

Fix two real-world UX failures encountered when asking LocalClicky to help with an online task not currently open on screen (e.g., *"hey, go help me register online for a property in New York City with the HPD. There's an annual registration that needs to be done."*):
1. **Off-screen online tasks stalled on the current screen:** Add `"go help me "` lead-ins and online portal workflow detection (`register online`, `apply online`, `renew online`, `file online`, `sign up online`, `book online`) in `ComputerUseRouting.swift`, plus explicit off-screen `open_url` navigation guidance in `ComputerUsePrompts.systemPrompt` so Drive immediately navigates to the official portal or search page instead of saying *"I don't see anything on your page"*.
2. **CAPTCHA / bot-gate dead ends (without ever solving or bypassing CAPTCHAs):**
   - Add `CaptchaGateDetector` in `LocalBrainKit` detecting bot-gate / CAPTCHA pages cleanly.
   - In `WebReachTool`, reject bot-gate markdown from Jina/DuckDuckGo and fall back to official Bing RSS search (`?format=rss`, pure XML, no scraping CAPTCHA).
   - In `DriveAgentRun`, detect live CAPTCHA/human-verification gates in the browser AX tree at `0` LLM calls / `0` clicks and immediately surface a friendly `ask_user` handoff so the user completes verification in their browser and says `"continue"` to resume cleanly.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `"hey, go help me register online for a property in New York City with the HPD..."` and similar online registration/application/renewal/filing imperatives route to `.computerUse` while keeping questions (`"how do I register..."`) on `.text` / `.webReach`.
- [x] #2 `ComputerUsePrompts.systemPrompt` explicitly directs Drive to use `open_url` when the current screen is unrelated to an online task, and to immediately emit `ask_user` (never click/solve) on any CAPTCHA or human-verification gate.
- [x] #3 `CaptchaGateDetector` detects CAPTCHA/bot-gate text in both web markdown and Drive AX observations without false positives on normal pages.
- [x] #4 `WebReachTool` rejects bot-gate responses via `CaptchaGateDetector` and supports official Bing RSS XML search fallback (`bingRSSSearchURL` + `parseRSSSearchResults`).
- [x] #5 `DriveAgentRun` intercepts live browser CAPTCHA observations at `0` LLM calls with an immediate friendly `ask_user` handoff, and unit tests cover all cases cleanly.
<!-- AC:END -->

## Implementation Notes
- Added `Sources/LocalBrainKit/CaptchaGateDetector.swift` (`isBotGateWebContent`, `detectInObservation`, `userHandoffPrompt`).
- Updated `Sources/LocalBrainKit/ComputerUseRouting.swift` (`"go help me "` lead-in + `containsOnlinePortalWorkflowClause`) and `Sources/LocalBrainKit/ConversationRouter.swift` (`!isComputerUse` guard before `wantsWebReach` so interactive online workflows aren't hijacked by `.webReach`).
- Updated `Sources/LocalBrainKit/ComputerUseRefIndex.swift` (`ComputerUsePrompts.systemPrompt` off-screen `open_url` + CAPTCHA `ask_user` handoff rules), `Sources/LocalBrainKit/WebReachTool.swift` (rejects bot-gate markdown + Bing RSS XML fallback), and `Sources/LocalClicky/Agent/DriveAgentRun.swift` (`0`-LLM live browser CAPTCHA handoff).
- Added `Tests/LocalBrainKitTests/OnlineWorkflowAndCaptchaTests.swift`. Verified `1,530 / 1,530` `swift test` PASS, `CUABench` Suites 1–8 PASS, and `13 / 13` live Studio Broker E2E PASS.
