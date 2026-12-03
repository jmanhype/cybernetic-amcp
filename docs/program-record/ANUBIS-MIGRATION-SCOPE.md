# Anubis Migration Scope — cybernetic-amcp

**Repo:** jmanhype/cybernetic-amcp, main @ `4b1945e8b164a49359c9d28c2b8217db8e496003`
(verified 2026-11-27 via `git ls-remote` / `git log origin/main`; all census claims below are
`git grep` / `git show` against that commit — the working clone's checkout sits on
`feat-magg-bridge`, so nothing here was read from the working tree).
**Nature:** research and plan only — no code changed, no branch created, nothing posted.
**Starting point:** MCP Surface Census §6 (`MCP-SURFACE-CENSUS.md`, against `a810341`), re-run
against today's main. Since that census: the stub deletions landed (cleanup merge `4e923df`),
the Registry `invoke_handler` normalization landed (builtins merge `98d7317`), MAGGAdapter was
built and merged (`14ce087`), the Craft gate was flipped on (`4e923df`) and hardened
(`4b1945e`), and coupling #10 merged (`76ccc02`).

---

## One-page summary

- **Size verdict: MEDIUM** (the census said medium-large; the surface has shrunk since —
  see §1). Exactly **one substantive file** consumes the library: MCPProvider, 251 lines.
  Everything else is a one-line rename, a 4-test file, and one test fixture. It is not
  *small*, because the jump `hermes_mcp 0.14.1 → anubis_mcp 2.2.0` crosses **two breaking
  majors** (1.0.0 server re-implementation + client-macro removal, 2026-03-16; 2.0.0
  protocol floor + transport removals, 2026-08-07) and because Anubis 2.2's Frame API
  differs in exactly two spots the provider and its tests touch.
- **Stage count: 3 required + 1 optional** — Stage 0 spike (throwaway), Stage 1 atomic
  dep swap + provider port (the migration), Stage 2 fixture/script tidy. Optional Stage 3
  (idiomatic component restructure) is *not* required to migrate — Anubis 2.2 still
  supports the provider's runtime-registration shape (§3).
- **Biggest risk:** not the code — the **wire semantics**. Anubis 2.2.0 "enables the
  stateless protocol by default" (2026-07-28 era; changelog 2.2.0) and 2.0.0 dropped the
  2024-11-05 protocol version (floor 2025-03-26). The repo configures *nothing* about
  sessions or protocol versions today, so a naive swap silently changes what external
  `/mcp` clients experience. This must be a decision, not a surprise (§6, D1/D2).
- **The repo's tool registry is NOT part of this migration.** `Cybernetic.Core.MCP.Hermes.Registry`
  is independent repo code that merely shares the name (§2). The Craft/Magg bridges are
  likewise verified untouched (§5).
- **What Jay must decide** (§6): D1 target version (2.2.0 recommended), D2 protocol/session
  posture (accept stateless default vs pin legacy versions), D3 port shape (minimal
  runtime-registration port vs idiomatic 8-component restructure), D4 the dead client
  script's fate, D5 whether the repo Registry keeps its "Hermes" name (recommend: yes).

---

## 1. Hermes usage census — current main (`4b1945e`)

Method: `git grep "Hermes\." 4b1945e -- lib test config`, plus `hermes_mcp` / `:hermes`
sweeps over `mix.exs`, `mix.lock`, `config/`. Every hit classified below.

### 1a. Direct library API — server-side (the migration's real surface)

| Site | Library API | Class |
|---|---|---|
| `lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:9-12` | `use Hermes.Server, name: "cybernetic", version: "0.1.0", capabilities: [:tools]` | server |
| `lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:16` | `alias Hermes.Server.Response` | server |
| `lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:110-128` | `init/2` registering 8 tools via `register_tool(frame, name, description:, input_schema:, annotations:)` | server |
| `lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:130-147` | `handle_tool_call/3` → `{:reply, Response.tool() \|> Response.structured/1 \|> Response.error/1, frame}` | server |
| `lib/cybernetic/integrations/oh_my_opencode/mcp_provider.ex:158-163, 192-202` | frame reads: `frame.assigns[:auth_context]`, `frame.assigns[:tenant_id]`, `frame.private[:session_id]` | server |
| `lib/cybernetic/edge/gateway/router.ex:61-69` | `forward "/", Hermes.Server.Transport.StreamableHTTP.Plug, server: …MCPProvider` | server transport |
| `lib/cybernetic/application.ex:151-152` | child `Hermes.Server.Registry` (full tree only) | server runtime |
| `lib/cybernetic/application.ex:158` | child `{…MCPProvider, transport: :streamable_http}` | server runtime |
| `mix.exs:48-52` | `{:hermes_mcp, "~> 0.14.1"}` + the comment documenting the dead git pin | dep |
| `mix.lock:38` | `hermes_mcp 0.14.1` lock entry (deps: burrito/finch/gun/peri/plug/telemetry) | dep |

