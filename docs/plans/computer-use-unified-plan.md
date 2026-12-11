# Unified Cross-Backend Computer Use Plan (`TASK-31`–`TASK-33`)

## Goals
1. **Single source of truth**: One shared `AgentLoop` → `ActionAdapter` → `RiskGate` → `DriveAgentRun` → `AXBackend` pipeline across **Studio Broker**, **T3 Pi**, and **text-only T3 Maple**, reachable from both the Drive shortcut (`Shift+Control+Space`) and multi-step voice commands on push-to-talk (`Control+Option`).
2. **AX-first hybrid architecture** (informed by modern macOS AX-centric / Screen2AX / indexed-ref patterns and Clicky's native Swift + ScreenCaptureKit + AXUIElement stack):
   - Every `observe()` step harvests an indexed interactive Accessibility element table (`[e1]..[eN]`) with live `AXUIElement` handles, roles, labels, values, and CG frames in reading order.
   - **Vision backends (Studio Broker / T3 Pi VLMs)** receive **both** the screenshot JPEG and `[e1]..[eN]` AX refs (preferring fast, background-safe `click_ref` / `type_ref`, falling back to `click(x,y)` on canvas or unlabeled UI).
   - **Text-only backends (`pi-maple`)** skip screenshot capture (0 images) and drive macOS apps + browser pages deterministically through `[e1]..[eN]` AX refs + `open_app` / `open_url` / `key` / `scroll` / `wait` / `ask_user` / `done`.
3. **Zero regressions & ironclad safety**:
   - Preserve 100% of existing `AgentAction`, `ActionAdapter`, `RiskGate`, `SendGuard`, `AgentLoop`, `DriveCards`, and `LocalPrompts.agentSystem` contracts and unit tests.
   - Never allow shell/bash/AppleScript (`ActionAdapter.refusedChannels`), never touch blocked system/password apps or `AXSecureTextField`s, always gate `SendGuard` labels / `submit` / cross-app / cross-host / `open_app` / foreground actions behind consent cards, and stop immediately on Escape, user keys, or 12 pt mouse movement.

## Shared Components

| Layer | Files | Additions |
|---|---|---|
| Pure Action & Ref Index (`LocalBrainKit`) | `AgentAction.swift`, `ActionAdapter.swift`, `ComputerUseRefIndex.swift` (new) | Additive `.clickRef(ref:label:)` and `.typeRef(ref:text:into:)`; parses `click_ref`/`type_ref` and `click`/`type` with `"ref":"eN"`; pure `AXIndexedElement` + `ComputerUseRefFormatter` (`[e1] button "Compose"`, diffing/clipping with 3,600-char text-only budget while preserving `DriveSettings.maxSummaryCharacters = 1500`). |
| Safety & Loop (`LocalBrainKit`) | `RiskGate.swift`, `AgentLoop.swift`, `DriveMode.swift`, `ComputerUseRouting.swift` (new) | `RiskGate` treats `.clickRef`/`.typeRef` identically to `.click`/`.type` (same `SendGuard`, payment/delete refusal, submit/first-action/cross-app ask). `AgentLoop` includes `.clickRef`/`.typeRef` in `hasTarget`/`actedApps` and adds optional `systemPromptOverride` (defaulting to `LocalPrompts.agentSystem`). `DriveModelGuard.allowsComputerUse(...)` permits text-only AX-driven models alongside vision models. `ComputerUseIntent` detects multi-step agent requests for `.computerUse` without stealing any existing single-shot deterministic route. |
| Accessibility Action Layer (`LocalClickyActions`) | `ActionBackend.swift`, `AccessibilityActions.swift` | `interactiveElements(pid:budget:)` BFS over focused window + browser `AXWebArea` returning reading-ordered interactive `ScreenElement` handles (skipping secure fields). |
| App Integration (`LocalClicky`) | `DriveAgentRun.swift`, `CompanionManager.swift`, `CompanionPanelView.swift` | `DriveAgentRun` builds `[e1]..[eN]` ref map in `observe()`, skips JPEG when `!isVisionCapable`, resolves `.clickRef`/`.typeRef` via `indexedElements[ref]`, focuses + types if `!canSetValue` or foreground. `CompanionManager` routes `.computerUse` directly into the shared `handleDriveTranscript(...)` runner. `CompanionPanelView` allows selecting either `Vision + AX` or `AX-only` (including `pi-maple`) models for Drive/Computer Use. |
| Verification (`Tests` + `localbrain-harness`) | `ComputerUseUnifiedTests.swift` (new), `localbrain-harness/main.swift` | Comprehensive unit, parity, safety, and scripted end-to-end tests for both text-only Maple AX-ref runs and hybrid Studio Vision+AX runs, plus `--drive-sim` covering both vision and text-only AX-ref multi-step workflows (zero live calls to Studio Broker). |
