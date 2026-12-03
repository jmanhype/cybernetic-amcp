# Phase 4 Design — Cluster 6: Memory That Stays Current

**Repo:** jmanhype/cybernetic-amcp @ `2646ec9` (Phase 3 complete; census read from the `amcp-merge` worktree at that hash)
**Date:** 2026-11-28 · **Status:** DESIGN ONLY — nothing built, branched, committed, or posted. Build requires Jay's approval of this design and its decisions, per the Phase 1–3 pattern.
**Cluster:** IP-29 (incremental sync), IP-33 (connector registry), IP-34 (durable ingest), IP-08 (aggregator episodes — this phase's half; Phase 2 built the match hook). Ruled **KEEP** by Jay 2026-11-28 (`RULINGS-2026-11-28.md`).
**Litepaper posture, stated once:** the entire content layer (IP-29/IP-33/IP-34) has **NO ANCHOR** in the published design — the paper has no CMS connectors, no Drive, no ingest. IP-08 is **REFINED** by the paper: the aggregator→S4 feed and its purpose are confirmed (§3.7), but the paper's packaging unit is *reports and pattern summaries*, not "episodes" — the word appears nowhere in the paper. Everything in this phase is therefore repo-issue authority (Issues #70, #73, #74) plus the slate's reconstructions. That does not weaken the cluster; it means Jay is ruling on local invention throughout, and the design prices it as such.

---

## 0. What is actually there at `2646ec9` (the ground this design stands on)

### 0.1 The headline: the content layer is eight real connectors with zero callers, and the two flagship sync protocols are structurally incapable of advancing

Every connector module is real, substantial code (347–535 lines each): WordPress, Contentful, Drupal, Ghost, Sanity, Strapi, GoogleDrive — plus the `Connector` behaviour itself. **No module in `lib/` calls `Connector.sync/2`, `Connector.changes/2`, or `Content.Supervisor.list_connectors/0`.** There is no sync scheduler, no per-connector process, no stored connector state anywhere. The entire intake side of "memory" is a library nobody invokes.

The two token-based connectors cannot advance their tokens even if called, for a structural reason that no single-line fix touches:

- **Contentful** (`contentful.ex:167-190`): `get_changes/2` branches on `state.sync_token` — a field initialised to `nil` (`contentful.ex:70`) and **written by nothing**. `fetch_sync_pages/3` dutifully returns the `nextSyncUrl`-derived token, and `get_changes` binds it to `_next_token` and discards it. Every call is `initial=true` forever. (Premise correction vs the intent pass: at `d765602` the discard was at the bind site; at `2646ec9` a `sync_token` read path exists but the write path does not. The defect is identical in effect.)
- **Google Drive** (`google_drive.ex:141-149, 378-415`): `get_changes/2` ignores its `since` argument, fetches a start page token if none is held — a token meaning "changes from *now*", so a first call is empty by construction — and `fetch_changes/3` drops the terminal `newStartPageToken` beside the comment "could store new_token for next sync." The updated state is never returned: the behaviour's `get_changes` returns `{:ok, [items]}` and `sync` returns counts. **The behaviour's own return shapes have no channel for an advanced token.** Connector state is a caller-held plain map (`Connector.create/2` returns `{module, state}`); no process owns it, so there is nowhere for a token to live between syncs even if one were returned.

The five timestamp connectors are, quietly, the honest ones: WordPress (`modified_after`), Drupal (`changed >=`), Ghost (`updated_at >=`), Sanity (`_updatedAt >=`), Strapi (`updatedAt $gte`) all do real server-side delta filtering — but the `since` watermark must be supplied by a caller, no caller exists, and nothing persists a watermark. Delta *capability* exists in five modules; a delta *protocol* exists in none.

**Deletions are counted, never performed — in both token connectors, by two different mechanisms:**
- Contentful's Sync API returns deleted entries/assets; `fetch_sync_pages` filters `sys.type == "Entry"` at parse (`contentful.ex:391-393`), so deletions are discarded before any consumer could see them.
- Drive's `fetch_changes` filters out changes with no `file` (`google_drive.ex:400`) — which is exactly the shape of a `removed: true` change. Trashed files do parse, and `sync/2` counts them (`deleted: acc.deleted + 1`) — and then does nothing: `process_item` is skipped and no delete is issued.
- The purge target already exists and is complete: `SemanticContainer.delete/1` removes the ETS row, the tenant-index entry, the HNSW entry, and the stored blob (`semantic_container.ex:329-352`). No sync path calls it. One gap: containers record `source`/`source_id` in metadata, but there is no lookup by source identity — a purge needs a source→container resolution that does not exist yet.

### 0.2 The registry lie is one function (IP-33)

`Content.Supervisor.list_connectors/0` (`content/supervisor.ex:93-98`) returns exactly `[WordPress, GoogleDrive]` of the eight connector modules present in `content/connectors/`. Six implemented connectors are invisible to the only enumeration path. Nothing calls the function today, so the lie is dormant — it activates the moment anything (a sync scheduler, a health check, this phase's ledger) trusts it.

### 0.3 Ingest (IP-34): a real pipeline whose durability claim is still fiction, word for word

`Content.Pipeline.Ingest` (791 lines) is real work: SSRF-pinned fetch, size caps, normalize/embed/containerize/index stages, batch via `Task.async_stream`. Its async machinery is exactly what the intent pass found at `d765602`: jobs live in a GenServer state map, dispatch is `send(self(), {:process_job, job_id})`, execution is `Task.Supervisor.async_nolink`, finished jobs are TTL-swept from memory after 24 h, and the fetch runs with `retry: false` (`ingest.ex:581`). A restart loses every queued and in-flight job silently. The moduledoc still claims "Async processing via Oban jobs" and "Retry with exponential backoff" (`ingest.ex:15,17`) — neither word corresponds to any code in the module; there is no Oban reference in the file.

Oban itself is booted and healthy, with queues `default/critical/analysis/notifications/storage` (`config/config.exs:29-35`) — there is **no `:ingest` queue**, the same shape Phase 3 found for the deleted `PolicyEvaluator`'s nonexistent `:policy` queue. Telegram dispatch already runs on Oban; ingest is the outlier, not the pattern.

### 0.4 What actually persists today — the persistence census

| Store | What it holds | Survives restart? | Who reads it back |
|---|---|---|---|
| `Cybernetic.Storage` (Local adapter, default) | Content blobs for semantic containers | **Yes** (disk) | `SemanticContainer.get_with_content/1` — via ETS metadata that does *not* survive |
| Audit log (Phase 1, `Cybernetic.Audit.Log`) | Append-only hash-chained JSONL; `record/2`, `entries_between/2`, `verify_chain/0` | **Yes** | ReviewCycle (Phase 3), `cyb.audit_verify` |
| Postgres (Repo) | Tenants, artifacts, Oban jobs, policy-adjacent rows from earlier phases | **Yes** | Their owning modules |
| SemanticContainer ETS (`:semantic_containers`, `:container_tenant_index`) | All container metadata, embeddings, tenant index | **No** | The GenServer itself |
| HNSW Index (`:hnsw_nodes` ETS, GenServer) | All vectors for container search | **No** | `SemanticContainer.search_similar/2` only |
| ContextGraph (DeltaCrdt AWLWWMap) | Semantic triples | **No** — DeltaCrdt started with no storage backend (`context_graph.ex:22-28`) | `ContextGraph.query/1`; no production caller found in `lib/` |
| CRDT Graph (`core/crdt/graph.ex`, ETS) | Nodes/edges + hand-rolled merge | **No** | Booted at root (`application.ex:164`); the oh-my-opencode integration wraps its own ContextGraph module |
| S4 Memory (`:s4_memory` ETS) | S4 conversation window | **No — by design** (1 h TTL, 20-episode cap) | `System4.Service` (stores), health collectors (stats) |

The consequence deserves one plain sentence: **today, a restart orphans every content blob in storage** — the bytes persist, the metadata, embeddings, and tenant index that make them findable do not. "Memory" in this system is a cache that believes it is a store.

Two S4 Memory honesty notes: its moduledoc claims "CRDT synchronization," but `broadcast_memory_update/2` (`memory.ex:380-398`) builds a message, drops it, and returns `:ok` beside a TODO naming a `ContextGraph.add_event/3` that does not exist. And its search is real (post-coupling-#5): entries embed via `Cybernetic.Intelligence.Embeddings` and are cosine-compared in-process; the random-vector era is over.

### 0.5 The pgvector parallel universe — built, indexed, and never touched (decides D5)

This census's largest single find. The repo already contains a complete durable vector store that no code uses:

- Migration `20251217000008` enables the `vector` extension.
- Migration `20251217000010` creates `semantic_containers` with `embedding :vector, size: 1536`, tenant FK, status check constraint — **and a real HNSW index** (`USING hnsw (embedding vector_cosine_ops) WITH (m = 16, ef_construction = 64)`).
- `Cybernetic.Schemas.Content.SemanticContainer` is a full Ecto schema (`embedding` as `Pgvector.Ecto.Vector`, changesets for embedding/status/capabilities/policy/tags).
- **Zero modules in `lib/` read or write that schema or table.** The name collision hides it: every `SemanticContainer` reference in the tree is the ETS GenServer.

Meanwhile the live vector path is the hand-rolled `Cybernetic.Intelligence.HNSW.Index` (827 lines, GenServer-serialised inserts/searches over an ETS node table). It is real HNSW (layered graph, ef search), booted at root with dimensions taken from the embeddings config (`application.ex:239-247`). Its **only production consumer is SemanticContainer** (insert/search/delete at `semantic_container.ex:547/565/580`). It has `save/2`/`load/2` persistence functions — called only by its own tests and its moduledoc example. Nothing calls them in `lib/`.

One live conflict the design must price: the pgvector column is `vector(1536)` (sized for OpenAI text-embedding-3-small, per the migration comment), while the embeddings DP defaults to Ollama `nomic-embed-text` at **768** dimensions (`application.ex` falls back to 768; the booted HNSW index follows the config). A third number floats nearby: `Content.Supervisor` passes `embedding_dimensions: 1536` into SemanticContainer's opts — which the module **never reads** (no occurrence of `dimensions` in `semantic_container.ex`). Three dimension claims, one of them vestigial, and the dormant table disagrees with the live default.

### 0.6 Episodes (IP-08): the chain is exactly one emit short — and :facts is emitted into the void

Phase 2's D6 split this entry: the match hook landed (CentralAggregator attaches to `[:cybernetic, :goldrush, :match]`, `[:cybernetic, :work, :finished]`, `[:cybernetic, :work, :failed]` — `central_aggregator.ex:82-110`); episode emission is this phase's half.

The receiving end is complete and was repaired in Phase 3. `LLMBridge.init/1` attaches `default_subscribe/1` to `[:cybernetic, :aggregator, :episode]` (`llm_bridge.ex:146-157`); `handle_episode_event/4` forwards `metadata.episode`; `handle_info({:episode, ep})` routes it through the same path as casts; `to_episode/1` already speaks the aggregator's string-keyed map shape (`"type"`, `"severity"`, `"window_start"`, `"window_end"`, `"id"`); results flow through the Router choke point and SOP suggestions reach the engine only as provenance-carrying drafts via SOPShim (Phase 3 §4).

The producing end is a moduledoc. CentralAggregator's moduledoc promises both `[:cybernetic, :aggregator, :facts]` and `[:cybernetic, :aggregator, :episode]`; `do_emit/1` (`central_aggregator.ex:164-170`) executes **only `:facts`**, every 5 s, from the rolling 60 s window. No episode detection of any kind exists in the module. The raw material is already in its ETS window (per-event entries with source/severity/labels) and its totals table (per-{source, severity, labels} counts) — an episode detector needs no new inputs.

And a fact this design states because nobody has: **`:facts` has no production consumer either.** No module in `lib/` attaches to `[:cybernetic, :aggregator, :facts]`. The aggregator currently publishes a 5-second heartbeat of summaries that only tests listen to. Episodes are not one missing output of a working bus; they are the would-be first real product of it.

### 0.7 What Phases 1–3 hand this phase (use, don't duplicate)

- **The audit log is the system's only durable event memory**, and Phase 3 already treats it as episodic material: ReviewCycle reads ranges of it and writes `:policy_finding` entries; Phase 2's Engine writes `:rule_match` verdicts into it. Any episode record this phase creates belongs in the same log, readable by the same cycle — not in a new episode store.
- **The Oban pattern is proven in-tree** (Telegram dispatch; Pruner + Lifeline plugins already configured). Ingest joins an existing platform surface; it does not pioneer one.
- **The choke-point discipline**: embeddings already have exactly one DP (`Intelligence.Embeddings`, no pseudo fallback). This phase changes where vectors are *stored and searched*, never how they are *made*.
- **SOPShim/ReviewCycle give episodes somewhere to go.** An episode that reaches LLMBridge can already become a draft SOP with provenance. Emission is the only missing link in a chain whose every other link has been built and merged.

### 0.8 Test-suite reality for the memory modules (priced, not assumed)

- **Zero of the canonical 60 failures are ContextGraph or CRDT failures.** The canonical set (`failures-transport-config-branch.txt`) contains no `ContextGraphTest` and no `CRDTMergeTest` entries. Failures under those names appear in full-suite runs as **isolation-proven load flakes** (they pass in isolation; ContextGraphTest was separately isolation-proven 14/14 ×3 during the Phase 2 merge-1 verification). This phase does not price them as defects. It also does not get to claim them fixed.
- The memory-*adjacent* canonical failures are the three `S4MultiProviderTest` "Multi-Provider Episode Routing" tests and the rotating `VSMPathTest` members — Router/VSM-path defects, not memory-store defects. They are named here so nobody bills them to this phase, and this phase's bars do not promise to move them.
- **Connector test coverage is zero.** No test file exists for any connector, `list_connectors/0`, or Contentful/Drive sync (test tree has ingest-queue, semantic-container-storage, aggregator, context-graph, CRDT-merge, HNSW, S4-memory, and LLMBridge tests — and nothing under `content/connectors/`). Delta-sync work starts from no harness, and the connectors call `Req` directly with no stub seam — see branch probe P2 in §6.
- HNSW, ContextGraph, S4 Memory, CentralAggregator, and LLMBridge all have real test files; the episode and pgvector branches inherit working harnesses.

---

## 1. The cluster as one design

Cluster 6's four entries are one sentence: **the system should remember what the world told it, keep that memory current without re-reading the world, and package what it notices into episodes its intelligence can act on.** Each entry is a verb of that sentence:

- IP-33 is the census verb: the registry must tell the truth about what can be remembered *from*.
- IP-29 is the currency verb: sync is a delta protocol with owned state, and deletions are purges, not counts.
- IP-34 is the durability verb: work in flight is as much memory as work finished; the ingest queue must survive the process that queued it.
- IP-08 is the packaging verb: the aggregator's window becomes episodes — the unit S4 already knows how to reason about — and the audit log keeps them.

Two cross-cutting commitments, inherited from Phases 1–3 and applied without exception:

1. **No second store where a substrate already exists.** Sync state goes in Postgres beside the other durable state; episodes go in the audit log beside findings and rule matches; vectors go in the pgvector table that already exists. This phase builds *zero* new storage systems.
2. **Every claim in a moduledoc must be true when the phase merges.** Where a claim cannot be made true in scope (S4 Memory's CRDT claim, the Connector behaviour's "bidirectional operations"), the claim is struck in the branch that touches the module — the Phase 3 wasm-disarm discipline, applied to docs.

---

## 2. IP-33 — the registry tells the truth (smallest build in the phase)

`list_connectors/0` derives from a single canonical list owned by the behaviour module: `@connectors` in `Cybernetic.Content.Connectors.Connector` enumerates all eight implementations, and `Content.Supervisor.list_connectors/0` delegates to it. A test asserts the list against the filesystem reality it can check at compile time — every module under `content/connectors/` that declares `@behaviour Connector` appears in `@connectors` — so the next connector added without a registry update fails CI instead of silently vanishing. The Connector moduledoc's "bidirectional operations" claim is struck in the same branch (no write-back callbacks exist; sync is inbound only, and the doc will say so).

## 3. IP-29 — sync as a delta protocol with owned state

### 3.1 The SyncLedger (D1)

A sync run's continuation state — Contentful sync token, Drive start page token, timestamp watermark for the five timestamp connectors — is durable, per-{connector, tenant} state, and it gets an owner:

- A `sync_states` table (Repo): `{connector, tenant_id}` primary key, `continuation` (map: token and/or watermark), `last_sync_at`, `last_result` (counts). Migration in branch 1.
- `Cybernetic.Content.SyncLedger`: a thin Repo-backed module (no GenServer — state lives in the table, reads/writes are queries; a process would be a cache looking for a reason). API: `fetch(connector, tenant_id) :: {:ok, continuation} | :none`, `commit(connector, tenant_id, continuation, result)`.
- The `Connector` behaviour grows the channel it lacks: `sync/2` keeps its signature, but connectors that hold continuation state read it from and commit it to the ledger inside `sync/2` (the `tenant_id` is already an opt). `get_changes/2` is unchanged for the timestamp five (watermark supplied from the ledger by `sync/2`); for Contentful and Drive, `sync/2` loads the token, runs, and commits the advanced token **only on a fully successful page walk** — a failed sync commits nothing, so the next run resumes from the last good token instead of skipping a gap. This atomicity rule is the design's answer to the failure mode the current code cannot even express.

### 3.2 Deletions are purges (D2)

- Contentful: `fetch_sync_pages` stops filtering deletions away; parsed output separates upserts from deletions (`sys.type in ["DeletedEntry", "DeletedAsset"]` → deletion records carrying the source id).
- Drive: `fetch_changes` stops dropping file-less changes (`removed: true` → deletion record); trashed files join the same path instead of a counter.
- Both `sync/2`s resolve deletions through a new `SemanticContainer.find_by_source(tenant_id, source, source_id)` and call `SemanticContainer.delete/1` for each hit. `sync_result.deleted` becomes a count of purges actually performed; a deletion for an unknown container is a no-op recorded in the run's audit entry, not an error and not a count.
- Every sync run writes one `:content_sync` audit entry (connector, tenant, counts, token-advanced boolean) — sync becomes visible to the same conscience that reads everything else.
- `find_by_source/2` in this branch is a correct-first ETS metadata scan behind the SemanticContainer API; branch 4 makes it durable and indexed (§5.3). The API does not change between branches.

### 3.3 What the timestamp five get

Their `sync/2`s read the watermark from the ledger, pass it as `since`, and commit `max(updated_at)` of the applied items (or the run's start time on an empty delta, stated in code) as the new watermark. Their fetch code does not change — it was already honest; it was the *protocol around it* that was missing.

## 4. IP-34 — ingest on Oban (D4)

- New queue `:ingest` added to the Oban config (concurrency 3, matching `storage`'s conservative posture; ingest is fetch-bound, not CPU-bound).
- `Cybernetic.Workers.IngestWorker` (Oban worker, `queue: :ingest`, `max_attempts: 3`): performs one ingest job end-to-end by calling the pipeline stages that today live behind `{:process_job}`. Oban's attempt/backoff machinery *is* the retry-with-backoff the moduledoc claims; the fetch keeps `retry: false` and the corrected moduledoc says why (retry lives at the job layer, once, not nested inside it).
- `Ingest` keeps its public API (`ingest_url/file/content`, `ingest_batch`, `queue_ingest`, job-status reads). `queue_ingest` becomes an Oban enqueue; job status is read from the Oban job (state, attempt, errors) mapped onto the existing job-result shape. The GenServer state map, `send(self(), {:process_job})` dispatch, and the 24 h in-memory TTL sweep are deleted. Synchronous `ingest/4` (the `GenServer.call` path) stays synchronous and in-process — it was never the durability problem; the *queued* path was.
- Partial completion (Issue #73): a batch enqueue creates one job per item; the batch handle the caller receives is the list of job ids, and per-item outcomes are per-job rows — partial completion becomes a query, not a data structure someone must remember to build.
- The moduledoc is rewritten to describe exactly this. The words "Oban" and "backoff" may appear because they are now true.

## 5. The vector store and container durability — HNSW demoted, pgvector primary (D5, D8)

### 5.1 The position, stated plainly

**Demote.** The greenfield report's reasoning is adopted because the code confirms its premises: the hand-rolled index is in-memory (no durability), GenServer-serialised (one writer/reader at a time), per-node (rebuilt or divergent per node), and — decisively — **the durable alternative is not a new dependency but an already-migrated, already-indexed table that nothing uses.** Keeping hand-rolled HNSW as primary after this phase would be a decision to maintain an algorithms project whose replacement is sitting in the same repo, empty. pgvector becomes the primary vector store for semantic containers. The hand-rolled `HNSW.Index` is not deleted in this phase (see §5.4); it is *demoted* — it loses its only production consumer, is unbooted, and is labelled as such, with its deletion reserved for a future kill ruling rather than smuggled into this build.

### 5.2 Write-through containers (D8)

`SemanticContainer` becomes a write-through cache over the `semantic_containers` table:

- `create`: build container → embed (existing path, unchanged) → insert Repo row (schema changeset; embedding, tenant, metadata, content CID, status `indexed`) → store blob (existing Storage path) → insert ETS. The ETS row is a cache of the Repo row, keyed by the same id.
- `init`: rehydrate ETS + tenant index from Repo (all rows, or per-tenant lazy load if row counts make boot-loading unreasonable — branch probe P4 measures; the table's only writer is this phase, so counts start at zero and the simple path is expected to hold).
- `delete`: delete Repo row, ETS rows, and blob. (HNSW removal disappears with the demotion — there is no second index to keep in sync, which is the point.)
- `search_similar`: pgvector cosine query (`<=>` via the schema's vector field, `ORDER BY embedding <=> $q LIMIT k`) with tenant filter in SQL. The GenServer call remains the API; the ETS/HNSW hop inside it is replaced by a Repo query.
- A restart bar (§7, branch 4) proves the §0.4 orphaning defect is dead: create → restart the container server → `get` and `search_similar` still find the container.

### 5.3 The dimension conflict, settled by the embeddings DP (branch probe P3)

The pgvector column is `vector(1536)`; the live embeddings default is 768. Rule: **the embeddings DP is the only dimension authority** (it already sizes the booted HNSW index from config). Branch 4 carries a migration that alters the column to the dimension the embeddings config resolves to at build time — in practice a new migration fixing the column at 768 to match the current default, with the migration's moduledoc stating that changing the embeddings provider's dimensions requires a paired migration. The dormant table makes this cheap *if it is empty* — branch probe P3 verifies emptiness before the migration is written; if rows exist (they should not — no code writes them), the branch stops and reports instead of migrating over data. `Content.Supervisor`'s unread `embedding_dimensions: 1536` opt is removed in the same branch.

### 5.4 What happens to `HNSW.Index`

- SemanticContainer stops referencing it; `application.ex` stops booting it (the child spec and its comment are removed).
- The module stays in the tree with its tests passing, its moduledoc rewritten to state its demoted status verbatim: formerly the container search index, replaced as primary by pgvector in Phase 4, retained pending a kill/keep ruling, `save/load` still available for experiments.
- **Explicitly not done:** deleting it (a KILL-class action needing its own ruling, per Phase 0 discipline), and re-pointing S4 Memory at it (S4 Memory's in-process cosine over a ≤20-episode window is proportionate; giving it an index would be engineering theatre).

## 6. IP-08 — episodes: the smallest real emission path (D6, D7)

### 6.1 Detection inside CentralAggregator

A detector runs inside `do_emit/1`, after `summarize/0`, over the data the aggregator already holds. Two episode shapes, both computable from the totals table without new inputs:

- **Severity burst**: the window's count for any `{source, severity in ["error", "critical"]}` group reaches a threshold (default 5, config `:cybernetic, :aggregator, episode_error_threshold`) → episode `%{"type" => "anomaly_detection", "severity" => <highest severity in group>, ...}`.
- **Pattern episode**: any `[:cybernetic, :goldrush, :match]` entry present in the window → episode `%{"type" => "anomaly_detection", "severity" => <match severity>, ...}` carrying the match labels — Goldrush matches are, per the litepaper's §3.8, the aggregator's precision input; a match *is* a situation by the design's own definition.

Episode maps use exactly the string-keyed shape `LLMBridge.to_episode/1` already parses: `"id"` (generated), `"type"`, `"severity"`, `"window_start"`, `"window_end"`, plus `"facts"` (the summarize output for the window) so S4 receives the evidence, not just the headline. Emission is `:telemetry.execute([:cybernetic, :aggregator, :episode], %{}, %{episode: episode})` — the event LLMBridge's `default_subscribe/1` is already attached to.

**Cooldown / dedup:** the aggregator state gains `last_episode: %{{type, severity} => window_start}`; an episode shape fires at most once per rolling window (a second identical shape within 60 s is suppressed and counted in the next `:facts` payload as `suppressed_episodes`). Without this, a sustained burst becomes a 5-second episode spam cannon aimed at the Router's budget choke point — the design names this as the failure it is preventing, not an optimisation.

### 6.2 Episodes are recorded in the audit log (D7)

On emission, the aggregator also calls `Audit.Log.record(:episode, %{episode_id, type, severity, window_start, window_end, facts_digest})` where `facts_digest` is a hash of the facts payload (the full facts ride the telemetry event; the log keeps the citable skeleton). ReviewCycle gains the ability to see episodes in its ranges with no code change — they are entries like any other — and any future finding→episode citation has a seq to point at. **No episode table, no episode GenServer, no second store** (§1, commitment 1).

### 6.3 What is deliberately not built here

- No `:facts` consumer. Facts remain a test-visible heartbeat; episodes are the consumer-facing product. Building a facts consumer to justify the emit is scope invention.
- No new episode types beyond the two shapes above. `policy_review`/`code_gen`/etc. episodes continue to arrive via their existing producers (S4 Service paths); the aggregator detector does not impersonate them.
- S4 Memory's CRDT claim: the moduledoc is corrected and `broadcast_memory_update/2`'s dead TODO is replaced by an honest comment (memory is node-local, by design, TTL-bounded). Wiring it to ContextGraph is Cluster 3's question (DEFERRED), not this phase's.

---

## 7. Sequencing inside Phase 4 (proposed branch split)

Five branches, Phase 0–3 discipline throughout: dedicated worktree per branch, off-mount builds in `/var/tmp`, full suite diffed against the canonical 60, BOOT_OK soak, conventional commits with receipts, pushes only — merges one at a time on Jay's tap.

| # | Branch | Scope | Special bars (all must pass, evidence in the branch receipts) |
|---|---|---|---|
| 1 | `phase4/registry-and-ledger` | §2 registry truth + §3.1 SyncLedger (migration, module, behaviour plumbing) + Connector moduledoc fix | (a) `list_connectors/0` returns all 8 connector modules; (b) a test fails if a `@behaviour Connector` module under `content/connectors/` is missing from the list; (c) ledger commit→fetch round-trips a token and a watermark per {connector, tenant}; (d) a failed-sync commit writes nothing (fetch after simulated failure returns the previous continuation) |
| 2 | `phase4/delta-sync` | §3.2 + §3.3: Contentful + Drive delta + purge; timestamp-five watermark plumbing; `find_by_source/2` (ETS scan); `:content_sync` audit entries | (a) Two consecutive mocked syncs: the second Contentful request carries the first run's sync token (not `initial=true`); the second Drive run starts from the first run's committed `newStartPageToken`; (b) a deletion fixture (Contentful DeletedEntry; Drive `removed` change; Drive trashed file) purges the container — ETS, blob storage, and `find_by_source` all miss it afterwards, and `deleted` counts purges performed; (c) a mid-walk HTTP failure commits no token (next run re-fetches the same delta, no gap); (d) timestamp-connector watermark advances to the applied maximum and an empty delta advances it to run start |
| 3 | `phase4/ingest-oban` | §4: `:ingest` queue, IngestWorker, Ingest façade re-point, in-memory queue deletion, moduledoc rewrite | (a) `queue_ingest` → kill/restart the Ingest GenServer mid-flight → the job still completes (Oban row reaches completed with the container created); (b) a fetch that always fails exhausts attempts and lands in a terminal state with the error on the job row — and is retried exactly `max_attempts` times (the backoff claim, measured); (c) grep bar: no `send(self(), {:process_job` and no Oban claim in any moduledoc that the code doesn't keep |
| 4 | `phase4/pgvector-store` | §5: dimension migration (after probe P3), write-through SemanticContainer, pgvector search, `find_by_source` made durable, HNSW unbooted + demoted docs, vestigial opt removal | (a) Create → restart SemanticContainer → `get` and `search_similar` return the container (the §0.4 orphan defect, dead); (b) search results come from pgvector (probe evidence: query against the Repo returns the row order the API returns); (c) delete removes the Repo row, ETS rows, and blob — a post-delete Repo query finds nothing; (d) suite runs with `HNSW.Index` not booted (boot soak + full suite prove no hidden consumer) |
| 5 | `phase4/episode-emission` | §6: aggregator detector + cooldown, `:episode` audit recording | (a) Drive the aggregator's real attach path with a goldrush match event → exactly one `[:cybernetic, :aggregator, :episode]` event with the LLMBridge-consumable shape; (b) an error-burst fixture (≥ threshold) fires one episode, and the identical window on the next tick fires none (cooldown), with the suppression visible in `:facts`; (c) end-to-end: with LLMBridge booted on `default_subscribe` and a `:null`/stub Router chain, the episode is routed (S4 telemetry `[:cybernetic, :s4, :llm, :request]` observed) and an `:episode` audit entry exists whose id matches the emitted episode's id |

**Branch dependencies:** 2 depends on 1 (ledger). 4 is independent in code but touches `SemanticContainer.delete/1`'s internals and `find_by_source/2` from branch 2 — merge order 1 → 2 → 4 (branch 4 rebased on 2's API, which does not change). 3 and 5 are independent of everything and of each other. Merge order proposed: 1, 2, 3, 4, 5 — with 5 last because its end-to-end bar is the phase's acceptance test.

**Branch probes (settle what read-only census cannot):**
- **P2 (branch 2, first task):** the HTTP stub seam. Connectors call `Req.get/post` directly; there are no connector tests. The branch must establish the stub strategy before writing sync tests — candidates: Req.Test plug (requires the connectors to pass a `plug:` option from config — a small, named refactor of `make_request`), or a config-injected `base_url` pointed at a local stub server. The branch reports which it chose and why; the special bars are written against the chosen seam. *If neither seam works without restructuring the connectors' request path, the branch stops and reports — that is a scope event, not a failure to hide.*
- **P3 (branch 4, before the migration):** verify the `semantic_containers` table is empty in the dev/test databases. Expected: empty (no writer exists). Non-empty → stop and report.
- **P4 (branch 4):** rehydration cost. Boot-load all rows into ETS; if a realistic row count (seed 1,000 rows in test) makes boot or memory unreasonable, switch to per-tenant lazy load and say so in the receipts. Expected: boot-load holds.

---

## 8. Out of scope (deliberately not touched)

- **Cluster 3 (DEFERRED by Jay's ruling):** BeliefSet, ContextGraph belief semantics, S4 Memory CRDT wiring, CRDT persistence backends. ContextGraph and Graph are censused here because they are memory-shaped; this phase changes neither. Their volatility is DeltaCrdt/ETS by construction and their future is the deferred cluster's question.
- **The canonical S4MultiProviderTest / VSMPathTest failures** — named in §0.8, not priced, not promised.
- **Deleting `HNSW.Index`** — demoted and unbooted in this phase; deletion is a separate kill ruling (§5.4).
- **A `:facts` consumer** (§6.3). **New connectors. Connector write-back** (no callbacks exist; the doc claim is struck instead). **Re-embedding or backfilling** any existing corpus (there is no durable corpus to backfill until branch 4 lands; a backfill after that is an operator action, not this build).
- **Multi-node vector behaviour** — pgvector is one Postgres; nothing in this phase designs for clustered search, because the system runs one Repo today and the design refuses to build for a topology that does not exist.
- **Changing how embeddings are made** — `Intelligence.Embeddings` is untouched; provider config is an operator concern.

---

## 9. Evidence discipline and premise corrections

- Every §0 claim was read from code at `2646ec9` in the `amcp-merge` worktree; file:line citations are to that tree. The intent pass and inventory were treated as leads, not evidence — two of their claims needed correction at the new census point (Contentful's token shape, §0.1; the canonical-60's memory-module contents, §0.8), and both corrections are recorded where they occur.
- What read-only census could not settle is named as branch probes (P2–P4), not assumed: the HTTP stub seam, the dormant table's emptiness, rehydration cost.
- The suite baseline for every branch is the canonical 60, unchanged since Phase 0. A branch that moves it reports the movement as its headline, per the established pattern.

---

## 10. Decision points for Jay

- **D1 — Sync state ownership.** *Recommended: a Postgres-backed SyncLedger + behaviour-level token plumbing (§3.1).* Alternatives: ETS ledger (dies on restart — re-creates the exact "memory that isn't" defect this phase exists to kill); tokens recorded in the audit log (tamper-evident log is the wrong home for resumable cursors, and a token is not an event); per-connector GenServers holding state (a process per connector to hold one string — OTP theatre). The table is the only option that survives the restart this phase keeps using as its test.
- **D2 — Deletion semantics.** *Recommended: deletions are real purges via the existing `SemanticContainer.delete/1` (§3.2).* Alternative: tombstone-in-place (mark metadata, keep blob and index row) — rejected: Issue #74 specifies purge-the-index, and tombstoned-but-searchable is the current defect wearing a flag.
- **D3 — Registry derivation.** *Recommended: one canonical `@connectors` list in the behaviour module + a completeness test (§2).* Alternative: runtime module discovery (scan `:code` for behaviour implementers) — rejected: implicit, environment-sensitive, and the failure mode (a connector silently absent) is the one being fixed; an explicit list with a test fails loudly instead.
- **D4 — Ingest durability mechanism.** *Recommended: Oban, `:ingest` queue, worker + façade (§4).* Alternatives: hand-persist the GenServer job map to Postgres (rebuilds Oban's attempts/backoff/lifeline by hand, worse); DETS job file (single-node, no query surface, no lifeline). Oban is booted, plugin-configured, and already the house pattern.
- **D5 — HNSW's future.** *Recommended: DEMOTE — pgvector primary for containers; `HNSW.Index` unbooted, retained, deletion reserved for a separate kill ruling (§5).* Alternatives: KEEP as primary (maintains a hand-rolled algorithms project against an in-repo, indexed, empty pgvector table — indefensible on this census); REPLACE outright incl. deletion in-phase (conflates a build with a kill; Phase 0 discipline keeps them separate, and the module's tests make retention cost ~zero). The greenfield report's position (pgvector first; in-process HNSW justified only for tiny/ephemeral/rebuildable sets) is adopted because the code matches its premises, not because the report says so.
- **D6 — Episode detection home and shape.** *Recommended: inside CentralAggregator's existing emit tick, two shapes (severity burst, goldrush-match), telemetry emit in LLMBridge's existing consumable shape, with per-shape-per-window cooldown (§6.1).* Alternatives: ReviewCycle as episode source (hourly cadence, and findings ≠ episodes — different units for different consumers); a new EpisodeDetector process (a second window over the same data the aggregator already windows — duplication, §1 commitment 1).
- **D7 — Episode record.** *Recommended: audit-log `:episode` entries with a facts digest; no new store (§6.2).* Alternative: a dedicated episodes table — rejected as a second episodic store beside the log ReviewCycle already reads; if a future need for rich episode queries appears, it can be built as a projection *of* the log.
- **D8 — Container durability.** *Recommended: SemanticContainer becomes a write-through cache over the pgvector table, with boot rehydration (§5.2).* Alternative: leave ETS-only and accept blob orphaning — rejected in one line: it is the current state, and §0.4 is what it costs. This is the phase's largest branch and its actual centre of gravity: D5 without D8 makes search durable and metadata volatile, which is the orphan defect split in half instead of fixed.

*Design ends. Build, WC pass, and merge order are Jay's calls from here, per the established pattern.*
