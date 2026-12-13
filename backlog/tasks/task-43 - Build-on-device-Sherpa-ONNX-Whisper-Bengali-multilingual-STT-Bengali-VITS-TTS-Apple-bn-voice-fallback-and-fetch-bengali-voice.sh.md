---
id: TASK-43
title: >-
  Build on-device Sherpa-ONNX Whisper Bengali/multilingual STT, Bengali VITS
  TTS, Apple bn voice fallback, and fetch-bengali-voice.sh
status: Done
assignee: []
created_date: '2026-12-13T02:18:53Z'
updated_date: '2026-12-13T02:30:48Z'
labels:
  - feature
  - bengali
  - stt
  - tts
dependencies: []
priority: high
ordinal: 43000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add SherpaWhisperTranscriptionProvider using in-process libsherpa-onnx-c-api.dylib for offline Bengali and bilingual English+Bengali STT, generalize PiperSpeechSynthesisClient for Bengali VITS (vits-coqui-bn-custom_female), add Apple bn-BD/bn-IN voice selection and per-utterance language routing in SpeechSynthesisCoordinator, and add scripts/fetch-bengali-voice.sh + build-app.sh bundling
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SherpaWhisperTranscriptionProvider decodes 16kHz PCM via SherpaOnnxOfflineRecognizer with per-stream language option and zero network calls
- [x] #2 SpeechSynthesisCoordinator routes Bengali utterances to Bengali neural VITS -> Apple bn voice -> graceful side-text notice instead of silence
- [x] #3 scripts/fetch-bengali-voice.sh downloads verified k2-fsa/sherpa-onnx Bengali VITS and Whisper models and build-app.sh bundles them when present
<!-- AC:END -->
