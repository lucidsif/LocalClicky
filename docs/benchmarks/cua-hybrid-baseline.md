# Hybrid CUA & Grounding Upgrade — BEFORE vs. AFTER Benchmark

Deterministic offline benchmark produced by `localbrain-harness --cua-bench` (`Sources/localbrain-harness/CUABench.swift`). Zero network calls, zero Studio Broker inference, zero live OS side effects.

## Environment
- Repo: `LocalClicky` (`main`, baseline at commit `c49ef85`)
- Command: `./.build/debug/localbrain-harness --cua-bench`
- Targets: `LocalBrainKit`, `LocalClickyActions`, `LocalClicky`, `localbrain-harness`

## BEFORE Baseline (Pre-Upgrade, TASK-65)

| Suite / Metric | BEFORE | Target | Notes |
|---|---:|---:|---|
| **Suite 1 — Holo-3.1 & Grounding Detection/Parsing** (`suite1_holo_passed / total`) | **0 / 8** | **8 / 8** | `Holo-3.1-35B-A3B-MLX-4bit` not recognized as vision/norm-1000; `x=1000` rejected (`coordinateOutOfRange`); XML `<tool_call>`, direct `{"name":"click"}`, 4-elem bbox, Holo JSON `{"x":512,"y":340}` all fail |
| **Suite 1 — Retina `2880×1800` Grounding Error** (`suite1_retina_px_error`) | **1489.5 px** | **< 2.0 px** | Mis-scaling normalized `[0..1000]` coords as raw pixels |
| **Suite 2 — Multi-Action Batch Parsing** (`suite2_batch_reply_actions_parsed`) | **0 / 4** | **4 / 4** | `{"actions":[...]}` multi-action replies not parsed |
| **Suite 2 — LLM Round-Trips for 5-Step Task** (`suite2_llm_round_trips_for_5_step_task`) | **5** | **<= 2** | 1 action per LLM round trip |
| **Suite 2 — `SendGuard` Mid-Batch Safety Halt** (`suite2_sendguard_mid_batch_halt`) | **true** | **true** | Must remain `true` — batch halts immediately before destructive/send action |
| **Suite 3 — Specific Parse-Error Feedback** (`suite3_parse_error_feedback_specific`) | **0 / 1** | **1 / 1** | Currently generic `"your last reply was not one valid action."` |
| **Suite 3 — History Rolling Depth** (`suite3_history_steps_depth`) | **3** | **>= 6** | Short memory causes repeated actions in longer loops |
| **Suite 3 — AX Raw Signature False Diffs** (`suite3_ax_raw_signature_false_diffs / 4`) | **4 / 4** | **0 / 4** | Clock ticks (`12:01 -> 12:02`) & shifted `[eN]` refs cause false screen changes |
| **Suite 3 — AX Diff Summary False Diffs** (`suite3_ax_diff_summary_false_diffs / 4`) | **3 / 4** | **0 / 4** | Non-semantic AX churn pollutes Drive feedback |
| **Suite 3 — Prompt Size (AX-only / Vision+AX)** (`suite3_prompt_chars_*`) | **1289 / 1448 chars** | compact | Keep prompt lean as features land |
| **Suite 4 — Zero-LLM Desktop Commands** (`suite4_zero_llm_commands / 10`) | **2 / 10** | **10 / 10** | Only `new tab` and `reopen closed tab` bypass LLM; 8 common commands hit LLM |
| **Suite 5 — Rich Actions Parsed** (`suite5_rich_actions_passed / 4`) | **0 / 4** | **4 / 4** | `double_click`, `right_click`, targeted `scroll`, `type_ref(submit: true)` missing |

### Raw BEFORE JSON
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

## AFTER Results (Post-Upgrade, TASK-66..TASK-69)

*Pending completion of TASK-66, TASK-67, TASK-68, and TASK-69.*
