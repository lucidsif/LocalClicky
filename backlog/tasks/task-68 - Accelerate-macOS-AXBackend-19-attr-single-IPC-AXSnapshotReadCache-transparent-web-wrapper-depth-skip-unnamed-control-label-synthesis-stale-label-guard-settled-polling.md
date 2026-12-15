---
id: TASK-68
title: >-
  Accelerate macOS AXBackend: 19-attr single-IPC AXSnapshotReadCache,
  transparent web-wrapper depth skip, unnamed-control label synthesis,
  stale-label guard & settled polling
status: Done
assignee: []
created_date: '2026-12-15T07:04:46Z'
updated_date: '2026-12-15T07:41:00Z'
labels:
  - performance
  - accessibility
  - computer-use
dependencies: []
priority: high
ordinal: 68000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Port the highest-leverage pure-Swift macOS Accessibility breakthroughs from iFurySt/open-computer-use, trycua/cua, and vercel-labs/agent-desktop into LocalClickyActions without external binaries or TCC split: single-IPC AXUIElementCopyMultipleAttributeValues read cache with strict pre-read SecureTextField gate, 0-depth anonymous AXGroup wrapper skipping for Electron/Chrome, bounded descendant label synthesis for unnamed buttons/links, 1-IPC live stale-label guard before AXPress, PID+startTime Electron AX enablement, and settle-aware AX polling + layer-0 window-change diff replacing fixed sleeps.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 AXSnapshotReadCache batches attribute reads per node with strict SecureTextField gate before reading AXValue/AXSelectedText
- [x] #2 Anonymous non-actionable AXGroup wrappers consume 0 logical depth and unnamed pressable controls synthesize bounded descendant labels
- [x] #3 Live stale-label verification and PID+startTime Electron enablement + settle-aware polling replace fixed Drive sleeps
<!-- AC:END -->

## Implementation Notes

- Created `AXSnapshotReadCache.swift`, `AXLabelAndStaleGuard.swift`, `AXElectronEnabler.swift`, and `AXSettlePoller.swift` in `Sources/LocalClickyActions/`; wired into `AccessibilityActions.swift`, `ActionBackend.swift`, and `DriveAgentRun.swift`.
- Added `LocalClickyActionsTests` target in `Package.swift` with 24 deterministic offline unit tests in `Tests/LocalClickyActionsTests/AXBackendAccelerationTests.swift` (24/24 PASS in `0.004 s`), preserving `SendGuardTests` zero-focus/zero-event invariants.
