---
description: High-velocity, high-rigor multi-agent engineering & testing rules for iPhone Studio
---

# High-Velocity & High-Rigor Multi-Agent Rules

1. **Zero Redundant Full-Suite Reruns**:
   - Subagents working on a single module MUST run targeted tests (`swift test --filter <ModuleTests>`) with an explicit timeout (`perl -e 'alarm 90; exec @ARGV' ...` and `NotificationTimeoutSeconds: 60`).
   - When two subagents compile/test concurrently, pass an isolated `--scratch-path` (e.g. `--scratch-path .build-media`) so SwiftPM never blocks on `.build/.lock`.
   - Use `./scripts/fast_gate.sh` to record the verified source-tree SHA-256 so Project Manager and Release Engineer never re-execute identical full test runs on an unchanged tree, and build macOS + iOS Release targets in parallel (`./scripts/fast_gate.sh release-parallel`).

2. **Fast, Brutal, Event-Driven Stress Tests (Target `< 3s` per test)**:
   - Keep full chaos severity (Gilbert-Elliott burst loss, jitter, reordering, socket kills, bit-flips, real hardware `VideoToolbox` & `AudioUnit` verification), but NEVER use coarse wall-clock `Task.sleep(300ms)` loops or Debug `-Onone` 30-million-sample brute-force allocations when event-driven `5–10 ms` condition polling + analytical phase-accumulation + `1–2s` hardware media vectors prove the exact same (or stricter!) mathematical invariants 10x faster.

3. **Lean Ephemeral Worker Subagents**:
   - Retire worker subagents once their stage is complete (`manage_subagents kill`) and launch fresh, tightly-scoped subagents with exact file & line-range pointers so context stays small and inference latency stays minimal.
