# Architecture

`vaos_ledger` is an Elixir library (no runtime service of its own)
that gives a host application an epistemic governance core: claims
with evidence, attacks, and assumptions; a policy that ranks what to
investigate next; an experiment loop; and a research pipeline that
turns ideas into grounded evidence. All external intelligence —
LLMs, HTTP, code execution — is injected by the host as callbacks
(see [host-contract.md](host-contract.md)). The library itself makes
no network calls and holds no API keys.

## Lineage: three ported ancestors and a loop

The library was assembled in March 2026 by porting three working
systems into one tree, plus an experiment loop. The seams between
the ports are where most of the "Proper and Whole" defects were
found, which is why this lineage is documented rather than folklore:

| Ancestor | Origin | What it became here |
|---|---|---|
| **AIEQ-Core** (Python) | Epistemic core: claims, evidence, attacks, and a controller that decides what to do next | `lib/vaos/ledger/epistemic/` — `ledger.ex` (the GenServer), `models.ex`, `policy.ex`, `controller.ex`, `grounding.ex` (new in the port), plus later additions (`eig.ex`, `calibration.ex`, `grounded_semantics.ex`) |
| **denario_ex** (Elixir) | Research pipeline: idea → method → literature → code → paper | `lib/vaos/ledger/research/` — `pipeline.ex`, `literature.ex`, `paper.ex`, `code_executor.ex`; moduledocs still cite the denario_ex workflows they port |
| **ex_autoresearch** (Elixir) | ML experiment monitoring: runner, referee, crash analysis | `lib/vaos/ledger/ml/` — `runner.ex`, `referee.ex`, `crash_learner.ex` |
| **swarma loop** | Swarm-style experiment iteration: mutate candidates, score, keep/discard by verdict | `lib/vaos/ledger/experiment/` — `loop.ex`, `scorer.ex`, `strategy.ex`, `verdict.ex` |

## Module map

* `VaosLedger` / `Vaos.Ledger` — the public facade (`lib/vaos_ledger.ex`,
  `lib/vaos/ledger.ex`); hosts should call these, not internals.
* `Vaos.Ledger.Epistemic.Ledger` — the single-writer GenServer that
  owns all state, computes claim metrics (belief, ignorance,
  disagreement) from the evidence set, and persists every mutation.
* `Vaos.Ledger.Epistemic.Models` — the 17 struct types and their
  construction-time validation/clamping.
* `Vaos.Ledger.Epistemic.Policy` / `Controller` — EIG-flavoured
  ranking of next actions and the decide/act bookkeeping on top of
  it. `eig.ex` holds the BED-LLM two-term mutual-information
  estimator used when competing-claim models are supplied.
* `Vaos.Ledger.Epistemic.Grounding` — execution-trace grounding and
  cheat detection (see [adversarial-defense.md](adversarial-defense.md)).
* `Vaos.Ledger.Epistemic.Calibration` — (score, outcome) logging,
  Platt/isotonic fitting, Brier/ECE reporting, explicit
  `:uncalibrated` state.
* `Vaos.Ledger.Epistemic.GroundedSemantics` — Dung grounded-semantics
  labelling as a derived view over the claim/attack graph.
* `Vaos.Ledger.Experiment.*` — the candidate loop: `Loop` iterates,
  `Scorer` scores, `Strategy` adapts hyperparameters, `Verdict`
  decides keep/discard/inconclusive (and, since item 8, the loop
  actually honours it).
* `Vaos.Ledger.Research.*` — the pipeline and its parts, the
  `Executor` behaviour with its fail-closed `SandboxedExecutor`,
  and the `EmbeddingProvider` behaviour used for hybrid
  lexical/embedding literature ranking.
* `Vaos.Ledger.Export.*` — interoperability exports, all pure
  functions of a state snapshot: `Aif` (AIF, item 33), `Prov`
  (W3C PROV-JSON, item 32), `Dot` (Graphviz claim graph, item 37).

## State and persistence

One Ledger GenServer serialises all writes (multi-instance use is
supported via explicit server names; see the Ledger moduledoc).
Persistence is chosen by the store path's extension:

* `.json` — a JSON document written durably: write to a temp file,
  `:file.sync`, rename over the target, sync the parent directory
  (item 15). Three snapshot generations are retained for restore
  (item 21). A corrupt file is quarantined and boot fails loudly
  rather than starting empty (item 6); `@schema_version` is checked
  on load (item 7).
* `.db` / `.sqlite` — SQLite via Exqlite (WAL, `synchronous: :full`)
  with relational state plus an append-only `belief_events` table
  written in the same transaction (item 27).

Refresh is a pure function of the evidence set (item 1) and is
incremental: a mutation re-derives only the claims it touches
(item 16).

## Supervision

`VaosLedger.Application` starts one supervisor
(`VaosLedger.Supervisor`, `:one_for_one`) whose only child is the
Ledger, unless app-env config says otherwise:
`config :vaos_ledger, skip_ledger_start: true` (set for test in
`config/config.exs`) starts the supervisor empty, and
`:ledger_path` selects the store. See the Application test for the
restart semantics.
