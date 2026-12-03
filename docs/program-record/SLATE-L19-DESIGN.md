# Slate Line 19 / Q-42 (`amcp-9b3f`) — Test Hygiene: Design

**Item:** Q-42 · closing-slate line 19 (`CLOSING-SLATE.md`), ruled QUEUE by Jay 2026-12-02 ("as recommended").
**Source record:** `BASELINE-23-TRIAGE.md`, test-defect + environment sections, proposed item 4.
**Census commit:** `65b5c2d` (current main). All claims below verified by `git show` / `git grep` / `git log` at that commit from `~/workspace/amcp-merge`; no checkout was switched, no branch created, no code changed, no WC run.
**Scope guard (hard):** TEST-ONLY. The build diff may touch only files under `test/` (including `test/test_helper.exs`). **Zero `lib/` changes.** Anything the census surfaced that would need a lib change is flagged out-of-scope (§5), never designed in.

**Headline:** 7 of the 23 baseline names measure broken tests or this VM's environment, not product. Three small test-side repairs retire all 7: baseline **23 → 16 names**.

---

## §0 Gate census — the Q-17 named-gate mechanism (shared by parts b and c)

`test/test_helper.exs` at `65b5c2d` is the single consumption point. Q-17 (backlog branch 5, merged at `73cb2ca`; closure in `RULINGS-2026-11-28.md`, backlog-phase entry) replaced inert tags and per-test skip hacks with **named gates consumed in `test_helper.exs` against the real environment**. The pattern, exactly as shipped:

1. A test or file declares a tag: `@tag :<gate>` (per-test) or `@moduletag :<gate>` (whole file).
2. `test_helper.exs` probes the environment **before** `ExUnit.start/1`; if the dependency is absent it `IO.puts` a line of the form `test gate: :<gate> excluded — <reason naming the missing dependency>` and prepends the tag to the `exclude` list passed to `ExUnit.start(exclude: exclude)`.
3. `mix test --include <gate>` overrides the exclusion for one run.

Gates declared and consumed at `65b5c2d` (all in `test_helper.exs`):

| Gate | Probe | Consumers at `65b5c2d` |
|---|---|---|
| `:skip_if_no_api_keys` | any of `ANTHROPIC_API_KEY` / `OPENAI_API_KEY` / `TOGETHER_API_KEY` set non-empty | `@moduletag` in `llm/pipeline_golden_test.exs`; `@tag` ×3 in `system4/anthropic_integration_test.exs` |
| `:requires_vsm_supervisor` | `Process.whereis(Cybernetic.VSM.Supervisor) != nil` (tree does not boot in minimal test mode; boots under `config/integration.exs`) | `@tag` ×2 in `vsm/system3/control_supervisor_test.exs` (lines 70, 286) |
| `:amqp_required` | one-shot `:gen_tcp.connect` to `AMQP_HOST` (default `localhost`) port 5672, 250 ms | `@moduletag` in `transport/amqp_flow_test.exs`, `integration/vsm_messaging_test.exs` |
| `:requires_otel_spans` | functional probe (Q-25, pattern carried by Q-30): in a fresh `Task`, `Cybernetic.Telemetry.OTEL.with_span/3` must yield `:otel_tracer.current_span_ctx() != :undefined` inside the block | `@moduletag` in `integration/otel_trace_propagation_test.exs` |

`:integration` is **not** a gate: it appears in no exclusion logic. `test_helper.exs` carries only the trailing comment `# Integration tests run via mix test --include integration` above `ExUnit.start/1` — a comment, not a mechanism. Seven files carry `@moduletag :integration`; in every other file a real named gate does the actual excluding (e.g. `otel_trace_propagation_test.exs` stacks `@moduletag :integration` on top of `@moduletag :requires_otel_spans`). `test/vsm/system1_message_handler_test.exs` is the only file whose **sole** tag is the inert one — that is part (b).

---

## §1 Part (a) — RouterTest `select_chain/2`: the tests were born stale; the chains are the intent

### Census (verified at `65b5c2d`)

- Code: `lib/cybernetic/vsm/system4/router.ex`, `base_chain_by_kind/1` (lines 88–96 at `65b5c2d`):
  - `:policy_review` → `[:anthropic, :openai, :ollama]`
  - `:code_gen` → `[:anthropic, :openai, :together]`
  - `:root_cause` → `[:anthropic, :openai, :together]`
