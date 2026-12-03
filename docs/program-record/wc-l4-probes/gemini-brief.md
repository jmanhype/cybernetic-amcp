# WC REFUTATION BRIEF — SLATE-L4 / Q-35 design (cybernetic-amcp, Elixir/OTP)

You are the cross-family Weaponized-Curiosity (WC) seat. The design below was written by a Claude-family agent. You are a genuinely different family (Google Gemini). You have NO repository access: everything you may use is in this brief. Do not invent code you were not shown; where the excerpts are insufficient to verify a claim, say so explicitly and mark the claim accordingly.

## Your mandate — refute first
Attack every load-bearing claim in the design, the recommendation (Option A+D), and the decision slate D1-D8. For EACH numbered claim below, return exactly one verdict: SURVIVES, WEAKENED, or REFUTED, with reasons grounded in the excerpts. Then propose gates a v2 of the design must carry, each with an observable failure condition.

Claims to judge:
- C1: Memory.store/4 with non-string content crashes the S4 Memory GenServer (FunctionClauseError from Embeddings.embed/1's is_binary guard, raised inside handle_cast).
- C2: The crash is reachable from production today via Service.do_analyze/3 passing episode.data (typed any(), unchecked by Episode.new/4).
- C3: The blast radius is total: Memory owns the :s4_memory ETS table (created in init/1) and all context state, so its death loses every stored episode; the supervisor restarts an empty Memory.
- C4: store/4 is a cast, so no caller can observe the failure; the server seam is the only honest fix location.
- C5: Memory.search/2 is a second crash path into the same server (unguarded query through a GenServer.call, exiting the caller too), currently latent (no lib/ callers).
- C6: Registry.discover (capabilities Registry) is the same class in a different server, and Option D (making Embeddings.embed/1 total) fixes it for free through its existing {:error,_} keyword-fallback branch — no registry.ex change needed.
- C7: All six lib/ call sites of Embeddings.embed already match on the {:ok,_}/{:error,_} tuple; none expects or rescues a raise; therefore making embed/1 total is safe at every call site.
- C8: Option C (serialize non-string content before embedding) is correctly rejected on the merits.
- C9: The recommendation A+D is sufficient: A (store-seam rejection) + D (total embed) together cover the whole census; B (handle_cast guard) is genuinely unnecessary defence-in-depth (decision D5 recommends against B).
- C10: The decision slate D1-D8 (fix shape, cast stays, rejected payload not stored, error atom names, no-B, metadata guard rides along, scope guard, WC) is sound as recommended.
- C11: The build bars in design section 6 (reproduction-red first, pid-unchanged proofs, no silent disposition change, targeted suites, full-suite accounting against the 23-name baseline, BOOT_OK soak) are adequate to prove the fix.

Also answer: is there any caller, dialyzer/spec consumer, or OTP behaviour that could RELY on embed/1 raising (using the raise as validation), which the grep census cannot see? Is A's return-value signal honest given both production callers ignore returns?

## Output format (required)
1. A verdict table: C1..C11 with SURVIVES / WEAKENED / REFUTED.
2. Per-claim reasoning, citing excerpt/line evidence from this brief.
3. A numbered gate list for a v2, each gate with an observable failure condition.
4. A closing position: approve A+D as designed, approve with gates, or do not approve — and why.

---
# PART 1 — THE DESIGN UNDER REVIEW (full text)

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


---
# PART 2 — CODE EXCERPTS AT COMMIT 65b5c2d (verbatim, git show)

## Excerpt 1 — lib/cybernetic/intelligence/embeddings.ex (FULL FILE, 103 lines)
```elixir
defmodule Cybernetic.Intelligence.Embeddings do
  @moduledoc """
  The single embedding design parameter (DP) for the whole system.

  Before this module existed (Axiomatic Design coupling register #4/#5,
  Issue #86), three subsystems each generated their own counterfeit
  embeddings:

  - `Cybernetic.Capabilities.Registry` hashed text with SHA-256 and
    dressed the bytes up as a 16-dimension vector.
  - `Cybernetic.Content.SemanticContainer` fell back to the same
    hash-expansion trick whenever ReqLLM was unavailable.
  - `Cybernetic.VSM.System4.Memory` generated 768 *random* floats per
    query and never actually compared them to anything.

  All three now delegate here. This module calls a real embedding
  provider — the same `embed/2` implementations the S4 LLM providers
  already expose — and normalizes their result shapes to a plain
  `{:ok, [float()]}`.

  ## No pseudo fallback

  If the configured provider is unreachable or returns an error, that
  error is returned to the caller. This module will never fabricate a
  hash-based or random vector: a fake embedding is worse than no
  embedding, because every downstream similarity score computed from it
  is meaningless while looking meaningful. Callers decide how to
  degrade (skip indexing, keyword fallback, empty result set).

  ## Configuration

      config :cybernetic, :embeddings,
        provider: :ollama,
        model: "nomic-embed-text",
        dimensions: 768

  `provider` is `:ollama` (default, local, no API key), `:openai`, or
  any module implementing `embed(text, opts)` — the module form is the
  seam tests use to inject a deterministic provider. `model` is passed
  through to the provider only when set; provider defaults apply
  otherwise. Per-call `opts` (`provider:`, `model:`) override config.
  """

  alias Cybernetic.VSM.System4.Providers.{Ollama, OpenAI}

  @type provider :: :ollama | :openai | module()

  @doc """
  Embed `text` with the configured provider.

  Returns `{:ok, embedding}` with the provider's vector as a list of
  floats, or `{:error, reason}` when the provider fails. Provider
  errors are propagated unchanged — never replaced with a fabricated
  vector.
  """
  @spec embed(String.t(), keyword()) :: {:ok, [float()]} | {:error, term()}
  def embed(text, opts \\ []) when is_binary(text) do
    config = Application.get_env(:cybernetic, :embeddings, [])
    provider = Keyword.get(opts, :provider) || Keyword.get(config, :provider, :ollama)
    model = Keyword.get(opts, :model) || Keyword.get(config, :model)

    provider_opts = if model, do: [model: model], else: []

    case provider_module(provider) do
      {:ok, module} ->
        module
        |> apply(:embed, [text, provider_opts])
        |> normalize_result()

      {:error, _} = error ->
        error
    end
  end

  @spec provider_module(provider()) ::
          {:ok, module()} | {:error, {:unknown_embedding_provider, term()}}
  defp provider_module(:ollama), do: {:ok, Ollama}
  defp provider_module(:openai), do: {:ok, OpenAI}

  defp provider_module(module) when is_atom(module) do
    if Code.ensure_loaded?(module) and function_exported?(module, :embed, 2) do
      {:ok, module}
    else
      {:error, {:unknown_embedding_provider, module}}
    end
  end

  defp provider_module(other), do: {:error, {:unknown_embedding_provider, other}}

  # Providers return {:ok, %{embeddings: vector, dimensions: n, usage: _}}
  # (note: the S4 providers use the plural key `embeddings` for a single
  # vector). Accept that shape plus the plainer variants so new
  # providers and test doubles do not have to match it exactly.
  @spec normalize_result(term()) :: {:ok, [float()]} | {:error, term()}
  defp normalize_result({:ok, vector}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{embedding: vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{embeddings: vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{"embedding" => vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:ok, %{"embeddings" => vector}}) when is_list(vector), do: {:ok, vector}
  defp normalize_result({:error, _reason} = error), do: error

  defp normalize_result(other), do: {:error, {:unexpected_embedding_response, other}}
end
```

## Excerpt 2 — lib/cybernetic/vsm/system4/memory.ex (FULL FILE, 405 lines)
```elixir
defmodule Cybernetic.VSM.System4.Memory do
  @moduledoc """
  Conversation memory for S4 Intelligence Hub.

  Maintains context across episode interactions using an ETS-backed
  sliding window memory with semantic chunking.

  There is no CRDT synchronization: an earlier version of this
  moduledoc claimed it on the strength of a TODO comment in
  broadcast_memory_update/2. That claim is struck (Phase 4 §6.3);
  whether S4 memory should sync at all is Cluster 3's question,
  not a roadmap entry here.
  """

  use GenServer
  require Logger

  alias Cybernetic.Intelligence.Embeddings

  @table_name :s4_memory
  # tokens
  @max_context_size 10_000
  @max_episodes 20
  # 1 hour
  @ttl_ms 3_600_000

  defstruct [
    :table,
    :contexts,
    :embeddings_cache,
    :stats
  ]

  @type t :: %__MODULE__{
          table: atom(),
          contexts: map(),
          embeddings_cache: map(),
          stats: map()
        }

  @type context_entry :: %{
          episode_id: String.t(),
          timestamp: integer(),
          role: :user | :assistant | :system,
          content: String.t(),
          tokens: integer(),
          metadata: map(),
          embedding: [float()] | nil
        }

  # Public API

  @doc """
  Start the memory service.
  """
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: __MODULE__)
  end

  @doc """
  Store an episode interaction in memory.
  """
  def store(episode_id, role, content, metadata \\ %{}) do
    GenServer.cast(__MODULE__, {:store, episode_id, role, content, metadata})
  end

  @doc """
  Retrieve context for an episode, including related memories.
  """
  def get_context(episode_id, opts \\ []) do
    GenServer.call(__MODULE__, {:get_context, episode_id, opts})
  end

  @doc """
  Search memories by semantic similarity.
  """
  def search(query, opts \\ []) do
    GenServer.call(__MODULE__, {:search, query, opts})
  end

  @doc """
  Clear memory for a specific episode or all episodes.
  """
  def clear(episode_id \\ :all) do
    GenServer.call(__MODULE__, {:clear, episode_id})
  end

  @doc """
  Get memory statistics.
  """
  def stats do
    GenServer.call(__MODULE__, :stats)
  end

  # GenServer callbacks

  @impl GenServer
  def init(_opts) do
    table =
      :ets.new(@table_name, [
        :set,
        :public,
        :named_table,
        {:read_concurrency, true},
        {:write_concurrency, true}
      ])

    state = %__MODULE__{
      table: table,
      contexts: %{},
      embeddings_cache: %{},
      stats: %{
        total_entries: 0,
        total_tokens: 0,
        cache_hits: 0,
        cache_misses: 0
      }
    }

    # Schedule cleanup
    schedule_cleanup()

    Logger.info("S4 Memory service initialized")
    {:ok, state}
  end

  @impl GenServer
  def handle_cast({:store, episode_id, role, content, metadata}, state) do
    timestamp = System.system_time(:millisecond)
    tokens = estimate_tokens(content)

    entry = %{
      episode_id: episode_id,
      timestamp: timestamp,
      role: role,
      content: content,
      tokens: tokens,
      metadata: metadata,
      embedding: entry_embedding(content)
    }

    # Store in ETS
    key = {episode_id, timestamp}
    :ets.insert(@table_name, {key, entry})

    # Update context tracking - append new entry to maintain chronological order
    context = Map.get(state.contexts, episode_id, [])
    new_context = manage_context_window(context ++ [entry])
    new_contexts = Map.put(state.contexts, episode_id, new_context)

    # No CRDT broadcast exists behind this call (§6.3).
    broadcast_memory_update(episode_id, entry)

    # Update stats
    new_stats = %{
      state.stats
      | total_entries: state.stats.total_entries + 1,
        total_tokens: state.stats.total_tokens + tokens
    }

    {:noreply, %{state | contexts: new_contexts, stats: new_stats}}
  end

  @impl GenServer
  def handle_call({:get_context, episode_id, opts}, _from, state) do
    max_tokens = Keyword.get(opts, :max_tokens, @max_context_size)
    include_related = Keyword.get(opts, :include_related, true)

    # Get direct context
    direct_context = Map.get(state.contexts, episode_id, [])

    # Get related context if requested
    related_context =
      if include_related do
        find_related_context(episode_id, direct_context, state)
      else
        []
      end

    # Combine and trim to token limit
    combined = combine_contexts(direct_context, related_context, max_tokens)

    # Format for LLM consumption
    formatted = format_context_for_llm(combined)

    {:reply, {:ok, formatted}, update_cache_stats(state, true)}
  end

  @impl GenServer
  def handle_call({:search, query, opts}, _from, state) do
    limit = Keyword.get(opts, :limit, 5)
    threshold = Keyword.get(opts, :threshold, 0.7)

    case Embeddings.embed(query) do
      {:ok, query_embedding} ->
        matches = search_by_embedding(query_embedding, threshold, limit, state)
        {:reply, {:ok, matches}, update_cache_stats(state, false)}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  @impl GenServer
  def handle_call({:clear, episode_id}, _from, state) do
    case episode_id do
      :all ->
        :ets.delete_all_objects(@table_name)
        {:reply, :ok, %{state | contexts: %{}, embeddings_cache: %{}}}

      episode_id ->
        # Clear from ETS
        :ets.match_delete(@table_name, {{{episode_id, :_}, :_}})

        # Clear from state
        new_contexts = Map.delete(state.contexts, episode_id)

        new_cache =
          Map.reject(state.embeddings_cache, fn {k, _} ->
            String.starts_with?(k, episode_id)
          end)

        {:reply, :ok, %{state | contexts: new_contexts, embeddings_cache: new_cache}}
    end
  end

  @impl GenServer
  def handle_call(:stats, _from, state) do
    stats =
      Map.merge(state.stats, %{
        active_episodes: map_size(state.contexts),
        cache_size: map_size(state.embeddings_cache),
        ets_size: :ets.info(@table_name, :size)
      })

    {:reply, stats, state}
  end

  @impl GenServer
  def handle_info(:cleanup, state) do
    # Clean up old entries
    cutoff = System.system_time(:millisecond) - @ttl_ms

    # Remove from ETS
    :ets.select_delete(@table_name, [
      {{{:_, :"$1"}, %{timestamp: :"$2"}}, [{:<, :"$2", cutoff}], [true]}
    ])

    # Clean contexts
    new_contexts =
      Enum.reduce(state.contexts, %{}, fn {episode_id, entries}, acc ->
        recent = Enum.filter(entries, &(&1.timestamp > cutoff))
        if recent != [], do: Map.put(acc, episode_id, recent), else: acc
      end)

    schedule_cleanup()
    {:noreply, %{state | contexts: new_contexts}}
  end

  # Private functions

  defp manage_context_window(context) do
    # Context is already in chronological order
    # Take the most recent messages (from the end)
    context
    |> Enum.take(-@max_episodes)
    |> trim_to_token_limit(@max_context_size)
  end

  defp trim_to_token_limit(entries, max_tokens) do
    {kept, _} =
      Enum.reduce(entries, {[], 0}, fn entry, {acc, tokens} ->
        new_tokens = tokens + entry.tokens

        if new_tokens <= max_tokens do
          {[entry | acc], new_tokens}
        else
          {acc, tokens}
        end
      end)

    Enum.reverse(kept)
  end

  defp find_related_context(_episode_id, direct_context, state) do
    # Use episode metadata to find related episodes
    # This would use semantic search in production

    related_ids = extract_related_episodes(direct_context)

    Enum.flat_map(related_ids, fn id ->
      Map.get(state.contexts, id, [])
      # Take top 3 from each related
      |> Enum.take(3)
    end)
  end

  defp extract_related_episodes(context) do
    # Extract episode references from metadata
    context
    |> Enum.flat_map(fn entry ->
      Map.get(entry.metadata, :references, [])
    end)
    |> Enum.uniq()
    |> Enum.take(5)
  end

  defp combine_contexts(direct, related, max_tokens) do
    # Prioritize direct context, add related if space
    direct_tokens = Enum.sum(Enum.map(direct, & &1.tokens))
    remaining = max_tokens - direct_tokens

    if remaining > 0 do
      related_trimmed = trim_to_token_limit(related, remaining)
      direct ++ related_trimmed
    else
      trim_to_token_limit(direct, max_tokens)
    end
  end

  defp format_context_for_llm(entries) do
    # Entries are already in chronological order
    entries
    |> Enum.group_by(& &1.episode_id)
    |> Enum.map(fn {episode_id, episode_entries} ->
      messages =
        Enum.map(episode_entries, fn entry ->
          %{
            role: entry.role,
            content: entry.content,
            timestamp: entry.timestamp
          }
        end)

      %{
        episode_id: episode_id,
        messages: messages
      }
    end)
  end

  # Entries carry the embedding computed at store time. When the
  # provider is unavailable the entry is stored with embedding: nil
  # and semantic search simply skips it — no fabricated vector.
  defp entry_embedding(content) do
    case Embeddings.embed(content) do
      {:ok, embedding} -> embedding
      {:error, _reason} -> nil
    end
  end

  defp search_by_embedding(query_embedding, threshold, limit, _state) do
    :ets.tab2list(@table_name)
    |> Enum.map(fn {_key, entry} -> entry end)
    |> Enum.filter(&(&1.embedding != nil))
    |> Enum.map(fn entry ->
      {entry, cosine_similarity(query_embedding, entry.embedding)}
    end)
    |> Enum.filter(fn {_entry, similarity} -> similarity >= threshold end)
    |> Enum.sort_by(fn {_entry, similarity} -> similarity end, :desc)
    |> Enum.take(limit)
    |> Enum.map(fn {entry, _similarity} -> entry end)
  end

  defp cosine_similarity(a, b) when length(a) != length(b), do: 0.0

  defp cosine_similarity(a, b) do
    dot_product = Enum.zip(a, b) |> Enum.map(fn {x, y} -> x * y end) |> Enum.sum()
    magnitude_a = :math.sqrt(Enum.map(a, &(&1 * &1)) |> Enum.sum())
    magnitude_b = :math.sqrt(Enum.map(b, &(&1 * &1)) |> Enum.sum())

    if magnitude_a == 0.0 or magnitude_b == 0.0 do
      0.0
    else
      dot_product / (magnitude_a * magnitude_b)
    end
  end

  defp estimate_tokens(content) when is_binary(content) do
    # Rough estimate: ~4 characters per token
    div(String.length(content), 4)
  end

  defp estimate_tokens(_), do: 0

  # No-op by design (Phase 4 §6.3): there is no CRDT integration
  # behind this call and none is scheduled here. The function is
  # kept so the store path's shape is stable; it records nothing
  # and broadcasts nothing. S4 memory synchronization, if it is
  # ever built, is Cluster 3's question.
  defp broadcast_memory_update(_episode_id, _entry), do: :ok

  defp update_cache_stats(state, hit?) do
    if hit? do
      put_in(state.stats.cache_hits, state.stats.cache_hits + 1)
    else
      put_in(state.stats.cache_misses, state.stats.cache_misses + 1)
    end
  end

  defp schedule_cleanup do
    # Every minute
    Process.send_after(self(), :cleanup, 60_000)
  end
end
```

## Excerpt 3 — Service caller paths (service.ex excerpts)
Q-29 comment ~:225, detect_task_type guard ~:341, attempt_providers ~:390-435 (Memory.store at :404), do_analyze :437:
```elixir
    case Map.pop(state.pending, task_ref) do
      {nil, _pending} ->
        Logger.warning("S4 Service dropping chain result for unknown task ref")
        {:noreply, state}

      {from, pending} ->
        Process.demonitor(task_ref, [:flush])
        new_state = update_stats(%{state | pending: pending}, result)
        GenServer.reply(from, result)
        {:noreply, new_state}
    end
  end

  # Q-29: a chain task died without returning — its catches convert
  # breaker-call exits to values, so this is reachable only via a
  # death outside them (e.g. Memory.store exiting). The caller gets
  # the distinct chain-exit shape and the request counts as failed.
  @impl true
  def handle_info({:DOWN, task_ref, :process, _pid, reason}, state) do
    case Map.pop(state.pending, task_ref) do
      {nil, _pending} ->
        {:noreply, state}

      {from, pending} ->
        result = {:error, {:chain_task_exit, reason}}
        new_state = update_stats(%{state | pending: pending}, result)
        GenServer.reply(from, result)
        {:noreply, new_state}
    end
  end

...[snip]...
    end
  end

  defp detect_task_type(%Episode{data: data}) when is_binary(data) do
    # Analyze data content to detect task type
    content = String.downcase(data)

    cond do
      String.contains?(content, ["reason", "logic", "analyze", "think"]) -> :reasoning
      String.contains?(content, ["code", "function", "implement", "program"]) -> :code_generation
      String.contains?(content, ["quick", "simple", "fast"]) -> :fast
...[snip]...
  defp attempt_providers(episode, [provider | rest], budget, state) do
    module = Map.get(state.providers, provider)
    circuit_breaker_name = :"s4_provider_#{provider}"

    # Q-29: the breaker enforces the attempt deadline and replies by
    # it, so in healthy operation this call returns a value. The
    # catch :exit is a backstop for a dead or wedged breaker: the
    # exit is converted to the breaker's own exit reply shape so the
    # chain advances uniformly — it can never kill the chain task's
    # caller, and the chain task itself is expendable.
    attempt =
      try do
        AdaptiveCircuitBreaker.call(
          circuit_breaker_name,
          fn ->
            # Store context before calling provider
            Memory.store(episode.id, :system, "Routing to #{provider}", %{provider: provider})

            # Call the provider
            case module.analyze_episode(episode, budget: budget) do
              {:ok, result} ->
                Map.put(result, :provider, provider)

              error ->
                throw(error)
            end
          end,
          attempt_deadline_ms()
        )
      catch
        :exit, reason -> {:error, {:exit, reason}}
      end

    case attempt do
      {:ok, result} ->
        {:ok, result}

      {:error, :circuit_breaker_open} ->
        Logger.warning("Circuit breaker open for #{provider}, trying next")
        attempt_providers(episode, rest, budget, state)

      {:error, reason} ->
        Logger.warning("Provider #{provider} failed: #{inspect(reason)}, trying next")
        attempt_providers(episode, rest, budget, state)
    end
  end

  defp do_analyze(episode, opts, state) do
    # Store the episode in memory
    Memory.store(episode.id, :user, episode.data || "", %{})

    # Route to appropriate provider
    route_to_provider(episode, Keyword.get(opts, :budget, %{}), state)
  end

  defp update_stats(state, result) do
    stats = state.stats

```

## Excerpt 4 — Episode type + constructor (episode.ex excerpt)
`data: any()` in the @type; `new/4` stores `data` with no shape check:
```elixir
          | :anomaly_detection
          | :compliance_check
          | :optimization
          | :prediction
          | :classification

  @type t :: %__MODULE__{
          id: String.t(),
          kind: kind(),
          title: String.t(),
          context: map(),
          data: any(),
          metadata: map(),
          priority: :low | :normal | :high | :critical,
          created_at: DateTime.t(),
          source_system: atom()
        }

  @doc """
  Create a new episode with generated ID and timestamp.
  """
  def new(kind, title, data, opts \\ []) do
    %__MODULE__{
      id: generate_id(),
      kind: kind,
      title: title,
      context: Keyword.get(opts, :context, %{}),
      data: data,
      metadata: Keyword.get(opts, :metadata, %{}),
      priority: Keyword.get(opts, :priority, :normal),
      created_at: DateTime.utc_now(),
      source_system: Keyword.get(opts, :source_system, :unknown)
    }
  end

  @doc """
  Generate a unique episode ID.
  """
  def generate_id do
    :crypto.strong_rand_bytes(16)
    |> Base.encode16(case: :lower)
  end

  @doc """
  Convert episode to a prompt-friendly format.
  """
```

## Excerpt 5 — Registry.discover handler + keyword fallback (registry.ex excerpts)
API: `def discover(query, opts \\ [])` at :136, spec'd String.t(). Handler at :290ff; the {:error,_} branch falls back to keyword_match/4 at :434:
```elixir
    threshold = Keyword.get(opts, :threshold, state.match_threshold)
    limit = Keyword.get(opts, :limit, state.max_results)
    filter_fn = Keyword.get(opts, :filter, fn _ -> true end)

    result =
      case Embeddings.embed(query) do
        {:ok, query_embedding} ->
          matches =
            state.capabilities
            |> Map.values()
            |> Enum.filter(filter_fn)
            |> Enum.filter(&(&1.embedding != nil))
            |> Enum.map(fn cap ->
              similarity = cosine_similarity(query_embedding, cap.embedding)
              {cap, similarity}
            end)
            |> Enum.filter(fn {_cap, sim} -> sim >= threshold end)
            |> Enum.sort_by(fn {_cap, sim} -> sim end, :desc)
            |> Enum.take(limit)
            |> Enum.map(fn {cap, _sim} -> cap end)

          {:ok, matches}

        {:error, reason} ->
          # Fall back to keyword matching
          Logger.warning("Embedding failed, using keyword matching", reason: reason)
          matches = keyword_match(query, state.capabilities, limit, filter_fn)
          {:ok, matches}
      end

    new_stats = Map.update!(state.stats, :discoveries, &(&1 + 1))
    emit_telemetry(:discover, start_time, %{query: query, results: length(elem(result, 1))})

    {:reply, result, %{state | stats: new_stats}}
  end

  @impl true
  def handle_call({:match_semantic, embedding, opts}, _from, state) do
...[snip]...
  defp keyword_match(query, capabilities, limit, filter_fn) do
    query_words =
      query
      |> String.downcase()
      |> String.split(~r/\s+/)
      |> MapSet.new()

    capabilities
    |> Map.values()
    |> Enum.filter(filter_fn)
    |> Enum.map(fn cap ->
      cap_words =
        "#{cap.name} #{cap.description}"
        |> String.downcase()
        |> String.split(~r/\s+/)
        |> MapSet.new()

      overlap = MapSet.intersection(query_words, cap_words) |> MapSet.size()
      {cap, overlap}
    end)
    |> Enum.filter(fn {_cap, overlap} -> overlap > 0 end)
    |> Enum.sort_by(fn {_cap, overlap} -> overlap end, :desc)
    |> Enum.take(limit)
    |> Enum.map(fn {cap, _overlap} -> cap end)
  end

  @spec emit_telemetry(atom(), integer(), map()) :: :ok
  defp emit_telemetry(event, start_time, metadata) do
    duration = System.monotonic_time(:millisecond) - start_time
```

## Excerpt 6 — Other embed call sites
llm_cdn.ex:446 `case Embeddings.embed(to_string(text)) do`; tool_projection.ex:298 `case Embeddings.embed(embedding_text(tool)) do` where embedding_text/1 builds a String.t() by interpolation; semantic_container.ex generate_embedding/1 (:577-584) and get_or_generate_embedding/2 (:664-670):
```elixir
  end

  # Embeddings come from the single shared DP
  # (Cybernetic.Intelligence.Embeddings). There is deliberately no
  # local fallback: if the provider fails, the error propagates and
  # the container is stored without an embedding (see
  # maybe_generate_embedding/3) instead of being indexed under a
  # fabricated hash vector.
  @spec generate_embedding(binary()) :: {:ok, embedding()} | {:error, term()}
  defp generate_embedding(content) do
    content
    |> truncate_for_embedding()
    |> Embeddings.embed()
  end

  @spec truncate_for_embedding(binary()) :: String.t()
  defp truncate_for_embedding(content) do
    max_chars = Config.llm_max_content_length()

    content
    |> to_string()
    |> String.slice(0, max_chars)
  end

  @spec store_content(map(), t(), binary()) :: :ok | {:error, term()}
  defp store_content(state, container, content) do
    path = content_path(container)

    case state.storage_adapter.put(container.tenant_id, path, content) do
      {:ok, _artifact} -> :ok
      :ok -> :ok
...[snip]...
  end

  @spec content_path(t()) :: String.t()
  defp content_path(container) do
    "containers/#{container.content_hash}"
  end

  @spec get_or_generate_embedding(binary() | embedding(), keyword()) ::
          {:ok, embedding()} | {:error, term()}
  defp get_or_generate_embedding(query, _opts) when is_list(query) do
    # Already an embedding
    {:ok, query}
  end

  defp get_or_generate_embedding(query, _opts) when is_binary(query) do
    generate_embedding(query)
  end

  @spec count_unique_tenants(map()) :: non_neg_integer()
  defp count_unique_tenants(state) do
    :ets.tab2list(state.tenant_index)
```

## Excerpt 7 — Supervision + grep facts (verified by the coordinator at 65b5c2d)
- application.ex:249: `{Cybernetic.VSM.System4.Memory, []}` is a child of the top-level application supervisor (full tree), listed after the S4 Service.
- `git grep 'Memory.store' lib/`: exactly two call sites, service.ex:404 and service.ex:437 (plus the comment at service.ex:225). Test call sites all pass string literals.
- `git grep 'Embeddings.embed' lib/`: exactly six call sites — memory.ex:194, memory.ex:346, registry.ex:293, llm_cdn.ex:446, tool_projection.ex:298, semantic_container.ex:582.
- `git grep 'embeddings_cache' memory.ex`: the field is declared (:30, :37), initialised to %{} in init (:111), cleared in clear/1 (:209, :219-223), and read for stats (:232). No line anywhere writes an entry into it.
- No raw `GenServer.cast(Memory, {:store, ...})` sender exists outside memory.ex itself.
