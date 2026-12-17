---
id: task-111
title: "Designer-Led Simplification of Menu-Bar Popover & Dedicated macOS Settings Window"
status: To Do
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - ux
  - design
  - swiftui
  - settings
  - accessibility
dependencies:
  - task-106
priority: high
---

## Description

Owner feedback: `Sources/LocalClicky/Panel/CompanionPanelView.swift` (~4,000 lines) has grown overly complex and clunky ("looks like something designed by engineers, not designers"). Redesign the menu-bar popover and configuration experience with Opus Lead Designer (`3e13c388-4cf3-4462-a440-e80cb7849afb`) and Claude Opus Lead (`c512b4a2-3e96-4040-a1d8-1e4615433a03`) so it feels calm, intuitive, and designer-crafted while keeping every important parameter configurable:

1. **Calm, Glanceable Menu-Bar Popover (Everyday Surface Only):**
   - Live status & quick actions (Voice / Live Companion, Advocate / Answer Cue mode, Chat Notch).
   - 1-click Runtime Mode (`100% Local` | `100% Maple` | `Hybrid`) and active model summary.
   - Quick language switch (`English (Fast)` vs on-demand `বাংলা` / `Auto`).
   - Clean `Settings… (⌘,)` button to open the full configuration window — no raw URLs, nested developer drawers, or dense inline diagnostics in the popover.
2. **Dedicated Native macOS Settings Window (`⌘,`) with Progressive Disclosure:**
   - Sidebar-navigated tabs:
     - **General & Mode:** `100% Local` / `100% Maple` / `Hybrid`, shortcuts, Launch at Login, Notch & overlay toggles.
     - **Models & Profiles:** Per-role Chat / Vision / Pointing / Drive model selection, custom Model Profiles (`ModelCreatorSheet`).
     - **Voice & Languages:** English-first ANE default, on-demand Bengali (`বাংলা`) toggle & voice pack status, STT/TTS engine pickers, Hold vs Tap-to-Talk, Full-Duplex barge-in.
     - **Advocate & Answer Cue:** Mode (`Coach` / `Answer Cue` / `Both`), brief/preset, Personal Quick Facts, Our-Side Voiceprints enrollment, call audio toggle.
     - **Computer Use & Routines:** Drive trust policy (`Always in <App>`), dry-run, interlock sensitivity, adaptive capture (`1024px` fast default), App Skills folder, custom `shortcuts.md` voice routines.
     - **Advanced & Diagnostics:** Studio Broker / Speech Server / System-1 URLs, Maple working directory, latency & health diagnostics.
3. **Design System & Accessibility Parity:**
   - Aligns with Mir'at Design System v3 (`mirat-tokens.css` → `MiratTokens` / `MiratTheme`) and first-class macOS VoiceOver, keyboard navigation, Dynamic Type, Increase Contrast, and Reduce Motion (`task-106`).

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Opus Lead Designer (`3e13c388-4cf3-4462-a440-e80cb7849afb`) delivers the simplified menu-bar popover + Settings window UX spec / blueprint covering every configurable parameter (drafted as §12 in `MIZAN-UX-SPEC.md`; awaiting accessibility lead review before `c512b4a2` builds).
- [ ] #2 Menu-bar popover shows only calm everyday controls with zero raw URL inputs, per-role matrix sprawl, or engineer diagnostic clutter.
- [ ] #3 All power-user parameters remain 100% configurable inside a clean, native macOS Settings window (`⌘,`) with logical tabs and progressive disclosure.
- [ ] #4 Full VoiceOver landmarks, rotor headings, keyboard navigation, Light/Dark + Increase Contrast, and Dynamic Type verified.
<!-- AC:END -->
