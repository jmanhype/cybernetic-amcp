# Mop-Up Phase Design — The Six Verified Leftovers

**Numbering, stated once:** this is the **mop-up phase** — it has no cluster number and no place in the original build order. Its charter is not an intent cluster; it is §0 of `CLOSING-AUDIT-2026-11-29.md`: the six claims that failed verification against the finished tree. The remediation (Phases 0–5) is complete and its claims sustained; this phase exists because the closing audit proved six specific dishonesties survive it, and the first of them is being served to external clients today.

**Repo:** jmanhype/cybernetic-amcp @ `07d0c17` (tree `34d9ad9f`, verified in the `amcp-merge` worktree before census — the shared clone's checkout was not used)
**Date:** 2026-11-29 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.
**Charter:** CLOSING-AUDIT-2026-11-29 §0 items 1–6. Every item below was re-verified against the code at `07d0c17` for this design; where my verification differs from the closing audit's framing, the difference is stated in §0.7 and priced into the design — three of the six items are not quite the shape the audit reported.

---

## 0. What is actually there at `07d0c17` (the ground this design stands on)

### 0.1 Item 1 — DatabaseTool: the whole `analyze` operation is fabricated, not one function

The closing audit named `calculate_metrics/2` (`mcp/tools/database_tool.ex:380-384`): every requested metric maps to `:rand.uniform(100)`. Verified — and the fabrication is wider than the audit's framing. `perform_operation("analyze", …)` (`:233-247`) returns, in full:

- `row_count: 10000` — a hard-coded constant;
- `size_bytes: 1_048_576` — a hard-coded constant;
- `metrics: calculate_metrics(table, metrics)` — random values;
- `statistics: %{mean: 42.5, median: 40, std_dev: 12.3}` — hard-coded constants with no referent (mean *of what* is never specified; the operation takes no column).

**The served path.** `DatabaseTool` is registered in the oh-my-opencode MCP provider (`integrations/oh_my_opencode/mcp_provider.ex`) as four served tools — `database.query`, `database.schema`, `database.transaction`, `database.analyze` — the same served `/mcp` catalog the MCP surface census found disjoint-but-live. `database.analyze` requires read authorization and takes `{table, metrics}` where `metrics` is a free-form list of strings with **no defined vocabulary**: the one test passes `["row_count", "size", "indexes"]` and any string at all is answered with a random number. An external client asking for `"replication_lag"` receives a plausible float. That is the counterfeit shape in its purest form, and it is the only one in the tree that is *served*.

**What the tests assert.** `database_tool_test.exs` "analyzes table metrics" asserts types only — `is_integer(row_count)`, `is_map(metrics)`, `is_map(statistics)`. It certifies the shape of the fabrication and passes in this environment (DatabaseToolTest contributes zero names to the 27-name env baseline). The test is part of the defect: it would pass against any values whatsoever.

**What honest data exists.** The same module already executes real SQL through `Cybernetic.Repo`/Postgrex with tenant scoping, read-only enforcement, and a 15 s query timeout (`query_with_tenant/2`, `execute_query/2`). Everything an honest `analyze` needs is reachable through that exact path, with no new dependency:

| Claimed field | Honest source | Verdict |
|---|---|---|
| `row_count` | `SELECT count(*) FROM <table>` (exact) | computable |
| `size_bytes` | `pg_total_relation_size(<table>)` (table + indexes + toast) | computable |
| metric `"size"` | `pg_relation_size` / `pg_total_relation_size` / `pg_indexes_size` | computable |
| metric `"indexes"` | count + names from `pg_indexes` | computable |
| metric `"row_count"` | as above | computable |
| metric `"estimated_rows"` | `pg_stat_user_tables.n_live_tup` (planner estimate, labelled as such) | computable, must be labelled an estimate |
| metric `"seq_scans"` / `"index_scans"` | `pg_stat_user_tables.seq_scan` / `idx_scan` | computable |
| `statistics.mean/median/std_dev` | **none** — no column is named; a table-level mean is meaningless | **no honest source as specified** |
| any other metric string | **none** | must stop being answered |

Per-column statistics do exist (`pg_stats`: `avg_width`, `n_distinct`, most-common values per column) — a real per-column summary is computable, but it is a *different result shape* from the fabricated block, and §1 prices it as an option, not a silent substitution.

### 0.2 Item 2 — S4 Service masked success: a contract defect with no live production victim (yet)

Verified at `vsm/system4/service.ex:57,68`: when the Service process is not running, `route_episode/1` and `analyze_episode/1` catch the `:noproc` exit and return `{:ok, %{provider: :null, content: "Service not available", episode_id: …}}`. Three census facts price the blast radius honestly:

1. **The Service is booted in production** (`application.ex:219`), so the masked path fires only in degraded or partial-boot states — it is not a live production flow today.
2. **No production caller consumes either function.** Grep over `lib/`: the only production callers of `System4.Service` are of `stats/0` (health collector, health monitor, S3's audit report). The episode path in production runs through LLMBridge/CentralAggregator, not `Service.analyze_episode`. Callers of the two masked functions are tests: `budget_choke_point_test.exs` (which asserts the *in-process* path already returns an honest `{:error, message}` on budget denial) and `s4_multi_provider_test.exs` (cases on `{:ok, analysis}` from a live service). **No test asserts the masked shape** — nothing certifies it, so nothing breaks by removing it.
3. **The masked shape is indistinguishable from a legitimate result.** `{:ok, %{provider: :null, …}}` is also what an explicitly configured Null provider chain returns — the honest path the C12 fix preserved ("Null is reachable only via an explicit chain override"). The mask therefore doesn't just hide an outage; it makes an outage *look like a deliberate routing decision*. That, not caller breakage, is the defect.

Two precisions the design keeps: the catch matches `{:noproc, _}` only — a call *timeout* exit is not caught today and propagates, and the fix must not widen the catch. And the same file already contains the honest precedent: `stats/0`'s catch returns `%{error: "Service not running"}`.

### 0.3 Item 3 — Audit sanitizer: any struct crashes the log, not just DateTime

Verified at `audit/log.ex` (the `json_safe/1` clauses, ~:657-671): the first clause matches `is_map(term)` and runs `Map.new/2` over the value. **Every struct is a map**, so every struct value in a payload enters that clause — and structs do not implement `Enumerable`, so `Map.new/2` raises `Protocol.UndefinedError`. The closing audit proved the DateTime instance by execution; the defect class is *all structs*: `%Date{}`, `%Time{}`, `%NaiveDateTime{}`, `%Decimal{}` (present via Ecto, from `numeric` columns), Ecto schema structs, `%Episode{}`, any `%URI{}`/`%Regex{}` a writer embeds. `record/2` has **47 call sites** in `lib/`; Phase 3 branch 4's projection workaround protects its own call sites only. Because `record/2` is a cast, the raise lands inside the Audit.Log process — the system's witness crashes on the payloads most likely to contain timestamps, which is to say the payloads most worth witnessing.

The fix must respect the sanitizer's stated invariant (its own comment): *the hash is computed over the sanitized form, and JSON-decoding a stored line reproduces it exactly.* Any struct conversion must therefore be deterministic and decode-stable: a value that sanitizes to X must JSON-decode back to X. That rules in string forms and plain-map forms with JSON-native leaves; it rules out anything whose decode differs (e.g. a map with atom keys at depth, or a float NaN).

### 0.4 Item 4 — SemanticContainer mutations: an unconsumed API with a ready-made write path

Verified at `content/semantic_container.ex:265,281,302`: `update_metadata` merges into ETS only; `attach_capabilities` likewise; `set_policy` likewise. Post-create changes are lost on restart — the Phase 4 orphan defect in miniature, exactly as the closing audit said. Two census facts change the pricing:

1. **The three functions have zero callers — in `lib/` and in `test/`.** No production code and no test exercises them. The blast radius of changing their behaviour is nil in-tree; the cost is that the branch must write the tests from nothing (there is no existing test to extend), including the restart-survival bar.
2. **The write-through machinery already exists and is shaped for reuse.** Create persists via `persist_container_row/1` → `insert_container_row/1`: a changeset over `row_attrs(container)` with `Repo.insert(on_conflict: {:replace_all_except, [:id, :inserted_at]}, conflict_target: :id)` — an upsert, not an insert-only path. The reconciled schema (`schemas/content/semantic_container.ex`, Phase 4 §5.5) carries exactly the columns the mutations touch: `metadata` (map), `capabilities` (string array), `policy` (nullable string). A mutation write-through is: build the updated container struct (as today) → `row_attrs` → the same upsert → ETS insert as the commit point, in Phase 4's order (Repo before ETS for mutations; create's blob step has no mutation analogue). Create's failure policy is also already decided and on record in `persist_container_row/1`: a Repo *error* returns `{:error, …}`; Repo *unavailable* degrades to ETS-only with a warning log. §4 adopts that policy verbatim for mutations rather than inventing a second one.

### 0.5 Item 5 — Recursive VSM: the boot question was never decided by anyone

Verified: `Cybernetic.Application` contains no `Recursive` child; `spawn_child` has zero callers outside the recursive module and its tests. The design-record check the task required — Phase 5 v2 §5, D9, the branch plan, and branch 5's commit body — comes back uniformly silent on application boot: v2 specifies the supervisor's *internal* structure (plain Supervisor over `{Registry, DynamicSupervisor}`) and bars that are all test-scoped (spawn, governor kill, metrics, MiniS5 promotion step). **On-demand was never a decision; it is the unexamined default left by a design that scoped capability, not deployment.** One sharpening beyond the closing audit: in production the capability is not merely idle, it is *unreachable* — `spawn_child` calls into a DynamicSupervisor that is not running, so a production caller gets a `:noproc` exit, the same practical shape as the guaranteed crash Phase 5 was built to fix. What booting would require is small: the supervisor's `start_link` already exists (tests start it), its idle footprint is the supervisor + Registry + DynamicSupervisor + two ETS tables with zero children, and no name it registers collides with the current tree (its Registry is dedicated, per D9). No default quotas or policy ids are needed at boot — quotas arrive per-spawn, as designed.

### 0.6 Item 6 — Algedonic S5 leg: a handler-contract gap; no live producer addresses S5 today

Verified, with a framing correction to the closing audit. The audit's sentence — "copies addressed to S5 still land in generic dispatch" — is true of the handler and incomplete about the present: the fan-out that used to *send* S5 copies (the Goldrush AMQP publishes, incl. `s5.algedonic.pain.critical`) was **removed by Phase 2 §7** (single-path emission; `TelemetryAlgedonic` now reports in-process to S3 only, and its `algedonic_routing_key/3` survives for scheme tests, explicitly unpublished). At `07d0c17`:

- S1's live producer publishes to `s4.algedonic` only; S4 forwards to S3 with signal identity preserved (the closed coupling-#3 path). **No live producer addresses an algedonic copy to S5.**
- S5's *actual* algedonic consumption today is real but indirect: `System5.ReviewCycle` reads `:algedonic_signal` entries from the Phase 1 audit log and derives `algedonic_storm` findings (`review_cycle.ex:321,363`). That is Phase 2's stated posture: *S3 is the actor; the audit log is how the rest of the system reads what the reflex layer did.*
- The gap is therefore contractual: an algedonic-typed message addressed to S5 through canonical transport (`System5.Policy` → `System5.MessageHandler`) hits a handler whose operation set is `policy_update | identity_check | permission_request | compliance_check | default` — anything else, `"algedonic"` included, returns `{:error, :unknown_operation}` with a warning log. FR5's own statement (govern; *override on algedonic signal*) names S5 as the algedonic addressee of last resort, and the one handler that should recognise the signal treats it as a malformed request.

**The pattern to mirror is S3's receipt, not S3's intervention.** `ControlSupervisor.report_algedonic` witnesses every arrival into the audit log with `signal_id` + origin, dedups on identity, and *acts* above thresholds. S5 must not grow a second intervention path — that would reopen exactly the multi-path defect Phase 2's dedup exists to kill. What S5 legitimately does with an algedonic arrival, per the design record, is *governance awareness*: witness it (so ReviewCycle's storm detection sees S5-addressed arrivals too, in the same audit stream it already reads) and acknowledge it. §6 designs exactly that and nothing more.

