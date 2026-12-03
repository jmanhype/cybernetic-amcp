# Phase 0 Manifest — cybernetic-amcp (deletion census for Jay's go/no-go)

- **Repo state:** census taken in detached worktree `~/workspace/amcp-wtphase0`, HEAD `d765602468e77bd166a487ea47df6a3c88406913` = `origin/main` (`d765602`). Static reading only (grep/ls/cat); nothing modified, deleted, or committed.
- **Scope:** every KILL ruling from `RULINGS-2026-11-28.md` (Clusters 5 & 7 + orphans IP-25/28/42/44/46) + the one Phase 0 build (IP-30). Per item: (a) files/modules/line counts at `d765602`, (b) inbound references a deletion must touch, (c) what remains, (d) risk note.
- Line counts are `wc -l` at `d765602`.

---

## Cluster 5 — Never pay full price twice (KILL)

### IP-16 — `Cybernetic.Intelligence.Cache.DeterministicCache`
- **(a) Delete:** `lib/cybernetic/intelligence/cache/deterministic_cache.ex` (572 lines). **Delete test:** `test/cybernetic/intelligence/cache/deterministic_cache_test.exs` (233 lines, dedicated).
- **(b) Inbound references:**
  - `lib/cybernetic/intelligence/supervisor.ex` — moduledoc line 6; `alias` line 16; child spec lines 36–41 (`{DeterministicCache, [name: DeterministicCache, max_size: …, max_memory: …]}`); `cache:` key in `get_all_stats/0` (line 82, `safe_call(DeterministicCache, :stats, [])`); `cache:` key in `health_check/0` (line 94, `process_alive?(DeterministicCache)`). All five spots must be edited or that module will not compile.
  - `lib/cybernetic/integrations/shared_llm/router.ex` lines 47, 222 — comments only; that file is itself deleted under IP-26.
  - No config keys, no aliases elsewhere, no other callers (grep over lib/test/config/mix.exs).
- **(c) Remains:** LLMCDN's internal cache (the live cache); `Cybernetic.Intelligence.Supervisor` minus its cache child/stats keys.
- **(d) Risk:** The edit target, `Intelligence.Supervisor`, belongs to IP-23 — a **DEFERRED** Cluster 3 item. The supervisor is never started by `Cybernetic.Application`, so there is no runtime effect, but the deletion cannot land without editing a deferred item's module. See NOT mechanical.

### IP-17 — `Cybernetic.Intelligence.Vectors.PQ`
- **(a) Delete:** `lib/cybernetic/intelligence/vectors/pq.ex` (349 lines). **Delete test:** `test/cybernetic/intelligence/vectors/pq_test.exs` (43 lines, dedicated).
- **(b) Inbound references:** none outside `lib/cybernetic/intelligence/vectors/` (grep over lib/test/config). References from IP-19's facade are internal to the deleted set.
- **(c) Remains:** full-precision vector storage in the HNSW Index / SemanticContainer (the live path; never used PQ).
- **(d) Risk:** none. Mechanical.

### IP-18 — `Cybernetic.Intelligence.Vectors.VQ`
- **(a) Delete:** `lib/cybernetic/intelligence/vectors/vq.ex` (317 lines). **Delete test:** `test/cybernetic/intelligence/vectors/vq_test.exs` (34 lines, dedicated).
- **(b) Inbound references:** none outside the vectors directory.
- **(c) Remains:** as IP-17.
- **(d) Risk:** none. Mechanical.

### IP-19 — `Cybernetic.Intelligence.Vectors.Quantizer` (facade)
- **(a) Delete:** `lib/cybernetic/intelligence/vectors/quantizer.ex` (367 lines). **Delete test:** `test/cybernetic/intelligence/vectors/quantizer_test.exs` (69 lines, dedicated).
- **(b) Inbound references:** none outside the vectors directory (no caller ever existed).
- **(c) Remains:** nothing needs a replacement — facade over two deleted engines.
- **(d) Risk:** none. Mechanical. IP-17/18/19 delete as one set (facade references the engines).

### IP-26 — `Cybernetic.Integrations.SharedLLM.Router`
- **(a) Delete:** `lib/cybernetic/integrations/shared_llm/router.ex` (378 lines; sole file in that directory). **Delete test:** `test/cybernetic/integrations/shared_llm/router_test.exs` (126 lines, dedicated).
- **(b) Inbound references:** none anywhere in lib/test/config/mix.exs (zero callers, confirmed by grep).
- **(c) Remains:** S4's `Cybernetic.VSM.System4.Router` — the single live inference choke point (couplings #1–#2).
- **(d) Risk:** none. Mechanical.

