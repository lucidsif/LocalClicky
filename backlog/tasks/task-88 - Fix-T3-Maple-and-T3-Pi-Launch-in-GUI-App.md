---
id: TASK-88
title: Fix T3 Maple & T3 Pi Launch in GUI App (probeVersion cwd, GUI PATH Augmentation & Cold-Start Timeouts)
status: Done
assignee: []
created_date: '2026-12-16T02:52:00Z'
updated_date: '2026-12-16T02:56:00Z'
labels:
  - maple
  - pi-t3
  - bugfix
  - parity
dependencies: []
priority: high
ordinal: 88000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix root causes preventing T3 Maple (`pi-maple`) and T3 Pi (`pi-t3`) from working reliably when launched from `/Applications/LocalClicky.app`:
1. `FoundationPiRPCTransport.probeVersion` never set `process.currentDirectoryURL` — under LaunchServices GUI apps inherit `cwd = "/"`, causing `pi-maple`'s Seatbelt wrapper to reject `pi-maple --version` immediately.
2. `PiSecurityPolicy.sanitizedEnvironment` preserved macOS GUI app's minimal `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`) without augmenting `/opt/homebrew/bin`, `/opt/homebrew/sbin`, `/usr/local/bin`, and `~/.local/bin`, causing `pi-maple` / `pi-t3` subprocesses to miss `node`/`srt`/Homebrew binaries.
3. Cold-start probe/command timeouts (`5s` / `8s`) were too tight for initial `srt` + Node startup; raise defaults to `10s` / `15s` while keeping warm-session fast path unchanged.
4. `PiHarnessRuntime.resolvedMapleDirectory` checked directory existence without checking `PiSecurityPolicy.isAllowedMapleWorkingDirectory`, so a disallowed existing directory stored in `UserDefaults` would brick Maple instead of falling back cleanly to `~/code/LocalClicky`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 PiRPCTransport supports workingDirectory + environment on probeVersion (backward-compatible default extension), and FoundationPiRPCTransport sets process.currentDirectoryURL when provided
- [x] #2 FoundationPiRPCTransport augments minimal GUI PATH with ~/.local/bin, /opt/homebrew/bin, /opt/homebrew/sbin, /usr/local/bin, /usr/bin, /bin, /usr/sbin, /sbin without weakening stripped env var security policy
- [x] #3 PiHarnessClient.probe() passes workingDirectory + sanitized env and uses 10s probe timeout / 15s command timeout default; PiHarnessRuntime.resolvedMapleDirectory validates isAllowedMapleWorkingDirectory
- [x] #4 Unit tests in PiHarnessClientTests verify GUI PATH augmentation, probeVersion workingDirectory forwarding, and security env stripping with 0 regressions
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate in `PiHarnessClient.swift`, `PiProcessTransport.swift`, and `PiHarnessClientTests.swift` (`64/64` `PiHarnessClientTests` + `CrossBackendParityTests` PASS, `LocalClicky` build clean).
