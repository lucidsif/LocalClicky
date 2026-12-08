---
id: TASK-17
title: >-
  Fix dropped maxTokens, unify vision model heuristics, retarget text-only
  failover prompts, and move JPEG capping off MainActor
status: Done
assignee:
  - '@hydrogen'
created_date: '2026-12-08T20:52:38Z'
updated_date: '2026-12-08T20:59:11Z'
labels:
  - performance
  - ux
  - consistency
dependencies: []
priority: high
ordinal: 17000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Thread maxTokens through InferenceChatRequest and OpenAICompatClient, unify LocalModels looksLikeVisionModelId across Studio and Pi, add TurnPromptPlanner retargetingForTextOnlyFailover so busy failover swaps vision prompts to selectedTextQuestionSystemPrompt, and move CompanionScreenCaptureUtility capped off MainActor
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 maxTokens reaches OpenAICompatClient JSON body for all turn roles and LocalModels looksLikeVisionModelId is shared by Studio and Pi
- [x] #2 Text-only failover swaps vision system prompt cleanly, JPEG capping runs off MainActor, and focused regression tests pass
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Unified LocalModels looksLikeVisionModelId, threaded maxTokens into OpenAICompatClient, added TurnPromptPlanner retargetingForTextOnlyFailover, moved JPEG capping off MainActor, and added 3 focused parity tests; all 1115 XCTests and selftest passing with 0 source warnings
<!-- SECTION:NOTES:END -->
