---
id: TASK-81
title: >-
  System-1 Offline Suite 6 Benchmark, Unit Tests, Before/After Evaluation &
  Hydrogen Review
status: Done
assignee: []
created_date: '2026-12-16T00:45:00Z'
updated_date: '2026-12-16T01:05:00Z'
labels:
  - testing
  - benchmark
  - review
dependencies:
  - TASK-78
  - TASK-79
  - TASK-80
priority: high
ordinal: 81000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Add comprehensive deterministic offline test coverage, extend `--cua-bench` with Suite 6, document BEFORE vs. AFTER results, sync docs & knowledge graph, and run an independent `gemini-4-hydrogen` code review:
1. `Tests/LocalBrainKitTests/SystemOneFastDriveTests.swift`: cover loopback enforcement, `/v1/systemone` encoding/decoding, `oMLX` 1-token `logprobs` softmax & margin math, `DriveFastChoiceSelector` eligibility/abstention/Balanced threshold, `StreamingActionLineParser` compact lines + NDJSON + `<think>` stripping + refused channels + 6-action cap, and `AgentLoop` streaming TTFA + `RiskGate`/`SendGuard` refusal parity on System-1 clicks.
2. `Sources/localbrain-harness/CUABench.swift`: add Suite 6 (`System-1 Fast Choice & Streaming Execution`) with 0 network calls.
3. Run full `swift test`, `--selftest`, `--drive-sim`, and `--cua-bench`; write `docs/benchmarks/system-one-fast-drive-eval.md`; sync `AGENTS.md` and `.understand-anything/knowledge-graph.json`.
4. Complete an independent `gemini-4-hydrogen` code review and address all findings cleanly.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 SystemOneFastDriveTests covers all new System-1, fast-choice, streaming parser, and safety-parity paths and passes 100%
- [x] #2 --cua-bench Suite 6 passes 100% alongside Suites 1-5 with documented BEFORE vs AFTER report
- [x] #3 Independent gemini-4-hydrogen code review passes with zero unresolved P0/P1 findings and zero regressions across swift test, --selftest, and --drive-sim
<!-- AC:END -->

## Implementation Notes

- Added `Tests/LocalBrainKitTests/SystemOneFastDriveTests.swift` (`17` deterministic offline tests) and Suite 6 in `Sources/localbrain-harness/CUABench.swift` (`4/4` PASS, `-66.7%` streaming TTFA).
- Completed independent `gemini-4-hydrogen` code & security review and fixed all 5 findings (1 P1 + 4 P2s) with regression tests.
- Full verification after fixes: `swift build` (`0` errors, `0` warnings), `1,433/1,433` `swift test` PASS, `--selftest` PASS, `--drive-sim` PASS, `--cua-bench` Suites 1–6 `32/32` PASS.
- Documented BEFORE vs AFTER evaluation in `docs/benchmarks/system-one-fast-drive-eval.md`.