### 0.7 Where this census differs from the closing audit (stated, per instructions)

1. **Item 1 is wider than §0.1 of the audit.** The fabrication is the entire `analyze` result — two hard-coded constants and a constant statistics block stand beside `calculate_metrics`' random values. The audit's "one missed counterfeit" is one missed *operation*.
2. **Item 2 has no live production victim.** The audit's "callers that trust `:ok` will treat an outage as an empty answer" is a contract risk, not a present flow: no production caller consumes either function, and the Service is booted in production. The defect is real; its present blast radius is the API contract and the future caller.
3. **Item 4's functions are entirely unconsumed** — zero callers in `lib/` and `test/`. The audit recorded the defect without the consumption fact; it lowers the risk of the fix and raises the test-writing cost.
4. **Item 6's S5 copies are not currently sent by anyone.** Phase 2 removed the fan-out; the residual is a handler-contract gap plus an FR5 statement, not a live misrouted stream.
5. **Item 5's on-demand posture was never decided** — not by the Phase 5 design, its WC revision, or the branch receipts. And production `spawn_child` is unreachable (`:noproc`), a stronger statement than the audit's "does not run in the production boot."

None of these differences rescues any of the six items. Items 1–4 are code defects verified in the tree; items 5–6 are honesty/contract gaps between what the system's documents say it is and what its boot tree and handlers do. The phase fixes all six; it prices them as what they are.

