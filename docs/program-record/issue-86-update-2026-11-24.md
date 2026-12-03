## Progress — 2026-11-24

Three stacked branches, in merge order. All verification on Elixir 1.18.4 / OTP 27, `MIX_ENV=test`, from a clean checkout.

### 1. `fix-hermes-dep-source` (commit `c1122cd`) — the repo builds again

`mix.exs` pinned `hermes_mcp` to git `cloudwalk/hermes-mcp@97a3dd7` (v0.14.1). That repository no longer exists (the project was renamed to Anubis), so a fresh `mix deps.get` failed and nothing compiled from a clean checkout — for anyone. Hex publishes the identical 0.14.1 release (verified byte-identical `lib/` and `mix.exs` against the pinned git checkout), so the dep is now `{:hermes_mcp, "~> 0.14.1"}`. `mix.lock` changed by exactly one line.

### 2. `p0-wire-supervisors` (commit `50c3e85`) — P0 item 1 done

`Cybernetic.Content.Supervisor`, `Cybernetic.Capabilities.Supervisor`, and `Cybernetic.VSM.System3.ControlSupervisor` are now children of the root supervisor in the full (non-minimal) tree. Standalone starts show every child alive (SemanticContainer, CBCP, Ingest; Registry, Planner.Collaboration, Execution.Handoff, MCPRouter, LLMCDN), and ControlSupervisor registers under the name `AdaptiveCircuitBreaker` already looks up.

### 3. `fix-amqp-disabled-boot` (commits `9499523`, `987083b`) — full boot no longer kills itself

Wiring ControlSupervisor in exposed a pre-existing boot defect class (reproduced identically on the pre-P0 code):

- `System4.AMQPConsumer` was an unconditional child, but the AMQP transport is gated on `config :cybernetic, :amqp, enabled`. With AMQP disabled, its first `GenServer.call` to the absent Connection process exits (noproc) instead of returning an error, so its retry logic never runs — it crash-looped until the root supervisor exhausted `max_restarts` and the whole application shut down. The consumer is now gated on the same flag, following the existing `amqp_children` pattern.
- `Publisher.publish/4` was a bare `GenServer.call`; with AMQP disabled every caller crashed on noproc. First victim: the newly wired ControlSupervisor, whose 5-second health check publishes to S4. `publish/4` now returns `{:error, :publisher_not_available}` in that case, matching its `@spec`. AMQP-enabled behavior is unchanged.

**Proof:** full (non-minimal) boot with AMQP disabled now survives a 75-second soak with zero crash lines, root supervisor and all three P0 supervisors alive at the end. Before these fixes the same boot died in under a second (11 consumer terminations, then application shutdown).

### Test baseline, now quantified

- Pre-change baseline (unmodified `main`): **1129 tests, 65 failures, 21 skipped** — the suite was never green; this is the number future changes should be compared against.
- After all three branches: **1129 tests, 62 failures, 21 skipped**, failure set a subset of the baseline (no regressions). Two concurrency tests (AuthConcurrency load test, CRDT ContextGraph neighbor test) are flaky in both directions and pass on isolated re-run.

### New future item (per Jay, 2026-11-24)

- [ ] **Migrate Hermes MCP → Anubis.** The Hermes SDK was renamed to Anubis with breaking API changes across the MCP layer (`Hermes.Server.Registry`, `Cybernetic.Core.MCP.Hermes.*`, `MAGGAdapter`). Deliberately *not* part of the dep fix above; it gets its own branch and verification pass when scheduled. Until then the Hex 0.14.1 pin keeps the tree buildable.
