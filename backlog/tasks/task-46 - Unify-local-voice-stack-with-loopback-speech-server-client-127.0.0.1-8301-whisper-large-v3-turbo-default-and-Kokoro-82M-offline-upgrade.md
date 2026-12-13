---
id: TASK-46
title: >-
  Unify local voice stack with loopback speech server client (127.0.0.1:8301),
  whisper-large-v3-turbo default, and Kokoro-82M offline upgrade
status: Done
assignee: []
created_date: '2026-12-13T02:31:45Z'
updated_date: '2026-12-13T02:52:17Z'
labels:
  - voice
  - architecture
dependencies: []
priority: high
ordinal: 46000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add loopback-only LocalSpeechServerClient matching ~/code/inkling-eval/voice_stack/speech_server.py (GET /health, POST /v1/audio/transcriptions, POST /v1/audio/speech for whisper-large-v3-turbo and svara-tts-v1-8bit), upgrade scripts/fetch-bengali-voice.sh default to whisper-large-v3-turbo plus optional Kokoro-82M English upgrade, and route STT/TTS through loopback sidecar -> in-process sherpa-onnx -> Apple fallback
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 LocalSpeechServerClient enforces loopback-only URLs and speaks exact /health, /v1/audio/transcriptions, and /v1/audio/speech contracts with unit tests
- [x] #2 STT and TTS coordinators prefer healthy loopback speech sidecar with transparent fallback to in-process sherpa-onnx (Whisper/Kokoro/VITS-bn) and Apple Speech
<!-- AC:END -->

## Implementation Notes

<!-- SECTION:NOTES:BEGIN -->
Implemented LocalSpeechServerClient (127.0.0.1:8301), VoiceSTTPreference/VoiceTTSPreference with Maple-mode on-device CPU defaults, Kokoro-82M optional English upgrade, whisper-large-v3-turbo fetcher default, and full unit tests.
<!-- SECTION:NOTES:END -->
