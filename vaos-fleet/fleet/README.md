# Fleet (extracted Elixir application)

The governed fleet itself, extracted by measured dependency closure
(2026-12-10), not by directory guess. Denominator 297 `lib/**/*.ex`
in the reference tree; 57 product seeds; as-is closure 142 (47.8%);
with the reference application shell 231 (77.8%); this staging after
17 documented narrow cuts and supervision additions is **129/297 =
43.4%** (the extraction measure; kit additions since bring `lib` to
138 `.ex` files, 2026-12-11 — `../FINALIZATION.md`). The earlier
12–32% / "~20%" band is false and must not be quoted. Module namespace `Cybernetic` is retained.

## Defaults (all off)

Empty fleet (no repos, owner, or credential shipped); every Category
`observe` unless `SDLC_FLEET_ACCEPT_MODES` names otherwise;
`:admission`, `:trust_loop`, and `:github_mcp` `enabled: false`;
AMQP off without `AMQP_URL`; sole originator is the configured
`SDLC_FLEET_OWNER` (unconfigured/blank admits nobody). Production
admission/trust env: `docs/PRODUCTION-ADMISSION.md`. Trigger
identity is canonical
`fleet:v1:{repo}:{issues|pull_request}:{number}:{updated_at}`,
byte-identical in the fleet and `../webhook-endpoint/`.

GitHub MCP (`Cybernetic.Workloads.SDLC.Executors.GitHubMCP`) ships
default-off and is **not wired into the fleet feed**: read-only
closed map (`list_issues` + `list_pull_requests`; rate limit stays
REST), no write capability, proven REST path remains the default.

## Build

Elixir/OTP (packaged and tested on OTP 27.3.4 / Elixir 1.18.4);
ledger is the path dep `../components/vaos-ledger` (`runtime:
false`). Third-party Hex deps are pinned in `mix.lock` but **not
vendored**: a first build needs Hex access or a pre-seeded cache
(`mix deps.get`; Hex/Rebar installers unpinned), and a C toolchain
(`cc`, `make`) is required — `config/config.exs` ships
`config :exqlite, force_build: true`, so the ledger's SQLite NIF
compiles from the locked Hex source instead of exqlite's default
GitHub-release precompiler download. After that fetch,
`HEX_OFFLINE=1` builds/tests offline. Source-offline is not
deps-offline; no fully offline first build without seeded caches.

**Dependency advisories (reviewed upgrade, 2026-12-10):** the 18 Hex
advisories across `db_connection`, `decimal`, `ecto`, `hackney`, `hpax`,
`idna`, `plug_crypto`, `postgrex`, `req`, and `ssl_verify_fun`, plus
retired `jido_keys`, were closed by narrow pinned upgrades (notably
Decimal 3.1.2, Ecto 3.14.3, Postgrex 0.22.4, Req 0.6.3, ReqLLM 1.0.0;
HTTPoison 3.0.1 / hackney 4.12.5 landed then and were retired the
same day — see the release paragraph below). `mix hex.audit` in the test
environment then reported no retired or security advisory packages.
That is a dated audit of the lock, not a standing guarantee; re-run it
before any deployment or sale. Live LLM/provider remains untested; full Postgres
boot is receipted below.

## Tests (hermetic by default)

`mix test` makes no external contact: no GitHub, LLM provider,
kernel, broker, database, or DNS query. Feeds, providers, runners,
and HTTP are injected stubs or loopback (`127.0.0.1`) servers;
URLs in fixtures are data, never dialed. The test helper probes
nothing on the network, does not start the Repo, and ambient
credentials, `DATABASE_URL`/`PG*`, or a reachable broker never
auto-enable a real-contact test. After the one pinned dependency
fetch above, the suite runs with `HEX_OFFLINE=1` and no network.
The config/installer Python, webhook Go, and bundled ledger/kernel
suites are likewise local-only by default (in-process recorders,
loopback listeners, temp files/SQLite).

