# TOOLCHAIN — proven versions, floors, and the checker

What the local proofs actually ran, measured on the proof host
2026-12-10, next to what the packaged code declares. A proven
version is evidence, not a promise about any other version; a floor
below the proven version is a declaration in code, not a test.

## Check your host first

Before a first build, the fleet build tools alone:

```sh
python3 tools/check_toolchain.py
```

That is the healthy-host check at that point, and its exit code
is the verdict. The wider forms are separate commands, not a
sequence to paste after it: `--all` adds Postgres, Go, and
Hex/Rebar3, and Hex/Rebar3 do not exist until a first build
installs them — so run it after that build (and only with the
opt-ins your host actually has; a container database or no Go
is a choice, not a fault), or it rightly exits non-zero on a
host that is ready to build:

```sh
python3 tools/check_toolchain.py --all
```

Or, to fail on any deviation from the proven versions rather
than warn:

```sh
python3 tools/check_toolchain.py --all --strict
```

The checker only reads versions from tools already on the host. It
never installs, downloads, or fetches anything, strips proxy
variables from its child processes, sets `HEX_OFFLINE=1`, and prints
tool names, paths, and parsed version numbers only — never
environment values or raw tool output. Policy:

- **Default:** a checked tool FAILs when missing, below its floor,
  or outside a declared range, and WARNs when it differs from the
  exact proven version (an untested combination, your call).
  `cc`/`make` are required like the rest: the kit ships exqlite
  `force_build` (below), so no precompiler supplies the NIF. Exit is
  non-zero on any FAIL, zero on warnings.
- **`--strict`:** any deviation from the proven versions below is a
  FAIL.
- Postgres, Go, and Hex/Rebar3 are opt-in (`--with-postgres`,
  `--with-go`, `--with-hex`, or `--all`): a container or remote
  database has no local `postgres` binary, Go serves only optional
  components, and Hex/Rebar3 do not exist until a first build
  installs them.
- Tools off `PATH` are named by override: `VAOS_ERL`, `VAOS_ELIXIR`,
  `VAOS_MIX`, `VAOS_PYTHON3`, `VAOS_CC`, `VAOS_MAKE`,
  `VAOS_POSTGRES`, `VAOS_GO`, `VAOS_REBAR3` (absolute paths to the
  binaries). Hex is read from `$MIX_HOME/archives` (default
  `~/.mix`); Rebar3 is also looked for under `$MIX_HOME/elixir/*/`.

## Required to build and run the fleet (observe)

| Tool | Proven (measured) | Declared in kit | Checker floor |
|---|---|---|---|
| Erlang/OTP | 27.3.4 (erts-15.2.7) | no OTP floor in any `mix.exs` | 27 (proven major; not a code declaration) |
| Elixir | 1.18.4, OTP-27 build | `fleet/mix.exs`: `~> 1.18`; ledger `~> 1.17` (fleet governs) | 1.18, below 2 |
| Mix | 1.18.4 (ships with Elixir) | — | 1.18, below 2 |
| Python 3 | 3.12.3 | no version declared; stdlib only, no `pyproject.toml`/requirements file | 3.12 (proven minor; older is untested, not known-broken) |
| PostgreSQL | 16.16 | no version in code; `RUN.md` says 16 | 16 |
| `cc` | 13.3.0 (Ubuntu GCC) | required: `exqlite` NIF, `force_build` shipped | presence only |
| `make` | GNU Make 4.3 | required, same reason | presence only |

Python runs `config/`, `installer/`, and this checker
(`#!/usr/bin/env python3`, standard library only). Release wrappers
are `#!/bin/sh`; `RUN.md` commands are bash. No Node.js, npm, or
other JavaScript toolchain is required anywhere in the kit — there
is no `package.json`. `git` (proof host 2.43.0) is not needed to
build or run observe: every `mix.lock` entry is a Hex package, and
the code shells out to `git` only on producing-executor paths that
observe never reaches. `openssl` appears only in an optional
make-a-secret-by-hand line in `RUN.md`; the installer generates the
secret without it.

## First-build fetch: Hex, Rebar3, dependencies

- Proven in the rehearsal cache: **Hex 2.8.0, Rebar3 3.28.0**.
  But `RUN.md` section 2 runs `mix local.hex --force` and
  `mix local.rebar --force`, which fetch **current, unpinned**
  versions — your first build may get newer ones, and the checker
  will say so (WARN, or FAIL under `--strict`). Nothing in the kit
  pins the installers themselves.
