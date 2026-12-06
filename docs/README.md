# LocalClicky Documentation

**No server required.** All HTML documentation pages and the interactive course are 100% self-contained and open directly from disk (`file://`):

```bash
open docs/index.html      # Visual Offline Docs Hub (or double-click in Finder)
open docs/course.html     # Interactive 5-Module Codebase Course + 15 Quizzes
```

To regenerate the deterministic, zero-token LLM knowledge graph:

```bash
node scripts/repo-map/build-graph.mjs
```

## Documentation Index

| Resource | Description |
|---|---|
| [`index.html`](index.html) | Self-contained offline Visual Docs Hub with quick links and copyable commands |
| [`course.html`](course.html) | Interactive 5-module codebase course and 15 comprehension quizzes |
| [`UNDERSTAND-FOR-BOTH.md`](UNDERSTAND-FOR-BOTH.md) | Setup, refresh workflow, 5 vertical slices, and Understand-Anything integration |
| [`ARCHITECTURE.md`](ARCHITECTURE.md) | Technical architecture, pipeline, targets, grounding, sketches, and computer use |
| [`../.understand-anything/knowledge-graph.json`](../.understand-anything/knowledge-graph.json) | Deterministic 0-token LLM repository knowledge graph |
| [`plans/`](plans/) | Self-contained HTML design plans (`.packed.html`), including [`t3-harnesses-and-modernization-plan.packed.html`](plans/t3-harnesses-and-modernization-plan.packed.html) |
| [`benchmarks/`](benchmarks/) | Grounding accuracy benchmarks and before/after evaluations |
| [`PR-115-REVIEW.md`](PR-115-REVIEW.md) | Review notes from the original local-mode baseline |
| [`agent-reach-spike.md`](agent-reach-spike.md) | Notes on the opt-in web lookup spike |
