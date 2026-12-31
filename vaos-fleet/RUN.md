# RUN — build, start, verify, stop (fresh observe instance)

One operator sequence, matched to the packaged code. Read `SETUP.md`
first (owner taps, invariants) and `OBSERVE.md` before starting a window
— especially what polling does and does not do. There is no GitHub App,
hosting recipe, or cron file in this kit: intake is the fleet process's
own read-only GitHub polling, described exactly in `OBSERVE.md`.

All commands run from the kit root, in bash, unless shown otherwise.
Use an install path without spaces or quotes (the systemd recipe in
section 7 assumes `/opt/vaos-fleet`; if you intend a 14-day window,
putting the kit there from the start avoids rewriting absolute paths).

Shell state, plainly: recipes below are often run in a new shell —
a restore on a new host always is — so every fenced block either
sets each variable it reads or opens with a guard
(`: "${REL:?...}"`) naming where the carried value comes from. A
guard firing means stop and set that variable (and, for release
commands, clear and source the env file as section 4 first);
never delete the guard to get past it. Honestly: the guard aborts
a script or subshell outright, but an interactive shell only
refuses that one command, so lines already pasted after it still
run — they fail on the empty path in these recipes, and the one
block that mutates by working directory (restore modes) is
chained to its guard with `&&` so it cannot run in the wrong
place, but reading the guard's message is still your job. The guard checks named shell variables
only, not your working directory or the exported environment a
command needs but never names. `python3 tools/check_docs_shell.py`
lints every fenced block in these operator docs for exactly that
rule; its docstring states what a recipe lint cannot see.

