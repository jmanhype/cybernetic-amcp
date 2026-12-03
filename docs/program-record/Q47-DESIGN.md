# Q-47 — `MIX_ENV=integration` boot defect: census & design

- **Queue item:** Q-47 (`amcp-693o`, `gov:open`, type bug, P2)
- **Authority:** created and censused under Jay's delegated decision authority (2026-12-03 03:10 CT) — Cosmo directed this item be queued and censused when the Q-42 build found the defect.
- **Source:** found-but-unscoped by the Q-42 build (2026-12-03, branch `fix/q42-test-hygiene`); Q-42 was test-only by contract and correctly left it unfixed.
- **Census base:** main `f31241b` (tree `58c0e90a`). Every claim below re-verified firsthand at that commit (`git show` / `git grep` at `f31241b`; the shared clone's checkout sits on a side branch and was not switched).
- **Status:** census/design only. Read-only on code. No build is authorized by this document.

## 1. The defect, verified

`MIX_ENV=integration mix test` (the repo's documented integration-test invocation — Makefile:39, `config/integration.exs:6`) cannot boot. It fails in **three layers**, in load order:

1. **Config load dies first.** `config/runtime.exs` computes two secrets with `case {config_env(), System.get_env(...)}` whose clauses cover only `:prod`, a binary value, or `env in [:dev, :test]`:
   - HMAC secret, runtime.exs:150–163 — under `:integration` with `CYBERNETIC_HMAC_SECRET` unset, no clause matches → `CaseClauseError` during config load, before the application starts.
   - `secret_key_base`, runtime.exs:228–241 — same shape: under `:integration` with `SECRET_KEY_BASE` unset (or set but < 64 bytes, which matches only the `:prod` clause) → `CaseClauseError`.
   (If both secrets happen to be set to valid values, the `{_, secret}` clauses match and this layer passes — the failure is then deferred to layer 3. The defect is unconditional in the default environment, conditional only on operator-supplied secrets.)
2. **The env value is overridden.** `config/config.exs` ends with `import_config "#{config_env()}.exs"`, so `config/integration.exs` loads and sets `environment: :test` (integration.exs:38). But `config/runtime.exs:359` then sets `environment: config_env()` — runtime config loads after env config — replacing it with `:integration`. The one line that would have made the env survivable is silently void.
3. **Boot validation has no clause for it.** `Cybernetic.Application.validate_configuration/0` (lib/cybernetic/application.ex:325–395) reads `:environment` and cases: `env when env in [:test, :dev]` → warn-only; `:prod` → required-secrets checks; **no catch-all**. With `:environment == :integration` the case raises `CaseClauseError` at application.ex:328, and `start/2` (which wraps the call in a `with :ok <-`) never gets a value to reject gracefully.

**Latent same-class sites** (unreachable today only because boot fails first — and a trap for any partial fix that patches layer 3 alone): two gateway plugs case on `:environment` in exactly the same exhaustive shape with no catch-all, per request — `lib/cybernetic/edge/gateway/plugs/circuit_breaker.ex:41` and `lib/cybernetic/edge/gateway/plugs/tenant_isolation.ex:29`. A grep for `case env` across `lib/` at `f31241b` returns exactly three sites: application.ex:328 and these two plugs. Every other `:environment` reader in `lib/` (≈15 sites) uses equality guards (`== :prod`, `!= :test`) and degrades instead of crashing.

**Internal contradictions** (the env's own config file does not survive contact with runtime.exs even where nothing crashes):

- runtime.exs:83 pins `transport: Cybernetic.Transport.AMQP` for any `config_env() != :test`, overriding integration.exs:36's `transport: Cybernetic.Transport.InMemory` — the file's central promise (full tree, in-memory transport) is void.
- runtime.exs:20 defaults the Repo database to `"cybernetic_#{config_env()}"` = `cybernetic_integration`, overriding integration.exs:66's `cybernetic_integration_test`.
- mix.exs:33–34 compiles `test/support` only under `:test` (`elixirc_paths(:test)`); under `:integration`, `mix test` compiles tests without the support modules they use.
- integration.exs:49–59 enables AMQP (`enabled: true`, `url: System.get_env("RABBITMQ_URL")` → nil when unset); combined with the runtime.exs transport pin, the "integration" boot would attempt the real AMQP transport with no URL — the AMQP layer reports itself not configured rather than connecting, but the file's stated design (InMemory) is not what would run.

**False record sites.** Q-42's `:requires_vsm_supervisor` gate text claims the full VSM tree "boots under config/integration.exs" (test/test_helper.exs:46–52; repeated in test/vsm/system1_message_handler_test.exs:8). It cannot — that claim describes the file's intent, not a working path. The gate itself is sound (it lifts when the Supervisor is running, however it got booted); only the comment's named mechanism is false.

## 2. Archaeology — what `:integration` was meant to be, and whether it ever worked

**It was never a working env at any commit in this repo.** All three mutually contradictory pieces date to the **initial commit `698d43d`** and are substantively unchanged since:

- `config/integration.exs` exists at `698d43d` already setting `environment: :test` (line 38 there, as now). Its only lifetime diff between `698d43d` and `f31241b` is one line — the Q-40 credential scrub removing the default AMQP URL.
- `validate_configuration/0` at `698d43d` already has the identical two-branch shape (`[:test, :dev]` guard + `:prod`, no catch-all).
- `config/runtime.exs` at `698d43d` already contains both `env in [:dev, :test]` secret-case fallbacks and the `environment: config_env()` line.

So the env was **born broken**: the author of integration.exs specified test semantics (`environment: :test`), the author of runtime.exs stamped the raw Mix env over it, and the boot validator never admitted a fourth value. No commit ever reconciled the three.

**What it was meant to be** (from integration.exs's own header and body): "full system integration tests with real services" — a test-mode variant that boots the **full** supervision tree (`minimal_test_mode: false`, vs test.exs's `minimal_test_mode: true`), with the InMemory transport, a dedicated database (`cybernetic_integration_test`, SQL Sandbox pool), AMQP enabled against a test exchange, Oban in `:inline` testing mode, PromEx disabled, telemetry on. I.e., `:test`'s semantics with the full tree up.

**What actually serves that purpose today:** the `:integration` **ExUnit tag**, not the Mix env. `test/integration/` suites and `@moduletag :integration` suites run under `MIX_ENV=test` with `--include integration` and the test_helper gates (Q-17/Q-30/Q-42 lineage); suites that need the full tree start it themselves under `:test` (Q-30's guarded `start_supervised!` pattern) or sit behind `:requires_vsm_supervisor`. CI's integration job (ci-cd.yml:202–239) runs `mix test --include integration` inside docker-compose — it never sets `MIX_ENV=integration`. Repo-wide, the env's only invocations are **Makefile:39** (`test-integration` target) and **integration.exs:6** (its own header). Zero live consumers; the one named invocation cannot ever have succeeded.

## 3. Gap set (for the build bar)

| # | Site | Gap |
|---|---|---|
| G1 | config/runtime.exs:150–163 | HMAC secret case: no `:integration` clause → `CaseClauseError` at config load (secret unset) |
| G2 | config/runtime.exs:228–241 | `secret_key_base` case: same (secret unset or short) |
| G3 | config/runtime.exs:359 | `environment: config_env()` overrides integration.exs:38's `:test` |
| G4 | lib/cybernetic/application.ex:328 | `validate_configuration/0` case has no catch-all → `CaseClauseError` |
| G5 | plugs/circuit_breaker.ex:41, plugs/tenant_isolation.ex:29 | Same exhaustive case, per-request; latent while G4 stands, live if G4 is patched alone |
| G6 | config/runtime.exs:83 vs integration.exs:36 | Transport pin overrides the file's InMemory transport |
| G7 | config/runtime.exs:20 vs integration.exs:66 | Repo database default overrides `cybernetic_integration_test` |
| G8 | mix.exs:33–34; test/test_helper.exs:46–52; test/vsm/system1_message_handler_test.exs:8 | `test/support` not compiled outside `:test`; two comment sites claim a boot path that does not exist |

Non-gaps checked and cleared: runtime.exs:96–105 AMQP case has a `{_, url}` catch-all; the Oban prod block (runtime.exs:54) and `start_permanent` (mix.exs:10) key on `== :prod` and are inert under `:integration`; children selection in `start/2` keys on `minimal_test?` and equality guards, not an exhaustive case.

## 4. Options

**A — Make `:integration` a real bootable env.** Add an `:integration` clause (or widen the guard) in `validate_configuration/0`; give both runtime.exs secret cases an `:integration` fallback (dev/test-style random/dev fallbacks); add `:integration` clauses to both plugs; carve `:integration` out of the runtime.exs:83 transport pin; resolve the G7 database-name conflict; add `elixirc_paths(:integration) -> ["lib", "test/support"]`; correct nothing in the comments (they become true). Price: ~8 touch points across 5 files, plus a standing boot-smoke obligation — and a full-services boot proof is beyond this VM (no RabbitMQ; the program's named live-environment limitation, closing-slate line 17). Ongoing tax: every future env-keyed case must remember a fourth env. Consumers after all that: still zero known — CI does not use it and no workflow names it.

**B — Strike the env.** Delete `config/integration.exs`; retarget the Makefile `test-integration` target to the mechanism that actually runs (`MIX_ENV=test mix test --include integration`, exactly CI's invocation); correct the two Q-42 comment sites to name the real lift path (full-tree boot under `:test` with minimal mode off / suites starting the tree themselves) instead of integration.exs; add a catch-all clause to `validate_configuration/0` returning `{:error, "unknown environment …"}` so any future phantom env fails at boot with a named error instead of a `CaseClauseError` — which also makes the G5 plugs safe by construction, since the boot gate runs before any request is served. The `:integration` tag, `test/integration/`, and all test_helper gates are untouched.

**C — Map `:integration` onto `:test`.** Make runtime.exs:359 (and the secret cases) translate `:integration` → `:test`. Dominated: Mix itself cannot be remapped — `config_env()` stays `:integration` for elixirc_paths, the database default, and the transport pin — so C needs most of A's edits anyway, and in exchange installs a permanent lie (`:environment` says `:test` while the Mix env is `:integration`) for the next reader to trip over.

## 5. Recommendation

**Option B — strike the env**, with the D3 catch-all rider. Reasoning:

1. **Born broken, never worked** — there is no behaviour to preserve and no user to break. Deleting a thing that has never once booted is not a removal of capability.
2. **Zero consumers.** CI, the suite, and every script use `:test` + the tag. The env's only invocation is a Makefile target that cannot have succeeded since the initial commit — the strongest possible evidence nobody runs it.
3. **Its own author specified `:test` semantics.** integration.exs:38 says `environment: :test`; the env was always a `:test` variant wearing a fourth name. The full-tree integration use case is already served under `:test` (tag + gates + per-suite tree starts).
4. **A buys a permanent fourth env for no user** and still cannot be proof-booted on this VM; **C is incoherent** (see above).
5. The D3 rider converts the whole defect class — any future unlisted env value, from any source — from a `CaseClauseError` into a named boot refusal, and closes G5 by construction rather than by editing two correct-for-reachable-envs plugs.

**WC: skip recommended** — the change is config/docs-scoped with one four-line lib clause, the census is execution-verified at `f31241b`, and the precedent (Q-30) conditionally skipped WC for a repair of exactly this size. If the ruling picks A instead, WC should run — A's semantics choices (secret fallbacks for a real-services env) are exactly what a refutation pass is for.

## 6. Decisions

- **D1 — Disposition:** strike the env (B) vs make it real (A) vs map it (C). **Recommend B.**
- **D2 — Makefile `test-integration`:** retarget to `MIX_ENV=test mix test --include integration` vs delete the target. **Recommend retarget** (preserves the documented workflow name; matches CI verbatim).
- **D3 — `validate_configuration/0` catch-all rider:** add `other -> {:error, "unknown environment #{inspect(other)} — expected :dev, :test, or :prod"}`. **Recommend yes** (one clause; closes the defect class and G5 by construction).
- **D4 — The two plugs (G5):** no change. **Recommend no change**, recorded: with D3, an unlisted env dies at boot before the plugs can serve; over the reachable env set (`:dev`/`:test`/`:prod`) their cases are exhaustive and correct.
- **D5 — Q-42 comment sites:** correct test_helper.exs:46–52 and system1_message_handler_test.exs:8 to stop naming config/integration.exs as a boot path. **Recommend yes**, text-only.
- **D6 — Non-scope:** the `:integration` ExUnit tag, `test/integration/`, and the test_helper gate machinery are **not** touched by any option. CI's inherited redness (Q-41's read) is likewise out of scope — CI never used this env.
- **D7 — WC:** skip under B; required under A. **Recommend skip** (contingent on D1 = B).

## 7. Diff bar (if D1 = B is ruled)

Files, and only these:

- `config/integration.exs` — **deleted** (80 lines).
- `Makefile` — 1 line (D2 retarget).
- `lib/cybernetic/application.ex` — +~4 lines, the D3 catch-all clause only; no other lib file changes.
- `test/test_helper.exs` — comment text only (D5).
- `test/vsm/system1_message_handler_test.exs` — moduledoc text only (D5).

Bars: (1) repo-wide grep after the build: zero `MIX_ENV=integration` and zero `config/integration.exs` references (repo only; audit-workspace records are history and keep theirs); (2) full suite vs `failures-baseline-0.txt` — zero attributable names, and the `:requires_vsm_supervisor` gate still excludes/lifts exactly as before; (3) BOOT_OK via the standard soak; (4) D3 proof — a probe that boots with `:environment` set to an unlisted value (e.g. `:bogus`) returns the named `{:error, …}` from `validate_configuration/0`'s path instead of raising `CaseClauseError`; (5) `mix format` clean on touched files.