---

## 1. Item 1 — `database.analyze` tells the truth (M1, M2)

**M1 — Compute for real from a closed metric vocabulary; remove what has no source. Recommended.**

- `row_count` becomes an exact `SELECT count(*)`; `size_bytes` becomes `pg_total_relation_size`. Both flow through the module's existing read path (read-only enforcement, tenant scoping, query timeout) — no new data access machinery.
- `metrics` becomes a **closed vocabulary**, each entry computed from the sources in §0.1's table: `row_count`, `estimated_rows` (labelled estimate in the result — the key itself carries the honesty), `size_bytes`, `table_size`, `indexes_size`, `index_count`, `seq_scans`, `index_scans`. A metric outside the vocabulary returns `{:error, {:unknown_metric, name}}` for the whole call — the tool stops answering questions it cannot answer, loudly, instead of fluently. (Rejected: per-metric `{:unavailable}` markers inside a successful result. That is the masked-success shape of Item 2 wearing a different coat — a client that asked for five metrics and got three real ones plus two markers has been handed a result it must audit field-by-field, which is how the current fabrication survived. A closed vocabulary moves the honesty to the contract, where a client can see it before it calls.)
- The `statistics` block is **removed**, not repaired: it has no referent, and inventing one silently would substitute a new claim for the fabricated one. In its place, nothing — unless Jay rules the per-column option below.
- The type-only test is replaced by value tests against a seeded table (probe P1 supplies the fixture pattern): known row count, known size ordering, unknown metric → error.

