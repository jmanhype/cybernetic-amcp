# The 7-layer adversarial defense

The repository description has long claimed a "7-layer adversarial
defense" without enumerating the layers anywhere. This document is
the definition (Proper & Whole item 38). The numbering below is the
canonical one; code comments and moduledocs refer to layers by these
numbers. The mechanisms are real code; layer 6 is a contract on the
host, and is labelled as such.

The layers are ordered by where they sit in the life of a piece of
evidence, from admission to expiry — not by strength. No single layer
is a security guarantee; the design intent is that gaming one layer
leaves the others intact.

## Layer 1 — Source-type confidence ceilings

`Vaos.Ledger.Epistemic.Ledger.confidence_ceiling_for_source/1` caps
the confidence any single evidence item may carry, by how it was
produced, at `add_evidence` time:

| Source type | Ceiling |
|---|---|
| `code_execution` | 0.9 |
| `paper`, `experiment` | 0.85 |
| `manual` | 0.8 |
| `llm`, `llm_analysis` | 0.5 |
| `heuristic` | 0.4 |
| anything else | 0.5 |

An LLM's say-so can therefore never, on its own, push a claim's
evidence base past the halfway mark, no matter what confidence value
the caller supplies.

## Layer 2 — Grounded, trace-derived evidence parameters

`Vaos.Ledger.Epistemic.Grounding.from_execution/2` derives evidence
strength and confidence from the physical execution trace — exit
status, runtime plausibility, stderr noise, output substance,
artifact generation — instead of accepting the producing model's
self-assessment. Self-reported scores are treated as ungrounded
until an execution trace backs them.

## Layer 3 — Deterministic cheat patterns

`Vaos.Ledger.Epistemic.Grounding.detect_cheat/3` runs seven
deterministic checks over the code and its output: sleep inflation,
assertion spam, fake artifact generation, hardcoded output, trivial
computation, compute inflation (Busy-Beaver style), and environment
escape attempts. A hit zeroes the evidence's strength and confidence.
This layer is free (no LLM call) and runs first in the research
pipeline. It is a filter, not a proof: it catches naive gaming, and
its moduledoc states the Rice's-Theorem limit plainly.

## Layer 4 — Adversarial `validate_fn` on scores

`Vaos.Ledger.Experiment.Scorer` accepts a host-supplied
`validate_fn :: (result, score -> adjusted_score)`. The raw heuristic
score is passed through the host's adversarial validator before it is
clamped and used, so a host can discount scores that smell inflated
for reasons the heuristic cannot see. Scoring paths that use an
`llm_fn` or a `validate_fn` bypass the scorer cache entirely (item
11), so a validated score is never shadowed by a cached raw one.

## Layer 5 — Adversarial LLM interrogation

`Vaos.Ledger.Epistemic.Grounding.interrogate/4` hands the code, its
execution result, and the grounded parameters to an adversarial LLM
(the host's `adversary_fn`, which the host contract requires to be a
separate model instance or system prompt from the generator). A
`CHEAT_DETECTED` verdict zeroes the scores. This is the semantic
backstop for layer 3's syntactic patterns.

> Historical note: before this document, the pipeline called
> interrogation "Layer 2" (it is the second check in pipeline order)
> while Grounding's moduledoc called it "Layer 5". The canonical
> numbering is the one in this document: cheat patterns are layer 3,
> interrogation is layer 5. Pipeline comments have been corrected.

## Layer 6 — Host sandbox contract

The only layer that is a genuine security boundary, and the only one
this library does not implement: the host must execute generated code
in an air-gapped sandbox (no network, read-only root with an
ephemeral writable work dir, no subprocess spawning, hard time
limit). The full contract is in [host-contract.md](host-contract.md)
and in the `Vaos.Ledger.Research.Pipeline` moduledoc. Since item 28
the contract has a typed in-library face — the
`Vaos.Ledger.Research.Executor` behaviour with a fail-closed
`SandboxedExecutor` — but actual isolation remains the host's job.
Layers 1–5 assume layer 6 may fail; layer 6 assumes layers 1–5 will
miss things. Neither assumption is optional.

## Layer 7 — Temporal decay forcing re-proof

Evidence loses weight with age: `evidence_effective_weight/2`
applies an exponential decay with a domain-dependent half-life
(formal-math domains: no decay; ML/software domains: 180 days;
default: 365 days). Stale evidence silently stops propping a claim
up, so a claim's standing must be re-earned with fresh evidence
rather than resting on a single old result — including a result that
gamed layers 1–5 at the time.

## What the layers do not claim

* No calibration: a claim's `confidence` is a heuristic blend, not a
  fitted probability (see the calibration harness, item 25, for the
  explicit uncalibrated state).
* No completeness: cheat detection is pattern-based and evadable, as
  layer 3 states. The defense is depth, not a wall.