**Config keys: none.** There is no `config :hermes_mcp` anywhere in `config/`
(`git grep` over `config/` at `4b1945e` returns only comments naming the repo registry).
The library runs entirely on its defaults today — which is precisely why §6 D2 matters.

### 1b. Test-only library API

| Site | Library API | Note |
|---|---|---|
| `test/cybernetic/integrations/oh_my_opencode/mcp_provider_test.exs:6-7` | `alias Hermes.Server.Frame`, `alias Hermes.Server.Response` | 4 tests (count verified) |
| `test/…/mcp_provider_test.exs:10, 38-39, 85-86` | `Frame.new()`, `Frame.get_tools()`, `Frame.put_private(:session_id, …)`, assertions on `%Response{isError, structured_content, content}` | two of these Frame helpers have no documented 2.2 equivalent (§4) |
| `test/fixtures/mcp/simple_mcp_server.exs:5-7` | `Mix.install([{:hermes_mcp, git: "https://github.com/cloudwalk/hermes-mcp", branch: "main"}])` | **already broken today** — that git repo no longer exists |
| `test/fixtures/mcp/simple_mcp_server.exs:11, 26, 42` | `use Hermes.Server.Component, type: :tool`; `use Hermes.Server`; `Hermes.Server.Registry` child | already written in the *component* model — the easiest port in the repo |
| `test/integration/test_real_mcp_connection.exs:5-14` | `Mix.install` of the same dead git repo; `use Hermes.Client, … protocol_version: "2024-11-05"` | standalone script, not a suite test; **both** of its foundations are gone (dead repo; client macro removed upstream in Anubis 1.0.0) |

### 1c. Registry-adjacent — repo code, NOT library API (see §2)

`Cybernetic.Core.MCP.Hermes.Registry` and everything that references it:
`lib/cybernetic/core/mcp/handler.ex:8`, `lib/cybernetic/core/mcp/server.ex:33`,
`lib/cybernetic/core/mcp/craft_bridge.ex:53`, `lib/cybernetic/core/mcp/transports/magg_adapter.ex:95`,
`lib/cybernetic/capabilities/tool_projection.ex:64-65`,
`lib/cybernetic/application.ex:170, 254, 379`, `lib/mix/tasks/cyb.probe.ex:16`, and the
test files that alias it (`mcp_result_path`, `mcp_craft_bridge`, `mcp_magg_adapter`,
`tool_projection`, `mcp_core` — the last now deleted). Also the ETS table name
`:hermes_tools` (registry.ex:35) and internal message atoms `:hermes_ready` /
`:hermes_tool_registered` (tool_projection.ex:97-101, craft_bridge.ex:130). **None of
these touch the library.** §2 gives the proof.

### 1d. Client-side library API in `lib/`: **none**

No `Hermes.Client`, no `Hermes.Server.*` call outside §1a. The deletions removed the last
pretenders: at `4b1945e`, `lib/cybernetic/core/mcp/transports/hermes_client.ex`,
`lib/cybernetic/core/mcp/core.ex`, and `lib/cybernetic/capabilities/mcp_router.ex` are
**absent from the tree** (verified via `git ls-tree`). The only remaining client-side
library reference in the repo is the dead script in §1b.

### 1e. Comment/doc mentions only (no code effect)

`lib/cybernetic/core/mcp/server.ex:27-28` (commented-out `use Hermes.Server`),
`lib/cybernetic/core/mcp/craft_client.ex:7`, `craft_bridge.ex:67`, `magg_client.ex:15`
(moduledocs explaining why they bypass the library client), `router.ex:61` and
`application.ex:151` comments, the dated audit docs in `docs/`. Cosmetic; §4 lists the
three moduledocs worth a wording touch *after* the migration, only because they cite
"hermes_mcp 0.14.1" as the reason the hand-rolled clients exist.

