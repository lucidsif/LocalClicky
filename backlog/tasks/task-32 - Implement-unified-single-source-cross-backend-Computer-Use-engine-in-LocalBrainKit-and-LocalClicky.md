---
id: TASK-32
title: >-
  Implement unified single-source cross-backend Computer Use engine in
  LocalBrainKit and LocalClicky
status: Done
assignee: []
created_date: '2026-12-11T07:02:44Z'
updated_date: '2026-12-11T07:21:53Z'
labels:
  - feature
  - computer-use
  - security
dependencies: []
priority: high
ordinal: 32000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Extend shared AgentAction, ActionAdapter, RiskGate, AgentLoop, DriveMode, AXBackend, and DriveAgentRun with: (1) AX-ref indexed element map ([e1]..[eN]) so both vision VLMs and text-only pi-maple can reliably inspect and act on macOS apps and browser tabs; (2) unified deterministic tool actions (openURL, openApp, clickRef, typeRef) alongside existing click/type/key/scroll/wait/done; (3) text-only AX-driven Drive capability (allowing pi-maple to run computer use safely without vision); (4) natural voice-triggered multi-step Computer Use routing with strict RiskGate + SendGuard protection.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Single shared AgentLoop + ActionAdapter + RiskGate + DriveAgentRun handles vision models (image + AX refs) and text-only models like pi-maple (AX refs only, 0 images) identically
- [x] #2 AXBackend indexes interactive elements with stable per-step [eN] refs and executes clickRef/typeRef in background AX first with safe foreground fallback
- [x] #3 RiskGate enforces ironclad safety (SendGuard never sends email/messages, no shell/AppleScript, no blocked system/password apps, consent cards for risky actions)
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
AXBackend interactiveElements(pid:budget:) implemented in ActionBackend.swift and AccessibilityActions.swift (bounded BFS, secure-field skipping, reading-order sort, clipped text values).

Wired single-source hybrid Vision+AX and text-only pi-maple AX-only Computer Use across AgentAction, ActionAdapter, RiskGate, AgentLoop, DriveMode, DriveCards, ComputerUseRefIndex, ComputerUseRouting, AXBackend, DriveAgentRun, CompanionManager, CompanionPanelView, and --drive-sim.
<!-- SECTION:NOTES:END -->
