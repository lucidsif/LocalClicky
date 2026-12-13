---
id: TASK-53
title: >-
  Fix end-to-end Bengali (বাংলা) STT, TTS, language switching, and prompt
  enforcement across Talk, Live Companion, and Advocate
status: Done
assignee: []
created_date: '2026-12-13T04:23:19Z'
updated_date: '2026-12-13T04:32:43Z'
labels:
  - bug
  - voice
  - bengali
  - testing
dependencies: []
priority: high
ordinal: 53000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Fix all 7 empirically verified root causes breaking smooth Bengali conversation: (1) sherpa-onnx v1.13.3 RemoveInvalidUtf8Sequences erasing all Bengali byte-BPE tokens via PUA byte-escape shadow tokens + UTF-8 reassembly, (2) sherpa-onnx 6-tok/s truncation on Bengali via trailing silence padding, (3) SherpaOnnxOfflineRecognizerSetConfig in-place language switching + Auto-mode non-EN/BN re-decode as bn, (4) natural 'respond to me in Bangla' detection + automatic mode persistence across turns, (5) strong Bengali system + user-turn enforcement across Studio Broker / T3 Pi / T3 Maple, (6) Bengali VITS token normalization for digits 7/9/0-9 and punctuation, and (7) local zero-LLM Bengali voice regression tests and docs.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SherpaWhisperTranscriptionProvider escapes non-UTF8 byte-BPE tokens, pads trailing silence for non-English/auto decodes, switches Whisper language in-place via SherpaOnnxOfflineRecognizerSetConfig, and re-decodes non-en/bn Auto results as bn
- [x] #2 SpokenLanguageDetector recognizes natural 'respond/reply/answer/speak to me in Bangla/Bengali' phrases, distinguishes persistent conversation language switches, and persists Bengali across turns in CompanionManager
- [x] #3 TurnPromptPlanner and all chat/web/stage/showText paths enforce strict Bengali Unicode script replies (no English or Romanized Banglish) without altering pinned English or inkDescribe prompts
- [x] #4 Bengali VITS TTS normalizes unsupported digits (৭/৯/0-9) and punctuation cleanly without skipping characters
- [x] #5 All unit tests, --selftest, --drive-sim, and local CPU Bengali TTS->Whisper round-trip probe pass with zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Fixed all 7 empirically verified root causes: (1) WhisperTokenUTF8Bridge PUA shadow tokens.txt escaping + UTF-8 reassembly bypassing sherpa-onnx v1.13.3 RemoveInvalidUtf8Sequences wipeout on Bengali byte-BPE tokens; (2) paddedSampleCountForWhisper trailing silence padding bypassing sherpa-onnx 6 tok/s truncation cap; (3) in-place SherpaOnnxOfflineRecognizerSetConfig language switching + Auto-mode single bn retry on non-en/bn or Devanagari output; (4) natural 'respond to me in Bangla' detection + automatic spokenLanguageMode persistence + instant standalone confirmation + Romanized Banglish detection + 3-turn sticky Bengali; (5) dual-boundary Bengali Unicode enforcement (system + user-turn reminder) across Studio Broker/T3 Pi/T3 Maple; (6) SpokenTextSanitizer.prepareForBengaliVITS normalizing Bengali 7/9, ASCII digits, and punctuation for vits-coqui-bn-custom_female; (7) docs updated and verified offline with 1,267/1,267 swift tests, --selftest, --drive-sim, and local CPU Bengali TTS->Whisper round-trip probe.
<!-- SECTION:NOTES:END -->
