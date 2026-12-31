# Provenance — vaos-ledger vendored snapshot

This directory is a vendored source snapshot, added by the VAOS Fleet
closure/packaging build on 2026-12-10. It is not a checkout: there is
no `.git`, no history, no build output, no `deps/`, and no instance
state. Do not edit snapshot files in place; re-snapshot from a named
upstream commit and regenerate the manifest instead.

| Field | Value |
|---|---|
| Upstream | `vaos-ledger` (canonical merged `master`) |
| Commit | `d49adf2cfe45acf9d49fc02cb6db75b24888a0aa` |
| Commit subject / date | Merge pull request #1 from jmanhype/program/proper-and-whole / 2026-12-09T12:37:46-06:00 |
| Git tree | `ae51e2ab5f14bc3ae05b00c5f7ea76f68a6d6c11` |
| Method | `git archive --format=tar d49adf2cfe45acf9d49fc02cb6db75b24888a0aa` (tracked files only, no exclusions), extracted with `tar --no-same-owner` |
| Archive SHA-256 (tar as produced) | `c5e11e2cfd744adc8449a9ee1f8f65dd275456ac5fd3bf0893b5fbcd32b040bb` |
| Snapshot files | 88, 657,258 bytes total |
| Manifest | `SHA256SUMS.snapshot` (the 88 snapshot files only; this file and the manifest itself are packaging additions, not upstream) |
| Manifest SHA-256 | `7460a202098e9da31323759dfa7b393688c34c97c53468fcde9e9320b95ae0af` |
| Verify | `sha256sum -c SHA256SUMS.snapshot` in this directory (88 OK at packaging time) |
| License | MIT, `LICENSE` present (Copyright (c) 2026 Straughter Guthrie) — the notice must stay with copies |

Why vendored, not a git/Hex pin: the kit is self-hosted and must build
without reaching the upstream repo (and without any sibling checkout
on the packager's machine). A pinned git ref still needs network and
repo access at first build; the package is not on Hex. The snapshot
plus manifest gives the same immutability with no fetch.

## Dependency and seam notes (honest limits)

- The snapshot's own `mix.exs` is upstream-unchanged: Elixir `~> 1.17`,
  deps `jason ~> 1.4`, `exqlite ~> 0.22` (locked 1.4.4 / 0.44.0 in the
  snapshot `mix.lock`; `ex_doc` is dev-only). Third-party Hex deps are
  **not** vendored here: a first build needs Hex access or a pre-seeded
  Hex cache/`deps/`, and `exqlite` builds a SQLite NIF. In the fleet
  build, shipped `config :exqlite, force_build: true` makes that a
  local C compiler + make build, never exqlite's default
  GitHub-release precompiler download; this snapshot is
  upstream-unchanged, so a standalone ledger build needs the same
  line in your own config to avoid that download. Source-offline is
  not deps-offline.
- Fleet seam (load-bearing): the fleet consumes this as
  `{:vaos_ledger, path: "../components/vaos-ledger", runtime: false}`.
  `runtime: false` means the ledger OTP application is never
  auto-started; the fleet starts its GenServer under fleet supervision
  only when the trust loop is explicitly enabled (default off).
- Leak scan at packaging: no local paths, instance repos/state,
  private keys, token shapes, emails, or phone numbers. The only
  identity strings are legitimate provenance: the MIT copyright name
  in `LICENSE`, one upstream clone URL and one `vaos.sh` link in
  `README.md`.
- Test receipt at packaging (copy off the workspace mount, OTP
  27.3.4 / Elixir 1.18.4, `HEX_OFFLINE=1`, deps supplied from the
  packager's already-fetched checkout because the offline Hex
  registry cache lacked `jason`): `mix test` → **438 tests,
  0 failures**. Pre-existing upstream warnings only.
