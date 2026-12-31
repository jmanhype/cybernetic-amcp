# Finalization checklist — resolved vs remaining (2026-12-11)

Seams checked against the packaged code in `fleet/`, `components/`,
and `webhook-endpoint/`. "Resolved" means the name/behavior in these
docs matches that code; it is not a live, deployed, or sale claim.

## Resolved

- [x] Accounting: `Cybernetic.VSM.Node.Accounting` —
  `install_budget/2`, `reserve/2`, `meter/3`, `settle/3`,
  `void_unadmitted/3`, `gate/2`, `category_gate/2`, `spendable?/2`,
  `balance/2`; Beliefs key `"accounting:ledger"`, exact-or-refused
  restore, unknown unspendable. Wired default-off in
  `Cybernetic.Workloads.SDLC.Admission` (event + backstop).
- [x] Accounting honesty: default LLM path unmetered; 2,000,000
  mandate cap settled in full; effective **5 unmetered coder
  tasks/node/UTC day** against 10 tasks / 10M worst-case ceiling;
  reviewer spend unaccounted v1. Buyer JSON `budgets` is an install
  record, **not** wired 1:1 to code defaults (`config/SCHEMA.md`).
- [x] Trust: modules under `fleet/lib/cybernetic/trust/` (Loop,
  Kernel.HTTP, Ledger.Library, ProductionConfig, …); flags
  `:admission` + `:trust_loop`, both `enabled: false`, production
  env requires both together (`fleet/docs/PRODUCTION-ADMISSION.md`).
  Real HTTP kernel + real ledger proven on loopback in the reference
  tree; deployed TLS untested. Trust off = no consistency gate
  running; docs say so.
- [x] Pins: ledger `d49adf2c…` MIT (88 files); kernel `b55995ba…`
  **GPL-3.0, local/unpushed** (92/112). `components/README.md`.
- [x] Trigger identity canonical:
  `fleet:v1:{repo}:{issues|pull_request}:{number}:{updated_at}`,
  byte-identical fleet ↔ webhook; missing `updated_at` refused.
  Disposition closed set identical (`accepted, would_accept,
  ignored_filtered, deferred_to_backstop, duplicate, unavailable`);
  endpoint emits only its terminal subset, never a fabricated
  `would_accept`. Sender lock owner-only; bots/senderless filtered;
  generic reason `sender_not_owner` everywhere.
- [x] GitHub MCP: `Cybernetic.Workloads.SDLC.Executors.GitHubMCP`
  (+ Capabilities/Transport/RegistryTransport), `:github_mcp`
  default false, **not wired into the feed**, read-only closed map
  (`list_issues` + `list_pull_requests`; rate limit REST), no write
  parity claimed; REST default unchanged.
- [x] Closure: **129/297 = 43.4%** staged (142 as-is, 231 with
  reference shell); 12–32% band false. 17 cuts; DatabaseState/Craft
  external-tool degradation, Postgres/AMQP and first-fetch needs in
  `fleet/README.md`. That is the extraction measure at packaging, not
  the current file count: kit additions since (control, digest, boot
  gate, operator checks, coordinates, HTTP, placeholders, DB
  readiness) bring `fleet/lib` to 138 `.ex` files (2026-12-11).
- [x] Release-grep at packaging: no instance identifiers, repo
  lists, rule contents, run history, or real secrets in the kit
  (disclosed provenance/license/module paths only). Re-run before
  any release; a dated grep is not a standing gate. Re-run
  2026-12-11 on the pristine 465-file kit and a fresh offline prod
  release (2,668 files, runtime logs included, counts only): no
  private keys, AWS/Slack/JWT shapes, URL credentials, `.mcp.json`
  file, control-secret or database-password bytes; hits were
  test/smoke fixtures, a secret-file path, cookie *mechanism* lines
  (plus the docs-disclosed ephemeral cookie in the disposable
  `run_erl.log`), a BEAM string adjacency for `"Bearer " <> api_key`,
  and the build host's toolchain path inside ERTS `bin/start`.

- [x] Hex advisories at packaging: reviewed local upgrade 2026-12-10
  closed the recorded 18 advisories / 10 packages and retired
  `jido_keys`; test-env `mix hex.audit` clean on the new lock. Dated
  lock audit only — re-run before deployment/sale; live LLM still
  untested. Re-run 2026-12-11T10:45–10:46Z: fleet lock
  `479d347d…` (test and dev) and ledger lock `f409c339…` (test) all
  "No retired or security advisory packages found"; no upgrade made.

## Remaining (owner-gated or unbuilt)

- [x] Full-tree Postgres boot (2026-12-10, local, default-off):
  isolated PostgreSQL 16.16, sole migration `20251217000015`, 23/23
  children, BeliefSet write/restart read-back.
  `Cybernetic.Repo.Readiness` now fails boot fast, typed and
  secret-free, on a down or unmigrated database
  (`VAOS_FLEET_DB_READINESS_TIMEOUT_MS`, default 30,000, no disable
  setting; test tree has no Repo/gate). Dev `mix run`, not a release.
- [x] Production release proof rerun (2026-12-10, local only):
  the assembly blocker (duplicate `h2_*` modules) was unblocked —
  HTTPoison/hackney retired for Req/Finch, `bin/migrate` release
  entrypoint, absolute `VAOS_FLEET_AUDIT_LOG_DIR` boot gate, HMAC
  required only when AMQP signing is live — and the packaged
  release was then proven from a clean copy: ERTS artifact,
  `bin/migrate` and daemon boot/RPC against isolated PostgreSQL
  16.16, 23/23 children default-off, BeliefSet/audit restart
  persistence, closed/unmigrated/missing-or-relative audit dir/
  AMQP-without-HMAC/migrate-closed-port negatives, ledger
  load-only with the exqlite NIF opening `:memory:`. Local
  loopback proof only; TLS, live AMQP/LLM/GitHub, soak, and any
  deployment remain unproven.