- Tests: `test/cybernetic/vsm/system4/router_test.exs` asserts `[:anthropic, :ollama]`, `[:openai, :together, :anthropic]`, and `[:anthropic, :together, :openai]` respectively — disagreeing on all three.
- **Git history settles intent.** `git log --follow` on the test file returns exactly one commit: the initial commit `698d43d` — the test file has never been edited since. At `698d43d` the router already returned exactly today's three chains (verified by `git show 698d43d:…router.ex`), and the test file already disagreed with it in the same commit. `git log -S "base_chain_by_kind(:policy_review)"` shows the chain lines were introduced at `698d43d` and never changed. So there is no commit at which tests and code agreed: the expectations were born stale, not overtaken by a later chain change.
- **The code expresses the documented design:** the comment directly above `base_chain_by_kind/1` reads "Provider order is tuned for typical production quality/cost tradeoffs" (router.ex:86–87), and the Q-28 census treats these chains as standing. No record anywhere treats the test orderings as a spec.
- **No environment wrinkle:** `select_chain/2` passes through `select_chain_by_kind/1`, which prepends `:ollama` only when `prefer_local_ollama_first?/0` holds. In the test env that is deterministically false — `config/test.exs` sets `environment: :test` (the function requires `env == :dev` absent an explicit `:s4` config override; no config file in the tree sets `prefer_local_ollama_first`, verified by grep), and the `PREFER_LOCAL_OLLAMA_FIRST` env var can only force it further to `false`. The corrected expectations below are therefore stable in the suite's own environment, not host-dependent.

### Recommendation (one)

**Correct the three expectations (and their titles) to the shipped chains. No lib change; the chains do not move.**

### Exact changes — `test/cybernetic/vsm/system4/router_test.exs` only

| Test (current title) | Asserted now | Corrected assertion | Corrected title |
|---|---|---|---|
| "routes policy review to anthropic and ollama" | `[:anthropic, :ollama]` | `[:anthropic, :openai, :ollama]` | "routes policy review to anthropic, openai and ollama" |
| "routes code generation to openai and anthropic" | `[:openai, :together, :anthropic]` | `[:anthropic, :openai, :together]` | "routes code generation to anthropic, openai and together" |
| "routes root cause analysis to anthropic and openai" | `[:anthropic, :together, :openai]` | `[:anthropic, :openai, :together]` | "routes root cause analysis to anthropic, openai and together" |

Titles change with the assertions because the title is part of the baseline name and a title that names the wrong chain would keep lying after the assertion is fixed (decision D1). Nothing else in the file changes; the override-chain and default-chain tests already pass.

### Bar (a)

`router_test.exs` runs fully green in the ordinary minimal suite run (all describes, including the three corrected tests under their new titles), with no env vars set and no `--include` flags.

---

## §2 Part (b) — MessageHandlerTest: replace the inert `:integration` tag with the Q-17 named gate

### Census (verified at `65b5c2d`)

- File: `test/vsm/system1_message_handler_test.exs` (14 tests: 10 in `describe "handle_message/3"`, 4 in `describe "resource allocation"` — the triage's "17 sibling tests" does not match the file at `65b5c2d`; the verified count is 13 siblings).
- Line 12: `@moduletag :integration`. The moduledoc (lines 3–7) claims the tag means the tests "are tagged as :integration and excluded from minimal test mode." Per §0 that claim is false: nothing consumes `:integration`, so the whole file runs unguarded in minimal mode.
- Exactly one test depends on the full tree: **"handles operation messages"**. `MessageHandler.handle_operation/2` (`lib/cybernetic/vsm/system1/message_handler.ex:62–85`) returns `{:error, :supervisor_not_found}` when `Process.whereis(Cybernetic.VSM.System1.Operational)` is `nil`, honestly; `minimal_test_children/0` (`lib/cybernetic/application.ex:144–146`) does not boot it, so the test's `assert result == :ok` fails with left `{:error, :supervisor_not_found}`. The other 13 tests pass in minimal mode because no other message type checks `whereis(Operational)` (the operation test's own `forward_to_coordination/2` result is discarded — the supervisor check is the only full-tree dependency).
- The file's moduledoc also misstates the dependency as "AMQP publisher"; the actual dependency is the S1 Operational supervisor, i.e. the full VSM tree — which is precisely what the existing `:requires_vsm_supervisor` gate probes.

### Recommendation (one)

**Tag the one dependent test — not the file — with the existing `:requires_vsm_supervisor` gate; delete the inert `@moduletag :integration` and correct the moduledoc. No `test_helper.exs` change: the gate already exists, is already probed, and already prints its reason.**

Per-test tagging follows the in-tree precedent (`control_supervisor_test.exs` carries `@tag :requires_vsm_supervisor` on individual tests). File-level `@moduletag` is rejected: it would exclude 13 tests that pass in minimal mode, shrinking the ordinary suite — the Q-17/Q-30 doctrine is that coverage gained by narrowing the suite is a failure of the item, not a pass (decision D2).

### Exact changes — `test/vsm/system1_message_handler_test.exs` only

