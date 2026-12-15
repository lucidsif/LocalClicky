---
id: TASK-76
title: >-
  Zero-Bloat Direct Voice Dictation & In-Place Selection Rewrite ("Hands-Free
  Writing")
status: Done
assignee: []
created_date: '2026-12-15T22:20:00Z'
updated_date: '2026-12-15T22:52:00Z'
labels:
  - voice
  - ux
  - accessibility
dependencies: []
priority: high
ordinal: 76000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add hands-free typing and in-place text rewriting right inside the existing Talk / Live Companion flow with zero extra windows or hotkeys:
1. `LocalClickyActions`: Add secure-gated `replaceSelectedText(_:pid:)` (direct `AXSelectedText` write with save-clipboard -> `Cmd+V` -> restore-clipboard fallback via `DriveInputExecutor`, strictly refusing `AXSecureTextField`).
2. `LocalBrainKit`: Add `VoiceWritingIntent` routing `"dictate / type <text>"` directly into the focused non-secure field at 0 LLM tokens, and `"rewrite / shorten / polish / fix grammar / translate selection ..."` to a quoted-data `SelectionRewritePrompt` (0-image parity across Studio Broker, T3 Pi, and T3 Maple, EN + বাংলা).
3. `LocalClicky`: Wire `.directDictate` and `.rewriteSelection` in `CompanionManager.swift` with instant replacement + crisp confirmation.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 VoiceWritingIntent cleanly detects direct dictation (0 LLM calls) and in-place selection rewrites without hijacking Q&A, Drive, or SendGuard
- [x] #2 Selected-text read/replace strictly refuses AXSecureTextField and preserves user clipboard on paste fallback
- [x] #3 Works identically across Studio Broker, T3 Pi, and T3 Maple (EN + বাংলা) with offline unit tests passing
<!-- AC:END -->

## Implementation Notes

- Created `VoiceWritingIntent.swift` & `VoiceWritingIntentTests.swift` (11/11 PASS); added `.directDictate` & `.rewriteSelection` routes to `ConversationRouter` and `LiveCompanionPolicy`.
- Extended `SelectedTextReader` with `hasNonEmptySelection()` and `insertOrReplaceFocusedText(_:)` (direct `AXSelectedText` write with clipboard-preserving `Cmd+V` fallback, strictly gated by `AXSecureFieldGate`), and wired both zero-bloat flows in `CompanionManager` across all 3 engines.