- Dependencies are pinned by lockfile, **not vendored**:
  `fleet/mix.lock` (55 Hex packages), `components/vaos-ledger/mix.lock`,
  `components/vaos-kernel/go.mod` + `go.sum`. The webhook endpoint
  has zero dependencies (no `go.sum`). A first fleet build therefore
  needs Hex network access or a pre-seeded Hex/Mix cache; this
  checker provides neither, and there is no fully offline first
  build without seeded caches. After that fetch, `HEX_OFFLINE=1`
  builds and tests offline, as the local proofs did.
- **The exqlite precompiler fetch, removed.** `exqlite` 0.44.0
  (locked; transitive via the `vaos_ledger` path dep, with
  `cc_precompiler` 0.1.11 / `elixir_make` 0.9.0 in `fleet/mix.lock`)
  defaults to downloading a precompiled SQLite NIF from a GitHub
  release at compile time when none is present — a non-Hex fetch
  `HEX_OFFLINE=1` does not govern. Verified against the locked
  package source: its `mix.exs` sets `make_force_build` from
  `Application.get_env(:exqlite, :force_build, false)`, and there is
  no environment-variable form of the key in this version. The kit
  therefore ships `config :exqlite, force_build: true` in
  `fleet/config/config.exs` (all environments): the NIF compiles
  locally from the locked Hex source, `cc`/`make` are required
  above, and a normal fleet build contacts no GitHub release.
  Deleting that line restores the download. The vendored ledger
  snapshot is upstream-unchanged, so building
  `components/vaos-ledger` standalone does not inherit the fleet
  config — add the same line to your own config there if you build
  it alone offline.

## Optional / component-specific

| Tool | Proven | Declared | Note |
|---|---|---|---|
| Go | 1.27.3 (kernel packaged and tested with it, `components/vaos-kernel/PROVENANCE.md`) | kernel `go 1.25.0`; webhook `go 1.23` | checker floor 1.25 (the higher declaration). Not needed for the fleet. |
| Kernel container | — | `golang:1.25-alpine` builder, `alpine:latest` runtime, compose `postgres:17`, `rabbitmq:3-alpine` | **Floating tags, unrehearsed**, and compose Postgres 17 is not the fleet's proven 16.16. The kernel is default-off; treat its container files as a starting point to pin and test, not a proven recipe. |

## Proof host only (not requirements)

Ubuntu 24.04.5 LTS, Linux x86_64, systemd 255, bash 5.2.21,
`/bin/sh` = dash. Other OSes, architectures, and systemd versions
are untested; the systemd proof's limits (disposable root, no
reboot test, no `postgresql.service` ordering) are in `RUN.md`
section 7 and `FINALIZATION.md`. A UTF-8 locale is needed
(`export LANG=C.UTF-8` if `locale` shows none).

## Install routes: proven vs merely available

Proven on the proof host: preinstalled/extracted tool trees put on
`PATH` (OTP, Elixir, Go), system Python 3.12.3, and PostgreSQL
16.16 binaries extracted from Ubuntu packages into a disposable
directory, run on loopback. That is the whole of the evidence.

**Unrehearsed, do not read as tested:** downloading or installing
the toolchain by any route; the `apt-get install postgresql-16`
system-cluster recipe and the Docker `postgres:16.16` recipe in
`RUN.md` section 3 (written carefully, never run as written);
asdf/mise; distro Elixir/Erlang packages; the kernel's Dockerfile
and compose file. Routes an operator may use, at their own
verification: OTP 27.3.4 from the official Erlang downloads,
Elixir v1.18.4 (OTP-27 build) from the Elixir releases, or
asdf/mise plugins pinned to the versions above.

No `.tool-versions` ships, deliberately: the exact plugin string
for the OTP-27 Elixir build (the `1.18.4-otp-27` style) was not
verified against any plugin here, and a pin file that does not
resolve is worse than none. Check what your plugin offers
(`asdf list all elixir 1.18`) and pin the table above yourself.

## Checksums: the gap, plainly

**This kit ships no toolchain checksums, and none were verified.**
No publisher checksum or signature for OTP, Elixir, Go, Python, or
PostgreSQL was checked when the proof host was staged or when this
document was written, and no checksum was fetched to write it.
Verify downloads against the publishers' own checksums or
signatures before trusting them. What is hashed in the kit:
component source snapshots (`SHA256SUMS.snapshot` in each
component) and dependency contents via the lockfiles above. The
toolchain itself is version-pinned here, not checksum-pinned.
