# Q-35 Design — `Memory.store` crashes the S4 Memory GenServer on any non-string content payload

**Queue:** Q-35 (`amcp-ssuu`), OPEN. Created from closing-slate line 4 (Jay ruled QUEUE, 2026-12-02, "as recommended"); the defect was found by the Q-29 build, which had to use string payloads in its tests for this reason, and reported unscoped.
**Repo:** jmanhype/cybernetic-amcp @ `65b5c2d` (census commit = current main; read via `git show`/`git grep` at that commit — the shared clone's checkout was not switched). Files: `lib/cybernetic/vsm/system4/memory.ex` (405 lines), `lib/cybernetic/intelligence/embeddings.ex` (103 lines).
**Date:** 2026-12-02 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–5 pattern.
**Charter:** census every caller of `Memory.store` (call vs cast, actual content shapes), every other path by which non-string content can reach `Embeddings.embed/1` inside a server process, and how Memory's other entry points guard their inputs; price the fix options; recommend one.

**Headline:** the slate's defect verifies exactly as charged, and the census adds three facts that change the pricing:

1. **The crash is reachable from production today, not hypothetically.** `Memory.store/4` has exactly two `lib/` callers, both in `Cybernetic.VSM.System4.Service`. One always passes a string; the other — `do_analyze/3` (service.ex:437) — passes `episode.data || ""`, and `Episode.data` is typed `any()` (episode.ex:36) and set by `Episode.new/4` with no shape check. A map- or list-shaped episode is a live path into the crash, not a caller-error fantasy.
2. **The blast radius is total memory loss, not a restart blip.** Memory owns the `:s4_memory` ETS table (created in `init/1`, memory.ex:99-106) and holds all context windows in its own state. When `handle_cast` raises, the process dies, the table dies with it, and the supervisor (application.ex:249, full tree) restarts an *empty* Memory. Every episode's stored context is gone, silently, because —
3. **`store/4` is itself the cast** (memory.ex:63-65). No caller can ever see the failure: `GenServer.cast` returns `:ok` regardless, the crash happens later inside the server, and the one caller comment that knows about this surface — service.ex:225, written by Q-29 — treats "Memory.store exiting" as a chain-task death cause to be caught downstream. The server is the only place this can be fixed honestly.

The census also finds **a second crash path into the same server** (`Memory.search/2`, §3) and **one same-class exposure in a different server** (`Registry.discover`, §3) — both are fixed for free by the recommended option and by no other single option.

---

## 1. The defect, line by line (verified at `65b5c2d`)

- `Memory.store(episode_id, role, content, metadata \\ %{})` (memory.ex:63-65) is an unguarded `GenServer.cast(__MODULE__, {:store, episode_id, role, content, metadata})`. No clause checks `content` (or `metadata`) anywhere: not in the API function, not in `handle_cast` (:128), not in the private path.
- `handle_cast({:store, …})` (:128-162) builds the entry at :132-140, computing `embedding: entry_embedding(content)` at :139.
- `entry_embedding/1` (:345-350) calls `Embeddings.embed(content)` and maps `{:error, _} → nil` — the degrade path already exists and is correct; it is simply unreachable for non-string input, because —
- `Embeddings.embed(text, opts \\ [])` (embeddings.ex:57) has a single clause guarded `when is_binary(text)`. A map raises `FunctionClauseError` *before* the `{:ok,_}/{:error,_}` contract the caller is written against can engage.
- The tell that non-binary input was anticipated in this very file: `estimate_tokens/1` (memory.ex:379-384) has a binary clause **and** a catch-all `estimate_tokens(_), do: 0`. The token path is total; the embedding path, two functions away, is not.

On the crash, the entry is never inserted, the cast is lost, and — per §0.2 — the whole table and all context state are lost with the process. Callers observe nothing.

## 2. Census — every caller of `Memory.store`

| Caller | Call shape | Content actually passed | Verdict |
|---|---|---|---|
| `Service.attempt_providers/4` (service.ex:404) | via `store/4` → cast, inside the circuit-breaker fun in a Q-29 chain task | `"Routing to #{provider}"` — string interpolation, always binary | Safe by construction |
| `Service.do_analyze/3` (service.ex:437) | via `store/4` → cast; return value ignored | `episode.data \|\| ""` — `Episode.data` is `any()` (episode.ex:36); `Episode.new/4` (episode.ex:47ff) stores `data` unchecked. `nil` is defended (`\|\| ""`); a map, list, or number is **not** | **The live production path to the crash** |
| Tests: `memory_test.exs` (14 calls), `embeddings_wiring_test.exs:115-116`, `collector_absent_subsystems_test.exs:54` | cast | String literals, every one | Safe; and this uniformity is itself evidence — Q-29's build had to keep them strings |

No other `lib/` callers exist (`git grep 'Memory\.store'` at `65b5c2d`: the only other hits are the child spec at application.ex:249, `Memory.stats()` calls in the Health collector/monitor, and the Q-29 comment at service.ex:225). Both production callers ignore `store/4`'s return — necessarily, since a cast has no meaningful one — so **any fix whose only signal is a return value will be invisible to today's callers unless it also logs**. The fix's job is server survival and contract honesty, not caller notification; §5 prices that honestly.

Note what `do_analyze`'s neighbours do: `detect_task_type/1` (service.ex:341) guards its own clause `when is_binary(data)`. The Service already treats non-binary `episode.data` as a real shape everywhere except the one call that forwards it to Memory.

## 3. Census — every other path by which non-string content can reach `Embeddings.embed/1` inside a server process

`Embeddings.embed/1,2` has exactly six `lib/` call sites. Audited one by one:

| # | Site | Runs inside | Input shape | Verdict |
|---|---|---|---|---|
| 1 | memory.ex:346 (`entry_embedding/1`) | Memory `handle_cast` | Caller-supplied `content`, unchecked | **THE DEFECT** |
| 2 | memory.ex:194 (`handle_call({:search, query, …})`) | Memory `handle_call` | Caller-supplied `query`, unchecked — `Memory.search/2` (memory.ex:77-79) is a plain `GenServer.call` with no guard | **Second crash path, same server, worse caller story:** a non-string query raises inside `handle_call`, killing Memory *and* exiting the caller. Zero `lib/` callers at this commit (public API + tests only), so it is latent — but it is the same seam and any fix that covers only `store` leaves it armed |
| 3 | registry.ex:293 (`handle_call({:discover, query, …})`) | Capabilities Registry `handle_call` | Caller-supplied `query`; `Registry.discover/2` is spec'd `String.t()` but unguarded | Same class, different server. No production caller passes a non-string today (grep: moduledoc example + tests only). Its handler already degrades to keyword matching on `{:error, _}` (:309-313) — it needs no code change if `embed` becomes total |
| 4 | llm_cdn.ex:446 | caller process | `Embeddings.embed(to_string(text))` — the caller already totalizes its input | Safe; the in-repo precedent for caller-side defence |
| 5 | tool_projection.ex:298 | caller process | `embedding_text(tool)` (:329-333) always builds a `String.t()` by interpolation, spec'd as such | Safe by construction |
| 6 | semantic_container.ex:582 (`generate_embedding/1`) | caller process | Spec'd `binary()`; its query path `get_or_generate_embedding/2` (:664-670) guards `is_list`/`is_binary` before ever reaching `embed` | Safe by its own seam guards |

**Every one of the six call sites already matches on the `{:ok, _} / {:error, _}` tuple** (memory.ex:194-201 and :346-349, registry.ex:293ff, llm_cdn.ex:446ff, tool_projection.ex:298ff, semantic_container.ex:558ff). No caller anywhere expects `embed/1` to raise, and none rescues a `FunctionClauseError` from it. That fact is what makes Option D (§5) cheap and safe.

## 4. Census — how Memory's other entry points guard their inputs

| Entry point | Transport | Guard | Crash surface |
|---|---|---|---|
| `store/4` (:63) | cast | **None** — content, role, episode_id, metadata all unchecked | The defect (content); plus a deferred one: non-map `metadata` is stored happily and only raises later, as `BadMapError` in `extract_related_episodes/1` (:298-306, `Map.get(entry.metadata, …)`) on the `get_context` read path |
| `search/2` (:77) | call | **None** on `query` | §3 row 2 — same defect via `embed`, through a call |
| `get_context/2` (:70) | call | None, but none needed for survival: unknown episode_id is a `Map.get` default; its only input-sensitive path is the stored-metadata read above | Benign for its own inputs |
| `clear/1` (:84) | call | Matches `:all`, else treats the argument as an episode id; :220 runs `String.starts_with?(k, episode_id)` over `embeddings_cache` keys | Latent only: `embeddings_cache` is never populated anywhere in the module (grep-verified — it is initialised, merged into stats, and cleared, never written), so the reject runs over an empty map today. A non-binary episode_id would raise `ArgumentError` the day the cache gains a writer. Named here, **not** priced into this build |
| `stats/0` (:91) | call | No input | None |

The module's stated contract already promises the safe shape: `context_entry.content` is typed `String.t()` (memory.ex:45) and `metadata: map()` (:47). The defect is that nothing enforces the contract the typespec advertises — callers who honour it are fine, and the first caller who doesn't takes the whole memory down.

## 5. Fix options, honestly priced

- **A — Guard at the store seam (API-side).** `store/4` gains a shape check before casting: binary content (and map metadata) → cast as today, returns `:ok`; anything else → **no cast**, `Logger.warning`, return `{:error, :non_string_content}`. *Cost:* memory.ex only, ~12 lines + tests. *What it buys:* the server never sees a bad store payload; the contract becomes true at the boundary; the error is observable in logs even though today's callers ignore returns. *What it does not buy:* `search/2` stays armed (§3 row 2); `Registry.discover` stays armed; a hypothetical future raw `GenServer.cast(Memory, {:store, …})` sender bypasses it (grep: no such sender exists — `{:store` appears only inside memory.ex).
- **B — Guard inside `handle_cast` (server-side).** The handler checks `is_binary(content)` and drops (or stores unembedded) a bad entry. *Cost:* memory.ex only, ~6 lines + tests. *Weaker than A alone:* `store/4` keeps returning `:ok` for a payload that was silently dropped — the API contract lies in the success direction, which is the counterfeit shape this program exists to eliminate. Its one virtue is defence against raw casts that don't exist. Priced as an optional belt to A's braces (D5), not as the fix.
- **C — Serialize non-string content before embedding.** `entry_embedding` renders non-binary content (`inspect/1` or `Jason.encode`) and embeds the rendering; the entry is stored. *Cost:* memory.ex only, ~8 lines. *Rejected on the merits, not the price:* it contradicts the module's own typespec (`content: String.t()`); it computes similarity vectors over `inspect` text of arbitrary maps — scores that look meaningful and aren't, the exact failure the Embeddings moduledoc's "no pseudo fallback" section (embeddings.ex:21-28) was written against; it leaves a raw map in `entry.content`, which `format_context_for_llm/1` (:321-340) then hands to LLM consumers as a message body; and it converts a caller bug into permanently invisible behaviour. It also doesn't fully work: non-encodable terms still need an error path, so C is A/D plus a semantics change, not instead of them.
- **D — Make `Embeddings.embed/1` total.** Add a fallback clause: `def embed(_text, _opts), do: {:error, :non_string_input}` (name per D4), and widen the @spec accordingly. *Cost:* embeddings.ex, ~4 lines + spec + tests. *What it buys:* **every** armed path disarms at once — store (entry stored with `embedding: nil` via the existing degrade at :345-350), Memory.search (its handler already replies the error tuple, :199-201), and Registry.discover (already degrades to keyword matching on `{:error, _}`). Verified safe against all six call sites: every one already cases on the tuple (§3). It is also the module's own stated philosophy — "provider errors are returned; callers decide how to degrade" (embeddings.ex:21-28, :50-54) — extended to input errors. *What it does not buy alone:* Memory would silently **store** a map-content entry (embedding nil, content still a map flowing to `format_context_for_llm`). The server lives, but the store contract stays unenforced. D alone is survival without honesty.

**Recommendation: A + D.** A enforces Memory's advertised contract at its own seam — non-string content is rejected, not stored, with an error return and a log line. D makes the shared DP total, which closes the `search/2` path in the same server and the `Registry.discover` path in the other one, at zero additional call-site cost, and protects every future server-side caller of `embed` by construction. Neither half alone covers the census; together they cover all of it for two small files. B is offered as an optional defence-in-depth decision (D5); C is rejected with reasons, not merely outvoted.

## 6. Build scope and bars (if approved)

**Files a build would touch:**

1. `lib/cybernetic/vsm/system4/memory.ex` — `store/4` seam guard (A): binary-content/map-metadata clause casts as today; fallback clause logs and returns `{:error, :non_string_content}` without casting. (Plus B's handler check only if D5 rules it in.)
2. `lib/cybernetic/intelligence/embeddings.ex` — total fallback clause for `embed/2` (D) + @spec widening + one moduledoc sentence stating input errors return like provider errors.
3. Tests: `test/cybernetic/vsm/system4/memory_test.exs` (store rejection pins) and `test/cybernetic/intelligence/embeddings_wiring_test.exs` (embed totality pin, incl. the Memory.search path). No other test file changes; no assertion in any existing test is edited.

**Bars for the build:**

1. **Reproduction-red first.** On pristine `65b5c2d` (off-mount copy, per program pattern), drive a running Memory (the `memory_test.exs` whereis/`start_supervised!` shape) with `Memory.store("ep-red", :user, %{"text" => "hi"}, %{})`, then show: the `FunctionClauseError` in the crash report, `Process.whereis(Memory)` returning a *different* pid (or `nil` pre-restart), and a previously stored string entry **gone** (ETS/state loss — the §0.2 blast radius, proven, not asserted). Separately show `Memory.search(%{})` exiting its caller on pristine. Both outputs saved with the build report. A build that cannot show the red cannot claim the green.
2. **Post-fix, the same drives:** `store` with map, list, and integer payloads each return `{:error, :non_string_content}`; the Memory pid is **unchanged** across all three; a string entry stored before them is still returned by `get_context` after them; a string store after them succeeds. `Memory.search(%{})` returns `{:error, :non_string_input}` and the server lives. `Registry.discover` with a non-string query returns its keyword-fallback `{:ok, _}` rather than exiting (the D dividend, pinned by test or by a shown drive).
3. **No silent disposition change:** a rejected payload is *not stored* — `stats().total_entries` and `get_context` prove it — and the rejection is visible in the log (the build report quotes the warning line). Nothing about the success path changes: existing `memory_test.exs` and `embeddings_wiring_test.exs` tests pass **unmodified**.
4. **Targeted suites green:** `memory_test.exs`, `embeddings_wiring_test.exs`, `collector_absent_subsystems_test.exs` (the Q-26 suite that stores through Memory), the System4 service/router suites, `registry_test.exs`, `tool_projection_test.exs`, and the SemanticContainer suites — every suite that touches either changed module or any `embed` call site in §3.
5. **Full-suite accounting:** failure set ⊆ the 23 names of `failures-baseline-23.txt` (which contains no Memory/Embeddings names — census-checked — so *any* new name in those areas is a regression by definition); any extra handled under the flake-control protocol (tree-identity + isolation proofs, disclosed by name). Failure list saved as `failures-q35-branch.txt` / `failures-q35-merge.txt`. The honest baseline stays at 23 — this item carries no baseline names to retire.
6. **BOOT_OK soak** (`boot_check.exs`, `mix run --no-start`) on branch and merged tree, per program pattern.

## 7. What the fix must NOT do

- **No cast→call conversion of `store/4`.** Making store synchronous so callers "see" the error would change the Service's hot path and the Q-29 chain-task semantics that were just rebuilt around cast behaviour; it is a different design with its own price, not this item. The seam return + log line is the observability this item buys (D2).
- **No serialization of the payload** (Option C) in any form — no `inspect`-embedding, no `to_string` coercion at the seam. `llm_cdn.ex:446`'s `to_string` is that module's own choice for its own text-ish input; Memory's contract says `String.t()`, and the fix enforces the contract rather than laundering input into it.
- **No provider-behaviour change in `embed`:** the fallback clause fires only on non-binary input; binary input takes the byte-identical existing path, and provider errors propagate unchanged, per the moduledoc's no-fabrication rule.
- **No Registry or SemanticContainer edits.** `Registry.discover` improves as a side effect of D through its existing `{:error, _}` branch; touching registry.ex in this build would blur the accounting. If the discover dividend doesn't materialise at build time, the build stops and reports — it does not reach into registry.ex to make it so.
- **No scope creep into the named latents:** the `clear/1` cache-key exposure (§4 — inert while `embeddings_cache` has no writer) and any Service-side surfacing of store rejections in `do_analyze` are recorded here as named residuals, not fixed in this build.

## 8. Expected end state

The S4 Memory server cannot be killed by the shape of a caller's payload: `store/4` rejects non-string content at its seam with `{:error, :non_string_content}` and a log line, nothing is stored, and the process — with its ETS table and every other episode's context — lives. `Embeddings.embed/1` is total: non-string input returns `{:error, :non_string_input}` like any provider failure, which also disarms `Memory.search/2` and `Registry.discover` through their existing error branches. The honest baseline stays at 23 names; Q-35 closes at merge with the receipt naming the two-file diff and the reproduction-red evidence. Two named residuals remain on the record (§7): the inert `clear/1` cache-key exposure, and Service-side visibility of store rejections beyond the log.

## 9. WC recommendation

**Run one cross-family WC round on this design.** Q-30 could skip WC because it changed no lib code and made no contract claim. This design does the opposite on both counts: it changes the contract of the system's single embedding DP (embeddings.ex:3 — "the single embedding design parameter for the whole system") from partial to total, and it sets a rejection contract at a GenServer seam whose only two production callers ignore return values. Those are exactly the kinds of claims a hostile seat is for: whether totality breaks an assumption somewhere the grep census can't see (a caller that *relies* on the raise as validation, a dialyzer/spec consumer), and whether A+D is genuinely sufficient or B is load-bearing. The census is grep-complete for call sites, so the WC's job is narrow and cheap: attack the contract reasoning, not re-run the census. If Jay prefers to skip, the design stands on §3's verified fact that all six call sites already handle the error tuple — but the recommendation is to run it, per the Q-27/Q-29 pattern for lib-contract changes.

## 10. Decisions for Jay

- **D1 — Fix shape.** A + D (store-seam rejection **and** a total `embed/1`) over A-only (leaves `search/2` and `Registry.discover` armed), D-only (server survives but silently stores off-contract content), B-only (server survives, API lies), and C (serialization — rejected on the merits, §5). *Recommended: A + D.*
- **D2 — `store/4` stays a cast.** Success still returns `:ok`; rejection returns `{:error, :non_string_content}` and logs a warning, with no cast→call conversion (§7). *Recommended: adopt as stated.*
- **D3 — Rejected-payload disposition.** Not stored at all (entry, stats, and context all untouched) over stored-with-`embedding: nil`. *Recommended: not stored* — the entry's content would otherwise flow as a non-string message body to LLM consumers via `format_context_for_llm/1`.
- **D4 — Error reason names.** `{:error, :non_string_content}` at the store seam; `{:error, :non_string_input}` from `embed/1`. (Shape only; either atom is greppable and distinct from provider errors, which propagate unchanged.) *Recommended: as named.*
- **D5 — Defence in depth (Option B).** Also add the `is_binary` check inside `handle_cast({:store, …})` (drop + log), guarding against raw-cast senders that do not exist today. *Recommended: no* — A + D already make the handler's embed call total, so a raw-cast map payload would store unembedded rather than crash; adding B changes that disposition silently and duplicates the seam logic. Record the raw-cast disposition (stored, `embedding: nil`, under D) as accepted.
- **D6 — Metadata guard rides along.** The store seam also rejects non-map `metadata` (`{:error, :non_map_metadata}`), closing the deferred `BadMapError` on the `get_context` read path (§4) at the same seam for the same cost class. *Recommended: yes.*
- **D7 — Scope guard.** The build touches memory.ex, embeddings.ex, and their two test files only; no registry.ex, semantic_container.ex, or service.ex changes (§7), and the §7 residuals stay named-not-fixed. *Recommended: adopt.*
- **D8 — WC.** One cross-family WC round on this design before build, per §9. *Recommended: run it.*
