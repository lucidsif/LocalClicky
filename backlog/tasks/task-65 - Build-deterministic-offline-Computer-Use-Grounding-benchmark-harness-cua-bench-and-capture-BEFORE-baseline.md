---
id: TASK-65
title: >-
  Build deterministic offline Computer-Use & Grounding benchmark harness
  (--cua-bench) and capture BEFORE baseline
status: Done
assignee: []
created_date: '2026-12-15T07:04:45Z'
updated_date: '2026-12-15T07:12:00Z'
labels:
  - benchmark
  - testing
  - computer-use
dependencies: []
priority: high
ordinal: 65000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add --cua-bench to localbrain-harness measuring 6 quantitative BEFORE/AFTER KPIs with zero Studio Broker calls: (1) Holo-3.1-35B-A3B model detection, [0,1000] coord accuracy on Retina, upper-bound 1000 acceptance, and XML/JSON/direct-tool/box parsing; (2) multi-step Drive LLM round-trips (single vs batched actions with mid-batch SendGuard halt); (3) prompt char footprint, clock/ref-masked diffing, loop-guard stuck/circle/empty-scroll detection, and parse-error feedback; (4) 2-pass crop-zoom tiny-icon error reduction; (5) zero-LLM desktop command fast-path coverage; (6) AX walk multi-attribute IPC & anonymous wrapper depth metrics.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 localbrain-harness --cua-bench runs 100% offline and prints machine-readable + human-readable KPI table
- [x] #2 BEFORE baseline numbers are captured and recorded in docs/benchmarks/cua-hybrid-baseline.md before code upgrades land
<!-- AC:END -->

## Implementation Notes

- Added `Sources/localbrain-harness/CUABench.swift` and wired `--cua-bench` in `Sources/localbrain-harness/main.swift`.
- Captured exact BEFORE baseline in `docs/benchmarks/cua-hybrid-baseline.md` (Suite 1: 0/8, 1489.5 px error; Suite 2: 0/4 batch, 5 round-trips, SendGuard PASS; Suite 3: 0/1 specific parse feedback, depth 3, 4/4 raw & 3/4 diffSummary false diffs; Suite 4: 2/10 zero-LLM commands; Suite 5: 0/4 rich actions).
