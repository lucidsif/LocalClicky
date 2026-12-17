---
id: task-105
title: "SMAppService.loginItem TCC Responsible-Process Smoke Spike (Mizan.app vs MizanScreenHelper.app)"
status: In Progress
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - macos
  - security
  - tcc
  - smappservice
  - mizan-prep
dependencies:
  - task-104
priority: high
---

## Description

Build a self-contained, repeatable smoke spike (`scripts/spike-smappservice-tcc.sh`) that compiles and signs a minimal `MizanSpike.app` (`com.mirat.mizan.spike`) embedding `Contents/Library/LoginItems/MizanScreenHelperSpike.app` (`com.mirat.mizan.screen-helper.spike`), defaults safely to `--build-only`, prints both `codesign -dr -` Designated Requirements (for MDM PPPC), and provides `--run` (launchd `SMAppService.loginItem`), `--run-direct-spawn` (negative control where parent directly spawns helper), and `--cleanup` (unregisters login item, runs `tccutil reset` for ScreenCapture & Accessibility on both bundle IDs, and removes staging files) to verify on macOS 15.8.4+ (Sequoia / macOS 26) that `tccd` attributes `ScreenCapture` and `Accessibility` strictly to `com.mirat.mizan.screen-helper.spike` with zero entries on parent `com.mirat.mizan.spike`.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `scripts/spike-smappservice-tcc.sh` builds both `MizanSpike.app` and nested `Contents/Library/LoginItems/MizanScreenHelperSpike.app` cleanly with Swift 6 / Xcode toolchain (defaulting safely to `--build-only`).
- [x] #2 Signs inside-out (`MizanScreenHelperSpike.app` first, then `MizanSpike.app`), auto-preferring Developer ID Application identity (with `--identity` override or local cert fallback), and verifies `codesign --verify --deep --strict` + outputs `codesign -dr -` MDM PPPC requirements.
- [ ] #3 Live host verification on macOS 15.8.4+: `--run` (launchd `SMAppService.loginItem`) attributes ScreenCapture & Accessibility strictly to helper (`ppid=1`), `--run-direct-spawn` documents the negative-control contrast, and `--cleanup` unregisters, runs `tccutil reset` on both bundle IDs, and removes staging files.
- [x] #4 Verified `--build-only` end-to-end inside sandbox with zero errors; documented exact host-Mac verification commands for live Keychain / `tccd` validation.
<!-- AC:END -->

## Implementation Notes
- Created executable `scripts/spike-smappservice-tcc.sh` defaulting to `--build-only` (with explicit `--run`, `--run-direct-spawn` negative control, `--cleanup` with `tccutil reset` for ScreenCapture & Accessibility on both bundle IDs, `--identity`, and `--out-dir`).
- Verified `--build-only` cleanly compiles both binaries for `macos14.0+`, signs inside-out, passes `codesign --verify --deep --strict`, prints `codesign -dr -` Designated Requirements, and passes `otool -L` parent zero-TCC Mach-O check (`ScreenCaptureKit`/`ApplicationServices` absent from `MizanSpike`).
- Awaiting owner live host run on macOS 15.8.4: `./scripts/spike-smappservice-tcc.sh --run` (and optional `--cleanup && --run-direct-spawn`), finishing with `./scripts/spike-smappservice-tcc.sh --cleanup`.
