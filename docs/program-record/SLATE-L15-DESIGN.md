# Q-40 (amcp-u35q) — Credential-Reuse Scrub: Census & Design

**Slate lines 15 + 20 (line 20 folded into line 15's pass), ruled QUEUE by Jay 2026-12-02 ("as recommended"). Census taken read-only at main `65b5c2d` in `~/workspace/amcp-merge` (checkout not switched, no branch, no code changed).**

**Value-handling rule (absolute):** the credential value is never reproduced in this document or any program record. It is referred to only as **"the scrubbed AMQP credential string."** The census was performed by exact-literal `git grep` at `65b5c2d`, with the literal recovered programmatically from the `bda86eb` scrub diff and matched lines redacted before reading.

---

## 1. Verified census — the scrubbed AMQP credential string at `65b5c2d`

**Slate's count CONFIRMED and refined: 13 files, 22 matching lines, 24 literal occurrences.** (The slate counted files only; the line/occurrence split below is new. `site/search/search_index.json` holds 3 occurrences on a single line, which is why occurrences exceed matching lines.)

| # | File | Occ. | Lines | Classification | Role of the string there |
|---|------|------|-------|----------------|--------------------------|
| 1 | `start.sh` | 4 | 4, 5, 6, 7 | Script — dev bootstrap / local config source | The working local password source: Postgres password inside `DATABASE_URL` (L4), `POSTGRES_PASSWORD` (L5), Redis password inside `REDIS_URL` (L6), `REDIS_PASSWORD` (L7) |
| 2 | `lib/cybernetic/health/monitor.ex` | 1 | 272 | **Live lib code** | Redis health-check fallback: `check_redis/0` retries `redis_ping(password: <literal>)` when the no-password PING fails (Q-26 §3.3 branch) |
| 3 | `docs/DEPLOYMENT.md` | 1 | 145 | Docs | Grafana login instruction (also a line-20 site, §3) |
| 4 | `docs/DEPLOYMENT_PROOF.md` | 2 | 43, 146 | Docs | Grafana access notes (also line-20 sites, §3) |
| 5 | `scripts/prove/prove_live_deployment.exs` | 1 | 172 | Script — deployment proof | Printed Grafana access line |
| 6 | `scripts/test/test_integration.exs` | 1 | 45 | Script — standalone integration check | Redis password argument to `Redix.start_link` (localhost) |
| 7 | `scripts/test/verify_all_100.exs` | 3 | 101, 133, 222 | Script — verification | Redis password (config L101, `redis://` URL L133); Grafana Basic-auth header (L222) |
| 8 | `scripts/test/verify_deployment.exs` | 1 | 88 | Script — verification | Redis password argument to `Redix.start_link` |
| 9 | `scripts/test/verify_final.exs` | 3 | 16, 114, 174 | Script — verification | Grafana Basic-auth header (L16, L114); printed Grafana access line (L174) |
| 10 | `scripts/test/verify_full_integration.exs` | 1 | 110 | Script — verification | Redis password argument to `Redix.start_link` |
| 11 | `site/DEPLOYMENT/index.html` | 1 | 1737 | Generated artifact | Built copy of `docs/DEPLOYMENT.md` |
| 12 | `site/DEPLOYMENT_PROOF/index.html` | 2 | 1265, 1365 | Generated artifact | Built copy of `docs/DEPLOYMENT_PROOF.md` |
| 13 | `site/search/search_index.json` | 3 | 1 (single line) | Generated artifact | Search index aggregating both docs pages |

**Totals by classification:** live lib code 1 file / 1 occ · dev bootstrap script 1 file / 4 occ · prove/test/verify scripts 6 files / 10 occ · docs 2 files / 3 occ · generated site artifacts 3 files / 6 occ.

**Negative space (verified zero at `65b5c2d`):** no occurrences in `test/` (the ExUnit suite), `config/`, or `docker/`. The earlier scrubs hold where they landed: `bda86eb`/`d765602` removed the string from the `config/runtime.exs` AMQP fallback, and `99b347a` (Q-14) made `docker/docker-compose.yml` fail closed — RabbitMQ, Postgres, Redis, and Grafana passwords are all `${VAR:?…must be set}` there. What remains is everything those two passes did not touch: one live lib fallback, the local-dev bootstrap that still *sets* the string as the working password, the verify/prove scripts that authenticate with it, and the docs/generated site that publish it.

**Cross-service reuse (the slate's core point, confirmed):** the same string serves as the AMQP credential (historical, scrubbed), the Redis password, the Postgres password, and the Grafana admin password across the files above. It is one shared dev default for four services, not four separate defaults.

## 2. What breaks if the string is replaced

- **Live lib code (`monitor.ex`)** — replacing the literal with an env lookup changes health-check semantics, correctly: the password branch would try the *actually configured* Redis password instead of the published default. Replacing it with a clearly-dev-only placeholder preserves today's false-negative shape: against any Redis whose `requirepass` is a real (rotated) password, the branch fails and `check_redis/0` reports `:unhealthy` for a healthy server. If no env password is configured, the password branch must be skipped explicitly (no-password attempt only) — that behaviour change must be written into the Q-26 comment block at `monitor.ex:262-270`, not left implicit.
- **`start.sh`** — this file is the source that makes the string a *working* password for local Postgres/Redis. Fail-closed env references (`${POSTGRES_PASSWORD:?…}`, `${REDIS_PASSWORD:?…}`, with `DATABASE_URL`/`REDIS_URL` built by interpolation — the pattern `start.sh:3` already uses for `AMQP_URL`) break zero-config local boot: the operator must now export two variables. That is the intended cost, and it matches the compose pattern Q-14 already established. One consistency trap: Postgres only applies `POSTGRES_PASSWORD` when its data volume is first initialised, so a changed value will not match an existing local volume until the volume is reset or the password is altered in the database — the build's notes must say so, or the first post-scrub boot looks like a regression.
- **Verify/prove scripts (6 files)** — these authenticate to local Redis and Grafana with the string. Env-sourcing them (`REDIS_PASSWORD` / `GRAFANA_PASSWORD`, fail-fast with a clear message when unset) breaks nothing when the operator's env matches the running stack; it breaks them *loudly* (refuse to run) when it doesn't — preferable to today's silent property that they only ever pass against a stack still using the published default. A dev-only placeholder in the scripts would keep them passing against exactly the insecure configuration the scrub exists to retire.
- **Docs (2 files)** — nothing executes; replacement is pure correctness (§3).
- **Generated site (3 files)** — not a source of truth. Hand-editing the HTML/JSON would be overwritten by the next docs build; the build must regenerate `site/` from the corrected docs (or remove the stale pages), because the verification grep (§5) covers `site/` too.

## 3. Line 20 — the Grafana "admin/[REDACTED — Q-40 scrubbed default]" doc sites

Verified exactly three doc sites at `65b5c2d` (plus their generated copies in `site/DEPLOYMENT/index.html:1737`, `site/DEPLOYMENT_PROOF/index.html:1265,1365`, and `site/search/search_index.json`):

- `docs/DEPLOYMENT.md:145` — "Login with admin/[REDACTED — Q-40 scrubbed default] (change in production!)"
- `docs/DEPLOYMENT_PROOF.md:43` — Grafana access line, admin/[REDACTED — Q-40 scrubbed default]
- `docs/DEPLOYMENT_PROOF.md:146` — Grafana dashboards line, admin/[REDACTED — Q-40 scrubbed default]

**The docs are simply wrong for the shipped stack, not describing a live default:** since `99b347a` (Q-14), `docker/docker-compose.yml:90` sets `GF_SECURITY_ADMIN_PASSWORD: ${GRAFANA_PASSWORD:?GRAFANA_PASSWORD must be set}` — compose refuses to start Grafana without an operator-supplied password, and no literal default exists anywhere in the deployment path.

**Correct doc text (all three sites, same shape):** log in as user `admin` with the password supplied via the `GRAFANA_PASSWORD` environment variable at first Grafana start (compose maps it to `GF_SECURITY_ADMIN_PASSWORD`); no default password is shipped or documented. The text should also note that Grafana applies the env admin password only when its database is first initialised — changing `GRAFANA_PASSWORD` afterwards does not reset an existing admin password (use `grafana-cli admin reset-admin-password` or reset the Grafana volume). No literal credential appears in the corrected text.

## 4. Rotation judgement

**The string is a known-public dev default, not a unique secret — and that makes rotation more necessary, not less, wherever it is actually in use.**

- The string is a short, generic, dictionary-class placeholder word. It was never a generated secret with entropy to protect.
- It shipped in a **public repository** (GitHub, `jmanhype/cybernetic-amcp`), in published deployment docs, and in the generated public docs site — and it remains in git history at and before `bda86eb` regardless of any tree scrub. **Plainly: the string must be treated as publicly known, permanently. Scrubbing the tree stops future publication; it does not and cannot un-publish it.**
- Therefore: **rotation is required on any deployment where this string is the actual live password** for RabbitMQ, Redis, Postgres, or Grafana — anyone who has ever seen the repo knows it. Because the census shows the string was *reused across all four services*, a single live use taints every other service where it was reused on the same deployment.
- For purely local, throwaway dev stacks (localhost-only containers with no data worth protecting), "rotation" is discharged by the scrub itself: the new env values the operator sets when the scrub lands *are* the rotation. No separate ceremony is verifiable from this VM — per slate line 17, no live broker/provider environment exists here — so live-deployment rotation is an operator attestation item (decision D1), not a build-verifiable bar.
- **History rewrite is NOT recommended** (decision D5): rewriting public history would break the commit hashes the program's receipts cite throughout, and cannot retract copies already fetched. The defence is rotation, not rewrite.

## 5. Scrub design

Replacement shape per classification:

| Class | Files | Replacement shape |
|---|---|---|
| Live lib code | `lib/cybernetic/health/monitor.ex` | Password branch reads the configured credential at call time: parse `REDIS_URL` if set (precedent: `lib/cybernetic/edge/gateway/controllers/health_controller.ex:180-183` already keys off `REDIS_URL`), else `REDIS_PASSWORD` env; if neither is set, skip the password branch. Update the Q-26 §3.3 comment block to state the new source. ~10–15 lines. |
| Dev bootstrap script | `start.sh` | Four literals → fail-closed `${POSTGRES_PASSWORD:?…}` / `${REDIS_PASSWORD:?…}` exports; `DATABASE_URL` and `REDIS_URL` built by interpolation from those vars (mirrors the existing `AMQP_URL` pattern at `start.sh:3`, and compose's `:?` pattern from Q-14). ~6 lines changed, plus a note on the Postgres volume-init trap (§2). |
| Verify/prove scripts | 6 files under `scripts/prove/`, `scripts/test/` | Redis password from `REDIS_PASSWORD` env, Grafana credentials from `GRAFANA_PASSWORD` env, fail-fast with a clear "set X" message when unset (these scripts already run against an operator-started stack). ~3–6 lines per file, ~25–35 lines total. Printed Grafana access lines drop the credential entirely ("Grafana: http://localhost:3000 (admin, password = $GRAFANA_PASSWORD)"). |
| Docs | `docs/DEPLOYMENT.md`, `docs/DEPLOYMENT_PROOF.md` | Env-driven text per §3; no literal. ~3 lines. |
| Generated site | `site/**` (3 affected files) | Regenerate from corrected docs as part of the build; do not hand-edit. 0 hand-written lines (see D3 if the docs toolchain is unavailable in the build environment). |

**Priced build:** 10 hand-edited source files (1 lib, 1 shell script, 6 scripts, 2 docs) + site regeneration; **≈50–70 hand-changed lines total**; one branch, one small build — the same scale class as Q-14 / slate line 9.

**Verification bars (all required):**
1. Tree-wide exact-literal `git grep` at the new HEAD returns **zero occurrences**, including `site/` and `start.sh`.
2. Tree-wide grep for the Grafana doc literal (§3) in `docs/` returns zero.
3. `bash -n start.sh` clean; a sourced dry run with the env vars unset fails closed with the `:?` message, and with them set produces `DATABASE_URL`/`REDIS_URL` containing the operator values (asserted programmatically, values not printed).
4. Honest test baseline unchanged: no new failures beyond the standing baseline names; `Health.Monitor` redis-check behaviour covered for both branches (env password set / unset) if the build adds the unit test in D2's scope.
5. Docs diff read-back: the three Grafana sites carry the §3 env-driven text and no literal.

## 6. Decisions list

- **D1 — Live-deployment rotation attestation.** The build can only scrub this tree. Jay/operator to attest (or rule out of scope on the line-17 ground that no live deployment exists) that any real deployment using the string as a live password for any of the four services has been rotated. *Recommendation: record the attestation question on the item; do not block the scrub on it.*
- **D2 — `monitor.ex` no-env behaviour.** Skip the password branch when no Redis password is configured (recommended), vs. keep a dev-only placeholder branch (rejected in §2 — preserves a false-negative health check and keeps a published string load-bearing in lib code).
- **D3 — `site/` regeneration route.** Regenerate via the docs toolchain if available in the build environment; if it is not, rule explicitly: remove the stale generated pages vs. accept a hand-scrub of generated files as a one-off. *Recommendation: regenerate; removal second; hand-edit last.*
- **D4 — `start.sh` posture.** Fail-closed `:?` env references (recommended — matches the Q-14 compose precedent) vs. a clearly-labelled dev-only placeholder default (keeps zero-config boot, keeps a shared default password working by design).
- **D5 — Git history.** No history rewrite (recommended, §4); exposure is answered by rotation.
- **D6 — Script failure mode.** Fail-fast when `REDIS_PASSWORD`/`GRAFANA_PASSWORD` is unset (recommended) vs. skip the affected checks silently (rejected — silent skips are the counterfeit shape this program eliminates).

## 7. Status

Census complete; Q-40 (`amcp-u35q`) stays **OPEN** pending the priced build above. No code was changed by this census.