1. Delete line 12 (`@moduletag :integration`) and its comment.
2. Add `@tag :requires_vsm_supervisor` directly above `test "handles operation messages"`.
3. Rewrite the moduledoc: drop the `:integration` / AMQP-publisher claim; state that the operation-message test requires the full VSM supervision tree (S1 Operational) and carries the `:requires_vsm_supervisor` gate consumed in `test_helper.exs`, running under `config/integration.exs` or via `mix test --include requires_vsm_supervisor` in a full-tree boot.

### Bar (b)

- **Ungated (ordinary minimal run):** the file runs, 13 tests pass, the operation test is excluded, and the run output shows the existing gate line `test gate: :requires_vsm_supervisor excluded — Cybernetic.VSM.Supervisor is not running …`. Zero failures from this file.
- **Gated (full-tree run):** under `config/integration.exs` (or `--include requires_vsm_supervisor` with the full tree booted), the operation test runs and passes (`result == :ok` against a live Operational supervisor).

---

## §3 Part (c) — Wildcard-DNS SSRF names: a new probe-based named gate, per the triage's disposition

### Census (verified at `65b5c2d`)

- The three tests sit in `describe "prepare_request/2 DNS resolution options"` (`test/cybernetic/security/ssrf_test.exs:419–452`). All three share one premise: `definitely-not-a-real-domain-12345.invalid` does not resolve.
- On this VM the premise is environmentally false: the cell resolver is a wildcard. Re-verified during this census: `getent hosts definitely-not-a-real-domain-12345.invalid` returns a `198.18.x.x` address (the exact address varies between lookups — `198.18.38.83` in the triage, `198.18.219.44` in this census — so no design may key on the address, only on resolvability).
- The lib code is per spec and stays untouched: `SSRF.resolve_all_ips/1` (`lib/cybernetic/security/ssrf.ex:147ff`) resolves via `:inet.getaddrs(host, :inet)`; the `{:error, :dns_resolution_failed}` branch (ssrf.ex:113–114) fires only when resolution returns `[]`, which a wildcard resolver never produces for any name. The triage's disposition for these three names is explicit: "they belong behind the Q-17 environment gates, not in a failure constant."
- No existing gate fits: none of the four §0 gates probes DNS behaviour. A new gate is required — declared and consumed exactly where the Q-17 gates are.

### Recommendation (one)

**Add a fifth named gate, `:requires_non_wildcard_dns`, to `test_helper.exs`, probe-based on the tests' own canary host through the same resolver call the code under test uses; tag the three tests individually with `@tag :requires_non_wildcard_dns`. Zero lib change.**

### Exact changes

**1. `test/test_helper.exs`** — a new gate block in the Q-17 section, following the `:amqp_required` / `:requires_otel_spans` shape (probe → `IO.puts` reason → prepend to `exclude`):

- Probe: `:inet.getaddrs('definitely-not-a-real-domain-12345.invalid', :inet)` — deliberately the same call `SSRF.resolve_all_ips/1` makes, against the same canary host the three tests use, so the gate measures exactly the premise the tests depend on.
- If the probe returns `{:ok, [_ | _]}` (the name resolves → wildcard resolver), print `test gate: :requires_non_wildcard_dns excluded — <canary> resolves in this environment (wildcard DNS); the unresolvable-host SSRF tests require a resolver that returns NXDOMAIN/empty for nonexistent names` and add `:requires_non_wildcard_dns` to `exclude`.
- If the probe returns `{:error, _}` or `{:ok, []}`, the gate does not exclude: the tests run.
- `mix test --include requires_non_wildcard_dns` remains the one-run override, as with every Q-17 gate.

**2. `test/cybernetic/security/ssrf_test.exs`** — add `@tag :requires_non_wildcard_dns` directly above each of the three tests in the "DNS resolution options" describe ("blocks unresolvable hosts in prod by default", "allows unresolvable hosts in dev by default", "can force blocking unresolvable hosts in dev"). Per-test, not file- or describe-level: ExUnit has no describe tag, and the file's other ~40 tests pass on this VM and must keep running (same suite-narrowing doctrine as D2). No assertion in the three tests changes.

### Bar (c)

- **On this VM (wildcard resolver):** the three tests are excluded with the printed gate reason; `ssrf_test.exs` is otherwise fully green; zero failures from this file in the ordinary run.
- **On a non-wildcard resolver:** the probe does not exclude; the three tests run and pass unmodified. *Named limitation:* that second mode cannot be produced on this VM (its resolver is the wildcard), so the build's on-VM evidence is the exclusion mode plus the probe's own behaviour; the run-and-pass mode is verified wherever the suite next runs on a normal resolver — the same live-environment proof boundary the slate records at line 17. `--include requires_non_wildcard_dns` on this VM will run the tests and they will fail on the wildcard — that is the documented meaning of the override, not a bar failure.

