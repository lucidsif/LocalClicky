---
id: TASK-78
title: >-
  System-1 Loopback Decision Client, Fast-Choice Selector & VLX-Decide Sidecar
  Helper
status: Done
assignee: []
created_date: '2026-12-16T00:45:00Z'
updated_date: '2026-12-16T00:47:00Z'
labels:
  - computer-use
  - performance
  - system-one
dependencies: []
priority: high
ordinal: 78000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add a zero-cloud, zero-VRAM-churn System-1 fast-choice lane in `LocalBrainKit`:
1. `SystemOneDecisionClient`: strictly loopback-only (`PiSecurityPolicy.isLoopbackURL`, `NoRedirectDelegate`) client supporting `.auto` (live loopback `POST /v1/systemone` sidecar first, else pinned Studio `oMLX` `gemma-4-e4b-it-OptiQ-4bit` 1-token `logprobs` readout with `enable_thinking: false`), `.sidecarOnly`, `.omlxLogprobs`, and `.off`.
2. `OpenAICompatClient` non-streaming 1-token `logprobs` helper (`buildLogprobsChoiceURLRequest` / `parseLogprobsChoiceResponse` + deterministic candidate-letter softmax & margin math).
3. `DriveFastChoiceSelector`: screens eligible Drive steps (`2...52` AX `[eN]` refs, no free-form text entry), appends explicit `"__escalate__"` abstention option, and resolves `.clickRef(ref:label:)` only when `confidence >= 0.72` and `margin >= 0.20` (Balanced default).
4. Optional loopback-only helper script `scripts/run-systemone-sidecar.sh` targeting `omlab/VLX-Decide-1.0-2B` on `127.0.0.1:8311`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SystemOneDecisionClient rejects non-loopback hosts, supports /v1/systemone wire format and pinned oMLX 1-token logprobs softmax/margin calculation
- [x] #2 DriveFastChoiceSelector gates eligibility (2..52 refs, non-typing), includes __escalate__, and enforces Balanced threshold (confidence >= 0.72, margin >= 0.20)
- [x] #3 scripts/run-systemone-sidecar.sh binds strictly to loopback (127.0.0.1 default) targeting omlab/VLX-Decide-1.0-2B with env overrides
<!-- AC:END -->

## Implementation Notes

- Implemented by `gemini-4-hydrogen`: `OpenAICompatClient.buildLogprobsChoiceURLRequest` + `parseTopLogprobs`, `SystemOneDecisionClient.swift`, `DriveFastChoiceSelector.swift`, and executable `scripts/run-systemone-sidecar.sh` (loopback-only, rejects `0.0.0.0` and blocked ports `3773`/`3774`).
- `swift build --target LocalBrainKit` passed with 0 errors and 0 warnings; `bash -n` and `--help`/non-loopback rejection verified.
