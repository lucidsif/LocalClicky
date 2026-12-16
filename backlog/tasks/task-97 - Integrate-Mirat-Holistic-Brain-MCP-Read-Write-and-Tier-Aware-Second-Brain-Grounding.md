---
id: TASK-97
title: Integrate Mir'at Holistic Brain (Read/Write/Undo) via Tier-Matched Socket or Named Seat
status: To Do
assignee: []
created_date: '2026-12-16T07:12:00Z'
updated_date: '2026-12-16T07:12:00Z'
labels:
  - mirat
  - second-brain
  - mcp
  - advocate
  - privacy
dependencies: []
priority: medium
ordinal: 97000
---

## Description

<!-- SECTION:DESCRIPTION:BEGIN -->
Integrate LocalClicky with the **Mir'at Holistic Brain** (`mirat-engine` `4c97c6b`, `wiki_engine.cli.brain_mcp` / `HolisticDaemon` Unix socket) for both **read** (grounding Silent Advocate, Answer Cue, and voice Q&A on the user's real Second Brain instead of only `ModelPreferences.personalQuickFacts`) and **2-phase write + undo** (capturing voice notes, Advocate insights, or distilled takeaways straight into permitted Mir'at vaults without bypassing Ring 1 guards):

### Verified Contract (from `mirat-engine` `4c97c6b`)
1. **Strict Tier Matching (Never Cross-Connect Tiers):**
   - `Studio Broker` (local Mac Studio oMLX) / on-device -> `local` tier socket (`~/.local/run/mirat-holistic/holistic-local.sock` or `/private/var/db/mirat-holistic/local/holistic.sock`) or local-tier named seat.
   - `T3 Maple` (`pi-maple`) -> `enclave` tier socket/seat (never mix with cloud; never connect cloud to `local` socket).
   - `T3 Pi` (`pi-t3`) -> `cloud` tier socket/seat only (strictly matching model tier; `.no-ai-ingest` pages are refused to every tier by Ring 1).
   - Never hardcode vault paths or write files directly — always go through `brain_mcp` / `HolisticDaemon` so tier ceilings, taint tracking, and audit logs stay intact.
2. **Read Verbs (7):** `capabilities`, `health`, `list`, `retrieve`, `read_page` (returns 64-hex `sha256` for edits), `grep`, `ask` (`synthesis_policy: "downgrade" | "withhold"`).
3. **Write & Undo Verbs (4, strict 2-phase preview -> commit, `additionalProperties: false`):**
   - Create/Append: `capture_preview({content, brain, path, mode: "create"|"append", title?})` -> `write_commit({preview_id, agent_confirm: true, written_by: "localclicky"})` -> `write_id`.
   - Edit: `read_page({brain, slug})` -> `edit_preview({brain, path, content, before_sha256})` -> `write_commit({preview_id, agent_confirm: true, written_by: "localclicky"})`.
   - Rollback: `undo({write_id})` (hash-checked one-step undo).
   - Handle expired-preview errors by re-previewing cleanly.
<!-- SECTION:DESCRIPTION:END -->

## Acceptance Criteria
<!-- AC:BEGIN -->
- [ ] #1 Pure-Swift Mir'at Holistic client in LocalBrainKit enforces strict per-backend tier socket/seat matching (Studio -> local, Maple -> enclave, Pi -> cloud) and additionalProperties: false wire payloads
- [ ] #2 Read path grounds Answer Cue, Silent Advocate, and voice recall via capabilities + retrieve/ask/read_page (augmenting local personalQuickFacts)
- [ ] #3 Write path uses strict 2-phase capture_preview/edit_preview -> write_commit (written_by: "localclicky") with preview-expiry retry and 1-step hash-checked undo
- [ ] #4 Offline unit tests verify wire serialization, tier-mismatch refusal, preview expiry retry, and zero direct vault filesystem writes
<!-- AC:END -->
