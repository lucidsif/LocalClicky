---
id: TASK-42
title: >-
  Add Bengali (বাংলা) language core, sanitizer, dari segmenter, prompt support,
  and tests in LocalBrainKit
status: Done
assignee: []
created_date: '2026-12-13T02:18:53Z'
updated_date: '2026-12-13T02:30:48Z'
labels:
  - feature
  - bengali
  - tts
dependencies: []
priority: high
ordinal: 42000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Create SpokenLanguage.swift (SpokenLanguageMode, SpokenLanguage, SpokenLanguageDetector), fix SpokenTextSanitizer to preserve Bengali Unicode block U+0980..U+09FF, dari U+0964/U+0965, and conjunct joiners, update SpokenTextSegmenter to split on dari, wire responseLanguage into TurnPromptPlanner across Studio Broker, T3 Pi, and T3 Maple, and add comprehensive unit tests
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SpokenTextSanitizer preserves Bengali script, conjuncts, and dari while still stripping markdown, URLs, emojis, and thinking blocks
- [x] #2 SpokenTextSegmenter splits streaming Bengali replies on dari (।) as well as ASCII punctuation
- [x] #3 SpokenLanguageDetector detects Bengali script, explicit English/Bengali language requests, and sticky Bengali follow-ups
- [x] #4 TurnPromptPlanner appends spoken Bengali instructions for all 3 backends without altering pinned English prompts
<!-- AC:END -->