---

## 2. Is the repo Registry a library dependent? No — namesake only

`lib/cybernetic/core/mcp/hermes/registry.ex` at `4b1945e`:

- Line 1: `defmodule Cybernetic.Core.MCP.Hermes.Registry` — the repo's own namespace.
- Line 32: `use GenServer` — the **only** `use` in the file. A full grep of the file for
  `Hermes.` / `alias` / `import` returns nothing but its own module name.
- It is a hand-rolled ETS-backed GenServer (`:ets.new` in `init/1`, table `:hermes_tools`,
  registry.ex:35) with its own `Tool` struct, its own telemetry events
  (`[:cybernetic, :mcp_registry, :ready | :tool_registered]`), and the `invoke_tool/3` /
  `invoke_handler` dispatch that the builtins fix just normalized.

**Verdict: the migration does not touch the tool-registry core.** Registration,
invocation, the #9 projection, both bridges' registration paths, and
`Cybernetic.Core.MCP.Handler` (handler.ex:8 — aliases only the repo Registry) all survive
a library swap byte-for-byte. The one judgment call is cosmetic: the module *name*
contains "Hermes" (decision D5).

`Cybernetic.Core.MCP.Server` (server.ex) is likewise repo code — a quarantine shim whose
only library reference is the commented-out `use Hermes.Server` at lines 27-28. Deleting
that comment is the whole "migration" for this file.

---

## 3. The Anubis target surface (verified 2026-11-27)