Exit codes, likewise: a fenced recipe's exit code is its verdict.
Sequences run fail-closed (a `set -e` subshell, an `&&` chain, or
an explicit accumulator that runs every check and fails if any
did), a failure message is paired with `false` or a non-zero
`exit`, and a command expected to fail — a silent socket, a
refused fixture, a `grep` finding nothing — is judged in a
condition, never left as the block's last word. So success exits
0 and failure exits non-zero, for a script as for a reader. The
exceptions are declared in the block (`# docs-lint: exit last`:
exploratory commands whose exit code is the last command's only)
and said in the prose beside it. Alternatives are separate
blocks, not a menu to paste whole; a block holding a placeholder
(`YYYY-MM-DD`, `<the line you kept>`) is one command to
substitute into, and a subshell's `set -e` never touches your
interactive shell. Honestly: the lint checks these shapes, not
general shell semantics, and no exit code proves more than its
commands do — `daemon` exiting 0 still proves almost nothing
(section 5).

Maintainers can re-prove the recipes' exit-code logic between
rehearsals with `python3 tools/check_docs_exit_codes.py`
(`--list` runs nothing): it extracts every fenced block, runs the
registered key blocks verbatim against stubs in a disposable
directory with a closed PATH (shutdown and readiness outcomes,
guards, chains, accumulator, fixture, systemd verdicts, the stop
drill), and refuses every other block with its reason — apt,
Docker, Postgres backup/restore, placeholders, `run-once`, single
commands, the exploratory block. No daemon, database, network, or
GitHub is touched, and an unregistered or unsafe block fails
instead of running. Its docstring states the limits plainly:
stubs prove shell logic against scripted answers, never the real
commands, and it is not a sandbox for untrusted documents or a
substitute for a docs-alone rehearsal.

## Security first: distribution off, authenticated local control

Read this before starting anything. The daemon's only control road is
an **authenticated Unix-domain socket** (`bin/fleet-control`); Erlang
distribution is off by default and no RPC surface exists.

Why not distribution, even loopback-only? Loopback distribution is
possible (long name at 127.0.0.1 plus `ERL_EPMD_ADDRESS`/
`ERL_EPMD_PORT` and `inet_dist_use_interface` were proven locally
2026-12-10), but the Mix release script passes `--cookie` on the BEAM
command line, where local process listings can show it — and a
distribution cookie is **full RPC authority** over the node, not a
scoped control credential. So this kit does not use it:

- `fleet/rel/env.sh.eex` defaults `RELEASE_DISTRIBUTION=none`. epmd
  is not started, no distribution listener binds anything, and the
  release `rpc`/`remote`/`pid`/`stop` commands **do not work** in
  this mode — `bin/fleet-control` replaces them. An unset cookie
  becomes an ephemeral random one; the shipped `releases/COOKIE` is
  never used.
- Setting `RELEASE_DISTRIBUTION=sname` or `name` is refused unless
  `VAOS_FLEET_REMOTE_DISTRIBUTION=explicit-dangerous-opt-in` **and**
  you supply your own `RELEASE_COOKIE` of at least 32 characters.
  Even then the kit imposes no interface binding: firewalling epmd
  (TCP 4369) and the distribution port, and accepting that every
  local account that can read the BEAM command line holds full RPC,
  is entirely yours. Nothing in this document needs it.
- Control is one HMAC-SHA256-signed JSON line per Unix-socket
  connection (`status`, `stop`, `lift`, `run-once`, `shutdown`):
  secret from a 0600 file (never argv, never the socket, never the
  audit log), constant-time compare, ±60-second timestamp window,
  single-use nonces, socket mode 0600 in a directory that must not
  be group/other-writable. Production boot refuses a missing or
  invalid socket/secret pair — a daemon that cannot be verified or
  stopped must not boot. The old unauthenticated `FLEET_CONTROL`
  boot road is removed; setting it refuses boot.
- Authority, honestly: this scopes control to whoever can read the
  secret file. It does not scope out the host's root, the fleet's
  own OS user, or anyone with write access to the state filesystem
  (they can replace the secret or edit the audit log; the hash chain
  makes edits detectable, not impossible). Keep the kit and state
  owned by the fleet user. A global stop is checked before every
  pass and at admission; a pass already in flight is not instantly
  cancelled.

Postgres in the recipes below is loopback; control is a local socket;
the only outbound network in observe is read-only GitHub polling.

**GoldRush widening (in the tree, shadow in observe).** The widening
ledger (`Cybernetic.Goldrush.Widening`) starts with the fleet: it loads
its durable kill/rollback state and re-asserts any standing kill fence
before children can self-amend. Production boot therefore requires
`VAOS_FLEET_GOLDRUSH_WIDENING_STATE_PATH` naming an absolute durable
file (keep its directory 0700; the file is written 0600) — an existing
instance upgrading to this kit must set it before starting, or boot
refuses plainly. `VAOS_FLEET_GOLDRUSH_WIDENING_OWNER_TOKEN_FILE` may
name a 0600-class file holding the owner resume token; unset, resume
stays refused fail-closed (a kill can stand but not be lifted).
Widening dispatch respects observe: an `:active` GoldRush rule match
widens a child's envelope only when admission **and** the trust loop
are both enabled (the producing contract); in observe it records
`:would_widen` / `:would_refuse` audit evidence only and changes no
envelope. Hard bans, the parent-set cohesion ceiling, kill/rollback to
the founding envelope, and durable audit intent apply on the producing
path. Boundary: a legacy `spawn_child/2` child without a node Config
has no belief namespace, so a widened envelope does not persist across
restart (fails safe to founding); production fleet children always
carry a Config.

**Sandbox checks (owner-beta Podman fence; customer mode refused).**
`Cybernetic.Sandbox` is the single named-check API; the default adapter
fails closed (`:sandbox_unavailable`) and nothing runs checks in
observe unless an operator explicitly configures an adapter. The
shipped Podman adapter (`Cybernetic.Sandbox.Podman`) is an owner-beta
fence only — hardened rootless Podman shares the host kernel and is
**not** the customer boundary: `:customer` mode refuses
`:customer_mode_requires_microvm` until a microVM adapter exists, and a
missing `:mode` refuses. It was host-proven on Z690 / Podman 4.9.3
rootless (completed run plus attack-shape refusals; receipts carry
`host_proof: :owner_beta_fence_proven_z690_podman_4_9_3`, scoped to
that host/version). A receipt (`{:ok, _}`) means the check provably
ran and exited 0 (post-start inspect state bound to the client exit
status); a non-zero workload exit, a container that never started,
and an unproven run all return `{:error, {reason, details}}` with no
`host_proof` — never treat them as completed checks. The kit ships its own pinned seccomp allowlist at
`fleet/priv/sandbox/seccomp.json` (3 entries / 212 names, default
ENOSYS; `clone` namespace flags and non-FIFO `mknodat` refused by
arg filter; adopted 2026-12-12, Jay-ruled owner-beta scope +
seccomp adoption 2026-12-15, host-proven Z690) and the
snapshot helper at `fleet/priv/sandbox/snapshot_helper.py`; both need
the trusted install layout in the adapter moduledoc (root/euid-owned,
non-group/other-writable ancestors — a group-writable checkout refuses)
before any check can run. Residual, stated: no exact tmpfs inode
ceiling (Podman 4.9.3 rejects `nr_inodes`; size cap + memory cgroup +
pids limit substitute, assuming cgroup v2 kernel-memory accounting).

## Prerequisites (tested versions, not promises)

Full table (proven vs declared vs proof-host only), install-route
honesty, and the checksum gap: **`TOOLCHAIN.md`**. Check your host
before building — it installs and downloads nothing:

```sh
python3 tools/check_toolchain.py        # --all, --strict: TOOLCHAIN.md
```

- Linux x86_64. Tested locally on Ubuntu 24.04; other OSes untested.
- **Erlang/OTP 27.3.4 + Elixir 1.18.4** (the tested pair; `fleet/mix.exs`
  requires Elixir `~> 1.18`). Exact sources: OTP from the official
  Erlang downloads (erlang.org/downloads — prebuilt or source for
  27.3.4), Elixir from elixir-lang.org/install.html / the Elixir
  GitHub releases (v1.18.4, OTP-27 build), or asdf/mise with the
  erlang and elixir plugins pinned to those versions (check
  `asdf list all elixir 1.18` for the exact `1.18.4-otp-27`-style
  string your plugin offers). Versions are pinned in
  `TOOLCHAIN.md` with a checker; no `.tool-versions` ships (the
  plugin string is unverified here) and no toolchain checksums —
  verify downloads against the publishers' own
  checksums/signatures; none were verified for this document.
  No toolchain install route was rehearsed; the proofs used
  preinstalled/extracted tools (`TOOLCHAIN.md`).
  Distro packages are often older. `elixir --version` shows only the
  OTP major; check the OTP patch level with:

  ```sh
  erl -noshell -eval '{ok,V}=file:read_file(filename:join([code:root_dir(),"releases",erlang:system_info(otp_release),"OTP_VERSION"])), io:format("~s",[V]), halt().'
  ```
- A **C toolchain** (`cc`, `make`) — **required**. The kit ships
  `config :exqlite, force_build: true` (`fleet/config/config.exs`), so
  the ledger's SQLite NIF always compiles from the locked Hex source.
- **Python 3** (stdlib only; tested 3.12.3) for config/installer tools.
- **PostgreSQL 16** (tested 16.16). Required for every full boot, even
  default-off. No extensions, no special role.
- Network for the **first** build only: Hex/Rebar installers + locked Hex
  deps (`fleet/mix.lock`; deps are lockfile-pinned, **not vendored**, so
  there is no fully offline first build without pre-seeded Hex/Mix
  caches). The Hex and Rebar installers themselves are **unpinned**
  (`mix local.hex` / `mix local.rebar` fetch current versions; the
  proofs ran Hex 2.8.0 / Rebar3 3.28.0 — `TOOLCHAIN.md`). One fetch
  this kit deliberately removes: `exqlite` 0.44.0 (transitive, via the
  ledger) would by default have its `cc_precompiler` download a
  precompiled NIF from a **GitHub release** at compile time; the
  shipped `force_build: true` above makes it build locally with
  `cc`/`make` instead, in every environment, so a normal fleet build
  makes no GitHub fetch. Removing that line re-introduces the GitHub
  download (and breaks offline builds). After the first Hex fetch,
  `HEX_OFFLINE=1` builds offline.
- Go is **not** needed for the fleet. Only the optional components use it
  (kernel `go 1.25.0`, webhook endpoint `go 1.23`, per their `go.mod`).
- A UTF-8 locale: Elixir warns and may mangle paths otherwise.
  `export LANG=C.UTF-8` if `locale` shows no UTF-8.
- Resources and ports: no measured minimum ships. One clean build's
  `fleet/_build` was about 103 MB, on top of deps, toolchain, and
  Postgres; leave several GB of disk and ordinary build RAM headroom
  rather than sizing to that figure. TCP 5432 (Postgres) must be free
  or accounted for — check `ss -ltn 'sport = :5432'`. No epmd or
  distribution port is used by default. The control socket path must
  be at most 100 bytes (a Unix-socket limit), which an ordinary
  install path satisfies.
- No model/LLM key is needed for observe. No provider is live-tested in
  this kit (see `OBSERVE.md`).

## 1. Config, state, generated env

```sh
cp config/vaos-fleet.example.json vaos-fleet.json
```

Edit **all** of these, not only the owner and repos. The unedited
example **fails** validation, env generation, and the installer, and
production boot refuses the same values hand-set in env. The exact
placeholder set (case-insensitive, no substring rule — a real owner
with a repo literally named `example-repo` is fine): logins
`example-owner`, `your-login`, `owner-login` (including as a repo's
owner segment, so `example-owner/anything` fails), model
`example-provider` / `example-model`, and, for the default-off
admission env, reserved `example.com` / `.net` / `.org` kernel hosts.

- `owner.github_login` — your GitHub login.
- `originators` — exactly `["<that same login>"]`.
- `repos[].full_name` — each `owner/repo`; keep `producing: false`
  and every category `observe` or `off`.
- `rules[].repo_scope` — every rule's scope must list only configured
  repos (the example has two rules, both pointing at the example
  repo; update both).
- `budgets`, `digest`, `model`, `observe.window_days` — install
  record only, with no runtime reader in this kit (`config/SCHEMA.md`).
  The model placeholders must be replaced like the rest — record your
  intended provider/model, or `none` / `none` if none is chosen
  (observe needs none) — but do not mistake any of this block for
  wired ceilings, a digest schedule or sender, or a tested model.

```sh
(
  set -e
  python3 config/validate_config.py vaos-fleet.json   # must print VALID
  python3 installer/install.py vaos-fleet.json        # dry run, contacts nothing
  python3 installer/install.py vaos-fleet.json --apply
  python3 config/generate_env.py vaos-fleet.json > vaos-fleet.env
  chmod 600 vaos-fleet.env
)
```

- The installer's `state/{audit,evidence,digest,control}` is
  **relative to `--root`, default the current directory**. `--apply`
  is idempotent (existing directories are kept), makes `state/` and
  every state subdirectory exactly mode 0700 (setgid cleared too —
  creation under a setgid parent otherwise leaves 2770), and generates `state/control/control.secret` (0600,
  random, never printed) only when absent — never overwritten; a dry
  run writes nothing. It contacts nothing and enables nothing; it
  refuses a fresh config containing `auto` or enabled flags.
- `state/audit` is the directory you will name, as an **absolute** path,
  in `VAOS_FLEET_AUDIT_LOG_DIR` below. `state/evidence` is
  scaffolding only in observe; `state/digest`,
  named absolute in `VAOS_FLEET_DIGEST_DIR` below, is where the manual
  `bin/digest` command writes (`OBSERVE.md`) — nothing writes it on a
  schedule.
- `generate_env.py` is the primary JSON→env path: secret-free,
  observe-only, and it refuses `auto`, enabled flags, and
  `producing: true` (why: `OBSERVE.md`). Grammar reference and what is
  not carried: `config/SCHEMA.md`, "JSON config vs runtime env".
- **Poll interval.** `SDLC_FLEET_INTERVAL_MS` is milliseconds between
  timer passes. The generator writes `3600000` (1 hour) by default;
  the runtime's own default, if the line is absent, is `60000` (60 s).
  To choose another interval at generation time, pass it explicitly,
  e.g. `python3 config/generate_env.py vaos-fleet.json
  --interval-ms 86400000` (24 hours). The generator accepts only a
  positive integer (no other minimum or maximum is enforced). To
  change it later, edit the `SDLC_FLEET_INTERVAL_MS=` line in your
  finished env file to a positive integer — do **not** regenerate the
  env over it, which would drop the database/audit/control lines you
  added in section 4; a hand-edited value is not re-validated, and a
  non-integer refuses boot. The interval is read once at boot, so a
  change takes effect only after a restart (section 6); there is no
  live reload. The first timer pass runs one full interval after boot
  (never at boot), then repeats on that cadence; an empty fleet arms
  no timer. `run-once` is independent of the interval. Observe
  guidance: keep the generated hour or go longer — every pass polls
  GitHub per repo (`OBSERVE.md`), so a short interval spends rate
  limit for no observe benefit.

## 2. Build the release

```sh
(
  set -e
  cd fleet
  mix local.hex --force
  mix local.rebar --force
  mix deps.get
  MIX_ENV=prod mix release
)
```

The subshell leaves your shell at the kit root, built or failed.

Release path: **`fleet/_build/prod/rel/cybernetic`**, binaries
`bin/cybernetic`, `bin/migrate`, `bin/digest`, and `bin/fleet-control`. Expect compile warnings (21 on the
2026-12-10 clean prod build, pre-existing plus dependency warnings, zero
undefined functions); warnings are not failure, a non-zero exit is.

Release commands (Mix release script): `start` runs in the
**foreground**, `daemon` detaches with logs under the release's
`tmp/log/` (section 5), `eval` runs a fresh non-booted system (that is
how `bin/migrate`, `bin/digest`, and the `bin/fleet-control` client
work). `pid`/`rpc`/`remote`/`stop` are distribution commands and do
not work in the default `RELEASE_DISTRIBUTION=none` mode.

## 3. Postgres (pick one)

The database must exist before `bin/migrate`; the fleet never creates it.
Use a long random **letters-and-digits** password from your secret
store (the recipes below keep it out of shell history and process
arguments, and plain alphanumeric avoids quoting differences between
shell, Docker env-files, and systemd). Placeholders are not
credentials, and shell history is not a secret store.

Local install (Ubuntu 24.04; **unrehearsed as written** — the local
proofs ran PostgreSQL 16.16 binaries extracted into a disposable
directory on loopback, never an apt system cluster or a container;
`TOOLCHAIN.md`, `FINALIZATION.md`):

```sh
(
  set -e
  sudo apt-get update
  sudo apt-get install -y postgresql-16
  pg_lsclusters        # note the cluster's Port and Status
  pg_isready -h 127.0.0.1 -p 5432 || sudo pg_ctlcluster 16 main start
  for i in $(seq 1 30); do pg_isready -h 127.0.0.1 -p 5432 && break; sleep 1; done
  pg_isready -h 127.0.0.1 -p 5432    # must print "accepting connections"
  sudo -u postgres createuser --login --pwprompt vaos_fleet
  sudo -u postgres createdb --owner=vaos_fleet vaos_fleet
)
```

Notes: a fresh package install may leave the cluster stopped (that is
why the start/readiness steps are explicit); if `pg_lsclusters` shows
a port other than 5432 — something already held 5432 — use that port
everywhere below, including `PGPORT`. `--pwprompt` prompts for the
password instead of taking it as an argument. Re-running
`createuser`/`createdb` when they already exist errors, and the
fail-closed subshell stops there; that is expected on a re-run,
not a reason to drop anything — run the remaining line by hand
only if it is still needed.

Container (normal Docker/Podman host; see `FINALIZATION.md` for the
tested scope — this variant was not the one rehearsed):

```sh
(
  set -e
  umask 077
  read -rsp 'Postgres password: ' VAOS_PG_PW; echo
  [ -n "$VAOS_PG_PW" ]
  printf 'POSTGRES_USER=vaos_fleet\nPOSTGRES_DB=vaos_fleet\nPOSTGRES_PASSWORD=%s\n' "$VAOS_PG_PW" > vaos-fleet-pg.env
  unset VAOS_PG_PW
  docker run -d --name vaos-fleet-pg --env-file vaos-fleet-pg.env \
    -p 127.0.0.1:5432:5432 \
    -v vaos-fleet-pg:/var/lib/postgresql/data postgres:16.16
  for i in $(seq 1 60); do docker exec vaos-fleet-pg pg_isready -U vaos_fleet -d vaos_fleet && break; sleep 1; done
  docker exec vaos-fleet-pg pg_isready -U vaos_fleet -d vaos_fleet
)
```

`postgres:16.16` pins the tested minor; if your registry does not
carry that tag, stop and pick a 16.x deliberately rather than
floating. The container publishes Postgres on loopback only.
`vaos-fleet-pg.env` holds the password: keep it 0600.

## 4. Finish the env file, and clear ambient environment

Append the non-secret lines (absolute audit path — production boot
refuses a missing or relative one):

```sh
(
  set -e
  cat >> vaos-fleet.env <<'EOF'
PGUSER=vaos_fleet
PGHOST=127.0.0.1
PGPORT=5432
PGDATABASE=vaos_fleet
EOF
  printf "VAOS_FLEET_AUDIT_LOG_DIR='%s/state/audit'\n" "$PWD" >> vaos-fleet.env
  printf "VAOS_FLEET_DIGEST_DIR='%s/state/digest'\n" "$PWD" >> vaos-fleet.env
  printf "VAOS_FLEET_CONTROL_SOCKET='%s/state/control/fleet.sock'\n" "$PWD" >> vaos-fleet.env
  printf "VAOS_FLEET_CONTROL_SECRET_FILE='%s/state/control/control.secret'\n" "$PWD" >> vaos-fleet.env
)
```

The generator cannot know your absolute root, so the control lines
are appended here exactly like the audit dir. They name paths only —
the secret value lives solely in the 0600 file the installer
generated. Production boot requires both: absolute socket path (at
most 100 bytes, parent not group/other-writable) and an absolute
regular secret file with no group/other permission bits and at least
32 bytes. To make a secret file by hand instead:
`(umask 077; openssl rand -hex 32 > state/control/control.secret)`.

`VAOS_FLEET_DIGEST_DIR` is required only when `bin/digest` runs (it
must be absolute then, and the command fails plainly otherwise); the
daemon writes no digest and boot never requires it.

Then add the password by prompt, not by typing it into a command
(same password as section 3). This block is the whole no-token
path — it prompts for nothing else:

```sh
(
  set -e
  read -rsp 'Postgres password: ' VAOS_PG_PW; echo
  [ -n "$VAOS_PG_PW" ]
  printf "PGPASSWORD='%s'\n" "$VAOS_PG_PW" >> vaos-fleet.env
  unset VAOS_PG_PW
  chmod 600 vaos-fleet.env
)
```

**Only if** you are using a GitHub token (private repos, or rate
limit), add it the same way, as its own block. A token is never
required — public repos poll without one — so with no token,
skip this block entirely: no prompt, and no `GITHUB_TOKEN` line
at all. Never write an empty line in its place (the block refuses
an empty answer; the feed treats only an *absent* token as
unauthenticated, so `GITHUB_TOKEN=''` hand-edited in would send
an empty credential):

```sh
(
  set -e
  read -rsp 'GitHub read-only token: ' VAOS_GH_TOKEN; echo
  [ -n "$VAOS_GH_TOKEN" ]
  printf "GITHUB_TOKEN='%s'\n" "$VAOS_GH_TOKEN" >> vaos-fleet.env
  unset VAOS_GH_TOKEN
  chmod 600 vaos-fleet.env
)
```

The feed only issues GitHub `GET`s, so a **read-only** token scoped to the
configured repos (Issues and Pull requests read, plus Metadata) is
enough; never give it write scope. Public repos poll without a token.
Alternative to the `PG*` lines: one `DATABASE_URL=ecto://...` line in
the 0600 file (URL-encode the password if needed; do not type it into
shell history). `POOL_SIZE` defaults to 10; `DATABASE_SSL=true` is
honoured only on the `DATABASE_URL` branch and is untested in this kit.

Sourcing the env file does **not** clear variables your shell already
inherited — an ambient `AMQP_URL`, `DATABASE_URL`, LLM key, or
`EMBEDDINGS_PROVIDER` would silently change the boot. In **every**
shell that runs release commands, unset first, then source:

```sh
unset SDLC_FLEET_OWNER SDLC_FLEET_REPOS SDLC_FLEET_ACCEPT_MODES \
  SDLC_FLEET_INTERVAL_MS SDLC_FLEET_PRODUCING_REPOS \
  SDLC_FLEET_TOOL_ACQUISITION_REPOS SDLC_FLEET_WORKFLOW_REPO \
  SDLC_FLEET_CHECKOUT_DIR SDLC_FLEET_EVIDENCE_DIR SDLC_NODE_BUS \
  FLEET_TRIGGER_EVENT FLEET_TRIGGER_JSON FLEET_CONTROL \
  VAOS_FLEET_ADMISSION_ENABLED VAOS_FLEET_TRUST_LOOP_ENABLED \
  VAOS_FLEET_AUDIT_LOG_DIR VAOS_FLEET_DIGEST_DIR \
  VAOS_FLEET_CONTROL_SOCKET VAOS_FLEET_CONTROL_SECRET_FILE \
  VAOS_FLEET_REMOTE_DISTRIBUTION \
  VAOS_FLEET_DB_READINESS_TIMEOUT_MS \
  VAOS_FLEET_MIGRATE_TIMEOUT_MS VAOS_KERNEL_BASE_URL VAOS_API_SECRET \
  VAOS_FLEET_LEDGER_STORE_PATH VAOS_FLEET_OWNER VAOS_FLEET_AGENT_ID \
  AMQP_URL AMQP_EXCHANGE CYBERNETIC_HMAC_SECRET CYB_BLOOM_FILE \
  DATABASE_URL DATABASE_SSL POOL_SIZE PGUSER PGPASSWORD PGHOST \
  PGPORT PGDATABASE GITHUB_TOKEN EMBEDDINGS_PROVIDER EMBEDDINGS_MODEL \
  EMBEDDINGS_DIMENSIONS EMBEDDINGS_API_KEY EMBEDDINGS_BASE_URL \
  EMBEDDINGS_PATH OLLAMA_ENDPOINT ANTHROPIC_API_KEY ANTHROPIC_BASE_URL \
  ANTHROPIC_MODEL OPENAI_API_KEY OPENAI_BASE_URL OPENAI_MODEL \
  TOGETHER_API_KEY LLM_STACK OPENCODE_COMMAND \
  OTEL_EXPORTER_OTLP_ENDPOINT OTEL_EXPORTER_OTLP_HEADERS \
  OTEL_EXPORTER_OTLP_PROTOCOL SECRET_KEY_BASE \
  RELEASE_NODE RELEASE_COOKIE RELEASE_DISTRIBUTION RELEASE_TMP \
  RELEASE_VM_ARGS RELEASE_REMOTE_VM_ARGS ELIXIR_ERL_OPTIONS \
  ERL_AFLAGS ERL_FLAGS &&
if set -a; . ./vaos-fleet.env; then
  set +a
  REL=fleet/_build/prod/rel/cybernetic
else
  set +a
  echo "FAILED to source ./vaos-fleet.env — REL not set" >&2; false
fi
```

A failed source ends the block non-zero with `$REL` unset, so a
later guard fires instead of a half-cleared shell booting
something; honestly, sourcing judges the file's last command, so
a malformed line above a valid last line can still pass — the
section-5 status and verify are the check on what actually
loaded. That list is the do-not-set list for a fresh observe instance, plus
the variables the env file itself supplies. In particular never set
`SDLC_FLEET_PRODUCING_REPOS` (see `OBSERVE.md`), admission/trust
flags, `AMQP_URL`, a paid `EMBEDDINGS_PROVIDER` (probed every cycle),
or any LLM key. Optional, with defaults:
`VAOS_FLEET_DB_READINESS_TIMEOUT_MS` (30000, 100..300000),
`VAOS_FLEET_MIGRATE_TIMEOUT_MS` (120000),
`OTEL_EXPORTER_OTLP_ENDPOINT` (unset = no trace export).
`CYBERNETIC_HMAC_SECRET` is required only when `AMQP_URL` is set; no
JWT/`SECRET_KEY_BASE` is required.

Never set `RELEASE_DISTRIBUTION`, `RELEASE_COOKIE`, or
`VAOS_FLEET_REMOTE_DISTRIBUTION` for a fresh instance: distribution
defaults to none in the release itself, and the dangerous opt-in is
described in the security section only so its refusal is legible.

## 5. Migrate, start, wait for readiness, verify

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/migrate &&
  $REL/bin/cybernetic daemon
# migrate expected: migrated Cybernetic.Repo: [20251217000015]  ( [] if already applied )
# a failed migration starts no daemon, and the block exits non-zero
```

**`daemon` exit 0 proves almost nothing.** It detaches immediately
and returns 0 even if the application then crashes on boot (observed
2026-12-10: a missing audit dir still exited 0). Readiness is the
authenticated control socket answering — it starts last in the tree,
so an answer means the whole tree, audit log included, is up:

```sh
# docs-lint: exit verdict
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
status=""
for i in $(seq 1 60); do
  if status=$($REL/bin/fleet-control status 2>/dev/null); then break; fi
  status=""; sleep 1
done
if [ -n "$status" ]; then echo "$status"; else
  echo "NOT READY — read the daemon log:" >&2
  tail -n 100 "$REL/tmp/log/erlang.log.1"
  false
fi
```

The block's exit code is the readiness verdict: 0 only when the
socket answered, non-zero on `NOT READY` even though the log
`tail` succeeded (and non-zero if there is no log to tail).

Logs: daemon mode writes `$REL/tmp/log/erlang.log.1` (run_erl rotates
numbered logs there) **and `$REL/tmp/log/run_erl.log`**, where run_erl
records the full BEAM command line, `-setcookie` included. In the
default `RELEASE_DISTRIBUTION=none` mode with no cookie supplied
that value is ephemeral, generated per start, and authorizes
nothing — distribution is off — but it still looks like a credential
in a support bundle, and if you supplied a cookie anyway (or took
the dangerous distribution opt-in) it **is** that real cookie on
disk. Treat `run_erl.log` as sensitive and never share it
unredacted. The kit does its part: a daemon start runs under
`umask 077` (`rel/env.sh.eex`), so `run_erl.log`, the
`erlang.log.*` rotation, and other files the daemon creates by
default are owner-only, and a log directory or known log files left wider by an
earlier version are tightened (exactly 0700/0600, setgid included —
numeric `chmod 700` would preserve a directory's setgid bit) or the
start refuses. An audit or digest directory the code itself creates
is likewise exactly 0700; one that already exists is yours and is
not re-moded or refused.
Foreground `start` and the `fleet-control`/`migrate`/`digest`
wrappers keep your umask — they write no `run_erl.log` — so under
systemd the journal is the only log. A boot crash also leaves
`erl_crash.dump` in the working directory. The expected warning about a missing
Anthropic API key in observe appears in that log, not on your
terminal. If the wait times out, the log names the failure (corrupt
audit chain, down or unmigrated database, missing/relative audit
dir, missing or invalid control socket/secret, a live socket held
by another daemon); fix
that cause — do not retry with wider permissions, a write-scoped
token, or an enabling flag.

There is no HTTP health endpoint. The `status` JSON above is the
verification. Expected shape for a fresh instance: `"ok": true`, a
numeric `"pid"`, `"distribution_alive": false`, your nodes listed
(`"node_id": "sdlc/<repo-name>"`, `"live": false` until the first pass
spawns them), `"interval_ms": 3600000` (or the interval you set, section 1), `"repo_running": true`,
`admission_enabled`/`trust_loop_enabled`/`github_mcp_enabled`/
`amqp_enabled` all `false`, intake showing your owner, observe/off
`accept_modes` and `"producing_repos": []`, `"stopped": false`, and
`"audit_chain": {"ok": true, ...}`. Anything enabled, producing, or
`auto` means shut down and fix the env — do not proceed. Fields are
whitelisted: no config dump, no secret, ever. During a synchronous
`run-once` pass the fleet field may read `"busy_or_unavailable"`.

Then run the operator checks — the assertions above as a command,
not eyeballs on JSON:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
vaos_rc=0
$REL/bin/fleet-control verify --log "$REL/tmp/log/erlang.log.1" --log "$REL/tmp/log/run_erl.log" || vaos_rc=1
$REL/bin/fleet-control verify-chain || vaos_rc=1   # audit chain alone, daemon up or down
[ "$vaos_rc" -eq 0 ]
```

Both checks always run, so a failure shows everything wrong at
once; the block exits non-zero if either failed — a passing
chain never masks a failing `verify`.

`verify` prints one `PASS`/`FAIL` line per check and exits non-zero
if any fails; nothing is skipped silently. It checks: authenticated
status answers; default-off/observe interpretation (distribution
off, admission/trust/MCP/AMQP off, producing `[]`, every category
observe/off — an enabled or `auto` instance fails by design);
audit hash chain re-verified from the JSONL on disk together with
its head checkpoint (below; the same comparison the boot gate
runs, no RPC); the daemon pid owns no
listening TCP socket (`/proc`); no epmd process or TCP 4369 listener
(another Erlang system on the host trips this one — reported, not
hidden; the pid-attributed TCP check is the attributing one);
control socket mode 0600 in a parent that is not group/other-writable;
secret file regular with no group/other bits (value never shown);
and the control secret's bytes absent from the audit dir, digest
dir, and every `--log` file (a hit names the file only — rotate the
secret, section 6). `--log` is repeatable and at least one is
required; a relative `--log` path resolves in the directory you
invoke `fleet-control` from, so the relative `$REL` above works
as written. Under systemd, export the journal first
(`journalctl -u vaos-fleet > /tmp/vaos-fleet.log`, then name that
file, and delete the export after). Run it as the fleet user or root
(`/proc/<pid>/fd` and the 0600 secret demand it), when the daemon is
idle. Bounds, plainly: sockets at check time only, and only the logs
you name. The `--log` check looks for the **control secret's** bytes
only: naming `run_erl.log` above proves the control secret never
reached it, but the release cookie on its command line (above) is a
different value the check neither knows nor flags — a PASS does not
make that file safe to share. `verify-chain` needs only `VAOS_FLEET_AUDIT_LOG_DIR` and
exits 0/1 with files/entries/anchors plus checkpoint state and
sequences, or the reason and sequence (raw lines and hashes never
echoed). It never writes: a checkpoint behind the audit (the crash
window below) passes as `checkpoint=behind`, and the next boot
advances it.

**Production boot enforces the same chain check.** Before any
child starts — no database pool, fleet, audit log, or control
socket — the daemon re-verifies the audit JSONL with the code
behind `verify-chain` and refuses to boot on any defect it
detects: a hash mismatch, a truncated or non-JSON line, a
malformed entry, a sequence gap, a `prev_hash` break within or
across files, an anchor root/count mismatch, an unreadable file,
or an unanchored past day. A missing directory, an empty
directory, an empty current-day file, and a valid chain boot
normally. The one exemption is downtime across midnight: the
newest non-empty past-day file left unanchored is exactly what
boot recovery closes with its anchor, so it boots (strict
`verify-chain` still reports `:missing_daily_anchor` while the
daemon is down — that single report, with nothing else wrong, is
not corruption). In `daemon` mode the refusal is in
`tmp/log/erlang.log.1` (reason, sequence, and file name only,
never audit content), the readiness wait times out, and no socket
answers. **There is no disable flag.** Recovery is restoring the
audit state from backup (section 8), or moving the corrupt state
aside and starting fresh as a whole state/database decision —
history and any standing global stop are lost that way, so
re-issue a stop immediately if you need one. Never edit audit
entries to make them pass. The gate is daemon boot only:
`verify-chain` stays the daemon-down diagnosis path, `bin/migrate`
touches only the database, and `bin/digest` is a read-only
projection that never re-verifies — a digest written over a
corrupt chain is forensic output, not a trusted record. Cost,
plainly: boot re-reads and re-hashes the whole chain, so boot
time grows with audit history.

**The head checkpoint closes clean truncation and rewrite.**
Every audit append, after the line itself is fsynced, atomically
replaces `state/audit.head-checkpoint.json` — a sibling of the
audit directory, never inside it; in general
`<VAOS_FLEET_AUDIT_LOG_DIR>.head-checkpoint.json` — holding only
`{"version": 1, "seq": n, "head_hash": "..."}` at mode 0600 (keep
`state/` 0700; the installer now sets it). Boot and `verify-chain`
require the checkpoint to be a verified prefix of the chain, in
the same single verification pass. Audit *ahead* of the checkpoint
is the crash window between the audit fsync and the checkpoint
rename: boot advances the checkpoint and proceeds. Audit *behind*
it (a cleanly deleted tail, or an empty/deleted audit directory),
a same-sequence different hash, a checkpoint that is not a prefix
(a wholesale internally-consistent rewrite), a deleted start of
chain, and a missing, corrupt, non-regular, unreadable, or
group/other-writable checkpoint beside a non-empty chain all
refuse production boot, with no disable flag. Never edit the
checkpoint by hand: restore audit and checkpoint together from
the same backup (section 8), or move the corrupt state aside and
start fresh with the warnings above. Bounds, plainly: two fsyncs
per append; directory fsync is unavailable from Erlang's stdlib,
so a power loss can lose a rename (the previous checkpoint stays
a recoverable prefix); a same-host attacker who can write both
the audit directory and the checkpoint can rewrite both — this
detects truncation, rewrite, accident, and restore mismatch, it
is not tamper-proof against full host compromise; omitted records
and files not named `audit-YYYY-MM-DD.jsonl` stay invisible.

**Disk full, measured 2026-12-11 on a disposable 256 KiB tmpfs.**
If the audit line lands and the checkpoint cannot, the log process
crashes plainly, the old checkpoint stays a verified prefix, and
the next boot after space is freed advances it — no restore
needed. A failed belief snapshot likewise leaves the previous
snapshot byte-identical and reports its error. But an append the
disk cuts mid-line leaves a torn last line: boot then refuses
`:invalid_json` even after space is freed, exactly like any other
truncated line, and recovery is the backup pair in section 8 (or
starting fresh with the warnings above), never trimming the line
by hand. Keep headroom on the state volume and backups current;
there is no automatic torn-tail repair. Boot re-hash scale, same
drills, one loaded VM, ~487-byte synthetic entries at 1,000 a day:
about 0.3 s at 10,000 entries, 3.4 s at 100,000, 8.5–8.8 s at
250,000 — your host and entry sizes will differ. (A single very
busy day then cost far more per entry — quadratic list appends;
fixed the same day, below.)

**Whole-chain reads, same day.** `status`'s chain check and the
in-daemon whole-chain reads no longer run inside the audit log
process: the log answers one short barrier naming each audit
file's byte size, and the caller reads exactly those prefixes, so
the result is the chain as of the barrier and appends never wait
on a read (measured on one loaded VM: a synchronous append
landed in ~2 ms during an 8.6 s verification of 250,249 synthetic
entries, which previously timed status out at a 5 s call default
and left the log busy finishing). The read still costs the caller
what history costs — status and a pass that replays the chain get
slower as the audit grows, the control client waits up to 180 s
for status, and no retention or rotation of old audit years
ships. A busy day is no longer quadratic: 25,000 entries in one
file verified in ~0.37 s median against ~5.4 s before, same host.
Synchronous records (stop, lift, snapshot anchor) wait up to 60 s
behind queued appends — a stop behind 300 queued casts on that
VM's btrfs took ~9.4 s and landed confirmed, where the old 5 s
default timed out although the entry landed. A timeout beyond
that is reported as `audit_timeout_may_have_landed`, never as a
refused stop: the entry stays queued and ordinarily lands, so
check `status` before retrying, and a retry may record a second
stop or lift entry.

**Hot replays are incremental, same day.** The global stop, the
trigger registry, the belief-snapshot anchors, standing holds,
and the algedonic ladder no longer re-decode the whole chain
each pass: a process-local cursor (head sequence and hash, each
file's byte size at the last barrier) lets the caller read only
the new bytes, and only when that tail proves itself the chain's
continuation up to the log's own head — truncation, a missing
or resized closed file, foreign or unparseable bytes, or a
sequence/link mismatch falls back to the full read, and the
first replay after a restart is full. Measured on one loaded
VM, 250,249 synthetic entries: a stop check after ten new
entries took ~5 ms against a ~3.8 s first full replay, a
1,000-entry tail ~8 ms, and full verification was unchanged.
Bounds: a hot replay is a read, not a verification, exactly as
before — an in-place same-size edit of already-read bytes is
seen by boot, `status`, and `verify-chain`, which never use a
cursor, not by the incremental path; other whole-history
readers (improvement scores, policy, the on-demand audit
report, the cycle's gate fold) and the ladder's in-memory scans over its
retained record types still grow with history; boot and status
still cost what history costs, and no retention ships.

**Daemon at scale, and the timers fixed, 2026-12-11 — read
before sizing a long-history host.** A disposable production
release over a synthetic 250,250-entry, 250-file chain
(standing stop, 24 h fleet interval, one loaded CPU-shared
VM: 4 vCPUs visible, 1.5 shared CPUs) first priced a defect:
the System 3* `audit_cycle` decoded the whole chain twice
around a full verification (31.5-44.5 s), and the Goldrush
engine's 5 s `denial_spike` tick decoded it twice more and
ran back to back — about one CPU core with no client, BEAM
resident memory swinging roughly 0.35-3.3 GB. Both timers
now fold from the cursor above (Goldrush retains denial
timestamps, one barrier per tick, timers scheduled after
their work; the cycle retains its period and the
logged-algedonic total), and the cycle's full `verify_chain`
stays every cycle, untouched. Rerun there (143 MB chain):
socket in 12.3 s, idle `status` 9.4 s, verify 8/8 19.9 s,
the undisturbed cycle 9.4 s — the full re-hash is its floor
and grows with history — and a clean 44.9 s window with no
client and no cycle burned 0.31 CPU-s (0.007 cores), idle
resident memory about 0.59 GB flat, 38 file descriptors; a
stop append during a cycle landed in 1.2 s including client
startup, and shutdown was clean. Averaged over the measured
idle-plus-cycle window the daemon took 0.19 cores, nearly
all of it that required verification; the first tick and
cycle of an incarnation still decode full (transient memory
to about 1.9 GB here, first replays concurrent), `status`
and boot still cost what history costs, and no retention
ships. Your host, entry sizes, and history will differ: give
a long-history instance memory headroom well above the audit
files' size and a CPU budget for a full re-hash every minute,
and do not read a quiet small instance as a sizing promise.

**90-day archive-and-anchor (2026-12-11).**
`$REL/bin/fleet-control archive-audit ARCHIVE_DIR` verifies the
whole chain plus checkpoint first, copies every daily audit file
older than 90 days into ARCHIVE_DIR (which must be outside the
audit directory), and writes `archive-manifest.json` there:
SHA-256, bytes, and sequence range per file, the
archived-through sequence/hash, and the verified head anchor to
keep off-host. It deletes, truncates, and rewrites nothing —
live files stay and keep verifying whole, conflicting archive
bytes refuse the run, identical bytes make re-runs idempotent.
This is a cold anchored copy to move off-host, not disk
reclamation; live pruning would need boot/status/replay to
verify from the archive and does not ship.

**Upgrading a pre-checkpoint instance:** its chain has no
checkpoint, and boot refuses rather than silently blessing
whatever chain it finds (`:checkpoint_missing`). With the daemon
down, inspect the chain, then run the one-time
`$REL/bin/fleet-control adopt-audit-checkpoint`: it refuses
while the control socket answers (`:daemon_running`;
`VAOS_FLEET_CONTROL_SOCKET` must be set, so a running daemon
can be ruled out — a daemon on another socket is yours to rule
out), verifies the whole chain first (the unanchored-newest
exemption included), writes the checkpoint, and refuses if one
already exists, so it is never a way past a mismatch. The same
path covers a power loss on the very first append.

**Keep an off-host anchor — the third side.** The checkpoint
cannot catch an attacker who rewrites the audit directory and
the checkpoint consistently, because both live here. Your own
copy can, and no sender ships to make it for you:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control anchor
# vaos-fleet-audit-anchor:v1:<seq>:<64 lowercase hex>
```

`anchor` works daemon up or down, starts no tree, needs only
`VAOS_FLEET_AUDIT_LOG_DIR`, verifies the whole chain plus
checkpoint first (an empty, corrupt, or mismatched chain
refuses and prints no anchor), and prints exactly that one
deterministic line for the verified head — no host, path,
timestamp, audit content, or secret, and nothing written or
sent. The hash is not a secret and needs no confidentiality;
its **integrity** is the whole value, so keep the line where
this host and its accounts cannot write (a password manager
note, another machine, paper), labelled with the instance and
date in your own records. An anchor stored only on this host,
or one an attacker can alter, proves nothing. Take a fresh one
on a cadence matched to how much history you could stand to
lose undetected — after each batch review and each backup at
least — and keep the old ones; each only speaks for the chain
up to its sequence. The digest deliberately carries no anchor:
it never re-verifies, may be windowed or forensic over a
corrupt chain, and is written on this same host. Run `anchor`
yourself after a digest if you want the pair.

**Authenticate the anchor — optional HMAC leg (UNI-wgkq).** The
digest line above proves integrity against your copy; anyone
can recompute it. If you provision an anchor keyring, the CLI
can also sign the line (HMAC-SHA256) and later verify a proof,
so a forged anchor line without the key fails. Provisioning is
your act — no key ships, none is generated for you, and the
daemon never loads the keyring (signing/verification run in
this CLI only, daemon up or down). Create a mode-0600 JSON file
outside the audit directory, point
`VAOS_FLEET_ANCHOR_KEYRING_FILE` at it, and raise `epoch` on
every keyring change (rotation, revocation, window change):

```json
{"version": 1, "epoch": 1,
 "keys": [{"key_id": "anchor-2026-12",
           "key_hex": "<64+ hex chars: 32+ key bytes, from your own generator/KMS>",
           "status": "active"}]}
```

Statuses: `active` (exactly one; signs and verifies),
`retired` (verify-only, for rotation overlap), `revoked`
(verifies nothing, terminal). Optional `not_before` /
`not_after` unix-second windows fail closed outside them.
Then:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control anchor-sign --init-epoch-floor &&   # first provisioning only; drop this line on later signings
  $REL/bin/fleet-control anchor-sign &&
  $REL/bin/fleet-control anchor-verify '<anchor line>' anchor-2026-12 '<mac>'
# {"ok":true,"action":"anchor_sign","anchor":"vaos-fleet-audit-anchor:v1:<seq>:<hash>","seq":<seq>,"key_id":"anchor-2026-12","alg":"hmac-sha256","mac":"<64 hex>","keyring_epoch_unauthenticated":1,"anchor_source":"audit_log"}
```

Keep the signed JSON with your off-host anchor copy.
`anchor-sign` signs the current verified head; signing a
supplied line requires `--unverified-anchor <line>` and
attests those bytes only, not chain membership. The
`keyring_epoch_unauthenticated` field is store metadata,
not MAC-bound. A tampered anchor/MAC, a revoked or
out-of-window key, a keyring file that is not exactly mode
0600 (or is a symlink), and a rolled-back keyring all refuse
with a reason and exit 1: the highest epoch ever accepted is
persisted in a mode-0600 floor file (`<keyring>.epoch`,
always beside the keyring — not env-overridable, so
redirecting it cannot reset rollback protection; created
only by the explicit `--init-epoch-floor` first-provisioning
act, never by verify), and a store below
that floor is `:stale_epoch`, so restoring a pre-revocation
backup cannot quietly restore a revoked key. Whoever can
write both files can roll both back — keep an epoch copy with
your off-host anchors. With no keyring configured both
commands refuse plainly and the anchor stays digest-only.

**Transition envelope — hash, then verify (UNI-f2i3).** The
signed autonomy envelope is verified in this CLI only, daemon
up or down; nothing here signs or writes. After filling the
envelope's alg/key/expiry fields (they are bound by the hash),
recompute the full-coverage hash, sign that
`sha256:<64hex>` string with your own key custody, then verify:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control envelope-hash envelope.json &&
  $REL/bin/fleet-control envelope-verify envelope.json
# {"ok":true,"action":"envelope_hash","full_coverage_hash":"sha256:<64hex>","verified":false}
# hmac-sha256: verified against VAOS_FLEET_ANCHOR_KEYRING_FILE (epoch floor enforced, never initialized here)
```

Or, for an ed25519-signed envelope, verify against the public-keys
file instead (not both in sequence):

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control envelope-verify envelope.json --ed25519-public-keys-file ed25519-public-keys.json
# ed25519: {"<key_id>": "<base64 32-byte public key>"}; or VAOS_FLEET_ENVELOPE_ED25519_PUBLIC_KEYS_FILE
```

Once the envelope verifies, record the ruling in the daemon's
own hash-chained audit log (UNI-f2i3) — the daemon must be up;
the CLI verifies the signed envelope locally first, cross-checks
the ruling record against it, and sends the record with the raw
signature replaced by its SHA-256 (the value never crosses the
socket or lands in the log). The daemon re-validates the schema,
refuses a duplicate ruling id, and appends synchronously:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control audit-append ruling-record.json --envelope envelope.json
# {"ok":true,"action":"audit_append","ruling_id":"<id>","audit_seq":<seq>}
```

The audit payload states
`envelope_verification=fleet_control_cli_local`: the daemon
holds no key material and verifies no signature itself;
socket-secret possession is the operator authority, as with
stop/lift. A retry after an ambiguous timeout is safe — the
same ruling id can never land twice.

**Envelope policy gate — decide + audit (B1 UNI-073v/9vdp).**
Under a signed envelope, `envelope-decide` verifies the
envelope locally, decides one request JSON
(`{action, repo, spend_usd, external_domain}`) against it —
denied actions (push/merge/external/spend), envelope
mutation by agents, ungranted repo actions, spend above
cap, and external while disabled all refuse — and appends
the decision receipt (no key/signature material; duplicate
`decision_id` refused) to the daemon's audit log, daemon up:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control envelope-decide envelope.json request.json
# approved: exit 0, receipt JSON with audit_seq
# refused: exit 1, receipt JSON still printed and audited
```
**Promotion wiring (B1 slice 3).** The SDLC gate step asks `PromotionGate` after the 5-gate stack: verified + approved `commit_local` decision auto-promotes locally; refused blocks; hygiene `human_required` stays human; no envelope configured keeps the human promotion path. Push/merge remain envelope-denied.

**Live promotion receipt feed (B1 slice 4).** Set `SDLC_FLEET_PROMOTION_RECEIPT_FILE` + `SDLC_FLEET_PROMOTION_ENVELOPE_HASH` (all-or-none; optional `SDLC_FLEET_PROMOTION_MAX_AGE_SECONDS`, default 3600) and producing nodes read that receipt file fresh at gate time: it must validate, name `commit_local`, the node's repo, and the configured envelope hash, and be within the freshness bound — otherwise the human path stands. Refresh the file out-of-band with `envelope-decide` (daemon stays keyless); a stale feed never auto-promotes.


`envelope-hash` verifies nothing (`verified:false`); it exists
so the ruling session signs once over the final hash.
`envelope-verify` refuses unsigned/placeholder, expired,
tampered, revoked-key, and weakened-`denied_actions`
envelopes with a reason and exit 1. Envelope and public-keys
files must be regular files (no symlinks), not group/world-
writable, size-capped, with no duplicate JSON members.

Check it later, daemon up or down — one of these two, not both
in sequence (a chain that has rightly grown passes the first and
fails the second by design). The ordinary prefix check,
substituting the line you kept:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control verify-chain --anchor '<the line you kept>'
```

Or, where growth itself should fail, the exact form:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control verify-chain --anchor '<the line you kept>' --exact
```

The anchor is additional, never a substitute: full chain and
checkpoint verification runs first, so every ordinary defect
still fails. By default the anchor must be a verified **prefix**
— the hash at its sequence matches, and the chain may since
have grown (`anchor=prefix`, or `anchor=current` if it has
not). `--exact` also requires the anchor to still be the head,
for a restore or a daemon-down check where growth itself should
fail (`:audit_ahead_of_anchor`). A chain ending before the
anchor is `:audit_behind_anchor` (consistent truncation
included); a different hash at its sequence is
`:anchor_mismatch` (a consistent rewrite of both local sides
included); a deleted chain start keeps `:chain_start_missing`.
The line is parsed exactly as printed — zero, negative,
leading-zero, or non-integer sequence, short, long, or
uppercase hash, another version, whitespace, or extra junk is
`:malformed_anchor`, never echoed, and extra or misplaced
arguments are a usage error. PASS means: this chain verifies,
its local checkpoint agrees, and history up to the anchored
sequence is the history you anchored. It does not prove
entries after a prefix anchor are the ones originally written
(beyond chain and checkpoint), that nothing was omitted, that
payloads were true, or anything about the database. FAIL means
stop: do not boot on it, do not edit audit, checkpoint, or
anchor to make it pass, and do not take a fresh anchor over a
suspect chain — preserve the state for forensics, restore audit
and checkpoint together from a backup that passes against an
anchor you trust (section 8), or start fresh with the warnings
above. Boot itself does not read your anchor; it cannot, since
the anchor's value is that this host does not hold it. Checking
it is operator work, before booting a restore and whenever host
compromise is in question.

The first timer pass runs one interval after boot. To run one pass now
(this performs the read-only GitHub polls and records dispositions;
observe admits nothing — `OBSERVE.md`):

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control run-once
```

Then `state/audit/audit-YYYY-MM-DD.jsonl` (UTC date) should exist with
`fleet_pass` (and, per new item, trigger/disposition) records.
Before the first pass there may be no audit file at all — a `grep`
over `audit-*.jsonl` failing with "no such file" then is expected,
and status reports `"audit_chain": {"ok": true, "files": 0, ...}`.
An empty fleet (no `SDLC_FLEET_REPOS`) boots and idles with an empty
audit directory — that is expected, and observes nothing.

Digest, whenever you want one (manual only — no schedule or sender
ships; `OBSERVE.md` for semantics, windows, and the batch packet):

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/digest
```

Or one window's batch-review packet, substituting the dates:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/digest --from YYYY-MM-DD --to YYYY-MM-DD --batch-review
```

It reads the audit JSONL directly, starts no application tree, touches
no database, and writes Markdown + JSON atomically into
`VAOS_FLEET_DIGEST_DIR`; rerunning over the same records rewrites the
same bytes. It also works with the daemon stopped. No digest
*file* mode is promised — the files take the invoking shell's
umask (0660 as rehearsed) — so the protection is the 0700 digest directory; run it under
`umask 077` if you also want 0600 files.

## 6. Stop, restart, uninstall

`shutdown` is an authenticated socket request, not an instantaneous
kill; confirm the daemon is actually gone before restarting or
deleting anything. (This is process shutdown, distinct from the
global stop in `OBSERVE.md`, which halts work while the daemon runs.)
A silent socket is **not** that proof: in a local rehearsal the socket
stopped answering while the BEAM lived seconds longer, so an immediate
restart or delete could race it. Capture the daemon's own pid from
`status` *before* shutting down, then wait for that exact process —
never a name pattern, which could match an unrelated BEAM:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
pid=$(set -o pipefail; $REL/bin/fleet-control status |
  python3 -c 'import json,sys; print(json.load(sys.stdin)["pid"])' 2>/dev/null) || pid=""
gone=""
case "$pid" in
  ''|*[!0-9]*|0*)
    # No usable pid (status failed, or pid missing/null): stop
    # here. Waiting on an empty pid would read /proc//stat and
    # could call a live daemon gone. Nothing was shut down.
    echo "NO PID from status — daemon not answering plainly; do not restart or delete" >&2; false
    ;;
  *)
    if ! $REL/bin/fleet-control shutdown; then
      echo "SHUTDOWN FAILED for pid $pid — do not restart or delete" >&2; false
    else
      for i in $(seq 1 30); do
        # Gone = no such process, or a zombie awaiting reaping (state Z).
        if [ ! -e "/proc/$pid/stat" ] ||
           [ "$(awk '{print $3}' "/proc/$pid/stat" 2>/dev/null)" = Z ]; then
          gone=1; break
        fi
        sleep 1
      done
      if [ -z "$gone" ]; then
        echo "STILL RUNNING after 30s: pid $pid — do not restart or delete" >&2; false
      elif $REL/bin/fleet-control status >/dev/null 2>&1; then
        # The pid is gone but something answers the socket: not
        # the clean shutdown this recipe may certify.
        echo "SOCKET STILL ANSWERING after pid $pid went — do not restart or delete" >&2; false
      else
        echo "shutdown confirmed: pid $pid gone, socket silent"
      fi
    fi
    ;;
esac
```

The silent-socket `status` is judged in the condition, not left
as the block's last command, and its own output is discarded
(`>/dev/null 2>&1`): a silent socket is the wanted result here,
so its "socket is not answering" error must not land in a
scripted operator's log on a clean shutdown. Complete success
therefore exits 0 with exactly two stdout lines — the shutdown
command's own JSON (`{"action":"shutdown","ok":true,...}`), then
the confirmation line — and nothing on stderr, and every
other outcome — no pid, a refused shutdown, still running
after 30 seconds, a socket something still answers — exits
non-zero with its own plain message on stderr (the
still-answering message is this recipe's, so discarding the
probe's output hides no verdict). (`pipefail` in the pid capture is the same rule: a
failed `status` may not be masked by the JSON reader.) Only on
that confirmed success restart or delete:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/cybernetic daemon
# then repeat the readiness wait from section 5
```

If the pid is still alive after 30 seconds, read the daemon log
(section 5) and investigate that pid; this recipe deliberately kills
nothing. (Pid reuse inside the 30-second wait is possible in
principle and would read as "still running" — the safe direction.)
Under systemd (section 7) use the supervisor instead:
`sudo systemctl stop vaos-fleet` returns only after the unit's
processes are gone or `TimeoutStopSec` expires. Confirm before
restarting or deleting — as tests, because a bare
`systemctl is-active` exits non-zero on the `inactive` you want:

```sh
(
  set -e
  sudo systemctl stop vaos-fleet
  [ "$(systemctl is-active vaos-fleet)" = inactive ]
  [ "$(systemctl show -p MainPID --value vaos-fleet)" = 0 ]
)
```

**Lost or compromised control secret: there is no backdoor.** Stop
the process as the host operator (`systemctl stop vaos-fleet`, or a
signal to the pid status last reported), replace
`state/control/control.secret` with a fresh 0600 file (section 4),
and restart. The daemon reads the secret at boot only, so rotation
always takes a restart. A clean shutdown removes the socket file
the daemon bound (matched by device and inode, so a replacement at
the path is never deleted); a stale socket file left by a killed or
crashed daemon is cleared and rebound at boot, while a regular file
at the socket path is never deleted. You never need to remove the
socket by hand — if you do, only with the daemon proven down
(above), never against a live one.

Restart uses the same env, DB, and audit dir. State lives in Postgres
(belief snapshots), `state/audit/` (hash-chained `audit-*.jsonl` plus
the `belief-state.bin` continuity snapshot),
`state/audit.head-checkpoint.json`, and your env/config
files. No backup or log-rotation tooling ships, but section 8 is a
rehearsed backup/restore recipe: audit files are daily and never
deleted by the fleet; running that recipe on your own schedule is
operator work, and worth doing before any uninstall.

Uninstall = stop the node and confirm it is gone (above), then delete
what you choose: the release (`fleet/_build`), `state/`,
`vaos-fleet.env`/`vaos-fleet.json` (and `vaos-fleet-pg.env` if used),
and the database. For a local Postgres, drop the database only after
the node is stopped (live connections make `DROP DATABASE` fail),
then the role: `sudo -u postgres dropdb vaos_fleet` and
`sudo -u postgres dropuser vaos_fleet`. For the container:
`docker rm -f vaos-fleet-pg && docker volume rm vaos-fleet-pg`.
No epmd was started by the default mode, so none needs stopping.
Deleting
the audit directory or database destroys the observe record — archive
first if the window matters.

## 7. A 14-day window needs a dedicated user and supervision

The manual `daemon` path above runs as the invoking user, does not
survive reboot, and is not restarted after a crash. That is fine for
a first verify and wrong for a window: the constitution says nothing
runs as the owner's OS user, and 14 days of timer passes need a
supervisor. The recipe below was rehearsed end to end
2026-12-10, within an exact local boundary: this kit's test VM,
systemd 255, a disposable root under `/var/tmp` (not `/opt`), a
dedicated system user, and disposable loopback PostgreSQL 16.16
(not `postgresql.service` ordering and not a container).
Analyze, enable, supervised BEAM as the service user, journal,
8/8 operator verify, restart persistence, clean authenticated
`ExecStop`, crash auto-restart, DB-down refusal, and recovery
all passed there. **Reboot survival was not tested** (only the
enable symlink), and neither was your host, path, or Postgres
route — verify each step on your host, and test reboot on your
host before trusting a window to it (see `FINALIZATION.md`).

Assumes the kit root is `/opt/vaos-fleet`, already built, migrated,
and verified manually, and the manual daemon is stopped. If your kit
is elsewhere, substitute that absolute path everywhere **and** fix
`VAOS_FLEET_AUDIT_LOG_DIR`, `VAOS_FLEET_DIGEST_DIR`, and the two
`VAOS_FLEET_CONTROL_*` paths in the env file to match before starting
the service.

```sh
(
  set -e
  sudo useradd --system --home-dir /opt/vaos-fleet --shell /usr/sbin/nologin vaos-fleet
  sudo chown -R vaos-fleet:vaos-fleet /opt/vaos-fleet
  sudo chmod 600 /opt/vaos-fleet/vaos-fleet.env
)
```

`/etc/systemd/system/vaos-fleet.service`:

```ini
[Unit]
Description=VAOS Fleet (observe)
After=network-online.target postgresql.service
Wants=network-online.target

[Service]
Type=simple
User=vaos-fleet
Group=vaos-fleet
WorkingDirectory=/opt/vaos-fleet
Environment=LANG=C.UTF-8
Environment=HOME=/opt/vaos-fleet
EnvironmentFile=/opt/vaos-fleet/vaos-fleet.env
ExecStart=/opt/vaos-fleet/fleet/_build/prod/rel/cybernetic/bin/cybernetic start
ExecStop=/opt/vaos-fleet/fleet/_build/prod/rel/cybernetic/bin/fleet-control shutdown
Restart=on-failure
RestartSec=10
TimeoutStopSec=30

[Install]
WantedBy=multi-user.target
```

Why it is shaped this way: `start` execs the BEAM in the foreground,
so systemd supervises the real process and its output (including the
expected missing-Anthropic-key warning) goes to the journal —
`journalctl -u vaos-fleet` — with journald's own rotation. The
`ExecStop` runs as the same dedicated user, so it can read the 0600
control secret the env file names; no distribution port or epmd is
involved. `EnvironmentFile` parsing is systemd's, not a
shell's: the generated single-quoted lines are supported, which is
another reason the database password should be plain alphanumeric.
Drop `postgresql.service` from `After=` if Postgres is a container,
and make sure the container itself restarts on boot. A crash-looping
service is a failure to read in the journal, not to mask: boot gates
(database, audit dir) still refuse, they just refuse under systemd.

```sh
(
  set -e
  sudo systemd-analyze verify /etc/systemd/system/vaos-fleet.service
  sudo systemctl daemon-reload
  sudo systemctl enable --now vaos-fleet
)
```

Then look, keeping the journal in reach even when the unit is
not up — the block still exits non-zero then, so a readable
journal never masks a dead service:

```sh
if sudo systemctl status vaos-fleet; then
  journalctl -u vaos-fleet -n 50
else
  journalctl -u vaos-fleet -n 50
  echo "FAILED: vaos-fleet is not up — read the journal above" >&2; false
fi
```

Two things you will see, neither a readiness proof. The initial
`systemctl status` command line can show the release's ephemeral
`--cookie` value: distribution is `none`, and that cookie is
ephemeral and never used (security section above; in the local
rehearsal it was absent from the journal) — do not copy it
anywhere, and never treat it as a credential to configure. And
`systemctl is-active` is **not readiness**: with `Type=simple`
the local rehearsal showed `active` for about 34 seconds while
the daemon waited on a down database and then refused boot. The
authenticated control socket answering is readiness.

Then repeat the section-5 readiness wait and status verification
from a shell with the ambient environment cleared and the env file
sourced (section 4; you will need read access to the 0600 env file
and the control secret, e.g. via sudo as the fleet user). Crash
auto-restart passed in the local disposable rehearsal above;
reboot survival is still systemd's promise, not this kit's
proof: verify each step on your host and test reboot on your
host before trusting a window to it.

## 8. Backup and restore (observe instance)

Rehearsed 2026-12-10 within an exact local boundary: this kit's
test VM, disposable `/var/tmp` roots, extracted PostgreSQL 16.16
on loopback, an observe/default-off instance with a standing
global stop and three audit records, restored into a fresh root
and a fresh cluster on a different port (8/8 verify twice,
restart persistence). Belief *data* was then proven 2026-12-11 in
the same local boundary: three active beliefs plus a tombstone
seeded through the shipped `BeliefSet` write-through and
`Continuity.write_snapshot/1` seams (release `eval`, no cycle),
backed up by this recipe, and restored into a fresh root/cluster
with a byte-identical snapshot row, `belief-state.bin`, audit,
and checkpoint before boot, then 8/8 verify twice. Boot
restore is idempotent when the database is current, and the
snapshot is now format 2 (2026-12-11, same local boundary):
the store's complete persisted state — tombstones, write
stamps, version clock, delta index, node id, and both
counters, exactly what the database row carries, no session
state. A pristine store under the snapshot's node id adopts
it verbatim; every other case merges by the store's own
last-writer-wins stamps, atomically (a newer tombstone kills
an older active copy, a stale file never clobbers a newer
database write, ids the file does not carry are never
deleted — a carry, not a deletion list; equal stamps with
different entries refuse the whole restore, recorded). A
restore that would change nothing writes no stamps and no
audit record. Proven: three boots at identical version/index
6, snapshot bytes, and audit count apart from one intentional
stop, then a wiped, freshly migrated database restored from
the file alone — one `belief_state_restored {entries: 4,
format: 2}`, exported state hash and snapshot-row term
strictly equal to the original including the tombstone
(the row's bytes differ only in map serialization order),
8/8 verify, stable again. Corrupt, truncated, unknown-format,
or malformed files are refused whole and recorded, with no
disable flag (unit-proven). Format-1 files from older kits
still restore active-only with their old re-assertion
semantics once anchored (below), stated in the Continuity
moduledoc, until the first pass rewrites them as format 2.
Not a
reboot, 14-day, container, apt-cluster, encryption, or off-host
claim.

**The snapshot is audit-anchored (2026-12-11).** Shape
validation alone would merge a hand-forged well-shaped file
with high stamps, so every snapshot the writer writes is
anchored in the hash-chained audit record first — a
`belief_state_snapshot` entry holding only the file's
SHA-256, format, entry and byte counts, and origin, never
belief content — intent-first: temp file fsynced, anchor
appended synchronously, then the atomic rename. Boot hashes
`belief-state.bin` before decoding a byte of it. Bytes no
anchor carries are refused undecoded and recorded
(`:snapshot_unanchored` when the chain holds no snapshot
anchor at all, `:snapshot_anchor_mismatch` otherwise —
forged, corrupt, truncated, and another instance's file
alike), and the daemon boots from Postgres alone; a refused
carry is not a boot refusal, and there is no disable flag.
Restore accepts *any* anchored hash, not only the latest,
because a crash between the anchor and the rename leaves
the old file beside a newer anchor; no legitimate crash
bricks or produces an unanchored file, and the stated price
is rollback — a same-host writer can put back an older
anchored snapshot, which merges to nothing against a
current database and restores the older legitimate state
against a wiped one, where the same writer could as easily
have deleted the file. An unchanged store writes no
snapshot and no anchor, so the audit grows by one anchor
per changed pass. Backup consequence: audit, checkpoint,
and `belief-state.bin` are one consistent set — the tar
below already carries them together; never mix a snapshot
from one backup with an audit from another, or boot will
refuse it as a mismatch.

**Upgrading a pre-anchoring instance:** its snapshot has no
anchor, and boot refuses it rather than silently blessing
whatever file it finds. With the database current this
self-heals — the daemon boots from Postgres and the first
pass rewrites and anchors the file, no operator step. Only
when the file is the only copy (a wiped database) do you
adopt it, daemon down, after inspecting the state:
`$REL/bin/fleet-control adopt-continuity-snapshot`. It
refuses while the control socket answers, verifies the
whole chain and checkpoint first, validates the file's
shape, and appends the anchor with origin `adopted`; it
refuses when any snapshot anchor already exists, so it is
never a way past a mismatch. Threat model, plainly: this
detects a snapshot forged, edited, corrupted, or swapped on
its own. An attacker who can write the audit directory, the
checkpoint, and the snapshot can rewrite all three
consistently — local boot cannot catch that; your off-host
anchor (section 5) vouches for the chain, snapshot anchors
included, up to its sequence, and does not catch snapshot
rollback.

**The backup contains secrets**: the env file (database password,
GitHub token if you added one) and `state/control/control.secret`.
Keep the directory 0700 and every file 0600, encrypt it with your
own tool before it leaves the host (encryption was not rehearsed
here), restrict access, and never commit or share it. The
checksums below detect corruption, not tampering by someone who
can rewrite the backup.

The exact set, for a fresh observe instance in the `PG*` env form
(if you used `DATABASE_URL`, or set ledger/checkout/evidence
paths outside `state/`, this recipe does not cover those as
written): a `pg_dump` of the database; `vaos-fleet.json`;
`vaos-fleet.env` (plus `vaos-fleet-pg.env` if you used the
container recipe); all of `state/` except the control socket
(audit JSONL, `audit.head-checkpoint.json`, and
`belief-state.bin` when present, digest, evidence, control
secret) — the tar below carries the checkpoint because it lives
in `state/`, and audit and checkpoint must always be backed up
and restored as one consistent pair from the stopped daemon,
never mixed across backups; and a manifest identifying the
release. Not in the backup: the kit/release itself (restore
needs the same version, which the manifest names), daemon logs,
the socket, or Postgres cluster configuration.

**Stop the daemon first and confirm it is down** (section 6).
`pg_dump` alone is a consistent database snapshot, but database,
audit, and belief file only agree with each other if nothing is
writing; stopped is the proven form. Then, with the ambient
environment cleared and the env file sourced (section 4), from
the **instance root** — the directory holding `vaos-fleet.json`,
`vaos-fleet.env`, and `state/`. That is the kit root for a normal
instance and the throwaway drill root in the drill below, which
has no `fleet/` of its own. So set `$KIT` first, to the absolute
kit root holding `fleet/mix.lock` and the built release: a normal
instance run from its kit root sets `KIT=$PWD`; a drill keeps the
`$KIT` it set below and never resets it to the drill root. The
recipe is one fail-closed subshell and captures every manifest
field before creating anything — a missing `mix.lock`, release
file, or config value, or an empty field, aborts non-zero with
the failing command's error instead of writing a manifest that
identifies no release (no pipeline may mask that failure). A
non-zero exit at any point means no usable backup: fix the cause
and rerun into a fresh `$BACKUP` directory.

```sh
# KIT is set above; PG* come from the sourced env file (section 4).
: "${KIT:?set KIT to the absolute kit root (see above)}"
: "${PGHOST:?clear and source the env file first (section 4)}" \
  "${PGPORT:?clear and source the env file first (section 4)}" \
  "${PGUSER:?clear and source the env file first (section 4)}" \
  "${PGDATABASE:?clear and source the env file first (section 4)}"
BACKUP=/path/to/vaos-fleet-backup-YYYY-MM-DD
REL=$KIT/fleet/_build/prod/rel/cybernetic
(
  set -eu
  mix_lock_line=$(sha256sum "$KIT/fleet/mix.lock")
  mix_lock_sha256=${mix_lock_line%% *}
  start_erl=$(cat "$REL/releases/start_erl.data")
  config_schema=$(python3 -c "import json;print(json.load(open('vaos-fleet.json'))['schema_version'])")
  pg_dump_version=$(pg_dump --version)
  created_utc=$(date -u +%FT%TZ)
  for value in "$created_utc" "$PWD" "$PGHOST" "$PGPORT" \
      "$PGUSER" "$PGDATABASE" "$start_erl" "$mix_lock_sha256" \
      "$config_schema" "$pg_dump_version"; do
    [ -n "$value" ] || { echo "empty backup manifest field" >&2; exit 1; }
  done
  case "$mix_lock_sha256" in
    *[!0-9a-f]*) echo "mix_lock_sha256 is not a SHA-256" >&2; exit 1 ;;
  esac
  [ "${#mix_lock_sha256}" -eq 64 ] ||
    { echo "mix_lock_sha256 is not a SHA-256" >&2; exit 1; }
  umask 077; mkdir -p "$BACKUP"
  pg_dump -h "$PGHOST" -p "$PGPORT" -U "$PGUSER" -d "$PGDATABASE" \
    -Fc -f "$BACKUP/vaos_fleet.dump"
  tar -C "$PWD" --exclude=state/control/fleet.sock \
    -cpf "$BACKUP/state.tar" vaos-fleet.json vaos-fleet.env state
  printf '%s\n' "created_utc=$created_utc" "root=$PWD" \
    "pgport=$PGPORT" "pgdatabase=$PGDATABASE" \
    "start_erl=$start_erl" "mix_lock_sha256=$mix_lock_sha256" \
    "config_schema=$config_schema" "$pg_dump_version" \
    > "$BACKUP/BACKUP-MANIFEST.txt"
  (cd "$BACKUP" && sha256sum vaos_fleet.dump state.tar BACKUP-MANIFEST.txt > SHA256SUMS)
  # Symbolic, not "chmod 700": numeric chmod preserves a
  # directory's setgid bit (2700 under a setgid parent).
  chmod u=rwx,go=,a-st "$BACKUP"; chmod 600 "$BACKUP"/*
)
```

Restore into a new instance root with no `state/` yet, plus an
**empty** database whose role has the password in the backed-up
env file (or a new password, and then update `PGPASSWORD` in the
restored env). The two shapes, plainly: a **normal** restore root
is a root where the same kit version is already built, so
`$KIT` is that root; a **drill** restore root is a fresh bare
directory — no kit inside it — and `$KIT` stays the original
built kit whose release the drill reuses. Either way the recipe
checks `mix_lock_sha256` and `start_erl` in `$KIT` against the
manifest before restoring anything, creates `$NEW_ROOT` if it
does not exist yet (`tar -C` alone fails on a missing directory),
and refuses a root that already has `state/`. Name the restore
database explicitly: `vaos_fleet` only when that really is the
empty database you created — a drill necessarily restores into a
different fresh database (say `vaos_rehearsal_restored`), never
the variant's own. Do not run `bin/migrate` first: the dump
carries the schema and migration record. The block names
everything it needs, `$BACKUP` included: a disaster restore runs
in a fresh shell, often on a new host, where nothing the backup
shell set survives.

```sh
BACKUP=/path/to/vaos-fleet-backup-YYYY-MM-DD   # the backup being restored
NEW_ROOT=/path/to/new-root
KIT=/absolute/kit-root   # normal: $NEW_ROOT; drill: the original kit
REL=$KIT/fleet/_build/prod/rel/cybernetic
RESTORE_PGHOST=127.0.0.1
RESTORE_PGPORT=5432   # the empty restore database's port
RESTORE_PGUSER=vaos_fleet
RESTORE_PGDATABASE=vaos_fleet   # drill: the fresh drill database
(
  set -eu
  (cd "$BACKUP" && sha256sum -c SHA256SUMS)   # aborts if anything FAILED
  manifest_mix=$(sed -n 's/^mix_lock_sha256=//p' "$BACKUP/BACKUP-MANIFEST.txt")
  manifest_start=$(sed -n 's/^start_erl=//p' "$BACKUP/BACKUP-MANIFEST.txt")
  mix_lock_line=$(sha256sum "$KIT/fleet/mix.lock")
  [ -n "$manifest_mix" ] && [ "${mix_lock_line%% *}" = "$manifest_mix" ] ||
    { echo "mix.lock in KIT does not match the backup manifest" >&2; exit 1; }
  [ -n "$manifest_start" ] &&
    [ "$(cat "$REL/releases/start_erl.data")" = "$manifest_start" ] ||
    { echo "release in KIT does not match the backup manifest" >&2; exit 1; }
  mkdir -p "$NEW_ROOT"
  [ ! -e "$NEW_ROOT/state" ] ||
    { echo "NEW_ROOT already has state/ — pick a fresh root" >&2; exit 1; }
  PGPASSWORD=... pg_restore -h "$RESTORE_PGHOST" -p "$RESTORE_PGPORT" \
    -U "$RESTORE_PGUSER" -d "$RESTORE_PGDATABASE" \
    --no-owner --exit-on-error "$BACKUP/vaos_fleet.dump"
  tar -C "$NEW_ROOT" -xpf "$BACKUP/state.tar"
)
```

(`PGPASSWORD=...` means supply it from your secret store or the
0600 env file, not typed into shell history.) Then rewrite the
restored `vaos-fleet.env` to where the instance now lives — the
manifest records the old root, port, and database, and every one
of these that changed must change in the env too:
`VAOS_FLEET_AUDIT_LOG_DIR`, `VAOS_FLEET_DIGEST_DIR`,
`VAOS_FLEET_CONTROL_SOCKET`, and `VAOS_FLEET_CONTROL_SECRET_FILE`
to their absolute paths under `$NEW_ROOT` (section 4), and
`PGHOST`, `PGPORT`, `PGUSER`, and `PGDATABASE` to the
`$RESTORE_PG*` values above — in a drill the database name always
changed, so `PGDATABASE` always needs the rewrite — plus
`PGPASSWORD` if the restore role's password differs. Then fix
ownership and modes: everything owned by the fleet user, and,
from the new root,

```sh
: "${NEW_ROOT:?set NEW_ROOT to the restore root (the restore recipe above)}" &&
  cd "$NEW_ROOT" &&
  find state -type d -exec chmod u=rwx,go=,a-st {} + &&
  chmod 600 vaos-fleet.env state/control/control.secret
```

Symbolic, not `chmod 700`: `tar -p` does **not** end at 0700
under a setgid parent (measured 2026-12-11: `state/` and every
subdirectory restored 2700), and numeric `chmod 700` preserves
a directory's setgid bit; only clearing the special bits
explicitly ends at exactly 0700. Ownership follows who extracts.
Then clear the ambient environment and source the restored env
exactly as section 4 (keeping `$KIT` and `$REL` as set above —
the restored instance, not the old one, is what the next commands
must see).

**Verify the chain before booting, and do not boot on a failure:**

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control verify-chain
```

And, only if you kept one (section 5), against your off-host
anchor, substituting the line:

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
$REL/bin/fleet-control verify-chain --anchor '<the line you kept>' --exact
```

(`--exact` only when the anchor was taken at this backup's head;
an older anchor takes the default prefix form.) Keep this step even though boot now enforces it (section 5):
it fails fast, in your terminal, instead of in a daemon log.
Proven 2026-12-10: a one-byte audit edit fails `verify-chain`
plainly (`:hash_mismatch`, exit 1) and fails the 8-check
`verify`, a truncated dump fails `pg_restore --exit-on-error`,
and a corrupted tar fails `sha256sum -c`. The daemon used to
boot on a corrupt chain and only report it in status; since the
boot gate (local disposable release proof, 2026-12-10), a
one-byte edit and a truncated last line both refuse production
boot before any child starts — no socket, no process — while
`verify-chain` daemon-down still names the defect, and restoring
the valid audit boots and verifies 8/8 again. No disable flag:
on a failure, restore from a clean backup or move the corrupt
state aside and start fresh (section 5), never edit entries or
the checkpoint. A restore whose audit and checkpoint disagree
(truncated tail, rewrite, mismatched backup halves) fails this
check and boot alike.
After a clean chain, boot and verify exactly as section
5, and confirm status shows the restored entries and stop state
(a standing global stop survives restore, as rehearsed) before
trusting the instance. No backup schedule or rotation ships;
how often is operator work.

### Drill it first: the disposable rehearsal fixture

The legs above that a fresh instance cannot reach — an anchored
snapshot with belief data, a pre-checkpoint chain, an unanchored
pre-anchoring snapshot — ship as a fixture command, so you can
rehearse adoption and restore before a real legacy or wiped
instance needs them. `rehearse-fixture` is disposable-only by
construction, not by advice: the only argument is a variant name,
the beliefs and audit records are fixed and invented (the first
audit record is `rehearsal_fixture`, so a fixture chain identifies
itself forever), and it refuses unless **all** of these hold —
`VAOS_FLEET_REHEARSAL_FIXTURE=explicit-disposable-only` set for
that one command, exactly one repository with both segments named
`vaos-rehearsal-*` and the owner agreeing, every category observe
or off, an interval of at least 24 hours, no GitHub token, model
key, producing or tool grant, trigger, bus, admission/trust flag,
or remote distribution in the environment, the daemon down, an
audit directory that is completely empty with no checkpoint beside
it, and an empty belief database. It deletes, overwrites, and
adopts nothing: legacy states are created from scratch in that
empty instance, never derived from existing state, so it can never
bless a real corrupt chain or forge an anchor over real beliefs —
any real state at all refuses first. Anyone who can run it already
holds the release `eval` and the state files, which is more
authority than it exercises; the guards are against accident and
casual misuse, not a hostile host owner (section 5). Never put the
opt-in in an env file, never point a drill at a real root or
database, and delete each drill instance when you are done.

Each variant is its own throwaway root and its own empty database;
one built release may be reused, one instance at a time, never
concurrently (daemon logs live in the release). Per variant, with
`$KIT` the absolute kit root you built in section 2 — set it once
and keep it pointing at the kit for the whole drill, backup and
restore included; the drill roots below contain no `fleet/`:

```sh
KIT=/absolute/path/to/the-kit-you-built
DRILL=/path/to/vaos-rehearsal-anchored   # a fresh directory per variant
mkdir -p "$DRILL" && cd "$DRILL" &&
  cp "$KIT/config/vaos-fleet.example.json" vaos-fleet.json
```

Edit `vaos-fleet.json` exactly as section 1, with these drill
values: `owner.github_login` and the one `originators` entry
`vaos-rehearsal-zz`, the one `repos[].full_name` and both
`rules[].repo_scope` entries `vaos-rehearsal-zz/vaos-rehearsal-zz`,
model provider and model `none`, `producing: false`, every category
`observe`. Then:

```sh
: "${KIT:?set KIT to the absolute kit root you built (above)}"
(
  set -e
  python3 "$KIT/config/validate_config.py" vaos-fleet.json   # VALID
  python3 "$KIT/installer/install.py" vaos-fleet.json --root "$PWD" --apply
  python3 "$KIT/config/generate_env.py" vaos-fleet.json --interval-ms 86400000 > vaos-fleet.env
  chmod 600 vaos-fleet.env
)
```

Create one empty database for this variant (section 3, a drill
name such as `vaos_rehearsal_anchored`; the section 3 role may be
reused, the database may not), finish `vaos-fleet.env` exactly as
section 4 — this root's absolute audit, digest, socket, and secret
paths, that database, the password by prompt, and **no**
`GITHUB_TOKEN` line — clear the ambient environment and source it
as section 4, and set `REL=$KIT/fleet/_build/prod/rel/cybernetic`.
Migrate, but do not boot yet, and check the guard before the
fixture (shown for `anchored`; substitute your variant's name in
both commands):

```sh
: "${REL:?set REL to the built release first (section 4; a drill, section 8)}"
(
  set -e
  $REL/bin/migrate
  umask 077
  # Expected: refused (reason=:opt_in_required), nothing written.
  # Judged in the condition: a fixture that ran without the
  # opt-in fails the block instead of being masked by what follows.
  if $REL/bin/fleet-control rehearse-fixture anchored; then
    echo "UNEXPECTED: fixture ran without the opt-in — discard this drill" >&2; exit 1
  fi
  VAOS_FLEET_REHEARSAL_FIXTURE=explicit-disposable-only \
    $REL/bin/fleet-control rehearse-fixture anchored
)
```

Read the refusal's reason before trusting the block: the
condition proves the un-opted-in run failed, not that it failed
for `:opt_in_required` rather than, say, a down database — in
which case the opted-in run fails too and the block exits
non-zero.

The expected creation line, per variant (each ends
`(disposable drill state; RUN.md section 8)`):

- `rehearsal fixture created: variant=anchored audit_entries=2 belief_entries=4 database=seeded`
- `rehearsal fixture created: variant=pre-checkpoint audit_entries=2 belief_entries=4 database=seeded`
- `rehearsal fixture created: variant=unanchored-snapshot audit_entries=1 belief_entries=4 database=empty`
- `rehearsal fixture created: variant=unanchored-format1 audit_entries=1 belief_entries=3 database=empty`

Three active beliefs (one rewritten) plus a tombstone, seeded
through the real belief write-through; no pass, no poll, no network
in any variant, and never `run-once` a drill. The legs:

- **`anchored`** (database seeded, snapshot anchored by the
  ordinary writer): `$REL/bin/fleet-control verify-chain` passes
  with 2 entries and a current checkpoint; boot and verify as
  section 5 (8/8; the database is current, so no
  `belief_state_restored` record). Check the absence as a
  verdict, not a count to eyeball — a bare `grep -c` printing 0
  exits 1, so the successful reading looks like a failure, and
  negating it would call a missing audit file success too:

  ```sh
  if grep -q belief_state_restored state/audit/audit-*.jsonl; then
    echo "UNEXPECTED: belief_state_restored in an anchored drill" >&2; false
  else
    vaos_rc=$?   # 1 = no matches, the success; 2 = no/unreadable file
    [ "$vaos_rc" -eq 1 ]
  fi
  ```

  While it is up, create the
  standing stop this leg exists to carry through restore:
  `$REL/bin/fleet-control stop rehearsal-restore-drill disposable
  restore drill`, and confirm `status` shows `"stopped": true`
  (the stop is the third audit entry). That is the whole drill
  form — no `run-once`, which section 8 forbids for drills and
  which only the mid-window stop drill in `OBSERVE.md` uses, and
  no lift: the stop must still be standing when the backup is
  taken. Shut down as section 6, then
  run the backup and restore recipe above exactly as written for
  a drill: back up from this drill root with `$KIT` still the kit
  (the manifest's `mix_lock_sha256` comes from
  `$KIT/fleet/mix.lock`, and the recipe aborts rather than leave
  it empty), and restore into a fresh bare root — it need not
  exist yet and holds no kit — plus a different fresh empty
  database named in `$RESTORE_PGDATABASE`, rewriting
  `PGDATABASE` and the root paths in the restored env. That is
  the belief-data leg: `belief-state.bin`
  is in the tar, the chain verifies before boot, the restored
  instance verifies 8/8, and its `status` still shows
  `"stopped": true` with 3 entries — a standing stop that did
  not survive, or a chain short an entry, is a failed drill, not
  a detail. Lift nothing; delete the drill whole when done.
- **`pre-checkpoint`** (same seeded database and snapshot, chain
  with no head checkpoint): `verify-chain` fails plainly with
  `:checkpoint_missing` and boot would refuse; do not edit
  anything. Daemon down, `$REL/bin/fleet-control
  adopt-audit-checkpoint` succeeds (`entries=2 head_seq=2`, chain
  verified first), `verify-chain` passes, and boot plus verify as
  section 5 is 8/8.
- **`unanchored-snapshot`** (checkpointed chain holding only the
  fixture marker, a format-2 snapshot no anchor carries, empty
  database): `verify-chain` passes — the snapshot is not in the
  chain yet. Daemon down, `$REL/bin/fleet-control
  adopt-continuity-snapshot` succeeds (`format=2 entries=4
  audit_seq=2`); boot restores the beliefs from the file alone
  (one `belief_state_restored` record, entries 4, format 2) and
  verify is 8/8. A second adoption refuses
  (`:snapshot_anchor_present`).
- **`unanchored-format1`** (optional; the active-only file older
  kits wrote): adoption succeeds with `format=1 entries=3`, boot
  records one `belief_state_restored` with 3 entries, verify 8/8.

A refusal at any guard names its reason and writes nothing; fix
the drill configuration, never the state. A fixture that fails
part-way says `fixture_failed_discard_instance` — discard that
root and database whole. This fixture and drill were proven
2026-12-11 in a disposable local release proof, then walked
docs-alone the same day by an operator who did not write it
(rehearsal 9: every variant and the backup/restore leg passed;
one major documentation defect — the backup manifest's
`mix_lock_sha256` silently empty from a drill root — and three
minors, all fixed in this section and re-proven in a targeted
disposable check that executed the corrected recipes as written,
including the missing-file and mismatch refusals; see
`FINALIZATION.md`). Rehearsal 10 the same day walked the
corrected section 8 docs-alone — the anchored leg plus
pre-checkpoint adoption passed, manifest correct — and found two
minors, both fixed here: the restore block never set `$BACKUP`
(a fresh-shell disaster restore failed closed at the checksums),
and the drill as written never created the standing stop the
general recipe says to confirm. A shipped fresh-shell docs lint
(`tools/check_docs_shell.py`, top of this file) now requires
every fenced block to set, guard, or declare each variable it
reads. Rehearsal 11 the same day then walked every block in a
brand-new shell — the fresh-shell restore at cwd `/` with zero
carried variables passed, 8/8 five times, no major — and found
three minors, all fixed: the optional GitHub-token prompt was
bundled into the password block (now its own block, skipped
whole with no token, an empty answer refused), the section-6
shutdown exited 1 on complete success, and the section-5
readiness could exit 0 on `NOT READY`. The same audit hardened
every other block's exit code (top of this file) and the lint
now checks those shapes. Rehearsal 12 the same day then walked
it scripted-operator style — 74 fresh-shell blocks/commands, 0
unexpected exit codes, 8/8 at every boot, a clean offline
rebuild — and found one minor: a clean section-6 shutdown still
printed the silent socket's error to stderr, though it exited 0.
The probe's output is now discarded (success is the confirmation
line alone; every failure keeps its own plain message), and
`tools/check_docs_exit_codes.py` (top of this file) re-proves the
key blocks against stubs, that clean stderr included. That
redirection has not yet had a real-daemon walk — a targeted
recheck, or the next rehearsal, is owed — so treat the first
walk as a rehearsal, not a guarantee.

## Failure manners

Boot refuses on a corrupt audit chain or a head-checkpoint
mismatch (section 5; no disable flag), a down/unmigrated database (`{:db_not_ready, ...}`), a
missing/relative audit dir, a missing or invalid control
socket/secret pair, a shipped placeholder in any fleet owner/repo
variable (section 1), a set `FLEET_CONTROL`, or `AMQP_URL` without an
HMAC secret —
but in `daemon` mode that refusal is visible only in
`tmp/log/erlang.log.1` and a readiness wait that times out, never in
the daemon command's exit code. Report what failed and stop; never
retry with wider permissions, a write-scoped token, or an enabling
flag.