Real-contact tests run only with explicit operator approval,
against disposable services you own — never a live fleet, broker,
or database. The one shipped live test is the AMQP bus proof:

```sh
AMQP_URL=amqp://guest:guest@localhost:5672 mix test --include amqp_required test/cybernetic/vsm/node/bus_live_test.exs
```

The `:db_required`, `:requires_non_wildcard_dns`, and
`:skip_if_no_api_keys` exclusions are reserved gates (no shipped
test carries them); a future database run would additionally need
`VAOS_FLEET_TEST_REPO=1` and a disposable migrated test database.
There is no live-GitHub test and no feed base-URL override: do not
add one casually — any approved live GitHub check spends real API
rate limit (unauthenticated limits are small, and repeated runs
can exhaust them or trip abuse limits), so budget it, run it
once, and never loop it in CI.

## Production release

`MIX_ENV=prod mix release` assembles `cybernetic` (the 2026-12-10
blocker — hackney 4's `h2` and the OTel exporter's
`grpcbox -> chatterbox` shipping the same four `h2_*` modules — was
resolved by retiring HTTPoison/hackney for `Cybernetic.HTTP` over
Req/Finch, already a direct dependency; OTLP transport is
unchanged, and its `http_protobuf` option would not have dropped
`grpcbox`, a hard dependency either way). **The full release proof
passed locally 2026-12-10:** clean kit copy, prod compile and
release (ERTS included, no hackney/httpoison/`h2`, ledger
load-only + exqlite NIF, `bin/migrate` executable), migration
through the artifact and daemon boot/RPC against isolated
PostgreSQL 16.16 (23/23 children, admission/trust/MCP/AMQP off,
empty fleet, observe), BeliefSet exact restart read-back and a
verified audit chain in the absolute audit dir, and bounded
negatives (closed and unmigrated DB, missing/relative audit dir,
AMQP set without HMAC, closed-port migrate). Missing AMQP HMAC with
AMQP off boots, by design. Local proof only (Postgres on loopback)
— not a deployment, TLS, live-provider, or soak claim. That proof
predates the control hardening below: it verified over distribution
RPC, which the release no longer defaults to.

- **Stop/distribution hardening (2026-12-10, local):**
  `rel/env.sh.eex` defaults `RELEASE_DISTRIBUTION=none` (epmd not
  started; `rpc`/`remote`/`pid`/`stop` do not work; shipped
  `releases/COOKIE` never used — ephemeral cookie in none mode, and
  non-none refused without `VAOS_FLEET_REMOTE_DISTRIBUTION=
  explicit-dangerous-opt-in` plus an operator cookie of 32+
  characters). Loopback distribution was proven possible and still
  rejected: the release script passes `--cookie` on the BEAM command
  line, and a cookie is full RPC. Control is
  `Cybernetic.FleetControl`: an authenticated Unix socket (0600,
  HMAC-SHA256 from a 0600 secret file, ±60 s window, single-use
  nonces), `bin/fleet-control status|stop|lift|run-once|shutdown|verify|verify-chain`
  (operator checks and placeholder boot guard: `../RUN.md`),
  required valid at production boot. The unauthenticated
  `FLEET_CONTROL` boot road is removed. Stop is checked before every
  pass and at admission; an in-flight pass is not instantly
  cancelled. Host root / the fleet user / state-filesystem writers
  remain outside the scope by construction. See `../RUN.md`.

- Migrate from the artifact, no Mix: `bin/migrate` (or
  `bin/cybernetic eval "Cybernetic.Release.migrate()"`). The
  database must already exist; `DATABASE_URL` / `PG*` configure it
  via runtime config. Bounded by `VAOS_FLEET_MIGRATE_TIMEOUT_MS`
  (default 120,000), failures name the class only. It starts no
  application tree.
- `VAOS_FLEET_AUDIT_LOG_DIR` must name an absolute durable
  directory in production (audit chain + belief snapshot); missing
  or relative fails boot. The CWD-relative `priv/audit` is
  dev/test only.