### IP-47 — LLM_CDN "Goldrush" branding (REBRAND, not a deletion)
- **(a) Target module (survives):** `Cybernetic.Capabilities.LLMCDN`, `lib/cybernetic/capabilities/llm_cdn.ex` (477 lines).
- **(b) Every place the Goldrush branding attaches — exactly one:**
  - `lib/cybernetic/capabilities/llm_cdn.ex:3` — moduledoc first line: `Goldrush LLM-CDN for caching and deduplicating LLM requests.`
  - No function names, no telemetry event names, no comments elsewhere in the file carry "Goldrush" (case-insensitive grep of the full file: line 3 only). Telemetry prefix is `[:cybernetic, :capabilities, :llm_cdn]` (line 54) — untouched.
  - `test/cybernetic/capabilities/llm_cdn_test.exs` (217 lines): no "Goldrush" occurrence — untouched.
  - (`lib/cybernetic.ex:8` lists "Reactive Stream Engine (Goldrush)" in the application moduledoc — that is the real Goldrush subsystem, not LLM_CDN branding; not part of this item.)
- **(c) Remains:** the whole LLMCDN module, working as before; only its first moduledoc line changes.
- **(d) Risk:** none. **No behavior-visible renames** — no telemetry, topic, or function name changes. One-line edit.

