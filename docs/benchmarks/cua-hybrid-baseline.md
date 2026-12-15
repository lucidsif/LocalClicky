# Hybrid CUA & Grounding Upgrade — BEFORE vs. AFTER Benchmark

Deterministic offline benchmark produced by `localbrain-harness --cua-bench` (`Sources/localbrain-harness/CUABench.swift`). Zero network calls, zero Studio Broker inference, zero live OS side effects.

## Environment
- Repo: `LocalClicky` (`main`, BEFORE baseline at `c49ef85`, AFTER across `TASK-66`..`TASK-69`)
- Command: `./.build/debug/localbrain-harness --cua-bench`
- Targets: `LocalBrainKit`, `LocalClickyActions`, `LocalClicky`, `localbrain-harness`

## BEFORE vs. AFTER Comparison

| Suite / Metric | BEFORE (`c49ef85`) | AFTER (`TASK-66..69`) | Delta / Outcome |
|---|---:|---:|---|
| **Suite 1 — Holo-3.1 & Grounding Detection/Parsing** (`suite1_holo_passed / 8`) | **0 / 8** | **8 / 8** | **+8/8 PASS** — `Holo-3.1-35B-A3B-MLX-4bit` vision + norm-1000, `x=1000`, XML `<tool_call>`, direct `{"name":"click"}`, 4-elem bbox, Holo JSON |
| **Suite 1 — Retina `2880×1800` Grounding Error** (`suite1_retina_px_error`) | **1489.5 px** | **0.0 px** | **-1489.5 px (exact)** — `[0,1000]` scaling fixed |
| **Suite 2 — Multi-Action Batch Parsing** (`suite2_batch_reply_actions_parsed / 4`) | **0 / 4** | **4 / 4** | **+4/4 PASS** — `{"actions":[...]}` up to 6 actions/turn |
| **Suite 2 — LLM Round-Trips for 5-Step Task** (`suite2_llm_round_trips_for_5_step_task`) | **5** | **2** | **-60% LLM round-trips** |
| **Suite 2 — `SendGuard` Mid-Batch Safety Halt** (`suite2_sendguard_mid_batch_halt`) | **true** | **true** | **PASS (preserved)** — halts batch immediately before Send |
| **Suite 3 — Specific Parse-Error Feedback** (`suite3_parse_error_feedback_specific`) | **0 / 1** | **1 / 1** | **+1/1 PASS** — actionable `ParseError.modelFeedback` in history |
| **Suite 3 — History Rolling Depth** (`suite3_history_steps_depth`) | **3** | **6** | **2× memory depth** |
| **Suite 3 — AX Normalized Signature False Diffs** (`suite3_ax_raw_signature_false_diffs / 4`) | **4 / 4** | **0 / 4** | **-100% false diffs** — clock-masked & ref-stripped |
| **Suite 3 — AX Diff Summary False Diffs** (`suite3_ax_diff_summary_false_diffs / 4`) | **3 / 4** | **0 / 4** | **-100% false diffs** — ignores clock ticks & shifted `[eN]` refs |
| **Suite 3 — Prompt Size (AX-only / Vision+AX)** (`suite3_prompt_chars_*`) | **1289 / 1448 chars** | **1409 / 1681 chars** | Compact (+120 / +233 chars for batching, `thought`, rich actions) |
| **Suite 4 — Zero-LLM Desktop Commands** (`suite4_zero_llm_commands / 10`) | **2 / 10** | **10 / 10** | **5× zero-LLM coverage** (`< 15 ms`, 0 LLM calls) |
| **Suite 5 — Rich Actions Parsed** (`suite5_rich_actions_passed / 4`) | **0 / 4** | **4 / 4** | **+4/4 PASS** (`double_click`, `right_click`, targeted `scrollAt`, `submit: true`) |

### Additional Verified Architecture & Test Coverage (TASK-66..69)
- **Unit Test Suites:** `1,347` `LocalBrainKitTests` + `24` new `LocalClickyActionsTests` = **1,371 / 1,371 PASS** (up from `1,323` before upgrade, **+48 new tests**, 0 regressions).
- **Harness Checks:** `--selftest` ALL PASSED; `--drive-sim` (both Studio/Pi vision + `pi-maple` text-only AX-ref) PASSED.
- **`LocalClickyActions` (`TASK-68`):** 17-attribute single-IPC `AXSnapshotReadCache` (strictly pre-read gated against `AXSecureTextField`, zero `AXValue`/`AXSelectedText`/`AXFocused` in batch reads), 0-depth anonymous web-wrapper skip (`maxPhysicalDepth = 48`), bounded descendant label synthesis (`depth <= 3, visited <= 24, fragments <= 4`), 1-IPC live stale-label guard, PID+startTime `AXElectronEnabler` with `3.0 s` refusal backoff, and `AXSettlePoller` (`30 ms` poll / `150 ms` stability / `500 ms` no-change fast exit / `2500 ms` cap + layer-0 window diff) replacing fixed Drive sleeps.

### Raw BEFORE JSON (`c49ef85`)
```json
{
  "suite1_holo_passed": 0,
  "suite1_holo_total": 8,
  "suite1_retina_px_error": 1489.5,
  "suite2_batch_reply_actions_parsed": 0,
  "suite2_llm_round_trips_for_5_step_task": 5,
  "suite2_sendguard_mid_batch_halt": true,
  "suite3_ax_diff_summary_false_diffs": 3,
  "suite3_ax_raw_signature_false_diffs": 4,
  "suite3_ax_snapshot_pairs_total": 4,
  "suite3_history_steps_depth": 3,
  "suite3_parse_error_feedback_specific": 0,
  "suite3_prompt_chars_ax_only": 1289,
  "suite3_prompt_chars_vision_ax": 1448,
  "suite4_total_commands": 10,
  "suite4_zero_llm_commands": 2,
  "suite5_rich_actions_passed": 0,
  "suite5_rich_actions_total": 4
}
```

### Raw AFTER JSON (`TASK-66..69`)
```json
{
  "suite1_holo_passed": 8,
  "suite1_holo_total": 8,
  "suite1_retina_px_error": 0,
  "suite2_batch_reply_actions_parsed": 4,
  "suite2_llm_round_trips_for_5_step_task": 2,
  "suite2_sendguard_mid_batch_halt": true,
  "suite3_ax_diff_summary_false_diffs": 0,
  "suite3_ax_raw_signature_false_diffs": 0,
  "suite3_ax_snapshot_pairs_total": 4,
  "suite3_history_steps_depth": 6,
  "suite3_parse_error_feedback_specific": 1,
  "suite3_prompt_chars_ax_only": 1409,
  "suite3_prompt_chars_vision_ax": 1681,
  "suite4_total_commands": 10,
  "suite4_zero_llm_commands": 10,
  "suite5_rich_actions_passed": 4,
  "suite5_rich_actions_total": 4
}
```
