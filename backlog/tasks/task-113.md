---
id: task-113
title: "Future-Proof Streaming Duplex Omni-LLM Plugin Architecture (DuplexOmniTransport + RiskGate Safety Bridge)"
status: Done
assignee: []
created_date: '2026-12-17'
updated_date: '2026-12-17'
labels:
  - architecture
  - omni
  - duplex
  - security
  - plugin
priority: high
---

## Description

Add a clean, zero-TCC, `Sendable` streaming duplex Omni-LLM plugin boundary in `LocalBrainKit` (`DuplexOmniTransport`, `DuplexOmniTransportRegistry`, `LoopbackRealtimeOmniTransport`, and `DuplexToolCallSafetyBridge`) so any future open-weight local streaming duplex Omni model (MLX / `oMLX` Realtime WebSocket, Qwen-Omni Realtime, Gemma-Omni, MOSS-VL-Realtime) plugs directly behind the existing `LocalClickyActions` + `RiskGate` + `MizanScreenHelper` safety layer without rewriting the app.

## Acceptance Criteria
<!-- AC:BEGIN -->
- [x] #1 `DuplexOmniTransport` protocol, `DuplexOmniCapabilities`, `DuplexOmniInputEvent`, `DuplexOmniOutputEvent`, and `DuplexSessionState` live in `LocalBrainKit` with zero UI/TCC/ScreenCaptureKit imports (`TargetBoundaryTests` passes).
- [x] #2 `LoopbackRealtimeOmniTransport` supports standard loopback `ws://` / `wss://` Realtime sessions, strictly enforces `PiSecurityPolicy.isLoopbackURL` (blocking non-loopback hosts and T3 control-plane ports `3773`/`3774`), and encodes/decodes Realtime JSON events cleanly.
- [x] #3 `DuplexToolCallSafetyBridge` parses any Omni `.toolCall` through `ActionAdapter` and evaluates `RiskGate` (`SendGuard`, blocked apps, destructive shortcuts) so no future Omni model can bypass deterministic safety checks.
- [x] #4 `DuplexOmniTransportRegistry` registers both the default pipelined local adapter descriptor and custom loopback Realtime transports cleanly.
- [x] #5 Unit tests verify loopback enforcement, port `3773`/`3774` rejection, event round-trips, `RiskGate` safety gating of Omni tool calls, and zero TCC boundary violations.
<!-- AC:END -->
