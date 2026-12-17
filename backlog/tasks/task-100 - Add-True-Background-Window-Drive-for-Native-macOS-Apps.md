---
id: TASK-100
title: Add True Background-Window Drive for Native macOS Apps Without Stealing Focus or Cursor
status: Done
assignee: []
created_date: '2026-12-16T18:30:00Z'
updated_date: '2026-12-16T20:09:00Z'
labels:
  - computer-use
  - drive
  - macos
  - background-mode
  - safety
dependencies:
  - TASK-99
priority: high
ordinal: 100000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Implement opt-in / automatic **non-intrusive Background-Window Drive** for native macOS AppKit, SwiftUI, and Mac Catalyst apps so LocalClicky can operate on Finder, Notes, Mail, Preview, Settings, Calculator, or Calendar while the user keeps typing in another app (`0` pointer moves, `0` front-app steals), adapting the verified MIT Swift techniques from `Mars-CRM-Agent/OpenSkydive` (`native/Sources/OSDNative/`):

1. **Single-Window Capture + `WindowCache` (`30 s` TTL):**
   - Use `SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: scWin), configuration: ...)` with `ignoreShadowsSingleWindow = true` and `showsCursor = false`.
   - Cache `SCWindow` lookup by `CGWindowID` (`30 s` TTL, invalidated on capture error with 1 fresh retry) to eliminate the ~`130 ms` `SCShareableContent` enumeration tax, while always reading live bounds via `CGWindowListCopyWindowInfo`.
2. **Working Background Pointer, Scroll & Keyboard Injection (`LocalClickyActions`):**
   - **Clicks:** Construct via `NSEvent.mouseEvent(..., windowNumber: winID, ...)` with AppKit compensated Y (`primaryScreenHeight - localYTopLeft`) -> `.cgEvent` -> set `.eventTargetUnixProcessID` and fields `91`/`92` -> `.postToPid(pid)` with `.mouseMoved` (`8 ms`) + `22 ms` hold before `mouseUp`.
   - **AX Tree Hit-Testing:** Match `AXWindow` by `_AXUIElementGetWindow == windowID` (never `AXUIElementCopyElementAtPosition` on occluded windows) with bounded BFS (`0.4 s` msg timeout, `300` nodes, depth `16`, `0.65 s` deadline) and `AXPress`/`AXConfirm`/`AXShowMenu`.
   - **Background Scroll:** Because `CGEvent.postToPid` drops `scrollWheel` on background windows, walk ancestors for `AXScrollArea` and adjust `kAXVerticalScrollBarAttribute`/`kAXHorizontalScrollBarAttribute` `kAXValueAttribute` or trigger `AXScroll*ByPage`; emit `.needsFocus` fallback otherwise.
   - **Background Typing & Focus Restoration:** Use `kAXSelectedTextAttribute` for multi-line `AXTextArea` (full Unicode/newlines without focus), `NSEvent.keyEvent(..., windowNumber: winID)` + `keyboardSetUnicodeString` + `postToPid`, and restore prior frontmost app if a non-sheet action accidentally steals focus.
3. **Automatic Foreground Fallback & App Safety Guards:**
   - Detect Electron/CEF (`Electron Framework.framework` / `Chromium Embedded Framework.framework`), browsers, and PencilKit canvases (`Notes`/`Freeform` drawing) and fall back cleanly to foreground Drive with existing `RiskGate` + `SendGuard` + `AXSecureFieldGate`.
   - Add an explicit read-only **Account-Security App Guard** (starting with WeChat `com.tencent.xinwechat`) that refuses synthesized keyboard/pointer input upfront while still allowing read-only screen observation & OCR.
   - Optional subtle window-sharing / Drive HUD badge indicating which background window is active.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Single-window SCScreenshotManager capture with 30 s WindowCache and live CGWindowList bounds works on occluded/background native windows without stealing focus
- [x] #2 LocalClickyActions supports background NSEvent->CGEvent postToPid clicks (compensated Y + holdMs), AXWindow tree hit-testing, AXScrollArea background scrolling, and AXSelectedTextAttribute Unicode typing
- [x] #3 Electron, browser, and canvas apps automatically fall back to foreground Drive without double-typing or silent drops; WeChat (com.tencent.xinwechat) is enforced read-only before any action executes
- [x] #4 Unit tests cover coordinate compensation, WindowCache invalidation, Electron/WeChat guard classification, and background-to-foreground fallback policy; existing 1,450+ tests remain 100% green
<!-- AC:END -->

## Implementation Notes
- Enforced `LocalClickyActions`'s zero-synthetic-event boundary (`SendGuardTests.testTheActionLayerPostsNoKeyOrMouseEvents` 100% green): pure-AX & ScreenCaptureKit primitives (`BackgroundWindowResolver`, `BackgroundWindowScroll`, `BackgroundWindowAXText`, `WindowCacheTTLTable`, `BackgroundWindowCaptureCache` with live-bounds retry) live in `Sources/LocalClickyActions/BackgroundWindowActions.swift`, while `NSEvent -> CGEvent.postToPid` background pointer/keyboard injection lives in `Sources/LocalClicky/Agent/BackgroundInputExecutor.swift`.
- Hardened per Neon review: zero unconsented foreground focus-steal on `.needsFocus` when `!foreground`, live window bounds re-validation in `resolveBackgroundWindowInfo`, WeChat read-only refusal before `.hover` in `RiskGate`, and AX timeout security refusal in `backgroundTypeSelectedText`.
- Verified with `BackgroundWindowActionsTests` (`8/8` PASS), `CUABench` Suite 7 (`4/4` PASS), and `-c release --product LocalClicky`.