Package: **`anubis_mcp` on Hex** (publisher zoedsoupe; the maintainer's fork/rebrand of
hermes-mcp from v0.13.0 — Elixir Forum announcement, 2025-07-24: "Same API, easy migration
path"). The Hex version list is one continuous lineage — 0.13.1 … 0.14.1 … 0.17.1,
1.0.0 … **2.2.0 (2026-10-19), the current release**. There is **no official migration
guide** (searched; none exists) — the changelog is the migration document. Key facts:

**Server model (2.2.0, hexdocs `Anubis.Server` / `Anubis.Server.Component`):**
- `use Anubis.Server, name:, version:, capabilities:` — same shape as today.
- Tools/resources/prompts are **components**: `use Anubis.Server.Component, type: :tool,
  name:, title:, description:, annotations:, meta:, scopes:` + a Peri-backed
  `schema do field … end` block + `execute/2` (tools), registered on the server with the
  `component/1` macro. This model is *not new in 2.x* — hermes_mcp 0.14.1 already had it
  (the repo's own fixture uses `Hermes.Server.Component` today, §1b).
- **Runtime registration survives:** `Anubis.Server.Frame.register_tool/3` — "Registers a
  tool definition at runtime" (hexdocs `Anubis.Server.Frame`, 2.2.0) — and the server
  still documents a tool-call handler callback that "handles both module-based components
  and runtime components (registered with `Frame.register_tool/3`)" (0.17.1 docs,
  verbatim; the 2.2.0 `Anubis.Server` summary retains the tool-call handler and
  `handle_request/2` bypass semantics). **This is what makes a shape-preserving port
  possible** (§4, Option A). Exact 2.2.0 callback/opts signatures must be pinned from the
  fetched package source in Stage 0 — the rendered docs confirm the concepts, not every
  signature.
- `Anubis.Server.Response` (2.2.0): `tool/0`, `text/2`, `error/2`, `structured/1`
  ("Set structured content for a tool response"), `build/1`, `to_protocol/1`; the
  `%Response{}` struct still carries `isError` and `structured_content` fields — the
  provider test's assertions have a home.
- `Anubis.Server.Frame` (2.2.0): `assigns` "inherits from `Plug.Conn.assigns`" for HTTP
  transports (the provider's `auth_context` / `tenant_id` path survives); runtime
  components live in typed maps (`tools`/`resources`/`prompts`); **`new/1` exists, but
  `get_tools/1` and `put_private/3` do not appear in the 2.2.0 Frame API** — the nearest
  equivalents are `get_components/1` ("all runtime-registered components as a flat list")
  and the read-only `context` (refreshed by Session before each callback), which is where
  session identity now lives. The provider's `frame.private[:session_id]`
  (mcp_provider.ex:198) has **no documented equivalent** — the one genuine redesign
  point in the port (§4).

**Transports (2.2.0):** stdio ✓; Streamable HTTP ✓ — `Anubis.Server.Transport.StreamableHTTP.Plug`
with the same `forward "/mcp", …, server: MyServer` router shape, plus
`Anubis.Server.Registry` as an explicit supervision child (the repo already starts the
Hermes equivalent explicitly, application.ex:152 — and must, since Anubis **1.8.0
(2026-07-16) removed the library's OTP Application callback**: "you'll now need to start
the relevant components explicitly in your own supervision tree"). Removed upstream:
HTTP+SSE server/client transports (**2.0.0**, 2026-08-07) and the WebSocket transport
(2.1.0). **The repo uses neither** — only `:streamable_http` (application.ex:158).

**Sessions / protocol (the moving floor):**
- 0.16.0 (2025-11-18): Redis-backed session store added; ETS/in-memory remains default.
- 1.6.0 (2026-05-18): `Anubis.Server.Registry.PG` for distributed session tracking.
- 1.12.0: session serialization format versioned. 1.13.0: unknown sessions rejected on
  the request path instead of silently auto-recovered.
- 2.0.0 (2026-08-07) **BREAKING**: "drop 2024-11-05 protocol version, floor at
  2025-03-26".
- 2.1.0: session store resolved *per server* instead of globally
  (`config :anubis_mcp, :session_store` exists as a config surface — test docs use
  `enabled: false`); JSON Schema 2020-12 dialect emitted on tool schemas.
- 2.2.0 (2026-10-19): **"server: enable stateless protocol by default"** — the
  2026-07-28 stateless era, where each HTTP request is served by its own session and
  `init/2` runs per request; `supported_protocol_versions/0` / the `:protocol_versions`
  server option can restrict what's served ("The initialize handshake only negotiates
  legacy versions").

**Client (for completeness):** the `use Hermes.Client` macro was **removed in Anubis
1.0.0** ("remove client base module and client macro", 2026-03-16); `Anubis.Client` is a
supervised GenServer API (with `Client.await_ready/2` added in 1.1.0). Nothing in `lib/`
uses a library client, so this only affects the dead script (§1b).

---

## 4. Gap map — site by site

| # | Site | Change | Size |
|---|---|---|---|
| G1 | `mix.exs:48-52` + `mix.lock:38` | `{:hermes_mcp, "~> 0.14.1"}` → `{:anubis_mcp, "~> 2.2"}` (D1); rewrite the comment (the "until the Anubis migration" note is now the migration). Lock entry swaps. | trivial |
| G2 | `application.ex:152` | `Hermes.Server.Registry` → `Anubis.Server.Registry`. | 1 line |
| G3 | `application.ex:158` | child spec unchanged in shape: `{MCPProvider, transport: :streamable_http}`. | 0-1 lines |
| G4 | `router.ex:67` | plug module → `Anubis.Server.Transport.StreamableHTTP.Plug`, same `server:` opt. | 1 line |
| G5 | `mcp_provider.ex:9-16` | `use Anubis.Server` (same opts), `alias Anubis.Server.Response`. | 2 lines |
| G6 | `mcp_provider.ex:110-128` (init) | `register_tool(frame, …)` (a `use Hermes.Server` import) → `Anubis.Server.Frame.register_tool/3`. **Open question for Stage 0:** the exact opts — hermes accepts the Peri-tuple `input_schema` maps the `@tool_specs` use (`{:required, :string, description: …}`); if 2.2.0's `register_tool` wants a JSON-Schema map instead, the 8 schemas (~90 lines, 3-4 fields each) convert mechanically. Annotations: hermes took the custom `x-cybernetic-*` map as `annotations:`; in Anubis, component/descriptor metadata splits into `:annotations` (standard hints) and `:meta` (→ `_meta`, supported on components in 2.2.0) — the custom keys' wire home must be chosen deliberately (D3/D6). | small-medium |
| G7 | `mcp_provider.ex:130-147` (handle_tool_call) | Callback concept survives (§3); verify the 2.2.0 name/signature from source in Stage 0. Body (auth → rate-limit → dispatch → `Response.tool() \|> Response.structured/error`) ports directly; `Response` builders exist with the same names. | small |
| G8 | `mcp_provider.ex:192-202` (client_id) | `frame.private[:session_id]` — **no Anubis 2.2 Frame equivalent**. Rework: read the session id from `frame.context`, or key rate limiting on `auth_context.user_id` with the existing `"unknown"` fallback. The only place the port must *redesign* rather than translate. Also affects the test's `Frame.put_private` (G9). | small, but a real decision inside the port |
| G9 | `mcp_provider_test.exs` (4 tests) | Aliases → `Anubis.Server.{Frame, Response}`; `Frame.new(%{rate_limiter: …})` survives (assigns map); `Frame.get_tools()` → `Frame.get_components/1` (flat list; filter tools by name); `Frame.put_private(:session_id, …)` → whatever G8 chooses; `%Response{isError, structured_content, content}` assertions survive (fields verified in 2.2.0). | small |
| G10 | `test/fixtures/mcp/simple_mcp_server.exs` | `Mix.install` → `{:anubis_mcp, "~> 2.2"}` from Hex (the git pin is dead *today*); `Hermes.` → `Anubis.` (3 sites). Already component-shaped. | trivial |
| G11 | `test/integration/test_real_mcp_connection.exs` | **No equivalent exists.** `use Hermes.Client` was removed upstream in 1.0.0 and its pinned protocol (2024-11-05) was dropped in 2.0.0. Options: delete the script, or rewrite it against `Anubis.Client` as a supervised client. It is not a suite test and proves nothing today (its `Mix.install` source is a deleted repo). | delete (recommended) or medium rewrite |
| G12 | `lib/cybernetic/core/mcp/server.ex:27-28` | Delete the commented-out `use Hermes.Server` lines. | trivial |
| G13 | Config | Nothing to rename (no `:hermes_mcp` config exists). **New** config may appear if D2 chooses it: `:protocol_versions` server opt and/or `config :anubis_mcp, :session_store`. | decision, not typing |
| G14 | Moduledoc wording (optional) | `craft_client.ex:7`, `craft_bridge.ex:67`, `magg_client.ex:15` cite "hermes_mcp 0.14.1" as the reason for hand-rolled clients. The reasoning (large-message defect) was about the old client; post-migration the honest wording is "purpose-built stdio client (house pattern)". Cosmetic, do last or never. | trivial |

**MCPProvider restructure estimate (honest):** the file is 251 lines total —
`@tool_specs` 18-106 (8 tools: 4 `code_analysis.*` on `CodeAnalysisTool`, 4 `database.*`
on `DatabaseTool`, each spec = tool module + operation + description + `requires_auth?`
+ 2-4 schema fields), `init/2` 110-128, `handle_tool_call/3` 130-147, private helpers
(auth, rate limit, client_id, invoke, context, stringify, error formatting) 149-251.
- **Option A — minimal port (runtime registration):** keep the file's architecture;
  changes concentrate in G5-G8. The `@tool_specs` table survives as the single source;
  helpers survive except `client_id/1`. Estimated diff: **60-120 lines** in one file.
- **Option B — idiomatic components:** 8 new component modules (one per tool — the wire
  name lives on the component, so the two operation-dispatchers can't collapse 8 tools
  into 2 modules without name tricks), each = `use Anubis.Server.Component, type: :tool,
  name: "code_analysis.analyze"` + `schema do … end` (translating the tuple DSL to
  `field` calls) + an `execute/2` that runs the shared auth/rate-limit gate and delegates
  to `Tool.execute(operation, …)`. The gate logic (~60 lines) extracts into one shared
  helper module; MCPProvider shrinks to `use Anubis.Server` + 8 `component/1` lines.
  Estimated total: **~500-700 lines** across 10 files, plus per-component tests or a
  reworked provider test. Buys: per-tool `scopes:` support, output schemas, compile-time
  schema validation (2.1.0's compiled Peri validators) — none of which the catalog uses
  today.

**No-equivalent flags (redesign, not port):** exactly two — `frame.private` (G8, small)
and the client macro (G11, dead script only). Everything else has a named Anubis
counterpart.

---

## 5. Interactions — bridges and the Registry invoke path (verified)

- **Craft bridge:** `craft_client.ex` — `use GenServer` only (line 28); raw `Port` +
  hand-rolled JSON-RPC. `craft_bridge.ex:75-76` aliases only `CraftClient` and the repo
  Registry. **No library import. Untouched.**
- **Magg bridge:** `magg_client.ex` — `use GenServer` only (line 33).
  `transports/magg_adapter.ex:95-96` aliases only the repo Registry and `MaggClient`.
  **No library import. Untouched.** (The census's claim is re-verified at `4b1945e`, not
  inherited.)
- **Registry invoke path:** `Registry.invoke_tool/3` is repo-internal (§2); MCPProvider
  never calls it (the served catalog and the Registry catalog remain disjoint, census
  §1). The migration neither unifies them nor disturbs the invoke path, the builtins,
  the #9 projection, or `Cybernetic.Core.MCP.Handler`.
- **Boot soaks:** the audit boot checks (`boot_check.exs`, `boot_check_craft.exs`,
  `boot_check_craft_missing.exs`, `boot_check_magg.exs`, `boot_check_registry.exs`)
  exercise the full tree — which includes the library server child (application.ex:158) —
  so a broken swap fails the soak loudly. None of them probes `/mcp` over HTTP; Stage 1
  adds that probe (§6).

---

## 6. Staged plan

**Coexistence question, answered:** can `hermes_mcp` and `anubis_mcp` live in one app?
At the BEAM level, almost certainly yes — disjoint module namespaces (`Hermes.*` vs
`Anubis.*`), disjoint OTP app names (`:hermes_mcp` vs `:anubis_mcp`), disjoint registry
process names. The one hard unknown is dependency resolution (both build on Peri;
hermes 0.14.1 locks `peri ~> 0.4` — anubis 2.2's constraint must be read from its
`mix.exs` in Stage 0; a conflict would surface at `deps.get`, loudly and cheaply).
**But coexistence buys nothing here:** the library has exactly one consumer, so a
dual-stack period would mean running two server stacks to serve one 8-tool catalog, or
splitting the catalog across stacks for no benefit. **The migration is therefore one
atomic dep swap** — and it is safe to be atomic precisely because the surface is one
file. Stage 0 exists to de-risk the atom.

### Stage 0 — Spike (throwaway branch, never merged)
Add `{:anubis_mcp, "~> 2.2"}` *alongside* hermes on a scratch branch; `mix deps.get`,
`mix compile`, boot soak. From the fetched package source, pin the exact 2.2.0
signatures the port depends on: `Frame.register_tool/3` opts (Peri map vs JSON Schema),
the tool-call callback name/signature, where session identity lives on the Frame
(G8's answer), and `Anubis.Server.Registry` child-spec shape. Decide Option A vs B
with that evidence (recommendation entering the spike: **A**).
*Verification:* deps resolve (Peri question answered), app compiles with both libs
present, `boot_check.exs` BOOT_OK. *Output:* a one-page spike note appended to this
document; branch deleted.

### Stage 1 — Atomic swap + provider port (the migration; one branch)
G1-G9 from §4: dep swap, application/router renames, MCPProvider port (Option A shape),
`client_id` rework, provider test port, `server.ex` comment deletion (G12).
*Verification:* (i) `mcp_provider_test.exs` 4/4; (ii) full suite diffed against the
canonical 60-failure baseline file — zero new failures (the suite's failure set is the
standing comparison; totals shift only by the ported tests); (iii) `boot_check.exs`
BOOT_OK (full tree, both bridges gated on — proves the swapped server child starts);
(iv) **new: a live `/mcp` probe** — boot the app, POST `initialize` + `tools/list` +
one `tools/call` (`code_analysis.analyze`) to `/mcp` and record the negotiated protocol
version and the 8 tool names/schemas as served. This probe is the only evidence that
covers D2's wire behavior; unit tests cannot see it. Save it as an audit soak script.
*Rollback:* single-commit-series revert restores `hermes_mcp 0.14.1`, which remains on
Hex — the swap is reversible at every point before merge.

### Stage 2 — Fixture and script tidy (same branch or immediate follow-up)
G10 (fixture → Hex anubis, 3 renames; verify it boots standalone) and G11 (delete
`test_real_mcp_connection.exs` per D4, or schedule its `Anubis.Client` rewrite as its
own item — do not let it ride silently). Optional G14 wording.
*Verification:* fixture script starts and answers a stdio `tools/list`; suite unchanged.

### Stage 3 — OPTIONAL, separately scoped: idiomatic components (Option B)
Only if Jay wants what components buy (per-tool scopes, output schemas, compile-time
validation). It is a restructure of a *working* Stage-1 port, not part of the migration,
and should be decided after Stage 1 lands — the same reasoning the census applied to
`/mcp` unification (§1 of the census: build on the surviving API, once).

### Risks
- **R1 — Wire drift (highest):** protocol floor (2024-11-05 dropped in 2.0.0) and the
  stateless-by-default era (2.2.0) change external client behavior without any code
  diff in this repo. Mitigated only by D2 being explicit + the Stage-1 live probe.
- **R2 — Frame surface drift:** `register_tool` opts / tool-call callback signatures in
  2.2.0 rendered docs confirm concepts, not signatures. Stage 0 pins them from source
  before any committed code depends on them.
- **R3 — Session semantics:** 1.13.0 rejects unknown sessions (was: silent recovery);
  session-store defaults are library-chosen since the repo configures none. Any client
  holding long-lived hermes-era sessions breaks at deploy regardless — sessions are
  in-memory and die at restart anyway; the risk is behavioral, not data loss.
- **R4 — Upstream velocity:** 0.13 → 2.2 in ~15 months, three breaking majors. Pin
  `~> 2.2` and treat future bumps as their own scoped items; do not chase.
- **R5 — Annotations on the wire:** the `x-cybernetic-*` annotations (G6) are read by
  *something* external or by nothing — unknown. If oh-my-opencode reads
  `x-cybernetic-auth-required`, moving it to `_meta` is a breaking wire change for that
  client. Stage 0 should grep the consumer side if it's available; otherwise D6 decides
  conservatively (keep the keys visible in the descriptor, wherever 2.2.0 allows).

### Total size verdict
**Medium.** One substantive file (251 lines, ~60-120 line diff under Option A), two
one-line renames, one child-spec rename, a 4-test port, a fixture port, one script
deletion, one dep swap. Smaller than the census's medium-large because the deletions
removed the confusing Hermes-named surface and both bridges + the Registry are proven
independent; larger than small because two breaking majors, one genuine redesign point
(G8), and one wire-behavior decision (D2) sit inside it.

---

## 7. Decision points for Jay

- **D1 — Target version:** `anubis_mcp ~> 2.2` (current, 2.2.0) vs an intermediate
  (0.17.1 / 1.x, same `Anubis.*` namespace, pre-stateless-default). *Recommendation:
  2.2.0* — intermediate pins buy a second migration later; the breaking changes that
  matter (protocol floor) are already in 1.0/2.0 either way, and 2.2's stateless default
  can be pinned off under D2 if unwanted.
- **D2 — Protocol/session posture:** accept Anubis 2.2 defaults (stateless 2026-07-28
  era on, versions ≥ 2025-03-26) or restrict via the server's `:protocol_versions`
  option / `supported_protocol_versions/0` to the legacy stateful versions the current
  hermes stack serves. *This is the only decision that changes what external `/mcp`
  clients see.* No recommendation without knowing the oh-my-opencode client's
  expectations — flag for Jay's knowledge of that consumer.
- **D3 — Port shape:** Option A (minimal, runtime registration — architecture preserved)
  vs Option B (8 components, ~500-700 lines). *Recommendation: A for the migration; B
  only as the optional Stage 3.*
- **D4 — Dead client script:** delete `test/integration/test_real_mcp_connection.exs`
  (recommended — it can never run again in current form) or commission an
  `Anubis.Client` rewrite as a separate item.
- **D5 — Repo Registry name:** keep `Cybernetic.Core.MCP.Hermes.Registry` (and
  `:hermes_tools`, `:hermes_ready`) as historical names, or rename for accuracy
  (~15 files of alias churn, zero functional change). *Recommendation: keep; revisit
  only if the name actively misleads a future reader of the MCP surface.*
- **D6 — `x-cybernetic-*` annotations:** where the custom descriptor keys live after
  the port (annotations vs `_meta`) — decide with R5's evidence; default conservative:
  keep them on the descriptor in whatever field 2.2.0 serves most compatibly.

---

## Sources

Repo: `git grep` / `git show` / `git ls-tree` against `4b1945e` in
`~/workspace/cybernetic-amcp` (2026-11-27). Upstream: hex.pm/packages/anubis_mcp (version
list, current 2.2.0, 2026-10-19); hexdocs.pm/anubis_mcp/2.2.0 — `Anubis.Server`,
`Anubis.Server.Component`, `Anubis.Server.Frame`, `Anubis.Server.Response`,
`Anubis.Server.Transport.StreamableHTTP`, changelog (0.14.0 rename chore; 1.0.0 breaking
changes 2026-03-16; 1.8.0 Application-callback removal; 2.0.0 breaking changes
2026-08-07; 2.2.0 stateless-by-default); hexdocs.pm/anubis_mcp/0.17.1 `Anubis.Server`
(tool-call callback + `Frame.register_tool/3` wording); Elixir Forum, "Anubis (formerly
Hermes) MCP" announcement (fork from v0.13.0, 2025-07-24). Prior art:
`MCP-SURFACE-CENSUS.md` §6 (against `a810341`) — this document supersedes its §6
estimates where they differ.

---

## Appendix — Stage 0 spike note + build record (2026-11-27, branch `feat-anubis-migration` @ `a3038a2`)

Jay ruled 2026-11-27 ~20:31 CT: D1–D6 all as recommended; D2 = accept the stateless default.

**Spike (both libs coexisting, app compiled clean):**
- Peri question: NO constraint conflict — hermes 0.14.1 + anubis 2.2.0 resolve together onto
  peri 0.11.3 (anubis requires ~> 0.11.2). The lock bumps the swap needs: telemetry
  1.3.0→1.4.3, redix 1.5.2→1.10.0, peri 0.6.1→0.11.3, finch→0.24.0, plug→1.20.4, mint→1.10.2.
- `Frame.register_tool(frame, name, opts)`: opts `description:`, `input_schema:` (Peri schema
  map — cleaned, `Peri.validate`d, `Schema.to_json_schema`d; the provider's tuple schemas pass
  unchanged), `annotations:` (verbatim map), `meta:`, `title:`, `scopes:`, `task_support:`.
  Imported into the server module by `use Anubis.Server` — call stays unqualified.
- Callbacks: `init(client_info, frame) :: {:ok, frame}`; `handle_tool_call(name, args, frame)
  :: {:reply, term, frame} | {:error, mcp_error, frame}`. Response: `tool/0`, `structured/2`,
  `error/2`; struct keeps `content`/`isError`/`structured_content`.
- Session identity (G8): `frame.context.session_id` (`Anubis.Server.Context`, `String.t() | nil`).
  Frame has no `private`. `Frame.get_tools/1` exists but is `@doc false`; the test uses the
  documented `get_components/1`.
- D6 wire proof: `Anubis.Server.Component.Tool` serialization puts `tool.annotations` verbatim
  under `"annotations"` — confirmed in the live tools/list body.

**Two scope-doc corrections found during the build:**
1. **G2 is a deletion, not a rename.** `Anubis.Server.Registry` is a *behaviour*; the startable
   runtime registry is `Registry.Local`, auto-started by `Anubis.Server.Supervisor` for HTTP
   transports. The application.ex child was deleted.
2. **The StreamableHTTP transport-start gate exists in BOTH libraries.** hermes 0.14.1's
   supervisor (supervisor.ex:163-169) has the identical `should_start?` check (PHX_SERVER env /
   `:phoenix, :serve_endpoints`). Without a serving Phoenix endpoint the MCP supervisor starts
   empty and /mcp 500s (`persistent_term` :badarg) — on current main exactly as on the branch.
   The live probe therefore boots with serve_endpoints set (audit `boot_check_mcp_probe.exs`).
   Not a migration regression; a pre-existing deployment fact the census never exercised.

**Verification on the branch:** provider test 4/4; suite 1179 tests / 60 failures, failure set
byte-identical to the canonical baseline; soak BOOT_OK with Craft 115 + Magg 16 registering;
live /mcp probe — legacy initialize negotiated 2025-03-26 (+ session id, initialized → 202),
tools/list = the 8 tools with x-cybernetic-* annotations, tools/call analyze returned a real
structured result, a 2024-11-05 offer was negotiated UP to 2025-11-25 (the dropped floor, live),
and stateless 2026-07-28 tools/list + tools/call succeeded with no session (MCP-Method /
MCP-Name headers, `_meta` protocol declaration). Fixture answers over stdio end to end.
