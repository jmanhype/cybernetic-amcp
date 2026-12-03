# MCP Surface Census — Full Surface (follow-on to Registry Census #9)

**Repo:** jmanhype/cybernetic-amcp, main @ `a81034154d2ba1d93d52bb7bfbf522d360d498fb`
(verified 2026-11-27 via `git log`/`git rev-parse`; read-only census — no code changed, no branch created)
**Scope:** everything the #9 registry census (`REGISTRY-CENSUS-9.md`, against `e4fb705`) left open.
The #9 projection has since merged (that is what `a810341` is), so §5 below is assessed against
the *current* code, not the #9 census's snapshot. The 4 broken Hermes builtin handler targets
(`vsm_query`, `crdt_query`, `telemetry_emit`, `send_telegram` — registry.ex:266/284/294/314) are
being fixed on a separate in-flight branch and are out of scope here except where noted.

**Headline:** the MCP surface has exactly one externally served catalog (`/mcp`, §1), one live
internal registry (Hermes, covered by #9), one purpose-built external client that works (Craft),
and a tail of stubs, an orphan router, and dead config. Nothing below is on fire; the decisions
are about which of these surfaces are *real product* and which are scaffolding to delete.

---

## Decision sheet (for Jay)

- **1. Served `/mcp` catalog (MCPProvider) — DISJOINT from Hermes, but its tools are real.**
  8 tools (`code_analysis.*`, `database.*`) served via Hermes StreamableHTTP; handlers do real
  work (heuristics-grade code analysis; real SQL for `database.query`, canned data for
  schema/analyze). Zero name overlap with the Hermes catalog. **Options:** (a) leave as-is —
  it works and is tested; (b) unify — register the two tool modules in Hermes and make the
  provider a thin Hermes-server front over `Registry.invoke_tool/3` (medium); (c) union —
  provider additionally exposes Hermes tools (medium). **Recommendation: (a) now, (b) only if
  an external client ever needs the Hermes/Craft tools over HTTP — and do (b) *after* the
  Anubis migration (§6), not before.** Effort to unify: medium.
- **2. Stubs (MCP.Core, HermesClient, MAGGAdapter) — DELETE all three. Small effort.**
  Zero `lib/` callers for each; none is on a live path. "Finishing" any of them means building
  an MCP *client* stack nothing consumes (and the one real client need — Craft — already
  bypasses HermesClient with a purpose-built client). Deleting costs their test files:
  `mcp_core_test.exs` (8 tests asserting the mock), `hermes_mcp_client_test.exs` (16 tests
  asserting stub behavior), plus the `test_hermes_live.exs` script. MAGGAdapter has no tests
  and no callers at all — a 6-line placeholder returning `{:ok, :stub}`.
- **3. Capabilities.MCPRouter (orphan) — DELETE. Small effort.**
  Verified: started in the full tree (Capabilities.Supervisor) but no route, plug, or `lib/`
  caller ever reaches it; its only consumers are its own 19 tests. Its dispatch is a bespoke
  non-MCP HTTP convention (`POST {url}/tools/{tool}`), not JSON-RPC — wiring it "for real"
  would mean inventing a remote-server fleet that doesn't exist. Deleting removes one started
  process and its test file. (If remote MCP servers are ever wanted, the Craft pattern —
  purpose-built client + register into Hermes — is the house template.)
- **4. Craft gate — flipping it is a CONFIG-ONLY change, and it fails safe. No branch needed
  to flip; small hardening optional.** `enabled: true` in `config.exs` (or runtime env config)
  is the whole change. If the `craft-anything-cli` binary is absent, boot does **not** crash:
  the client stops with `:command_not_found`, the bridge logs an error and registers nothing.
  Real costs when on: an external process spawn at boot, ~10 s worst-case registration retry
  window (async — boot itself isn't blocked), and 115 `tool_registered` events → 115 embedding
  computations in the #9 projection. **Recommendation: flip it when Jay wants Craft tools live;
  optionally first move `command:` to an absolute path in prod config (PATH dependence is the
  only sharp edge).**
- **5. Hermes restart gap — REAL and still open; the fix is small and the signal already
  exists.** CraftBridge never monitors the Registry and registers exactly once; a Registry
  restart (ETS dies with it) permanently loses all `craft_*` tools until the bridge restarts.
  The Registry already emits `[:cybernetic, :mcp_registry, :ready]` after re-registering its
  builtins — the #9 projection resyncs on exactly that event — but the bridge doesn't listen.
  **Recommendation: bridge subscribes to the same `:ready` event and re-runs its registration
  (idempotent — ETS insert overwrites). Small effort, no new machinery.**
- **6. Anubis migration — MEDIUM-LARGE; defer until after items 2/3/5 (deletions shrink the
  surface it touches).** Direct `Hermes.*` library API use is confined to three files
  (MCPProvider, edge router, application.ex) plus two test files — the repo's own
  `Hermes.Registry` is a *namesake*, not the library's, and the Craft client no longer uses
  Hermes at all (verified). But Anubis is not a rename-only bump: the package is
  `anubis_mcp` (now at 2.x), namespaces move `Hermes.*` → `Anubis.*`, and the server API is
  component-based (`Anubis.Server.Component, type: :tool`), so MCPProvider's
  register-in-`init` + `handle_tool_call/3` shape needs restructuring, not just re-aliasing.
  **Recommendation: schedule as its own branch after the deletions; re-verify the Anubis API
  against the then-current release at that time (it is moving fast — 1.x → 2.x already).**

**Suggested sequencing:** (i) delete stubs + MCPRouter (items 2+3, one small branch) →
(ii) CraftBridge `:ready` re-registration (item 5, small) → (iii) flip the Craft gate whenever
Jay wants it (item 4, config only, independent) → (iv) Anubis migration (item 6) →
(v) `/mcp` unification (item 1b) only if a concrete external consumer appears, and only after
(iv) so the unified server is built once, on the surviving library API.

---

## 1. The served `/mcp` catalog — `OhMyOpencode.MCPProvider`

**What it is.** A `Hermes.Server` (hermes_mcp library) server module,
`lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:9-12`, started in the full
supervision tree with `transport: :streamable_http` (application.ex:147) alongside the
library's session registry `Hermes.Server.Registry` (application.ex:141). The edge router
forwards all of `/mcp` to `Hermes.Server.Transport.StreamableHTTP.Plug` with
`server: MCPProvider` (router.ex:61-69).

**Reachability / auth.** The `/mcp` scope pipes through `:mcp` = RequestId + OIDC +
TenantIsolation plugs (router.ex:35-40). The OIDC plug rejects with 401 in prod mode when no
bearer token / API key authenticates, but in dev/test mode it allows the request and assigns a
default tenant (plugs/oidc.ex:44-48). Inside the provider, 4 of 8 tools carry
`requires_auth?: true` and are refused unless the Hermes frame carries an `auth_context`
(mcp_provider.ex:158-166); calls are also rate-limited per client through
`System3.RateLimiter` with the `{:mcp_tools, client_id}` budget (mcp_provider.ex:168-192;
budget defined at rate_limiter.ex:358).

**The catalog** — compile-time `@tool_specs` (mcp_provider.ex:18-110), registered into the
per-session Hermes frame in `init/2` (mcp_provider.ex:116-134):

| Tool | Auth | Handler reality |
|---|---|---|
| `code_analysis.analyze` | no | **Real (heuristic)** — `CodeAnalysisTool.execute("analyze", …)`: line/regex metrics, cyclomatic/cognitive/Halstead approximations, pattern & anti-pattern string checks (code_analysis_tool.ex:145-160, 223-260) |
| `code_analysis.generate` | no | **Real (templates)** — string templates for genserver/mcp_tool/supervisor/test; unknown template returns a "not found" comment as the code (code_analysis_tool.ex:162-186, 333+) |
| `code_analysis.refactor` | no | **Mostly no-op** — only `extract_function` transforms anything; every other pattern returns the input unchanged (code_analysis_tool.ex:439-455) |
| `code_analysis.security_scan` | no | **Real (regex-grade)** — 3 vulnerability patterns; directory mode is a stub string, "Directory scanning not implemented" (code_analysis_tool.ex:188-202, 571-574) |
| `database.query` | yes | **Real SQL** — read-only enforced (SELECT/WITH only, dangerous-keyword block), LIMIT clamped, executed via `Repo.query/3` with tenant scoping (database_tool.ex:244-330); a second auth layer inside the tool via `AuthManager.authorize` (database_tool.ex:108-144) |
| `database.schema` | yes | **Canned** — list/describe return hard-coded tables/columns; create/drop return status maps without touching the DB (database_tool.ex:179-219) |
| `database.transaction` | yes | **Fake wrapper** — maps the other canned operations and reports `status: "committed"` with a random id; no DB transaction (database_tool.ex:221-238) |
| `database.analyze` | yes | **Canned + random** — fixed row_count/size/statistics; per-metric values from `:rand.uniform(100)` (database_tool.ex:240-242, database_tool.ex `calculate_metrics`) |

Invocation path: `handle_tool_call/3` (mcp_provider.ex:136-155) → auth → rate limit →
`tool.execute(operation, params, context)` on the two `Cybernetic.MCP.Tool` behaviour modules
(behaviour at lib/cybernetic/mcp/tool.ex). Covered by 4 tests
(test/cybernetic/integrations/oh_my_opencode/mcp_provider_test.exs) exercising init
registration, a real analyze call, the auth refusal, and rate limiting.

**Relation to the Hermes Registry catalog.** *Fully disjoint.* Provider names
(`code_analysis.*`, `database.*`) vs Registry names (builtins `vsm_query`, `crdt_merge`,
`crdt_query`, `telemetry_emit`, `generate_nonce`, `send_telegram` — registry.ex:266-314 — plus
`craft_*` when gated on): zero overlap, zero shared code paths. Neither side reads the other;
the #9 projection mirrors only the Registry side, so the served tools are also invisible to
`Capabilities.discover/1`. An external MCP client sees 8 tools; an internal caller of
`Registry.list_tools/0` sees 6 (+115). Same protocol, two universes.

**What unification would concretely mean.** One catalog, one invoke path. Two shapes:
(a) *Registry-backed server:* a Hermes server whose `init/2` registers the Registry's tools
and whose `handle_tool_call` delegates to `Registry.invoke_tool/3` — the quarantined
`Cybernetic.Core.MCP.Server.handle_tool/3` (server.ex, post-#9) is already exactly that
delegation, minus the server behaviour. The two `Cybernetic.MCP.Tool` modules would need
adapter registrations in Hermes (`{Module, :execute}`-shaped handlers wrapping the
operation-dispatch), and per-tool auth/rate-limit annotations would have to move into the
server layer (today they live in the provider). Schema friction: the provider's specs use the
Hermes schema DSL (tuples like `{:required, :string, description: …}`), while Registry
`parameters` are JSON-Schema maps (Craft tools) or atom-typed sketches (builtins) — a
conversion layer is part of the work.
(b) *Union serving:* keep MCPProvider as-is and add the Registry's tools to its frame —
smaller, but leaves two invoke paths and the auth model inconsistent (Registry tools have no
`requires_auth?` concept).
Either way it is a **medium** branch with new tests; and per §6 it should be built on the
Anubis server API if the migration happens first, or it will be written twice.

## 2. The stubs

### 2a. `Cybernetic.MCP.Core` (lib/cybernetic/core/mcp/core.ex)

- **State:** GenServer whose `call_tool/3` replies `"Mock result for #{tool_name}"`
  (core.ex:93-107), `send_prompt/2` replies `"Mock response to: …"` (core.ex:109-122), and
  whose `:discover_tools` step keeps 3 mock tools (`search`/`calculate`/`analyze`) in its own
  state only (core.ex:128-151 — the #9 branch already removed its former registration of those
  mocks into Hermes; the moduledoc at core.ex:5-14 records the quarantine).
- **Callers:** zero in `lib/` (`grep "MCP.Core"` over `lib/` hits only the module itself and
  docs). Not in any supervision tree. Only caller: `test/core/mcp_core_test.exs`, which starts
  it manually.
- **Live path?** No.
- **"Finishing" it would mean:** implementing a real MCP client core (transports, sessions,
  discovery against configured servers) — i.e. building the thing HermesClient was also
  supposed to be, for zero consumers.
- **Deleting it breaks:** `test/core/mcp_core_test.exs` — 8 tests, of which the mock-asserting
  ones are explicit: `result.result =~ "Mock result"` (mcp_core_test.exs:60),
  `response.response =~ "Mock response"` (:85, :100), the 3-mock-tool list assertions
  (:44-52, :108-128). The test file goes with the module.

### 2b. `Cybernetic.MCP.HermesClient` (lib/cybernetic/core/mcp/transports/hermes_client.ex)

- **State:** a `Cybernetic.Plugin` behaviour implementation whose moduledoc claims "Real
  Hermes MCP client implementation" (hermes_client.ex:2-5) but whose body is a stub:
  `ping` → `:pong`, `list_tools` → `{:ok, %{result: %{"tools" => []}}}`,
  `call_tool/3` and `read_resource/2` → `{:error, :not_implemented}` (hermes_client.ex:11-21);
  `start_link/1` returns `{:ok, self()}` without starting anything (hermes_client.ex:25);
  `execute_tool/3` hard-codes the not-implemented error (hermes_client.ex:118-125).
  CraftClient's moduledoc names it accurately: "remains the repo's (stub) plugin"
  (craft_client.ex:23-24).
- **Callers:** zero in `lib/` (the only `lib/` mention is that CraftClient moduledoc line).
  It is not registered in any plugin registry or supervision tree found by sweep.
- **Live path?** No. The one real external-MCP-client job in the repo (Craft) deliberately
  does not use it (see §6 / craft_client.ex:6-21).
- **"Finishing" it would mean:** standing up a supervised `Hermes.Client` per external server
  (generated client, transport config, session lifecycle) behind this plugin facade — a
  medium build with no consumer waiting, and (per the Craft findings) a library client with
  known large-message defects on the stdio path.
- **Deleting it breaks:** `test/core/hermes_mcp_client_test.exs` — 16 tests, many asserting
  the stub contract directly (function-existence assertions throughout; `process/2` tests
  asserting the `:client_error` result that falls out of `call_tool` being unimplemented,
  hermes_mcp_client_test.exs:32-65, 169-193) — and the standalone script
  `test/integration/test_hermes_live.exs` (not a suite test; exercises ping/list/process/
  health_check manually). Both go with the module.

### 2c. `Cybernetic.MCP.MAGGAdapter` (lib/cybernetic/core/mcp/transports/magg_adapter.ex)

- **State:** 6 lines: moduledoc "Adapter for MAGG style servers/tools (placeholder)" and
  `call/2` → `{:ok, :stub}` (magg_adapter.ex:1-6).
- **Callers:** zero anywhere — `grep "MAGGAdapter"` over `lib/` and `test/` returns only the
  module itself. No tests.
- **Live path?** No. **Finishing** is undefined (no MAGG server exists in the system).
  **Deleting breaks nothing.**

## 3. The orphan — `Cybernetic.Capabilities.MCPRouter`

**Verification of the #9 census claim: confirmed, with one refinement** — it is *started* but
never *used*. It is a child of `Capabilities.Supervisor` (supervisor.ex:54), which is itself a
full-tree root child, so the process boots in every production run. But:

- **Routes wired anywhere? No.** `grep "MCPRouter"` over `lib/` returns only the supervisor
  child spec and the module itself. No Phoenix route, plug, controller, or VSM module
  references it.
- **What it dispatches to:** its own GenServer state — a registry of *remote MCP servers*
  (name/url/tool-name list) that only `register_server/1` can populate, and nothing in `lib/`
  ever calls it. Dispatch is `dispatch_tool_call/4` (mcp_router.ex:371-405):
  `Req.post("#{server.url}/tools/#{tool_name}", %{arguments: args})` — a bespoke REST
  convention, **not** MCP JSON-RPC (no `initialize`, no `tools/call` envelope), so even a
  real MCP server on the other end would not answer it correctly. Health check is
  `GET {url}/health` (mcp_router.ex:407-423).
- **Consumers:** only `test/cybernetic/capabilities/mcp_router_test.exs` — 19 tests covering
  registration/validation/index/rate-limit behaviour of the isolated GenServer.
- **Delete cost (small):** remove the module, its supervisor child (supervisor.ex:54), and
  its test file. Nothing else references it. One started-but-idle process disappears.
- **Wire cost (medium, speculative):** invent the missing pieces — a config/feed of remote
  servers, a caller (Planner? S4? the edge?), and a protocol fix to real MCP JSON-RPC (or a
  documented decision that the REST convention is a private protocol). That is building a
  feature, not finishing one; and if remote servers are ever adopted, the Craft bridge is the
  proven in-repo pattern (real client + register into Hermes + projection makes them
  discoverable for free).

## 4. The Craft gate

**The config.** `config/config.exs:72-76`: `config :cybernetic, :craft_mcp, enabled: false,
command: "craft-anything-cli", args: ["--deep", "mcp"], toolsets: ["native", "browser"]`.
The application reads it at boot: `craft_mcp_children` is `[Cybernetic.Core.MCP.CraftBridge]`
iff `enabled` (application.ex:103-113), spliced into the full tree only (application.ex:160) —
minimal test mode never starts it regardless.

**Is flipping it config-only? Yes.** No code path change is needed: set `enabled: true` in
config (or override the whole `:craft_mcp` env at runtime, as the audit soak does —
boot_check_craft.exs:5-7). The bridge code, the client, registration, projection, and the
invocation path are all merged and proven (Nov 26 work + #9).

**What happens when flipped on, step by step:**
1. Boot adds one child (CraftBridge). The bridge's `init` starts CraftClient linked to itself
   (craft_bridge.ex:158-169 — note the client is *not* independently supervised; it lives and
   dies with the bridge).
2. CraftClient resolves the command with `System.find_executable/1` (craft_client.ex:76-79):
   **binary absent → `{:stop, {:command_not_found, command}}`** → `start_link` returns
   `{:error, …}` → bridge logs "could not start Craft MCP client", sets attempts to max, and
   **stays alive registering nothing** (craft_bridge.ex:127-137). No crash, no supervisor
   restart loop, no effect on the rest of boot. The failure is silent-from-the-outside,
   though: the only signal is the log line — worth knowing before flipping it on a box
   without the binary.
3. Binary present: the port spawns `craft-anything-cli --deep mcp`, the JSON-RPC initialize
   handshake runs (craft_client.ex:100-110), the bridge enables the `native` + `browser`
   toolsets, lists tools, and registers each as `craft_*` in Hermes (craft_bridge.ex:194-223).
   Registration is asynchronous (`Process.send_after` 200 ms, up to 10 retries at 1 s —
   craft_bridge.ex:63-64, 140-156), so **boot is never blocked on Craft**; worst case the
   tools arrive ~10 s late or not at all (logged).
4. Load effects: 115 registrations → 115 `[:cybernetic, :mcp_registry, :tool_registered]`
   events → the #9 ToolProjection embeds each one (an `Embeddings` call per tool, sequential
   in the projection process) and the Capabilities registry gains 115 records. With the
   default Ollama provider that is 115 local embedding calls at bridge-start; noticeable but
   one-off, and the projection's resync call timeout is 120 s (tool_projection.ex:92).
   Registry ETS grows by 115 small maps — negligible.
5. PATH sharp edge: `command: "craft-anything-cli"` is resolved through the *boot process's*
   PATH. On this project's own VM the binary lives at `~/.local/bin/craft-anything-cli`,
   which is not on every service PATH — the audit soak overrides `command:` with the absolute
   path for exactly this reason (boot_check_craft.exs:7). **Recommendation: set an absolute
   `command:` in prod/runtime config when flipping.**

**Risk to the boot soak's guarantees: none for the default soak** (gate off → child list
unchanged → `boot_check.exs` semantics untouched). A gate-on soak already exists and passes
against the real binary (boot_check_craft.exs:29-65: asserts `craft_native_call_graph_show`
and `craft_web_site_open` registered and a live `invoke_tool("craft_core_session_show")`
round-trip).

## 5. The Hermes restart gap

**Verified against current code — the gap is real, and narrower than feared:**

- The Hermes Registry owns its ETS table (`:ets.new` in `init/1`, registry.ex:52-53), so a
  Registry restart destroys every registration. Builtins come back: `init` schedules
  `:register_builtin_tools` at +100 ms (registry.ex:56), and after registering them the
  Registry emits `[:cybernetic, :mcp_registry, :ready]` with the count
  (registry.ex:203-208).
- CraftBridge registers **exactly once**: `init` → `ensure_client_started` →
  `Process.send_after(self(), :register_tools, 200)` with up to 10 retries *only against its
  own startup failures* (craft_bridge.ex:119-156). It has **no `Process.monitor`, no
  telemetry attachment, and no other `handle_info` clauses** — nothing re-triggers
  registration for the life of the process. So after a Registry restart, `craft_*` tools are
  gone from Hermes (and invocations return `{:error, :not_found}`) until the *bridge* itself
  restarts. The Capabilities projection heals its own side on `:ready` (it resyncs and prunes
  — tool_projection.ex:100-101, 149-154), which makes the gap *more* visible, not less:
  discovery would prune the craft records while the bridge still believes it registered 115
  tools.
- **The signal the fix needs already exists.** The `:ready` event
  (`[:cybernetic, :mcp_registry, :ready]`, registry.ex:27) is the same one the projection
  subscribes to (tool_projection.ex:69, 112-115) and the same mechanism `await_ready/1` uses
  (registry.ex:83-107).

**Fix options:**
(a) **Bridge listens for `:ready`** — attach a telemetry handler in CraftBridge init (mirror
    ToolProjection's `attach_many` + `send(self(), …)` pattern), on `:ready` re-run
    `register_tools/0`. Idempotent by construction (ETS `:set` insert overwrites;
    re-registration re-emits `tool_registered`, projection refreshes in place). Must guard
    against the bridge's *own* initial registration racing the first `:ready` (builtins
    register at +100 ms, bridge at +200 ms — a re-run is harmless duplication, not an error).
    **Small. Recommended.**
(b) **Registry pulls on init** — Registry calls into the bridge (or a registered callback)
    after builtins. Inverts the dependency (Registry → CraftBridge) and generalizes poorly
    (every future registrant needs the same hook). Not recommended.
(c) **Monitor** — bridge monitors the Registry pid and re-registers on `:DOWN`. Equivalent
    outcome to (a) but a second mechanism where the house already standardized on the
    telemetry event. Not recommended.

## 6. Anubis migration scoping

**Current state.** `mix.exs:48-52` documents it in-place: hermes_mcp was a git pin to the
now-deleted `cloudwalk/hermes-mcp` repo; the Nov 24 dep-rot fix sources the identical 0.14.1
release from Hex (`{:hermes_mcp, "~> 0.14.1"}`, mix.exs:52; lock at mix.lock:38) "until the
Anubis migration". Jay ruled "later" on Nov 24. Upstream today: package `anubis_mcp`, already
at 2.x (1.x line: `~> 1.0`/`1.6.2` observed; 2.x drops MCP spec 2024-11-05 and removes the
HTTP+SSE transports, keeping Streamable HTTP — this repo only uses Streamable HTTP, so that
particular break does not bite).

**Direct library-API surface in this repo — small and enumerable.** `grep "Hermes\."` over
`lib/` (excluding the repo's own `Cybernetic.Core.MCP.Hermes.Registry`, a *namesake* that uses
no library API, and doc mentions) leaves exactly:

| File | Library API used |
|---|---|
| `lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:9-16` | `use Hermes.Server` (name/version/capabilities), `Hermes.Server.Response`, `register_tool/3` in `init/2`, `handle_tool_call/3`, frame API |
| `lib/cybernetic/edge/gateway/router.ex:67` | `Hermes.Server.Transport.StreamableHTTP.Plug` |
| `lib/cybernetic/application.ex:141,147` | `Hermes.Server.Registry` child; `{MCPProvider, transport: :streamable_http}` child spec |
| `lib/cybernetic/core/mcp/server.ex:27-28` | commented-out `use Hermes.Server` only (quarantine shim; no live API) |
| tests: `test/cybernetic/integrations/oh_my_opencode/mcp_provider_test.exs` | `Hermes.Server.Frame`, `Hermes.Server.Response` |

**Verified non-consumers:** the Craft client uses **no** Hermes API — CraftClient is raw
`Port` + Jason JSON-RPC (craft_client.ex:26-60) and CraftBridge talks only to CraftClient and
the repo Registry. The repo Registry, Handler, ToolProjection, MCPRouter, and both stubs use
no library API either (HermesClient despite its name is a hand-written stub, §2b). The
`[:mcp, :tool, :invocation]` telemetry name (registry.ex) is the repo's own, not the library's.

**What the Anubis API implies.** The rename is total (`Hermes.Server` → `Anubis.Server`,
`Hermes.Client` → `Anubis.Client`, app key `:anubis_mcp`, plug →
`Anubis.Server.Transport.StreamableHTTP.Plug`, `Anubis.Server.Registry`), **and** the server
programming model changed: tools are `Anubis.Server.Component` modules
(`use Anubis.Server.Component, type: :tool`, an `execute/2`-style callback) registered on the
server, rather than hermes 0.14's `register_tool`-in-`init` + monolithic
`handle_tool_call/3`. So MCPProvider — the one substantial consumer — is a **restructure**,
not a find-and-replace: its 8 specs become components (or one component dispatching on name),
with the auth/rate-limit logic re-homed into the component/server layer. Frame/Response
shapes in its 4 tests change with it. Router and application.ex changes are mechanical.

**Effort: medium-large** — one dependency swap, one module restructure (MCPProvider, ~270
lines + tests), two mechanical edits, plus a full-suite + `/mcp` live-probe verification
pass. It is *not* large in the coupling-#6 sense (no new subsystem), but it is the biggest
single item on this sheet, and it shrinks if items 2/3 land first (fewer Hermes-named
artefacts to confuse the sweep — HermesClient's deletion alone removes the most misleading
one). Do the `/mcp` unification (§1) after it, or the unified server gets migrated twice.
**Caveat:** Anubis is moving quickly (1.x → 2.x within the year); re-pin the target version
and re-read its server-component guide at migration time rather than planning against
today's 2.x docs in detail.

## 7. Everything else on the surface (sweep accounting)

Every `mcp`/`hermes` hit in `lib/` not covered above, accounted for:

- **`Cybernetic.Core.MCP.Handler`** (core/mcp/handler.ex) — a message shim
  (`tool_request`/`tool_response`/`discovery`) delegating to `Registry.invoke_tool/3` and
  `list_tools/0`. No `lib/` callers; exercised by `test/core/mcp_result_path_test.exs` (the
  Nov 24 result-path proof). **Status: real code, no live caller** — it is the natural
  in-process entry if anything ever routes MCP-shaped messages internally. Keep; note as
  caller-less in the same spirit as the stubs but *not* a stub itself.
- **`Cybernetic.Core.MCP.Server`** (core/mcp/server.ex) — post-#9 quarantine shim: registers
  nothing, `handle_tool/3` delegates to the Registry, `use Hermes.Server` commented out.
  Zero `lib/` callers; one test asserts its non-registration
  (tool_projection_test.exs:127). **Status: harmless placeholder**; becomes either the seed
  of §1 unification or deletable once §1 is decided. Folds into the item-1 decision — no
  separate branch.
- **`Cybernetic.MCP.Tool` behaviour + the two tool modules** — the *live* tool contract for
  the served catalog (§1). Not Hermes-Registry tools despite the shared "MCP" name — a naming
  collision worth one line in any future docs pass.
- **AMQP MCP queues** — topology declares the `cyb.mcp.tools` topic exchange with
  `mcp.requests`/`mcp.responses` queues bound by literal `request`/`response` keys
  (topology.ex:132-134; exchange also in publisher.ex:17, publisher_pool.ex:307;
  runtime.exs:77 names the queue in the AMQP config block). **No publisher or consumer in
  `lib/` uses them** — declared-but-dead transport surface from the pre-#6 addressing world.
  Not MCP-protocol code; flagging here because the sweep finds it. Belongs to a future
  topology tidy-up, not to any item on the decision sheet.
- **`config :cybernetic, :mcp`** (runtime.exs:89-94: `registry_timeout`, `client_timeout`,
  `max_retries`, `enable_vsm_tools`) — **dead config**: `grep` for readers of the `:mcp` key
  in `lib/` returns nothing. Delete with the item-2/3 branch or leave; zero behaviour either
  way.
- **`config :cybernetic, :database_tool`** (read at compile time by database_tool.ex:19-21;
  values in runtime.exs under the "Security settings for MCP database queries" comment,
  runtime.exs:27) — live config for a live tool; fine.
- **Telemetry/metrics mentions** — `Cybernetic.Telemetry.Metrics` summarises
  `[:cybernetic, :mcp_registry, :ready]` (metrics.ex:113-115) and the Goldrush bridge listens
  to `[:cybernetic, :mcp, :tool, :invocation]` (bridge.ex:33): both are the *repo's* events
  emitted by the repo Registry — live wiring, no action.
- **`Cybernetic.Archeology` MCP endpoint discovery** (entry_points.ex:299-336) — a static
  cataloguing heuristic that string-matches module names containing "mcp"; harmless,
  self-referential, no action.
- **Docs/comments only:** system4/intelligence.ex:5 ("MCP tool calls" in a moduledoc),
  health_controller.ex (no MCP content beyond the service name), passwords.ex/rbac.ex
  (matched "mcp" inside unrelated words) — noise, no action.
- **Test fixtures:** `test/fixtures/mcp/simple_mcp_server.exs` — a standalone stdio test
  server script; not referenced by the suite sweep above; harmless fixture.
- **The 4 broken builtins** — in flight on their own branch (Jay's direction, 2026-11-27);
  noted here only so the surface accounting is complete. When that branch lands, every tool
  the Hermes Registry advertises will actually invoke — which is also the precondition that
  makes §1 unification (b) (union serving) honest.

---

## Bottom line

After the in-flight builtin fixes, the MCP surface reduces to: one live internal registry
(done, #9), one live served catalog (§1 — decide only when a consumer needs it unified), one
gated-off bridge that fails safe (§4 — flip at will, absolute path first), one small restart
bug with the fix's signal already built (§5 — do it), three stubs and an orphan to delete
(§2+§3 — do them together, small), and one library migration to schedule on its own
(§6 — after the deletions, before any unification).
