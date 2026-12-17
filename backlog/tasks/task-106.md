---
id: task-106
title: "Stage 2 Foundation (HOLD for Blueprint): Mir'at Design System v3 SwiftUI Tokens & First-Class VoiceOver Accessibility"
status: In Progress
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - ui
  - design-system
  - accessibility
  - voiceover
  - mizan-stage2
  - hold
dependencies:
  - task-104
  - task-105
priority: high
---

## Description

> **HOLD GATE:** Do **NOT** begin building production `Mizan.app` UI screens until Opus Lead Designer delivers the Stage 2 SwiftUI blueprint and the owner signs off.

When Stage 2 unlocks (after `task-104` SwiftPM cleanup/refactor and `task-105` live macOS 26 `SMAppService.loginItem` TCC spike verification), enforce both mandatory owner requirements across all `Mizan.app` surfaces (Notch, Side Companion, Full Workspace, and zero-TCC Confirm Helper):

### 1. Mir'at Design System v3 Parity (`MiratTokens` / `MiratTheme` SwiftUI Module)
- Source of truth: `~/code/mirat/engine/web/dashboard_assets/mirat-tokens.css` (from `mirat-design-system-v3`).
- Native SwiftUI `Mizan.app` must **not** look like a separate generic app — Mac, Mobile PWA, and Web must share one unmistakable visual language.
- Mirror exact tokens into a shared zero-TCC SwiftUI `MiratTokens` / `MiratTheme` module:
  - **Light:** parchment `#f4efe6`, sunken `#efe9dd`, card `#fbf8f0`, ink `#181818`, accent `#5e7a7c`, danger `#8c3f25`
  - **Dark:** `#0e0e10`, `#1a1714`, `#ede7da`, `#8fb0b2`, `#ee9a80`
  - **Typography & Semantics:** Cormorant Garamond + Inter + Amiri typography + status washes.
- Shared across Notch, Side Companion, Full Workspace, and Confirm Helper.

### 2. First-Class Accessibility Across All Modalities (Especially Blind / VoiceOver Users)
- **Native macOS VoiceOver:**
  - Clear accessibility landmarks and rotor headings.
  - Logical focus order and deterministic focus return after sheets/readback.
  - Concise `NSAccessibility` announcements without chatter.
  - Zero color-only or glyph-only meaning.
  - Seamless Voice Conversation + Touch ID readback flow.
- **Broad General Accessibility:**
  - Dynamic Type scaling without clipping.
  - Light/Dark + Increase Contrast support.
  - Full keyboard navigation + Switch/Voice Control labels.
  - Real-time captions/transcript + full text parity in Voice Mode (never audio-only).
  - Reduce Motion honored everywhere.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Stage 2 SwiftUI blueprint approved by owner before production UI files are created.
- [ ] #2 Zero-TCC `MiratTokens` / `MiratTheme` SwiftUI module mirrors `mirat-tokens.css` (light, dark, typography, status washes) across Notch, Side Companion, Full Workspace, and Confirm Helper.
- [ ] #3 Native macOS VoiceOver audit passes landmarks, rotor headings, logical focus order/return, concise announcements, zero color/glyph-only meaning, and Voice Conversation + Touch ID readback.
- [ ] #4 General accessibility audit passes Dynamic Type, Light/Dark + Increase Contrast, keyboard + Switch/Voice Control labels, live captions/transcript parity in Voice Mode, and Reduce Motion.
<!-- AC:END -->

## Implementation Notes
- 2026-12-17: Stage 2 SwiftUI blueprint drafted for owner review: `docs/plans/mizan-stage2-blueprint.html` (private artifact https://claude.ai/artifact/F7H9j8J1AXqY1PxGi6DQg5). It has 5 open decisions: first build scope, colour mechanism, status tokens, collapse focus, Touch ID proof. Accessibility lead corrections are folded in. No Mizan source code exists yet. AC #1 waits on the owner's response and on the TASK-105 live spike.
