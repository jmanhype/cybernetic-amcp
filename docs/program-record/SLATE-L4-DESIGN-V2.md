# Q-35 Design v2 — `Memory.store` crashes the S4 Memory GenServer on any non-string content payload

**Queue:** Q-35 (`amcp-ssuu`), OPEN. Created from closing-slate line 4 (Jay ruled QUEUE, 2026-12-02, "as recommended"); the defect was found by the Q-29 build, which had to use string payloads in its tests for this reason, and reported unscoped.
**Repo:** jmanhype/cybernetic-amcp @ `65b5c2d` (census commit = current main; every citation below re-verified at that commit via `git show`/`git grep` — the shared clone's checkout, on a side branch, was not switched).
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this v2 and its decisions, per the Phase 1–5 pattern.
**Supersedes:** `SLATE-L4-DESIGN.md` (v1), md5 `c73a5bc43e16fa71c73e399610a97750` — verified before this revision; v1 stays byte-unchanged.
**WC pass:** `SLATE-L4-DESIGN-WC-REVIEW.md` — Gemini seat (Google, genuinely different family from the Claude-family designer; Flash-tier fallback `gemini-3-flash-preview` after the Pro seat returned 503 / hung, disclosed in the review, not smoothed). Final verified tally: **8 SURVIVES · 1 WEAKENED · 2 REFUTED** (seat tally 9/1/1; coordinator verification moved C6 to REFUTED and re-characterised C9 — see §1).
**Gates adopted:** Jay adopted **all WC gates on 2026-12-02 21:40 CT** — the consolidated v2 gates **VG1–VG5**, which subsume the seat's gates as dispositioned in the review (G1 → VG2, G2 → VG3, G3 → VG4 as downgraded). This v2 folds all five in as binding bars; each is marked where it lands.

**This is an amendment, not a redesign.** The WC left the spine standing: the defect, its production reachability, its blast radius, the second crash path in the same server, the rejection of Option C, and the A+D recommendation all survived hostile review. What did not survive is (1) one factual claim — the "Registry dividend" — which is mechanically false and is struck on the record in §1, with `Registry.discover` priced honestly as its own element of this build in §2, and (2) the temperature of one disclosed trade-off — D5's dismissal of the server-side guard — which v2 reverses (§3.2, §5 D5). Everything else from v1 is carried forward only where it re-verified at `65b5c2d`; every correction is named where it lands.

---

## 0. The surviving core (restated, re-verified)

1. **The defect.** `Memory.store/4` (memory.ex:63-65) is an unguarded `GenServer.cast(__MODULE__, {:store, episode_id, role, content, metadata})`. `handle_cast({:store, …})` (:128-162) computes `embedding: entry_embedding(content)` at :139; `entry_embedding/1` (:345-350) calls `Embeddings.embed(content)` and maps `{:error, _} → nil` — a degrade path that already exists and is correct, but unreachable for non-string input, because `Embeddings.embed/2` (embeddings.ex:57) has a single clause guarded `when is_binary(text)`. A map raises `FunctionClauseError` before the `{:ok, _}/{:error, _}` contract can engage. The tell in the same file: `estimate_tokens/1` (:379-384) is total (binary clause + catch-all → 0); the embedding path, two functions away, is not.
2. **Production reachability.** `Memory.store/4` has exactly two `lib/` callers, both in `Cybernetic.VSM.System4.Service` (re-verified by `git grep` at `65b5c2d`): `attempt_providers/4` (service.ex:404) passes the interpolated string `"Routing to #{provider}"` — safe by construction; `do_analyze/3` (service.ex:437) passes `episode.data || ""`, and `Episode.data` is typed `any()` (episode.ex:36) and stored by `Episode.new/4` (episode.ex:46-58) with no shape check. `nil` is defended (`|| ""`); a map, list, or number is not. A map- or list-shaped episode is a live path into the crash today. Neighbouring evidence: `detect_task_type/1` (service.ex:341) guards its own clause `when is_binary(data)` — the Service already treats non-binary `episode.data` as a real shape everywhere except the one call that forwards it to Memory.
3. **Blast radius.** Memory owns the `:s4_memory` ETS table, created in `init/1` (memory.ex:99-106) with no `:heir`, and holds all context windows in its own state. When `handle_cast` raises, the process dies, the table dies with it, and the supervisor (application.ex:249, Memory as a direct child in the full tree) restarts an *empty* Memory. Every stored context is gone.
4. **Invisibility.** `store/4` is itself the cast: `GenServer.cast` returns `:ok` regardless, the crash happens later inside the server, and both production callers ignore the return — necessarily. Any fix whose only signal is a return value is invisible to today's callers unless it also logs (VG3, §3.1). The server seam is the only place this can be fixed honestly.
5. **Second crash path, same server.** `Memory.search/2` (memory.ex:77-79) is a plain `GenServer.call` with no guard; its handler (:190-202) calls `Embeddings.embed(query)` at :194. A non-string query raises inside `handle_call`, killing Memory *and* exiting the caller. Zero `lib/` callers at this commit (public API + tests only) — latent, but the same seam. Its handler already replies the error tuple on `{:error, _}` (:199-201), so Option D genuinely disarms this path — that half of v1's dividend claim is real and verified.
6. **Totality is safe at the embed call sites.** `git grep 'Embeddings.embed' lib/` at `65b5c2d` returns exactly the six sites v1 listed (memory.ex:194, memory.ex:346, registry.ex:293, llm_cdn.ex:446, tool_projection.ex:298, semantic_container.ex:582), and every one cases on the `{:ok, _}/{:error, _}` tuple. No site rescues or relies on a `FunctionClauseError` from `embed/1`, and there is no dialyxir dependency in `mix.exs` or `mix.lock` at this commit (grep-verified for VG4), so no in-repo Dialyzer consumer relies on the current `@spec` either.

---

## 1. Corrections on the record — what v1 (and the seat) got wrong

### 1.1 STRUCK — the Registry dividend (C6 REFUTED; VG1)

V1 claimed, in §3 row 3, §5 Option D, D1's rationale, §6 bar 2, and §8, that making `Embeddings.embed/1` total fixes `Registry.discover` "for free" through its existing `{:error, _}` keyword fallback, with no registry.ex change needed. **That claim is false and does not survive into this v2 in any form.** Verified mechanism at `65b5c2d`:

- `Registry.handle_call({:discover, query, opts})` (registry.ex:286) calls `Embeddings.embed(query)` at :293. Under Option D, a non-string query now returns `{:error, :non_string_input}` instead of raising there —
- — and the `{:error, reason}` branch (:311-315) calls `keyword_match(query, state.capabilities, limit, filter_fn)` at :314, whose first act (registry.ex:434-439) is `query |> String.downcase() |> String.split(~r/\s+/)`. `String.downcase/1` on a map, list, or integer raises `FunctionClauseError` — inside the same `handle_call`, killing the Registry process and exiting the caller (whose `GenServer.call` at registry.ex:137 carries a 30 s timeout), exactly as before D.

So: **D does not disarm `Registry.discover`; no single option in v1 did.** What dies is a *claimed benefit* that priced D1 and justified v1's §7 scope guard — not a live crash: `Registry.discover` has no production caller passing a non-string today (grep-verified: `lib/` hits are the moduledoc example at registry.ex:40 only; real callers are tests). It is a latent path that would have stayed latent under an A+D build while the design paper claimed it closed. §2 prices the honest fix as its own element of this build; §7's bar 2 is rewritten against it (VG5). Credit where due, as the review noted: v1's §7 stop-clause anticipated this failure mode in the abstract — but a design that prices a benefit its own bar would refute has the claim wrong in the design, which is what WC is for.

### 1.2 Minor corrections carried silently nowhere — named here

- **Baseline wording (v1 §6 bar 5).** V1 said `failures-baseline-23.txt` "contains no Memory/Embeddings names." Precisely: the 23 names contain no test from the S4 Memory, Embeddings, or Registry modules; the sole `memory` hit is `Cybernetic.Archeology.DynamicCollectorTest`'s trace-eviction test, an unrelated module. The bar's force is unchanged — any new failure name in the touched modules is a regression by definition — but the v2 text states it exactly.
- **SemanticContainer description (v1 §3 row 6).** V1 said the query path "guards `is_list`/`is_binary` before ever reaching `embed`." Verified with a sharpening the WC added: `generate_embedding/1` (semantic_container.ex:578-583) first passes content through `truncate_for_embedding/1` (:585-592), which totalizes via `to_string/1` — stronger than v1's "spec'd binary." And `get_or_generate_embedding/2` (:664-671) has exactly two clauses (`is_list`, `is_binary`) and **no catch-all**: a query that is neither raises `FunctionClauseError` at that function, in the *caller* process — not inside a server, not via `embed/1`, and not in this item's scope. Recorded here so the census is exact; no disposition is proposed for it in this build.
- **Citation slips (the seat's, neither load-bearing).** The Registry `{:error, _}` branch is at registry.ex:311-315 (seat cited :307, inside the `{:ok, _}` branch); the embed call inside Memory's search handler is at memory.ex:194 (the seat's ":139" is the `entry_embedding(content)` call in the entry map — the right function, one hop up). V2's citations above are the verified ones.

---

## 2. The Registry disposition — priced IN this build (VG1 option (b))

**Ruling recommended: (b) — `Registry.discover` is fixed in this build, as a separately named element with its own bar, and D7's scope guard is re-opened explicitly for exactly one clause in registry.ex.** The alternative VG1 offers — (a) recording it as a named residual next to the `clear/1` latent — was priced and is not recommended, for three evidence-based reasons:

1. **The fix is one clause, inside the existing contract.** `Registry.discover/2` is already spec'd `@spec discover(String.t(), discover_opts()) :: {:ok, [capability()]} | {:error, term()}` (registry.ex:135) — an `{:error, :non_string_input}` reply is a value the advertised contract already permits. No spec change, no caller change, no semantics change for binary queries (byte-identical path).
2. **The price of (a) is a second queue item to re-derive this census.** The defect is the same class, in a server, found by the same census, with the mechanism now fully traced (§1.1). Queueing it strands it behind a full re-census cost to re-establish facts this document already carries verified.
3. **(a) would leave the build's closing claim false-adjacent.** This item closes on "no armed non-string path into a server process via `embed/1` remains among the censused sites" (§8). With (a), that sentence needs a carve-out for a path the build could have closed for one clause. Honest scope is not minimal scope at any price; it is scope whose closing claim is true.

**The fix, specified exactly** [RP1]:

- In `lib/cybernetic/capabilities/registry.ex`, add **one** `handle_call` clause for the discover message, placed **before** the existing clause at :286:

  ```elixir
  def handle_call({:discover, query, _opts}, _from, state)
      when not is_binary(query) do
    {:reply, {:error, :non_string_input}, state}
  end
  ```

- Nothing else in registry.ex changes. In particular: `keyword_match/4` is **not** made total and the keyword fallback is **not** touched — for a binary query whose embedding provider fails, the fallback works exactly as today; the guard fires only where the fallback itself would have raised. The rejected query does not increment the `:discoveries` stat and emits no `:discover` telemetry (the reply returns before both) — a rejected non-query is not a discovery.
- Why handler-side rather than a seam guard in `discover/2` [RP1]: the same reasoning that reverses D5 (§3.2). A seam guard makes the guarantee a property of the API call stack; the handler clause makes it an invariant of the server, true for any sender of the `{:discover, …}` message. The Registry's message is a call, so the invariant costs the caller nothing — it receives the error tuple as a reply instead of an exit.

---

## 3. The fix — A + B + D, plus the Registry clause

The spine is v1's A+D, intact, with B folded in per §5 D5 and the Registry element of §2 added. Four elements, three lib files.

### 3.1 A — Guard at the store seam (memory.ex) — with the log content VG3 specifies

`store/4` gains a shape check before casting:

- Binary `content` **and** map `metadata` → cast exactly as today; returns `:ok` (the cast's return, unchanged).
- Non-binary `content` → **no cast**, log, return `{:error, :non_string_content}`.
- Non-map `metadata` (with binary content) → **no cast**, log, return `{:error, :non_map_metadata}` (D6, §5).
- If both are wrong, the content rejection wins (checked first); one log line, one error return.

**Log content (VG3 — binding):** each rejection logs at `Logger.warning` a line carrying, at minimum, **`episode_id`, `role`, and the rejected shape class** — where shape class is one of the atoms `:map | :list | :integer | :float | :atom | :tuple | :other` describing the rejected term (for the metadata rejection, the class of the metadata term) [RP3]. A rejected store must be attributable to an episode from the log alone; §7 bar 3 quotes a line containing all three fields. The same field set and format are used at every rejection site in this build (A, B, and the D6 metadata rejection) so the sites are greppable identically [RP2].

### 3.2 B — Guard inside `handle_cast` (memory.ex) — D5 REVERSED, see §5

The handler gains the same check at its head: a `{:store, …}` cast whose `content` is non-binary, or whose `metadata` is not a map, is **dropped** — no entry built, no ETS insert, no context or stats change — with a `Logger.warning` carrying the identical fields as §3.1 [RP2]. `{:noreply, state}` with state untouched.

This is the seat's Gate 1 position, adopted: under A+D without B, a raw `GenServer.cast(Memory, {:store, …})` sender (none exists today — grep-verified, `{:store` appears only inside memory.ex) would store a map-content entry with `embedding: nil`, and D3's "not stored" would be a property of the call stack, not of the server. With B, §5 D3 is stated in VG2's strong form — **no non-binary content is stored, by any sender** — and §7 bar 2 carries the raw-cast test that enforces it. V1's argument against B ("duplicates the seam logic; changes the disposition silently") is answered on the record: the duplication is ~6 lines at the one seam this item exists to harden, and the disposition is not silent — it is this paragraph, D3's strong-form wording, and a named bar.

### 3.3 D — Make `Embeddings.embed/1` total (embeddings.ex) — with the exact spec text VG4 specifies

- Add one fallback clause **after** the existing binary clause:

  ```elixir
  def embed(_text, _opts), do: {:error, :non_string_input}
  ```

  (`embed/1` delegates to `embed/2` with default opts, so this one clause totalizes both arities.)
- The `@spec` changes from v1's unspecified "widen accordingly" to exactly (VG4 — the build's spec diff must match this text; §7 bar 6):

  ```elixir
  @spec embed(term(), keyword()) :: {:ok, [float()]} | {:error, term()}
  ```

- One moduledoc sentence, added to the "No pseudo fallback" section: input errors return like provider errors — a non-binary input yields `{:error, :non_string_input}`, and callers degrade exactly as they do for a provider failure. No Dialyzer run accompanies this (VG4 as downgraded by verification: no dialyxir exists in this project's tooling — §0.6 — so there is no run to accompany and no in-repo consumer to protect; the gate's surviving force is the exact spec text above, written in the design rather than left to the build).
- Nothing else in embeddings.ex changes: binary input takes the byte-identical existing path, and provider errors propagate unchanged, per the moduledoc's no-fabrication rule.

**What D buys, stated with §1.1's correction applied:** the store path's degrade (already subsumed by A+B for `store`, but D is what protects every *other* server-side caller by construction), and `Memory.search/2` — whose handler replies the error tuple (:199-201), so a non-string query returns `{:error, :non_string_input}` and both server and caller live. D does **not** buy `Registry.discover`; §2's clause does.

### 3.4 What stays rejected, and why (unchanged from v1, WC-survived as C8)

**Option C — serialize non-string content before embedding — remains rejected on the merits.** It contradicts the module's own typespec (`context_entry.content: String.t()`, memory.ex:45); it computes similarity vectors over `inspect` text of arbitrary maps — scores that look meaningful and aren't, the exact failure the Embeddings moduledoc's no-pseudo-fallback section (embeddings.ex:21-28) was written against; it leaves a raw map in `entry.content`, which `format_context_for_llm/1` (memory.ex:321-340) then hands to LLM consumers as a message body (verified: that function performs no string operation on `entry.content` — it copies it into a message map; the honest failure mode is an off-contract body in stored context, not the seat's unverified downstream-crash coda, which this v2 does not repeat); and it doesn't fully work — non-encodable terms still need an error path, so C is A/D plus a semantics change, not instead of them.

---

## 4. Census residuals — what this build does NOT fix (named, not silent)

- **`Memory.clear/1` cache-key exposure** (v1 §4, re-verified): `handle_call({:clear, episode_id})` runs `String.starts_with?(k, episode_id)` over `embeddings_cache` keys (memory.ex:218-221); a non-binary episode_id would raise `ArgumentError` there. Inert today — `embeddings_cache` is initialised (memory.ex:111), merged into stats (:232), and cleared (:209, :223), but **never written** anywhere in the module (grep-verified). Named residual; recommended queue disposition: leave on this item's close-out record, do not queue separately unless the cache gains a writer.
- **Service-side visibility of store rejections.** `do_analyze/3` ignores `store/4`'s return, so a rejected episode store is visible only in the log (VG3's fields make it attributable). Surfacing it in the Service (stats, result shape) is a Service-contract change with its own price; not in this build (D7 fence).
- **`SemanticContainer.get_or_generate_embedding/2`'s missing catch-all** (§1.2): caller-process raise on a neither-list-nor-binary query. Not via `embed/1`, not in a server. Named here for census exactness; no disposition proposed in this build.

---

## 5. Decisions for Jay — v1's slate, every change flagged

- **D1 — Fix shape. ⚠ CHANGED in composition and rationale.** V1: A + D, justified partly by the Registry dividend. V2: **A + B + D + the Registry handler clause (§2)**. The dividend rationale is struck (§1.1); D1's surviving rationale is: A-only leaves `search/2` armed; D-only lets the server survive while silently storing off-contract content; A+D without B leaves D3 as a call-stack property rather than a server invariant (§3.2); and the Registry path needs its own clause because no option closes it for free. *Recommended: A + B + D + Registry clause, as specified in §§2–3.*
- **D2 — `store/4` stays a cast. Stands.** Success still returns `:ok`; rejection returns the error tuple and logs a warning (now with VG3's specified fields, §3.1), with no cast→call conversion (§6 must-not). *Recommended: adopt as stated.*
- **D3 — Rejected-payload disposition. ⚠ CHANGED in scope wording (VG2).** V1's unscoped "not stored" is replaced by the strong exact form, now true because B is in: **no non-binary content, and no entry carrying non-map metadata, is stored — via the `store/4` API or by any other sender of the `{:store, …}` cast.** Entry, ETS, contexts, and stats are all untouched by a rejected payload at either seam. *Recommended: adopt the strong form.*
- **D4 — Error reason names. Stands, completed by VG4.** `{:error, :non_string_content}` at the store seam (content), `{:error, :non_map_metadata}` at the store seam (metadata, D6), `{:error, :non_string_input}` from `embed/1` — and, new in v2, the same `:non_string_input` from `Registry.discover` (§2), one atom for one fact across both servers. The `embed/2` `@spec` text is written exactly in §3.3, not left as "widen accordingly." *Recommended: as named and written.*
- **D5 — Defence in depth (Option B). ⚠ REVERSED.** V1 recommended *no*, accepting the raw-cast disposition (stored, `embedding: nil`) on the record. The WC seat refuted that acceptance (C9/G1); verification confirmed the seat's mechanism and re-characterised the refutation as a judgement attack on a disclosed trade-off — and on re-ruling, **v2 adopts the seat's position: B is in** (§3.2). Reasons: the cost is ~6 lines; it converts D3 into a server invariant (VG2's strong form); and v1's own headline — "the server is the only place this can be fixed honestly" (§0.4) — argues for the invariant form once the price is stated plainly. *Recommended: B in.*
- **D6 — Metadata guard rides along. Stands, extended by B.** The store seam rejects non-map `metadata` with `{:error, :non_map_metadata}` and the §3.1 log fields, closing the deferred `BadMapError` on the `get_context` read path (`extract_related_episodes/1` calls `Map.get(entry.metadata, …)` at memory.ex:298-306, which raises on non-map metadata) at the same seam for the same cost class. Under B, the handler drops a raw-cast non-map-metadata entry identically. *Recommended: yes, at both seams.*
- **D7 — Scope guard. ⚠ CHANGED — re-opened explicitly (VG1 option (b)).** V1's fence (memory.ex, embeddings.ex, two test files; no registry.ex) was priced against the false dividend. V2's fence: **memory.ex, embeddings.ex, registry.ex (one clause only, §2), and three test files** (`memory_test.exs`, `embeddings_wiring_test.exs`, `registry_test.exs`). No semantic_container.ex, service.ex, or llm_cdn/tool_projection changes; the §4 residuals stay named-not-fixed. *Recommended: adopt the re-opened fence.*
- **D8 — WC. Resolved by events.** V1 recommended running one cross-family WC round before build; Jay ordered it, the Gemini seat ran (Flash fallback disclosed), verification refuted C6 and re-characterised C9, and Jay adopted all gates VG1–VG5 on 2026-12-02 21:40 CT. This v2 is that pass's product. No decision remains.

---

## 6. What the fix must NOT do

- **No cast→call conversion of `store/4`.** Making store synchronous so callers "see" the error would change the Service's hot path and the Q-29 chain-task semantics rebuilt around cast behaviour; it is a different design with its own price, not this item. The seam return + VG3 log line is the observability this item buys (D2).
- **No serialization of the payload** (Option C) in any form — no `inspect`-embedding, no `to_string` coercion at any seam of this build. (`llm_cdn.ex:446`'s `to_string` and SemanticContainer's `truncate_for_embedding/1` are those modules' own choices for their own inputs; Memory's and Registry's contracts say `String.t()`, and this fix enforces the contracts rather than laundering input into them.)
- **No provider-behaviour change in `embed`:** the fallback clause fires only on non-binary input; binary input takes the byte-identical existing path, and provider errors propagate unchanged.
- **No `keyword_match/4` change and no other registry.ex change** beyond §2's single clause. If the Registry bar (§7 bar 2) does not pass against the clause as specified, the build stops and reports — it does not reach further into registry.ex to make it so.
- **No scope creep into the §4 residuals:** the `clear/1` cache-key exposure, Service-side surfacing of rejections, and the SemanticContainer catch-all stay named-not-fixed.

---

## 7. Build bars (binding; gate references marked)

**Exact diff bar.** The build touches exactly:

1. `lib/cybernetic/vsm/system4/memory.ex` — `store/4` seam guard (§3.1: binary-content/map-metadata clause casts as today; fallback clause(s) log per VG3 and return the D4 atoms without casting) + `handle_cast({:store, …})` head guard (§3.2: drop + identical log, state untouched).
2. `lib/cybernetic/intelligence/embeddings.ex` — the §3.3 fallback clause, the exact `@spec` text of §3.3, and one moduledoc sentence. Nothing else.
3. `lib/cybernetic/capabilities/registry.ex` — §2's single `handle_call` clause, placed before the existing discover clause. Nothing else.
4. Tests: `test/cybernetic/vsm/system4/memory_test.exs`, `test/cybernetic/intelligence/embeddings_wiring_test.exs`, `test/cybernetic/capabilities/registry_test.exs` — new pins only. **No assertion in any existing test is edited**; no other file changes. A diff outside this list fails the bar on sight.

**Bars for the build:**

1. **Reproduction-red first.** On pristine `65b5c2d` (off-mount copy, per program pattern), all three reds shown and saved with the build report:
   - *Store red:* drive a running Memory (the `memory_test.exs` whereis/`start_supervised!` shape) with `Memory.store("ep-red", :user, %{"text" => "hi"}, %{})`; show the `FunctionClauseError` in the crash report, `Process.whereis(Memory)` returning a *different* pid (or `nil` pre-restart), and a previously stored string entry **gone** (the §0.3 blast radius, proven, not asserted).
   - *Search red:* `Memory.search(%{})` on pristine exits its caller.
   - *Registry red:* `Registry.discover(%{})` on pristine exits its caller and the Registry pid changes (it dies at the `embed/1` guard today; the §1.1 keyword-fallback death is the post-D-only intermediate state and is named here so nobody mistakes the red for the whole story).
   A build that cannot show the reds cannot claim the greens.
2. **Post-fix drives (VG5 — rewritten to assert only properties the specified mechanisms have).**
   - *Store:* map, list, and integer payloads via `store/4` each return `{:error, :non_string_content}`; the Memory pid is **unchanged** across all three; a string entry stored before them is still returned by `get_context` after them; a string store after them succeeds. A non-map metadata payload returns `{:error, :non_map_metadata}` with the same survival properties.
   - *Raw-cast (G1/VG2's enforcement test):* a direct `GenServer.cast(Memory, {:store, "ep-raw", :user, %{"text" => "hi"}, %{}})` leaves **no** entry for `ep-raw` in ETS, `state.contexts`, or `stats().total_entries` — the strong-form D3 invariant, pinned.
   - *Search:* `Memory.search(%{})` returns `{:error, :non_string_input}`; the Memory pid is unchanged and the caller lives.
   - *Registry:* `Registry.discover(%{})` (and a list query) returns `{:error, :non_string_input}`; the Registry pid is unchanged, the caller lives, and a subsequent binary `Registry.discover("…")` against the same pid returns its normal `{:ok, _}`. (This clause replaces v1 bar 2's keyword-fallback assertion, which §1.1 refuted: the drive now asserts the §2 guard's property, not a dividend D never had.)
3. **No silent disposition change (VG3):** a rejected payload is *not stored* — `stats().total_entries` and `get_context` prove it for the API path, bar 2's raw-cast case proves it for the server invariant — and each rejection is visible in the log: the build report quotes warning lines containing `episode_id`, `role`, and the shape class, for both the content and metadata rejections. Nothing about the success path changes: existing `memory_test.exs`, `embeddings_wiring_test.exs`, and `registry_test.exs` tests pass **unmodified**.
4. **Targeted suites green:** `test/cybernetic/vsm/system4/memory_test.exs`, `test/cybernetic/intelligence/embeddings_wiring_test.exs`, `test/cybernetic/health/collector_absent_subsystems_test.exs` (the Q-26 suite that stores through Memory), the System4 service suites (`service_availability_test.exs`, `service_network_error_test.exs`, `service_slow_provider_test.exs`) and router suites (`router_test.exs`, `router_fallback_test.exs`), `test/cybernetic/capabilities/registry_test.exs`, `test/cybernetic/capabilities/tool_projection_test.exs`, and the SemanticContainer suites (`semantic_container_mutations_test.exs`, `semantic_container_storage_test.exs`) — every suite that touches a changed module or any `embed` call site in §0.6.
5. **Full-suite accounting:** failure set ⊆ the 23 names of `failures-baseline-23.txt` (which contains no S4 Memory / Embeddings / Registry test names — §1.2 — so *any* new name in those areas is a regression by definition). Any extra failure is handled under the **flake-control protocol**: the branch and merge runs record their tree identity (commit + tree hash) in the build report; each extra is re-run in isolation on the identical tree; an extra that passes in isolation is reported **by name, unsoftened**, as an isolation-passing extra — it is never silently dropped from the accounting, and an extra that fails in isolation is a regression that stops the build. Failure lists saved as `failures-q35-branch.txt` / `failures-q35-merge.txt`. The honest baseline stays at 23 — this item carries no baseline names to retire.
6. **Spec fidelity (VG4):** the build's `embeddings.ex` diff shows the `@spec` and fallback clause exactly as written in §3.3. Any deviation fails the bar, however equivalent it looks.
7. **BOOT_OK soak:** `boot_check.exs` in this audit workspace (`mix run --no-start`, full non-minimal tree, 20 s soak, the six named supervisors ALIVE) on branch and merged tree, per program pattern.

---

## 8. Expected end state

No censused non-string path into a server process via `Embeddings.embed/1` remains armed. `Memory.store/4` rejects non-string content and non-map metadata at its seam with the D4 error tuples and a VG3 log line; `Memory.handle_cast` drops the same shapes from any sender, so **no non-binary content is stored, by any sender** (D3, strong form); the Memory process — with its ETS table and every other episode's context — lives through all of it. `Embeddings.embed/1` is total: non-string input returns `{:error, :non_string_input}` like any provider failure, which disarms `Memory.search/2` through its existing error branch. `Registry.discover` replies `{:error, :non_string_input}` to a non-string query through §2's clause and otherwise behaves byte-identically. The honest baseline stays at 23 names; Q-35 closes at merge with the receipt naming the three-file diff and the reproduction-red evidence. Three named residuals remain on the record (§4): the inert `clear/1` cache-key exposure, Service-side visibility of store rejections beyond the log, and the SemanticContainer `get_or_generate_embedding/2` catch-all — none of them silent, none of them fixed here.

---

## 9. [reviser pick] calls made in this v2 — complete list

No silent picks. The judgement calls the reviser made beyond the gates' letter, each flagged where it lands:

1. **RP1 — Registry fix shape** (§2): a server-side `handle_call` clause replying `{:error, :non_string_input}` before the existing discover clause — over a `discover/2` seam guard (weaker: call-stack property, the same objection that reversed D5) and over making `keyword_match/4` total (rejected: it would return keyword matches computed over a non-string query's rendering — a fabricated result for an input that is not a query). The VG1 (a)/(b) choice itself — priced in-build — is recommended in §2 with its reasons; the clause's shape and placement are the pick.
2. **RP2 — One log format at every rejection site** (§§3.1–3.2): B's handler drop logs the identical fields in the identical format as A's seam rejection, so both sites are greppable as one surface. VG3 specifies the fields; the cross-site uniformity is the pick.
3. **RP3 — Shape-class vocabulary** (§3.1): the log's shape field is one of `:map | :list | :integer | :float | :atom | :tuple | :other`, rather than an `inspect/1` of the rejected term (unbounded, and leaks payload content into logs) or a bare "non-string" (unattributable by shape). The vocabulary is the pick; VG3's requirement — episode_id, role, shape class present — is the gate.

*The D5 reversal (§5) is not listed here: it is the WC seat's adopted position (G1/VG2), ruled on as D5 — a decision for Jay in §10, not a reviser pick smuggled past him.*

---

## 10. Ruling slate — the single approval asked for next

**Approve this v2 and authorize the Q-35 build as specified** — A + B + D + the Registry clause (§§2–3), decisions D1–D8 as amended in §5 (D1, D3, D5, D7 changed; D2, D4, D6 standing as completed; D8 resolved), the exact diff bar and bars of §7, and the §6 must-not list — in one ruling. No other approval is asked: no queue writes, no branch, and no code exist until Jay rules, and the build's first act under that approval is §7 bar 1's reproduction-red on pristine `65b5c2d`.

*No code changed by this design. Q-35 stays OPEN until Jay rules.*