*Genuine choice flagged for Jay (M1a):* per-column statistics from `pg_stats` (`avg_width`, `n_distinct`, null fraction per column) are honestly computable and arguably what "analyze" should mean. Recommended: **out of this phase** — it is a new result shape and a small feature, and the mop-up discipline is *stop lying first, add capability by its own ruling*. Recorded here so the removal of `statistics` is a decision, not an oversight.

*Exact count caveat, priced:* `count(*)` on a very large table is a real scan; the tool's existing 15 s timeout bounds it, and `estimated_rows` exists in the vocabulary for callers that need the cheap number. No sampling machinery is introduced.

**M2 — The grep bar is over the served path, not the file.** Branch 1's bar: `:rand` does not appear in `database_tool.ex` except the transaction-id generator's `:crypto.strong_rand_bytes` (which is not `:rand` — the bar is written against `:rand.uniform` and `:rand.` generally, with the crypto call named as the one legitimate randomness-adjacent call in the file, for ids, never for values). The broader claim — *no served tool returns fabricated values* — is scoped to this tool; a tree-wide counterfeit sweep is not this phase (the closing audit already swept, and this was its only find).

## 2. Item 2 — S4 Service returns errors honestly (M3)

**M3 — Both catches return `{:error, :service_unavailable}`. Recommended.**

