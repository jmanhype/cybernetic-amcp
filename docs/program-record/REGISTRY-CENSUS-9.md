# Registry Census — Axiomatic Design Coupling #9 (Parallel Registries)

**Repo:** jmanhype/cybernetic-amcp, main @ `e4fb705` (verified 2026-11-27, read-only census — no code changed)
**Register entry:** FR8 (capabilities/MCP) is served by two DPs with no defined boundary —
`Cybernetic.Core.MCP.Hermes.Registry` and `Cybernetic.Capabilities.Registry`.
**Headline finding:** the coupling is real but asymmetric. The Hermes Registry is the only live
registry (invocation works, Craft bridge feeds it). The Capabilities Registry is started in the
full tree but has **zero registrants and zero consumers in `lib/`** — every call site is a test.
And the tool catalog actually served to external MCP clients at `/mcp` belongs to a **third**,
independent surface (`OhMyOpencode.MCPProvider`'s compile-time `@tool_specs`) that touches
neither registry.

---

## Decision sheet (for Jay)

- **(A) Division of labor + bridge — RECOMMENDED. Medium effort (≈ the embeddings branch, #4).**
  Hermes Registry stays the single invocation registry. Capabilities Registry becomes the
  discovery index it claims to be: a small projection mirrors Hermes registrations (builtins +
  `craft_*`) into it as searchable capability records, so `discover/1` can finally find real
  tools. The dead registration surfaces that blur the boundary (MCP.Server's capture-handler
  registrations, MCP.Core's mock-tool discovery) are deleted/quarantined in the same branch.
- **(B) Merge — not recommended. Large effort, negative expected value.** One registry is live
  and load-bearing (result-path fix, Craft bridge); the other is empty in production and has no
  invocation API at all. Merging forces a union data model (handler vs embedding record) that
  no caller needs, and risks the working invocation path to unify a room with nobody in it.
- **(C) Documented separation — not sufficient. Small effort.** The overlap is *mostly*
  nominal, but not entirely: `discover/1` is a real, tested API that can never return a real
  tool, and MCP.Server holds a dormant name-collision landmine (it would overwrite the
  `vsm_query`/`crdt_merge`/`send_telegram` builtins with undispatchable handlers if its
  `init/2` ever ran). Docs fix neither.

---

## 1. Registrants

### 1a. Into `Cybernetic.Core.MCP.Hermes.Registry` (ETS `:hermes_tools`)

Registration API: `register_tool/5` — `lib/cybernetic/core/mcp/hermes/registry.ex:48`,
handler at `registry.ex:117` (ETS `:set` insert — **same name silently overwrites**).

| # | Registrant | What it registers | Status |
|---|---|---|---|
| 1 | Builtins — `register_builtin_tools/0`, registry.ex:238, fired by `handle_info(:register_builtin_tools)` 100 ms after init | 6 tools, `{module, function}` handlers: `vsm_query` (:241), `crdt_merge` (:251), `crdt_query` (:259), `telemetry_emit` (:269), `generate_nonce` (:279), `send_telegram` (:289) | LIVE (but see §5 — 4 of 6 handlers are broken) |
| 2 | Craft bridge — `Cybernetic.Core.MCP.CraftBridge.register_tool/1`, `lib/cybernetic/core/mcp/craft_bridge.ex:208`, driven by `do_register_tools/0` (:194) from `handle_info(:register_tools)` (:131) at bridge init | One `"craft_" <> remote_name` tool per Craft server tool (115 with the widened toolsets), handler `{:forward, CraftBridge, remote_name}`, `parameters` = the remote tool's full JSON `inputSchema`, capabilities `["craft", "external"]`, metadata `%{source: "craft-anything", remote_name: …}` | LIVE, gated: bridge starts only when `config :cybernetic, :craft_mcp, enabled: true` (default false) — `lib/cybernetic/application.ex:107` |
| 3 | `Cybernetic.MCP.Core` mock discovery — `handle_info(:discover_tools)`, `lib/cybernetic/core/mcp/core.ex:121` | 3 mock tools (`search`, `calculate`, `analyze`), handler `{MCP.Core, :mock_handler}` | **DEAD** — MCP.Core is not in any supervision tree (no child in application.ex) and has no `lib/` callers; only `test/core/mcp_core_test.exs` starts it |
| 4 | `Cybernetic.Core.MCP.Server.register_tools/1`, `lib/cybernetic/core/mcp/server.ex:73` | 4 tools (`vsm_query`, `crdt_merge`, `telemetry_probe`, `send_telegram`) with **function-capture handlers** (`&handle_vsm_query/2` etc.) | **DEAD + dangerous** — zero callers; the `use Hermes.Server` integration is commented out (server.ex:8). Captures match neither `invoke_handler` clause (registry.ex:315, :326), so invocation would die inside the Task and the caller would hang to the 30 s timeout. Three of its names collide with builtins — if `init/2` ever ran, ETS last-write-wins would replace working builtins with undispatchable ones |
| 5 | Tests | `test/core/mcp_craft_bridge_test.exs:48,65` registers `fake_echo`/`fake_raiser` forward tools to prove the dispatch contract | Test-only |

### 1b. Into `Cybernetic.Capabilities.Registry` (GenServer state maps)

Registration API: `register/1` — `lib/cybernetic/capabilities/registry.ex:71`
(duplicate names rejected with `{:error, :name_already_registered}` — stricter than Hermes).

| # | Registrant | What it registers | Status |
|---|---|---|---|
| — | **None in `lib/`** | — | `grep "Capabilities.Registry"` across `lib/` hits only its supervisor (`lib/cybernetic/capabilities/supervisor.ex:38`) and a historical mention in `lib/cybernetic/intelligence/embeddings.ex:9`. No boot registration, no dynamic registration, no planner/handoff registration |
| 1 | Tests only | `test/cybernetic/capabilities/registry_test.exs` (register/get/list/discover throughout) and `test/cybernetic/intelligence/embeddings_wiring_test.exs:128,135` (`gem_appraisal`, `engine_repair`) | Test-only |

### 1c. Adjacent registration surfaces (not either registry — part of the boundary problem)

- **`Cybernetic.Capabilities.MCPRouter.register_server/1`** (`lib/cybernetic/capabilities/mcp_router.ex:65`) — registers *remote MCP servers* (name/url/tool-name list) in its own GenServer state + tool index. Zero `lib/` registrants or consumers; only `test/cybernetic/capabilities/mcp_router_test.exs`. Started in the full tree (supervisor.ex:44) and does real HTTP dispatch (`dispatch_tool_call/4`, mcp_router.ex:371, POSTs to `#{server.url}/tools/#{tool_name}`) — for servers nobody registers.
- **`Cybernetic.Integrations.OhMyOpencode.MCPProvider`** — compile-time `@tool_specs` map; `init/2` registers each into the hermes_mcp *session frame* (`lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:116`). **This is the catalog actually served to external clients** at the edge `/mcp` scope (`lib/cybernetic/edge/gateway/router.ex:61`). It never reads or writes either registry.
- **`Cybernetic.Schemas.Capability.Manifest`** (`lib/cybernetic/schemas/capability/manifest.ex`) — an Ecto schema for DB-persisted capability manifests: a *third* capability data model. Zero references anywhere in `lib/`, `test/`, or `priv/`.
- `Cybernetic.Plugin.Registry` (`lib/cybernetic/plugin_registry.ex`) — plugin modules, unrelated concern; noted only to close the "registry" namespace sweep. (`Hermes.Server.Registry` at application.ex:141 is the hermes_mcp library's own process registry — a namesake, not a tool registry.)

## 2. Consumers

### 2a. Of the Hermes Registry

Query/invoke API: `list_tools/0` (registry.ex:53), `get_tool/1` (:98, direct ETS read),
`invoke_tool/3` (:106), `await_ready/1`, `get_stats/0`.

| Consumer | Call | Path it serves | Status |
|---|---|---|---|
| `Cybernetic.Core.MCP.Handler.process/1` | `invoke_tool` `lib/cybernetic/core/mcp/handler.ex:35`; `list_tools` handler.ex:73 (discovery messages) | MCP message shim (`tool_request`/`discovery`) | No `lib/` callers — exercised only by `test/core/mcp_result_path_test.exs:65,83` |
| `Cybernetic.Core.MCP.Server.handle_tool/3` | `invoke_tool` server.ex:23 | Would-be Hermes server tool handling | DEAD (see §1a #4) |
| `Cybernetic.MCP.Core.call_tool/3` | own mock path (per Nov 24 work, returns a hard-coded mock result; its tests assert the mock) | — | DEAD (never started) |
| `application.ex:242` | `await_ready(2_000)` in a boot Task | Boot readiness gate ("S1–S5 workers can assume availability") | LIVE |
| `lib/mix/tasks/cyb.probe.ex:44` | `await_ready` + `list_tools` | Operator diagnostics | LIVE |
| CraftBridge itself | `await_ready` craft_bridge.ex:132 | Registration precondition | LIVE (when gate enabled) |
| `test/system_validation.exs:90`, `test/test_system.exs:26,103` | `list_tools` / `invoke_tool("vsm_query", …)` | Standalone scripts (not suite tests) | Script-only |

**Net:** no live external/user-facing path invokes through the Hermes Registry today. The
served `/mcp` endpoint is MCPProvider's own catalog (§1c). The Registry's invocation path is
proven by tests and the probe task, and is where Craft tools become callable when the gate opens.

### 2b. Of the Capabilities Registry

Query API: `get/1` (registry.ex:83), `get_by_name/1` (:89), `list/0` (:95), `discover/2`
(:101), `match_semantic/2` (:107), `update_embedding/2` (:113), `stats/0` (:119),
`unregister/1`.

**Every consumer is a test.** `registry_test.exs` and `embeddings_wiring_test.exs` are the only
callers of any of these functions. Within the Capabilities subsystem itself, nothing consults
the registry: `grep "Registry\."` over `lib/cybernetic/capabilities/` returns zero hits outside
registry.ex — Planner.Collaboration and Execution.Handoff never look a capability up, and
nothing ever calls a capability's `provider`.

## 3. Data model

**Hermes `%Tool{}`** (registry.ex:14): `name` (ETS key), `description`, `parameters` (map —
atom-typed sketches for builtins, real JSON Schema for Craft tools), `handler` —
`{module, atom}` dispatched by arity 2→1→0 (registry.ex:326) or `{:forward, module,
remote_name}` (registry.ex:315); `capabilities: [String.t()]` (free-form tags — **no API
searches them**); `metadata` map. A tool is *invocable*: the registry owns the call path,
stats, and invocation lifecycle.

**Capabilities `capability` map** (registry.ex:34 type; `build_capability/1` :309): `id`
(UUID), `name` (unique), `description`, `embedding: [float] | nil`, `inputs: [atom]`,
`outputs: [atom]`, `provider: module`, `version`, `metadata`, `registered_at`. A capability
is a *discovery record*: cosine-similarity `discover/2` + keyword fallback, threshold/limit/
filter opts. **There is no invocation API** — `provider` is validated at registration and
never called by anything.

Two further frictions inside the Capabilities model:

- `register/1` does **not** embed the description. `build_capability` copies `attrs[:embedding]`
  verbatim (usually nil), and `discover`'s semantic path filters nil embeddings out
  (registry.ex, `handle_call({:discover, …})`). The only working discovery flow is the
  two-step register → `update_embedding/2` sequence, and it exists only in
  `embeddings_wiring_test.exs:141` — despite the module's own moduledoc example showing
  register-then-discover as one flow.
- Genuine overlap with Hermes is limited to `name` + `description` + `metadata` (+ Hermes's
  unused `capabilities` tag list vs Capabilities' `inputs`/`outputs`). A capability's
  `provider` ≈ a tool's handler *module*, but with no function name and no dispatch — they
  are cousins at the catalog level, different species at the execution level.

## 4. Lifecycle

| | Hermes Registry | Capabilities Registry |
|---|---|---|
| Started by | Root supervisor, **full tree** (application.ex:159) **and minimal test tree** (application.ex:367, comment "for capability tests") | `Cybernetic.Capabilities.Supervisor` (supervisor.ex:38), itself a **full-tree-only** root child (application.ex:219). Absent in minimal mode — its tests start it standalone |
| Storage | ETS `:hermes_tools`, `:protected`, owned by the GenServer (registry.ex, `init/1`); stats/invocations in GenServer state | Plain maps in GenServer state (`capabilities`, `name_index`). No ETS/DETS/DB |
| On restart | ETS table dies with its owner, is recreated, builtins re-register after 100 ms. **Craft tools do not come back**: CraftBridge registers once at its own init (craft_bridge.ex:111, :131) with startup-only retries and never monitors the Registry — a Registry restart silently drops all `craft_*` tools until the bridge itself restarts. Stats reset | All capabilities lost (state was the only copy). In production this is currently unobservable — the registry is always empty |
| Persistence | None | None — despite the orphaned Ecto `Schemas.Capability.Manifest` (§1c) implying a DB-backed design that was never wired |

## 5. Dead / orphaned surface

**Hermes builtins pointing at missing targets** (register_builtin_tools, registry.ex:238):

| Tool | Handler target | Verdict |
|---|---|---|
| `vsm_query` (:241) | `Cybernetic.Apps.VSM.Query.execute` | **Module does not exist** (`lib/cybernetic/apps/` contains only `telegram/infra/service.ex` and `telegram/telemetry/telemetry.ex`). Invocation rescues to `{:error, …}` |
| `crdt_merge` (:251) | `Cybernetic.Core.CRDT.Graph.merge` | Target exists — `merge/1` at `lib/cybernetic/core/crdt/graph.ex:174`; arity dispatch calls it with `[params]`. The only functional builtin besides the nonce |
| `crdt_query` (:259) | `Cybernetic.Core.CRDT.Graph.query` | **Function does not exist** — no `def query` in graph.ex; queries live in `Cybernetic.Core.CRDT.GraphQueries` (`lib/cybernetic/core/crdt/graph_queries.ex:1`) |
| `telemetry_emit` (:269) | `Cybernetic.Core.Telemetry.emit` | **Module does not exist** (no `defmodule Cybernetic.Core.Telemetry` in `lib/`) |
| `generate_nonce` (:279) | `Cybernetic.Core.Security.NonceBloom.generate_nonce` | Works — `generate_nonce/0` at `lib/cybernetic/core/security/nonce_bloom.ex:41`; proven live by `test/core/mcp_result_path_test.exs:33` |
| `send_telegram` (:289) | `Cybernetic.Apps.Telegram.Client.send_message` | **Module does not exist** |

So 4 of 6 builtins are registrations to nowhere — `list_tools` advertises tools that can only
error. (Fixing the targets themselves is the older P0 leftovers list; what matters for #9 is
that the *registry* cannot distinguish a real registration from a dead one.)

**Other dead surface:**

- MCP.Server's 4 capture-handler registrations + name collisions (§1a #4) — dormant landmine.
- MCP.Core's mock registrations (§1a #3) and its mock `call_tool` — a fake third catalog.
- Capabilities.Registry: the entire public API has zero `lib/` callers (§2b) — the registry is
  a started-but-empty process in every production boot.
- Capabilities.MCPRouter: full API, real HTTP dispatch, zero `lib/` callers (§1c).
- `Schemas.Capability.Manifest`: zero references (§1c).
- Hermes `Tool.capabilities` tags: written by every registrant, read by no one (no search API).
- `Cybernetic.MCP.HermesClient` / `MAGGAdapter` (`lib/cybernetic/core/mcp/transports/`):
  stubs off the live path (CraftClient's moduledoc, `lib/cybernetic/core/mcp/craft_client.ex:23`,
  records HermesClient as the stub it is) — adjacent MCP surface, not registry state.

## 6. Overlap verdict

- **Any entity reachable through both registries today? No.** No name is registered in both:
  the Capabilities Registry is empty outside tests, and the test suites use disjoint names.
  No handler is reachable from both — Capabilities has no dispatch at all.
- **Any caller that consults both? No.** The consumer sets (§2) are disjoint; nothing in
  `lib/` references both modules.
- **Silent incompleteness? Yes — three directions:**
  1. `Capabilities.discover/1` can never discover any tool that actually exists (builtins,
     `craft_*`, MCPProvider's served tools): nothing registers them there, and even manual
     registration wouldn't embed (§3).
  2. Hermes `list_tools` (Handler discovery, probe task) knows nothing of capabilities —
     acceptable *if* capabilities were a separate concern, but FR8's discovery story is told
     by the Capabilities moduledoc, which describes a system that isn't connected to anything.
  3. The externally served `/mcp` catalog (MCPProvider `@tool_specs`) is disjoint from both —
     an external client sees a third set of tools that neither registry can list or invoke.

**Verdict:** the FR8 coupling is not two live DPs stepping on each other; it is one live DP
(Hermes: registration + invocation), one inert DP (Capabilities: discovery over an empty set),
and two unregistered DPs at the edges (MCPProvider's served catalog, MCPRouter's remote-server
index). The design fault is that *discovery* and *invocation* — the two halves of FR8 — live
in modules that never exchange a single record.

## 7. Recommendation — (A) Division of labor + bridge, narrowly scoped

**Boundary:** Hermes Registry owns MCP tool registration + invocation (unchanged — it's the
proven path: result-path fix, Craft bridge, probe). Capabilities Registry owns discovery:
semantic search over *what exists*. The bridge is a **one-way projection from Hermes to
Capabilities**, because invocation is the source of truth and discovery is a view of it.

**Concrete change set:**

1. **Projection bridge** (new small module, e.g. `Cybernetic.Capabilities.ToolProjection`,
   started under `Capabilities.Supervisor`): subscribes to Hermes registrations and mirrors
   each tool into `Capabilities.Registry` as a capability record — `name`, `description`,
   `provider: Cybernetic.Core.MCP.Hermes.Registry`, `metadata: %{mcp_tool: name, source:
   :hermes | :craft}`, embedding computed via `Cybernetic.Intelligence.Embeddings` from
   name+description (fixing the register-doesn't-embed gap for projected records). Hermes
   needs one addition: a registration notification (telemetry event on `register_tool`, which
   already logs — emit `[:cybernetic, :mcp_registry, :tool_registered]`) so the projection
   is event-driven, plus a boot-time catch-up pass over `list_tools/0` (ordering: Capabilities
   starts after Hermes in the full tree — application.ex:159 vs :219 — so catch-up suffices
   for builtins; Craft registrations arrive later and come through the event).
   *Registry-restart behavior improves as a side effect:* the catch-up pass is also the
   projection's resync; document that Craft tools still need the bridge restart caveat (§4)
   or re-emit on `await_ready` — pick resync-on-ready in the projection, which heals both.
2. **Boundary enforcement on the Hermes side:** delete `MCP.Server.register_tools/1`'s
   capture registrations and `MCP.Core`'s mock discovery registrations — or, if deleting the
   modules is out of scope for this branch, strip just the registration code and mark the
   modules deprecated in their moduledocs. The name-collision landmine (§1a #4) must not
   survive the fix. (Deleting MCP.Core/MCP.Server outright is cleaner; both have tests that
   assert mock behavior — those tests go with them, listed explicitly in the commit.)
3. **Docs/naming:** Capabilities moduledoc rewritten to state the boundary (discovery index
   over Hermes-registered tools; `provider` = the invoking registry); Hermes moduledoc gains
   the mirror statement. `Schemas.Capability.Manifest` and `Capabilities.MCPRouter` are
   explicitly declared out-of-scope orphans in the Issue #86 receipts — not silently left as
   apparent parts of FR8. (MCPRouter is a remote-server *client* index; if it is ever wired,
   it registers its servers' tools into Hermes like CraftBridge does — state that as the rule.)
4. **Not in this branch:** fixing the 4 broken builtin handler targets (§5) — that's the
   standing P0-leftover work, independent of the boundary. The projection faithfully mirrors
   them; discovery finding a tool whose handler is dead is a pre-existing defect, not a new one.

**Tests that prove the boundary:**

- Projection test: with both registries started, `Capabilities.discover("cryptographic nonce")`
  returns the projected `generate_nonce` capability; a registered `craft_*`-shaped tool is
  discoverable by description keywords/semantics.
- No-double-registration test: projected names don't collide with a manually registered
  capability of the same name (projection skips/logs on `:name_already_registered`).
- Boundary test: `MCP.Server`/`MCP.Core` no longer insert into `:hermes_tools` (or the modules
  are gone); `:ets.tab2list(:hermes_tools)` after boot contains exactly builtins (+ craft when
  gated).
- Regression: existing suites unchanged — `mcp_result_path_test`, `mcp_craft_bridge_test`,
  capabilities `registry_test`, `embeddings_wiring_test` all pass; full suite vs the
  60-failure baseline, zero new.

**Risk points:** (1) startup ordering/races — the projection must tolerate Hermes not yet
ready (mirror the CraftBridge `await_ready` + retry pattern, don't invent a new one);
(2) embedding provider availability in test env — use the existing
`Cybernetic.TestSupport.EmbeddingsProvider` seam (coupling #4) so tests stay offline;
(3) projection loops — the projection must never register *into Hermes*, only into
Capabilities, and must tag projected records so a future reverse bridge can't echo them back.

**Effort: medium** — one new module + one telemetry emit + catch-up logic + tests; deletions
are mechanical. Comparable to coupling #4 (one shared module + wiring + tests), well under
coupling #6 (census + two stages + a new consumer module + dispatch table).

**Rejected options:**

- **(B) Merge:** costs a union data model (invocable handler vs embedding record), a migration
  of the Craft bridge and result-path code onto new ground, and re-testing the one MCP path
  that provably works — to absorb a registry with zero production records and zero consumers.
  If Capabilities later grows real provider-execution semantics, revisit; today there is
  nothing to merge *in*.
- **(C) Documented separation:** cheapest, and the honest fallback if Jay wants the register
  closed without new code — but it leaves `discover/1` as a tested API over an empty set and
  leaves MCP.Server's collision landmine armed. It closes the register entry by redefining
  it, not by fixing it.