- [ ] Fresh observe-only instance on a throwaway repo, run from
  `SETUP.md` alone, before any install-time claim. Docs-alone
  rehearsal 2026-12-10 (isolated operator, example observe config):
  **failed as literally written, near-pass with separated
  general-knowledge workarounds** — proven scope only: clean kit
  copy, config/validate/installer/generated env, prod release build,
  isolated loopback PostgreSQL 16.16, migrate, daemon boot + RPC
  verify, stop/restart, audit persistence, stopped stop-drill pass.
  Not tested there: any GitHub call/poll, real-repo observation,
  unstopped `run_once()`, timer pass, dispositions, 14-day
  window, container Postgres, systemd supervision/reboot, LLM/
  kernel/AMQP/App/hosting, signed constitution. Defects found
  (incomplete Postgres recipe, undisclosed all-interfaces Erlang
  distribution/epmd, daemon readiness/failure opacity, no
  user/service recipe, ambient env, credential-in-history recipe,
  constitution/SETUP scope overstatement, minors) were patched in
  docs the same day. That was the state then; it is no longer the
  current claim. A later docs-alone rehearsal (2026-12-10,
  rehearsal 3) passed within a narrow local boundary — clean copy,
  placeholder refusal, config/installer/env, prod release,
  disposable loopback PostgreSQL 16.16, migrate, daemon boot,
  documented relative-path verify 8/8 twice, chain/digest,
  stop/lift, restart persistence, cleanup; no GitHub/run-once/
  timer/token, and the documented apt/system and Docker Postgres
  routes, toolchain download, and any 14-day or install-time claim
  remain unproven (Postgres binaries were staged for the
  operator). The distribution exposure found in the first
  rehearsal is closed in code (stop/distribution hardening
  below), and the socket recipes were the ones rehearsal 3 ran.
  The container Postgres variant (`postgres:16.16`, env-file,
  health wait) remains unrehearsed; the dedicated-user/systemd
  unit has its own local proof below. Later docs-alone rehearsals,
  same narrow local boundary (disposable loopback PostgreSQL 16.16
  staged for the operator, invented repo, no GitHub/token/poll):
  rehearsal 4 (2026-12-11) also ran backup, fresh-root/fresh-cluster
  restore, anchored pre-boot verify and restart, and found the
  exqlite precompiler disclosure defect (fixed below); rehearsal 5
  passed with the shipped `force_build` and four minors (fixed
  below); rehearsal 6 passed all functional key checks (both logs
  0600, verify 8/8 three times, socket gone on clean shutdown twice,
  `scope: "fleet"` throughout) with one exact-mode minor — log
  directory 2700 and state subdirectories 2770 under a setgid
  parent, no group/other access through them — fixed below, but
  **that fix has not yet had its own docs-alone rehearsal**. One
  real observe poll has run (2026-12-10, separately authorised, not
  docs-alone and not a throwaway repo): exactly one unauthenticated
  read-only `run-once` against one public repository, 1 open item on
  1 page, 1 `would_accept` with coordinates, 0 admissions, digest
  and 8/8 verify; no timer cycle, and a later attempt to select a
  multi-page repository stopped on GitHub's unauthenticated rate
  limit before any poll, so real `Link` pagination remains unproven
  (below). A fresh observe-only instance on a throwaway repo, run
  from `SETUP.md` alone through a real window, is still the open
  item above; no install-time claim.
- [x] Run/observe documentation (2026-12-10): `RUN.md` (build, Postgres,
  migrate, daemon, RPC verification, stop/uninstall), `OBSERVE.md`
  (polling intake truth, audit-log record, stop drill, batch review),
  tested secret-free observe-only `config/generate_env.py`.
  Cycle/accept-mode gating FIXED in code 2026-12-10 (see below);
  local digest file built 2026-12-10 (see below; no sender/schedule),
  pagination and authenticated stop fixed 2026-12-10 (below).
- [x] Observe cycle gating (2026-12-10, local): polling is discovery
  only. A cycle admits an item only from a positive disposition
  (owner-locked; same pass, or a prior `auto` positive on the SeenSet
  re-offer road), final category `auto`, admission explicitly
  enabled, no global stop, at the disposition's final kind. Observe/
  off, non-owner, deferred, duplicate, stopped, unrecorded, and
  bus items (no author on the wire) dispatch no worker (triage
  included), LLM/executor, embeddings probe, forecast/settlement,
  plan, or improvement — hand-set producing included. No direct-
  trigger road; no new way to enable auto; generator refusals
  unchanged. Tests: `sdlc_observe_gating_test.exs` plus migrated
  cycle fixtures on the enabled path.
- [x] Local digest delivery (2026-12-10, local): `bin/digest` /
  `Cybernetic.FleetDigest` — manual only, audit JSONL only, Markdown +
  JSON into absolute `VAOS_FLEET_DIGEST_DIR` (required when the command
  runs, never at daemon boot), Needs owner now / Health / Activity,
  counts reconciled to lists, corrupt lines quarantined with count,
  allowlisted fields, atomic byte-identical reruns, batch-review packet
  (proposed >=5 threshold labeled a proposal, misclassifications
  unknown without operator marks, no auto-graduation). No schedule,
  sender, LLM summary, or network; live-instance cadence/channel stays
  the owner's open ruling. Chain not re-verified by the digest.
  Verified 2026-12-10 (resumed after a stopped verification): 11/11
  digest tests (10 pure + 1 loopback observe cycle), full core 1
  doctest + 559 tests / 0 failures / 1 excluded (AMQP-tagged), config
  29, installer 7, prod release assembled with executable `bin/digest`
  proven against disposable audit/digest dirs (argv passthrough,
  byte-identical rerun, plain missing-dir refusal). Local/loopback
  only; no live daemon, sender, or deployment proof.
