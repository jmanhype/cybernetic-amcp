---
id: amcp-693o
title: "MIX_ENV=integration cannot boot — env-keyed cases have no :integration clause; the env was born broken at the initial commit"
status: closed
priority: 2
type: bug
assignee: cosmo
labels: [q-47, gov:closed]
created_at: 2026-12-03T11:11:22Z
created_by: cosmo
updated_at: 2026-12-03T12:49:30Z
content_hash: "sha256:5cfb4a9586e632e8fa08efb40e8d198a1e4532a9149e1be8123c3508a86a5e22"
closed_at: 2026-12-03T12:49:30Z
close_reason: "Merged and verified: main e28b747, #86 comment 7378892396"
---

## Description
AUTHORITY: created under Jay's delegated decision authority (2026-12-03 03:10 CT) — Cosmo directed this item be queued and censused when the Q-42 build found the defect. Census/design: Q47-DESIGN.md (audit workspace).

SOURCE: found by the Q-42 build (2026-12-03, branch fix/q42-test-hygiene) as a found-but-unscoped pre-existing defect; Q-42 was test-only by contract and correctly left it unfixed. Re-verified firsthand at main f31241b for this item.

FINDING: MIX_ENV=integration cannot boot, in three layers. (1) Config load dies first: config/runtime.exs:150-163 (CYBERNETIC_HMAC_SECRET case) and :228-241 (SECRET_KEY_BASE case) carry clauses only for :prod, a binary value, or env in [:dev, :test] — under :integration with either secret unset, the case raises CaseClauseError before the application starts. (2) config/runtime.exs:359 sets environment: config_env(), which loads after and overrides config/integration.exs:38's environment: :test with :integration. (3) Cybernetic.Application.validate_configuration/0 (lib/cybernetic/application.ex:325-395) cases on env in [:test, :dev] | :prod with no catch-all — CaseClauseError at :328. Latent same-class sites (unreachable only because boot fails first): gateway plugs circuit_breaker.ex:41 and tenant_isolation.ex:29 case identically with no catch-all. Further contradictions: runtime.exs:83 pins transport AMQP for any env != :test, overriding integration.exs's InMemory; runtime.exs:20 defaults the Repo database to cybernetic_integration, overriding integration.exs's cybernetic_integration_test; mix.exs:33-34 compiles test/support only under :test, so mix test under :integration lacks support modules.

ARCHAEOLOGY: config/integration.exs, validate_configuration/0, and the runtime.exs environment: config_env() line all date to the initial commit 698d43d in mutually contradictory form and are substantively unchanged since (integration.exs's only lifetime diff is the Q-40 credential scrub of its AMQP default URL). :integration was never a working env at any commit. The live integration-test mechanism is the :integration ExUnit tag under MIX_ENV=test (test/integration/, test_helper.exs gates, CI) — not this Mix env. The env's only invocations in the repo: Makefile:39 test-integration target and integration.exs's own header. Q-42's :requires_vsm_supervisor gate text (test_helper.exs:46-52, system1_message_handler_test.exs:8) claims the full tree 'boots under config/integration.exs' — false; it cannot.

NEXT ACTION: rule on Q47-DESIGN.md — census recommends Option B (strike the env: delete config/integration.exs, retarget the Makefile target to the tag mechanism, correct the two Q-42 comment sites, add a named-error catch-all to validate_configuration/0) over A (make it a real env) and C (map it onto :test). No build is authorized by this item's creation.

## Acceptance Criteria


## Design


## Notes


## History
- 2026-12-03T12:49:30Z status: open -> closed

## Links


## Comments

### 2026-12-03T12:09:22Z cosmo
BUILD COMPLETE (2026-12-03, under delegated authority): Option B built as designed (Q47-DESIGN.md, D1–D7; WC skipped per D7). Branch fix/q47-strike-integration-env, tip 4e5b93a, off main f31241b, worktree ~/workspace/amcp-wtq47. 3 conventional commits (d56d541 fix(app) catch-all; e92f67a chore(config) strike + Makefile retarget; 4e5b93a docs(test) gate text). Diff exactly the design's five-file bar: config/integration.exs deleted (-80), Makefile 1 line (MIX_ENV=test mix test --include integration, CI's exact invocation), lib/cybernetic/application.ex +3 (named-error catch-all in validate_configuration/0), test/test_helper.exs and test/vsm/system1_message_handler_test.exs comment/moduledoc text only. The :integration tag, test/integration/, and gate machinery untouched (D6); the two gateway plugs unchanged (D4 — closed by construction via the boot gate). Proof bars: (1) grep — zero MIX_ENV=integration and zero config/integration.exs references repo-wide (sole near-hit: a vendored tools/.roo rules file referencing src/config/integration.js, a JS path, not this config); (2) D3 proof — Application.start with :environment set to :bogus returns {:error, "unknown environment :bogus — expected :dev, :test, or :prod"}, no CaseClauseError (demonstrated twice, pre- and post-rebuild); (3) BOOT_OK, all six P0 checks ALIVE; (4) full suite 1,481 tests, 3 failures, 27 excluded — ZERO attributable names vs failures-baseline-0.txt; all 3 failures controlled documented flake families (VSMPathTest function_exported? load-order artifact — pristine-tree control under matched compile state reproduces it identically; AuthConcurrencyTest load flake — isolation pass; CoordinatorTransportDispatchTest span test — Q-45 order-dependence, seed-1 isolation 10/10). Failure list failures-q47-branch.txt. Reproduction on pristine: MIX_ENV=integration mix run dies at config load — CaseClauseError {:integration, nil} at config/runtime.exs:150, exactly the design's layer 1. Environment disclosure: a VM replacement wiped /var/tmp mid-verification (first full-suite run killed); Postgres 16 + pgvector 0.6.0 re-provisioned identically under /var/tmp/pg16 (cybernetic_test + vector, 15 migrations), build copy rebuilt, all edits re-applied byte-identically (hash-verified), and every proof bar re-run on the rebuilt tree. NOT merged, NOT pushed — merge is a separate verified step. Q-47 stays OPEN pending that merge. Authority: Jay's delegated decision authority (2026-12-03 03:10 CT) — Cosmo approved Option B + build under the delegation.

### 2026-12-03T12:49:30Z cosmo
MERGED 2026-12-03 (final sequence 2/4) under Jay's delegated decision authority (2026-12-03 03:10 CT): fix/q47-strike-integration-env @ 4e5b93a merged --no-ff onto 4459fd7 -> main e28b747 (tree 289a15a), remote-verified. Diff exactly the branch's 5 files (+9/-85); composition check passed (application.ex:395 catch-all). Named-error proof re-demonstrated on merged tree (bogus env -> named error, no CaseClauseError); grep bars clean. Full suite 1,481 tests, 3 failures, 27 excluded — zero attributable names vs baseline-0; extras flake-controlled (RouterFallback isolation 14/14; VSMPath reconnection = function_exported? load-order artifact, pristine-tree control at 4459fd7 reproduces identically). BOOT_OK. Receipt: issue #86 comment 7378892396. Failure list failures-q47-merge.txt.
