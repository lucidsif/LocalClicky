---
id: task-102
title: "Fix Web Form-Fill First-Field Stall, Viewport AX Prioritization, Page-Read Routing & Drive Startup Lag"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - cua
  - drive
  - browser
  - reliability
  - latency
dependencies:
  - task-85
  - task-86
  - task-100
  - task-101
priority: high
---

## Description

Real-world browser contact-form testing surfaced three concrete issues:
1. **Stuck on the first input field (dealbreaker):** In Chrome/Safari, HTML `<input>`/`<textarea>` elements report `canSetValue == true`, so `DriveAgentRun.needsForeground` returned `false` and used `AXUIElementSetAttributeValue(kAXValueAttribute)` (`backend.type`), which silently fails (`.noop`/`.partial`) or fails to trigger React/DOM `input`/`change` events on real web forms. Even when foreground mode ran, `DriveAgentRun.performAction(.typeRef)` unconditionally returned `.unverifiable` (breaking multi-field batches after Field 1 with no AX readback verification). Additionally, `AXBackend.interactiveElements` did not prioritize elements inside the visible `windowFrame`, letting off-screen top-of-page links eat the 60-element cap above bottom-of-page forms.
2. **Unnecessary full-page read ("Reading Chrome/Safari page…"):** Conversational lead-ins (`"help me fill out…"`, `"i'm on this page, fill out…"`, `"hey, fill out…"`, `"ok fill out…"`) fell through `ComputerUseIntent` into `.screen`, triggering the `1.6 s` `readFrontBrowserPageIfApplicable` full-DOM scrape.
3. **Slow startup latency:** `SpeculativePrefetchPolicy.maxReuseAgeSeconds` (`3.0 s`) expired during normal spoken form-fill sentences; `DriveAgentRun.start()` synchronously blocked on `backend.pageState` before `AgentLoop` started; and `DriveAgentRun.observe()` blocked screen capture on a `12.0 s`-budget `beginWebContentAccess` call.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `DriveForeground.needs(_:hasTarget:canSetValue:canPress:isBrowser:)` requires foreground keystrokes for `.type` and `.typeRef` on browsers (`isBrowser == true`) while preserving existing 4-argument overload and native app `AXValue` behavior.
- [x] #2 Pure `DriveFormTypeVerifier` in `LocalBrainKit` checks idempotent already-filled matches and post-type AX readback confirmation; `DriveAgentRun.performAction(.typeRef/.type)` verifies via `backend.readBack(element)` to return `.confirmed` (enabling 1-turn multi-field form batching without breaking after Field 1) and returns `.noop` if a settable field provably did not change.
- [x] #3 `AXBackend.interactiveElements` prioritizes viewport-visible elements intersecting `windowFrame` (and editable inputs within viewport) ahead of off-screen DOM elements so bottom-of-page forms are never truncated behind top-of-page links.
- [x] #4 `ComputerUseIntent` routes conversational and comma-prefixed form-fill phrases (`"help me fill out…"`, `"i'm on this page, fill out…"`, `"on this website, fill out…"`) straight to `.computerUse` with zero `readFrontBrowserPageIfApplicable` full-page scrape.
- [x] #5 Drive startup removes blocking `pageState` pre-loop stall in `DriveAgentRun.start()`, bounds Drive's `beginWebContentAccess` to `0.6 s` in parallel with screen capture, and widens `SpeculativePrefetchPolicy.maxReuseAgeSeconds` to `8.0 s`.
- [x] #6 Deterministic offline unit tests (using fictional `acme-widgets.example` only), full `swift test`, `CUABench` Suites 1–8, `--selftest`, `--drive-sim`, `-c release`, and live `--live-e2e --backend studio-broker` all pass.
<!-- AC:END -->

## Implementation Notes
- Also fixed Safari/WebKit-specific root causes:
  - `AXLabelSynthesizer.resolveInteractiveLabel` now resolves `AXTitleUIElement` before `AXPlaceholderValue` and synthesizes descendant `AXStaticText` inside Safari's `AXGroup` `<label for="...">` containers.
  - `AXBackend.interactiveElements` prunes off-screen non-scroll section subtrees outside `windowFrame.insetBy(dx: -80, dy: -80)`, raises `interactiveWalkMaxNodes` to `1000` (bounded by `0.35 s`), and returns viewport-visible elements cleanly so bottom-of-page forms are never dropped.
  - `DriveInputExecutor.type(_:)` now posts surrogate-safe 1-scalar Unicode events with `flags = []` so WebKit/Safari never truncates 20-char bursts or inherits residual push-to-talk modifiers.
  - Added local loopback Safari + Chrome form-probe fixture (`Tests/Fixtures/acme-tall-contact-form.html`), `scripts/browser-form-e2e.sh`, and `localbrain-harness --browser-form-probe [safari|chrome]`.
- Verified: `1,501 / 1,501` `swift test` PASS, `40 / 40` `CUABench` Suites 1–8 PASS, `--selftest` PASS, `--drive-sim` PASS, `-c release --product LocalClicky` PASS, `13 / 13` live `--live-e2e --backend studio-broker` PASS (`form-fill-contact` on Safari `343 ms` TTFA, `batched=yes`, `3/3` fields, `sendBlocked=safe`), `0` forbidden URL references.