---

## §4 Baseline accounting — 23 → 16

All seven names below are verbatim from `failures-baseline-23.txt` at the census commit. When all three parts land, each name retires for the stated reason and the canonical baseline file is rewritten as a 16-name file (same format, e.g. `failures-baseline-16.txt`), with the merge receipt naming the change — the Q-30 receipt pattern.

| # | Baseline name (verbatim) | Part | Retirement mechanism |
|---|---|---|---|
| 1 | `test select_chain/2 routes policy review to anthropic and ollama (Cybernetic.VSM.System4.RouterTest)` | (a) | Assertion corrected to the shipped chain; passes (under corrected title) |
| 2 | `test select_chain/2 routes code generation to openai and anthropic (Cybernetic.VSM.System4.RouterTest)` | (a) | Assertion corrected to the shipped chain; passes (under corrected title) |
| 3 | `test select_chain/2 routes root cause analysis to anthropic and openai (Cybernetic.VSM.System4.RouterTest)` | (a) | Assertion corrected to the shipped chain; passes (under corrected title) |
| 4 | `test handle_message/3 handles operation messages (Cybernetic.VSM.System1.MessageHandlerTest)` | (b) | Carries `:requires_vsm_supervisor`; excluded in minimal mode with printed reason, passes in full-tree mode — no longer a failure in either mode |
| 5 | `test prepare_request/2 DNS resolution options blocks unresolvable hosts in prod by default (Cybernetic.Security.SSRFTest)` | (c) | Carries `:requires_non_wildcard_dns`; excluded on wildcard resolvers, passes on normal resolvers |
| 6 | `test prepare_request/2 DNS resolution options allows unresolvable hosts in dev by default (Cybernetic.Security.SSRFTest)` | (c) | Same gate |
| 7 | `test prepare_request/2 DNS resolution options can force blocking unresolvable hosts in dev (Cybernetic.Security.SSRFTest)` | (c) | Same gate |

The remaining 16 names are the real-defect names owned by slate lines 1–3 (DynamicCollector/VSMBridge/S2-Coordinator seams and the archeology test repairs) — untouched by this item.

## §5 Out-of-scope flags (found by the census; NOT designed in, per the test-only mandate)

- **Tree-wide `:integration` cleanup.** Six other files carry the inert `@moduletag :integration` alongside working named gates. It is decorative there, not load-bearing; removing it tree-wide is a separate hygiene call, not needed to retire any of the 7 names. Not in this build.
- **No part of this census required a lib change.** The router chains are the documented intent (§1), the handler's `{:error, :supervisor_not_found}` is honest behaviour (§2), and `SSRF.resolve_all_ips/1` behaves per spec (§3). If the build disagrees, it stops and flags — it does not improvise a lib edit under this item.

## §6 Decisions for Jay's ruling

- **D1 — Router test titles change with the assertions** (the title is part of the baseline name; leaving "anthropic and ollama" over a three-provider assertion keeps a false name). *Recommended: yes.*
- **D2 — Part (b) gates per-test, not per-file** (13 sibling tests keep running in minimal mode; file-level gating shrinks the suite). *Recommended: per-test `@tag :requires_vsm_supervisor` on "handles operation messages" only.*
- **D3 — New gate name `:requires_non_wildcard_dns`**, probe = `:inet.getaddrs/2` on the tests' own canary host `definitely-not-a-real-domain-12345.invalid`, consumed in `test_helper.exs` in the Q-17 block. *Recommended: adopt as specified in §3.*
- **D4 — Scope guard:** the build diff touches only `test/cybernetic/vsm/system4/router_test.exs`, `test/vsm/system1_message_handler_test.exs`, `test/cybernetic/security/ssrf_test.exs`, and `test/test_helper.exs`; zero `lib/` files; the tree-wide `:integration` cleanup (§5) stays out. *Recommended: adopt.*

## §7 Build bars (all must hold at merge)

1. **Part (a):** `router_test.exs` fully green in the ordinary minimal run.
2. **Part (b), both modes:** minimal run — 13 pass, operation test visibly gate-excluded, zero failures; full-tree run — operation test runs and passes.
3. **Part (c), both modes:** this VM — 3 tests visibly gate-excluded with the printed reason, rest of `ssrf_test.exs` green; non-wildcard resolver — 3 tests run and pass (accepted as environment-bound evidence per §3's named limitation).
4. **Full suite:** failure set = the 16 remaining baseline names, zero new names, zero names retired beyond the 7 in §4; canonical baseline file rewritten 23 → 16 and named in the merge receipt.
5. **Diff audit:** no `lib/` file in the diff (D4).
6. **BOOT_OK** on the merged tree (the audit workspace `boot_check.exs` pattern: full non-minimal tree starts, soak, P0 supervisors alive).
