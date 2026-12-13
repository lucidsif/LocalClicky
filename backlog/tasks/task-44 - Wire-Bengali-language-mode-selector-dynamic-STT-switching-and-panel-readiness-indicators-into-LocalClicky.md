---
id: TASK-44
title: >-
  Wire Bengali language mode selector, dynamic STT switching, and panel
  readiness indicators into LocalClicky
status: Done
assignee: []
created_date: '2026-12-13T02:18:53Z'
updated_date: '2026-12-13T02:30:48Z'
labels:
  - feature
  - bengali
  - ui
dependencies: []
priority: high
ordinal: 44000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Persist spokenLanguageMode in ModelPreferences, support switching BuddyDictationManager between Apple Speech and Sherpa Whisper, pass effective response language into CompanionManager turns (chat, screen, page, web, showText), display Bengali text fallback if no Bengali voice is installed yet, and add Language controls + readiness badges in CompanionPanelView
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 Users can select Auto (EN + বাংলা), English, or বাংলা (Bengali) in CompanionPanelView with live Bengali STT/TTS status
- [x] #2 Saying 'respond in Bengali' or speaking Bengali produces Bengali responses across Studio Broker, T3 Pi, and T3 Maple without ever going silent
<!-- AC:END -->
