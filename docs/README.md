# LocalClicky Documentation

**No server required.** All 4 offline HTML visualizations and the interactive course are 100% self-contained and open directly from disk (`file://`):

```bash
open docs/index.html         # Visual Offline Docs Hub (or double-click in Finder)
open docs/features.html      # Interactive Feature & Usage Atlas (shortcuts, voice phrases, route simulator)
open docs/architecture.html  # Interactive Visual Architecture & Benchmarks Explorer (6-layer SVG, 5 flows, E2E charts)
open docs/course.html        # Interactive 5-Module Codebase Course + 15 Quizzes
```

To regenerate the deterministic, zero-token LLM knowledge graph:

```bash
node scripts/repo-map/build-graph.mjs
```

## Documentation Index

| Resource | Description |
|---|---|
| [`SHORTCUTS-AND-CAPABILITIES.md`](SHORTCUTS-AND-CAPABILITIES.md) | Complete reference for all keyboard shortcuts, conflict rules, voice triggers, per-engine capabilities & limitations (Studio Broker vs T3 Pi vs T3 Maple), and `LocalClickySelfGuide` introspection |
| [`index.html`](index.html) | Self-contained offline Visual Docs Hub with quick links and copyable commands |
| [`features.html`](features.html) | Interactive Feature & Usage Atlas (searchable catalog, shortcuts, voice phrase copier, live route simulator) |
| [`architecture.html`](architecture.html) | Interactive Visual Architecture & Benchmarks Explorer (6-layer SVG, 5 data flows, live `13/13` E2E charts) |
| [`course.html`](course.html) | Interactive 5-module codebase course and 15 comprehension quizzes |
| [`UNDERSTAND-FOR-BOTH.md`](UNDERSTAND-FOR-BOTH.md) | Setup, refresh workflow, 5 vertical slices, and Understand-Anything integration |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | Technical architecture, pipeline, targets, browser page Q&A, grounding, sketches, real-time 3D streaming, Bengali/configurable voice, Conversational Advocate, System-1 fast choice (`Top-32` shortlist), speculative PTT AX prefetch, streaming line-action Drive execution, and Freefall safety |
| [`VOICE-AND-ADVOCATE.md`](VOICE-AND-ADVOCATE.md) | User and architecture guide for English + Bengali voice, configurable local STT/TTS (0% Studio Maple default), loopback speech sidecar, and silent Conversational Advocate mode |
| [`plans/computer-use-unified-plan.md`](plans/computer-use-unified-plan.md) | Unified cross-backend Computer Use & Drive architecture (`AgentLoop` + `[e1]..[eN]` AX refs across Studio Broker, T3 Pi, and text-only T3 Maple) |
| [`plans/system-one-fast-drive-plan.html`](plans/system-one-fast-drive-plan.html) | Interactive implementation plan for System-1 fast choice (`SystemOneDecisionClient`, loopback sidecar + pinned oMLX logprobs) and streaming line-action execution |
| [`benchmarks/live-e2e-studio-baseline.json`](benchmarks/live-e2e-studio-baseline.json) | Verified Studio Broker `--live-e2e` 13-scenario baseline (`13/13` PASS: `91 ms` System-1 8-ref, `413 ms` 180-ref, `3.6 px` Retina pointing, `352 ms` TTFA form fill, `1,450/1,450` unit tests, `--cua-bench` Suites 1–6 `33/33` PASS) |
| [`benchmarks/system-one-fast-drive-eval.md`](benchmarks/system-one-fast-drive-eval.md) | Verified offline before/after evaluation for System-1 fast choice and streaming line-action execution (`-66.7%` streaming TTFA) |
| [`benchmarks/cua-hybrid-baseline.md`](benchmarks/cua-hybrid-baseline.md) | Offline Hybrid CUA & Grounding BEFORE vs. AFTER benchmark (`--cua-bench` Suites 1–5) |
| [`../.understand-anything/knowledge-graph.json`](../.understand-anything/knowledge-graph.json) | Deterministic 0-token LLM repository knowledge graph (`300` nodes, `872` edges, `6` layers, `5` tour steps) |
| [`plans/`](plans/) | Self-contained HTML design plans (`.html` / `.packed.html`), including [`system-one-fast-drive-plan.html`](plans/system-one-fast-drive-plan.html) and [`t3-harnesses-and-modernization-plan.packed.html`](plans/t3-harnesses-and-modernization-plan.packed.html) |
| [`benchmarks/`](benchmarks/) | Grounding accuracy benchmarks and before/after evaluations ([`system-one-fast-drive-eval.md`](benchmarks/system-one-fast-drive-eval.md), [`cua-hybrid-baseline.md`](benchmarks/cua-hybrid-baseline.md)) |
| [`PR-115-REVIEW.md`](PR-115-REVIEW.md) | Review notes from the original local-mode baseline |
| [`agent-reach-spike.md`](agent-reach-spike.md) | Notes on the opt-in web lookup spike |
