---
id: TASK-91
title: Add Opt-In LiquidAI d1-2B Sidecar Support to run-systemone-sidecar.sh
status: Done
assignee: []
created_date: '2026-12-16T06:40:00Z'
updated_date: '2026-12-16T06:42:00Z'
labels:
  - system-one
  - models
  - scripts
dependencies: []
priority: medium
ordinal: 91000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Extend `scripts/run-systemone-sidecar.sh` to support `LiquidAI/d1-2B` (`--model d1-2b` / `liquid-d1-2b`) and `Valen-Decision-1.5` (`--model valen`) aliases alongside `omlab/VLX-Decide-1.0-2B`, while keeping loopback-only `127.0.0.1:8311` enforcement and requiring an explicit `--trust-remote-code` / `SYSTEMONE_TRUST_REMOTE_CODE=1` owner opt-in (with clear `LFM Open License v1.0` and Apple Silicon MPS notice) before forwarding `trust_remote_code` for `LiquidAI/d1-2B`.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 run-systemone-sidecar.sh resolves d1-2b/liquid-d1-2b -> LiquidAI/d1-2B and valen/valen-1.5 -> Valen-Decision-1.5 while preserving default omlab/VLX-Decide-1.0-2B
- [x] #2 Selecting LiquidAI/d1-2B refuses silently enabling trust_remote_code and prints explicit --trust-remote-code / SYSTEMONE_TRUST_REMOTE_CODE=1 opt-in + LFM 1.0 license notice
- [x] #3 Loopback-only host and blocked port (3773/3774) security checks remain strictly enforced and bash -n passes
<!-- AC:END -->

## Implementation Notes
- Completed via `gemini-4-hydrogen` delegate in `scripts/run-systemone-sidecar.sh` (`bash -n`, loopback/port blocks, `d1-2b` opt-in guard, and all aliases verified).
