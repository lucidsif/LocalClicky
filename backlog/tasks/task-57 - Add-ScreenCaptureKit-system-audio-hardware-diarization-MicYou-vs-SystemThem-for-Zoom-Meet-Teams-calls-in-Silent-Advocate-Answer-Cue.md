---
id: TASK-57
title: >-
  Add ScreenCaptureKit system-audio hardware diarization (Mic=You vs
  System=Them) for Zoom/Meet/Teams calls in Silent Advocate & Answer Cue
status: Done
assignee: []
created_date: '2026-12-13T05:12:15Z'
updated_date: '2026-12-13T05:30:57Z'
labels:
  - feature
  - voice
  - audio
  - advocate
dependencies: []
priority: high
ordinal: 57000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Build true dual-world speaker diarization for BOTH real-world microphone conversations and virtual calls (Zoom, Google Meet, Teams, FaceTime), replacing the manual '1st = You' and 'Swap You/Them' heuristic: (1) Virtual calls via macOS ScreenCaptureKit SystemAudioListener capturing system audio alongside the mic (hardware-exact Mic=You vs System Audio=Counterparty even on headphones) plus CallEchoDeduplicator for laptop speakers; (2) Real-world room diarization via sherpa-onnx's built-in neural SherpaOnnxSpeakerEmbeddingExtractor (CAM++ / WeSpeaker ONNX, ~29MB CPU, <15ms) integrated into 3-phrase User Voice Enrollment and multi-speaker room clustering, with automatic DSP voiceprint fallback; (3) Clean automatic diarization HUD & panel UI replacing manual Swap controls.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Optional ScreenCaptureKit system-audio stream toggle in Silent Advocate & Answer Cue settings
- [x] #2 Hardware channel routing tags Mic segments as [You] and System Audio segments as [Counterparty] cleanly
- [x] #3 Graceful fallback to on-device acoustic SpeakerVoiceTracker when Screen Recording / system audio is unavailable or for in-person conversations
- [x] #4 SherpaSpeakerEmbeddingProvider wraps CSherpaOnnx SherpaOnnxSpeakerEmbeddingExtractor for on-device neural speaker embeddings and merges them into EnrolledUserVoiceprint
- [x] #5 SystemAudioListener captures macOS ScreenCaptureKit call audio via shared AudioSegmentVADPipeline with CallEchoDeduplicator filtering speakerphone echo bleed
- [x] #6 Manual '1st = You' lock and 'Swap You/Them' HUD controls are replaced by automatic dual-world diarization (Mic+Call hardware separation + Neural/DSP Voice ID + Solo Test toggle)
- [x] #7 scripts/fetch-bengali-voice.sh (--speaker-id-only / default) and scripts/build-app.sh download and bundle the speaker-id ONNX model
- [x] #8 All unit tests, --selftest, --drive-sim, and docs pass with zero regressions and zero Studio Broker calls
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented dual-world automatic speaker diarization: macOS 14+ ScreenCaptureKit SystemAudioListener + CallEchoDeduplicator for Zoom/Meet/Teams calls (Mic=You vs System=Counterparty), SherpaSpeakerEmbeddingProvider wrapping CSherpaOnnx SherpaOnnxSpeakerEmbeddingExtractor (CAM++ 29MB CPU) with 3-phrase neural+DSP voice training and up to 4 room counterparty clusters, removed manual '1st = You' and 'Swap You/Them' controls, updated fetch-bengali-voice.sh & build-app.sh, and synced docs. Verified offline with full swift build (0 warnings), swift test, --selftest, and --drive-sim.
<!-- SECTION:NOTES:END -->