- Secrets: the control secret file above is always required in
  production. With AMQP enabled, `CYBERNETIC_HMAC_SECRET` (>= 32
  bytes) is additionally required at boot because the publisher
  signs; with AMQP off no AMQP secret is required.
  `JWT_SECRET`/`SECRET_KEY_BASE` have no callers and are not
  required.
- `CYB_BLOOM_FILE` must be absolute when set, but NonceBloom is
  in-memory only today (the path has zero readers; the old
  `/tmp` default is gone). Replay state does not survive a restart.
- `vaos_ledger` ships load-only in the release (with the exqlite
  NIF): carried, never auto-started, trust supervision unchanged.
- HTTP semantics: one transport attempt (callers own retries), no
  redirect following, raw body, proxy env honoured except loopback
  and `no_proxy` hosts. `LLM_STACK=legacy_httpoison` keeps its
  historical name; HTTPoison is not a dependency.

## Runtime recipe needs and limits

- **Postgres is required for a full boot, and boot fails fast
  without it.** Belief/continuity persistence is write-through
  (load-bearing for accounting persist-before-return); only the
  belief-snapshots migration (`20251217000015`) ships, no pgvector
  or special role needed. `DATABASE_URL` (or `PG*` vars) configures
  it. Admission/trust default-off does **not** make the database
  optional: the full tree always carries BeliefSet persistence.
  `Cybernetic.Repo.Readiness` starts immediately after the Repo and
  blocks supervision until Postgres answers and the packaged
  migration/table are present, within
  `VAOS_FLEET_DB_READINESS_TIMEOUT_MS` (default 30,000; accepted
  100..300,000; malformed values raise, nothing disables the gate).
  A down or unmigrated database fails boot with a typed, secret-free
  `{:db_not_ready, :unavailable | :unmigrated, details}` and no
  later child starts. It is a boot gate, not a monitor or health
  endpoint. The minimal test tree / `:test` environment start no
  Repo and no gate. Receipt (2026-12-10, local, default-off):
  isolated PostgreSQL 16.16, migration applied, full tree 23/23
  children, BeliefSet write-through and exact restart read-back;
  readiness gate proven against live, closed-port, and unmigrated
  databases. Dev `mix run`, not a production release, and nothing in
  that receipt tests TLS, AMQP, a live LLM/kernel, or soak; later
  local proofs and the one real single-page observe poll are scoped
  in `../FINALIZATION.md`.
- **AMQP is optional**: broker processes start only when `AMQP_URL`
  is set; `SDLC_NODE_BUS=amqp` opts nodes into the bus. No broker
  recipe (provisioning, credentials, topology operations) ships yet.
- **Cut-tool degradation, disclosed:** registry builtin tools were
  cut (tools enter only by explicit runtime registration).
  `DatabaseState` tester `db_checks` therefore degrade to a recorded
  `{:error, …}` — never a fabricated zero — unless the owner
  registers a compatible read-only `database` tool. CraftStudy needs
  externally registered `craft_*` tools and degrades unavailable
  without them. EOS and the Opencode executor are hard references
  kept inert: nothing runs unless an item/mandate/config names them.
- Generic rules (`priv/fleet/proactivity_rules.json`): two rule
  shapes, `sender: "owner"`, repo scope `*` bounded by owner lock,
  envelope, and observe modes — review before any use.
- Spawner code ships with no config enable key; depth-2 remains
  hermetic-only. S4 provider spillover is closure, not a tested
  provider promise; list only providers you have actually tested.
- One recursive timing test (`bar (b')`, memory-violation death
  window) failed alone during closure, then passed alone in the fresh
  kit proof — **flaky, not claimed stable**; spillover modules are
  compile-proven and exercised indirectly, not by their own full
  suites here.
- No fresh observe instance, deployment, GitHub App, or live run is
  claimed for this staging.
