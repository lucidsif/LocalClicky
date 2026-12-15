---
id: TASK-75
title: >-
  Native AXMenuBar Direct Menu Execution + drag(from:to:) & hover() Drive
  Primitives (Zero UI Footprint)
status: Done
assignee: []
created_date: '2026-12-15T22:20:00Z'
updated_date: '2026-12-15T22:43:00Z'
labels:
  - computer-use
  - accessibility
  - performance
dependencies: []
priority: high
ordinal: 75000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Zero-UI backend capability upgrade for Drive accuracy and speed:
1. `LocalClickyActions`: Add `menuBarItems(pid:budget:)` and background-safe `pressMenuItem(path:pid:)` traversing `kAXMenuBarAttribute` -> `AXMenuBarItem` -> `AXMenu` -> leaf `AXMenuItem` (skipping disabled items, respecting `SendGuard` on menu leaves).
2. `LocalBrainKit`: Extend `AgentAction` with `.menu(path: String)`, `.drag(fromX: Int, fromY: Int, toX: Int, toY: Int, label: String)`, and `.hover(x: Int, y: Int, ref: String?, label: String)` across `ActionAdapter`, `RiskGate`, `DriveCards`, `AgentLoop`, and `ComputerUsePrompts`.
3. `LocalClicky`: Add `DriveInputExecutor.drag(from:to:)` (interpolated `leftMouseDown` -> `leftMouseDragged` -> `leftMouseUp` tagged with `InputInterlock.agentEventTag`) and `DriveInputExecutor.hover(at:)`, and wire `.menu`, `.drag`, and `.hover` in `DriveAgentRun.swift`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AXBackend traverses AXMenuBar and invokes enabled leaf menu items via AXPress while honoring SendGuard and RiskGate
- [x] #2 ActionAdapter, RiskGate, DriveCards, AgentLoop, and DriveAgentRun support .menu, .drag, and .hover with tagged CGEvent input
- [x] #3 Offline unit tests cover menu parsing/gating, drag/hover parsing/risk, and menu path matching with zero regressions
<!-- AC:END -->

## Implementation Notes

- Created `Sources/LocalClickyActions/AXMenuBarActions.swift` & `Tests/LocalClickyActionsTests/AXMenuBarActionsTests.swift` (12/12 PASS; `SendGuardTests` 10/10 PASS).
- Added `.menu`, `.drag`, `.hover` across `AgentAction`, `ActionAdapter`, `RiskGate`, `DriveCards`, `DriveMode`, `DriveLoopGuard`, `DriveInputExecutor`, and `DriveAgentRun`. Verified `1,394/1,394` tests PASS.
