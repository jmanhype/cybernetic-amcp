# Provenance — vaos-kernel vendored snapshot (LOCAL, UNPUSHED upstream)

This directory is a filtered vendored source snapshot, added by the
VAOS Fleet closure/packaging build on 2026-12-10. It is not a
checkout: no `.git`, no history, no build output, no instance state.
Do not edit snapshot files in place; re-snapshot from a named commit
and regenerate the manifest instead.

**Upstream status, stated plainly:** the source commit is on a local
branch (`product/http-verify-registration`) that has **not been
pushed**. There is no remote ref to pin, and this snapshot must not be
described as one. If/when that branch is pushed or merged, re-snapshot
from the published commit and update this file; the manifest will show
exactly what changed.

| Field | Value |
|---|---|
| Upstream | `vaos-kernel`, local branch `product/http-verify-registration`, unpushed |
| Commit | `b55995ba9d947b4e8e838dd9cc914c0d55aba44a` |
| Commit subject / date | feat(kernel): HTTP token verify, agent registration, issuance audit ref / 2026-12-10T14:16:54+00:00 |
| Git tree | `ba62c987c63ed3758daf58e08c1967b613c01db6` |
| Method | `git archive --format=tar b55995ba9d947b4e8e838dd9cc914c0d55aba44a -- .` with the `:(exclude)` pathspecs below, extracted with `tar --no-same-owner` |
| Filtered archive SHA-256 (tar as produced) | `c0e1e7cfb6a412533fad21a67cf8dfec0cffdd6f315dfcdce863cd6f77a0655e` |
| Snapshot files | 92 of 112 tracked, 577,177 bytes (upstream tree: 27,683,042 bytes) |
| Manifest | `SHA256SUMS.snapshot` (the 92 snapshot files only; this file and the manifest are packaging additions, not upstream) |
| Manifest SHA-256 | `0dc55156cec249ade5e589f955a19c512e0026d26f7c009d83ad30f6fe00e738` |
| Verify | `sha256sum -c SHA256SUMS.snapshot` in this directory (92 OK at packaging time) |
| License | **GPL-3.0** (`LICENSE` present, README badge agrees; no separate copyright-holder line in `LICENSE` or source headers). Copyleft terms apply to any distribution of this component — a terms/legal review item before any sale, not resolved by packaging. |

## Exclusions (20 tracked files, by name — nothing silently dropped)

- `.mcp.json` — tracked local config; not product surface, excluded.
  Deployments supply their own configuration and secrets via env.
- `bin/kernel.exe` — 17,578,496-byte prebuilt Windows binary; the kit
  builds from source, never ships an unverifiable binary.
- `.DS_Store`, `internal/.DS_Store` — OS state.
- `docs/papers/` (10 PDFs), `docs/specs/` (2 files, third-party draft
  with third-party email addresses) — not build/run material.
- `docs/DEMO_STLOUIS.md`, `docs/demo_agent.py`, `docs/demo_mcp.py` —
  instance demo material (local ports, demo secrets, a provider-key
  reader); not product surface.
- `examples/mcp_configs.md` — contains the packager's local macOS
  account path (`/Users/<account>/...`, 5 occurrences).

Everything needed to build, test and run is present: `cmd/`,
`internal/`, `pkg/`, `proto/`, `go.mod`, `go.sum`, `Dockerfile`,
`docker-compose.yml`, `deployments/`, `.env.example` (keys and local
defaults only; secret entries commented), `scripts/`, remaining docs
and examples, CI workflow, `LICENSE`, `SECURITY.md`.

## Build recipe and dependency limits

- Go: `go.mod` says `go 1.25.0`, module name is the bare
  `vaos-kernel` (no host/account in the module path). Packaged and
  tested with go1.27.3. Dockerfile builder is `golang:1.25-alpine`.
- Deps (8 direct: golang-jwt v5.3.0, gorilla/websocket v1.5.3,
  lib/pq v1.11.2, modelcontextprotocol/go-sdk v1.4.1,
  rabbitmq/amqp091-go v1.10.0, x/crypto v0.31.0, grpc v1.68.1,
  protobuf v1.34.2; 9 indirect) are pinned in `go.mod`/`go.sum` but
  **not vendored**: there is no `vendor/` tree upstream or here. A
  first build needs the Go module proxy or a pre-seeded module cache.
  For an air-gapped build, run `go mod vendor` once while connected
  (measured at packaging: 1,028 files, ~20 MB — deliberately not
  committed into this kit), then build with `-mod=vendor GOPROXY=off`.
- Build: `go build -o kernel ./cmd/kernel`. Run config is env-only;
  see `.env.example`. The fleet reaches the kernel over HTTP only
  when the trust loop is explicitly enabled (default off); this
  snapshot changes no default.
- Test receipt at packaging (copy off the workspace mount,
  `GOPROXY=off` against the packager's pre-seeded module cache,
  proxies unset): `go test ./... -count=1` → **12 test packages ok,
  0 failures** (6 packages have no test files);
  `go build ./cmd/kernel` → exit 0. No live/DB/AMQP deployment tested
  in this pass.

## Leak scan

No local paths, instance repos/state, private keys, GitHub/AWS/sk-
token shapes, JWT-shaped strings, or phone numbers in the snapshot.
Secret-shaped assignments that remain are test fixtures
(`legacy_http_test.go`, `transport_test.go`, `scripts/agentic_jwt_smoke.py`
— all test/demo-labelled values) and one scope-string false positive
(`internal/agenticjwt/token.go`). Identity strings are legitimate
provenance: upstream repo/CI URLs and `vaos.sh` links in `README.md`,
and the public security-contact email in `SECURITY.md`. No instance
state, agent registry, audit log, or credential is included.