- `route_episode/1` and `analyze_episode/1`: the `:noproc` catch returns `{:error, :service_unavailable}`. The tuple form (not `stats/0`'s bare `%{error: …}` map) because these two functions' success shape is `{:ok, …}` — their error shape must be the matching tuple for callers' `case` to discriminate. `stats/0` is left as it is (it is already honest; unifying its shape is churn with no defect behind it).
- The catch is **not widened**: timeouts and other exits keep propagating, exactly as today. The only translated condition is the one whose meaning is known — the process is not running.
- No caller migration is needed (§0.2: no production callers; no test asserts the masked shape). The two existing test consumers are re-run as the branch's regression evidence, and a new test pins the honest shape: stop the Service (or call against an unstarted instance in a bare test tree) → `{:error, :service_unavailable}` from both functions.
- The Null provider is untouched: an *explicitly configured* Null chain still returns its `{:ok, provider: :null}` result — that is a routing decision, now distinguishable from an outage for the first time.

## 3. Item 3 — The audit sanitizer stops crashing on structs (M4)

**M4 — One struct clause, Jason-semantics for the temporal/decimal types, inspect for the rest. Recommended.** Small item, priced as such: one clause added ahead of the map clause in `json_safe/1`, plus tests.

- `%DateTime{}`, `%Date{}`, `%Time{}`, `%NaiveDateTime{}` → their ISO 8601 string forms (`DateTime.to_iso8601/1` etc.) — the same forms Jason emits, so a stored line's decoded form equals the sanitized form, preserving the hash invariant in §0.3.
- `%Decimal{}` → `Decimal.to_string/1` (same reasoning; Jason encodes Decimal as a string by default in this stack's usage).
- **Any other struct** → `inspect/1` string, falling under the sanitizer's existing treatment of opaque terms (pids, refs, functions already inspect). (Rejected: `Map.from_struct/1` + recursion for arbitrary structs. It looks more faithful and is less safe: struct fields can hold functions, other structs with non-JSON leaves, and cyclic terms; the recursion would need its own guard, and the decode-stability of the result is no longer obvious. The audit log's job is a witness record, not a serializer — a named, inspect-form record of an unexpected struct is the honest entry, and a writer that needs structured logging of a struct can project it first, as Phase 3 branch 4 already does.)
- The crash's execution proof already exists (closing audit §0.3); the branch's bar is the same payload shape returning a sanitized entry instead of raising, plus a stored-line round-trip check (sanitize → JSON encode → decode → equality) for a payload carrying one of each named type.
- Phase 3 branch 4's projection workaround is **not** unwound — it becomes redundant-but-harmless; touching its call sites is churn this phase declines.

## 4. Item 4 — Container mutations write through (M5)

**M5 — Mutations reuse create's persist path and create's failure policy, verbatim. Recommended.**

- Each of the three handle_calls builds the updated container exactly as today, then persists via the existing `row_attrs/1` → upsert (`insert_container_row/1`'s `on_conflict` path), then writes ETS as the commit point — Phase 4's order (Repo → ETS) with no blob step (mutations change no content).
- Failure policy is create's, adopted not reinvented: Repo error → reply `{:error, …}`, ETS untouched (no phantom mutation); Repo unavailable → proceed ETS-only with the warning log, matching `persist_container_row/1`'s degraded mode. The reply on success is unchanged (`{:ok, updated}`), so the (zero) in-tree callers and any external consumer see the same API — only its durability changes.
- Bars are restart-shaped, because the defect is: create → mutate (each of the three) → kill/restart the container process → boot rehydration returns the mutated metadata, capabilities, and policy. Plus the negative bar: with the Repo made to fail the upsert, the mutation replies `{:error, …}` and ETS still holds the pre-mutation value.
- The branch writes the three functions' first tests (§0.4: none exist) — priced into the branch, not discovered by it.

## 5. Item 5 — Recursive VSM: boot it, or name it an experiment (M6)

**M6 — Boot it. Recommended — and flagged as Jay's ruling, because the alternative is defensible and the design record genuinely doesn't decide it.**

The case for booting: every other capability the KEEP rulings built is a boot child of the application — Engine, Audit.Log, Pipeline, WorkflowHooks, Detector, BeliefSet (sync + persistence explicitly enabled at merge 4). Recursive VSM is the lone exception, and the exception was never chosen. IP-20's intent (depth-1 child VSMs that can spawn, governed honestly) is a *system* property; a supervisor that exists only where a test starts it does not give the system that property, and its production API currently fails with `:noproc` — the practical twin of the crash Phase 5 fixed. The idle cost is three processes and two ETS tables; nothing spawns until an operator calls `spawn_child`, so booting changes no runtime behaviour except making the API reachable.

The case for the alternative (designate on-demand): child VSMs are operator-invoked experiments by nature — every spawn takes explicit quotas and a purpose — and an unbooted supervisor is a smaller production surface; on this reading the honest fix is documentary: the moduledoc and the inventory state "on-demand, started by the operator via `start_link`" as the architecture, and the closing audit's item 5 closes as *claims corrected*, not *wiring changed*.

**Recommendation: boot it** — `{Cybernetic.VSM.Recursive.Supervisor, []}` in `application.ex` beside the other Phase 5 children — because the remediation's through-line is that named capabilities run or are removed, and "kept but unreachable" is the posture this whole arc existed to retire. If Jay rules on-demand instead, branch 3's item-5 work becomes the documentary fix (moduledoc + inventory note + a test that starts it explicitly as the documented path), and the bars below swap accordingly. Either ruling closes the item; what the phase will not do is leave it undecided a second time.

Bars (boot ruling): the boot soak gains a line — Recursive.Supervisor + its Registry **ALIVE** in the full tree — and a boot-mode smoke test: in the booted tree, `spawn_child` → child alive → `list_children` reflects it → terminate → gone, with the audit entries Phase 5 already writes. (On-demand ruling: the smoke test starts the supervisor explicitly and the soak line is absent by design; the moduledoc sentence is the bar's grep target.)

## 6. Item 6 — S5 recognises the algedonic signal: witness, don't act (M7)

**M7 — An algedonic clause in `System5.MessageHandler` that audit-records the arrival with its identity and acknowledges it. Recommended.**

- The clause matches the algedonic shapes the system's own classification already defines (payload `"type"` of `"algedonic.pain"` / `"algedonic.pleasure"`, or operation `"algedonic"`) — the same recognition S3's dispatch documents (`control_supervisor.ex:173-175`), applied at S5's handler.
- On arrival it records an audit entry carrying the signal's `signal_id`, origin, type, and intensity (the fields S1's producer already mints and S4's forward already preserves), and returns `{:ok, :recorded}`. It does **not** call `report_algedonic` (that is S3's choke point; a second reporting path re-creates the multi-arrival defect Phase 2's identity/dedup work eliminated) and it does **not** intervene, escalate, or mutate policy state (no S5 action on algedonic evidence exists in any ruling; ReviewCycle is where S5 *thinks* about algedonic evidence, over the audit stream — which this clause now feeds with S5-addressed arrivals too).
- (Rejected: mirror S3 fully, thresholds and intervention included. Two actors on one signal class is the fragmentation FR5.3's baseline defect named; S3 owns intervention by every ruling since coupling #3. Also rejected: leave the handler as-is and restate FR5 — the handler returning `:unknown_operation` for the signal its own FR names as its override trigger is a live contract falsehood, and unlike Item 5 there is no defensible "on-demand" reading of a message handler.)
- Bar: an algedonic-typed message dispatched to the S5 handler returns `{:ok, :recorded}` and produces exactly one audit entry with the signal's id preserved; a duplicate arrival with the same id is witnessed as a duplicate arrival (counted, not re-acted — there is no act to repeat); non-algedonic unknown operations still return `{:error, :unknown_operation}` (the clause is a recognition, not a widening of the operation set).

---

## 7. Branch plan — grouped by blast radius

Three branches. The grouping principle: **what a branch can break**, not which items it contains. Merge order 1 → 2 → 3. Suite contract for every branch, per the standing pattern: full suite diffed against `failures-phase4-env-baseline.txt` (27 names; extras outside the documented load-flake families get the flake-control treatment — tree-identity + isolation re-run, disclosed unsoftened), boot soak `BOOT_OK` via `boot_check.exs` (`mix run --no-start`), conventional commits with receipts in the body, pushed, **no merges without Jay's tap per branch**.

**Branch 1 — `mopup/served-honesty` (Items 1 + 2; M1–M3).** *Blast radius: caller-visible shapes.* Everything this branch changes is something a client or caller can observe: the served `database.analyze` result contract and the S4 Service error contract. Bars:
(a) probe P1's fabricated before-state quoted in the receipts; after the fix, `analyze` against the seeded fixture returns the fixture's true row count and a size within the relation's real size, and an unknown metric returns `{:error, {:unknown_metric, _}}`;
(b) grep bar (M2): no `:rand.` in `database_tool.ex` outside the named crypto id generator;
(c) with the Service down, both `route_episode/1` and `analyze_episode/1` return `{:error, :service_unavailable}`; with it up, both behave exactly as before (existing consumers green);
(d) the `statistics` key is absent from the analyze result (grep + test), unless Jay rules M1a in — in which case this bar is rewritten before build, not during.

**Branch 2 — `mopup/data-integrity` (Items 3 + 4; M4, M5).** *Blast radius: the durable record.* The audit log's crash-safety and the container store's durability — internal correctness, no caller-visible shape changes. Bars:
(a) the closing audit's DateTime payload (and one payload per named struct type) records successfully; the stored line round-trips (sanitize → encode → decode → equal);
(b) create → mutate ×3 → process kill/restart → rehydrated container carries all three mutations;
(c) forced Repo upsert failure → mutation replies `{:error, …}` and ETS holds the pre-mutation value;
(d) the audit hash chain still verifies over lines written after the fix (the sanitizer change must not break `verify` over new entries — chain continuity is the log's whole claim).

**Branch 3 — `mopup/wiring-and-claims` (Items 5 + 6; M6, M7).** *Blast radius: the boot tree and the dispatch table.* Bars:
(a) per Jay's M6 ruling — boot: soak line ALIVE for Recursive.Supervisor + Registry, boot-mode spawn smoke green; on-demand: moduledoc designation present (grep) and the explicit-start smoke green;
(b) algedonic message to the S5 handler → `{:ok, :recorded}` + exactly one audit entry with the signal id preserved; unknown non-algedonic operation still `{:error, :unknown_operation}`;
(c) no new `report_algedonic` caller appears outside S3's existing paths (grep bar — the single-actor discipline is the point of M7).

Branches are independent in files (branch 1: `database_tool.ex`, `service.ex` + tests; branch 2: `audit/log.ex`, `semantic_container.ex` + tests; branch 3: `application.ex`, `system5/message_handler.ex` + tests) and may be built in parallel; merge order is by blast radius, served surface first.

## 8. Probes (settle by execution before or during build)

- **P1 — the fabrication, captured (branch 1, first task; gates nothing, evidences everything).** Against the test DB, create a table with a known row count, call the *current* `database.analyze` on it, and record the output (constants + random metrics against a table whose truth is known) as the branch's before-state, quoted in the receipts — the Phase 5 pattern of quoting executed before-states instead of asserting them. The same fixture becomes bar (a)'s after-state.
- **P2 — statistics-source readability (branch 1, first task; gates the M1 vocabulary only).** Verify through the app's own Repo connection that `pg_total_relation_size`, `pg_stat_user_tables`, and `pg_indexes` are readable with the app's credentials in the test environment (they are stock Postgres; the probe exists because the vocabulary must not be designed on sources the deployed role cannot read — if any source is unreadable, that metric leaves the vocabulary before build, and the receipts say which and why).
- No other probes. Item 3's crash is already execution-proven (closing audit §0.3); items 2, 4, 5, 6 are fully settled by the census above — their open questions are rulings (M6) or contract choices (M1a), not facts.

## 9. Non-goals — the rest of the register stays out

Explicitly **not** in this phase, per the charter's boundary: Phase 3 deviations #3 (injectable `opts[:now]` clock), #5 (governance seed boot activation), #7 (finding→draft-policy-artifact path); Phase 1 D3 anchor external publication (still unruled); the IP-28 Planner rename (still held for Jay's name pick); Issue #86's P1 (#78 deployment) and P2 backlog (AuthManager hardening, alert sink, weak tests); the DOSSIER charges no phase has ever scoped (C20 Planner scope, C21, C22, C24 Telegram secret compare, C25 never-built subsystems, C1/C23 residuals). This phase is six items; scope discipline is why the previous six phases' receipts held under audit.

**Ride-along candidates — flagged for Jay's pick, NOT folded in:**
- **R1 — delete the debris file** `lib/cybernetic/intelligence/hnsw/index.ex.failed` (15 KB stale duplicate, uncompiled, unreferenced; found by the closing inventory). One-file deletion, zero behaviour change, same honesty theme (the tree should not carry a corpse). Fits any branch; recommended as a separate tiny commit so its receipt is clean.
- **R2 — the missing `ErrorView`.** `config.exs:84` still configures a `render_errors` view module that does not exist, masking /mcp 500s with a second crash. It is served-surface work (branch 1's theme) and small (one minimal module), but it is *error-path* work with its own verification shape (induce a 500, observe a clean render), and it was not one of the six verified leftovers — it sits in §E of the audit, not §0. Jay's pick: ride along on branch 1, or stay in the register.

## 10. Decisions for Jay

- **M1** — analyze: closed metric vocabulary, computed for real; unknown metric is an error. *(Recommended as written.)*
- **M1a** — per-column `pg_stats` summary as the `statistics` replacement: **out** (recommended), or in as a named feature.
- **M2** — grep bar scoped to the served tool path as specified.
- **M3** — Service masked success → `{:error, :service_unavailable}`, catch not widened.
- **M4** — sanitizer struct clause: temporal/Decimal → ISO/string form; other structs → inspect.
- **M5** — mutation write-through on create's persist path and failure policy.
- **M6** — Recursive VSM: **boot it** (recommended) vs designate on-demand in the docs. *The one ruling in this phase with two defensible answers; the phase takes either and closes the item.*
- **M7** — S5 algedonic clause: witness-and-acknowledge into the audit log; no second intervention path.
- **R1 / R2** — ride-alongs, each independently: in or out.
