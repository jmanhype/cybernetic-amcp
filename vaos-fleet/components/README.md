# Bundled trust components

Vendored source snapshots, pinned by commit + SHA-256 manifest, so a
fresh self-hosted build never depends on a sibling checkout or on
reaching the upstream repositories. Each directory's `PROVENANCE.md`
is the authority (commit, tree, method, hashes, exclusions, license,
limits); `sha256sum -c SHA256SUMS.snapshot` inside each verifies the
snapshot files.

| Component | Pin | License | Seam |
|---|---|---|---|
| `vaos-ledger/` (Elixir) | `d49adf2cfe45acf9d49fc02cb6db75b24888a0aa`, canonical merged master, 88 files, no exclusions | MIT | Fleet path dep `../components/vaos-ledger`, `runtime: false` (never auto-started; trust loop default off) |
| `vaos-kernel/` (Go) | `b55995ba9d947b4e8e838dd9cc914c0d55aba44a`, **local unpushed branch — not a remote pin**, 92 of 112 tracked files (exclusions named in its PROVENANCE) | **GPL-3.0** | Separate binary (`go build ./cmd/kernel`), HTTP only, reached only when the trust loop is explicitly enabled |

Honest boundary: component **source** is offline; third-party
dependencies are pinned (`mix.lock`, `go.mod`/`go.sum`) but not
vendored, so a first build needs Hex / the Go module proxy or
pre-seeded caches. See each PROVENANCE for the air-gap recipe and the
packaging test receipts (ledger 438 tests, kernel 12 packages).
Nothing here enables anything: defaults stay off, promotion stays
human-only.
