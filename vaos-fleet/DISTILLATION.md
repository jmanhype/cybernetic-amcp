# Distillation — product subset of the reference instance

Status: **census of 2026-12-09, superseded on size by the measured
closure of 2026-12-10.** Measured at the later reference tree
(denominator 297 `lib/**/*.ex`, 57 product seeds): as-is closure
142/297 = 47.8%; with the reference `application.ex` 231/297 =
77.8%; extracted staging in `fleet/` after 17 documented narrow cuts
and supervision additions **129/297 = 43.4%**. The 12–32% band and
"~20%" target below are **false** — kept only as the dated census
record. Closure also proved EOS/CraftStudy/DatabaseState/Opencode
are hard references (kept inert/degrading, see `fleet/README.md`),
not optional/excluded as censused. Original evidence base, read-only,
2026-12-09:

- The reference fleet tree (clean detached tree).
- `vaos-kernel` at `b97db59` (Go, 68 `.go` files outside vendor).
- `vaos-ledger` remote `master` at `d49adf2` is canonical (the local
  checkout sat on a program branch; no ledger counts are claimed here
  beyond the blueprint's receipts).
- Dormancy audit 2026-12-09 (live audit record 2026-12-06 → 12-09,
  8,956 records) and the product blueprint / proactivity spec.

Honest limit at census time (2026-12-09): the census below is a
**directory and file census plus live-evidence classification**; its
compile-time closure was then unproven. The 2026-12-10 closure build
above supersedes its size and conditional classifications — quote
129/297 = 43.4%, not the census band.

## Census (reference fleet, `lib/**/*.ex` = 273)

| Area | Files | Classification |
|---|---:|---|
| `lib/cybernetic/vsm/` (node 16, system4 25, system5 15, system3 4, system1 3, system2 2, recursive 2, root 2) | 69 | **Ship candidate, closure unproven.** Node/fleet continuity, valve, forecasting and ladder show live records; how much of system4/system5 the fleet path actually reaches is a closure question, not a directory question. |
| `lib/cybernetic/workloads/` | 21 | **16 core / 2 optional / 3 excluded** (below). |
| `lib/cybernetic/audit/` | 1 | Ship candidate — the audit record is the product's record. |
| `lib/cybernetic/capabilities/` | 7 | Conditional: embeddings consumers and the tool registry are wired in the instance; ship only what closure + a named consumer justify. |
| `lib/cybernetic/transport/` | 6 | Deployment-dependent: AMQP transport is ACTIVE in the instance, but bus-delivered work items are hermetic-only (no publisher). A serverless/cron product recipe may not need a broker at all. |
| `lib/cybernetic/core/` (mcp 7, transport 7, goldrush 5, crdt 4, resilience 3, aggregator 2, plugins 1, security 1, root 1) | 31 | Conditional/exclude: only closure-proven modules ship. The MCP *server* surface is dormant (no client). |
| `lib/cybernetic/edge/` | 21 | Exclude v0: gateway/HTTP UI dormant in the Actions deployment (no client). Revisit only for a daemon recipe. |
| `lib/cybernetic/content/` | 15 | Exclude unless closure proves a fleet-path dependency. |
| `lib/cybernetic/intelligence/` | 13 | Exclude unless closure proves it. |
| `lib/cybernetic/security/` | 11 | Conditional: gateway-era auth is not the fleet's trust model (that is kernel + ledger, Stream B). Ship only closure-proven helpers. |
| `lib/cybernetic/archeology/` | 9 | Exclude: dev-era subsystem, no live path (dormancy audit). |
| `lib/cybernetic/storage/` + `storage.ex` | 8 + 1 | Conditional on closure. |
| `lib/cybernetic/schemas/` | 8 | Conditional: only schemas the shipping tables use. |
| `lib/cybernetic/telemetry/` | 7 | Optional: OTel *export* is dormant (endpoint unset in deployment); cheapest wake, but not a v0 promise. |
| `lib/cybernetic/workers/` | 6 | Exclude unless closure proves it (includes a Telegram dispatcher). |
| `lib/cybernetic/mcp/` | 4 | Exclude v0: dormant server tools, zero live invocations. Not to be confused with Stream D's GitHub MCP *client* executor adapter. |
| `lib/cybernetic/integrations/` | 4 | Exclude: oh-my-opencode bridges are inert by their own moduledocs. |
| `lib/cybernetic/health/` | 4 | Conditional on recipe (daemon only). |
| `lib/cybernetic/apps/` | 3 | Exclude: Telegram bot, dormant, cuts against the digest philosophy. |
| `lib/cybernetic/goldrush/` | 2 | Conditional on closure. |
| `lib/cybernetic/ui/` | 1 | Exclude v0. |
| `lib/cybernetic/*.ex` root | 10 | Partial: application/config/release/repo/validation as closure requires; PromEx/plugin registry only if reached. |
| `lib/mix/tasks/` (`cyb.*`) | 11 | Manual toolbox, hermetic-only. Ship at most the probe/audit-verify tasks a buyer runbook actually names. |
| `lib/*.ex` root | 1 | With the app shell. |

Tests: 233 `.exs` files (vsm 62, workloads 36, the rest spread over
the areas above). `priv/`: 18 files including 15 migrations.
`scripts/`: 79 files, unreferenced by automation — not in the kit.

### The "~20%" claim, checked

The blueprint says "extract the ~20% product subset." The census
does not yet support that number: workloads core (16) + vsm/node
(16) + audit (1) = 33/273 ≈ **12%**, but that omits whatever of
system1–5 the node path reaches; workloads core + all of vsm + audit
= 86/273 ≈ **32%**. The true subset is somewhere in that band plus
closure spillover (app shell, schemas, transport). **20% is a
target, not a measurement** — the closure build settles it.

## Workloads, file level (21)

**Core (16)** — all on live paths per the dormancy audit:
`sdlc.ex`, `sdlc/command_env.ex`, `sdlc/default_llm.ex`,
`sdlc/gates.ex`, `sdlc/gates/repo_setup.ex`, `sdlc/github_feed.ex`,
`sdlc/intake.ex`, `sdlc/ratchet.ex`, `sdlc/rules.ex`,
`sdlc/seen_set.ex`, `sdlc/executors/glm.ex`,
`sdlc/workers/{triage,reviewer,tester,coder,tool_caller}.ex`.

Caveat: `executors/glm.ex` is provider-specific. The product config
promises a configurable model provider, so this ships as a
*reference provider adapter* behind the executor seam, not as proof
that arbitrary providers work. Stream D's GitHub MCP adapter is a
separate, new executor file; the existing path stays default.

**Optional (2):** `sdlc/craft_study.ex` (ACTIVE in the instance, but
depends on an external checksum-pinned CLI in the image — a buyer
dependency decision), `sdlc/database_state.ex` (hermetic-only tester
seam; no live target has presented the database shape it analyzes).

**Excluded (3):** `sdlc/eos.ex`, `sdlc/eos_feed.ex` (dormant by
design — no target repo runs that board), `sdlc/executors/opencode.ex`
(dormant: no binary in the image, no mandate ever names it).

## VSM node, file level (16)

`beliefs`, `bus`, `bus_consumer`, `config`, `continuity`, `executor`,
`fleet`, `improvement`, `intervention`, `intervention/episodes`,
`mandate`, `spawner`, `supervisor`, `tool_access`, `worker`,
`workload`.

- ACTIVE in the instance: fleet pass, continuity (beliefs snapshot /
  envelope restore / SeenSet), intervention ladder L0–L2, mandate
  records, tool access (narrow: tool-acquisition proof grammar only —
  no real external tool server beyond echo has been used).
- `improvement` — dormant since one full live arc (2026-12-06/07);
  self-waking off measured outcomes. Ship, but describe it as exactly
  that; never force generation.
- `spawner` (depth-2) — **hermetic-only, zero live spawns.** Highest
  governance risk on the list. If it ships at all in v0 it ships
  disabled with no config key to enable it; waking it is a governance
  event with its own observe window.
- Algedonic L3 retire — hermetic-only, correctly never fired live.
- `bus`/`bus_consumer` — see transport above; recipe-dependent.
- New in the parallel build (seam names, not yet final):
  `Cybernetic.VSM.Node.Accounting` (Stream A; Beliefs key prefix
  `accounting:`), `lib/cybernetic/trust/` (Stream B, `trust_loop`
  default off), GitHub MCP executor adapter (Stream D), standalone
  `webhook-endpoint/` (Stream C). See `FINALIZATION.md`.

## Kernel and ledger

Bundled, pre-wired trust layer per the blueprint — but the wiring is
Stream B's new code, default off, and the dogfood pass proved the
loop with a human as connective tissue. Product docs must not claim
a live code-closed trust loop until Stream B's tests and a live
observe run say so. Neither repo was distilled file-by-file in this
pass; both are already standalone repos, so their question is
versioning/pinning, not extraction.

## Instance-only: identified for removal (names only, no values)

Nothing below is copied into this package. A buyer kit must be built
from a tree where these are replaced by buyer config, and the build
should grep for them as a release gate.

1. `.github/workflows/fleet.yml` — the instance's deployment: its
   repo lists, image reference, checkout steps, schedules, service
   provisioning (including a dormant Redis service), and env values.
   Env **keys** that carry instance identity or authority include
   `SDLC_FLEET_REPOS`, `SDLC_FLEET_PRODUCING_REPOS`,
   `SDLC_FLEET_TOOL_ACQUISITION_REPOS`, `SDLC_FLEET_ACCEPT_MODES`,
   `SDLC_FLEET_CHECKOUT_DIR`, `SDLC_FLEET_EVIDENCE_DIR`,
   `SDLC_FLEET_INTERVAL_MS`, `SDLC_NODE_BUS`, `FLEET_CONTROL` (instance key; the kit removed that boot road 2026-12-10),
   `FLEET_TRIGGER_EVENT`, `FLEET_TRIGGER_JSON`, plus credential keys
   referenced by name only (`GITHUB_TOKEN`, model/provider keys,
   `DATABASE_URL`, `AMQP_URL`, `SECRET_KEY_BASE`,
   `CYBERNETIC_HMAC_SECRET`, OTel/alert-webhook keys). The buyer
   recipe generates its own workflow from `config/` — it never edits
   a copy of the instance's.
2. `priv/fleet/proactivity_rules.json` — the owner's standing rules,
   repo-scoped to the instance. Replaced by buyer `rules` in config;
   the example rules in this package are generic shapes, not copies.
3. The sole-originator identity wherever it is bound in intake/config
   — becomes `owner.github_login` in buyer config. The *lock* (one
   human originator, no bots, no senderless work) is invariant; only
   the name is the buyer's.
4. `lib/cybernetic/workloads/sdlc/ratchet.ex` entry `origin` strings —
   they cite the instance's own repos, issues and kept evidence.
   `ratchet/seeds.json` in this package keeps the three classes and
   drops the instance history.
5. `config/{config,runtime,prod,dev,test}.exs` instance defaults
   (provider endpoints/models, tool sidecar paths such as the Craft
   CLI and Magg command keys, OIDC/database/tool limits) — audited
   key-by-key at extraction; buyer values come from config + env.
6. History and state, never shipped: audit JSONL, belief-state
   snapshots, SeenSet contents, would-act ledger, evidence artifacts,
   run IDs as anything but public receipts, and the owner's
   constitutions/rulings. A buyer's fleet starts with empty beliefs
   and an observe window.
7. Repo-root residue and dead scaffold (dormancy audit): a disabled
   self-improve workflow holding write permissions (delete, do not
   ship), legacy task-runner scaffold, one-off refactor/test scripts
   and JSON reports at root, `scripts/` automation orphans, inert
   integration bridges, Telegram launchers.
8. Instance docs (`AGENTS.md`, `CLAUDE.md`, specs, site) — source
   material for product docs, not shipped as-is; they contain the
   owner's operating rules and history.

## Extraction order (proposed, not done)

1. Dependency-closure build of the core above; record what it pulls.
2. Replace instance bindings (list above) with the config surface;
   release gate greps for instance identifiers and secret-shaped keys.
3. Port the shipping tests; hermetic first, then a fresh observe-only
   instance on a throwaway repo — the product's first receipt.
4. Only then pin kernel/ledger versions and wire Streams A–D behind
   their default-off flags.