### IP-43 — `Cybernetic.Core.Security.RateLimiter` (second limiter)
- **(a) Delete:** `lib/cybernetic/core/security/rate_limiter.ex` (202 lines). **Delete test:** `test/cybernetic/core/security/rate_limiter_test.exs` (130 lines, dedicated).
- **(b) Inbound references:** one comment only — `lib/cybernetic/vsm/system4/service.ex:227` ("This path used to check Core.Security.RateLimiter with the budget key passed as…"), a historical note documenting the coupling #1–#2 fix. It stays accurate as history after deletion; **no edit required**. No live callers (grep over lib/test/config).
- **(c) Remains:** `Cybernetic.VSM.System3.RateLimiter` — the single budget choke point. (Namesakes that are NOT this item and survive: `Cybernetic.Edge.Gateway.Plugs.RateLimiter`, S3's limiter.)
- **(d) Risk:** none. Mechanical.

---

## Cluster 7 — Reach beyond itself (KILL)

### IP-21 — `Cybernetic.Integrations.Streaming.LiveStreamRelay`
- **(a) Delete:** `lib/cybernetic/integrations/streaming/live_stream_relay.ex` (383 lines). **Delete test:** `test/cybernetic/integrations/streaming/live_stream_relay_test.exs` (244 lines, dedicated).
- **(b) Inbound references:** only from IP-22's module — `lib/cybernetic/integrations/streaming/twitter_spaces.ex`: `alias` (line 45), `LiveStreamRelay.stop_stream/1` (line 163), `LiveStreamRelay.start_link` (line 242), `LiveStreamRelay.subscribe/2` (line 248). No other references in lib/test/config.
- **(c) Remains:** nothing — no live media surface exists today.
- **(d) Risk:** IP-21 and IP-22 must land in the **same branch** — deleting IP-21 alone breaks IP-22's compilation. As a pair: mechanical.

### IP-22 — `Cybernetic.Integrations.Streaming.TwitterSpaces`
- **(a) Delete:** `lib/cybernetic/integrations/streaming/twitter_spaces.ex` (425 lines). **Delete test:** `test/cybernetic/integrations/streaming/twitter_spaces_test.exs` (192 lines, dedicated).
- **(b) Inbound references:** none outside its own file.
- **(c) Remains:** nothing.
- **(d) Risk:** none beyond the IP-21 pairing above. Mechanical.

### IP-39 — The AMQP → `Core.MCP.Handler` → Registry invocation path
- **Finding: nothing further is deletable. IP-40 + IP-41 are the whole concrete content of this ruling.**
  - `Cybernetic.Core.MCP.Handler` (`lib/cybernetic/core/mcp/handler.ex`, 96 lines) **survives** — per the MCP surface census recommendation (real code, keep). Its `process/1` dispatches `tool_request`/`tool_response`/`discovery` messages into `Cybernetic.Core.MCP.Hermes.Registry.invoke_tool/3`.
  - No production caller exists to remove: grep finds `Handler` referenced only by `test/core/mcp_result_path_test.exs` (88 lines; alias at line 11 — the test's subject is the P0 `Registry.invoke_tool/3` result path; the test **stays**). No AMQP consumer dispatches to `Handler.process/1`; no publisher emits `tool_request` messages (the only other `tool_request` string in lib is an unrelated oh-my-opencode event name in `event_bridge.ex` docs).
  - There is no consumer, dispatch wiring, or supervision entry for this path to delete — it was never assembled at `d765602`.
- **(c) Remains:** `Core.MCP.Handler` itself, the Hermes Registry, in-process invocation, and the Anubis-served `/mcp` catalog — the live tool surfaces.
- **(d) Risk:** none. The ruling executes entirely through IP-40 and IP-41 below.

### IP-40 — Dead `mcp.requests` / `mcp.responses` queue declarations
- **(a) Edit (no file deletion):** `lib/cybernetic/core/transport/amqp/topology.ex` (`Cybernetic.Core.Transport.AMQP.Topology`, the single declaration site):
  - `@queues`: remove the `# MCP queues` entries — `{"mcp.requests", durable: true}` and `{"mcp.responses", durable: true}` (lines 93–94).
  - `@bindings`: remove the `# MCP bindings` entries — `{"cyb.mcp.tools", "mcp.requests", "request"}` and `{"cyb.mcp.tools", "mcp.responses", "response"}` (lines 133–134).
- **(b) Inbound references:** none — no consumer or producer names either queue anywhere in lib/test/config.
- **(c) Remains:** all other Topology declarations (canonical `cyb.sN.*` queues, telemetry, DLX/retry).
- **(d) Risk:** adjacent, **not covered by this item as ruled**: the `cyb.mcp.tools` exchange stays declared after the queues go — via `config/runtime.exs` (`exchanges: %{…, mcp_tools: "cyb.mcp.tools"}`) + `Topology.declare_exchanges/1`, and it appears in the exchange lists of `lib/cybernetic/core/transport/amqp/publisher.ex:17` and `publisher_pool.ex:307`. Removing the exchange is a further decision for Jay; the queues/bindings deletion is mechanical.

### IP-41 — Dead `:mcp` config block
- **(a) Edit (no file deletion):** `config/runtime.exs`, lines **109–113** (the block; line 108 is its `# MCP (Model Context Protocol) Configuration` comment):
  ```
  config :cybernetic, :mcp,
    registry_timeout: 5_000,
    client_timeout: 30_000,
    max_retries: 3,
    enable_vsm_tools: true
  ```
- **(b) Inbound references:** no module reads `Application.get_env(:cybernetic, :mcp)` (per MCP census; re-verified by grep — no `:mcp` config read in lib).
- **(c) Remains:** Anubis server config and Registry settings, which live elsewhere.
- **(d) Risk:** none. Mechanical. (Note: the `:goldrush` block directly below it, lines 116–119, is IP-07 — a Cluster 1 KEEP item, out of Phase 0 scope; do not touch.)

### IP-45 — `Cybernetic.Telegram.Infra.Service` (stub)
- **(a) Delete:** `lib/cybernetic/apps/telegram/infra/service.ex` (7 lines; sole function `push_update/1`, a cast to the S1 TelegramAgent).
- **(b) Inbound references:** none anywhere in lib/test/config. No test file.
- **(c) Remains:** the live Telegram paths — gateway `TelegramController` → Oban `TelegramDispatcher`, and the agent's polling; `Cybernetic.Apps.Telegram.Client` (the real client adapter).
- **(d) Risk:** none. Mechanical.

### IP-24 — `Cybernetic.Integrations.Supervisor` (never started)
- **(a) Delete:** `lib/cybernetic/integrations/supervisor.ex` (69 lines). No test file exists.
- **(b) Inbound references:** none anywhere in lib/test/config (never started by `Cybernetic.Application`, never called).
- **(c) Remains / would-be children:** in code, its `init/1` children are only `{Registry, keys: :unique, name: Cybernetic.Integrations.Registry}` and a `DynamicSupervisor` (`Cybernetic.Integrations.DynamicSupervisor`); its `start_tenant_integrations/2` would start OhMyOpencode VSMBridge/EventBridge/ContextGraph per tenant — zero callers. **LiveStreamRelay, TwitterSpaces, and SharedLLM.Router were never its children in code** (not in `init`, not in the tenant function) — deleting this supervisor orphans nothing, and their deletions (IP-21/22/26) neither depend on nor are affected by this one. The Integrations Registry itself survives: `Cybernetic.Application` starts it directly as a root child (application.ex:378–379).
- **(d) Risk:** none. Mechanical.

---

## Orphan KILLs

### IP-25 — `Cybernetic.Storage.Supervisor` (never started)
- **(a) Delete:** `lib/cybernetic/storage/supervisor.ex` (62 lines). **Delete test:** `test/cybernetic/storage/supervisor_test.exs` (62 lines, dedicated — the only reference to the module anywhere).
- **(b) Inbound references:** none besides its test. Never started by `Cybernetic.Application`.
- **(c) Remains:** the `Cybernetic.Storage` facade and its adapters, called directly (stateless). Its would-be child, `Cybernetic.Storage.Adapters.Memory`, is referenced by the facade/adapters only — nothing starts it through this supervisor today, so deletion changes no runtime behavior.
- **(d) Risk:** none. Mechanical.

### IP-28 — Planner intent (RENAME, not a deletion)
- **(a) Module (verified):** `Cybernetic.Capabilities.Planner.Collaboration`, `lib/cybernetic/capabilities/planner/collaboration.ex` (481 lines). **Test:** `test/cybernetic/capabilities/planner_test.exs` (203 lines; test module `Cybernetic.Capabilities.Planner.CollaborationTest`, alias line 4).
- **(b) Every reference to the "Planner" name:**
  - **Live supervision (this module RUNS):** `Cybernetic.Application` starts `Cybernetic.Capabilities.Supervisor` (application.ex:229; comment line 226 names "planner collaboration"), whose child spec is `{Cybernetic.Capabilities.Planner.Collaboration, Keyword.get(opts, :planner_opts, [])}` — `lib/cybernetic/capabilities/supervisor.ex` lines 45–46, comment line 45, moduledoc line 8, `:planner_opts` default at line 17.
  - **Inside the module:** defmodule (line 1); moduledoc topic list (lines 10–13); topic map `"planner.request" / "planner.response" / "planner.update" / "planner.complete"` (lines 40–43); telemetry prefix `[:cybernetic, :capabilities, :planner]` (line 79); doc/log strings (lines 83, 141); PubSub broadcast tag `{:planner_event, topic, payload}` (line 424); PubSub topics `"planner.*"` / `"planner.plan.#{plan_id}"` (lines 458–459).
  - **Callers of its functions:** none in lib outside the supervisor child spec; no in-repo subscriber to its PubSub topics was found (grep over lib/test).
- **(c) What an honest rename touches:** at minimum — the `defmodule` (and optionally the file path `capabilities/planner/collaboration.ex`), the child spec + `:planner_opts` key in `capabilities/supervisor.ex`, and the test module/alias in `planner_test.exs` (optionally the test file name). If the rename extends to the behavior-visible strings — the four `planner.*` topics, the `planner.plan.*` PubSub topics, the `{:planner_event, …}` tag, and the `[:cybernetic, :capabilities, :planner]` telemetry event — those are protocol names, and renaming them is behavior-visible even though no in-repo consumer was found.
- **(d) Risk:** NOT a plain deletion-style edit. Two open questions for Jay: **(1) the honest name itself** (not proposed here — Jay's call); **(2) rename depth** — module-only (mechanical, leaves `planner.*` topics/telemetry in place under a renamed module) vs full (module + topics + telemetry + broadcast tag). See NOT mechanical.

### IP-42 — `Cybernetic.Transport.CircuitBreaker` (duplicate)
- **(a) Delete:** `lib/cybernetic/transport/circuit_breaker.ex` (150 lines). No test file references it (grep of test/ for `CircuitBreaker` hits only the Adaptive breaker and the edge plug).
- **(b) Inbound references:** none anywhere in lib/test/config.
- **(c) Remains:** `Cybernetic.Core.Resilience.AdaptiveCircuitBreaker` — the live, wired breaker (edge instance, recording since coupling #10), plus the edge `CircuitBreaker` plug that fronts it.
- **(d) Risk:** none. Mechanical.

### IP-44 — `Cybernetic.Security.valid_nonce?/1` (always-true stub) — FIRST per Phase 0 order
- **(a) The stub:** `lib/cybernetic/core/security/security.ex` (6 lines, the whole file is this module):
  ```elixir
  defmodule Cybernetic.Security do
    @moduledoc """
    Nonce + Bloom verification (Rustler NIF placeholder).
    """
    def valid_nonce?(_nonce), do: true
  end
  ```
- **(b) Every caller:** **none.** `grep -rn "valid_nonce"` over lib/, test/, config/, scripts/, mix.exs returns only the definition. Nothing routes through it today.
- **(c) The real check it should have been:** `Cybernetic.Core.Security.NonceBloom` (`lib/cybernetic/core/security/nonce_bloom.ex`) — `check_nonce/1` (line 51), plus `validate_message/1` (line 98). NonceBloom is live and supervised (root child, application.ex:158 and :371).
- **(d) The two candidate dispositions:**
  - **Delete:** remove `lib/cybernetic/core/security/security.ex` outright. Touches exactly 1 file; no callers exist to fix; the armed trap is gone. (Totals below assume this disposition.)
  - **Rewire:** edit the same 1 file — replace the `true` body with a delegation to `Cybernetic.Core.Security.NonceBloom.check_nonce/1`. Touches exactly 1 file; the front door becomes honest but remains uncalled dead code.
  - Either way the always-true function does not survive. Jay picks the disposition; the file count is identical.

### IP-46 — TestEvolution leftovers
- **(a) Delete:** `lib/test_evolution.ex` (20 lines, module `TestEvolution`) and `lib/test_evolution.ex.bak` (14 lines). Filenames verified at `d765602`.
- **(b) Inbound references:** none anywhere in lib/test/config.
- **(c) Remains:** nothing needed.
- **(d) Risk:** none. Mechanical. (The `.bak` is not compiled; both files sit in `lib/` and the `.ex` is compiled with the app today.)

---

## The one BUILD — IP-30: retry-with-backoff (scope only)

- **RetryHelper (the phantom):** `Cybernetic.Core.Transport.RetryHelper`, `lib/cybernetic/core/transport/retry_helper.ex` (210 lines) — fully written (exponential backoff, jitter, retry-count headers, poison routing per its moduledoc), referenced by **nothing** outside itself (grep over lib/test/config).
- **The live dead-letter path (what exists today):**
  - The five canonical queues in `Topology` (`cyb.s1.ops`, `cyb.s2.coord`, `cyb.s3.control`, `cyb.s4.llm`, `cyb.s5.policy`) each carry `{"x-dead-letter-exchange", :longstr, "vsm.dlx"}` arguments (topology.ex lines 56–87); `vsm.dlx` (fanout) binds to `dlq` (line 145) and to `cyb.events.retry` (line 148).
  - The shared consumer `Cybernetic.VSM.AMQPConsumer` (`lib/cybernetic/vsm/amqp_consumer.ex`) acks after dispatch (line 181) and `Basic.reject(channel, tag, requeue: false)` on handler failure/exception (lines 186, 192) — reject-without-requeue is what dead-letters.
  - S4's own consumer (`lib/cybernetic/vsm/system4/amqp_consumer.ex`) mirrors this: ack line 46, `Basic.reject(..., requeue: false)` line 50.
  - Broker-side retry assets are **already declared but unused**: queue `cyb.events.retry` (15 s `x-message-ttl`, dead-letters back to `cyb.events`; topology.ex ~lines 110–117) and `cyb.events.failed` — nothing consumes `cyb.events.retry` and no code deliberately routes failures into it.
- **Insertion point (the seam):** the reject branches of the two consumers — `Cybernetic.VSM.AMQPConsumer` (shared S1/S2/S3/S5 path) and `Cybernetic.VSM.System4.AMQPConsumer` — where a failed delivery is currently rejected straight to the DLX. Bounded backoff retry goes there, either by wiring `RetryHelper` at those call sites (in-process attempt counting via message headers) or by routing failures through the already-declared `cyb.events.retry` TTL queue (broker-native delayed retry). **That fork is the build's one design decision; not designed here.**
- **Files a build would touch:** `lib/cybernetic/core/transport/retry_helper.ex` (wire in, or retire in favor of the broker-native route), `lib/cybernetic/vsm/amqp_consumer.ex`, `lib/cybernetic/vsm/system4/amqp_consumer.ex`, and — only under the broker-native option — `lib/cybernetic/core/transport/amqp/topology.ex`. Plus tests for both consumers.

---

## Proposed branch split

| Branch | Contents | Rationale |
|---|---|---|
| `phase0/kill-orphans` | IP-44 first (own commit), then IP-25, IP-42, IP-46 | The armed stub lands first per the approved Phase 0 order; the rest are the smallest, cleanest deletions in the phase. |
| `phase0/kill-cluster5` | IP-16, IP-17, IP-18, IP-19, IP-26, IP-43, IP-47 | One ruling, one branch — independently revertible; contains the phase's only cross-scope edit (Intelligence.Supervisor). |
| `phase0/kill-cluster7` | IP-21 + IP-22 (same branch — required pairing), IP-24, IP-45, IP-40, IP-41 | One ruling, one branch; IP-39 executes entirely inside this branch via IP-40/IP-41. |
| `phase0/rename-ip28-planner` | IP-28 only | The only item with open Jay questions (name + rename depth); isolated so it cannot block the deletions. |
| `phase0/build-ip30-retry` | IP-30 only | A build, never mixed with deletions; carries the phase's one design fork. |

## Totals (deletion + rebrand work; IP-44 counted under the delete disposition)

- **Files deleted: 24** — 15 in `lib/` (IP-16, 17, 18, 19, 26, 43, 21, 22, 24, 45, 25, 42, 44, 46×2) and 9 test files (DeterministicCache, PQ, VQ, Quantizer, SharedLLM.Router, Core.Security.RateLimiter, LiveStreamRelay, TwitterSpaces, Storage.Supervisor tests).
- **Files edited: 4** — `lib/cybernetic/intelligence/supervisor.ex` (IP-16), `lib/cybernetic/core/transport/amqp/topology.ex` (IP-40), `config/runtime.exs` (IP-41), `lib/cybernetic/capabilities/llm_cdn.ex` (IP-47, one line).
- **Rename (IP-28): 3 files edited** — `capabilities/planner/collaboration.ex`, `capabilities/supervisor.ex`, `test/cybernetic/capabilities/planner_test.exs` (plus optionally the application.ex:226 comment and the two file names).
- **Test files touched: 10** — 9 deleted + 1 edited (planner test). No shared test file needs an edit for any deletion.
- **Build (IP-30), counted separately:** 3 files edited (RetryHelper, both consumers), +1 conditional (Topology, broker-native option only), plus consumer tests.

---

## NOT mechanical

- **IP-28 (planner rename)** — the module is LIVE (started via `Cybernetic.Capabilities.Supervisor`, application.ex:229 → supervisor.ex:46), and "Planner" is baked into behavior-visible protocol strings: PubSub topics `planner.request/response/update/complete` and `planner.plan.#{id}`, broadcast tag `{:planner_event, _, _}`, telemetry `[:cybernetic, :capabilities, :planner]`. No in-repo consumer of those strings was found, but renaming them is a protocol change, not a rename. Blocked on two Jay decisions: the honest name, and rename depth (module-only vs full).
- **IP-16 (DeterministicCache)** — mechanically small, but the deletion must edit `Cybernetic.Intelligence.Supervisor` (child spec, alias, and the `cache:` keys in `get_all_stats/0`/`health_check/0`), a module owned by IP-23 under the DEFERRED Cluster 3 ruling. Without that edit the surviving module does not compile.
- **IP-39 (AMQP → Handler path)** — there is nothing to delete beyond IP-40/IP-41: no consumer, no dispatch wiring, no supervision entry exists at `d765602`, and `Core.MCP.Handler` itself stays per the MCP census recommendation. The ruling's concrete content is exhausted by IP-40 + IP-41.
- **IP-40 (adjacent exchange)** — deleting the queues/bindings leaves the `cyb.mcp.tools` exchange declared (runtime.exs exchanges map, `Topology.declare_exchanges/1`, and the exchange lists in `publisher.ex:17` / `publisher_pool.ex:307`). Removing the exchange is not covered by the IP-40 ruling as written — Jay's call whether it rides along.
- **IP-44 (valid_nonce?)** — the deletion itself is clean (zero callers tree-wide), but it carries a disposition choice Jay reserved (delete the file vs rewire its body to `NonceBloom.check_nonce/1`). One file either way; not a plain deletion until he picks.
- **IP-30 (retry build)** — a build, not a deletion, with a genuine fork: wire the existing `RetryHelper` at the two consumer reject sites (shared VSM consumer + S4's own consumer — two sites, not one), or go broker-native through the already-declared-but-unconsumed `cyb.events.retry` TTL queue. Scope names the seam; the fork is Jay's.