- [x] GitHub pagination (2026-12-10, local): REST open issues/PRs
  follow validated `Link rel="next"` (same origin/path/state/page
  size, exactly the next page), 50 per page, max 20 pages / 1,000
  items; bound hit, malformed/cyclic link, duplicate, rate limit,
  or mid-pagination error refuses the whole set — never truncation.
  Cycle audit + digest carry `snapshot_items`/`feed_pages` and the
  refusal reason. Unwired MCP adapter: a full 50-row page is
  unproven completeness and falls back atomically to paginated
  REST (no live-proven MCP cursor). Loopback tests only for
  pagination; real GitHub `Link` headers untested (the one real
  poll above was a single page, and multi-page selection stopped
  on the unauthenticated rate limit). Full core 568 tests, sole failure
  the known timing bar (b'); config 29, installer 7, prod release
  exit 0.
- [x] Stop/distribution hardening (2026-12-10, local): release
  defaults to `RELEASE_DISTRIBUTION=none` (epmd not started,
  `rpc`/`remote`/`pid`/`stop` inoperative, shipped COOKIE never
  used, ephemeral cookie in none mode; non-none refused without the
  explicit dangerous opt-in plus an operator cookie of 32+
  characters). Loopback distribution was proven possible and
  rejected anyway — `--cookie` rides the BEAM command line and a
  cookie is full RPC. Control is an authenticated Unix socket
  (`Cybernetic.FleetControl`, `bin/fleet-control`): HMAC-SHA256 from
  a 0600 secret file the installer generates, constant-time compare,
  ±60 s window, replay cache, whitelisted status, synchronous
  stop/lift through the daemon's own audit chain, production boot
  gate, `FLEET_CONTROL` boot road removed. In-flight pass not
  instantly cancelled; host root/fleet user/state writers out of
  scope by construction; lost secret = operator stop, rotate,
  restart, no backdoor. Tests: control/env/boot-gate 20/20, full
  core 582 tests with only the known timing bar (b') failing,
  config 29, installer 10. The live daemon/Postgres socket proof
  and docs-alone rehearsal of the new recipes are the later
  local records above (rehearsal 3, systemd proof).
- [x] Placeholder guard + operator checks (2026-12-10, local):
  rehearsal-2 defects 1, 3, 4, 6, 7, 9, 10, 11 fixed. Exact shipped
  placeholders (`example-owner`/`your-login`/`owner-login` incl. repo
  owner segment, `example-provider`/`example-model`, reserved
  `example.com`/`.net`/`.org` kernel hosts; case-insensitive, no
  substring rule) fail validator/generator/installer, production boot
  (raw fleet env), and enabled admission config; empty fleet and a
  real `example-repo` name pass. `bin/fleet-control verify --log PATH`
  (8 plain PASS/FAIL checks: status, default-off/observe, chain from
  disk, daemon-pid TCP listeners, epmd, socket/parent/secret modes,
  secret absence from audit/digest/named logs; non-zero on any
  failure) plus `verify-chain`; no RPC; plain non-zero refusals, no
  stack trace. Targeted 37/37, full core 591 with only the known
  timing bar (b') failing, config 33, installer 11, prod release +
  disposable empty-fleet daemon proof (verify 8/8). Still open from
  rehearsal 2: documented Postgres routes (apt/Docker) unproven,
  toolchain checksums (versions now pinned with a checker — see
  the toolchain item below; no checksum was verified or fetched),
  and the Mix banner minor. (The fresh docs-alone rerun and the systemd/dedicated-user
  rehearsal listed here when this was written have since run
  locally — rehearsal 3 above and the systemd proof below.)
- [x] Audit coordinates (2026-12-10, local): final effective
  accept mode + live-envelope tool grants on category/work
  records, per-kind modes on `sdlc_cycle`, deterministic
  full-SHA-256 `candidate_id` (parent unknown — no real
  parent) on improvement candidate records, digest
  value-allowlist + improvements section, old records
  nil/unknown. No per-tool grant list exists and none is
  fabricated; observed tools are not grants. Coordinates
  only — no archive/search/selection/lineage. Full core
  598 tests 0 failures this run, config 33, installer 11,
  prod release + disposable digest proof. The one real poll above
  carried the coordinates on a live record; one item is not a
  corpus, and any fingerprint or selection over new records remains
  unproven (and no such tool ships in this kit).
- [x] Systemd/dedicated-user unit (2026-12-10, local disposable
  proof): RUN.md §7 as documented, on this kit's test VM with
  systemd 255, a disposable `/var/tmp` root (not `/opt`), a
  dedicated system user, and disposable loopback PostgreSQL 16.16
  (not `postgresql.service` ordering, not a container) —
  `systemd-analyze verify`, enable, BEAM itself as MainPID under
  the service user, journal, operator verify 8/8 (three times),
  restart persistence, clean authenticated `ExecStop`, crash
  auto-restart at `RestartSec=10`, DB-down refusal and recovery,
  cleanup verified. **Reboot survival not tested** (enable symlink
  only); no timer pass/GitHub/run-once in that proof, no 14-day
  window. Observations now in RUN.md: the initial
  `systemctl status` command line can show the release's ephemeral
  `--cookie` value (distribution `none`, ephemeral, never used,
  absent from the journal), and `is-active` is not readiness
  (`Type=simple` showed active for ~34 s during the DB-readiness
  wait; the control socket is readiness). Verify each step on
  your host and test reboot there.
- [x] Scheduler timer (2026-12-10, local, zero GitHub contact):
  test-level, an injected stub feed proves first pass one
  interval after boot, a subsequent pass, observe zero
  admissions/dispatch, and a global stop blocking a later timer
  pass with no further feed call (`fleet_test.exs`).
  Release-level, a disposable production instance (invented
  repo, observe/default-off, 20 s interval, loopback PostgreSQL
  16.16) with the authenticated stop placed before the first
  tick recorded two `fleet_pass` records `global_stop: true`
  20.001 s apart, zero cycles/admissions/workers, verify 8/8
  (`stopped=true` reported, not a failure), chain/digest clean.
  An **unstopped production timer cycle remains unproven**: it
  would contact GitHub, whose feed origin is hardcoded; no
  base-URL override was added to fake it. Empty fleets never
  tick, by code.
- [x] Toolchain versions pinned + checker (2026-12-10, local
  evidence only, no fetch): `TOOLCHAIN.md` (measured OTP 27.3.4 /
  Elixir+Mix 1.18.4 / Python 3.12.3 / PostgreSQL 16.16 / cc 13.3.0 /
  GNU Make 4.3, Hex 2.8.0 / Rebar3 3.28.0 in the rehearsal cache,
  Go 1.27.3 optional; declared floors fleet `~> 1.18`, ledger
  `~> 1.17`, kernel `go 1.25.0`, webhook `go 1.23`; no Node, no
  Python version declaration) and `tools/check_toolchain.py`
  (stdlib, never installs/downloads, proxy-stripped children,
  floors + deviation warnings by default, `--strict` exact proven
  pins, Postgres/Go/Hex opt-in; stub tests plus a strict pass on
  the proof tools). RUN.md no longer calls the apt Postgres recipe
  the tested route. Still open, plainly: **no toolchain checksums
  verified or shipped**, no `.tool-versions` (plugin string
  unverified), every toolchain/Postgres install route (apt,
  Docker, asdf/mise, downloads) unrehearsed, Hex/Rebar installers
  unpinned, deps lockfile-pinned not vendored (first build needs
  Hex or a seeded cache), kernel container tags floating
  (`alpine:latest`, compose `postgres:17`) and unrehearsed.
- [x] Backup/restore recipe (2026-12-10, local disposable):
  RUN.md section 8. Stopped observe/default-off instance
  (standing global stop, 3 audit records, disposable `/var/tmp`
  root, extracted PostgreSQL 16.16 loopback) backed up as
  `pg_dump -Fc` + state/config/env tar (socket excluded) +
  release manifest + SHA256SUMS, 0700/0600, and restored into a
  fresh root and fresh cluster on a different port: checksums,
  `pg_restore --exit-on-error`, path/port rewrite, pre-boot
  `verify-chain`, byte-identical audit/digest/config, 8/8 verify
  twice across a restart, standing stop preserved, secrets
  absent from audit/digest/logs. Corruption: one-byte audit edit
  fails `verify-chain` and `verify`, truncated dump and corrupted
  tar fail plainly — and at that rehearsal the daemon still
  booted on a corrupt chain (status `audit_chain ok: false`);
  closed by the boot gate below. Belief *data*
  proven 2026-12-11, same local boundary: 3 active beliefs +
  1 tombstone seeded via shipped `BeliefSet`/`Continuity` seams
  (release `eval`, no cycle), §8 backup, fresh root/cluster,
  byte-identical snapshot row/`belief-state.bin`/audit/checkpoint
  pre-boot, 8/8 verify twice, standing stop kept. Boot
  re-assertion made idempotent 2026-12-11, same local boundary:
  exact active coverage (strictly equal value + confidence) is
  a no-op — four boots identical version/index, snapshot bytes,
  and audit count apart from one intentional stop — while
  empty/unreadable DB, missing/tombstoned entry, or any
  difference re-asserts in full; a wiped, freshly migrated DB
  restored exact active beliefs from the file alone (one
  record) and was stable again. Format-2 snapshot
  2026-12-11, same boundary: complete persisted state
  (tombstones/stamps/clock/index/node/counters, no session
  state); pristine same-node store adopts verbatim, else
  atomic LWW stamp merge (newer tombstone wins, stale file
  never clobbers, extra DB ids never deleted, equal-stamp
  conflict refused whole), no-change restore is a silent
  no-op, corrupt/truncated/unknown/malformed refused
  recorded with no disable flag. Three current boots
  identical, wiped DB file-only restore strictly equal
  exported state and row term incl. tombstone, 8/8,
  stable. Format-1 files still restore active-only, old
  semantics, until rewritten. Audit-anchored 2026-12-11,
  same boundary: the writer anchors the snapshot's SHA-256
  (hash/format/counts/origin only) in the chain
  intent-first (temp fsync, synchronous anchor, rename),
  unchanged state writes nothing, boot hashes before
  decoding and accepts any anchored hash (the crash
  window; rollback to an older anchored file is the stated
  bound), forged/corrupt/swapped bytes refuse undecoded
  recorded, a pre-anchoring file refuses and either
  self-heals on the first database-current pass or is
  adopted daemon-down (`adopt-continuity-snapshot`, chain
  verified, never past an existing anchor). Release proof:
  forged high-stamp file refused with the database
  byte-identical, wiped DB restored exactly from the
  anchored file, format-1 upgrade refused/adopted/restored,
  8/8 at every boot. Same-host rewrite of audit +
  checkpoint + snapshot remains the off-host anchor's
  class, not local boot's.
  No cycle-generated belief shape,
  reboot/14-day/container/apt/encryption/off-host claim, no
  schedule ships.
- [x] Audit-chain boot gate (2026-12-10, local disposable):
  production boot refuses a corrupt audit chain in
  `Cybernetic.BootGate`, before any child (Repo/fleet/audit/
  socket), reusing `Audit.Log.verify_dir` — the `verify-chain`
  code, no fork. Missing/empty/valid boot; hash mismatch,
  truncated/non-JSON/malformed lines, sequence and `prev_hash`
  breaks (within and across files), anchor mismatches, and an
  unanchored past day refuse, with the single exemption boot
  recovery is designed for (newest non-empty past day unanchored
  after downtime across midnight). No disable flag; daemon boot
  only (`verify-chain` diagnosis, `bin/migrate`, `bin/digest`
  stay usable); errors carry reason/seq/file only. Tests:
  targeted 34/34, full core 1 doctest + 607 tests, 0 failures,
  1 excluded (one earlier full run had an unrelated timing flake
  that passed alone and on rerun). Disposable prod release +
  extracted PostgreSQL 16.16 loopback, invented repo, observe/
  default-off, 86,400,000 ms, no token, no cycle: valid 8/8,
  one-byte edit and truncated last line each refused boot (no
  socket/process), `verify-chain` daemon-down named the defect,
  restored audit booted 8/8 with the standing stop. Bounds:
  boot re-hashes the whole chain; omitted records, a wholesale
  rewritten chain, and non-`audit-YYYY-MM-DD.jsonl` files are
  invisible; no reboot/systemd/14-day/container claim. The
  truncation/rewrite limit is closed by the checkpoint below.
- [x] Durable audit head checkpoint (2026-12-10, local
  disposable): every append fsyncs the audit line, then atomically
  replaces `<audit_dir>.head-checkpoint.json` (sibling of the audit
  directory, 0600, `{version, seq, head_hash}` only) — a state
  file, not Postgres, because the boot gate runs before the Repo.
  Boot and `verify-chain`/`verify` (still 8 checks) require a
  verified prefix in the one verification pass: audit ahead
  recovers and boot advances the checkpoint; clean tail
  truncation, rewrite, same-sequence different hash, deleted
  chain start, and missing/corrupt/non-regular/writable
  checkpoints refuse, no disable flag. Pre-checkpoint instances
  refuse until the one-time daemon-down
  `adopt-audit-checkpoint` (verifies first, refuses if one
  exists). Tests: targeted 40/40, full core 1 doctest + 613
  tests, 0 failures, 1 excluded (one earlier full run had an
  unrelated gates git flake that passed alone and on rerun).
  Disposable prod release + PostgreSQL 16.16 loopback, invented
  repo, observe/default-off, 86,400,000 ms, no token/cycle:
  normal 8/8 with checkpoint at the head, truncation and
  internally-consistent rewrite each refused boot (no
  socket/process), missing checkpoint refused then adopted,
  prefix recovery and valid restore each 8/8 with the standing
  stop. Bounds: same-host write to both sides rewrites both;
  omitted records invisible; no directory fsync in Erlang
  stdlib; two fsyncs per append; no reboot/systemd/14-day claim.
- [x] Off-host audit anchor, no sender (2026-12-11, local
  disposable): `bin/fleet-control anchor` verifies chain plus
  checkpoint (daemon up or down, reads only) and prints one
  deterministic `vaos-fleet-audit-anchor:v1:<seq>:<hash>` line
  for the operator to keep where the host cannot write;
  `verify-chain --anchor` requires it additionally as a verified
  prefix by default, `--exact` at the head, with malformed lines
  refused un-echoed. Digest deliberately carries none
  (unverified, windowable, same host); no network, schedule, or
  sender; boot does not read the anchor. Tests: targeted 44/44,
  full core 1 doctest + 617 tests, 0 failures, 1 excluded.
  Disposable prod release + PostgreSQL 16.16 loopback, invented
  repo, observe/default-off, 86,400,000 ms, no token/cycle:
  prefix/exact/malformed as designed, consistent truncation and
  consistent rewrite each passed local verification and were
  caught by the held anchor, exact restore 8/8 with the standing
  stop. Bounds: prefix anchors do not vouch for later entries
  beyond chain/checkpoint; omitted records invisible; an
  alterable anchor proves nothing; no reboot/systemd/14-day
  claim.
- [x] Exqlite offline build + rehearsal-4 minors (2026-12-11,
  local disposable): `config :exqlite, force_build: true` shipped
  in `fleet/config/config.exs` (key verified in locked exqlite
  0.44.0 source; no env-var form), removing its default
  GitHub-release precompiler NIF download in every environment;
  `cc`/`make` required in TOOLCHAIN.md and the checker; first-build
  disclosure corrected everywhere it appeared (unpinned Hex/Rebar
  installers, lockfile-pinned not vendored, no fully offline first
  build without seeded caches; standalone vendored-ledger builds
  need the same line themselves). Poll-interval change documented
  (RUN section 1, SCHEMA: `--interval-ms`/env edit, positive
  integer, restart, first pass one interval after boot). RUN
  section 6 shutdown proof is now the exact pid via /proc (zombie
  handled, kills nothing; systemd is-active/MainPID), logic tested
  on disposable processes, not a live daemon in this leg. Offline
  check after disclosed Hex/Rebar + locked-deps staging: proxies
  stripped, `HEX_OFFLINE=1`, zero GitHub contact, local CC/LD of
  `sqlite3_nif.so`, prod release exit 0, NIF `:memory:` OK,
  targeted tests green. No apt/Docker/systemd-in-this-leg/reboot/
  14-day/install-time claim.
- [x] Rehearsal-5 minors (2026-12-11, local disposable): daemon
  `tmp/log/run_erl.log` (full BEAM command line, `-setcookie`
  included — ephemeral/authorizes nothing by default, a real
  cookie if supplied or opted in) disclosed as sensitive in RUN
  section 5, daemon starts under `umask 077` with earlier wider
  log dir/files tightened to 0700/0600 or refusal, verify recipe
  names the file with its bound stated (`--log` checks control-
  secret bytes, never the cookie); clean shutdown removes the
  bound control socket (exit trapping so supervisor shutdown
  reaches `terminate/2`, device+inode match so a replacement is
  never deleted, killed-daemon stale socket still rebound at
  boot); RUN section 6 refuses an empty/non-numeric/zero-led pid
  without shutting anything down; stop records carry
  `scope: "fleet"` like lifts (readers key on type, older
  scope-less stops unchanged). Targeted 42/42, full core
  1 doctest + 620 tests, 0 failures, 1 excluded; tiny Mix release
  daemon log modes and the verbatim section-6 recipe on
  disposable processes. No full kit daemon/Postgres boot,
  systemd, reboot, or 14-day claim in this leg.
- [x] Test hermeticity (2026-12-10, local): default suites contact
  nothing — the repo-spec test keeps real normalization and every
  assertion with an offline stub feed (no base-URL override added),
  the test helper's AMQP/DNS/Postgrex probes and unconditional Repo
  pool are gone, and the one live test (AMQP bus) is explicit
  opt-in only. Static audit of 150 test files plus an offline full
  run (1 doctest + 600 tests, 0 failures, 1 excluded); not packet
  capture, and the webhook/ledger/kernel suites were audited
  statically, not re-run in that leg.
- [x] Setgid exact modes (2026-12-11, local disposable): rehearsal
  6's minor. Numeric shell `chmod 700` preserves a directory's
  setgid bit, so the daemon log directory is now set symbolically
  (`u=rwx,go=,a-st`, known logs `u=rw,go=,a-st`) and ends exactly
  0700/0600 or the start refuses; foreground/systemd keep the
  operator's umask, unchanged. The installer sets `state/` and
  every state subdirectory exactly 0700 (the `chmod(2)` syscall
  clears setgid/sticky; `state/` was already forced 0700, so no
  group access through it existed to lose), and an audit or digest
  directory the code itself creates is exactly 0700, while one that
  already exists is the operator's and is neither re-moded nor
  refused (the control socket parent already worked this way).
  RUN.md's backup recipe uses the symbolic form too. Bounds:
  parents above those directories may still carry setgid (e.g. the
  release `tmp/` at 2700, owner-only permission bits), repo
  workspace/evidence paths on producing paths are deliberately not
  re-moded, ACLs are not inspected, and no docs-alone rehearsal of
  this fix has run yet. Tests: installer 12/12, targeted Elixir
  39/39, full core 1 doctest + 622 tests, 0 failures, 1 excluded,
  plus a disposable setgid-parent simulation (fresh and re-tightened
  log directory 0700; foreground untouched).
- [x] Disposable rehearsal fixture + rehearsal-8 minors
  (2026-12-11, local disposable): docs-alone rehearsal 8 passed
  every leg the docs gave a recipe for and found the belief-data,
  snapshot-anchoring, and adoption-success legs unreachable
  docs-alone (no operator recipe to create belief or legacy
  state), plus three minors. `bin/fleet-control rehearse-fixture
  <anchored|pre-checkpoint|unanchored-snapshot|unanchored-format1>`
  (RUN.md section 8 drill) creates one fixed, invented state —
  first audit record `rehearsal_fixture`, three active beliefs
  (one rewritten) plus a tombstone, no arbitrary input — only
  past every guard: explicit inline opt-in, one `vaos-rehearsal-*`
  repository, observe/off, interval at least 24 hours, no token/
  key/grant/trigger/bus/admission/trust/remote-distribution env,
  daemon down, completely empty audit directory with no
  checkpoint, empty belief database (re-checked before writing).
  It deletes, overwrites, and adopts nothing; legacy variants are
  created from scratch, never derived from existing state, so it
  cannot bless corrupt real state or forge an anchor over real
  beliefs. Guards are against accident and casual misuse — anyone
  who can run it already holds release `eval` and the state files.
  Minors: section 8 restore gives the symbolic chmod (`tar -p`
  under a setgid parent measured 2700, symbolic ends 0700);
  `--help` explains `adopt-continuity-snapshot`;
  `adopt-audit-checkpoint` refuses while the control socket
  answers (code, docs, test, and a socket-answering release
  check). Tests: fixture 5/5, targeted 39/39, full core
  1 doctest + 635 tests, 0 failures, 1 excluded. Disposable
  release proof (extracted PostgreSQL 16.16 loopback, observe,
  86,400,000 ms, no token/GitHub/poll/run-once): all four
  variants, anchored backup/restore with belief data under a
  setgid parent, both adoption successes, second-use and
  no-opt-in refusals, 8/8 verify at every boot. **The fixture
  drill has not yet had its own docs-alone rehearsal** (rehearsal
  9 is owed); no cycle/systemd/reboot/14-day/container/apt claim.
- [x] Rehearsal-9 section 8 defects (2026-12-11, docs only):
  docs-alone rehearsal 9 passed all four drill variants plus the
  anchored backup/restore leg (8/8 at every boot) and found one
  major — the backup manifest's kit-root-relative
  `sha256sum fleet/mix.lock` exited 0 with `mix_lock_sha256=`
  silently empty from a drill root — and three minors (hardcoded
  restore database / incomplete env rewrite, ambiguous fresh
  root with no `mkdir`, expected creation line only for
  `anchored`). RUN.md section 8 now separates instance root from
  `$KIT`, hashes `$KIT/fleet/mix.lock` unpiped inside one
  fail-closed backup subshell (every manifest field captured and
  checked before anything is created; `pgdatabase` recorded),
  checks the manifest against `$KIT` before any restore, names
  the restore database explicitly with the full env-rewrite key
  list, states both fresh-root shapes and creates/refuses the
  root appropriately, and gives all four expected creation
  lines. Targeted disposable check the same day (extracted
  PostgreSQL 16.16 loopback, observe, 86,400,000 ms, no
  token/GitHub/poll/run-once) executed the corrected blocks
  extracted verbatim from RUN.md: normal and drill backups,
  missing-file/empty-field/mismatch refusals creating nothing,
  bare-root different-database restore, byte-identical
  snapshot/audit, 8/8 verify, four creation lines exact.
  **The fixes have not yet had their own docs-alone rehearsal**
  (rehearsal 10 is owed); no cycle/systemd/reboot/14-day/
  container/apt claim. Superseded in part by the next entry:
  rehearsal 10 ran.
- [x] Rehearsal-10 minors + fresh-shell docs lint (2026-12-11,
  docs and lint only): docs-alone rehearsal 10 passed the
  corrected section 8 anchored leg and pre-checkpoint adoption
  (correct non-empty manifest, 8/8 at every boot, no major) and
  found two minors — the restore block never set `$BACKUP` (a
  fresh-shell restore failed closed at the checksums) and the
  drill never created the standing stop the general recipe says
  to confirm (`OBSERVE.md`'s drill `run-once` is forbidden in
  section 8) — plus digest files at the invoking umask inside the
  0700 directory, now stated as unpromised. Restore names
  `$BACKUP` itself; the anchored leg stops the daemon's fleet
  with a named ref, no `run-once` or lift, and requires
  `"stopped": true` with 3 entries after restore.
  `tools/check_docs_shell.py` lints every fenced block in the
  four operator docs fresh-shell-per-block (set, `${VAR:?}`
  guard, or declared carried/sourced; unread declarations fail):
  20 gaps on the unmodified docs, 32 blocks clean after, 12/12
  lint tests, `bash -n` clean, no daemon run. Fenced blocks and
  named variables only — inline prose, cwd, and unnamed exported
  environment are outside it. **These fixes have not yet had
  their own docs-alone rehearsal** (rehearsal 11 is owed); no
  cycle/systemd/reboot/14-day/container/apt claim. Superseded in
  part by the next entry: rehearsal 11 ran.
- [x] Rehearsal-11 minors + exit-code docs lint (2026-12-11, docs
  and lint only): rehearsal 11 ran every block in a brand-new
  shell (fresh-shell restore with zero carried variables, 8/8
  five times, no major) and found the bundled optional token
  prompt, shutdown exiting 1 on success, and readiness able to
  exit 0 on `NOT READY`. The token is its own optional block
  (empty refused; no token, no prompt, no line; feed code
  inspected and unchanged), shutdown/readiness/grep-absence are
  verdicts, and every other block was audited for the same
  classes — last-command sequences, masked `verify`/fixture/
  journal failures, menus as sequences, TOOLCHAIN `--all`
  pre-build, placeholder alternatives — now `set -e` subshells,
  chains, an accumulator, separate blocks, or a declared
  `exit last`. The docs lint checks those shapes statically
  (docstring limits: not general shell semantics, not control
  bodies, not inline prose): 16/16 tests, 41 blocks clean, 11
  defect mutations all fail, corrected snippets 32/32 against
  disposable stubs, no daemon/network/GitHub. **These fixes have
  not yet had their own docs-alone rehearsal** (rehearsal 12 is
  owed); no cycle/systemd/reboot/14-day/container/apt claim.
  Superseded in part by the next entry: rehearsal 12 ran.
- [x] Rehearsal-12 minor + stubbed exit-code harness (2026-12-11,
  docs and harness only): rehearsal 12 ran the operator sequence
  scripted-operator style (74 fresh-shell blocks/commands, 0
  unexpected exit codes, 8/8 at every boot, offline clean rebuild,
  no major) and found one minor — a clean section-6 shutdown
  printed the silent socket's error to stderr 5/5 while exiting 0.
  The probe's output is now discarded; success is the confirmation
  line alone and every failure keeps its own plain message and
  non-zero exit, product code unchanged.
  `tools/check_docs_exit_codes.py` extracts all 41 fenced blocks,
  fails on any unregistered/moved/missing/unsafe one, runs the 18
  key blocks verbatim against stubs in disposable directories with
  a closed PATH (56 scenarios: every shutdown/readiness outcome,
  guards, accumulator, chains, subshells, prompts, fixture, grep,
  restore modes, systemd, stop drill), and refuses the other 23
  with reasons (apt/Docker/Postgres/placeholders/`run-once`/single
  commands/exploratory). Docstring limits: scripted stubs prove
  shell logic only — no daemon, database, network, or GitHub, not
  a sandbox for untrusted docs, not a rehearsal substitute. 9/9
  harness tests including mutations reintroducing the stderr leak
  and a masked readiness failure; lint and existing suites green;
  kit 465 files. **Real-daemon walk done 2026-12-11** (next entry);
  no cycle/systemd/reboot/14-day/container/apt claim.
- [x] Bundled suites re-run + section-6 real-daemon recheck
  (2026-12-11, disposable copy, disclosed Hex/Rebar/deps and Ubuntu
  PostgreSQL staging, then offline, no GitHub host): ledger
  standalone 438/438 (disposable-only exqlite `force_build` line per
  `TOOLCHAIN.md`); kernel Go vet clean, 84 tests + 30 subtests,
  12 packages ok / 6 no-test; webhook vet clean, 18 + 5 subtests;
  Python 25+8+12+7+16+9, docs lint 41 blocks, harness 56/56;
  offline prod release rc 0 (21 warnings, 0 undefined). Fleet full
  core is **not green**: 1 doctest + 635 tests, 1 excluded
  (`:amqp_required`), and the known timing `bar (b')` failed both
  full runs that day (5 s `assert_receive :allocated`) while passing
  alone — no stability claim. Real daemon on disposable PostgreSQL
  16.16 loopback, observe/default-off, 86,400,000 ms: migrate, 8/8
  verify, section-6 block extracted verbatim rc 0 with **empty
  stderr, no ERROR**, pid gone and socket file gone. Minor: stdout
  is the shutdown JSON plus the confirmation line, so `RUN.md`'s
  "only the confirmation line" overstates it; exit/stderr are clean.
- [ ] GitHub App creation/install, webhook hosting + network sink,
  deployment recipe (secrets, durable ledger volume, broker if
  AMQP is used), digest schedule/senders (`email`/`whatsapp` schema-reserved
  only; the manual local file above is what ships).
- [ ] Reference observe-window batch review (Dec 23) before any
  Category `auto`, admission/trust enabling, or launch story.
  `budget_gate_proven: true` must cite a test/run record for that
  category, not this checklist.
- [ ] Effective-5 vs real metering vs count-only ruling; backstop
  is accounting-only (no trust toll).
- [ ] Kernel GPL-3.0 terms/legal review and upstream push/merge
  before any sale or remote-pin claim; provider list limited to
  actually tested providers.
- [x] Recursive timing test (`bar (b')`) fixed at its mechanism
  (2026-12-11, kit test only, no product code): it had passed in
  several full-core runs through 622 tests, then failed **both**
  635-test full runs that day while passing alone. The race was the
  test's, not the product's — at a 100 ms cadence the subtree
  crosses its 32 MB envelope part-way through allocating the hog
  list (allocation measured ~725 ms alone), so S3 could sample
  four violations and self-stop the child before the task sent
  `:allocated`, and the gate-closed window was ~300 ms wide. The
  cadence is now parked and the same `:check_resources` message
  the timer sends is driven one sample at a time, each synchronized
  by a metrics call: exact violation count, closed gate, and
  liveness at 1-3, death at the 4th, exactly four audit records,
  no `kill_child` in the trace window, sibling untouched. Proof
  that day, one host: 26/26 targeted runs and **3/3 full core runs
  green** (1 doctest + 635 tests, 0 failures, 1 excluded) — no
  stability claim beyond those runs; the other cadence-driven hog
  tests passed in them but were not separately stress-proven, and
  that the timer fires rests on them. Same pass: `RUN.md` section 6
  now says success stdout is exactly the shutdown JSON plus the
  confirmation line, and the docs harness stub prints that JSON
  shape and asserts both lines exactly (56/56, lint 41 blocks).
- [x] Sibling isolation timing + governor-cadence audit
  (2026-12-11, kit tests only, no product code): the sibling
  quota-death test's 100 ms gate poll inside the ~300 ms ladder
  window is now driven samples with a metrics barrier (exact
  count, closed gate, B admitting, death at the 4th, exactly four
  audit records), and the same mechanism was fixed in gate
  recovery and gate-stuck; the self-amendment planted-usage test
  is parked and an amendment latch expiry removed. This supersedes
  the bullet above where it said the other cadence hog tests were
  not separately examined and timer-fires rested on them generally:
  it now rests, by name, on the automatic 1 s intervention hog
  test (no intermediate state observed, at least four
  over-envelope audit samples asserted) and the two automatic
  100 ms measurement tests whose heap never approaches the
  envelope. Proof that day, one host: 16/16 targeted runs of the
  seven audited tests and **3/3 full core runs green** (1 doctest +
  635 tests, 0 failures, 1 excluded) — no stability claim beyond
  those runs; non-governor fixed-sleep and latch-fallback timing
  was classified in the audit record, not changed.
- [x] Audit-cast settles and latch fallbacks (2026-12-11, kit
  tests only, no product code): the 14 fixed 150/200 ms settle
  lines classified above, plus a 50 ms policy-verdict settle,
  now poll through `Cybernetic.TestSupport.AuditWait` (25 ms
  interval, 15 s deadline, payload-free failure message) with
  exact caller assertions unchanged; absence claims await the
  cycle's last-cast record as a sentinel rather than polling for
  nothing. The three 10 s latch fallbacks, the 60 s cascade
  sleeper, and the 5 s occupancy task are explicit-release or
  held-until-killed. This supersedes the bullet above where it
  said that timing was classified, not changed — for the fleet
  suites; direction-safe sleeps, poll intervals, two bounded
  negative windows (300 ms trace drain, 200 ms no-run), and the
  bundled ledger suite's fixed waits remain as classified in the
  audit record. Proof that day, one host, disposable copy,
  offline after disclosed staging: 3/3 sequential changed-suite
  runs (107 tests) and **3/3 full core runs green** (1 doctest +
  636 tests, 0 failures, 1 excluded; kit 466 files) — no
  stability claim beyond those runs.
- [x] Long-chain boot scale + midnight/disk-full drills
  (2026-12-11, local disposable, synthetic audit only, disclosed
  pinned Hex/Rebar/deps staging then offline, no GitHub host):
  chains generated through the real `Audit.Log` process with an
  injected clock (~487-byte entries). Spread 1,000/day, one loaded
  VM, boot-gate/verify-chain medians ~0.28 s at 10,009 entries,
  ~1.6 s at 50,049, ~3.4 s at 100,099 (250,249: 8.5–8.8 s single
  verifies; peak RSS ~92–95 MB, flat); a single busy day is
  quadratic in list appends (25,000 in one file ~5.4 s). Appends
  cost ~0.3 ms/entry on tmpfs but ~28 ms/entry on this VM's btrfs
  (two fsyncs). Midnight: running rollover, down-across-midnight
  exemption and boot anchoring, 7-day gap, older/empty past-day
  refusals, backwards clock. **Two recovery defects found and
  fixed minimally, with 3 tests:** a reboot after a boot-anchored
  day wrote a second mismatched anchor, and an empty newest file
  (measured: a disk-full first append of a new day) recovered
  sequence 0, restarted seq at 1, and overwrote the checkpoint
  over valid history; recovery now skips empty files and carries
  only post-anchor hashes. Real `ENOSPC` on a 256 KiB tmpfs:
  checkpoint failure leaves a verified prefix boot advances;
  snapshot temp/anchor failures leave the old snapshot
  byte-identical; a mid-line torn append refuses boot
  `:invalid_json` after space is freed (backup-pair restore
  proven; no auto-repair ships). Tests: targeted 50/50, full core
  1 doctest + 639 tests, 0 failures, 1 excluded. Bounds: test-level
  `BootGate` plus the real log process, no release daemon/Postgres
  boot at scale, no system-clock change, no power-loss, systemd,
  reboot, or 14-day claim; numbers are this host only.
  Audit scale ceilings measured 2026-12-11 (the item above) were
  then fixed the same day, next item; no retention/rotation of
  old audit years ships.
- [x] Whole-chain reads off the log process + burst timeouts +
  per-day quadratic (2026-12-11, local disposable, synthetic
  audit only, disclosed pinned Hex/Rebar/deps staging then
  offline, no GitHub host): `entries_between`/`verify_chain`
  take a mailbox barrier (file names + byte sizes + UTC date,
  ordered after the caller's casts) and read exactly those
  prefixes in the caller, so a concurrent append or rotation is
  out of the snapshot, never torn, and a file truncated below
  its snapshot size fails verification plainly; the boot gate
  and daemon-down paths keep the direct-disk verification, now
  over one directory listing. Reverse accumulation ends the
  busy-day quadratic (append, verify, file infos). One 60 s queue
  timeout for synchronous records/head/barrier (measured
  ~27.9 ms/append, worst sync 45 ms), the control authorize call
  and client matched to it (status 180 s), and a record timeout
  is `:timeout_may_have_landed` / `audit_timeout_may_have_landed`,
  never a refused stop. Recheck, one loaded VM, ~568-byte
  entries through the real log: 250,249 spread verified in the
  caller in 8.4-8.5 s (was a 5 s status timeout), a synchronous
  append during that verify landed in 1.7 ms and the snapshot
  still read 250,249; whole-chain entries 8.5-18.7 s in the
  caller (variance stated, append during it 0.8 ms); 10,000 /
  25,000 in one day verified ~0.18 s / ~0.37 s medians against
  ~0.99 s / ~5.4 s; a stop-shaped record behind 300 casts on
  btrfs landed confirmed in 9.4 s. Tests: 5 new, targeted 67/67,
  full core 1 doctest + 644 tests, 0 failures, 1 excluded.
  Bounds: no release daemon/Postgres at scale (status proven at
  its `verify_chain` seam, not over the socket), caller-side
  replay/snapshot reads still grow with history, direct-disk
  operator verify/digest can still meet an in-flight append, no
  retention, numbers are this host only.
- [x] Seq-bounded incremental hot replays (2026-12-11, local
  disposable, synthetic audit only, disclosed pinned
  Hex/Rebar/deps staging then offline, no GitHub host): a
  process-local cursor over the same mailbox barrier (head
  sequence/hash added) — directory, head, per-file byte sizes,
  no format change, no seq-range index — reads only new bytes
  by pread, and only a tail that proves itself the chain's
  continuation to the log's own head (prefix listing, closed
  files size-exact, consecutive, linked, head-exact);
  truncation, missing/resized closed files, foreign or
  unparseable bytes, a cursor past the head, and every mismatch
  fall back to the full snapshot, an unprovable chain earns no
  cursor, and a restart's first replay is full. Cached derived
  values in the log for the global stop, trigger registry,
  snapshot anchors, and standing holds; the algedonic ladder
  owns its cursor and retains only its record types. Boot,
  status, operator verify/anchor/adoption, and digest never use
  a cursor; improvement/policy/audit-report/goldrush and the
  state-dependent gate fold stay whole-history. One loaded VM,
  ~597-byte entries through the real log: 250,249 spread, first
  full stop replay ~3.8 s, 10-entry stop tail ~5 ms, empty tail
  ~4.4 ms, 1,000-entry tail ~8 ms, full verify unchanged;
  25,000 one day, tail ~0.1 ms. Tests: 5 new, targeted 77/77,
  full core 1 doctest + 649 tests, 0 failures, 1 excluded.
  Bounds: a hot replay is a read, not a verification (an
  in-place same-size edit of already-read bytes is
  boot/status/operator detection only), the ladder's in-memory
  scans and the unchanged readers still grow with history, the
  trigger registry and retained types grow in memory with their
  own records, no release daemon at scale, no retention —
  retention stays an owner policy call, numbers are this host
  only.
- [x] Short disposable soak, stopped timer (2026-12-11, local,
  zero GitHub contact): production release in a disposable copy,
  loopback PostgreSQL 16.16, invented observe/default-off
  instance, 20 s interval, authenticated global stop (audit seq 1)
  landed 19.48 s before the first tick, then 75 timer
  `fleet_pass` records all `global_stop: true` over 25 min 05 s
  boot-to-last-tick (gaps 19.999-20.030 s, median 20.001 s,
  +0.102 s cumulative drift), plus 25 per-minute `audit_cycle`
  records and one belief snapshot; zero cycles/admissions/
  workers/feed records. Samples about every 2.5 min: status,
  verify 8/8 (both logs), and digest all clean every time,
  checkpoint current throughout, anchors prefix/exact clean;
  BEAM RSS 234,832 KiB at start, 221,160 KiB at end (steady
  samples 219,676-223,272 KiB, no monotonic growth), file
  descriptors 38 and threads 24 at every sample. Clean section-6
  shutdown, restart preserved the standing stop, one further
  stopped tick, verify 8/8, final shutdown. Bounds, plainly:
  about 25 minutes on one loaded VM with the timer stopped only —
  no unstopped cycle, GitHub, systemd, reboot, 14-day, leak, or
  retention claim; audit growth here was ~354 bytes per stopped
  pass plus ~374 bytes per minute of `audit_cycle` (whose
  per-minute full-chain verify was trivial at 103 entries and is
  unmeasured in a daemon at scale).
- [x] Disposable daemon at chain scale, priced (2026-12-11,
  local, zero GitHub contact; measurement only, no code fix):
  production release, loopback PostgreSQL 16.16, invented
  observe/default-off instance, 24 h fleet interval and a
  standing global stop already in a synthetic chain generated
  through the real `Audit.Log` (250,250 entries, 250 files,
  249 anchors, ~513 bytes/entry, 128.3 MB). Boot to control
  socket 10.7 s (restart 13.6 s); first status 27.7 s (restart
  22.5 s; first full stop replay plus full verify), idle status
  14.4-14.8 s, status during an audit cycle 24.1 s, verify 8/8
  27.2 s, daemon-down digest 7.2 s, clean shutdown/restart with
  the stop standing, chain/checkpoint/anchor clean throughout.
  **The standing cost is the finding, not a pass to size from
  blindly:** each `audit_cycle` (60 s after the previous one
  finishes, stop or not) decodes the whole chain twice around a
  full verify (`entries_between` period, `verify_chain`,
  `entries_between` all; isolated ~7.3 + ~8.5 + ~8.3 s here) and
  took 31.5-44.5 s in the daemon, holding the System 3 process
  (its 5 s health and 30 s compliance timers queue behind it);
  and the Goldrush engine's 5 s tick decodes the whole chain
  twice more for `denial_spike`, so at this size a tick outlasts
  its interval and ticks run back to back — proven in isolation
  (continuous JSON decoding, next tick already queued) and in
  the daemon (about 1.0 CPU core with no client and no audit
  cycle, about 1.4 during one, BEAM RSS swinging roughly
  0.35-3.3 GB, memory high-watermark alarms, FDs 38-40, threads
  24). Status and a synchronous stop append were slowed by CPU
  contention, never blocked (stop during a cycle 1.9 s including
  client startup, against 1.3 s idle). Bounds: one loaded,
  CPU-shared VM (4 vCPUs visible, 1.5 shared CPUs, 7.8 GiB),
  synthetic entries, tmpfs, stopped/24 h only, five audit
  cycles; no unstopped cycle, GitHub, systemd, reboot, 14-day,
  leak, or retention claim, and no sizing promise for another
  host.
- [x] Whole-history timers at scale (measured above, fixed
  2026-12-11, local kit only, zero GitHub contact, disclosed
  pinned Hex/Rebar/deps and Ubuntu-only PostgreSQL 16.16
  staging then offline): the Goldrush `denial_spike` tick
  retains every denial timestamp over the log's proven cursor
  tail (first/unprovable full, unpruned — windows are rule
  parameters and rules register at runtime — one barrier per
  tick, the range read's bounds exactly) and both Goldrush
  timers schedule after their work, so no tick queues behind
  itself; the System 3* cycle folds its period entries and
  whole-chain logged-algedonic count from the same cursor
  (a clock stepped backwards discards it for the full read)
  with its full `verify_chain` every cycle untouched. The
  on-demand audit report, boot, status, operator paths, and
  digest stay whole-chain; no format, cadence, alarm, or
  record change. Tests: 5 new (equivalence across tails,
  foreign-byte fallback, stepped-back clock, non-overlap),
  targeted 31/31, full core 1 doctest + 654 tests, 0
  failures, 1 excluded. Disposable proof rerun, 250,250
  entries / 250 files / 143.4 MB through the real log,
  standing stop, 24 h interval, same loaded CPU-shared VM:
  socket 12.3 s, first cycle 16.8 s (first full fold plus
  verify), clean 44.9 s no-client/no-cycle window 0.31 CPU-s
  = 0.007 cores (about 1.0 before), undisturbed cycle 9.4 s
  (the required full re-hash; 31.5-44.5 s before),
  idle-plus-cycle 0.19 cores averaged, idle RSS about 0.59 GB
  flat and 38 FDs, idle status 9.4 s, verify 8/8 19.9 s, stop
  append during a cycle 1.2 s with the chain verified after,
  clean shutdown. Bounds: first tick/cycle full (transient
  RSS about 1.9 GB here), the per-minute full verify and
  boot/status still grow with history, denial timestamps and
  unchanged readers grow with their records, the System 3
  process still holds its timers behind each verification,
  synthetic/tmpfs/stopped, one VM, the VM restarted after the
  clean shutdown so no restart leg was re-measured, no
  retention — retention stays a separate owner policy call.
- [ ] Spillover
  suites, depth-2 live, and deployed-kernel runs unproven. (The
  bundled ledger standalone gap closed 2026-12-11: 438/438 after
  disclosed pinned Hex staging; a standalone *offline first*
  `deps.get` still needs seeded caches.)
- [ ] Burned upstream kernel `.mcp.json` secret: filtered out of the
  packaged snapshot, but rotation/removal upstream is the owner's,
  before any upstream push or remote-pin claim. No value is in this
  kit or these docs.
- [ ] Any push/PR/merge/publish/hosting/spend.
