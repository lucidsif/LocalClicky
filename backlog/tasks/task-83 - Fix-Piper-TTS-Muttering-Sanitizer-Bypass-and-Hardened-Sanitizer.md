---
id: TASK-83
title: Fix Piper TTS Muttering (Sanitizer Bypass in SpeechSynthesisCoordinator & Hardened Sanitizer)
status: Done
assignee: []
created_date: '2026-12-16T02:27:00Z'
updated_date: '2026-12-16T02:35:00Z'
labels:
  - voice
  - tts
  - bugfix
dependencies: []
priority: high
ordinal: 83000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix the root cause of meaningless TTS muttering: `SpeechSynthesisCoordinator.speakText` ran `SpokenTextSanitizer.sanitize(text)` into `cleaned` but discarded `cleaned` and passed the raw unsanitized `text` to `speakEnglishText`, `speakBengaliText`, and `speakWithAppleFallback`. Route `cleaned` everywhere, add defense-in-depth sanitization inside `PiperSpeechSynthesisClient.speakText`, strip bracketed tags (`[POINT:...]`, `[SHAPE:...]`, `[e12]`) and JSON action blobs in `SpokenTextSanitizer.sanitize`, and tighten English Piper VITS `noise_scale`/`noise_scale_w` to `0.38`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SpeechSynthesisCoordinator passes sanitized cleaned text to Kokoro, Piper, Bengali VITS, and Apple fallback (never raw unsanitized text)
- [x] #2 PiperSpeechSynthesisClient applies SpokenTextSanitizer.sanitize as defense-in-depth and uses tighter English noise_scale/noise_scale_w (0.38)
- [x] #3 SpokenTextSanitizer strips bracketed control tags ([POINT:...], [SHAPE:...], [HIGHLIGHT:...], [e12]) and JSON action blocks with unit tests passing
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate across `SpeechSynthesizing.swift`, `PiperSpeechSynthesisClient.swift`, `SpokenTextSanitizer.swift`, and `SpokenTextSanitizerTests.swift` (`10/10` `SpokenTextSanitizerTests` PASS, `1440/1440` full `swift test` PASS).
