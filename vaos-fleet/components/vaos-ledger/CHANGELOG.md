# Changelog

All notable changes to `vaos_ledger`. Reconstructed from git history
on 2026-12-09 (item 39); the pre-1.0 history is a three-day build
followed by the "Proper and Whole" program of 2026-12-09.

## [Unreleased] — "Proper and Whole" program, 2026-12-09

A 39-item audit-driven program (P0 correctness, P1 robustness, P2
capability, P3 polish) executed in parallel workstreams off the
frozen March tree. Highlights by area; item numbers refer to the
program backlog.

### Fixed — correctness (P0)

* Claim refresh is now a pure function of the evidence set;
  confidence no longer drifts with the number of saves (1).
* No-evidence claims sit at a neutral 0.5 prior; `uncertainty` split
  into *ignorance* and *disagreement*, Policy re-weighted (2).
* All [0,1] fields clamped/validated at construction; `clamp/1`
  rejects non-numeric input instead of coercing to 0.0 (3, 4).
* Persisted enum values decoded through a whitelist — no more
  `String.to_atom` on file contents (5).
* Corrupt ledger files are quarantined and boot fails with a hard
  error instead of silently starting empty; schema version checked
  on load (6, 7).
* Experiment Loop honours the Verdict and never records stub
  executions as successes (8).
* Controller/Policy thread one ledger server through every call (9).
* Pipeline `target_score` early stop implemented (10); Scorer cache
  key covers eval runs and is bypassed for LLM/validated paths (11);
  generated-file collection diffs the work dir instead of globbing
  it (12); literature recency is relative to the current year (13).
* Removed the unused `req` dependency (14).

### Fixed — robustness (P1)

* Durable JSON persistence: fsync of temp file and parent directory
  around the rename (15); incremental refresh and save (16);
  atomic multi-entity experiment registration (17).
* Application startup honours app-env config (`skip_ledger_start`,
  `ledger_path`); the `Mix.env()` branch is gone (18).
* Registry-style multi-instance naming documented and tested;
  supervisor restart semantics documented (19).
* `code_fn` runs unlinked and monitored; raises/exits/timeouts
  return `{:error, _}` (20).
* Snapshot generations with a tested restore procedure (21).
* First CI: GitHub Actions running `mix test` and
  `mix format --check-formatted` (22); LICENSE added and README
  corrected (23); test coverage for corrupt boot, refresh
  idempotence, numeric coherence, Application startup, and
  Controller depth (24).

### Added — capability (P2)

* Calibration harness: (score, outcome) logging, Platt scaling,
  isotonic regression at ≥ 1,000 pairs, Brier/ECE reporting,
  explicit uncalibrated state (25).
* `EmbeddingProvider` behaviour with hybrid lexical/embedding
  literature ranking (RRF, k=60) and per-corpus thresholds (26).
* SQLite persistence (Exqlite, WAL, synchronous FULL) with an
  append-only `belief_events` table in the same transaction;
  JSON remains as a store option and export shape (27).
* `Executor` behaviour with typed policy, fail-closed
  `SandboxedExecutor`, and a host conformance suite (28).
* Real EIG: competing-claim belief distributions with a BED-LLM
  two-term mutual-information estimator and rejection filtering (29).
* Revision graph: revision edges recording fixes and breaks, a
  dense claim×evidence label matrix refreshed by replay, and a
  computed open-directions register feeding Policy (30).
* Self-verification gate: a claim cannot settle to `:supported`
  without a full-ledger consistency pass (31).

### Added — polish / interoperability (P3)

* W3C PROV-JSON export (32); AIF export with ASPIC+-typed attack
  schemes (33, on 35); Dung grounded semantics as a derived claim
  status view (34); ASPIC+ `attack_kind` typing on attacks (35);
  filtered-AGM revision invariants as tests (36); Graphviz DOT
  claim-graph export (37).
* The "7-layer adversarial defense" defined in
  `docs/adversarial-defense.md`, with the Layer 2-vs-5 numbering
  contradiction fixed (38); `docs/architecture.md` and
  `docs/host-contract.md` written (39).

## [0.1.0] — 2026-03-23 → 2026-03-25

Initial build, then frozen. Ported from AIEQ-Core (epistemic core),
denario_ex (research pipeline), and ex_autoresearch (ML monitoring)
with a swarm-style experiment loop.

* 2026-03-23: initial commit; three review passes (10 bugs + 104
  tests, hardening, stress tests); ports of the denario_ex pipeline
  and ex_autoresearch ML module; dogfood fixes for API field names,
  named GenServer instances, strategy round-trip, Bayesian prior,
  scorer ETS cache, verdict baseline-0.
* 2026-03-24: strategy round-trip and pipeline early-stop fixes;
  literature publication-type filtering; naive Bayesian prior
  replaced; scorer runtime heuristic inverted; confidence ceilings
  by source type; adversarial `validate_fn`; Evidence Grounding
  module; two-layer cheat detection; Busy-Beaver and
  environment-escape checks; evidence temporal decay with
  domain-specific half-lives.
* 2026-03-25: DOI extraction from Semantic Scholar and OpenAlex;
  tracked build artifacts removed; README rewritten. Tree then
  frozen until the December program.
